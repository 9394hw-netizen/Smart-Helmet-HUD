import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/theme/app_theme.dart';
import '../../core/utils/geo_utils.dart';
import '../../models/helmet_telemetry.dart';
import '../../models/nav_models.dart';
import '../../providers/cross_device_sync_provider.dart';
import '../../providers/helmet_app_provider.dart';
import '../../providers/map_provider.dart';
import '../../providers/routing_provider.dart';
import '../../services/device/device_manager.dart';
import '../../services/location/location_session_manager.dart';
import '../../services/maps/apple_mapkit_service.dart';
import '../../services/maps/google_maps_service.dart';
import '../../widgets/oled_mirror_widget.dart';
import '../../widgets/status_badges.dart';
import '../riding/focus_riding_page.dart';
import 'open_street_map_view.dart';

/// 2. 地圖與智慧導航頁面 (V4)
/// 獨立由 `mapProvider` 與 `routingProvider` 驅動：
/// - iOS：原生 Apple 地圖（MapKit `MKMapView`，免 API Key）與官方 Google Maps SDK 切換
/// - Android：官方 Google Maps SDK
/// - 嚴格區分 Google `TWO_WHEELER` 機車路線、汽車參考備援與離線降級模式，絕不誤導為合法機車路線
/// - 支援路線匹配吸附顯示、平滑轉向距離、急彎預告、全螢幕專注騎乘模式與外部地圖 App 開啟。
class NavigationPage extends ConsumerStatefulWidget {
  final VoidCallback onOpenSettings;
  final ValueListenable<int>? focusSearchSignal;
  final ValueListenable<int>? recenterSignal;

  const NavigationPage({
    super.key,
    required this.onOpenSettings,
    this.focusSearchSignal,
    this.recenterSignal,
  });

  @override
  ConsumerState<NavigationPage> createState() => _NavigationPageState();
}

class _NavigationPageState extends ConsumerState<NavigationPage> {
  final _searchCtrl = TextEditingController();
  final _searchFocusNode = FocusNode();
  final _openStreetMapKey = GlobalKey<OpenStreetMapViewState>();
  GoogleMapController? _gmapCtrl;
  MethodChannel? _appleMapChannel;
  MethodChannel? _macGoogleMapChannel;

  DateTime? _lastCameraFollowAt;
  int _programmaticMoveToken = 0;
  int _activeProgrammaticMoveToken = 0;
  bool get _programmaticMove => _activeProgrammaticMoveToken != 0;
  bool _hasInitialCentered = false;
  bool _locating = false;
  int _cameraIntent = 0;
  int _lastFittedRouteIdentity = 0;
  String? _lastAppleStateKey;
  String? _lastMacGoogleStateKey;

  void _runGoogleProgrammaticMove(
    GoogleMapController ctrl,
    CameraUpdate update, {
    Duration releaseDelay = const Duration(milliseconds: 420),
  }) {
    final token = ++_programmaticMoveToken;
    _activeProgrammaticMoveToken = token;
    try {
      ctrl
          .animateCamera(update)
          .catchError((_) {})
          .whenComplete(() {
            Future<void>.delayed(releaseDelay, () {
              if (mounted && _activeProgrammaticMoveToken == token) {
                _activeProgrammaticMoveToken = 0;
              }
            });
          });
    } on StateError {
      if (_gmapCtrl == ctrl) _gmapCtrl = null;
      if (_activeProgrammaticMoveToken == token) {
        _activeProgrammaticMoveToken = 0;
      }
    } catch (_) {
      if (_activeProgrammaticMoveToken == token) {
        _activeProgrammaticMoveToken = 0;
      }
    }
  }

  @override
  void initState() {
    super.initState();
    widget.focusSearchSignal?.addListener(_handleExternalFocusSearch);
    widget.recenterSignal?.addListener(_handleExternalRecenter);
  }

  @override
  void didUpdateWidget(NavigationPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focusSearchSignal != widget.focusSearchSignal) {
      oldWidget.focusSearchSignal?.removeListener(_handleExternalFocusSearch);
      widget.focusSearchSignal?.addListener(_handleExternalFocusSearch);
    }
    if (oldWidget.recenterSignal != widget.recenterSignal) {
      oldWidget.recenterSignal?.removeListener(_handleExternalRecenter);
      widget.recenterSignal?.addListener(_handleExternalRecenter);
    }
  }

  void _handleExternalFocusSearch() {
    if (!mounted) return;
    _searchFocusNode.requestFocus();
    _searchCtrl.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _searchCtrl.text.length,
    );
  }

  void _handleExternalRecenter() {
    if (!mounted) return;
    unawaited(_recenterCamera());
  }

  static const String _darkAutomotiveMapStyle = '''
[
  {"elementType":"geometry","stylers":[{"color":"#0c1424"}]},
  {"elementType":"labels.text.fill","stylers":[{"color":"#8fa7c7"}]},
  {"elementType":"labels.text.stroke","stylers":[{"color":"#09101d"}]},
  {"featureType":"road","elementType":"geometry","stylers":[{"color":"#1c2c47"}]},
  {"featureType":"road","elementType":"geometry.stroke","stylers":[{"color":"#101b2e"}]},
  {"featureType":"road.highway","elementType":"geometry","stylers":[{"color":"#24436b"}]},
  {"featureType":"road.highway","elementType":"geometry.stroke","stylers":[{"color":"#122640"}]},
  {"featureType":"water","elementType":"geometry","stylers":[{"color":"#07101f"}]},
  {"featureType":"poi.park","elementType":"geometry","stylers":[{"color":"#102626"}]},
  {"featureType":"transit","elementType":"geometry","stylers":[{"color":"#182840"}]}
]
''';

  @override
  void dispose() {
    widget.focusSearchSignal?.removeListener(_handleExternalFocusSearch);
    widget.recenterSignal?.removeListener(_handleExternalRecenter);
    _searchCtrl.dispose();
    _searchFocusNode.dispose();
    // GoogleMapState.dispose() 會自行釋放底層 controller，這裡僅清除引用避免重複或過期呼叫
    _gmapCtrl = null;
    _appleMapChannel?.setMethodCallHandler(null);
    _appleMapChannel = null;
    _macGoogleMapChannel?.setMethodCallHandler(null);
    _macGoogleMapChannel = null;
    super.dispose();
  }

  void _clearMapControllersBeforeSwitch() {
    _cameraIntent++;
    // 切換引擎前立即清空舊地圖控制器與 channel，徹底杜絕 use-after-disposed StateError
    _gmapCtrl = null;
    _appleMapChannel?.setMethodCallHandler(null);
    _appleMapChannel = null;
    _macGoogleMapChannel?.setMethodCallHandler(null);
    _macGoogleMapChannel = null;
    _lastCameraFollowAt = null;
    _programmaticMoveToken++;
    _activeProgrammaticMoveToken = 0;
    _hasInitialCentered = false;
    _lastAppleStateKey = null;
    _lastMacGoogleStateKey = null;
  }

  void _selectMapEngine(NativeMapEngine next) {
    final mapState = ref.read(mapProvider);
    if (!mapState.availableEngines.contains(next) || mapState.engine == next) {
      return;
    }
    _clearMapControllersBeforeSwitch();
    ref.read(mapProvider.notifier).setEngine(next);
  }

  void _cycleMapEngine() {
    final mapState = ref.read(mapProvider);
    if (mapState.availableEngines.length <= 1) return;
    _clearMapControllersBeforeSwitch();
    ref.read(mapProvider.notifier).cycleEngine();
  }

  void _syncMacGoogleMapState({
    required MapViewState mapState,
    required bool isDark,
    required GeoPoint? loc,
    required NavigationSnapshot nav,
    required String apiKey,
  }) {
    final ch = _macGoogleMapChannel;
    if (ch == null || !mapState.usesMacGoogleMap) return;

    final route = nav.activeRoute;
    final displayLoc = nav.matchedLocation ?? loc;
    final pin = route == null ? mapState.pinnedPoint : null;
    final isHybrid = mapState.layerStyle == MapLayerStyle.hybrid;
    final key =
        '$isDark|${mapState.showTraffic}|$isHybrid|${apiKey.hashCode}|'
        '${identityHashCode(route)}|${route?.isVerifiedTwoWheeler}|'
        '${displayLoc?.lat.toStringAsFixed(5)}|${displayLoc?.lng.toStringAsFixed(5)}|'
        '${pin?.lat.toStringAsFixed(5)}|${pin?.lng.toStringAsFixed(5)}|'
        '${route?.destinationName}|${route?.overviewPolyline.length}|${mapState.followUser}';
    if (key == _lastMacGoogleStateKey) return;
    _lastMacGoogleStateKey = key;

    final payload = <String, dynamic>{
      'isDark': isDark,
      'showTraffic': mapState.showTraffic,
      'isHybrid': isHybrid,
      'followUser': mapState.followUser,
      'apiKey': apiKey,
      'routeVerifiedTwoWheeler': route?.isVerifiedTwoWheeler ?? true,
      if (displayLoc != null) 'riderLat': displayLoc.lat,
      if (displayLoc != null) 'riderLng': displayLoc.lng,
      if (pin != null) 'pinnedLat': pin.lat,
      if (pin != null) 'pinnedLng': pin.lng,
      if (route != null) 'destLat': route.destination.lat,
      if (route != null) 'destLng': route.destination.lng,
      if (route != null) 'destTitle': route.destinationName,
      if (route != null)
        'routePoints': route.overviewPolyline
            .map((p) => [p.lat, p.lng])
            .toList(),
    };
    ch.invokeMethod<void>('updateState', payload).catchError((_) {});
  }

  void _zoomByDelta(int delta) {
    final mapState = ref.read(mapProvider);
    final method = delta > 0 ? 'zoomIn' : 'zoomOut';
    if (mapState.usesOpenStreetMap) {
      return;
    }
    if (mapState.usesMacGoogleMap) {
      if (_macGoogleMapChannel != null && mounted) {
        ref.read(mapProvider.notifier).setFollowUser(false);
        _macGoogleMapChannel!.invokeMethod<void>(method).catchError((_) {});
      }
      return;
    }
    if (mapState.engine == NativeMapEngine.appleMapKit) {
      if (_appleMapChannel != null && mounted) {
        ref.read(mapProvider.notifier).setFollowUser(false);
        _appleMapChannel!.invokeMethod<void>(method).catchError((_) {});
      }
    } else if (_gmapCtrl != null) {
      ref.read(mapProvider.notifier).setFollowUser(false);
      _runGoogleProgrammaticMove(
        _gmapCtrl!,
        delta > 0 ? CameraUpdate.zoomIn() : CameraUpdate.zoomOut(),
      );
    }
  }

  void _syncAppleMapState({
    required MapViewState mapState,
    required bool isDark,
    required GeoPoint? loc,
    required NavigationSnapshot nav,
    required bool showUserLocation,
    required bool hideRiderPin,
  }) {
    final ch = _appleMapChannel;
    if (ch == null || mapState.engine != NativeMapEngine.appleMapKit) return;

    final activeRoute = nav.activeRoute;
    final route = activeRoute?.isGoogleRoute == true ? null : activeRoute;
    final displayLoc = activeRoute?.isGoogleRoute == true
        ? loc
        : nav.matchedLocation ?? loc;
    final pin = route == null ? mapState.pinnedPoint : null;
    final isHybrid = mapState.layerStyle == MapLayerStyle.hybrid;
    final key =
        '$isDark|$showUserLocation|$hideRiderPin|${mapState.showTraffic}|$isHybrid|'
        '${identityHashCode(route)}|${route?.isVerifiedTwoWheeler}|'
        '${displayLoc?.lat.toStringAsFixed(5)}|${displayLoc?.lng.toStringAsFixed(5)}|'
        '${pin?.lat.toStringAsFixed(5)}|${pin?.lng.toStringAsFixed(5)}|'
        '${route?.destinationName}|${route?.overviewPolyline.length}|${mapState.followUser}';
    if (key == _lastAppleStateKey) return;
    _lastAppleStateKey = key;

    final payload = <String, dynamic>{
      'isDark': isDark,
      'showUserLocation': showUserLocation,
      'hideRiderPin': hideRiderPin,
      'showTraffic': mapState.showTraffic,
      'isHybrid': isHybrid,
      'followUser': mapState.followUser,
      'routeVerifiedTwoWheeler': route?.isVerifiedTwoWheeler ?? true,
      if (displayLoc != null) 'riderLat': displayLoc.lat,
      if (displayLoc != null) 'riderLng': displayLoc.lng,
      if (pin != null) 'pinnedLat': pin.lat,
      if (pin != null) 'pinnedLng': pin.lng,
      if (route != null) 'destLat': route.destination.lat,
      if (route != null) 'destLng': route.destination.lng,
      if (route != null) 'destTitle': route.destinationName,
      if (route != null)
        'routePoints': route.overviewPolyline
            .map((p) => [p.lat, p.lng])
            .toList(),
    };
    ch.invokeMethod<void>('updateState', payload).catchError((_) {});
  }

  void _maybeFollowGoogleCamera(
    GeoPoint? loc,
    int expectedGen,
    MapViewState mapState,
  ) {
    if (!mounted ||
        !mapState.followUser ||
        loc == null ||
        mapState.engine != NativeMapEngine.googleMaps ||
        expectedGen != ref.read(mapProvider).googleMapGeneration) {
      return;
    }
    final ctrl = _gmapCtrl;
    if (ctrl == null) return;
    final now = DateTime.now();
    final isFirstLock = !_hasInitialCentered;
    if (!isFirstLock &&
        _lastCameraFollowAt != null &&
        now.difference(_lastCameraFollowAt!) <
            const Duration(milliseconds: 1200)) {
      return;
    }
    _lastCameraFollowAt = now;
    _hasInitialCentered = true;

    final update = isFirstLock
        ? CameraUpdate.newLatLngZoom(LatLng(loc.lat, loc.lng), 16.0)
        : CameraUpdate.newLatLng(LatLng(loc.lat, loc.lng));
    _runGoogleProgrammaticMove(ctrl, update);
  }

  /// 一鍵將整條導航路線起終點框進地圖可視區（支援 Google Maps 與 Apple 地圖）
  void _fitRouteOverview(NavRoute route, GeoPoint? riderLoc) {
    _cameraIntent++;
    final mapState = ref.read(mapProvider);
    if (mapState.usesOpenStreetMap) {
      ref.read(mapProvider.notifier).setFollowUser(false);
      _openStreetMapKey.currentState?.showRoute();
      return;
    }
    if (mapState.usesMacGoogleMap) {
      if (_macGoogleMapChannel != null && mounted) {
        ref.read(mapProvider.notifier).setFollowUser(false);
        _macGoogleMapChannel!.invokeMethod<void>('fitRoute').catchError((_) {});
      }
      return;
    }
    if (mapState.engine == NativeMapEngine.appleMapKit) {
      if (_appleMapChannel != null && mounted) {
        ref.read(mapProvider.notifier).setFollowUser(false);
        _appleMapChannel!.invokeMethod<void>('fitRoute').catchError((_) {});
      }
      return;
    }
    final ctrl = _gmapCtrl;
    if (ctrl == null || !mounted) return;
    final pts = <GeoPoint>[
      ...route.overviewPolyline,
      route.origin,
      route.destination,
      ?riderLoc,
    ];
    if (pts.length < 2) return;
    double minLat = pts.first.lat, maxLat = pts.first.lat;
    double minLng = pts.first.lng, maxLng = pts.first.lng;
    for (final p in pts) {
      minLat = math.min(minLat, p.lat);
      maxLat = math.max(maxLat, p.lat);
      minLng = math.min(minLng, p.lng);
      maxLng = math.max(maxLng, p.lng);
    }
    if ((maxLat - minLat).abs() < 0.0005) {
      minLat -= 0.0015;
      maxLat += 0.0015;
    }
    if ((maxLng - minLng).abs() < 0.0005) {
      minLng -= 0.0015;
      maxLng += 0.0015;
    }
    ref.read(mapProvider.notifier).setFollowUser(false);
    _runGoogleProgrammaticMove(
      ctrl,
      CameraUpdate.newLatLngBounds(
        LatLngBounds(
          southwest: LatLng(minLat, minLng),
          northeast: LatLng(maxLat, maxLng),
        ),
        64,
      ),
      releaseDelay: const Duration(milliseconds: 500),
    );
  }

  Future<void> _recenterCamera() async {
    if (_locating) return;
    final app = ref.read(helmetAppProvider);
    final gps = app.gpsState;
    final current = gps.location;
    if (current != null && !gps.isStale && !gps.rejectedJump) {
      _centerOnFix(current);
      return;
    }
    if (app.isDemoMode) return;

    final intent = ++_cameraIntent;
    final pinnedPoint = ref.read(mapProvider).pinnedPoint;
    final route = ref.read(routingProvider).snapshot.activeRoute;
    final appCtrl = ref.read(helmetAppProvider.notifier);
    setState(() => _locating = true);
    try {
      final fresh = await appCtrl.requestImmediatePhoneLocation();
      if (!mounted || intent != _cameraIntent) return;
      if (!identical(pinnedPoint, ref.read(mapProvider).pinnedPoint)) return;
      if (!identical(route, ref.read(routingProvider).snapshot.activeRoute)) {
        return;
      }
      final latest = ref.read(helmetAppProvider);
      if (!latest.navigationTabActive || latest.isDemoMode) return;
      if (fresh != null) {
        _centerOnFix(fresh);
      } else if (latest.locationAccessStatus ==
              LocationAccessStatus.deniedForever ||
          latest.locationAccessStatus == LocationAccessStatus.serviceDisabled) {
        _showLocationSettingsSnackBar(latest.locationAccessStatus);
      } else if (latest.locationAccessStatus == LocationAccessStatus.ready) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('目前取不到定位，請稍後再試。')));
      }
    } finally {
      if (mounted) setState(() => _locating = false);
    }
  }

  void _centerOnFix(GeoPoint point) {
    final mapCtrl = ref.read(mapProvider.notifier);
    mapCtrl.clearPinnedPoint();
    mapCtrl.setFollowUser(true);
    _moveCameraToPoint(point, ref.read(mapProvider));
  }

  void _moveCameraToPoint(GeoPoint loc, MapViewState mapState) {
    _hasInitialCentered = true;
    if (mapState.usesOpenStreetMap) {
      _openStreetMapKey.currentState?.recenter(loc);
    } else if (mapState.usesMacGoogleMap && _macGoogleMapChannel != null) {
      _macGoogleMapChannel!
          .invokeMethod<void>('recenter', {'lat': loc.lat, 'lng': loc.lng})
          .catchError((_) {});
    } else if (mapState.engine == NativeMapEngine.appleMapKit &&
        _appleMapChannel != null) {
      _appleMapChannel!
          .invokeMethod<void>('recenter', {'lat': loc.lat, 'lng': loc.lng})
          .catchError((_) {});
    } else if (mapState.engine == NativeMapEngine.googleMaps &&
        _gmapCtrl != null) {
      _runGoogleProgrammaticMove(
        _gmapCtrl!,
        CameraUpdate.newLatLngZoom(LatLng(loc.lat, loc.lng), 16.5),
      );
    }
  }

  void _showLocationSettingsSnackBar(LocationAccessStatus status) {
    final appCtrl = ref.read(helmetAppProvider.notifier);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          status == LocationAccessStatus.serviceDisabled
              ? '定位服務已關閉，請開啟系統定位。'
              : '定位權限遭拒，請至系統設定開啟定位權限。',
        ),
        action: SnackBarAction(
          label: '開啟設定',
          onPressed: () {
            appCtrl.openLocationSystemSettings();
          },
        ),
      ),
    );
  }

  Future<void> _handleGpsPillTap(
    HelmetAppState app,
    MapViewState mapState,
  ) async {
    final appCtrl = ref.read(helmetAppProvider.notifier);
    if (app.isDemoMode) {
      final switchLive = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('目前為 Demo 模擬定位'),
          content: Text(
            mapState.usesOpenStreetMap
                ? '切換至實體模式後，地圖會立即啟用你的手機真實 GPS 定位與即時位置標記。'
                : '切換至實體模式後，地圖會立即啟用你的手機真實 GPS 定位與原生地圖藍點。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('維持 Demo'),
            ),
            FilledButton.icon(
              onPressed: () => Navigator.of(ctx).pop(true),
              icon: const Icon(Icons.my_location_rounded, size: 17),
              label: const Text('切換手機真定位'),
            ),
          ],
        ),
      );
      if (switchLive == true && mounted) {
        final fresh = await appCtrl.requestImmediatePhoneLocation(
          switchToLiveIfDemo: true,
        );
        if (mounted && fresh != null) {
          _moveCameraToPoint(fresh, ref.read(mapProvider));
        }
      }
      return;
    }

    if (app.locationAccessStatus == LocationAccessStatus.deniedForever ||
        app.locationAccessStatus == LocationAccessStatus.serviceDisabled) {
      await appCtrl.openLocationSystemSettings();
      return;
    }

    await _recenterCamera();
  }

  @override
  Widget build(BuildContext context) {
    final mapState = ref.watch(mapProvider);
    ref.watch(
      helmetAppProvider.select(
        (app) => (
          app.isDemoMode,
          app.isLinkActive,
          app.locationAccessStatus,
          app.locationSession,
          app.shouldEnableMapUserLocation,
          app.gpsState.location?.lat,
          app.gpsState.location?.lng,
          app.gpsState.source,
          app.gpsState.quality,
          app.ble.isConnected,
          app.ble.isDataStale,
          mapState.showOledPreview ? app.oledFrame : null,
          app.latestParkingSpot,
          app.settings.googleApiKey,
        ),
      ),
    );
    final app = ref.read(helmetAppProvider);
    final mapCtrl = ref.read(mapProvider.notifier);
    final routing = ref.watch(routingProvider);
    final routingCtrl = ref.read(routingProvider.notifier);

    final gps = app.gpsState;
    final nav = routing.snapshot;
    final displayLoc = nav.matchedLocation ?? gps.location;
    final showUserLocation =
        app.shouldEnableMapUserLocation &&
        app.locationSession != LocationSession.off &&
        app.locationAccessStatus == LocationAccessStatus.ready;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isWidgetTest = Platform.environment.containsKey('FLUTTER_TEST');

    final gGen = mapState.googleMapGeneration;
    final aGen = mapState.appleMapGeneration;
    final activeRoute = nav.activeRoute;
    final routeIdentity = activeRoute != null ? identityHashCode(activeRoute) : 0;
    final isMacDesktop =
        !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;
    final isWideDesktop =
        isMacDesktop && MediaQuery.sizeOf(context).width >= 760;

    if (mapState.usesMacGoogleMap && _macGoogleMapChannel != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && gGen == ref.read(mapProvider).googleMapGeneration) {
          final shouldFitNewRoute =
              activeRoute != null && routeIdentity != _lastFittedRouteIdentity;
          if (shouldFitNewRoute) {
            _lastFittedRouteIdentity = routeIdentity;
            ref.read(mapProvider.notifier).setFollowUser(false);
          } else if (activeRoute == null) {
            _lastFittedRouteIdentity = 0;
          }
          _syncMacGoogleMapState(
            mapState: ref.read(mapProvider),
            isDark: isDark,
            loc: displayLoc,
            nav: nav,
            apiKey: app.settings.googleApiKey,
          );
          if (shouldFitNewRoute) {
            _macGoogleMapChannel
                ?.invokeMethod<void>('fitRoute')
                .catchError((_) {});
          }
        }
      });
    } else if (mapState.engine == NativeMapEngine.googleMaps &&
        _gmapCtrl != null) {
      if (activeRoute != null && routeIdentity != _lastFittedRouteIdentity) {
        _lastFittedRouteIdentity = routeIdentity;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _fitRouteOverview(activeRoute, displayLoc);
        });
      } else if (activeRoute == null) {
        _lastFittedRouteIdentity = 0;
        if (displayLoc != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            _maybeFollowGoogleCamera(displayLoc, gGen, mapState);
          });
        }
      } else if (displayLoc != null && mapState.followUser) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _maybeFollowGoogleCamera(displayLoc, gGen, mapState);
        });
      }
    } else if (mapState.engine == NativeMapEngine.appleMapKit &&
        _appleMapChannel != null) {
      final hideRiderPin =
          showUserLocation && gps.source == ActiveGpsSource.phoneFallback;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && aGen == ref.read(mapProvider).appleMapGeneration) {
          final shouldFitNewRoute =
              activeRoute != null &&
              !activeRoute.isGoogleRoute &&
              routeIdentity != _lastFittedRouteIdentity;
          if (shouldFitNewRoute) {
            _lastFittedRouteIdentity = routeIdentity;
            ref.read(mapProvider.notifier).setFollowUser(false);
          } else if (activeRoute == null) {
            _lastFittedRouteIdentity = 0;
          }
          _syncAppleMapState(
            mapState: ref.read(mapProvider),
            isDark: isDark,
            loc: displayLoc,
            nav: nav,
            showUserLocation: showUserLocation,
            hideRiderPin: hideRiderPin,
          );
          if (shouldFitNewRoute) {
            _appleMapChannel?.invokeMethod<void>('fitRoute').catchError((_) {});
          }
        }
      });
    }

    return Scaffold(
      resizeToAvoidBottomInset: false,
      body: Stack(
        fit: StackFit.expand,
        children: [
          // 1. 全螢幕原生地圖底層（由獨立 MapProvider 控制）
          Positioned.fill(
            child: _buildMapLayer(
              context,
              app,
              mapState,
              displayLoc,
              nav,
              isDark,
              isWidgetTest,
              showUserLocation,
            ),
          ),

          // 2. 頂部搜尋列／導航轉向大橫幅 + 合規來源提醒（macOS 寬視窗收斂於左上側欄保留地圖大視野）
          Positioned(
            top: 0,
            left: 0,
            right: isWideDesktop ? null : 0,
            child: SafeArea(
              bottom: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: isWideDesktop ? 404 : double.infinity,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (nav.isNavigating ||
                          nav.navState == HelmetNavState.arrived)
                        _buildTurnInstructionBanner(context, nav, app)
                      else
                        _buildSearchBar(
                          context,
                          routing,
                          routingCtrl,
                          isMacDesktop: isMacDesktop,
                        ),

                      if (routing.errorMessage != null)
                        Container(
                          margin: const EdgeInsets.only(top: 6),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: context.hudColors.danger.withValues(
                              alpha: 0.92,
                            ),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Text(
                            routing.errorMessage!,
                            style: TextStyle(
                              color: context.hudColors.onDanger,
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),

                      if (routing.searchResults.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Material(
                            color: Theme.of(context).cardTheme.color,
                            clipBehavior: Clip.antiAlias,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(16),
                              side: BorderSide(
                                color: Theme.of(context).dividerColor,
                              ),
                            ),
                            child: ConstrainedBox(
                              constraints: BoxConstraints(
                                maxHeight: isWideDesktop ? 320 : 230,
                              ),
                              child: ListView.separated(
                                shrinkWrap: true,
                                itemCount: routing.searchResults.length,
                                separatorBuilder: (_, _) =>
                                    const Divider(height: 1),
                                itemBuilder: (context, idx) {
                                  final place = routing.searchResults[idx];
                                  return ListTile(
                                    dense: true,
                                    leading: Icon(
                                      place.isDemo ? Icons.science : Icons.place,
                                      color: context.hudColors.info,
                                    ),
                                    title: Text(
                                      place.name,
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    subtitle: Text(
                                      '${place.address} (${place.sourceLabel})',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(fontSize: 11),
                                    ),
                                    trailing: Icon(
                                      Icons.directions,
                                      color: context.hudColors.success,
                                    ),
                                    onTap: () {
                                      FocusScope.of(context).unfocus();
                                      routingCtrl.startInAppNavigation(place);
                                    },
                                  );
                                },
                              ),
                            ),
                          ),
                        ),

                      if (nav.activeRoute == null &&
                          routing.searchResults.isEmpty) ...[
                        const SizedBox(height: 8),
                        SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            children: [
                              InkWell(
                                borderRadius: BorderRadius.circular(
                                  AppRadii.pill,
                                ),
                                onTap: app.isDemoMode ||
                                        app.locationAccessStatus.needsUserAction
                                    ? () => _handleGpsPillTap(app, mapState)
                                    : null,
                                child: StatusPill(
                                  icon: !app.isDemoMode &&
                                          app.locationAccessStatus
                                              .needsUserAction
                                      ? Icons.location_off_rounded
                                      : Icons.my_location_rounded,
                                  label: !app.isDemoMode &&
                                          app.locationAccessStatus
                                              .needsUserAction
                                      ? '${app.locationAccessStatus.labelZh}（點此開啟）'
                                      : '${gps.source.labelZh} (${gps.quality.labelZh})',
                                  color: !app.isDemoMode &&
                                          app.locationAccessStatus
                                              .needsUserAction
                                      ? context.hudColors.danger
                                      : gps.quality.score >= 3
                                      ? context.hudColors.success
                                      : (gps.quality.score >= 1
                                            ? context.hudColors.warning
                                            : context.hudColors.danger),
                                ),
                              ),
                              if (app.isDemoMode) ...[
                                const SizedBox(width: 6),
                                PopupMenuButton<PlaceSearchResult>(
                                  tooltip: '選擇範例地點',
                                  onSelected: routingCtrl.startInAppNavigation,
                                  itemBuilder: (_) => [
                                    for (final place
                                        in GoogleMapsService.demoTaiwanPlaces
                                            .take(5))
                                      PopupMenuItem(
                                        value: place,
                                        child: Text(place.name),
                                      ),
                                  ],
                                  child: Semantics(
                                    button: true,
                                    label: '範例地點',
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 11,
                                        vertical: 6,
                                      ),
                                      decoration: BoxDecoration(
                                        color: Theme.of(
                                          context,
                                        ).colorScheme.surface,
                                        borderRadius: BorderRadius.circular(
                                          AppRadii.pill,
                                        ),
                                        border: Border.all(
                                          color: Theme.of(context).dividerColor,
                                        ),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(
                                            Icons.place_outlined,
                                            size: 15,
                                            color: context.hudColors.info,
                                          ),
                                          const SizedBox(width: 4),
                                          Text(
                                            '範例地點',
                                            style: TextStyle(
                                              fontSize: 12,
                                              fontWeight: FontWeight.w700,
                                              color: Theme.of(
                                                context,
                                              ).colorScheme.onSurface,
                                            ),
                                          ),
                                          Icon(
                                            Icons.arrow_drop_down,
                                            size: 18,
                                            color: Theme.of(
                                              context,
                                            ).colorScheme.onSurfaceVariant,
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                              if (!isWideDesktop &&
                                  isMacDesktop &&
                                  mapState.availableEngines.length > 1) ...[
                                const SizedBox(width: 6),
                                _buildEngineSwitcherPill(context, mapState),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),

          // 2b. macOS 寬視窗右上角：Google Maps ↔ Apple 地圖 一鍵自由切換膠囊
          if (isWideDesktop && mapState.availableEngines.length > 1)
            Positioned(
              top: 12,
              right: 16,
              child: SafeArea(
                bottom: false,
                child: _buildEngineSwitcherPill(context, mapState),
              ),
            ),

          // 3. 地圖控制與目前路線（寬視窗下路線／插針卡置於左下、工具列置於右下，不橫跨畫面）
          Positioned(
            left: 12,
            right: 12,
            bottom: 12,
            child: isWideDesktop
                ? Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 404),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (mapState.showOledPreview &&
                                (nav.isNavigating || app.oledFrame != null)) ...[
                              Align(
                                alignment: Alignment.centerLeft,
                                child: ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxWidth: 265,
                                  ),
                                  child: OledMirrorWidget(
                                    frame: app.oledFrame,
                                    isConnected: app.ble.isConnected,
                                    isDataStale: app.ble.isDataStale,
                                    isDemo: app.isDemoMode,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 8),
                            ],
                            if (mapState.pinnedPoint != null &&
                                nav.activeRoute == null &&
                                !routing.isComputingRoute)
                              _buildPinnedPointPanel(
                                context,
                                mapState.pinnedPoint!,
                                displayLoc,
                                routingCtrl,
                                mapCtrl,
                              ),
                            if (nav.activeRoute != null)
                              _buildRoutePanel(context, nav, routingCtrl),
                          ],
                        ),
                      ),
                      const Spacer(),
                      _buildMapControls(
                        context,
                        app,
                        mapState,
                        nav,
                        displayLoc,
                        isMacDesktop: true,
                      ),
                    ],
                  )
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          if (mapState.showOledPreview &&
                              (nav.isNavigating || app.oledFrame != null))
                            Flexible(
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxWidth: 255,
                                ),
                                child: OledMirrorWidget(
                                  frame: app.oledFrame,
                                  isConnected: app.ble.isConnected,
                                  isDataStale: app.ble.isDataStale,
                                  isDemo: app.isDemoMode,
                                ),
                              ),
                            )
                          else
                            const Spacer(),
                          const SizedBox(width: 10),
                          _buildMapControls(
                            context,
                            app,
                            mapState,
                            nav,
                            displayLoc,
                            isMacDesktop: isMacDesktop,
                          ),
                        ],
                      ),
                      if (mapState.pinnedPoint != null &&
                          nav.activeRoute == null &&
                          !routing.isComputingRoute) ...[
                        const SizedBox(height: 8),
                        _buildPinnedPointPanel(
                          context,
                          mapState.pinnedPoint!,
                          displayLoc,
                          routingCtrl,
                          mapCtrl,
                        ),
                      ],
                      if (nav.activeRoute != null) ...[
                        const SizedBox(height: 8),
                        _buildRoutePanel(context, nav, routingCtrl),
                      ],
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  void _onMapTap(GeoPoint point) {
    _cameraIntent++;
    FocusManager.instance.primaryFocus?.unfocus();
    unawaited(ref.read(routingProvider.notifier).startNavigationFromMap(point));
  }

  void _onMapMove() {
    if (_locating) _cameraIntent++;
    ref.read(mapProvider.notifier).setFollowUser(false);
  }

  void _onMapPin(GeoPoint point) {
    final routing = ref.read(routingProvider);
    if (routing.isComputingRoute || routing.snapshot.activeRoute != null) {
      return;
    }
    _cameraIntent++;
    FocusManager.instance.primaryFocus?.unfocus();
    ref.read(mapProvider.notifier).setPinnedPoint(point);
  }

  Widget _buildMapLayer(
    BuildContext context,
    HelmetAppState app,
    MapViewState mapState,
    GeoPoint? loc,
    NavigationSnapshot nav,
    bool isDark,
    bool isWidgetTest,
    bool showUserLocation,
  ) {
    if (isWidgetTest) {
      return ColoredBox(color: isDark ? AppColors.darkBg : AppColors.lightBg);
    }
    if (mapState.engine == NativeMapEngine.appleMapKit &&
        AppleMapKitService.isSupported) {
      if (nav.activeRoute?.isGoogleRoute == true) {
        return Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: HudEmptyState(
              icon: Icons.alt_route_rounded,
              title: '目前為 Google 路線',
              detail: 'Apple 地圖無法直接疊加 Google 專屬路線，可改以 Apple 地圖重算此目的地或切回 Google Maps。',
              action: Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  FilledButton.icon(
                    onPressed: () => ref
                        .read(routingProvider.notifier)
                        .recomputeActiveRouteForCurrentEngine(),
                    icon: const Icon(Icons.refresh_rounded, size: 17),
                    label: const Text('以 Apple 地圖重算'),
                  ),
                  if (mapState.availableEngines.contains(
                    NativeMapEngine.googleMaps,
                  ))
                    OutlinedButton.icon(
                      onPressed: () =>
                          _selectMapEngine(NativeMapEngine.googleMaps),
                      icon: const Icon(Icons.map_outlined, size: 17),
                      label: const Text('Google Maps 路線地圖'),
                    ),
                ],
              ),
            ),
          ),
        );
      }
      return _buildNativeAppleMap(mapState, loc, isDark, nav, showUserLocation);
    }
    if (mapState.usesOpenStreetMap) {
      final hasBottomCard = nav.activeRoute != null || mapState.pinnedPoint != null;
      final hasOledOverlay =
          mapState.showOledPreview &&
          (nav.isNavigating || ref.read(helmetAppProvider).oledFrame != null);
      final bottomOverlayHeight =
          (hasBottomCard ? 104.0 : 12.0) + (hasOledOverlay ? 148.0 : 0.0);
      return OpenStreetMapView(
        key: _openStreetMapKey,
        location: loc,
        pinnedPoint: mapState.pinnedPoint,
        route: nav.activeRoute,
        followUser: mapState.followUser,
        bottomOverlayHeight: bottomOverlayHeight,
        onTap: _onMapTap,
        onLongPress: _onMapPin,
        onUserMove: _onMapMove,
      );
    }
    if (mapState.usesMacGoogleMap) {
      final hasKey =
          DeviceManager.nativeMapsSdkConfigured || app.settings.hasGoogleApiKey;
      if (!hasKey) {
        return _buildMacGoogleMissingKeyCard(context, isDark, mapState);
      }
      return _buildNativeMacGoogleMap(context, app, mapState, loc, isDark, nav);
    }
    if (!DeviceManager.nativeMapsSdkConfigured) {
      final scheme = Theme.of(context).colorScheme;
      return Container(
        color: isDark ? AppColors.darkBg : AppColors.lightBg,
        alignment: Alignment.center,
        padding: const EdgeInsets.fromLTRB(24, 150, 24, 245),
        child: SingleChildScrollView(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 320),
              child: HudEmptyState(
                icon: Icons.map_outlined,
                title: '尚未配置 Google 地圖金鑰',
                detail: '請前往設定填入本機金鑰，或使用範例地點預覽導航與 OLED 同步。',
                action: FilledButton.tonalIcon(
                  onPressed: widget.onOpenSettings,
                  style: FilledButton.styleFrom(
                    backgroundColor: scheme.primaryContainer,
                    foregroundColor: scheme.onPrimaryContainer,
                  ),
                  icon: const Icon(Icons.key_rounded, size: 17),
                  label: const Text('前往設定'),
                ),
              ),
            ),
          ),
        ),
      );
    }
    return _buildNativeGoogleMap(context, mapState, loc, nav, showUserLocation);
  }

  Widget _buildMacGoogleMissingKeyCard(
    BuildContext context,
    bool isDark,
    MapViewState mapState,
  ) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      color: isDark ? AppColors.darkBg : AppColors.lightBg,
      alignment: Alignment.center,
      padding: const EdgeInsets.all(24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 400),
        child: HudEmptyState(
          icon: Icons.map_outlined,
          title: '尚未設定 Google Maps 金鑰',
          detail: '填入本機 Google Maps API 金鑰即可啟用內嵌 Google Maps，或立即切換至免金鑰 Apple 地圖。',
          action: Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.center,
            children: [
              if (mapState.availableEngines.contains(
                NativeMapEngine.appleMapKit,
              ))
                FilledButton.icon(
                  onPressed: () =>
                      _selectMapEngine(NativeMapEngine.appleMapKit),
                  icon: const Icon(Icons.explore_outlined, size: 17),
                  label: const Text('切換 Apple 地圖'),
                ),
              if (mapState.availableEngines.contains(
                NativeMapEngine.openStreetMap,
              ))
                OutlinedButton.icon(
                  onPressed: () =>
                      _selectMapEngine(NativeMapEngine.openStreetMap),
                  icon: const Icon(Icons.map_outlined, size: 17),
                  label: const Text('切換 OpenStreetMap'),
                ),
              FilledButton.tonalIcon(
                onPressed: widget.onOpenSettings,
                style: FilledButton.styleFrom(
                  backgroundColor: scheme.primaryContainer,
                  foregroundColor: scheme.onPrimaryContainer,
                ),
                icon: const Icon(Icons.key_rounded, size: 17),
                label: const Text('前往設定金鑰'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildNativeMacGoogleMap(
    BuildContext context,
    HelmetAppState app,
    MapViewState mapState,
    GeoPoint? loc,
    bool isDark,
    NavigationSnapshot nav,
  ) {
    final gen = mapState.googleMapGeneration;
    final mapError = mapState.googleMapError;
    if (mapError != null) {
      final isApiNotActivated = mapError.contains('Maps JavaScript API');
      return Container(
        color: isDark ? AppColors.darkBg : AppColors.lightBg,
        alignment: Alignment.center,
        padding: const EdgeInsets.fromLTRB(24, 120, 24, 100),
        child: SingleChildScrollView(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: HudEmptyState(
                icon: Icons.warning_amber_rounded,
                iconColor: context.hudColors.warning,
                title: isApiNotActivated
                    ? '尚未啟用 Maps JavaScript API'
                    : 'Google Maps 暫時無法載入',
                detail: mapError,
                action: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  alignment: WrapAlignment.center,
                  children: [
                    FilledButton.icon(
                      onPressed: () =>
                          _selectMapEngine(NativeMapEngine.appleMapKit),
                      icon: const Icon(Icons.explore_outlined, size: 17),
                      label: const Text('改用免金鑰 Apple 地圖'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () =>
                          _selectMapEngine(NativeMapEngine.openStreetMap),
                      icon: const Icon(Icons.map_outlined, size: 17),
                      label: const Text('改用 OpenStreetMap'),
                    ),
                    if (isApiNotActivated)
                      FilledButton.tonalIcon(
                        onPressed: () => unawaited(
                          launchUrl(
                            Uri.parse(
                              'https://console.cloud.google.com/apis/library/maps-backend.googleapis.com',
                            ),
                            mode: LaunchMode.externalApplication,
                          ),
                        ),
                        icon: const Icon(Icons.open_in_new_rounded, size: 16),
                        label: const Text('前往 Google Cloud 啟用'),
                      ),
                    OutlinedButton.icon(
                      onPressed: () {
                        _clearMapControllersBeforeSwitch();
                        ref
                            .read(mapProvider.notifier)
                            .refreshNativeMapsAvailability();
                      },
                      icon: const Icon(Icons.refresh_rounded, size: 17),
                      label: const Text('重試'),
                    ),
                    TextButton.icon(
                      onPressed: widget.onOpenSettings,
                      icon: const Icon(Icons.key_rounded, size: 16),
                      label: const Text('檢查金鑰'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    return AppKitView(
      key: ValueKey('mac_google_map_$gen'),
      viewType: 'tw.smarthelmet.hud/macos_google_map_view',
      creationParams: <String, dynamic>{
        'lat': loc?.lat ?? 25.033964,
        'lng': loc?.lng ?? 121.564468,
        'isDark': isDark,
        'showTraffic': mapState.showTraffic,
        'isHybrid': mapState.layerStyle == MapLayerStyle.hybrid,
        'apiKey': app.settings.googleApiKey,
      },
      creationParamsCodec: const StandardMessageCodec(),
      onPlatformViewCreated: (viewId) {
        final curMap = ref.read(mapProvider);
        if (!mounted ||
            !curMap.usesMacGoogleMap ||
            gen != curMap.googleMapGeneration) {
          return;
        }
        final ch = MethodChannel('tw.smarthelmet.hud/macos_google_map_$viewId');
        ch.setMethodCallHandler((call) async {
          if (!mounted || gen != ref.read(mapProvider).googleMapGeneration) {
            return;
          }
          if (call.method == 'onReady') {
            ref.read(mapProvider.notifier).setGoogleMapError(null);
          } else if (call.method == 'onUserDrag') {
            _onMapMove();
          } else if (call.method == 'onLoadError') {
            final msg = (call.arguments is Map)
                ? (call.arguments['message'] as String?)
                : null;
            _macGoogleMapChannel?.setMethodCallHandler(null);
            _macGoogleMapChannel = null;
            ref
                .read(mapProvider.notifier)
                .setGoogleMapError(msg ?? 'Google Maps 載入失敗，可暫時切換至 Apple 地圖');
          } else if (call.arguments case {
            'lat': final num lat,
            'lng': final num lng,
          }) {
            final point = GeoPoint(lat.toDouble(), lng.toDouble());
            if (call.method == 'onTap') {
              _onMapTap(point);
            } else if (call.method == 'onLongPress') {
              _onMapPin(point);
            }
          }
        });
        _macGoogleMapChannel?.setMethodCallHandler(null);
        _macGoogleMapChannel = ch;
        _lastMacGoogleStateKey = null;
        _syncMacGoogleMapState(
          mapState: curMap,
          isDark: isDark,
          loc: loc,
          nav: nav,
          apiKey: ref.read(helmetAppProvider).settings.googleApiKey,
        );
      },
    );
  }

  Widget _buildNativeAppleMap(
    MapViewState mapState,
    GeoPoint? loc,
    bool isDark,
    NavigationSnapshot nav,
    bool showUserLocation,
  ) {
    final gen = mapState.appleMapGeneration;
    final creationParams = <String, dynamic>{
      'lat': loc?.lat ?? 25.033964,
      'lng': loc?.lng ?? 121.564468,
      'isDark': isDark,
      'showUserLocation': showUserLocation,
      'showTraffic': mapState.showTraffic,
      'isHybrid': mapState.layerStyle == MapLayerStyle.hybrid,
    };
    void onCreated(int viewId) {
      final curMap = ref.read(mapProvider);
      if (!mounted ||
          curMap.engine != NativeMapEngine.appleMapKit ||
          gen != curMap.appleMapGeneration) {
        return;
      }
      final ch = MethodChannel('tw.smarthelmet.hud/apple_map_$viewId');
      ch.setMethodCallHandler((call) async {
        if (!mounted || gen != ref.read(mapProvider).appleMapGeneration) {
          return;
        }
        if (call.method == 'onUserDrag') {
          _onMapMove();
        } else if (call.arguments case {
          'lat': final num lat,
          'lng': final num lng,
        }) {
          final point = GeoPoint(lat.toDouble(), lng.toDouble());
          if (call.method == 'onTap') {
            _onMapTap(point);
          } else if (call.method == 'onLongPress') {
            _onMapPin(point);
          }
        }
      });
      _appleMapChannel?.setMethodCallHandler(null);
      _appleMapChannel = ch;
      _lastAppleStateKey = null;
      final curApp = ref.read(helmetAppProvider);
      final curShowLoc =
          curApp.shouldEnableMapUserLocation &&
          curApp.locationSession != LocationSession.off &&
          curApp.locationAccessStatus == LocationAccessStatus.ready;
      _syncAppleMapState(
        mapState: curMap,
        isDark: isDark,
        loc: loc,
        nav: nav,
        showUserLocation: curShowLoc,
        hideRiderPin:
            curShowLoc &&
            curApp.gpsState.source == ActiveGpsSource.phoneFallback,
      );
    }

    if (defaultTargetPlatform == TargetPlatform.macOS) {
      return AppKitView(
        key: ValueKey('mac_apple_map_$gen'),
        viewType: 'tw.smarthelmet.hud/apple_map_view',
        creationParams: creationParams,
        creationParamsCodec: const StandardMessageCodec(),
        onPlatformViewCreated: onCreated,
      );
    }
    return UiKitView(
      key: ValueKey('apple_map_$gen'),
      viewType: 'tw.smarthelmet.hud/apple_map_view',
      creationParams: creationParams,
      creationParamsCodec: const StandardMessageCodec(),
      onPlatformViewCreated: onCreated,
    );
  }

  Widget _buildNativeGoogleMap(
    BuildContext context,
    MapViewState mapState,
    GeoPoint? loc,
    NavigationSnapshot nav,
    bool showUserLocation,
  ) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final gen = mapState.googleMapGeneration;
    final center = loc != null
        ? LatLng(loc.lat, loc.lng)
        : const LatLng(25.033964, 121.564468);

    final markers = <Marker>{};
    final app = ref.read(helmetAppProvider);
    final useNativeBlueDot =
        showUserLocation && app.gpsState.source == ActiveGpsSource.phoneFallback;
    if (loc != null && !useNativeBlueDot) {
      markers.add(
        Marker(
          markerId: const MarkerId('rider'),
          position: LatLng(loc.lat, loc.lng),
          icon: BitmapDescriptor.defaultMarkerWithHue(
            BitmapDescriptor.hueAzure,
          ),
          infoWindow: InfoWindow(title: app.gpsState.source.labelZh),
        ),
      );
    }
    if (mapState.pinnedPoint != null && nav.activeRoute == null) {
      final p = mapState.pinnedPoint!;
      markers.add(
        Marker(
          markerId: const MarkerId('pinned_target'),
          position: LatLng(p.lat, p.lng),
          icon: BitmapDescriptor.defaultMarkerWithHue(
            BitmapDescriptor.hueViolet,
          ),
          infoWindow: const InfoWindow(title: '地圖選取位置'),
        ),
      );
    }
    if (nav.activeRoute != null) {
      final d = nav.activeRoute!.destination;
      markers.add(
        Marker(
          markerId: const MarkerId('destination'),
          position: LatLng(d.lat, d.lng),
          infoWindow: InfoWindow(title: nav.activeRoute!.destinationName),
        ),
      );
    }

    final polylines = <Polyline>{};
    if (nav.activeRoute != null) {
      polylines.add(
        Polyline(
          polylineId: const PolylineId('active_route'),
          color: nav.activeRoute!.isVerifiedTwoWheeler
              ? context.hudColors.info
              : context.hudColors.warning,
          width: 6,
          jointType: JointType.round,
          startCap: Cap.roundCap,
          endCap: Cap.roundCap,
          points: nav.activeRoute!.overviewPolyline
              .map((p) => LatLng(p.lat, p.lng))
              .toList(),
        ),
      );
    }

    return GoogleMap(
      key: ValueKey('google_map_$gen'),
      initialCameraPosition: CameraPosition(target: center, zoom: 16.0),
      mapType: mapState.layerStyle == MapLayerStyle.hybrid
          ? MapType.hybrid
          : MapType.normal,
      style: isDark && mapState.layerStyle == MapLayerStyle.standard
          ? _darkAutomotiveMapStyle
          : null,
      padding: EdgeInsets.only(
        top: nav.isNavigating ? 175 : 124,
        bottom: nav.activeRoute != null || mapState.pinnedPoint != null
            ? 125
            : 24,
      ),
      myLocationEnabled: showUserLocation,
      myLocationButtonEnabled: false,
      zoomControlsEnabled: false,
      compassEnabled: true,
      rotateGesturesEnabled: true,
      tiltGesturesEnabled: true,
      trafficEnabled: mapState.showTraffic,
      markers: markers,
      polylines: polylines,
      onLongPress: (latLng) =>
          _onMapPin(GeoPoint(latLng.latitude, latLng.longitude)),
      onTap: (latLng) {
        if (mounted && gen == ref.read(mapProvider).googleMapGeneration) {
          _onMapTap(GeoPoint(latLng.latitude, latLng.longitude));
        }
      },
      onMapCreated: (controller) {
        final curMap = ref.read(mapProvider);
        if (!mounted ||
            curMap.engine != NativeMapEngine.googleMaps ||
            gen != curMap.googleMapGeneration) {
          return;
        }
        _gmapCtrl = controller;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted ||
              _gmapCtrl != controller ||
              gen != ref.read(mapProvider).googleMapGeneration) {
            return;
          }
          final latestNav = ref.read(routingProvider).snapshot;
          final latestLoc =
              latestNav.matchedLocation ??
              ref.read(helmetAppProvider).gpsState.location;
          if (latestNav.activeRoute != null) {
            _lastFittedRouteIdentity = identityHashCode(latestNav.activeRoute!);
            _fitRouteOverview(latestNav.activeRoute!, latestLoc);
          } else if (latestLoc != null) {
            _moveCameraToPoint(latestLoc, ref.read(mapProvider));
          }
        });
      },
      onCameraMoveStarted: () {
        if (mounted &&
            gen == ref.read(mapProvider).googleMapGeneration &&
            !_programmaticMove) {
          _onMapMove();
        }
      },
    );
  }

  Widget _buildEngineSwitcherPill(
    BuildContext context,
    MapViewState mapState,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final colors = context.hudColors;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    final compactLabels = MediaQuery.sizeOf(context).width < 520;
    String chipLabel(NativeMapEngine engine) {
      if (!compactLabels) return engine.labelZh;
      return switch (engine) {
        NativeMapEngine.googleMaps => 'Google',
        NativeMapEngine.appleMapKit => 'Apple',
        NativeMapEngine.openStreetMap => 'OSM',
      };
    }

    Widget chip(NativeMapEngine engine, IconData icon) {
      final selected = mapState.engine == engine;
      return InkWell(
        borderRadius: BorderRadius.circular(AppRadii.pill),
        onTap: () => _selectMapEngine(engine),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: EdgeInsets.symmetric(
            horizontal: compactLabels ? 9 : 12,
            vertical: 7,
          ),
          decoration: BoxDecoration(
            color: selected ? colors.info : Colors.transparent,
            borderRadius: BorderRadius.circular(AppRadii.pill),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 15,
                color: selected ? colors.onInfo : scheme.onSurfaceVariant,
              ),
              const SizedBox(width: 4),
              Text(
                chipLabel(engine),
                style: TextStyle(
                  fontSize: compactLabels ? 12 : 12.5,
                  fontWeight: FontWeight.w800,
                  color: selected ? colors.onInfo : scheme.onSurface,
                ),
              ),
            ],
          ),
        ),
      );
    }

    IconData iconFor(NativeMapEngine engine) => switch (engine) {
      NativeMapEngine.googleMaps => Icons.public_rounded,
      NativeMapEngine.appleMapKit => Icons.explore_rounded,
      NativeMapEngine.openStreetMap => Icons.map_outlined,
    };

    final engines = mapState.availableEngines;
    return Material(
      elevation: isDark ? 4 : 2,
      color: scheme.surface.withValues(alpha: 0.96),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadii.pill),
        side: BorderSide(color: scheme.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.all(3),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (int i = 0; i < engines.length; i++) ...[
                if (i > 0) const SizedBox(width: 2),
                chip(engines[i], iconFor(engines[i])),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSearchBar(
    BuildContext context,
    RoutingState routing,
    RoutingController routingCtrl, {
    bool isMacDesktop = false,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      decoration: BoxDecoration(
        color: scheme.surface.withValues(alpha: 0.98),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: scheme.outlineVariant),
        boxShadow: [
          BoxShadow(
            color: isDark
                ? Colors.black.withValues(alpha: 0.30)
                : const Color(0x140F2238),
            blurRadius: 16,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        children: [
          const SizedBox(width: 14),
          Icon(Icons.search_rounded, color: context.hudColors.info, size: 22),
          const SizedBox(width: 8),
          Expanded(
            child: TextField(
              controller: _searchCtrl,
              focusNode: _searchFocusNode,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                hintText: isMacDesktop
                    ? '搜尋地點（左鍵導航 · 右鍵插針）'
                    : '搜尋或點地圖導航',
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                filled: false,
                contentPadding: const EdgeInsets.symmetric(vertical: 14),
              ),
              textInputAction: TextInputAction.search,
              onSubmitted: routingCtrl.searchDestination,
            ),
          ),
          if (_searchCtrl.text.isNotEmpty && !routing.isSearching)
            IconButton(
              tooltip: '清除搜尋',
              icon: Icon(
                Icons.close_rounded,
                size: 19,
                color: scheme.onSurfaceVariant,
              ),
              onPressed: () {
                _searchCtrl.clear();
                routingCtrl.clearSearch();
                setState(() {});
              },
            ),
          if (routing.isSearching || routing.isComputingRoute)
            const Padding(
              padding: EdgeInsets.all(13),
              child: SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2.2),
              ),
            )
          else
            IconButton(
              tooltip: '搜尋目的地',
              icon: Icon(
                Icons.arrow_forward_rounded,
                color: context.hudColors.info,
              ),
              onPressed: () => routingCtrl.searchDestination(_searchCtrl.text),
            ),
        ],
      ),
    );
  }

  Widget _buildTurnInstructionBanner(
    BuildContext context,
    NavigationSnapshot nav,
    HelmetAppState app,
  ) {
    final isArrived = nav.navState == HelmetNavState.arrived;
    final isOffRoute = nav.navState == HelmetNavState.offRoute;
    final route = nav.activeRoute;
    final colors = context.hudColors;
    final (accent, gradStart, gradEnd) = isArrived
        ? (colors.success, colors.successStart, colors.successEnd)
        : isOffRoute || nav.sharpCurveAhead || nav.guidancePaused
        ? (colors.warning, colors.warningStart, colors.warningEnd)
        : (colors.info, colors.heroStart, colors.heroEnd);
    final onAccent = colors.onInfo;
    final needsNotice =
        route != null && route.complianceMode.requiresComplianceBanner;

    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [gradStart, gradEnd],
        ),
        borderRadius: BorderRadius.circular(AppRadii.card),
        boxShadow: [
          BoxShadow(
            color: accent.withValues(alpha: 0.30),
            blurRadius: 20,
            offset: const Offset(0, 7),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 主轉向區：超大距離 + 方向動作 + 精簡路名
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
            child: Row(
              children: [
                Container(
                  width: 58,
                  height: 58,
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.17),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Icon(
                    nav.guidancePaused
                        ? Icons.pause_rounded
                        : _maneuverIcon(nav.nextManeuver),
                    color: onAccent,
                    size: 36,
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (isArrived)
                        Text(
                          '已抵達目的地',
                          style: TextStyle(
                            color: onAccent,
                            fontSize: 22,
                            fontWeight: FontWeight.w900,
                          ),
                        )
                      else if (nav.guidancePaused)
                        Text(
                          '導航暫停 · 等待定位',
                          style: TextStyle(
                            color: onAccent,
                            fontSize: 20,
                            fontWeight: FontWeight.w900,
                          ),
                        )
                      else
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.baseline,
                          textBaseline: TextBaseline.alphabetic,
                          children: [
                            Flexible(
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.centerLeft,
                                child: Text(
                                  GeoUtils.formatDistance(
                                    nav.distanceToNextTurnMeters,
                                  ),
                                  maxLines: 1,
                                  style: TextStyle(
                                    color: onAccent,
                                    fontSize: 28,
                                    fontWeight: FontWeight.w900,
                                    height: 1.0,
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              nav.nextManeuver.labelZh,
                              style: TextStyle(
                                color: onAccent.withValues(alpha: 0.95),
                                fontSize: 17,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ],
                        ),
                      const SizedBox(height: 4),
                      Text(
                        nav.nextInstructionText,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: onAccent.withValues(alpha: 0.88),
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),

          // 次級資訊條：OLED 同步狀態 + 路線來源合規（點擊詳情）+ 急彎／測試重算
          Container(
            color: Colors.black.withValues(alpha: 0.14),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                _bannerChip(
                  icon: nav.syncedToOled
                      ? Icons.check_circle_outline
                      : Icons.sync_problem,
                  label: nav.syncedToOled
                      ? 'OLED 已同步'
                      : (app.isLinkActive ? '同步 OLED 中' : '未連安全帽'),
                  fg: onAccent,
                ),
                if (needsNotice)
                  InkWell(
                    borderRadius: BorderRadius.circular(AppRadii.pill),
                    onTap: () => showDialog<void>(
                      context: context,
                      builder: (context) => AlertDialog(
                        title: const Text('路線說明'),
                        content: Text(
                          route.complianceWarning ??
                              route.complianceMode.labelZh,
                        ),
                        scrollable: true,
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(context),
                            child: const Text('關閉'),
                          ),
                        ],
                      ),
                    ),
                    child: _bannerChip(
                      icon: Icons.info_outline,
                      label: route.complianceMode.shortLabelZh,
                      fg: onAccent,
                      highlighted: true,
                    ),
                  ),
                if (nav.sharpCurveAhead)
                  _bannerChip(
                    icon: Icons.turn_sharp_right,
                    label: '前方急彎 ${nav.upcomingCurveAngleDeg?.round() ?? 45}°',
                    fg: onAccent,
                    highlighted: true,
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _bannerChip({
    required IconData icon,
    required String label,
    required Color fg,
    bool highlighted = false,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: highlighted ? 0.22 : 0.12),
        borderRadius: BorderRadius.circular(AppRadii.pill),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13.5, color: fg),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: fg,
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMapControls(
    BuildContext context,
    HelmetAppState app,
    MapViewState mapState,
    NavigationSnapshot nav,
    GeoPoint? location, {
    bool isMacDesktop = false,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final mapCtrl = ref.read(mapProvider.notifier);
    final routingCtrl = ref.read(routingProvider.notifier);
    final route = nav.activeRoute;
    final parking = app.latestParkingSpot;
    final canFitRoute =
        route != null &&
        !(mapState.engine == NativeMapEngine.appleMapKit && route.isGoogleRoute);

    return Material(
      elevation: 2,
      color: scheme.surface.withValues(alpha: 0.97),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: scheme.outlineVariant),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (isMacDesktop) ...[
            IconButton(
              tooltip: '放大地圖',
              icon: const Icon(Icons.add_rounded),
              onPressed: () => _zoomByDelta(1),
            ),
            const SizedBox(width: 32, child: Divider(height: 1)),
            IconButton(
              tooltip: '縮小地圖',
              icon: const Icon(Icons.remove_rounded),
              onPressed: () => _zoomByDelta(-1),
            ),
            const SizedBox(width: 32, child: Divider(height: 1)),
            if (canFitRoute) ...[
              IconButton(
                tooltip: '全覽路線',
                icon: const Icon(Icons.fit_screen_rounded),
                onPressed: () => _fitRouteOverview(route, location),
              ),
              const SizedBox(width: 32, child: Divider(height: 1)),
            ],
            IconButton(
              tooltip: mapState.layerStyle == MapLayerStyle.hybrid
                  ? '切換標準地圖'
                  : '切換衛星混合圖',
              icon: Icon(
                mapState.layerStyle == MapLayerStyle.hybrid
                    ? Icons.layers_rounded
                    : Icons.layers_outlined,
              ),
              color: mapState.layerStyle == MapLayerStyle.hybrid
                  ? context.hudColors.info
                  : null,
              onPressed: mapCtrl.toggleLayerStyle,
            ),
            const SizedBox(width: 32, child: Divider(height: 1)),
            IconButton(
              tooltip: mapState.showTraffic ? '關閉即時路況' : '顯示即時路況',
              icon: const Icon(Icons.traffic_rounded),
              color: mapState.showTraffic ? context.hudColors.info : null,
              onPressed: mapCtrl.toggleTraffic,
            ),
            const SizedBox(width: 32, child: Divider(height: 1)),
          ],
          IconButton(
            tooltip: '定位到目前位置',
            icon: _locating
                ? const SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.my_location_rounded),
            color: mapState.followUser ? context.hudColors.info : null,
            onPressed: _locating ? null : _recenterCamera,
          ),
          const SizedBox(width: 32, child: Divider(height: 1)),
          PopupMenuButton<VoidCallback>(
            tooltip: '地圖選項',
            icon: const Icon(Icons.tune_rounded),
            onSelected: (action) => action(),
            itemBuilder: (_) => [
              if (canFitRoute)
                PopupMenuItem(
                  value: () => _fitRouteOverview(route, location),
                  child: const Text('全覽路線'),
                ),
              PopupMenuItem(
                value: () {
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const FocusRidingPage(),
                    ),
                  );
                },
                child: const Text('專注騎乘'),
              ),
              if (mapState.availableEngines.length > 1)
                PopupMenuItem(
                  value: _cycleMapEngine,
                  child: Text(() {
                    final list = mapState.availableEngines;
                    final next =
                        list[(list.indexOf(mapState.engine) + 1) % list.length];
                    return '切換到 ${next.labelZh}';
                  }()),
                ),
              if (route != null && ref.read(crossDeviceSyncProvider).hasPeers) ...[
                PopupMenuItem(
                  value: () => ref
                      .read(crossDeviceSyncProvider.notifier)
                      .pushNavigationToPeers(),
                  child: const Text('推送目前導航至連動裝置'),
                ),
                PopupMenuItem(
                  value: () {
                    ref
                        .read(crossDeviceSyncProvider.notifier)
                        .syncStopNavigationToPeers();
                    unawaited(routingCtrl.stopInAppNavigation());
                  },
                  child: const Text('同步結束全部裝置導航'),
                ),
              ],
              if (!mapState.usesOpenStreetMap) ...[
                _mapToggleOption(
                  label: '即時路況',
                  checked: mapState.showTraffic,
                  onPressed: mapCtrl.toggleTraffic,
                ),
                _mapToggleOption(
                  label: '衛星混合圖',
                  checked: mapState.layerStyle == MapLayerStyle.hybrid,
                  onPressed: mapCtrl.toggleLayerStyle,
                ),
              ],
              _mapToggleOption(
                label: 'OLED 導航鏡像',
                checked: mapState.showOledPreview,
                onPressed: mapCtrl.toggleOledPreview,
              ),
              if (route == null) ...[
                const PopupMenuDivider(),
                if (parking != null)
                  PopupMenuItem(
                    value: () {
                      routingCtrl.startInAppNavigation(
                        PlaceSearchResult(
                          placeId: 'parking_${parking.id ?? 0}',
                          name: '上次停車位置',
                          address: parking.note ?? '本機記憶停車點',
                          location: parking.location,
                          isDemo: parking.isDemo,
                          sourceLabel: '停車記憶',
                        ),
                      );
                    },
                    child: const Text('導航到上次停車位置'),
                  ),
                PopupMenuItem(
                  value: () => routingCtrl.openExternalGoogleMaps(),
                  child: const Text('在 Google Maps 開啟'),
                ),
                if (!kIsWeb && (Platform.isIOS || Platform.isMacOS))
                  PopupMenuItem(
                    value: () => routingCtrl.openExternalAppleMaps(),
                    child: const Text('在 Apple 地圖開啟'),
                  ),
              ] else if (app.isDemoMode && nav.isNavigating) ...[
                const PopupMenuDivider(),
                PopupMenuItem(
                  value: () => routingCtrl.triggerSimulatedOffRoute(),
                  child: const Text('測試偏離重算'),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  PopupMenuItem<VoidCallback> _mapToggleOption({
    required String label,
    required bool checked,
    required VoidCallback onPressed,
  }) {
    return PopupMenuItem(
      value: onPressed,
      child: Semantics(
        checked: checked,
        child: Row(
          children: [
            SizedBox.square(
              dimension: 20,
              child: checked ? const Icon(Icons.check_circle_outline, size: 20) : null,
            ),
            const SizedBox(width: 10),
            Flexible(child: Text(label)),
          ],
        ),
      ),
    );
  }

  Widget _buildPinnedPointPanel(
    BuildContext context,
    GeoPoint point,
    GeoPoint? currentLoc,
    RoutingController routingCtrl,
    MapViewController mapCtrl,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final colors = context.hudColors;
    final distText = currentLoc != null
        ? '直線距離 ${GeoUtils.formatDistance(GeoUtils.distanceMeters(currentLoc, point))}'
        : '${point.lat.toStringAsFixed(5)}, ${point.lng.toStringAsFixed(5)}';
    return HudCard(
      padding: const EdgeInsets.all(13),
      borderColor: colors.accent.withValues(alpha: 0.45),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: colors.accent.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(
                  Icons.push_pin_rounded,
                  size: 18,
                  color: colors.accent,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '地圖選取位置',
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    Text(
                      distText,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: '取消選點',
                onPressed: mapCtrl.clearPinnedPoint,
                icon: const Icon(Icons.close_rounded, size: 19),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                flex: 3,
                child: FilledButton.icon(
                  onPressed: () => routingCtrl.startNavigationFromMap(point),
                  style: FilledButton.styleFrom(
                    backgroundColor: colors.info,
                    foregroundColor: colors.onInfo,
                    minimumSize: const Size(0, 44),
                  ),
                  icon: const Icon(Icons.navigation_rounded, size: 18),
                  label: const Text('開始導航'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                flex: 2,
                child: OutlinedButton.icon(
                  onPressed: () async {
                    await ref
                        .read(helmetAppProvider.notifier)
                        .saveParkingSpotAt(point);
                    mapCtrl.clearPinnedPoint();
                  },
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 44),
                    foregroundColor: scheme.onSurface,
                  ),
                  icon: const Icon(Icons.local_parking_rounded, size: 18),
                  label: const Text('記停車'),
                ),
              ),
            ],
          ),
          if (ref.watch(crossDeviceSyncProvider.select((s) => s.hasPeers))) ...[
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: () {
                final coordinate =
                    '${point.lat.toStringAsFixed(5)}, ${point.lng.toStringAsFixed(5)}';
                ref
                    .read(crossDeviceSyncProvider.notifier)
                    .pushNavigationToPeers(
                      place: PlaceSearchResult(
                        placeId: 'pin_${point.lat}_${point.lng}',
                        name: '地圖選取位置',
                        address: coordinate,
                        location: point,
                        isDemo: ref.read(helmetAppProvider).isDemoMode,
                        sourceLabel: '地圖選點',
                      ),
                    );
              },
              style: OutlinedButton.styleFrom(minimumSize: const Size(0, 40)),
              icon: const Icon(Icons.devices_rounded, size: 16),
              label: const Text('推送此目的地至連動裝置導航'),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildRoutePanel(
    BuildContext context,
    NavigationSnapshot nav,
    RoutingController routingCtrl,
  ) {
    final eta = nav.estimatedArrivalTime;
    final etaLabel = eta == null ? '--:--' : DateFormat('HH:mm').format(eta);
    final arrived = nav.navState == HelmetNavState.arrived;
    final colors = context.hudColors;
    final theme = Theme.of(context);

    return HudCard(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  arrived
                      ? '已抵達目的地'
                      : '${GeoUtils.formatDistance(nav.remainingDistanceMeters)} · 約 ${nav.estimatedTimeRemaining.inMinutes.clamp(1, 999)} 分鐘',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium?.copyWith(
                    color: arrived ? colors.success : colors.info,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                Text(
                  arrived
                      ? nav.activeRoute!.destinationName
                      : '預計 $etaLabel 抵達 · ${nav.activeRoute!.destinationName}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          FilledButton(
            onPressed: routingCtrl.stopInAppNavigation,
            style: FilledButton.styleFrom(
              minimumSize: const Size(0, 48),
              padding: const EdgeInsets.symmetric(horizontal: 16),
              backgroundColor: colors.danger,
              foregroundColor: colors.onDanger,
            ),
            child: const Text('結束導航'),
          ),
        ],
      ),
    );
  }

  IconData _maneuverIcon(NavManeuver m) {
    switch (m) {
      case NavManeuver.left:
        return Icons.turn_left_rounded;
      case NavManeuver.right:
        return Icons.turn_right_rounded;
      case NavManeuver.slightLeft:
        return Icons.turn_slight_left_rounded;
      case NavManeuver.slightRight:
        return Icons.turn_slight_right_rounded;
      case NavManeuver.uTurn:
        return Icons.u_turn_left_rounded;
      case NavManeuver.arrive:
        return Icons.flag_rounded;
      case NavManeuver.straight:
      case NavManeuver.none:
        return Icons.straight_rounded;
    }
  }
}

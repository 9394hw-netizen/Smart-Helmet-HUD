import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/constants/ble_constants.dart';
import '../core/utils/geo_utils.dart';
import '../models/nav_models.dart';
import '../services/location/location_session_manager.dart';
import '../services/maps/google_maps_service.dart';
import '../services/navigation/navigation_service.dart';
import 'helmet_app_provider.dart';
import 'map_provider.dart';

/// 獨立 RoutingProvider 狀態：專職地點搜尋、TWO_WHEELER 合規路線規劃、離線降級與導航進度管理
class RoutingState {
  final NavigationSnapshot snapshot;
  final List<PlaceSearchResult> searchResults;
  final PlaceSearchResult? selectedPlace;
  final bool isSearching;
  final bool isComputingRoute;
  final String? errorMessage;

  const RoutingState({
    this.snapshot = const NavigationSnapshot(),
    this.searchResults = const [],
    this.selectedPlace,
    this.isSearching = false,
    this.isComputingRoute = false,
    this.errorMessage,
  });

  RoutingState copyWith({
    NavigationSnapshot? snapshot,
    List<PlaceSearchResult>? searchResults,
    PlaceSearchResult? selectedPlace,
    bool clearSelectedPlace = false,
    bool? isSearching,
    bool? isComputingRoute,
    String? errorMessage,
    bool clearError = false,
  }) {
    return RoutingState(
      snapshot: snapshot ?? this.snapshot,
      searchResults: searchResults ?? this.searchResults,
      selectedPlace:
          clearSelectedPlace ? null : (selectedPlace ?? this.selectedPlace),
      isSearching: isSearching ?? this.isSearching,
      isComputingRoute: isComputingRoute ?? this.isComputingRoute,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    );
  }
}

class RoutingController extends Notifier<RoutingState> {
  StreamSubscription<NavigationSnapshot>? _navSub;

  GoogleMapsService get _maps => ref.read(googleMapsServiceProvider);
  NavigationService get _nav => ref.read(navigationServiceProvider);
  int _requestGeneration = 0;
  int _searchGeneration = 0;

  @override
  RoutingState build() {
    _navSub?.cancel();
    _navSub = _nav.snapshotStream.listen((snap) {
      state = state.copyWith(snapshot: snap);
    });
    ref.listen(helmetAppProvider.select((app) => app.isDemoMode), (_, _) {
      _requestGeneration++;
      _searchGeneration++;
      state = state.copyWith(
        searchResults: const [],
        clearSelectedPlace: true,
        clearError: true,
        isSearching: false,
        isComputingRoute: false,
      );
    });
    ref.onDispose(() {
      _requestGeneration++;
      _searchGeneration++;
      _navSub?.cancel();
    });
    return RoutingState(snapshot: _nav.snapshot);
  }

  void selectPlace(PlaceSearchResult? place) {
    state = state.copyWith(
      selectedPlace: place,
      clearSelectedPlace: place == null,
    );
  }

  void clearSearch() {
    _searchGeneration++;
    state = state.copyWith(
      searchResults: const [],
      isSearching: false,
      clearError: true,
    );
  }

  Future<void> searchDestination(String query) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      clearSearch();
      return;
    }

    final search = ++_searchGeneration;
    final app = ref.read(helmetAppProvider);
    state = state.copyWith(
      isSearching: true,
      searchResults: const [],
      clearError: true,
    );
    try {
      final results = await _maps.searchPlaces(
        query: trimmed,
        apiKey: app.settings.googleApiKey,
        biasLocation: app.gpsState.location,
        allowDemoFallback: app.isDemoMode,
        preferAppleMapKit:
            ref.read(mapProvider).engine == NativeMapEngine.appleMapKit,
      );
      if (!ref.mounted || search != _searchGeneration) return;
      state = state.copyWith(
        isSearching: false,
        searchResults: results,
        errorMessage: results.isEmpty ? '找不到地點，試試其他關鍵字' : null,
      );
    } catch (_) {
      if (!ref.mounted || search != _searchGeneration) return;
      state = state.copyWith(isSearching: false, errorMessage: '搜尋失敗，請重試');
    }
  }

  Future<bool> startNavigationFromMap(GeoPoint point) async {
    if (!point.isValid ||
        state.isComputingRoute ||
        _nav.snapshot.activeRoute != null) {
      return false;
    }
    final map = ref.read(mapProvider.notifier);
    final isDemo = ref.read(helmetAppProvider).isDemoMode;
    final coordinate =
        '${point.lat.toStringAsFixed(5)}, ${point.lng.toStringAsFixed(5)}';
    map.setPinnedPoint(point);
    final started = await startInAppNavigation(
      PlaceSearchResult(
        placeId: 'map_${point.lat}_${point.lng}',
        name: '地圖選取位置',
        address: coordinate,
        location: point,
        isDemo: isDemo,
        sourceLabel: '地圖選點',
      ),
      allowGoogleRoutes:
          ref.read(mapProvider).engine == NativeMapEngine.googleMaps,
    );
    if (started &&
        ref.mounted &&
        identical(ref.read(mapProvider).pinnedPoint, point)) {
      map.clearPinnedPoint();
    }
    return started;
  }

  /// 啟動 App 內路線導航：優先 Google TWO_WHEELER，無定位時先主動抓取一次手機即時定位，無網路時採合法離線降級
  Future<bool> startInAppNavigation(
    PlaceSearchResult place, {
    bool? allowGoogleRoutes,
  }) async {
    final request = ++_requestGeneration;
    final mapState = ref.read(mapProvider);
    final effectiveAllowGoogle =
        allowGoogleRoutes ??
        (mapState.engine == NativeMapEngine.googleMaps &&
            !mapState.usesOpenStreetMap);
    final requestGoogleRoutes =
        effectiveAllowGoogle && !mapState.usesOpenStreetMap;
    clearSearch();
    var app = ref.read(helmetAppProvider);
    if (!app.isDemoMode && place.isDemo) {
      state = state.copyWith(
        clearSelectedPlace: true,
        isComputingRoute: false,
        errorMessage: '請重新搜尋實際目的地',
      );
      return false;
    }
    final appCtrl = ref.read(helmetAppProvider.notifier);
    // 無時間限制導航：只要已有合法定位座標即可直接規劃起點，不因靜止超過數秒或數分鐘被拒用
    final hasValidFix =
        app.gpsState.quality.score >= GpsQualityGrade.poor.score &&
        !app.gpsState.rejectedJump;
    GeoPoint? origin =
        (hasValidFix ? app.gpsState.location : null) ??
        (!app.isDemoMode ? app.phoneFix?.location : null) ??
        (app.isDemoMode ? const GeoPoint(25.033964, 121.564468) : null);

    // 實體模式尚未取得定位時，主動要求權限並單次抓取即時手機定位，不直接拒絕導航
    if (origin == null && !app.isDemoMode) {
      state = state.copyWith(
        selectedPlace: place,
        isComputingRoute: true,
        searchResults: const [],
        clearError: true,
      );
      origin = await appCtrl.requestImmediatePhoneLocation();
      if (!ref.mounted || request != _requestGeneration) return false;
      app = ref.read(helmetAppProvider);
    }

    if (origin == null) {
      final reason = switch (app.locationAccessStatus) {
        LocationAccessStatus.serviceDisabled => '請先開啟手機定位服務後再開始導航',
        LocationAccessStatus.deniedForever => '定位權限遭拒，請點上方定位標籤至系統設定開啟',
        LocationAccessStatus.denied => '尚未授予定位權限，請允許定位後再試',
        _ => '尚未取得 GPS 定位，請移至訊號較佳處後再試',
      };
      state = state.copyWith(
        isComputingRoute: false,
        errorMessage: reason,
      );
      return false;
    }

    state = state.copyWith(
      selectedPlace: place,
      isComputingRoute: true,
      searchResults: const [],
      clearError: true,
    );

    try {
      NavRoute route;
      try {
        route = await _maps.computeRoute(
          origin: origin,
          destination: place.location,
          destinationName: place.name,
          apiKey: app.settings.googleApiKey,
          allowGoogleRoutes: requestGoogleRoutes,
          travelMode: app.settings.routeTravelMode,
          avoidHighways: app.settings.avoidHighwaysForTwoWheeler,
          allowDemoFallback: app.isDemoMode,
          allowOfflineCompassFallback: false,
        );

      } catch (_) {
        route = GoogleMapsService.buildOfflineDegradedRoute(
              origin: origin,
              destination: place.location,
              destinationName: place.name,
            );
      }

      if (!ref.mounted || request != _requestGeneration) return false;
      if (app.isDemoMode) {
        ref.read(sensorDataServiceProvider).setDemoRoutePoints(
              route.overviewPolyline,
            );
      }

      await _nav.startRoute(
        route: route,
        allowGoogleRoutes: requestGoogleRoutes,
        onSendBleNav: appCtrl.sendNavToHelmetOrDemo,
      );

      if (!ref.mounted || request != _requestGeneration) return false;
      state = state.copyWith(isComputingRoute: false);
      appCtrl.notifyNavigationChanged(route);
      return true;
    } catch (_) {
      if (!ref.mounted || request != _requestGeneration) return false;
      state = state.copyWith(
        isComputingRoute: false,
        errorMessage: '無法規劃路線，請重試',
      );
      return false;
    }
  }

  /// 切換至 Apple 地圖或 Google Maps 時，依新底圖引擎重新計算目前導航目的地
  Future<bool> recomputeActiveRouteForCurrentEngine() async {
    final active = state.snapshot.activeRoute;
    if (active == null || state.isComputingRoute) return false;
    final mapState = ref.read(mapProvider);
    final place =
        state.selectedPlace ??
        PlaceSearchResult(
          placeId: 'active_${active.destination.lat}_${active.destination.lng}',
          name: active.destinationName,
          address:
              '${active.destination.lat.toStringAsFixed(5)}, ${active.destination.lng.toStringAsFixed(5)}',
          location: active.destination,
          isDemo: active.isDemoRoute,
          sourceLabel: '目前目的地',
        );
    return startInAppNavigation(
      place,
      allowGoogleRoutes:
          mapState.engine == NativeMapEngine.googleMaps &&
          !mapState.usesOpenStreetMap,
    );
  }

  Future<void> stopInAppNavigation() async {
    final request = ++_requestGeneration;
    state = state.copyWith(
      isComputingRoute: false,
      clearSelectedPlace: true,
      clearError: true,
    );
    final app = ref.read(helmetAppProvider);
    final appCtrl = ref.read(helmetAppProvider.notifier);
    await _nav.stopNavigation(
      onClearOled: () async {
        if (app.isDemoMode) {
          ref.read(sensorDataServiceProvider).clearDemoNav();
          ref.read(sensorDataServiceProvider).setDemoRoutePoints(null);
        } else {
          await ref
              .read(bleServiceProvider)
              .sendCommand(BleConstants.cmdNavClear, 0);
        }
      },
    );
    if (ref.mounted && request == _requestGeneration) {
      appCtrl.notifyNavigationStopped();
    }
  }

  Future<void> triggerSimulatedOffRoute() async {
    final app = ref.read(helmetAppProvider);
    final appCtrl = ref.read(helmetAppProvider.notifier);
    final loc = app.gpsState.location;
    if (loc == null || !state.snapshot.isNavigating) return;
    final shifted = GeoPoint(loc.lat + 0.0012, loc.lng + 0.0012);
    await _nav.simulateOffRouteReroute(
      shiftedOrigin: shifted,
      googleApiKey: app.settings.googleApiKey,
      travelMode: app.settings.routeTravelMode,
      onSendBleNav: appCtrl.sendNavToHelmetOrDemo,
    );
  }

  Future<void> openExternalGoogleMaps() async {
    final app = ref.read(helmetAppProvider);
    final origin = app.gpsState.location;
    final target = state.selectedPlace?.location ??
        state.snapshot.activeRoute?.destination ??
        origin;
    if (target == null) {
      state = state.copyWith(errorMessage: '請先選擇目的地或取得定位');
      return;
    }
    final ok = await _maps.openExternalGoogleMaps(
      destination: target,
      origin: origin,
      startNavigation:
          state.selectedPlace != null || state.snapshot.activeRoute != null,
    );
    if (ref.mounted && !ok) {
      state = state.copyWith(errorMessage: '無法開啟 Google Maps');
    }
  }

  Future<void> openExternalAppleMaps() async {
    final app = ref.read(helmetAppProvider);
    final origin = app.gpsState.location;
    final target = state.selectedPlace?.location ??
        state.snapshot.activeRoute?.destination ??
        origin;
    if (target == null) {
      state = state.copyWith(errorMessage: '請先選擇目的地或取得定位');
      return;
    }
    final name =
        state.selectedPlace?.name ?? state.snapshot.activeRoute?.destinationName;
    final ok = await _maps.openExternalAppleMaps(
      destination: target,
      origin: origin,
      destinationName: name,
      startNavigation:
          state.selectedPlace != null || state.snapshot.activeRoute != null,
    );
    if (ref.mounted && !ok) {
      state = state.copyWith(errorMessage: '無法開啟 Apple 地圖');
    }
  }
}

final routingProvider = NotifierProvider<RoutingController, RoutingState>(
  RoutingController.new,
);

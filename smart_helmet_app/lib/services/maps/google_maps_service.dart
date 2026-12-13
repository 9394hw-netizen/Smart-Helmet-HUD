import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

import '../../core/protocol/helmet_protocol.dart';
import '../../core/utils/geo_utils.dart';
import '../../models/helmet_telemetry.dart';
import '../../models/nav_models.dart';
import 'apple_mapkit_service.dart';

/// 地圖與路線規劃整合服務層 (V4)
/// - 優先使用 Google Routes API v2 `TWO_WHEELER`（支援 `avoidHighways`）並標註 `RouteComplianceMode.googleTwoWheeler`。
/// - 若降級至 Google `DRIVE`、Apple `MKDirections(.automobile)` 或 OSRM `driving`，
///   強制標註為 `RouteComplianceMode.automobileFallbackUnverified`，絕不將汽車路線宣稱為合法機車路線！
/// - 無網路時可合法降級為 `RouteComplianceMode.offlineCompassDegraded`（僅呈現真實起訖直線方位與距離，絕不虛構路口或道路速限）。
class GoogleMapsService {
  final http.Client _client;
  final AppleMapKitService _appleMaps;
  String? _lastGoogleRouteDiagnostic;

  /// 最近一次 Google Routes API 呼叫診斷（供設定頁與降級橫幅呈現真實原因）
  String? get lastGoogleRouteDiagnostic => _lastGoogleRouteDiagnostic;

  GoogleMapsService({http.Client? client, AppleMapKitService? appleMaps})
      : _client = client ?? http.Client(),
        _appleMaps = appleMaps ?? AppleMapKitService();

  static const String _autoWarningText =
      '此路線由汽車引擎估算（非 Google 專用機車路線），請務必依台灣現場禁行機車、快慢車道分隔與兩段式左轉標誌行駛。';

  String _composeFallbackWarning() {
    final diag = _lastGoogleRouteDiagnostic;
    if (diag != null && diag.isNotEmpty && !diag.contains('正常')) {
      return '$_autoWarningText（Google Routes 狀態：$diag）';
    }
    return _autoWarningText;
  }

  /// 內建示範地標（僅供 Demo Mode 測試搜尋與導航同步流程，明確標記 isDemo）
  static const List<PlaceSearchResult> demoTaiwanPlaces = [
    PlaceSearchResult(
      placeId: 'demo_taipei101',
      name: '台北 101 大樓',
      address: '台北市信義區信義路五段 7 號（示範地點）',
      location: GeoPoint(25.033964, 121.564468),
      isDemo: true,
      sourceLabel: 'Demo',
    ),
    PlaceSearchResult(
      placeId: 'demo_daan_park',
      name: '大安森林公園',
      address: '台北市大安區新生南路二段 1 號（示範地點）',
      location: GeoPoint(25.029659, 121.536287),
      isDemo: true,
      sourceLabel: 'Demo',
    ),
    PlaceSearchResult(
      placeId: 'demo_taipei_main',
      name: '台北車站',
      address: '台北市中正區北平西路 3 號（示範地點）',
      location: GeoPoint(25.047760, 121.517055),
      isDemo: true,
      sourceLabel: 'Demo',
    ),
    PlaceSearchResult(
      placeId: 'demo_raohe',
      name: '饒河街觀光夜市',
      address: '台北市松山區饒河街（示範地點）',
      location: GeoPoint(25.050926, 121.577505),
      isDemo: true,
      sourceLabel: 'Demo',
    ),
    PlaceSearchResult(
      placeId: 'demo_ntu',
      name: '國立臺灣大學',
      address: '台北市大安區羅斯福路四段 1 號（示範地點）',
      location: GeoPoint(25.017340, 121.539752),
      isDemo: true,
      sourceLabel: 'Demo',
    ),
  ];

  Map<String, String> _googleApiHeaders(String apiKey, String fieldMask) {
    final headers = <String, String>{
      'Content-Type': 'application/json',
      'X-Goog-Api-Key': apiKey.trim(),
      'X-Goog-FieldMask': fieldMask,
    };
    if (Platform.isIOS) {
      headers['X-Ios-Bundle-Identifier'] = 'org.example.smarthelmet.hud';
    } else if (Platform.isAndroid) {
      headers['X-Android-Package'] = 'tw.smarthelmet.smart_helmet_hud';
      headers['X-Android-Cert'] = 'A2AFB3D100B0D58F6C85257082062EA6755601F0';
    }
    return headers;
  }

  /// 搜尋目的地：依目前地圖引擎優先 Google Places API (New) 或 Apple MKLocalSearch，最後以 OSM Nominatim 補援
  Future<List<PlaceSearchResult>> searchPlaces({
    required String query,
    required String apiKey,
    GeoPoint? biasLocation,
    bool allowDemoFallback = false,
    bool preferAppleMapKit = false,
  }) async {
    final q = query.trim();
    if (q.isEmpty) return const [];

    if (preferAppleMapKit && AppleMapKitService.isSupported) {
      final appleResults = await _appleMaps.searchPlaces(
        query: q,
        biasLocation: biasLocation,
      );
      if (appleResults.isNotEmpty) return appleResults;
    }

    if (apiKey.trim().isNotEmpty) {
      try {
        final uri =
            Uri.parse('https://places.googleapis.com/v1/places:searchText');
        final body = <String, dynamic>{
          'textQuery': q,
          'languageCode': 'zh-TW',
          'maxResultCount': 6,
        };
        if (biasLocation != null) {
          body['locationBias'] = {
            'circle': {
              'center': {
                'latitude': biasLocation.lat,
                'longitude': biasLocation.lng,
              },
              'radius': 25000.0,
            },
          };
        }

        final resp = await _client
            .post(
              uri,
              headers: _googleApiHeaders(
                apiKey,
                'places.id,places.displayName,places.formattedAddress,places.location',
              ),
              body: jsonEncode(body),
            )
            .timeout(const Duration(seconds: 8));

        if (resp.statusCode == 200) {
          final json = jsonDecode(resp.body) as Map<String, dynamic>;
          final places = (json['places'] as List<dynamic>?) ?? const [];
          if (places.isNotEmpty) {
            return places.map((raw) {
              final m = raw as Map<String, dynamic>;
              final displayName =
                  (m['displayName'] as Map<String, dynamic>?)?['text']
                          as String? ??
                      '未知地點';
              final loc = m['location'] as Map<String, dynamic>?;
              return PlaceSearchResult(
                placeId: (m['id'] as String?) ?? displayName,
                name: displayName,
                address: (m['formattedAddress'] as String?) ?? '',
                location: GeoPoint(
                  ((loc?['latitude'] as num?) ?? 0).toDouble(),
                  ((loc?['longitude'] as num?) ?? 0).toDouble(),
                ),
                isDemo: false,
                sourceLabel: 'Google Places',
              );
            }).toList();
          }
        }
      } catch (_) {}
    }

    if (AppleMapKitService.isSupported) {
      final appleResults = await _appleMaps.searchPlaces(
        query: q,
        biasLocation: biasLocation,
      );
      if (appleResults.isNotEmpty) return appleResults;
    }

    try {
      final results = await _searchPlacesNominatim(q, biasLocation: biasLocation);
      if (results.isNotEmpty) return results;
    } catch (_) {}

    if (allowDemoFallback) {
      final lower = q.toLowerCase();
      final matched = demoTaiwanPlaces
          .where((p) =>
              p.name.toLowerCase().contains(lower) ||
              p.address.toLowerCase().contains(lower))
          .toList();
      return matched.isNotEmpty ? matched : demoTaiwanPlaces;
    }
    return const [];
  }

  Future<List<PlaceSearchResult>> _searchPlacesNominatim(
    String query, {
    GeoPoint? biasLocation,
  }) async {
    final params = <String, String>{
      'q': query,
      'format': 'json',
      'limit': '6',
      'countrycodes': 'tw',
      'accept-language': 'zh-TW',
    };
    if (biasLocation != null) {
      // 以騎士位置為中心建立約 ±25km 優先視窗，不強制排除遠距地標（bounded=0）
      final left = (biasLocation.lng - 0.25).toStringAsFixed(4);
      final right = (biasLocation.lng + 0.25).toStringAsFixed(4);
      final top = (biasLocation.lat + 0.22).toStringAsFixed(4);
      final bottom = (biasLocation.lat - 0.22).toStringAsFixed(4);
      params['viewbox'] = '$left,$top,$right,$bottom';
    }
    final uri = Uri.https('nominatim.openstreetmap.org', '/search', params);
    final resp = await _client.get(
      uri,
      headers: const {'User-Agent': 'SmartHelmetHUD/4.0 (flutter-research-app)'},
    ).timeout(const Duration(seconds: 8));

    if (resp.statusCode != 200) return const [];
    final list = jsonDecode(resp.body) as List<dynamic>;
    return list.map((raw) {
      final m = raw as Map<String, dynamic>;
      final display = (m['display_name'] as String?) ?? '';
      final name = ((m['name'] as String?)?.trim().isNotEmpty == true)
          ? (m['name'] as String).trim()
          : display.split(',').first.trim();
      return PlaceSearchResult(
        placeId: 'osm_${m['place_id']}',
        name: name.isNotEmpty ? name : query,
        address: display,
        location: GeoPoint(
          double.tryParse('${m['lat']}') ?? 25.033964,
          double.tryParse('${m['lon']}') ?? 121.564468,
        ),
        isDemo: false,
        sourceLabel: 'OSM Nominatim',
      );
    }).toList();
  }

  /// 規劃路線：優先 Google Routes API v2 (`TWO_WHEELER`)；降級時嚴格標示合規來源，無網路時採合法離線降級
  Future<NavRoute> computeRoute({
    required GeoPoint origin,
    required GeoPoint destination,
    required String destinationName,
    required String apiKey,
    String travelMode = 'TWO_WHEELER',
    bool avoidHighways = true,
    bool allowDemoFallback = false,
    bool allowOfflineCompassFallback = true,
    bool allowGoogleRoutes = true,
  }) async {
    if (allowDemoFallback) {
      return buildDemoRoute(
        origin: origin,
        destination: destination,
        destinationName: destinationName,
        travelMode: travelMode,
      );
    }
    if (!allowGoogleRoutes) {
      _lastGoogleRouteDiagnostic = null;
    } else if (apiKey.trim().isNotEmpty) {
      try {
        final googleRoute = await _computeGoogleRoute(
          origin: origin,
          destination: destination,
          destinationName: destinationName,
          apiKey: apiKey,
          travelMode: travelMode,
          avoidHighways: avoidHighways,
        );
        if (googleRoute != null) return googleRoute;
      } catch (e) {
        _lastGoogleRouteDiagnostic = 'Google Routes 無法完成請求（${e.runtimeType}）';
      }
    } else {
      _lastGoogleRouteDiagnostic = '未設定 Google API Key';
    }

    if (AppleMapKitService.isSupported) {
      final appleRoute = await _appleMaps.computeRoute(
        origin: origin,
        destination: destination,
        destinationName: destinationName,
        travelMode: 'DRIVE',
      );
      if (appleRoute != null) {
        return appleRoute.copyWith(
          complianceMode: RouteComplianceMode.automobileFallbackUnverified,
          providerLabel: 'Apple MapKit (汽車引擎)',
          complianceWarning: _composeFallbackWarning(),
        );
      }
    }

    try {
      final osrmRoute = await _computeOsrmRoute(
        origin: origin,
        destination: destination,
        destinationName: destinationName,
      );
      if (osrmRoute != null) return osrmRoute;
    } catch (_) {}

    if (allowOfflineCompassFallback) {
      return buildOfflineDegradedRoute(
        origin: origin,
        destination: destination,
        destinationName: destinationName,
      );
    }

    throw Exception('目前無法取得可用道路路線。');
  }

  Future<NavRoute?> _computeGoogleRoute({
    required GeoPoint origin,
    required GeoPoint destination,
    required String destinationName,
    required String apiKey,
    required String travelMode,
    required bool avoidHighways,
  }) async {
    final uri =
        Uri.parse('https://routes.googleapis.com/directions/v2:computeRoutes');
    final isTwoWheeler = travelMode == 'TWO_WHEELER';
    final requestBody = <String, dynamic>{
      'origin': {
        'location': {
          'latLng': {'latitude': origin.lat, 'longitude': origin.lng},
        },
      },
      'destination': {
        'location': {
          'latLng': {'latitude': destination.lat, 'longitude': destination.lng},
        },
      },
      'travelMode': travelMode,
      'routingPreference': 'TRAFFIC_AWARE',
      'computeAlternativeRoutes': false,
      'languageCode': 'zh-TW',
      'regionCode': 'TW',
      'units': 'METRIC',
      if (avoidHighways)
        'routeModifiers': {
          'avoidHighways': true,
          'avoidTolls': true,
        },
    };

    final resp = await _client
        .post(
          uri,
          headers: _googleApiHeaders(
            apiKey,
            'routes.distanceMeters,routes.duration,routes.polyline.encodedPolyline,'
            'routes.legs.steps.distanceMeters,routes.legs.steps.staticDuration,'
            'routes.legs.steps.polyline.encodedPolyline,'
            'routes.legs.steps.startLocation,routes.legs.steps.endLocation,'
            'routes.legs.steps.navigationInstruction',
          ),
          body: jsonEncode(requestBody),
        )
        .timeout(const Duration(seconds: 10));

    if (resp.statusCode != 200) {
      _lastGoogleRouteDiagnostic = _extractGoogleErrorSummary(
        resp.statusCode,
        resp.body,
        travelMode,
      );
      // 若 TWO_WHEELER 在該區域回傳非 403 之不支援錯誤，嘗試改查 DRIVE 但強制標註為「汽車參考路線」
      if (resp.statusCode == 400 && isTwoWheeler) {
        return _computeGoogleRoute(
          origin: origin,
          destination: destination,
          destinationName: destinationName,
          apiKey: apiKey,
          travelMode: 'DRIVE',
          avoidHighways: avoidHighways,
        );
      }
      return null;
    }

    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    final routes = (data['routes'] as List<dynamic>?) ?? const [];
    if (routes.isEmpty) {
      _lastGoogleRouteDiagnostic = 'Google Routes ($travelMode) 回傳空路線';
      return null;
    }
    _lastGoogleRouteDiagnostic = isTwoWheeler
        ? 'Google Routes TWO_WHEELER 正常 (HTTP 200)'
        : 'Google Routes DRIVE 汽車模式 (HTTP 200)';

    final route = routes.first as Map<String, dynamic>;
    final totalDistance = ((route['distanceMeters'] as num?) ?? 0).toDouble();
    final totalDurationSec = _parseDurationSeconds(route['duration'] as String?);
    final overviewEncoded =
        ((route['polyline'] as Map<String, dynamic>?)?['encodedPolyline']
                as String?) ??
            '';
    final overviewPts = GeoUtils.decodePolyline(overviewEncoded);
    if (overviewPts.length < 2) return null;

    final legs = (route['legs'] as List<dynamic>?) ?? const [];
    final rawSteps = legs.isNotEmpty
        ? ((legs.first as Map<String, dynamic>)['steps'] as List<dynamic>?) ??
            const []
        : const [];

    final steps = <RouteStep>[];
    for (final rawStep in rawSteps) {
      final s = rawStep as Map<String, dynamic>;
      final navInstr =
          (s['navigationInstruction'] as Map<String, dynamic>?) ?? const {};
      final maneuverStr = navInstr['maneuver'] as String?;
      final instrText = (navInstr['instructions'] as String?) ?? '依路線前進';
      final stepDist = ((s['distanceMeters'] as num?) ?? 0).toDouble();
      final stepDur = _parseDurationSeconds(s['staticDuration'] as String?);
      final stepEncoded =
          ((s['polyline'] as Map<String, dynamic>?)?['encodedPolyline']
                  as String?) ??
              '';
      final decodedPoly = stepEncoded.isNotEmpty
          ? GeoUtils.decodePolyline(stepEncoded)
          : const <GeoPoint>[];
      final startLoc = _parseLatLng(s['startLocation'] as Map<String, dynamic>?) ??
          (decodedPoly.isNotEmpty ? decodedPoly.first : null);
      final endLoc = _parseLatLng(s['endLocation'] as Map<String, dynamic>?) ??
          (decodedPoly.isNotEmpty ? decodedPoly.last : null);
      if (startLoc == null || endLoc == null) continue;
      final stepPoly =
          decodedPoly.length >= 2 ? decodedPoly : [startLoc, endLoc];

      final maneuver = NavManeuver.fromGoogleManeuver(maneuverStr);
      steps.add(RouteStep(
        instruction: instrText.replaceAll('\n', ' '),
        roadHintAscii: _extractAsciiRoadHint(instrText, maneuver),
        maneuver: maneuver,
        distanceMeters: stepDist,
        durationSeconds: stepDur,
        startLocation: startLoc,
        endLocation: endLoc,
        polyline: stepPoly,
      ));
    }

    if (steps.isEmpty) return null;

    return NavRoute(
      destinationName: destinationName,
      origin: origin,
      destination: destination,
      totalDistanceMeters: totalDistance,
      totalDurationSeconds: totalDurationSec,
      travelMode: travelMode,
      overviewPolyline: overviewPts,
      steps: steps,
      isDemoRoute: false,
      complianceMode: isTwoWheeler
          ? RouteComplianceMode.googleTwoWheeler
          : RouteComplianceMode.automobileFallbackUnverified,
      providerLabel: isTwoWheeler
          ? 'Google Routes TWO_WHEELER'
          : 'Google Routes DRIVE（汽車參考）',
      complianceWarning: isTwoWheeler
          ? 'Google Maps 機車路線仍為測試功能，部分路段可能不適合機車。請依現場標誌行駛。'
          : _composeFallbackWarning(),
      computedAt: DateTime.now(),
    );
  }

  static String _extractGoogleErrorSummary(
    int statusCode,
    String body,
    String travelMode,
  ) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map && decoded['error'] is Map) {
        final err = decoded['error'] as Map;
        final status = (err['status'] as String?) ?? '';
        final msg = (err['message'] as String?) ?? '';
        if (statusCode == 403 &&
            (msg.contains('routes.googleapis.com') ||
                status == 'PERMISSION_DENIED')) {
          return 'HTTP 403 PERMISSION_DENIED（GCP 尚未啟用 Routes API 或 Key 受限）';
        }
        final compact = msg.length > 90 ? '${msg.substring(0, 90)}...' : msg;
        return 'HTTP $statusCode $status ($travelMode): $compact'.trim();
      }
    } catch (_) {}
    return 'HTTP $statusCode ($travelMode)';
  }

  Future<NavRoute?> _computeOsrmRoute({
    required GeoPoint origin,
    required GeoPoint destination,
    required String destinationName,
  }) async {
    final coordPath =
        '${origin.lng},${origin.lat};${destination.lng},${destination.lat}';
    final uri = Uri.https(
      'router.project-osrm.org',
      '/route/v1/driving/$coordPath',
      {
        'overview': 'full',
        'geometries': 'polyline',
        'steps': 'true',
      },
    );

    final resp = await _client
        .get(
          uri,
          headers: const {'User-Agent': 'SmartHelmetHUD/4.0 (flutter-research-app)'},
        )
        .timeout(const Duration(seconds: 10));

    if (resp.statusCode != 200) return null;
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    final routes = (data['routes'] as List<dynamic>?) ?? const [];
    if (routes.isEmpty) return null;

    final route = routes.first as Map<String, dynamic>;
    final totalDist = ((route['distance'] as num?) ?? 0).toDouble();
    final totalDur = ((route['duration'] as num?) ?? 0).round();
    final overviewEncoded = (route['geometry'] as String?) ?? '';
    final overviewPts = GeoUtils.decodePolyline(overviewEncoded);
    if (overviewPts.length < 2) return null;

    final legs = (route['legs'] as List<dynamic>?) ?? const [];
    final rawSteps = legs.isNotEmpty
        ? ((legs.first as Map<String, dynamic>)['steps'] as List<dynamic>?) ??
            const []
        : const [];

    final steps = <RouteStep>[];
    for (final raw in rawSteps) {
      final s = raw as Map<String, dynamic>;
      final manMap = (s['maneuver'] as Map<String, dynamic>?) ?? const {};
      final type = (manMap['type'] as String?) ?? '';
      final modifier = (manMap['modifier'] as String?) ?? '';
      final roadName = ((s['name'] as String?) ?? '').trim();
      final dist = ((s['distance'] as num?) ?? 0).toDouble();
      final dur = ((s['duration'] as num?) ?? 0).round();
      final geom = (s['geometry'] as String?) ?? '';
      final poly = geom.isNotEmpty ? GeoUtils.decodePolyline(geom) : <GeoPoint>[];

      final locArr = (manMap['location'] as List<dynamic>?) ?? const [];
      final startPt = locArr.length >= 2
          ? GeoPoint(
              (locArr[1] as num).toDouble(),
              (locArr[0] as num).toDouble(),
            )
          : (poly.isNotEmpty ? poly.first : origin);
      final endPt = poly.isNotEmpty ? poly.last : destination;

      final maneuver = _mapOsrmManeuver(type, modifier);
      final instr = _formatOsrmInstructionZh(maneuver, roadName, destinationName);
      final asciiHint = roadName.isNotEmpty
          ? _extractAsciiRoadHint(roadName, maneuver)
          : maneuver.asciiLabel;

      steps.add(RouteStep(
        instruction: instr,
        roadHintAscii: asciiHint,
        maneuver: maneuver,
        distanceMeters: dist,
        durationSeconds: dur,
        startLocation: startPt,
        endLocation: endPt,
        polyline: poly.isNotEmpty ? poly : [startPt, endPt],
      ));
    }

    if (steps.isEmpty) return null;

    return NavRoute(
      destinationName: destinationName,
      origin: origin,
      destination: destination,
      totalDistanceMeters: totalDist,
      totalDurationSeconds: totalDur,
      travelMode: 'DRIVE',
      overviewPolyline: overviewPts,
      steps: steps,
      isDemoRoute: false,
      complianceMode: RouteComplianceMode.automobileFallbackUnverified,
      providerLabel: 'OSRM 公開道路（汽車參考）',
      complianceWarning: _composeFallbackWarning(),
      computedAt: DateTime.now(),
    );
  }

  static NavManeuver _mapOsrmManeuver(String type, String modifier) {
    final t = type.toLowerCase();
    final m = modifier.toLowerCase();
    if (t == 'arrive') return NavManeuver.arrive;
    if (m.contains('uturn')) return NavManeuver.uTurn;
    if (m == 'slight left') return NavManeuver.slightLeft;
    if (m == 'slight right') return NavManeuver.slightRight;
    if (m.contains('left')) return NavManeuver.left;
    if (m.contains('right')) return NavManeuver.right;
    return NavManeuver.straight;
  }

  static String _formatOsrmInstructionZh(
    NavManeuver m,
    String roadName,
    String destinationName,
  ) {
    if (m == NavManeuver.arrive) return '抵達目的地：$destinationName';
    if (roadName.isEmpty) return '${m.labelZh}繼續行駛';
    return '${m.labelZh}進入 $roadName';
  }

  /// 符合授權條款之離線降級指引（絕不虛構轉向路口、道路名稱或道路速限，僅提供真實直線方位與距離）
  static NavRoute buildOfflineDegradedRoute({
    required GeoPoint origin,
    required GeoPoint destination,
    required String destinationName,
  }) {
    final dist = GeoUtils.distanceMeters(origin, destination);
    final bearing = GeoUtils.bearingDegrees(origin, destination).round();
    final estSec = (dist / 8.0).round().clamp(60, 36000);
    final dirHint = _bearingCompassLabel(bearing);

    return NavRoute(
      destinationName: destinationName,
      origin: origin,
      destination: destination,
      totalDistanceMeters: dist,
      totalDurationSeconds: estSec,
      travelMode: 'OFFLINE_DEGRADED',
      overviewPolyline: [origin, destination],
      steps: [
        RouteStep(
          instruction: '離線方位指引：往$dirHint（$bearing°）前進，無路口轉向資料',
          roadHintAscii: 'OFFLINE BRG $bearing',
          maneuver: NavManeuver.none,
          distanceMeters: dist,
          durationSeconds: estSec,
          startLocation: origin,
          endLocation: destination,
          polyline: [origin, destination],
        ),
      ],
      isDemoRoute: false,
      complianceMode: RouteComplianceMode.offlineCompassDegraded,
      providerLabel: '離線降級方位指引',
      complianceWarning: '目前無法取得道路路線，僅顯示真實座標直線方位與距離，未提供轉向路口與路況，請依現場交通標誌行駛。',
      computedAt: DateTime.now(),
    );
  }

  static String _bearingCompassLabel(int deg) {
    const dirs = ['北方', '東北方', '東方', '東南方', '南方', '西南方', '西方', '西北方'];
    return dirs[((deg + 22) ~/ 45) % 8];
  }

  /// 僅於 Demo Mode 模擬模式使用之多段轉向示範路線（明確標註 isDemoRoute = true）
  NavRoute buildDemoRoute({
    required GeoPoint origin,
    required GeoPoint destination,
    required String destinationName,
    String travelMode = 'TWO_WHEELER',
  }) {
    final p1 = GeoPoint(
      origin.lat + (destination.lat - origin.lat) * 0.35,
      origin.lng + (destination.lng - origin.lng) * 0.12,
    );
    final p2 = GeoPoint(
      origin.lat + (destination.lat - origin.lat) * 0.35,
      origin.lng + (destination.lng - origin.lng) * 0.78,
    );
    final p3 = GeoPoint(
      origin.lat + (destination.lat - origin.lat) * 0.85,
      origin.lng + (destination.lng - origin.lng) * 0.78,
    );

    final d1 = GeoUtils.distanceMeters(origin, p1);
    final d2 = GeoUtils.distanceMeters(p1, p2);
    final d3 = GeoUtils.distanceMeters(p2, p3);
    final d4 = GeoUtils.distanceMeters(p3, destination);
    final totalDist = d1 + d2 + d3 + d4;
    const avgMps = 9.5;

    final steps = [
      RouteStep(
        instruction: '沿信義路直行（示範模擬路線）',
        roadHintAscii: 'XINYI RD (DEMO)',
        maneuver: NavManeuver.straight,
        distanceMeters: d1,
        durationSeconds: (d1 / avgMps).round().clamp(15, 600),
        startLocation: origin,
        endLocation: p1,
        polyline: [origin, p1],
      ),
      RouteStep(
        instruction: '於前方路口左轉進入松仁路（示範模擬路線）',
        roadHintAscii: 'SONGREN RD',
        maneuver: NavManeuver.left,
        distanceMeters: d2,
        durationSeconds: (d2 / avgMps).round().clamp(15, 600),
        startLocation: p1,
        endLocation: p2,
        polyline: [p1, p2],
      ),
      RouteStep(
        instruction: '於下個路口右轉往目的地方向（示範模擬路線）',
        roadHintAscii: 'RENAI RD',
        maneuver: NavManeuver.right,
        distanceMeters: d3,
        durationSeconds: (d3 / avgMps).round().clamp(15, 600),
        startLocation: p2,
        endLocation: p3,
        polyline: [p2, p3],
      ),
      RouteStep(
        instruction: '靠右前進即將抵達 $destinationName（示範）',
        roadHintAscii: HelmetProtocol.sanitizeAsciiForOled(
          destinationName.isEmpty ? 'DESTINATION' : destinationName,
        ),
        maneuver: NavManeuver.slightRight,
        distanceMeters: d4,
        durationSeconds: (d4 / avgMps).round().clamp(10, 600),
        startLocation: p3,
        endLocation: destination,
        polyline: [p3, destination],
      ),
    ];

    return NavRoute(
      destinationName: destinationName,
      origin: origin,
      destination: destination,
      totalDistanceMeters: totalDist,
      totalDurationSeconds: (totalDist / avgMps).round().clamp(60, 3600),
      travelMode: travelMode,
      overviewPolyline: [origin, p1, p2, p3, destination],
      steps: steps,
      isDemoRoute: true,
      complianceMode: RouteComplianceMode.demoSimulated,
      providerLabel: 'Demo 模擬路線',
      complianceWarning: '目前為 Demo 模擬路線，僅供展示安全帽 OLED 轉向同步，請勿用於實際道路導航。',
      computedAt: DateTime.now(),
    );
  }

  /// 一鍵開啟外部 Google Maps App
  Future<bool> openExternalGoogleMaps({
    required GeoPoint destination,
    GeoPoint? origin,
    bool startNavigation = true,
  }) async {
    final dest = '${destination.lat},${destination.lng}';

    if (Platform.isAndroid) {
      final navUri = startNavigation
          ? Uri.parse('google.navigation:q=$dest&mode=d')
          : Uri.parse('geo:$dest?q=$dest');
      if (await canLaunchUrl(navUri)) {
        return launchUrl(navUri, mode: LaunchMode.externalApplication);
      }
    } else if (Platform.isIOS) {
      final iosAppUri = Uri.parse(
        startNavigation
            ? 'comgooglemaps://?daddr=$dest&directionsmode=driving'
            : 'comgooglemaps://?q=$dest',
      );
      if (await canLaunchUrl(iosAppUri)) {
        return launchUrl(iosAppUri, mode: LaunchMode.externalApplication);
      }
    }

    final webUri = Uri.https('www.google.com', '/maps/dir/', {
      'api': '1',
      if (origin != null) 'origin': '${origin.lat},${origin.lng}',
      'destination': dest,
      'travelmode': 'driving',
    });
    return launchUrl(webUri, mode: LaunchMode.externalApplication);
  }

  /// 一鍵開啟 iOS 原生 Apple 地圖 App
  Future<bool> openExternalAppleMaps({
    required GeoPoint destination,
    GeoPoint? origin,
    String? destinationName,
    bool startNavigation = true,
  }) async {
    final dest = '${destination.lat},${destination.lng}';
    final params = <String, String>{
      'daddr': dest,
      if (origin != null) 'saddr': '${origin.lat},${origin.lng}',
      if (startNavigation) 'dirflg': 'd',
      if (destinationName != null && destinationName.trim().isNotEmpty)
        'q': destinationName.trim(),
    };

    if (Platform.isIOS || Platform.isMacOS) {
      final appUri = Uri(scheme: 'maps', host: '', queryParameters: params);
      if (await canLaunchUrl(appUri)) {
        return launchUrl(appUri, mode: LaunchMode.externalApplication);
      }
    }

    final webUri = Uri.https('maps.apple.com', '/', params);
    return launchUrl(webUri, mode: LaunchMode.externalApplication);
  }

  static int _parseDurationSeconds(String? raw) {
    if (raw == null || raw.isEmpty) return 0;
    final cleaned = raw.endsWith('s') ? raw.substring(0, raw.length - 1) : raw;
    return double.tryParse(cleaned)?.round() ?? 0;
  }

  static GeoPoint? _parseLatLng(Map<String, dynamic>? wrapper) {
    final ll = wrapper?['latLng'] as Map<String, dynamic>?;
    if (ll == null) return null;
    final lat = (ll['latitude'] as num?)?.toDouble();
    final lng = (ll['longitude'] as num?)?.toDouble();
    if (lat == null || lng == null) return null;
    return GeoPoint(lat, lng);
  }

  static String _extractAsciiRoadHint(String instruction, NavManeuver maneuver) {
    final cleaned = HelmetProtocol.sanitizeAsciiForOled(instruction, maxLen: 20);
    if (cleaned.length >= 3) return cleaned.toUpperCase();
    return maneuver.asciiLabel;
  }
}

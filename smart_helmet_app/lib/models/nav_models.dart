import '../core/utils/geo_utils.dart';
import 'helmet_telemetry.dart';

/// 路線合規來源分類（嚴格遵守：絕不將汽車路線宣稱為合法機車路線）
enum RouteComplianceMode {
  googleTwoWheeler('Google 機車路線 (TWO_WHEELER)', true, true),
  automobileFallbackUnverified('汽車參考路線（非機車專用，請留意禁行機車標誌）', false, true),
  offlineCached('離線快取路線（無法即時重算路況）', false, true),
  offlineCompassDegraded('離線降級指引（僅顯示直線方位與距離，無轉向路口）', false, true),
  demoSimulated('示範模擬路線（僅供展示測試）', false, true);

  String get shortLabelZh => switch (this) {
    googleTwoWheeler => 'Google 機車路線',
    automobileFallbackUnverified => '汽車路線 · 留意機車禁行',
    offlineCached => '離線快取 · 路況未更新',
    offlineCompassDegraded => '離線 · 直線方位',
    demoSimulated => 'Demo 模擬路線',
  };

  final String labelZh;
  final bool isVerifiedTwoWheeler;
  final bool requiresComplianceBanner;

  const RouteComplianceMode(
    this.labelZh,
    this.isVerifiedTwoWheeler,
    this.requiresComplianceBanner,
  );
}

/// 地點搜尋結果
class PlaceSearchResult {
  final String placeId;
  final String name;
  final String address;
  final GeoPoint location;
  final bool isDemo;
  final String sourceLabel;

  const PlaceSearchResult({
    required this.placeId,
    required this.name,
    required this.address,
    required this.location,
    this.isDemo = false,
    this.sourceLabel = 'Places',
  });
}

/// 單一路線轉向步驟
class RouteStep {
  final String instruction;
  final String roadHintAscii;
  final NavManeuver maneuver;
  final double distanceMeters;
  final int durationSeconds;
  final GeoPoint startLocation;
  final GeoPoint endLocation;
  final List<GeoPoint> polyline;

  const RouteStep({
    required this.instruction,
    required this.roadHintAscii,
    required this.maneuver,
    required this.distanceMeters,
    required this.durationSeconds,
    required this.startLocation,
    required this.endLocation,
    required this.polyline,
  });

  Map<String, dynamic> toJson() => {
    'instruction': instruction,
    'roadHintAscii': roadHintAscii,
    'maneuver': maneuver.code,
    'distanceMeters': distanceMeters,
    'durationSeconds': durationSeconds,
    'startLocation': startLocation.toJson(),
    'endLocation': endLocation.toJson(),
    'polyline': polyline.map((e) => e.toJson()).toList(),
  };

  factory RouteStep.fromJson(Map<String, dynamic> json) => RouteStep(
    instruction: (json['instruction'] as String?) ?? '',
    roadHintAscii: (json['roadHintAscii'] as String?) ?? '',
    maneuver: NavManeuver.fromCode((json['maneuver'] as num?)?.toInt() ?? 0),
    distanceMeters: ((json['distanceMeters'] as num?) ?? 0).toDouble(),
    durationSeconds: ((json['durationSeconds'] as num?) ?? 0).toInt(),
    startLocation: GeoPoint.fromJson(
      Map<String, dynamic>.from(json['startLocation'] as Map),
    ),
    endLocation: GeoPoint.fromJson(
      Map<String, dynamic>.from(json['endLocation'] as Map),
    ),
    polyline: ((json['polyline'] as List<dynamic>?) ?? const [])
        .map((e) => GeoPoint.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList(),
  );
}

/// 完整規劃騎乘路線（附合規來源標註與快取時間）
class NavRoute {
  final String destinationName;
  final GeoPoint origin;
  final GeoPoint destination;
  final double totalDistanceMeters;
  final int totalDurationSeconds;
  final String travelMode; // TWO_WHEELER / DRIVE / OFFLINE_DEGRADED
  final List<GeoPoint> overviewPolyline;
  final List<RouteStep> steps;
  final bool isDemoRoute;
  final RouteComplianceMode complianceMode;
  final String providerLabel;
  final String? complianceWarning;
  final DateTime? computedAt;

  const NavRoute({
    required this.destinationName,
    required this.origin,
    required this.destination,
    required this.totalDistanceMeters,
    required this.totalDurationSeconds,
    required this.travelMode,
    required this.overviewPolyline,
    required this.steps,
    this.isDemoRoute = false,
    this.complianceMode = RouteComplianceMode.automobileFallbackUnverified,
    this.providerLabel = 'Routes',
    this.complianceWarning,
    this.computedAt,
  });

  bool get isVerifiedTwoWheeler => complianceMode.isVerifiedTwoWheeler;
  bool get isGoogleRoute => providerLabel.startsWith('Google Routes');

  NavRoute copyWith({
    RouteComplianceMode? complianceMode,
    String? providerLabel,
    String? complianceWarning,
  }) {
    return NavRoute(
      destinationName: destinationName,
      origin: origin,
      destination: destination,
      totalDistanceMeters: totalDistanceMeters,
      totalDurationSeconds: totalDurationSeconds,
      travelMode: travelMode,
      overviewPolyline: overviewPolyline,
      steps: steps,
      isDemoRoute: isDemoRoute,
      complianceMode: complianceMode ?? this.complianceMode,
      providerLabel: providerLabel ?? this.providerLabel,
      complianceWarning: complianceWarning ?? this.complianceWarning,
      computedAt: computedAt,
    );
  }

  Map<String, dynamic> toJson() => {
    'destinationName': destinationName,
    'origin': origin.toJson(),
    'destination': destination.toJson(),
    'totalDistanceMeters': totalDistanceMeters,
    'totalDurationSeconds': totalDurationSeconds,
    'travelMode': travelMode,
    'overviewPolyline': overviewPolyline.map((e) => e.toJson()).toList(),
    'steps': steps.map((e) => e.toJson()).toList(),
    'isDemoRoute': isDemoRoute,
    'complianceMode': complianceMode.index,
    'providerLabel': providerLabel,
    'complianceWarning': complianceWarning,
    'computedAt': (computedAt ?? DateTime.now()).millisecondsSinceEpoch,
  };

  factory NavRoute.fromJson(Map<String, dynamic> json) {
    final cmIdx = (json['complianceMode'] as num?)?.toInt() ?? 1;
    final cm = (cmIdx >= 0 && cmIdx < RouteComplianceMode.values.length)
        ? RouteComplianceMode.values[cmIdx]
        : RouteComplianceMode.offlineCached;
    return NavRoute(
      destinationName: (json['destinationName'] as String?) ?? '',
      origin: GeoPoint.fromJson(
        Map<String, dynamic>.from(json['origin'] as Map),
      ),
      destination: GeoPoint.fromJson(
        Map<String, dynamic>.from(json['destination'] as Map),
      ),
      totalDistanceMeters: ((json['totalDistanceMeters'] as num?) ?? 0)
          .toDouble(),
      totalDurationSeconds: ((json['totalDurationSeconds'] as num?) ?? 0)
          .toInt(),
      travelMode: (json['travelMode'] as String?) ?? 'DRIVE',
      overviewPolyline:
          ((json['overviewPolyline'] as List<dynamic>?) ?? const [])
              .map(
                (e) => GeoPoint.fromJson(Map<String, dynamic>.from(e as Map)),
              )
              .toList(),
      steps: ((json['steps'] as List<dynamic>?) ?? const [])
          .map((e) => RouteStep.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList(),
      isDemoRoute: (json['isDemoRoute'] as bool?) ?? false,
      complianceMode: cm,
      providerLabel: (json['providerLabel'] as String?) ?? 'Cached',
      complianceWarning: json['complianceWarning'] as String?,
      computedAt: json['computedAt'] != null
          ? DateTime.fromMillisecondsSinceEpoch(
              (json['computedAt'] as num).toInt(),
            )
          : null,
    );
  }
}

/// 傳送至 ESP32-S3 OLED 之即時導航指令（支援 v4 TTL/授權/旗標 與 v3 相容）
class NavInstructionPayload {
  final HelmetNavState navState;
  final NavManeuver maneuver;
  final int turnDistanceMeters;
  final int remainingDistanceMeters;
  final int etaMinutes;
  final int seq;
  final String roadHintAscii;
  final int issuedAtMs;
  final int ttlMs;
  final int authToken;
  final int routeFlags;

  const NavInstructionPayload({
    required this.navState,
    required this.maneuver,
    required this.turnDistanceMeters,
    required this.remainingDistanceMeters,
    required this.etaMinutes,
    required this.seq,
    required this.roadHintAscii,
    this.issuedAtMs = 0,
    this.ttlMs = 10000,
    this.authToken = 0,
    this.routeFlags = 0,
  });
}

/// App 內導航引擎即時狀態（V4 含路線匹配座標、平滑距離與急彎預警）
class NavigationSnapshot {
  final HelmetNavState navState;
  final NavRoute? activeRoute;
  final int currentStepIndex;
  final NavManeuver nextManeuver;
  final String nextInstructionText;
  final String nextRoadHintAscii;
  final double distanceToNextTurnMeters;
  final double remainingDistanceMeters;
  final Duration estimatedTimeRemaining;
  final DateTime? estimatedArrivalTime;
  final double distanceFromRouteMeters;
  final GeoPoint? matchedLocation;
  final bool sharpCurveAhead;
  final double? upcomingCurveAngleDeg;
  final bool isOfflineDegraded;
  final bool isRerouting;
  final bool guidancePaused;
  final bool syncedToOled;
  final DateTime? lastBleNavSyncAt;
  final String? statusMessage;

  const NavigationSnapshot({
    this.navState = HelmetNavState.idle,
    this.activeRoute,
    this.currentStepIndex = 0,
    this.nextManeuver = NavManeuver.none,
    this.nextInstructionText = '',
    this.nextRoadHintAscii = '',
    this.distanceToNextTurnMeters = 0,
    this.remainingDistanceMeters = 0,
    this.estimatedTimeRemaining = Duration.zero,
    this.estimatedArrivalTime,
    this.distanceFromRouteMeters = 0,
    this.matchedLocation,
    this.sharpCurveAhead = false,
    this.upcomingCurveAngleDeg,
    this.isOfflineDegraded = false,
    this.isRerouting = false,
    this.guidancePaused = false,
    this.syncedToOled = false,
    this.lastBleNavSyncAt,
    this.statusMessage,
  });

  bool get isNavigating =>
      navState == HelmetNavState.navigating ||
      navState == HelmetNavState.offRoute;

  NavigationSnapshot copyWith({
    HelmetNavState? navState,
    NavRoute? activeRoute,
    bool clearRoute = false,
    int? currentStepIndex,
    NavManeuver? nextManeuver,
    String? nextInstructionText,
    String? nextRoadHintAscii,
    double? distanceToNextTurnMeters,
    double? remainingDistanceMeters,
    Duration? estimatedTimeRemaining,
    DateTime? estimatedArrivalTime,
    double? distanceFromRouteMeters,
    GeoPoint? matchedLocation,
    bool clearMatchedLocation = false,
    bool? sharpCurveAhead,
    double? upcomingCurveAngleDeg,
    bool clearUpcomingCurve = false,
    bool? isOfflineDegraded,
    bool? isRerouting,
    bool? guidancePaused,
    bool? syncedToOled,
    DateTime? lastBleNavSyncAt,
    String? statusMessage,
  }) {
    return NavigationSnapshot(
      navState: navState ?? this.navState,
      activeRoute: clearRoute ? null : (activeRoute ?? this.activeRoute),
      currentStepIndex: currentStepIndex ?? this.currentStepIndex,
      nextManeuver: nextManeuver ?? this.nextManeuver,
      nextInstructionText: nextInstructionText ?? this.nextInstructionText,
      nextRoadHintAscii: nextRoadHintAscii ?? this.nextRoadHintAscii,
      distanceToNextTurnMeters:
          distanceToNextTurnMeters ?? this.distanceToNextTurnMeters,
      remainingDistanceMeters:
          remainingDistanceMeters ?? this.remainingDistanceMeters,
      estimatedTimeRemaining:
          estimatedTimeRemaining ?? this.estimatedTimeRemaining,
      estimatedArrivalTime: estimatedArrivalTime ?? this.estimatedArrivalTime,
      distanceFromRouteMeters:
          distanceFromRouteMeters ?? this.distanceFromRouteMeters,
      matchedLocation: clearMatchedLocation
          ? null
          : (matchedLocation ?? this.matchedLocation),
      sharpCurveAhead: sharpCurveAhead ?? this.sharpCurveAhead,
      upcomingCurveAngleDeg: clearUpcomingCurve
          ? null
          : (upcomingCurveAngleDeg ?? this.upcomingCurveAngleDeg),
      isOfflineDegraded: isOfflineDegraded ?? this.isOfflineDegraded,
      isRerouting: isRerouting ?? this.isRerouting,
      guidancePaused: guidancePaused ?? this.guidancePaused,
      syncedToOled: syncedToOled ?? this.syncedToOled,
      lastBleNavSyncAt: lastBleNavSyncAt ?? this.lastBleNavSyncAt,
      statusMessage: statusMessage ?? this.statusMessage,
    );
  }
}

import 'dart:async';

import '../../core/constants/ble_constants.dart';
import '../../core/utils/geo_utils.dart';
import '../../models/helmet_telemetry.dart';
import '../../models/nav_models.dart';
import '../maps/google_maps_service.dart';
import 'route_matcher.dart';

typedef SendNavPacketCallback = Future<bool> Function(NavInstructionPayload payload);
typedef ClearNavOledCallback = Future<void> Function();

/// App 內智慧導航引擎 (V4)
/// 整合折線路線匹配 (Map Matching)、航向一致性校驗、轉向距離 EMA 平滑濾波、
/// 前方急彎幾何預告、無網路離線降級續航與 BLE v4 合規旗標同步。
class NavigationService {
  final GoogleMapsService mapsService;

  static const double offRouteThresholdMeters = 45.0;
  static const int offRouteConsecutiveHits = 3;
  static const double stepAdvanceThresholdMeters = 28.0;
  static const double arrivalThresholdMeters = 25.0;
  static const Duration rerouteCooldown = Duration(seconds: 12);

  final _snapshotCtrl = StreamController<NavigationSnapshot>.broadcast();
  Stream<NavigationSnapshot> get snapshotStream => _snapshotCtrl.stream;

  NavigationSnapshot _snapshot = const NavigationSnapshot();
  NavigationSnapshot get snapshot => _snapshot;

  final TurnDistanceSmoother _turnSmoother = TurnDistanceSmoother();
  int _offRouteCounter = 0;
  int? _lastMatchedSegmentIdx;
  DateTime? _lastRerouteAt;
  DateTime? _lastBlePushAt;
  int _navSeq = 0;
  int _routeEpoch = 0;
  int _pushGeneration = 0;
  bool _disposed = false;
  bool _allowGoogleRoutes = true;
  NavManeuver? _lastPushedManeuver;
  HelmetNavState? _lastPushedState;
  int _lastPushedTurnDist = -1;

  NavigationService({required this.mapsService});

  /// 啟動 App 內路線導航並立即同步第一個轉向至安全帽 OLED
  Future<void> startRoute({
    required NavRoute route,
    required SendNavPacketCallback onSendBleNav,
    bool allowGoogleRoutes = true,
  }) async {
    if (route.steps.isEmpty || _disposed) return;
    ++_routeEpoch;
    _allowGoogleRoutes = allowGoogleRoutes;
    _offRouteCounter = 0;
    _lastMatchedSegmentIdx = 0;
    _lastRerouteAt = null;
    _lastBlePushAt = null;
    _lastPushedManeuver = null;
    _lastPushedState = null;
    _lastPushedTurnDist = -1;
    _turnSmoother.reset();

    final firstStep = route.steps.first;
    final etaDur = Duration(seconds: route.totalDurationSeconds);
    final isOffline =
        route.complianceMode == RouteComplianceMode.offlineCached ||
        route.complianceMode == RouteComplianceMode.offlineCompassDegraded;

    _emit(NavigationSnapshot(
      navState: HelmetNavState.navigating,
      activeRoute: route,
      currentStepIndex: 0,
      nextManeuver: firstStep.maneuver,
      nextInstructionText: firstStep.instruction,
      nextRoadHintAscii: firstStep.roadHintAscii,
      distanceToNextTurnMeters: firstStep.distanceMeters,
      remainingDistanceMeters: route.totalDistanceMeters,
      estimatedTimeRemaining: etaDur,
      estimatedArrivalTime: DateTime.now().add(etaDur),
      distanceFromRouteMeters: 0,
      matchedLocation: route.origin,
      isOfflineDegraded: isOffline,
      isRerouting: false,
      syncedToOled: false,
      statusMessage: route.complianceWarning ??
          (route.isDemoRoute
              ? '已開始示範導航，轉向指令將同步至 OLED'
              : '已開始 ${route.complianceMode.labelZh}，即時同步安全帽 OLED'),
    ));

    await _pushCurrentToBle(onSendBleNav, force: true);
  }

  /// 結束導航並通知 ESP32 清除導航畫面退回一般 HUD
  Future<void> stopNavigation({required ClearNavOledCallback onClearOled}) async {
    ++_routeEpoch;
    _offRouteCounter = 0;
    _lastMatchedSegmentIdx = null;
    _turnSmoother.reset();
    _emit(const NavigationSnapshot(
      navState: HelmetNavState.idle,
      statusMessage: '已結束導航',
    ));
    await onClearOled();
  }

  void markBleDisconnected() {
    ++_pushGeneration;
    _lastBlePushAt = null;
    _lastPushedState = null;
    if (_snapshot.syncedToOled) _emit(_snapshot.copyWith(syncedToOled: false));
  }

  /// 導航進行中且未暫停時，於距離上次推送達 [interval] 時主動續傳 BLE 心跳，
  /// 防止停紅燈或靜止無新座標期間觸發安全帽端 NAV_TTL_EXPIRED 自動失效。
  Future<bool> pushHeartbeatIfNeeded(
    SendNavPacketCallback onSendBleNav, {
    Duration interval = BleConstants.navHeartbeatInterval,
    DateTime? now,
  }) async {
    if (_disposed ||
        !_snapshot.isNavigating ||
        _snapshot.guidancePaused ||
        _snapshot.isRerouting) {
      return false;
    }
    final ts = now ?? DateTime.now();
    if (_lastBlePushAt != null && ts.difference(_lastBlePushAt!) < interval) {
      return false;
    }
    await _pushCurrentToBle(onSendBleNav, force: true);
    return true;
  }

  /// 當安全帽剛連上、斷線重連或新增副設備加入時，立即重推目前有效的導航狀態至 OLED
  Future<void> repushCurrentToBle(SendNavPacketCallback onSendBleNav) async {
    if (_disposed || !_snapshot.isNavigating || _snapshot.guidancePaused) {
      return;
    }
    await _pushCurrentToBle(onSendBleNav, force: true);
  }

  void pauseForLocationLoss(SendNavPacketCallback send, {
    String message = '定位失效，導航暫停',
  }) {
    if (!_snapshot.isNavigating || _snapshot.guidancePaused) return;
    _offRouteCounter = 0;
    _turnSmoother.reset();
    _emit(_snapshot.copyWith(
      guidancePaused: true,
      clearMatchedLocation: true,
      clearUpcomingCurve: true,
      sharpCurveAhead: false,
      nextManeuver: NavManeuver.none,
      nextInstructionText: message,
      nextRoadHintAscii: '',
      distanceToNextTurnMeters: 0,
      syncedToOled: false,
      statusMessage: message,
    ));
    unawaited(_pushCurrentToBle(send, force: true));
  }

  /// 依最新真實 GPS 位置、航向與速度更新路線匹配、平滑轉向距離、偏離重算與 OLED 同步
  Future<void> updatePosition({
    required GeoPoint currentPos,
    required double speedKmh,
    double? headingDeg,
    required String googleApiKey,
    required String travelMode,
    bool avoidHighways = true,
    required bool allowDemoFallback,
    required SendNavPacketCallback onSendBleNav,
  }) async {
    final route = _snapshot.activeRoute;
    if (route == null || !_snapshot.isNavigating || _snapshot.isRerouting || _disposed) return;
    final wasPaused = _snapshot.guidancePaused;
    final epoch = _routeEpoch;

    // 1. 檢查是否抵達目的地
    final distToDest = GeoUtils.distanceMeters(currentPos, route.destination);
    if (distToDest <= arrivalThresholdMeters) {
      _emit(_snapshot.copyWith(
        navState: HelmetNavState.arrived,
        nextManeuver: NavManeuver.arrive,
        nextInstructionText: '已抵達目的地：${route.destinationName}',
        nextRoadHintAscii: 'ARRIVED',
        distanceToNextTurnMeters: 0,
        remainingDistanceMeters: 0,
        estimatedTimeRemaining: Duration.zero,
        estimatedArrivalTime: DateTime.now(),
        matchedLocation: route.destination,
        sharpCurveAhead: false,
        clearUpcomingCurve: true,
        isRerouting: false,
        guidancePaused: false,
        statusMessage: '已抵達目的地',
      ));
      await _pushCurrentToBle(onSendBleNav, force: true);
      return;
    }

    // 2. 路線匹配（Snap-to-Polyline + 航向一致判斷 + 前方急彎曲率分析）
    final match = RouteMatcher.matchToPolyline(
      currentPos: currentPos,
      polyline: route.overviewPolyline,
      headingDeg: headingDeg,
      hintSegmentIndex: _lastMatchedSegmentIdx,
    );
    _lastMatchedSegmentIdx = match.segmentIndex;
    final distFromRoute = match.distanceFromRouteMeters;
    final evalPoint =
        distFromRoute <= offRouteThresholdMeters ? match.snappedPoint : currentPos;

    // 離線方位降級模式下不觸發無效偏離重算，直接即時更新直線方位與距離
    if (route.complianceMode == RouteComplianceMode.offlineCompassDegraded) {
      final bearing = GeoUtils.bearingDegrees(currentPos, route.destination).round();
      final smoothedDist = _turnSmoother.smooth(
        stepIndex: 0,
        rawDistanceMeters: distToDest,
      );
      final effectiveMps = speedKmh > 6.0 ? (speedKmh / 3.6) : 8.0;
      final etaDur = Duration(seconds: (smoothedDist / effectiveMps).round());
      _emit(_snapshot.copyWith(
        navState: HelmetNavState.navigating,
        nextManeuver: NavManeuver.none,
        nextInstructionText: '離線方位指引：朝 $bearing° 方向距目的地 ${GeoUtils.formatDistance(smoothedDist)}（無路口資訊）',
        nextRoadHintAscii: 'OFFLINE BRG $bearing',
        distanceToNextTurnMeters: smoothedDist,
        remainingDistanceMeters: smoothedDist,
        estimatedTimeRemaining: etaDur,
        estimatedArrivalTime: DateTime.now().add(etaDur),
        distanceFromRouteMeters: 0,
        matchedLocation: currentPos,
        sharpCurveAhead: false,
        clearUpcomingCurve: true,
        isOfflineDegraded: true,
        isRerouting: false,
        guidancePaused: false,
      ));
      await _pushCurrentToBle(onSendBleNav, force: wasPaused);
      return;
    }

    // 3. 偏離路線偵測與自動重新規劃（離線無網時優雅降級續航，不遺失既有路線與不卡死暫停）
    if (distFromRoute > offRouteThresholdMeters) {
      _offRouteCounter++;
    } else {
      _offRouteCounter = 0;
    }

    if (_offRouteCounter >= offRouteConsecutiveHits && !_snapshot.isRerouting) {
      final now = DateTime.now();
      final canReroute = _lastRerouteAt == null ||
          now.difference(_lastRerouteAt!) >= rerouteCooldown;
      if (canReroute) {
        _lastRerouteAt = now;
        _offRouteCounter = 0;
        _emit(_snapshot.copyWith(
          navState: HelmetNavState.offRoute,
          distanceFromRouteMeters: distFromRoute,
          isRerouting: true,
          guidancePaused: false,
          nextManeuver: NavManeuver.none,
          nextInstructionText: '偏離路線，正在重新規劃...',
          nextRoadHintAscii: 'REROUTING',
          distanceToNextTurnMeters: distToDest,
          statusMessage: '偵測到偏離路線（${distFromRoute.round()}m），正在重新規劃...',
        ));
        unawaited(_pushCurrentToBle(onSendBleNav, force: true));

        try {
          final newRoute = await mapsService.computeRoute(
            origin: currentPos,
            destination: route.destination,
            destinationName: route.destinationName,
            apiKey: googleApiKey,
            allowGoogleRoutes: _allowGoogleRoutes,
            travelMode: travelMode,
            avoidHighways: avoidHighways,
            allowDemoFallback: allowDemoFallback,
            allowOfflineCompassFallback: false,
          );
          if (epoch != _routeEpoch || _disposed || !_snapshot.isNavigating) return;
          await startRoute(
            route: newRoute,
            onSendBleNav: onSendBleNav,
            allowGoogleRoutes: _allowGoogleRoutes,
          );
        } catch (_) {
          if (epoch != _routeEpoch || _disposed || !_snapshot.isNavigating) return;
          final bearing =
              GeoUtils.bearingDegrees(currentPos, route.destination).round();
          final effectiveMps = speedKmh > 6.0 ? (speedKmh / 3.6) : 8.0;
          final etaDur = Duration(seconds: (distToDest / effectiveMps).round());
          _emit(_snapshot.copyWith(
            navState: HelmetNavState.navigating,
            isOfflineDegraded: true,
            isRerouting: false,
            guidancePaused: false,
            nextManeuver: NavManeuver.none,
            nextInstructionText:
                '網路暫時無法重算，已改以方位 $bearing° 引導（距目的地 ${GeoUtils.formatDistance(distToDest)}）',
            nextRoadHintAscii: 'OFFLINE BRG $bearing',
            distanceToNextTurnMeters: distToDest,
            remainingDistanceMeters: distToDest,
            estimatedTimeRemaining: etaDur,
            estimatedArrivalTime: DateTime.now().add(etaDur),
            matchedLocation: currentPos,
            statusMessage:
                '暫時無法取得新路線，已維持方位指引（偏離 ${distFromRoute.round()}m，稍後將自動重試）',
          ));
          unawaited(_pushCurrentToBle(onSendBleNav, force: true));
        }
        return;
      }
    }

    if (_snapshot.guidancePaused && distFromRoute > offRouteThresholdMeters) return;

    // 4. 推進步驟索引（採路線匹配後座標，降低 GPS 飄移誤跳段，並防止高速跨過短步驟時卡死）
    int stepIdx = _snapshot.currentStepIndex.clamp(0, route.steps.length - 1);
    while (stepIdx < route.steps.length - 1) {
      final stepEndDist =
          GeoUtils.distanceMeters(evalPoint, route.steps[stepIdx].endLocation);
      if (stepEndDist <= stepAdvanceThresholdMeters) {
        stepIdx++;
      } else {
        break;
      }
    }

    // 前瞻防卡步驟：若騎士已實際行駛到後面 1~2 個步驟折線上（例如高速通過短匝道未落在 28m 內），平滑推進
    if (stepIdx < route.steps.length - 1 &&
        distFromRoute <= offRouteThresholdMeters) {
      final curStep = route.steps[stepIdx];
      final distFromStart =
          GeoUtils.distanceMeters(evalPoint, curStep.startLocation);
      if (distFromStart >= 30.0) {
        final curPolyDist = curStep.polyline.length >= 2
            ? RouteMatcher.matchToPolyline(
                currentPos: evalPoint,
                polyline: curStep.polyline,
                headingDeg: headingDeg,
              ).distanceFromRouteMeters
            : GeoUtils.distanceMeters(evalPoint, curStep.endLocation);
        final maxLookAhead = (stepIdx + 2).clamp(0, route.steps.length - 1);
        for (int candidate = stepIdx + 1; candidate <= maxLookAhead; candidate++) {
          final candStep = route.steps[candidate];
          if (candStep.polyline.length < 2) continue;
          final candMatch = RouteMatcher.matchToPolyline(
            currentPos: evalPoint,
            polyline: candStep.polyline,
            headingDeg: headingDeg,
          );
          if (candMatch.distanceFromRouteMeters <= 22.0 &&
              candMatch.headingAligned &&
              curPolyDist - candMatch.distanceFromRouteMeters >= 12.0) {
            stepIdx = candidate;
            break;
          }
        }
      }
    }

    final currentStep = route.steps[stepIdx];
    final nextStep =
        (stepIdx + 1 < route.steps.length) ? route.steps[stepIdx + 1] : null;
    final rawDistToTurn =
        GeoUtils.distanceMeters(evalPoint, currentStep.endLocation);
    final smoothedTurnDist = _turnSmoother.smooth(
      stepIndex: stepIdx,
      rawDistanceMeters: rawDistToTurn,
    );

    // 累計剩餘距離與預估剩餘時間
    double remDist = smoothedTurnDist;
    int remDurSec = 0;
    for (int i = stepIdx + 1; i < route.steps.length; i++) {
      remDist += route.steps[i].distanceMeters;
      remDurSec += route.steps[i].durationSeconds;
    }
    final effectiveMps = speedKmh > 6.0 ? (speedKmh / 3.6) : 8.5;
    remDurSec += (smoothedTurnDist / effectiveMps).round();

    final displayManeuver =
        nextStep != null ? nextStep.maneuver : NavManeuver.arrive;
    final displayInstruction =
        nextStep != null ? nextStep.instruction : currentStep.instruction;
    final displayHint =
        nextStep != null ? nextStep.roadHintAscii : currentStep.roadHintAscii;

    final etaDur = Duration(seconds: remDurSec);
    _emit(_snapshot.copyWith(
      navState: HelmetNavState.navigating,
      currentStepIndex: stepIdx,
      nextManeuver: displayManeuver,
      nextInstructionText: displayInstruction,
      nextRoadHintAscii: displayHint,
      distanceToNextTurnMeters: smoothedTurnDist,
      remainingDistanceMeters: remDist,
      estimatedTimeRemaining: etaDur,
      estimatedArrivalTime: DateTime.now().add(etaDur),
      distanceFromRouteMeters: distFromRoute,
      matchedLocation: evalPoint,
      sharpCurveAhead: match.sharpCurveAhead,
      upcomingCurveAngleDeg: match.upcomingCurveAngleDeg,
      clearUpcomingCurve: !match.sharpCurveAhead,
      isRerouting: false,
      guidancePaused: false,
      statusMessage: route.complianceWarning ??
          (route.isDemoRoute
              ? '示範導航中（模擬路線）'
              : '${route.complianceMode.labelZh}・即時同步安全帽 OLED'),
    ));

    await _pushCurrentToBle(onSendBleNav, force: wasPaused);
  }

  /// 手動模擬「偏離路線觸發重新規劃」（Demo Mode 展示測試用）
  Future<void> simulateOffRouteReroute({
    required GeoPoint shiftedOrigin,
    required String googleApiKey,
    required String travelMode,
    required SendNavPacketCallback onSendBleNav,
  }) async {
    final route = _snapshot.activeRoute;
    if (route == null || !_snapshot.isNavigating || _disposed) return;
    final epoch = _routeEpoch;
    _emit(_snapshot.copyWith(
      navState: HelmetNavState.offRoute,
      distanceFromRouteMeters: 82.0,
      isRerouting: true,
      statusMessage: '模擬偏離路線（82m），正在重新規劃並通知 OLED...',
    ));
    await _pushCurrentToBle(onSendBleNav, force: true);
    await Future<void>.delayed(const Duration(milliseconds: 900));
    if (_disposed || epoch != _routeEpoch || !_snapshot.isNavigating) return;
    final rerouted = await mapsService.computeRoute(
      origin: shiftedOrigin,
      destination: route.destination,
      destinationName: route.destinationName,
      apiKey: googleApiKey,
      travelMode: travelMode,
      allowDemoFallback: true,
    );
    if (_disposed || epoch != _routeEpoch || !_snapshot.isNavigating) return;
    await startRoute(
      route: rerouted,
      onSendBleNav: onSendBleNav,
      allowGoogleRoutes: _allowGoogleRoutes,
    );
  }

  int _buildRouteFlags() {
    final route = _snapshot.activeRoute;
    if (route == null) return 0;
    int flags = 0;
    if (route.complianceMode == RouteComplianceMode.googleTwoWheeler) {
      flags |= BleConstants.navFlagTwoWheeler;
    }
    if (route.complianceMode ==
        RouteComplianceMode.automobileFallbackUnverified) {
      flags |= BleConstants.navFlagAutoWarning;
    }
    if (route.complianceMode == RouteComplianceMode.offlineCached ||
        route.complianceMode == RouteComplianceMode.offlineCompassDegraded ||
        _snapshot.isOfflineDegraded) {
      flags |= BleConstants.navFlagOfflineDegrade;
    }
    if (_snapshot.sharpCurveAhead) {
      flags |= BleConstants.navFlagSharpCurve;
    }
    if (route.isDemoRoute) {
      flags |= BleConstants.navFlagDemo;
    }
    return flags;
  }

  Future<void> _pushCurrentToBle(
    SendNavPacketCallback onSendBleNav, {
    required bool force,
  }) async {
    final now = DateTime.now();
    final paused = _snapshot.guidancePaused;
    final navState = paused && _snapshot.navState != HelmetNavState.offRoute
        ? HelmetNavState.linkLostExpired : _snapshot.navState;
    final turnDist = paused ? 0 : _snapshot.distanceToNextTurnMeters.round();
    final stateChanged = navState != _lastPushedState ||
        _snapshot.nextManeuver != _lastPushedManeuver;
    final distChanged = (_lastPushedTurnDist - turnDist).abs() >= 10;
    final heartbeat = _lastBlePushAt == null ||
        now.difference(_lastBlePushAt!) >= const Duration(seconds: 1);

    if (!force && (paused || !stateChanged && !distChanged && !heartbeat)) return;

    final payload = NavInstructionPayload(
      navState: navState,
      maneuver: paused ? NavManeuver.none : _snapshot.nextManeuver,
      turnDistanceMeters: turnDist,
      remainingDistanceMeters: _snapshot.remainingDistanceMeters.round(),
      etaMinutes: _snapshot.estimatedTimeRemaining.inMinutes.clamp(0, 999),
      seq: (++_navSeq) & 0xFFFF,
      roadHintAscii: _snapshot.nextRoadHintAscii,
      issuedAtMs: now.millisecondsSinceEpoch,
      ttlMs: BleConstants.defaultNavTtlMs,
      routeFlags: _buildRouteFlags(),
    );

    final epoch = _routeEpoch;
    final generation = ++_pushGeneration;
    _lastBlePushAt = now;
    _lastPushedManeuver = payload.maneuver;
    _lastPushedState = payload.navState;
    _lastPushedTurnDist = turnDist;
    final ok = await onSendBleNav(payload);
    if (_disposed || epoch != _routeEpoch || generation != _pushGeneration) return;
    _emit(_snapshot.copyWith(
      syncedToOled: ok && !paused,
      lastBleNavSyncAt: ok ? now : _snapshot.lastBleNavSyncAt,
    ));
  }

  void _emit(NavigationSnapshot next) {
    _snapshot = next;
    if (!_snapshotCtrl.isClosed) _snapshotCtrl.add(next);
  }

  Future<void> dispose() async {
    _disposed = true;
    await _snapshotCtrl.close();
  }
}

import '../../models/helmet_telemetry.dart';
import '../../models/nav_models.dart';
import '../navigation/gps_quality_manager.dart';

enum RoadSafetySeverity { info, caution, warning }

/// 道路安全主動提醒（嚴格基於真實感測與路線幾何，絕不虛構道路速限）
class RoadSafetyAdvisory {
  final String code;
  final String title;
  final String detail;
  final RoadSafetySeverity severity;

  const RoadSafetyAdvisory({
    required this.code,
    required this.title,
    required this.detail,
    required this.severity,
  });
}

class RoadSafetyAdvisor {
  RoadSafetyAdvisor._();

  static List<RoadSafetyAdvisory> evaluate({
    required bool enabled,
    required HelmetTelemetry? telemetry,
    required ResolvedGpsState gpsState,
    required NavigationSnapshot nav,
    required Duration? activeRideDuration,
    required bool bleDataStale,
    bool isActiveSession = true,
  }) {
    if (!enabled) return const [];
    final list = <RoadSafetyAdvisory>[];

    // 1. 路線合規提醒（絕不把汽車路線當作合法機車路線）
    final route = nav.activeRoute;
    if (nav.isNavigating && route != null) {
      if (route.complianceMode ==
          RouteComplianceMode.automobileFallbackUnverified) {
        list.add(const RoadSafetyAdvisory(
          code: 'AUTO_ROUTE_WARNING',
          title: '非專用機車路線',
          detail: '請留意機車禁行及兩段式左轉標誌。',
          severity: RoadSafetySeverity.warning,
        ));
      } else if (route.complianceMode ==
              RouteComplianceMode.offlineCompassDegraded ||
          route.complianceMode == RouteComplianceMode.offlineCached) {
        list.add(RoadSafetyAdvisory(
          code: 'OFFLINE_NAV_DEGRADED',
          title: '離線降級導航中',
          detail: route.complianceMode.shortLabelZh,
          severity: RoadSafetySeverity.caution,
        ));
      }
    }

    // 2. 前方真實幾何急彎預告
    if (nav.isNavigating && nav.sharpCurveAhead) {
      final deg = nav.upcomingCurveAngleDeg?.round() ?? 45;
      list.add(RoadSafetyAdvisory(
        code: 'SHARP_CURVE',
        title: '前方彎道角度較大（約 $deg°）',
        detail: '請提前減速並注意對向與視線死角。',
        severity: RoadSafetySeverity.warning,
      ));
    }

    // 3. 騎乘中大傾角提醒（依真實 MPU6050 校正後角度）
    final roll = telemetry?.rollDeg?.abs();
    final spd = gpsState.speedKmh ?? telemetry?.speedKmh ?? 0.0;
    if (telemetry != null &&
        telemetry.imuValid &&
        roll != null &&
        roll >= 35.0 &&
        spd >= 15.0 &&
        telemetry.alarmState == HelmetAlarmState.armed) {
      list.add(RoadSafetyAdvisory(
        code: 'HIGH_LEAN_ANGLE',
        title: '目前傾角達 ${roll.round()}°',
        detail: '過彎傾角偏大，請注意胎面抓地力與路面標線。',
        severity: RoadSafetySeverity.caution,
      ));
    }

    // 4. 連續騎乘疲勞提醒（滿 45 分鐘）
    if (activeRideDuration != null && activeRideDuration.inMinutes >= 45) {
      list.add(RoadSafetyAdvisory(
        code: 'FATIGUE_REST',
        title: '已連續騎乘 ${activeRideDuration.inMinutes} 分鐘',
        detail: '可在安全處停車休息。',
        severity: RoadSafetySeverity.info,
      ));
    }

    // 5. GPS 品質偏弱或 BLE 資料逾時提醒（僅在連線、導航或騎乘錄製等作用中階段提示，避免待機首頁誤報）
    if (bleDataStale) {
      list.add(const RoadSafetyAdvisory(
        code: 'BLE_STALE',
        title: '安全帽資料逾時',
        detail: '請檢查藍牙連線。',
        severity: RoadSafetySeverity.warning,
      ));
    } else if (isActiveSession &&
        (gpsState.quality == GpsQualityGrade.poor ||
            gpsState.quality == GpsQualityGrade.invalid)) {
      list.add(RoadSafetyAdvisory(
        code: 'GPS_WEAK',
        title: '定位品質偏弱',
        detail: gpsState.qualityDetail,
        severity: RoadSafetySeverity.caution,
      ));
    }

    return list;
  }
}

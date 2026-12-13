import 'dart:math' as math;

import '../../core/utils/geo_utils.dart';

/// 路線匹配結果（將原始 GPS 投影至合法路線折線，並分析前方真實道路急彎曲率）
class RouteMatchResult {
  final GeoPoint snappedPoint;
  final double distanceFromRouteMeters;
  final int segmentIndex;
  final double segmentProgressT;
  final double remainingPolylineMeters;
  final bool headingAligned;
  final bool sharpCurveAhead;
  final double? upcomingCurveAngleDeg;

  const RouteMatchResult({
    required this.snappedPoint,
    required this.distanceFromRouteMeters,
    required this.segmentIndex,
    required this.segmentProgressT,
    required this.remainingPolylineMeters,
    required this.headingAligned,
    required this.sharpCurveAhead,
    this.upcomingCurveAngleDeg,
  });
}

/// 路線折線匹配器與幾何急彎分析器
class RouteMatcher {
  RouteMatcher._();

  /// 將騎士座標投影至路線折線（考量航向一致性，避免在平行道路或高架上下層誤吸附）
  static RouteMatchResult matchToPolyline({
    required GeoPoint currentPos,
    required List<GeoPoint> polyline,
    double? headingDeg,
    int? hintSegmentIndex,
  }) {
    if (polyline.isEmpty) {
      return RouteMatchResult(
        snappedPoint: currentPos,
        distanceFromRouteMeters: double.infinity,
        segmentIndex: 0,
        segmentProgressT: 0,
        remainingPolylineMeters: 0,
        headingAligned: true,
        sharpCurveAhead: false,
      );
    }
    if (polyline.length == 1) {
      final d = GeoUtils.distanceMeters(currentPos, polyline.first);
      return RouteMatchResult(
        snappedPoint: polyline.first,
        distanceFromRouteMeters: d,
        segmentIndex: 0,
        segmentProgressT: 0,
        remainingPolylineMeters: d,
        headingAligned: true,
        sharpCurveAhead: false,
      );
    }

    int bestIdx = 0;
    double bestScore = double.infinity;
    double bestDist = double.infinity;
    double bestT = 0;
    GeoPoint bestPoint = polyline.first;
    bool bestAligned = true;

    final startIdx =
        hintSegmentIndex != null ? (hintSegmentIndex - 3).clamp(0, polyline.length - 2) : 0;
    final endIdx =
        hintSegmentIndex != null ? (hintSegmentIndex + 25).clamp(0, polyline.length - 2) : polyline.length - 2;

    void scanRange(int from, int to) {
      for (int i = from; i <= to; i++) {
        final a = polyline[i];
        final b = polyline[i + 1];
        final proj = _projectPointOnSegment(currentPos, a, b);
        final segBearing = GeoUtils.bearingDegrees(a, b);
        bool aligned = true;
        double headingPenalty = 0.0;
        if (headingDeg != null) {
          final diff = _angularDiffDeg(headingDeg, segBearing);
          aligned = diff <= 70.0;
          // 反向或垂直車道施加 20m 等效距離懲罰，減少立交橋／平行線誤匹配
          if (!aligned) headingPenalty = 20.0;
        }
        final score = proj.distanceMeters + headingPenalty;
        if (score < bestScore) {
          bestScore = score;
          bestDist = proj.distanceMeters;
          bestIdx = i;
          bestT = proj.t;
          bestPoint = proj.point;
          bestAligned = aligned;
        }
      }
    }

    scanRange(startIdx, endIdx);
    // 若局部搜尋偏離超過 35m，擴大做全路線掃描以防跳段或繞路切回
    if (bestDist > 35.0 && (startIdx > 0 || endIdx < polyline.length - 2)) {
      scanRange(0, polyline.length - 2);
    }

    // 計算沿路線折線至終點之精確剩餘距離
    double remMeters = GeoUtils.distanceMeters(bestPoint, polyline[bestIdx + 1]);
    for (int i = bestIdx + 1; i < polyline.length - 1; i++) {
      remMeters += GeoUtils.distanceMeters(polyline[i], polyline[i + 1]);
    }

    // 分析前方 35m ~ 180m 路線折線是否存在顯著急彎（角度變化 >= 42°）
    final curve = _detectUpcomingSharpCurve(polyline, bestIdx, bestPoint);

    return RouteMatchResult(
      snappedPoint: bestPoint,
      distanceFromRouteMeters: bestDist,
      segmentIndex: bestIdx,
      segmentProgressT: bestT,
      remainingPolylineMeters: remMeters,
      headingAligned: bestAligned,
      sharpCurveAhead: curve != null && curve >= 42.0,
      upcomingCurveAngleDeg: curve,
    );
  }

  static double? _detectUpcomingSharpCurve(
    List<GeoPoint> polyline,
    int segIdx,
    GeoPoint snappedPoint,
  ) {
    if (polyline.length < 3 || segIdx >= polyline.length - 2) return null;
    double walked = GeoUtils.distanceMeters(snappedPoint, polyline[segIdx + 1]);
    double? maxAngle;

    for (int i = segIdx + 1; i < polyline.length - 1; i++) {
      if (walked > 180.0) break;
      final prev = polyline[i - 1];
      final cur = polyline[i];
      final next = polyline[i + 1];
      final segLen1 = GeoUtils.distanceMeters(prev, cur);
      final segLen2 = GeoUtils.distanceMeters(cur, next);
      if (walked >= 25.0 && segLen1 >= 8.0 && segLen2 >= 8.0) {
        final b1 = GeoUtils.bearingDegrees(prev, cur);
        final b2 = GeoUtils.bearingDegrees(cur, next);
        final turn = _angularDiffDeg(b1, b2);
        if (maxAngle == null || turn > maxAngle) {
          maxAngle = turn;
        }
      }
      walked += segLen2;
    }
    return maxAngle;
  }

  static ({GeoPoint point, double distanceMeters, double t})
      _projectPointOnSegment(GeoPoint p, GeoPoint a, GeoPoint b) {
    final cosLat = math.cos(p.lat * math.pi / 180.0);
    const mPerDegLat = 111320.0;
    final mPerDegLng = 111320.0 * cosLat;

    final px = (p.lng - a.lng) * mPerDegLng;
    final py = (p.lat - a.lat) * mPerDegLat;
    final bx = (b.lng - a.lng) * mPerDegLng;
    final by = (b.lat - a.lat) * mPerDegLat;

    final lenSq = bx * bx + by * by;
    if (lenSq <= 1e-6) {
      return (point: a, distanceMeters: math.sqrt(px * px + py * py), t: 0.0);
    }

    final t = ((px * bx + py * by) / lenSq).clamp(0.0, 1.0);
    final projX = t * bx;
    final projY = t * by;
    final dx = px - projX;
    final dy = py - projY;

    final lat = a.lat + (b.lat - a.lat) * t;
    final lng = a.lng + (b.lng - a.lng) * t;
    return (
      point: GeoPoint(lat, lng),
      distanceMeters: math.sqrt(dx * dx + dy * dy),
      t: t,
    );
  }

  static double _angularDiffDeg(double a, double b) {
    final d = ((a - b).abs()) % 360.0;
    return d > 180.0 ? 360.0 - d : d;
  }
}

/// 轉向距離指數平滑濾波器（消除 GPS 輕微漂移造成 OLED 轉向距離上下跳動）
class TurnDistanceSmoother {
  double? _smoothed;
  int _lastStepIndex = -1;

  void reset() {
    _smoothed = null;
    _lastStepIndex = -1;
  }

  double smooth({
    required int stepIndex,
    required double rawDistanceMeters,
    double alpha = 0.42,
  }) {
    final clampedRaw = rawDistanceMeters < 0 ? 0.0 : rawDistanceMeters;
    // 切換步驟或跳變超過 120m（例如剛重算路線）時立即重置
    if (_smoothed == null ||
        stepIndex != _lastStepIndex ||
        (clampedRaw - _smoothed!).abs() > 120.0) {
      _lastStepIndex = stepIndex;
      _smoothed = clampedRaw;
      return clampedRaw;
    }

    // 當騎士持續靠近路口，抑制 <= 8m 的微小反向倒退跳動
    if (clampedRaw > _smoothed! && (clampedRaw - _smoothed!) <= 8.0) {
      return _smoothed!;
    }

    _smoothed = alpha * clampedRaw + (1.0 - alpha) * _smoothed!;
    return _smoothed!;
  }
}

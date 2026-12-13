import 'dart:math' as math;

/// 輕量經緯度座標結構（不強耦合 google_maps_flutter 以便純 Dart 單元測試）
class GeoPoint {
  final double lat;
  final double lng;

  const GeoPoint(this.lat, this.lng);

  bool get isValid =>
      lat.isFinite && lng.isFinite && lat.abs() <= 90 && lng.abs() <= 180;

  Map<String, dynamic> toJson() => {'lat': lat, 'lng': lng};

  factory GeoPoint.fromJson(Map<String, dynamic> json) => GeoPoint(
        (json['lat'] as num).toDouble(),
        (json['lng'] as num).toDouble(),
      );

  @override
  String toString() => '${lat.toStringAsFixed(6)}, ${lng.toStringAsFixed(6)}';
}

/// 地理距離、Encoded Polyline 解碼、偏離路線偵測與格式化工具
class GeoUtils {
  GeoUtils._();

  static const double _earthRadiusM = 6371000.0;

  /// 使用 Haversine 公式計算兩點球面距離（公尺）
  static double distanceMeters(GeoPoint a, GeoPoint b) {
    final dLat = _toRad(b.lat - a.lat);
    final dLng = _toRad(b.lng - a.lng);
    final lat1 = _toRad(a.lat);
    final lat2 = _toRad(b.lat);

    final sinLat = math.sin(dLat / 2);
    final sinLng = math.sin(dLng / 2);
    final h = sinLat * sinLat + math.cos(lat1) * math.cos(lat2) * sinLng * sinLng;
    return 2 * _earthRadiusM * math.asin(math.min(1.0, math.sqrt(h)));
  }

  /// 計算兩點間真北方位角（0..360 度）
  static double bearingDegrees(GeoPoint from, GeoPoint to) {
    final lat1 = _toRad(from.lat);
    final lat2 = _toRad(to.lat);
    final dLng = _toRad(to.lng - from.lng);
    final y = math.sin(dLng) * math.cos(lat2);
    final x = math.cos(lat1) * math.sin(lat2) -
        math.sin(lat1) * math.cos(lat2) * math.cos(dLng);
    return (math.atan2(y, x) * 180.0 / math.pi + 360.0) % 360.0;
  }

  /// 計算點到路線折線（Polyline）的最短距離（公尺），供偏離路線偵測使用
  static double distanceToPolylineMeters(GeoPoint point, List<GeoPoint> polyline) {
    if (polyline.isEmpty) return double.infinity;
    if (polyline.length == 1) return distanceMeters(point, polyline.first);

    double minDist = double.infinity;
    for (int i = 0; i < polyline.length - 1; i++) {
      final d = _distanceToSegmentMeters(point, polyline[i], polyline[i + 1]);
      if (d < minDist) minDist = d;
    }
    return minDist;
  }

  static double _distanceToSegmentMeters(GeoPoint p, GeoPoint a, GeoPoint b) {
    // 使用區域平面投影（於數公里內誤差 < 0.1%，運算極快）
    final cosLat = math.cos(_toRad(p.lat));
    const mPerDegLat = 111320.0;
    final mPerDegLng = 111320.0 * cosLat;

    final px = (p.lng - a.lng) * mPerDegLng;
    final py = (p.lat - a.lat) * mPerDegLat;
    final bx = (b.lng - a.lng) * mPerDegLng;
    final by = (b.lat - a.lat) * mPerDegLat;

    final lenSq = bx * bx + by * by;
    if (lenSq <= 1e-6) return math.sqrt(px * px + py * py);

    final t = ((px * bx + py * by) / lenSq).clamp(0.0, 1.0);
    final projX = t * bx;
    final projY = t * by;
    final dx = px - projX;
    final dy = py - projY;
    return math.sqrt(dx * dx + dy * dy);
  }

  /// 解碼 Google Encoded Polyline 字串為座標點陣列
  static List<GeoPoint> decodePolyline(String encoded) {
    final points = <GeoPoint>[];
    int index = 0;
    int lat = 0;
    int lng = 0;

    while (index < encoded.length) {
      int b;
      int shift = 0;
      int result = 0;
      do {
        b = encoded.codeUnitAt(index++) - 63;
        result |= (b & 0x1F) << shift;
        shift += 5;
      } while (b >= 0x20 && index < encoded.length);
      final dLat = (result & 1) != 0 ? ~(result >> 1) : (result >> 1);
      lat += dLat;

      shift = 0;
      result = 0;
      while (index < encoded.length) {
        b = encoded.codeUnitAt(index++) - 63;
        result |= (b & 0x1F) << shift;
        shift += 5;
        if (b < 0x20) break;
      }
      final dLng = (result & 1) != 0 ? ~(result >> 1) : (result >> 1);
      lng += dLng;

      points.add(GeoPoint(lat / 1e5, lng / 1e5));
    }
    return points;
  }

  static String formatDistance(double meters) {
    if (meters >= 1000) {
      final km = meters / 1000.0;
      return km >= 10 ? '${km.toStringAsFixed(0)} km' : '${km.toStringAsFixed(1)} km';
    }
    return '${meters.round()} m';
  }

  static String formatDuration(Duration d) {
    final hours = d.inHours;
    final mins = d.inMinutes.remainder(60);
    final secs = d.inSeconds.remainder(60);
    if (hours > 0) {
      return '$hours 小時 $mins 分';
    }
    if (mins > 0) {
      return '$mins 分 $secs 秒';
    }
    return '$secs 秒';
  }

  static String formatDurationShort(Duration d) {
    final hours = d.inHours;
    final mins = d.inMinutes.remainder(60);
    final secs = d.inSeconds.remainder(60);
    return '${hours.toString().padLeft(2, '0')}:'
        '${mins.toString().padLeft(2, '0')}:'
        '${secs.toString().padLeft(2, '0')}';
  }

  static double _toRad(double deg) => deg * math.pi / 180.0;
}

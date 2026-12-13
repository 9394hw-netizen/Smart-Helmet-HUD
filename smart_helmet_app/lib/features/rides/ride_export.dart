import 'package:intl/intl.dart';

import '../../core/utils/geo_utils.dart';
import '../../models/ride_models.dart';

String formatRideSummary(RideRecord ride) {
  final date = DateFormat('yyyy/MM/dd HH:mm').format(ride.startedAt.toLocal());
  return [
    ride.isDemo ? '智慧安全帽 HUD · 模擬騎乘' : '智慧安全帽 HUD · 騎乘摘要',
    '開始時間 $date',
    '騎乘時間 ${GeoUtils.formatDuration(Duration(seconds: ride.durationSeconds))}',
    '行駛距離 ${GeoUtils.formatDistance(ride.distanceMeters)}',
    '平均速度 ${ride.avgSpeedKmh.toStringAsFixed(1)} km/h',
    '最高速度 ${ride.maxSpeedKmh.toStringAsFixed(1)} km/h',
    '警報次數 ${ride.alertCount}',
  ].join('\n');
}

String rideGpxFileName(RideRecord ride) {
  final date = DateFormat("yyyyMMdd'T'HHmmss'Z'")
      .format(ride.startedAt.toUtc());
  return 'smart-helmet-${ride.isDemo ? 'demo-' : ''}$date.gpx';
}

String encodeRideGpx(RideRecord ride) {
  final name = ride.isDemo ? '模擬騎乘 (Demo)' : '智慧安全帽騎乘';
  final start = ride.startedAt.toUtc().toIso8601String();
  final xml = StringBuffer()
    ..writeln('<?xml version="1.0" encoding="UTF-8"?>')
    ..writeln(
      '<gpx xmlns="http://www.topografix.com/GPX/1/1" '
      'version="1.1" creator="Smart Helmet HUD">',
    )
    ..writeln('  <metadata><time>$start</time></metadata>')
    ..writeln('  <trk>')
    ..writeln('    <name>$name</name>');

  var segmentOpen = false;
  for (var i = 0; i < ride.routePoints.length; i++) {
    final point = ride.routePoints[i];
    if (segmentOpen &&
        (ride.routeSegmentStarts.contains(i) || !point.isValid)) {
      xml.writeln('    </trkseg>');
      segmentOpen = false;
    }
    if (!point.isValid) continue;
    if (!segmentOpen) {
      xml.writeln('    <trkseg>');
      segmentOpen = true;
    }
    final lat = point.lat.toStringAsFixed(7);
    final lng = point.lng.toStringAsFixed(7);
    // GPX 1.1 represents the antimeridian as -180 degrees.
    final gpxLng = lng == '180.0000000' ? '-180.0000000' : lng;
    xml.writeln('      <trkpt lat="$lat" lon="$gpxLng"/>');
  }
  if (segmentOpen) xml.writeln('    </trkseg>');

  xml
    ..writeln('  </trk>')
    ..writeln('</gpx>');
  return xml.toString();
}

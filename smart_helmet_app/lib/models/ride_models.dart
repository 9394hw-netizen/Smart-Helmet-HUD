import 'dart:convert';
import 'ride_fix.dart';

import '../core/utils/geo_utils.dart';

/// 單筆騎乘紀錄（儲存於本機 SQLite，V4 擴充騎乘分析與停車位置）
class RideRecord {
  final int? id;
  final DateTime startedAt;
  final DateTime? endedAt;
  final int durationSeconds;
  final double distanceMeters;
  final double avgSpeedKmh;
  final double maxSpeedKmh;
  final int alertCount;
  final bool isDemo;
  final List<GeoPoint> routePoints;
  final Set<int> routeSegmentStarts;
  final String? notes;

  // V4 騎乘進階分析欄位
  final int harshAccelCount;
  final int harshBrakeCount;
  final double maxLeftLeanDeg;
  final double maxRightLeanDeg;
  final double? parkingLat;
  final double? parkingLng;

  const RideRecord({
    this.id,
    required this.startedAt,
    this.endedAt,
    required this.durationSeconds,
    required this.distanceMeters,
    required this.avgSpeedKmh,
    required this.maxSpeedKmh,
    required this.alertCount,
    required this.isDemo,
    required this.routePoints,
    this.routeSegmentStarts = const {},
    this.notes,
    this.harshAccelCount = 0,
    this.harshBrakeCount = 0,
    this.maxLeftLeanDeg = 0,
    this.maxRightLeanDeg = 0,
    this.parkingLat,
    this.parkingLng,
  });

  Map<String, Object?> toDbMap({bool includeSamples = true}) => {
    if (id != null) 'id': id,
    'started_at': startedAt.millisecondsSinceEpoch,
    'ended_at': endedAt?.millisecondsSinceEpoch,
    'duration_seconds': durationSeconds,
    'distance_meters': distanceMeters,
    'avg_speed_kmh': avgSpeedKmh,
    'max_speed_kmh': maxSpeedKmh,
    'alert_count': alertCount,
    'is_demo': isDemo ? 1 : 0,
    'route_json': jsonEncode(encodeRideTrack(routePoints, routeSegmentStarts, includeSamples: includeSamples)),
    'notes': notes,
    'harsh_accel_count': harshAccelCount,
    'harsh_brake_count': harshBrakeCount,
    'max_left_lean_deg': maxLeftLeanDeg,
    'max_right_lean_deg': maxRightLeanDeg,
    'parking_lat': parkingLat,
    'parking_lng': parkingLng,
  };

  factory RideRecord.fromDbMap(Map<String, Object?> map) {
    final rawJson = (map['route_json'] as String?) ?? '[]';
    List<dynamic> track = const [];
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is List) track = decoded;
    } on FormatException {
      // A damaged track does not prevent reading the ride summary.
    }
    final (points, starts) = decodeRideTrack(track);
    return RideRecord(
      id: map['id'] as int?,
      startedAt: DateTime.fromMillisecondsSinceEpoch(map['started_at'] as int),
      endedAt: map['ended_at'] != null
          ? DateTime.fromMillisecondsSinceEpoch(map['ended_at'] as int)
          : null,
      durationSeconds: (map['duration_seconds'] as num).toInt(),
      distanceMeters: (map['distance_meters'] as num).toDouble(),
      avgSpeedKmh: (map['avg_speed_kmh'] as num).toDouble(),
      maxSpeedKmh: (map['max_speed_kmh'] as num).toDouble(),
      alertCount: (map['alert_count'] as num).toInt(),
      isDemo: ((map['is_demo'] as num?) ?? 0) == 1,
      routePoints: points,
      routeSegmentStarts: starts,
      notes: map['notes'] as String?,
      harshAccelCount: ((map['harsh_accel_count'] as num?) ?? 0).toInt(),
      harshBrakeCount: ((map['harsh_brake_count'] as num?) ?? 0).toInt(),
      maxLeftLeanDeg: ((map['max_left_lean_deg'] as num?) ?? 0).toDouble(),
      maxRightLeanDeg: ((map['max_right_lean_deg'] as num?) ?? 0).toDouble(),
      parkingLat: (map['parking_lat'] as num?)?.toDouble(),
      parkingLng: (map['parking_lng'] as num?)?.toDouble(),
    );
  }
}

// Keep the existing coordinate array readable by older builds.
List<Map<String, dynamic>> encodeRideTrack(
  List<GeoPoint> points,
  Set<int> segmentStarts, {
  bool includeSamples = true,
  bool preserveFirstSegmentStart = false,
}) => [
  for (var i = 0; i < points.length; i++)
    {
      ...points[i].toJson(),
      if (points[i] case final RideFix fix when includeSamples) 'sample1': fix.encodeSample(),
      if ((i > 0 || preserveFirstSegmentStart) && segmentStarts.contains(i))
        'segmentStart': true,
    },
];

(List<GeoPoint>, Set<int>) decodeRideTrack(
  List<dynamic> track, {
  bool preserveFirstSegmentStart = false,
}) {
  final points = <GeoPoint>[];
  final starts = <int>{};
  var afterGap = false;
  for (final raw in track) {
    final lat = raw is Map ? raw['lat'] : null;
    final lng = raw is Map ? raw['lng'] : null;
    final point = lat is num && lng is num
        ? GeoPoint(lat.toDouble(), lng.toDouble())
        : null;
    if (point == null || !point.isValid) {
      afterGap = true;
      continue;
    }
    if ((points.isNotEmpty || preserveFirstSegmentStart) &&
        (afterGap || (raw as Map)['segmentStart'] == true)) {
      starts.add(points.length);
    }
    points.add(RideFix.decode(point,(raw as Map)['sample1']));
    afterGap = false;
  }
  return (points, starts);
}

/// 停車位置記憶（自動於騎乘結束／斷線靜止時保存，或由使用者一鍵手動標記）
class ParkingSpot {
  final int? id;
  final DateTime savedAt;
  final double latitude;
  final double longitude;
  final String sourceLabel; // 安全帽 GPS / 手機 GPS / 模擬定位
  final String? note;
  final bool isAutoSaved;
  final bool isDemo;

  const ParkingSpot({
    this.id,
    required this.savedAt,
    required this.latitude,
    required this.longitude,
    required this.sourceLabel,
    this.note,
    this.isAutoSaved = true,
    this.isDemo = false,
  });

  GeoPoint get location => GeoPoint(latitude, longitude);

  Map<String, Object?> toDbMap() => {
        if (id != null) 'id': id,
        'saved_at': savedAt.millisecondsSinceEpoch,
        'latitude': latitude,
        'longitude': longitude,
        'source_label': sourceLabel,
        'note': note,
        'is_auto': isAutoSaved ? 1 : 0,
        'is_demo': isDemo ? 1 : 0,
      };

  factory ParkingSpot.fromDbMap(Map<String, Object?> map) => ParkingSpot(
        id: map['id'] as int?,
        savedAt: DateTime.fromMillisecondsSinceEpoch(map['saved_at'] as int),
        latitude: (map['latitude'] as num).toDouble(),
        longitude: (map['longitude'] as num).toDouble(),
        sourceLabel: (map['source_label'] as String?) ?? 'GPS',
        note: map['note'] as String?,
        isAutoSaved: ((map['is_auto'] as num?) ?? 1) == 1,
        isDemo: ((map['is_demo'] as num?) ?? 0) == 1,
      );
}

/// 異常警報與安全事件紀錄（儲存於本機 SQLite，V4 含唯一 eventId 與事件前後環形緩衝區快照）
class AlertEventRecord {
  final int? id;
  final int? rideId;
  final int eventId;
  final int reasonMask;
  final DateTime timestamp;
  final String eventType; // TILT_COUNTDOWN / ALARM_TRIGGERED / CANCELLED / RECOVERED / LOCATION_SHARED
  final String detail;
  final double? latitude;
  final double? longitude;
  final double? rollDeg;
  final double? pitchDeg;
  final bool isDemo;
  final String? telemetrySnapshotJson;

  const AlertEventRecord({
    this.id,
    this.rideId,
    this.eventId = 0,
    this.reasonMask = 0,
    required this.timestamp,
    required this.eventType,
    required this.detail,
    this.latitude,
    this.longitude,
    this.rollDeg,
    this.pitchDeg,
    this.isDemo = false,
    this.telemetrySnapshotJson,
  });

  int get snapshotSampleCount {
    if (telemetrySnapshotJson == null || telemetrySnapshotJson!.isEmpty) return 0;
    try {
      final decoded = jsonDecode(telemetrySnapshotJson!);
      if (decoded is List) return decoded.length;
    } catch (_) {}
    return 0;
  }

  Map<String, Object?> toDbMap() => {
        if (id != null) 'id': id,
        'ride_id': rideId,
        'event_id': eventId,
        'reason_mask': reasonMask,
        'timestamp': timestamp.millisecondsSinceEpoch,
        'event_type': eventType,
        'detail': detail,
        'latitude': latitude,
        'longitude': longitude,
        'roll_deg': rollDeg,
        'pitch_deg': pitchDeg,
        'is_demo': isDemo ? 1 : 0,
        'telemetry_snapshot_json': telemetrySnapshotJson,
      };

  factory AlertEventRecord.fromDbMap(Map<String, Object?> map) {
    return AlertEventRecord(
      id: map['id'] as int?,
      rideId: map['ride_id'] as int?,
      eventId: ((map['event_id'] as num?) ?? 0).toInt(),
      reasonMask: ((map['reason_mask'] as num?) ?? 0).toInt(),
      timestamp: DateTime.fromMillisecondsSinceEpoch(map['timestamp'] as int),
      eventType: map['event_type'] as String,
      detail: map['detail'] as String,
      latitude: (map['latitude'] as num?)?.toDouble(),
      longitude: (map['longitude'] as num?)?.toDouble(),
      rollDeg: (map['roll_deg'] as num?)?.toDouble(),
      pitchDeg: (map['pitch_deg'] as num?)?.toDouble(),
      isDemo: ((map['is_demo'] as num?) ?? 0) == 1,
      telemetrySnapshotJson: map['telemetry_snapshot_json'] as String?,
    );
  }
}

/// 緊急聯絡人設定（僅在使用者主動確認後才會發送或分享位置）
class EmergencyContact {
  final String name;
  final String phone;
  final String relation;

  const EmergencyContact({
    this.name = '',
    this.phone = '',
    this.relation = '',
  });

  bool get isConfigured => name.trim().isNotEmpty && phone.trim().isNotEmpty;

  Map<String, dynamic> toJson() => {
        'name': name,
        'phone': phone,
        'relation': relation,
      };

  factory EmergencyContact.fromJson(Map<String, dynamic> json) =>
      EmergencyContact(
        name: (json['name'] as String?) ?? '',
        phone: (json['phone'] as String?) ?? '',
        relation: (json['relation'] as String?) ?? '',
      );
}

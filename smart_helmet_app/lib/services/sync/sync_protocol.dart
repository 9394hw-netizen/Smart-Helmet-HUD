import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import '../../core/utils/geo_utils.dart';
import '../../models/helmet_telemetry.dart';
import '../../models/ride_models.dart';
import '../device/device_manager.dart';
import 'sync_crypto.dart';

/// 跨裝置連動封包協定版本與預設網路埠
class SyncProtocol {
  static const int version = 2;
  static const int maxMessageBytes = 8 * 1024 * 1024;
  static const String appTag = 'smart_helmet_hud_sync';
  static const int discoveryUdpPort = 45820;
  static const int defaultWsPort = 45821;

  /// 將使用者輸入的配對碼正規化為大寫英數字串
  static String normalizeGroupCode(String raw) {
    return raw.trim().toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');
  }

  /// 產生群組雜湊識別碼（經 PBKDF2-HMAC-SHA256 強化後輸出 16 hex 房號，不暴露明文配對碼）
  static String computeGroupDigest(String rawCode, {String scope = 'room'}) {
    final clean = normalizeGroupCode(rawCode);
    if (clean.isEmpty) return '';
    return SyncGroupKey.derive(clean).deriveScopedDigest(scope);
  }

  /// 產生目前裝置所屬平台識別字
  static String currentPlatformKey() {
    if (Platform.isIOS) return 'ios';
    if (Platform.isAndroid) return 'android';
    if (Platform.isMacOS) return 'macos';
    return Platform.operatingSystem;
  }

  /// 產生平台中文顯示名稱
  static String platformLabelZh(String key) => switch (key) {
    'ios' => 'iOS',
    'android' => 'Android',
    'macos' => 'macOS',
    _ => key,
  };

  /// 騎乘紀錄跨機合併去重鍵（不含本機自增 id）
  static String rideFingerprint(RideRecord ride) =>
      '${ride.startedAt.millisecondsSinceEpoch}_${ride.durationSeconds}_${ride.isDemo ? 1 : 0}';

  /// 停車位置跨機合併去重鍵
  static String parkingFingerprint(ParkingSpot spot) =>
      '${spot.savedAt.millisecondsSinceEpoch}_${spot.latitude.toStringAsFixed(5)}_${spot.longitude.toStringAsFixed(5)}';

  /// 警報事件跨機合併去重鍵
  static String alertFingerprint(AlertEventRecord event) =>
      '${event.timestamp.millisecondsSinceEpoch}_${event.eventType}_${event.eventId}';
}

/// 連動通道類型
enum SyncTransportKind {
  lanDirect('區網直連'),
  relay('遠端中繼');

  final String labelZh;
  const SyncTransportKind(this.labelZh);
}

/// 夥伴裝置的即時連線與遙測快照
class SyncPeerSnapshot {
  final String deviceId;
  final String deviceName;
  final String platform;
  final SyncTransportKind transport;
  final String? remoteAddress;
  final DateTime lastSeenAt;
  final bool isDemoMode;
  final bool bleConnected;
  final int connectedHelmetCount;
  final String? primaryHelmetName;
  final double? speedKmh;
  final double? rollDeg;
  final double? pitchDeg;
  final double? latitude;
  final double? longitude;
  final HelmetAlarmState alarmState;
  final int alarmSecondsLeft;
  final String? secondaryAlarmDevice;
  final bool isNavigating;
  final String? navDestinationName;
  final double? navDestLat;
  final double? navDestLng;
  final String? navInstruction;
  final double? navDistanceMeters;
  final bool isRecordingRide;
  final double? rideDistanceMeters;

  const SyncPeerSnapshot({
    required this.deviceId,
    required this.deviceName,
    required this.platform,
    required this.transport,
    this.remoteAddress,
    required this.lastSeenAt,
    this.isDemoMode = false,
    this.bleConnected = false,
    this.connectedHelmetCount = 0,
    this.primaryHelmetName,
    this.speedKmh,
    this.rollDeg,
    this.pitchDeg,
    this.latitude,
    this.longitude,
    this.alarmState = HelmetAlarmState.armed,
    this.alarmSecondsLeft = 0,
    this.secondaryAlarmDevice,
    this.isNavigating = false,
    this.navDestinationName,
    this.navDestLat,
    this.navDestLng,
    this.navInstruction,
    this.navDistanceMeters,
    this.isRecordingRide = false,
    this.rideDistanceMeters,
  });

  bool get isUrgentAlarm =>
      alarmState == HelmetAlarmState.countdown ||
      alarmState == HelmetAlarmState.alarm ||
      (secondaryAlarmDevice != null && secondaryAlarmDevice!.isNotEmpty);

  GeoPoint? get location => latitude != null && longitude != null
      ? GeoPoint(latitude!, longitude!)
      : null;

  GeoPoint? get navDestination => navDestLat != null && navDestLng != null
      ? GeoPoint(navDestLat!, navDestLng!)
      : null;

  String get platformLabel => SyncProtocol.platformLabelZh(platform);

  /// 精簡狀態差異指紋：用於「有變化才推送」，避免閒置時重複傳送相同快照造成耗電
  String stateDigest() {
    final spd = speedKmh != null ? speedKmh!.round() : -1;
    final roll = rollDeg != null ? rollDeg!.round() : -999;
    final pitch = pitchDeg != null ? pitchDeg!.round() : -999;
    final latKey = latitude != null ? latitude!.toStringAsFixed(4) : '-';
    final lngKey = longitude != null ? longitude!.toStringAsFixed(4) : '-';
    final navDistBucket = navDistanceMeters != null
        ? (navDistanceMeters! / 10).round()
        : -1;
    final rideDistBucket = rideDistanceMeters != null
        ? (rideDistanceMeters! / 50).round()
        : -1;
    return [
      deviceName,
      isDemoMode ? 1 : 0,
      bleConnected ? 1 : 0,
      connectedHelmetCount,
      primaryHelmetName ?? '',
      spd,
      roll,
      pitch,
      latKey,
      lngKey,
      alarmState.code,
      alarmSecondsLeft,
      secondaryAlarmDevice ?? '',
      isNavigating ? 1 : 0,
      navDestinationName ?? '',
      navInstruction ?? '',
      navDistBucket,
      isRecordingRide ? 1 : 0,
      rideDistBucket,
    ].join('|');
  }

  Map<String, dynamic> toPayloadJson() => {
    'deviceId': deviceId,
    'deviceName': deviceName,
    'platform': platform,
    'isDemoMode': isDemoMode,
    'bleConnected': bleConnected,
    'connectedHelmetCount': connectedHelmetCount,
    'primaryHelmetName': primaryHelmetName,
    'speedKmh': speedKmh,
    'rollDeg': rollDeg,
    'pitchDeg': pitchDeg,
    'latitude': latitude,
    'longitude': longitude,
    'alarmStateCode': alarmState.code,
    'alarmSecondsLeft': alarmSecondsLeft,
    'secondaryAlarmDevice': secondaryAlarmDevice,
    'isNavigating': isNavigating,
    'navDestinationName': navDestinationName,
    'navDestLat': navDestLat,
    'navDestLng': navDestLng,
    'navInstruction': navInstruction,
    'navDistanceMeters': navDistanceMeters,
    'isRecordingRide': isRecordingRide,
    'rideDistanceMeters': rideDistanceMeters,
  };

  factory SyncPeerSnapshot.fromPayloadJson(
    Map<String, dynamic> json, {
    required SyncTransportKind transport,
    String? remoteAddress,
    DateTime? seenAt,
  }) {
    return SyncPeerSnapshot(
      deviceId: (json['deviceId'] as String?) ?? '',
      deviceName: (json['deviceName'] as String?) ?? '連動裝置',
      platform: (json['platform'] as String?) ?? 'unknown',
      transport: transport,
      remoteAddress: remoteAddress,
      lastSeenAt: seenAt ?? DateTime.now(),
      isDemoMode: (json['isDemoMode'] as bool?) ?? false,
      bleConnected: (json['bleConnected'] as bool?) ?? false,
      connectedHelmetCount: ((json['connectedHelmetCount'] as num?) ?? 0)
          .toInt(),
      primaryHelmetName: json['primaryHelmetName'] as String?,
      speedKmh: (json['speedKmh'] as num?)?.toDouble(),
      rollDeg: (json['rollDeg'] as num?)?.toDouble(),
      pitchDeg: (json['pitchDeg'] as num?)?.toDouble(),
      latitude: (json['latitude'] as num?)?.toDouble(),
      longitude: (json['longitude'] as num?)?.toDouble(),
      alarmState: HelmetAlarmState.fromCode(
        ((json['alarmStateCode'] as num?) ?? 0).toInt(),
      ),
      alarmSecondsLeft: ((json['alarmSecondsLeft'] as num?) ?? 0).toInt(),
      secondaryAlarmDevice: json['secondaryAlarmDevice'] as String?,
      isNavigating: (json['isNavigating'] as bool?) ?? false,
      navDestinationName: json['navDestinationName'] as String?,
      navDestLat: (json['navDestLat'] as num?)?.toDouble(),
      navDestLng: (json['navDestLng'] as num?)?.toDouble(),
      navInstruction: json['navInstruction'] as String?,
      navDistanceMeters: (json['navDistanceMeters'] as num?)?.toDouble(),
      isRecordingRide: (json['isRecordingRide'] as bool?) ?? false,
      rideDistanceMeters: (json['rideDistanceMeters'] as num?)?.toDouble(),
    );
  }
}

/// 跨裝置導航接力封包
class NavHandoffPayload {
  final String destinationName;
  final String address;
  final double latitude;
  final double longitude;
  final bool isDemo;
  final String fromDeviceId;
  final String fromDeviceName;

  const NavHandoffPayload({
    required this.destinationName,
    required this.address,
    required this.latitude,
    required this.longitude,
    required this.isDemo,
    required this.fromDeviceId,
    required this.fromDeviceName,
  });

  GeoPoint get location => GeoPoint(latitude, longitude);

  Map<String, dynamic> toJson() => {
    'destinationName': destinationName,
    'address': address,
    'latitude': latitude,
    'longitude': longitude,
    'isDemo': isDemo,
    'fromDeviceId': fromDeviceId,
    'fromDeviceName': fromDeviceName,
  };

  factory NavHandoffPayload.fromJson(Map<String, dynamic> json) {
    return NavHandoffPayload(
      destinationName: (json['destinationName'] as String?) ?? '連動目的地',
      address: (json['address'] as String?) ?? '',
      latitude: ((json['latitude'] as num?) ?? 0).toDouble(),
      longitude: ((json['longitude'] as num?) ?? 0).toDouble(),
      isDemo: (json['isDemo'] as bool?) ?? false,
      fromDeviceId: (json['fromDeviceId'] as String?) ?? '',
      fromDeviceName: (json['fromDeviceName'] as String?) ?? '連動裝置',
    );
  }
}

/// 可安全跨機同步之使用者偏好設定（刻意排除本機 API Key 與單機 BLE 配對綁定）
class SyncableSettingsPayload {
  final int updatedAtMs;
  final String themeModeName;
  final String routeTravelMode;
  final bool avoidHighwaysForTwoWheeler;
  final String gpsSourcePreferenceName;
  final bool roadSafetyAdvisorEnabled;
  final bool autoSaveParkingSpot;
  final EmergencyContact emergencyContact;

  const SyncableSettingsPayload({
    required this.updatedAtMs,
    required this.themeModeName,
    required this.routeTravelMode,
    required this.avoidHighwaysForTwoWheeler,
    required this.gpsSourcePreferenceName,
    required this.roadSafetyAdvisorEnabled,
    required this.autoSaveParkingSpot,
    required this.emergencyContact,
  });

  factory SyncableSettingsPayload.fromDeviceSettings(
    DeviceSettingsState settings, {
    required int updatedAtMs,
  }) {
    return SyncableSettingsPayload(
      updatedAtMs: updatedAtMs,
      themeModeName: settings.themeMode.name,
      routeTravelMode: settings.routeTravelMode,
      avoidHighwaysForTwoWheeler: settings.avoidHighwaysForTwoWheeler,
      gpsSourcePreferenceName: settings.gpsSourcePreference.name,
      roadSafetyAdvisorEnabled: settings.roadSafetyAdvisorEnabled,
      autoSaveParkingSpot: settings.autoSaveParkingSpot,
      emergencyContact: settings.emergencyContact,
    );
  }

  Map<String, dynamic> toJson() => {
    'updatedAtMs': updatedAtMs,
    'themeModeName': themeModeName,
    'routeTravelMode': routeTravelMode,
    'avoidHighwaysForTwoWheeler': avoidHighwaysForTwoWheeler,
    'gpsSourcePreferenceName': gpsSourcePreferenceName,
    'roadSafetyAdvisorEnabled': roadSafetyAdvisorEnabled,
    'autoSaveParkingSpot': autoSaveParkingSpot,
    'emergencyContact': emergencyContact.toJson(),
  };

  factory SyncableSettingsPayload.fromJson(Map<String, dynamic> json) {
    return SyncableSettingsPayload(
      updatedAtMs: ((json['updatedAtMs'] as num?) ?? 0).toInt(),
      themeModeName: (json['themeModeName'] as String?) ?? 'light',
      routeTravelMode: (json['routeTravelMode'] as String?) ?? 'TWO_WHEELER',
      avoidHighwaysForTwoWheeler:
          (json['avoidHighwaysForTwoWheeler'] as bool?) ?? true,
      gpsSourcePreferenceName:
          (json['gpsSourcePreferenceName'] as String?) ?? 'auto',
      roadSafetyAdvisorEnabled:
          (json['roadSafetyAdvisorEnabled'] as bool?) ?? true,
      autoSaveParkingSpot: (json['autoSaveParkingSpot'] as bool?) ?? true,
      emergencyContact: json['emergencyContact'] is Map
          ? EmergencyContact.fromJson(
              Map<String, dynamic>.from(json['emergencyContact'] as Map),
            )
          : const EmergencyContact(),
    );
  }
}

/// 跨裝置增量資料同步包（騎乘紀錄、停車位置、警報歷史、偏好設定）
class DataSyncBundle {
  final List<RideRecord> rides;
  final List<ParkingSpot> parkingSpots;
  final List<AlertEventRecord> alerts;
  final SyncableSettingsPayload? settings;

  const DataSyncBundle({
    this.rides = const [],
    this.parkingSpots = const [],
    this.alerts = const [],
    this.settings,
  });

  static Future<({List<Map<String, dynamic>> batches, bool complete})>
  encodeForTransport(DataSyncBundle bundle) =>
      Isolate.run(bundle._encodeBatches);

  ({List<Map<String, dynamic>> batches, bool complete}) _encodeBatches() {
    const batchTarget = 768 * 1024;
    // 預留 v2 Encrypt-then-MAC 與 Base64 編碼膨脹（約 1.33x）與外層信封空間
    const maxPlaintextPayloadBytes = (SyncProtocol.maxMessageBytes * 3 ~/ 4) - 8192;
    final batches = <Map<String, dynamic>>[];
    var entries = <String, List<Map<String, Object?>>>{};
    var bytes = 0;
    var complete = true;

    void flush() {
      if (entries.isEmpty) return;
      batches.add(entries);
      entries = {};
      bytes = 0;
    }

    void add<T>(
      String category,
      List<T> records,
      Map<String, Object?> Function(T) encode,
    ) {
      for (final record in records) {
        final row = encode(record)..remove('id');
        final size = utf8.encode(jsonEncode(row)).length + 1;
        if (size > maxPlaintextPayloadBytes) {
          complete = false;
          continue;
        }
        if (bytes + size > batchTarget) flush();
        (entries[category] ??= []).add(row);
        bytes += size;
      }
    }

    // OLED 可能含路名及座標，新增的逐點資料只留在錄製裝置。
    add('rides', rides, (ride) => ride.toDbMap(includeSamples: false));
    add('parkingSpots', parkingSpots, (spot) => spot.toDbMap());
    add('alerts', alerts, (alert) => alert.toDbMap()..remove('ride_id'));
    if (settings != null) {
      final json = settings!.toJson();
      final size = utf8.encode(jsonEncode(json)).length;
      if (size <= maxPlaintextPayloadBytes) {
        if (bytes + size > batchTarget) flush();
        batches.add({...entries, 'settings': json});
        entries = {};
      } else {
        complete = false;
      }
    }
    flush();
    return (batches: batches, complete: complete);
  }

  Map<String, dynamic> toJson() => {
    'rides': rides.map((r) => r.toDbMap(includeSamples: false)..remove('id')).toList(),
    'parkingSpots': parkingSpots.map((p) => p.toDbMap()..remove('id')).toList(),
    'alerts': alerts.map((a) => a.toDbMap()..remove('id')).toList(),
    if (settings != null) 'settings': settings!.toJson(),
  };

  factory DataSyncBundle.fromJson(Map<String, dynamic> json) {
    List<T> parseList<T>(
      dynamic raw,
      T Function(Map<String, Object?> map) builder,
    ) {
      if (raw is! List) return const [];
      final out = <T>[];
      for (final item in raw) {
        if (item is Map) {
          try {
            out.add(builder(Map<String, Object?>.from(item)));
          } catch (_) {}
        }
      }
      return out;
    }

    return DataSyncBundle(
      rides: parseList(json['rides'], RideRecord.fromDbMap),
      parkingSpots: parseList(json['parkingSpots'], ParkingSpot.fromDbMap),
      alerts: parseList(json['alerts'], AlertEventRecord.fromDbMap),
      settings: json['settings'] is Map
          ? SyncableSettingsPayload.fromJson(
              Map<String, dynamic>.from(json['settings'] as Map),
            )
          : null,
    );
  }
}

/// 遠端指令封包（例如遠端解除安全帽警報、開始／結束騎乘、同步測試）
class SyncRemoteCommand {
  static const String dismissAlarm = 'dismiss_alarm';
  static const String startRide = 'start_ride';
  static const String stopRide = 'stop_ride';
  static const String stopNavigation = 'stop_navigation';
  static const String ping = 'ping';

  final String command;
  final String fromDeviceId;
  final String fromDeviceName;
  final String? targetDeviceId;

  const SyncRemoteCommand({
    required this.command,
    required this.fromDeviceId,
    required this.fromDeviceName,
    this.targetDeviceId,
  });

  Map<String, dynamic> toJson() => {
    'command': command,
    'fromDeviceId': fromDeviceId,
    'fromDeviceName': fromDeviceName,
    if (targetDeviceId != null) 'targetDeviceId': targetDeviceId,
  };

  factory SyncRemoteCommand.fromJson(Map<String, dynamic> json) {
    return SyncRemoteCommand(
      command: (json['command'] as String?) ?? '',
      fromDeviceId: (json['fromDeviceId'] as String?) ?? '',
      fromDeviceName: (json['fromDeviceName'] as String?) ?? '連動裝置',
      targetDeviceId: json['targetDeviceId'] as String?,
    );
  }
}

/// 統一封包信封（支援區網直連與遠端中繼雙通道共用）
class SyncEnvelope {
  final String type;
  final String msgId;
  final String originDeviceId;
  final String? targetDeviceId;
  final int sentAtMs;
  final Map<String, dynamic> payload;

  const SyncEnvelope({
    required this.type,
    required this.msgId,
    required this.originDeviceId,
    this.targetDeviceId,
    required this.sentAtMs,
    required this.payload,
  });

  Map<String, dynamic> toJson() => {
    'v': SyncProtocol.version,
    'type': type,
    'msgId': msgId,
    'origin': originDeviceId,
    if (targetDeviceId != null) 'target': targetDeviceId,
    'ts': sentAtMs,
    'payload': payload,
  };

  static SyncEnvelope? tryParse(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      return tryParseMap(decoded);
    } catch (_) {
      return null;
    }
  }

  static SyncEnvelope? tryParseMap(Map<dynamic, dynamic> decoded) {
    if (decoded['v'] != SyncProtocol.version) return null;
    final type = decoded['type'];
    final msgId = decoded['msgId'];
    final origin = decoded['origin'];
    final target = decoded['target'];
    final timestamp = decoded['ts'];
    final payload = decoded['payload'];
    if (type is! String ||
        type.isEmpty ||
        type.length > 32 ||
        msgId is! String ||
        msgId.isEmpty ||
        msgId.length > 256 ||
        origin is! String ||
        origin.isEmpty ||
        origin.length > 128 ||
        (target != null &&
            (target is! String || target.isEmpty || target.length > 128)) ||
        timestamp is! int ||
        payload is! Map<String, dynamic>) {
      return null;
    }
    return SyncEnvelope(
      type: type,
      msgId: msgId,
      originDeviceId: origin,
      targetDeviceId: target as String?,
      sentAtMs: timestamp,
      payload: payload,
    );
  }
}

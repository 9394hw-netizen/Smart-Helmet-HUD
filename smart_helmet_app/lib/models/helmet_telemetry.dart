import 'dart:math' as math;

/// 安全帽異常事件狀態（對應 ESP32 FallAlarm::State，V4 新增預觀察階段）
enum HelmetAlarmState {
  armed(0, '待命監控', 'ARMED'),
  countdown(1, '異常倒數中', 'COUNTDOWN'),
  alarm(2, '警報鳴響中', 'ALARM'),
  waitRecovery(3, '等待直立復歸', 'WAIT_RECOVERY'),
  preTrigger(4, '傾角預觀察', 'PRE_TRIGGER');

  final int code;
  final String labelZh;
  final String codeName;

  const HelmetAlarmState(this.code, this.labelZh, this.codeName);

  static HelmetAlarmState fromCode(int code) {
    return HelmetAlarmState.values.firstWhere(
      (e) => e.code == code,
      orElse: () => HelmetAlarmState.armed,
    );
  }
}

/// LED 運作模式
enum HelmetLedMode {
  auto(0, '自動警示'),
  forceOn(1, '強制常亮'),
  forceOff(2, '強制關閉');

  final int code;
  final String labelZh;
  const HelmetLedMode(this.code, this.labelZh);

  static HelmetLedMode fromCode(int code) {
    return HelmetLedMode.values.firstWhere(
      (e) => e.code == code,
      orElse: () => HelmetLedMode.auto,
    );
  }
}

/// OLED 顯示模式
enum HelmetOledMode {
  hud(0, '標準 HUD'),
  bigSpeed(1, '大字速度'),
  navigation(2, '導航 HUD'),
  clock(4, '台灣時間'),
  course(5, 'GPS 航向'),
  status(6, '裝置狀態'),
  sleep(3, '熄屏省電');

  final int code;
  final String labelZh;
  const HelmetOledMode(this.code, this.labelZh);

  static Iterable<HelmetOledMode> available({required bool extended}) =>
      extended ? values : values.where((mode) => mode.code <= sleep.code);

  static HelmetOledMode fromCode(int code) {
    return HelmetOledMode.values.firstWhere(
      (e) => e.code == code,
      orElse: () => HelmetOledMode.hud,
    );
  }
}

/// 導航狀態碼（與 ESP32 HelmetProto::NavState 一致）
enum HelmetNavState {
  idle(0, '待機'),
  navigating(1, '導航中'),
  offRoute(2, '偏離重算中'),
  arrived(3, '已抵達'),
  linkLostExpired(4, '導航來源已中斷／過期');

  final int code;
  final String labelZh;
  const HelmetNavState(this.code, this.labelZh);

  static HelmetNavState fromCode(int code) {
    return HelmetNavState.values.firstWhere(
      (e) => e.code == code,
      orElse: () => HelmetNavState.idle,
    );
  }
}

/// 導航轉向動作（與 ESP32 HelmetProto::NavManeuver 一致）
enum NavManeuver {
  none(0, '無指示', 'NAVIGATE'),
  straight(1, '直行', 'STRAIGHT'),
  left(2, '左轉', 'TURN LEFT'),
  right(3, '右轉', 'TURN RIGHT'),
  slightLeft(4, '靠左微轉', 'KEEP LEFT'),
  slightRight(5, '靠右微轉', 'KEEP RIGHT'),
  uTurn(6, '迴轉', 'U-TURN'),
  arrive(7, '抵達目的地', 'ARRIVED');

  final int code;
  final String labelZh;
  final String asciiLabel;
  const NavManeuver(this.code, this.labelZh, this.asciiLabel);

  static NavManeuver fromCode(int code) {
    return NavManeuver.values.firstWhere(
      (e) => e.code == code,
      orElse: () => NavManeuver.none,
    );
  }

  /// 將 Google Routes API v2 的 maneuver 字串映射為安全帽 HUD 圖示代碼
  static NavManeuver fromGoogleManeuver(String? raw) {
    switch ((raw ?? '').toUpperCase()) {
      case 'TURN_LEFT':
      case 'TURN_SHARP_LEFT':
      case 'RAMP_LEFT':
      case 'FORK_LEFT':
      case 'ROUNDABOUT_LEFT':
        return NavManeuver.left;
      case 'TURN_RIGHT':
      case 'TURN_SHARP_RIGHT':
      case 'RAMP_RIGHT':
      case 'FORK_RIGHT':
      case 'ROUNDABOUT_RIGHT':
        return NavManeuver.right;
      case 'TURN_SLIGHT_LEFT':
      case 'KEEP_LEFT':
        return NavManeuver.slightLeft;
      case 'TURN_SLIGHT_RIGHT':
      case 'KEEP_RIGHT':
        return NavManeuver.slightRight;
      case 'UTURN_LEFT':
      case 'UTURN_RIGHT':
        return NavManeuver.uTurn;
      case 'ARRIVE':
      case 'DESTINATION':
        return NavManeuver.arrive;
      case 'STRAIGHT':
      case 'DEPART':
      case 'NAME_CHANGE':
      case 'MERGE':
      default:
        return NavManeuver.straight;
    }
  }
}

/// BLE v4 指令回執狀態碼（對應 ESP32 HelmetProto::AckStatus）
enum BleAckStatus {
  ok(0, '已確認'),
  rejectedBadCrc(1, 'CRC 校驗失敗'),
  rejectedExpired(2, '封包已過期'),
  rejectedUnauthorized(3, '未授權存取'),
  rejectedInvalidArg(4, '無效參數'),
  busyOrMuted(5, '裝置忙碌或靜音中'),
  eventRecorded(6, '安全事件通知');

  final int code;
  final String labelZh;
  const BleAckStatus(this.code, this.labelZh);

  static BleAckStatus fromCode(int code) {
    return BleAckStatus.values.firstWhere(
      (e) => e.code == code,
      orElse: () => BleAckStatus.rejectedInvalidArg,
    );
  }
}

/// BLE v4 指令 ACK 與裝置事件回報（24 bytes + CRC-16）
class BleAckEvent {
  final int ackSeq;
  final int refPktType;
  final int cmdCode;
  final BleAckStatus status;
  final int reasonMask;
  final int deviceUptimeMs;
  final int eventId;
  final int grantedToken;
  final int ringSampleCount;
  final DateTime receivedAt;

  const BleAckEvent({
    required this.ackSeq,
    required this.refPktType,
    required this.cmdCode,
    required this.status,
    required this.reasonMask,
    required this.deviceUptimeMs,
    required this.eventId,
    required this.grantedToken,
    required this.ringSampleCount,
    required this.receivedAt,
  });

  bool get isSuccess =>
      status == BleAckStatus.ok || status == BleAckStatus.eventRecorded;
}

/// ESP32-S3 透過 BLE 推送之完整即時遙測資料（支援 v4 / v3 / v2，絕不虛構無效數值）
class HelmetTelemetry {
  final int protocolVersion;
  final int seq;
  final int uptimeMs;
  final DateTime receivedAt;
  final bool isDemo;

  // 狀態旗標
  final bool gpsFix;
  final bool gpsSpeedValid;
  final bool imuValid;
  final bool gpsReceiving;
  final bool detectEnabled;
  final bool buzzerMuted;
  final bool ledOn;
  final bool buzzerOn;
  final bool buttonPressed;
  final bool oledOk;
  final bool navActive;
  final bool batterySensorPresent;
  final bool gpsAltValid;
  final bool gpsCourseValid;
  final bool gpsTimeValid;
  final bool hasLastFix;

  // 警報狀態
  final HelmetAlarmState alarmState;
  final int secondsLeft;

  // GPS 感測值（僅在對應 Valid=true 時有效，無效時為 null）
  final double? speedKmh;
  final double? latitude;
  final double? longitude;
  final double? altitudeMeters;
  final double? courseDeg;
  final int satsUsed;
  final int satsView;
  final int? firstSnr;
  final int gpsBytes;
  final int gpsChecksumOk;
  final int gpsChecksumFail;
  final String? twTimeText;

  // MPU6050 感測值（僅在 imuValid=true 時有效）
  final double? accelX;
  final double? accelY;
  final double? accelZ;
  final double? rollDeg;
  final double? pitchDeg;

  // 硬體控制設定回傳
  final HelmetLedMode ledMode;
  final HelmetOledMode oledMode;
  final bool supportsExtendedOledModes;
  final int tiltThresholdDeg;
  final int telemetryHz;
  final int oledContrast;
  final int? batteryPercent; // 僅於 batterySensorPresent=true 時有值

  // 導航與韌體資訊
  final HelmetNavState navState;
  final NavManeuver navManeuver;
  final int fwMajor;
  final int fwMinor;

  // V4 擴充可靠度與安全欄位（v2/v3 連線時使用安全預設值）
  final int ttlMs;
  final int activeEventId;
  final bool authSessionValid;
  final bool imuCalibrated;
  final bool impactDetected;
  final bool freefallDetected;
  final bool stationary;
  final bool speedDropDetected;
  final bool navExpiredFlag;
  final bool ringBufferFrozen;
  final double? peakImpactG;
  final double? gpsHdop; // 僅於裝置回報有效 HDOP 時提供，絕不虛構
  final double calRollOffsetDeg;
  final double calPitchOffsetDeg;

  const HelmetTelemetry({
    required this.protocolVersion,
    required this.seq,
    required this.uptimeMs,
    required this.receivedAt,
    this.isDemo = false,
    required this.gpsFix,
    required this.gpsSpeedValid,
    required this.imuValid,
    required this.gpsReceiving,
    required this.detectEnabled,
    required this.buzzerMuted,
    required this.ledOn,
    required this.buzzerOn,
    required this.buttonPressed,
    required this.oledOk,
    required this.navActive,
    required this.batterySensorPresent,
    required this.gpsAltValid,
    required this.gpsCourseValid,
    required this.gpsTimeValid,
    required this.hasLastFix,
    required this.alarmState,
    required this.secondsLeft,
    this.speedKmh,
    this.latitude,
    this.longitude,
    this.altitudeMeters,
    this.courseDeg,
    required this.satsUsed,
    required this.satsView,
    this.firstSnr,
    required this.gpsBytes,
    required this.gpsChecksumOk,
    required this.gpsChecksumFail,
    this.twTimeText,
    this.accelX,
    this.accelY,
    this.accelZ,
    this.rollDeg,
    this.pitchDeg,
    required this.ledMode,
    required this.oledMode,
    this.supportsExtendedOledModes = false,
    required this.tiltThresholdDeg,
    required this.telemetryHz,
    required this.oledContrast,
    this.batteryPercent,
    required this.navState,
    required this.navManeuver,
    required this.fwMajor,
    required this.fwMinor,
    this.ttlMs = 2500,
    this.activeEventId = 0,
    this.authSessionValid = false,
    this.imuCalibrated = false,
    this.impactDetected = false,
    this.freefallDetected = false,
    this.stationary = true,
    this.speedDropDetected = false,
    this.navExpiredFlag = false,
    this.ringBufferFrozen = false,
    this.peakImpactG,
    this.gpsHdop,
    this.calRollOffsetDeg = 0.0,
    this.calPitchOffsetDeg = 0.0,
  });

  String get firmwareVersionText => 'v$fwMajor.$fwMinor (P$protocolVersion)';

  bool isExpiredAt(DateTime now) =>
      now.difference(receivedAt).inMilliseconds > ttlMs;

  String get gpsStatusLabel {
    if (gpsFix) {
      if (gpsHdop != null) {
        return '已定位 ($satsUsed 顆 · HDOP ${gpsHdop!.toStringAsFixed(1)})';
      }
      return '已定位 ($satsUsed 顆)';
    }
    if (gpsReceiving) return '搜尋衛星中 (可見 $satsView)';
    return '無 GPS 訊號';
  }

  double? get totalG {
    if (!imuValid || accelX == null || accelY == null || accelZ == null) {
      return null;
    }
    final x = accelX!;
    final y = accelY!;
    final z = accelZ!;
    return math.sqrt(x * x + y * y + z * z);
  }
}

/// 感測器歷史取樣點（供 MPU6050 即時折線圖與事件環形緩衝區使用）
class SensorSamplePoint {
  final DateTime timestamp;
  final double ax;
  final double ay;
  final double az;
  final double roll;
  final double pitch;
  final double? speedKmh;
  final HelmetAlarmState alarmState;
  final bool impactDetected;

  const SensorSamplePoint({
    required this.timestamp,
    required this.ax,
    required this.ay,
    required this.az,
    required this.roll,
    required this.pitch,
    this.speedKmh,
    this.alarmState = HelmetAlarmState.armed,
    this.impactDetected = false,
  });

  double get totalG => math.sqrt(ax * ax + ay * ay + az * az);

  Map<String, dynamic> toJson() => {
        'ts': timestamp.millisecondsSinceEpoch,
        'ax': double.parse(ax.toStringAsFixed(3)),
        'ay': double.parse(ay.toStringAsFixed(3)),
        'az': double.parse(az.toStringAsFixed(3)),
        'r': double.parse(roll.toStringAsFixed(1)),
        'p': double.parse(pitch.toStringAsFixed(1)),
        if (speedKmh != null) 'spd': double.parse(speedKmh!.toStringAsFixed(1)),
        'st': alarmState.code,
        if (impactDetected) 'imp': 1,
      };
}

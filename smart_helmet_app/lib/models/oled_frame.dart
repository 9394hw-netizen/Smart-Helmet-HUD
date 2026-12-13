import 'helmet_telemetry.dart';

/// 實體 OLED 畫面模式（與 ESP32 HelmetProto::OledFrameMode 一對一對應，含 V4 新增狀態）
enum OledFrameMode {
  hud(0, '標準 HUD'),
  bigSpeed(1, '大字速度'),
  navigation(2, '導航 HUD'),
  sleep(3, '熄屏省電'),
  countdown(4, '異常倒數'),
  alarm(5, '警報啟動'),
  waitRecovery(6, '等待復歸'),
  calibrating(7, '姿態校正中'),
  navExpired(8, '導航中斷提示'),
  clock(9, '台灣時間'),
  course(10, 'GPS 航向'),
  status(11, '裝置狀態');

  final int code;
  final String labelZh;
  const OledFrameMode(this.code, this.labelZh);

  bool get usesLargeText => this == bigSpeed || this == clock || this == course;

  static OledFrameMode fromCode(int code) {
    return OledFrameMode.values.firstWhere(
      (e) => e.code == code,
      orElse: () => OledFrameMode.hud,
    );
  }
}

/// 與安全帽實體 128x64 OLED 共享單一資料來源之結構化畫面快照
class OledMirrorFrame {
  final int protocolVersion;
  final int seq;
  final OledFrameMode mode;
  final NavManeuver navIcon;
  final bool invertedHeader;
  final bool blanked;
  final bool bigHero;
  final bool navSplit;
  final bool bleConnected;
  final bool calibrated;
  final bool authOk;
  final int contrast;
  final String heroText;
  final String heroUnit;
  final List<String> lines;
  final int uptimeMs;
  final int ttlMs;
  final int eventIdLow;
  final DateTime receivedAt;
  final bool isDemo;
  final bool synthesizedFromV2;

  const OledMirrorFrame({
    this.protocolVersion = 4,
    required this.seq,
    required this.mode,
    required this.navIcon,
    required this.invertedHeader,
    required this.blanked,
    required this.bigHero,
    required this.navSplit,
    required this.bleConnected,
    this.calibrated = false,
    this.authOk = false,
    required this.contrast,
    required this.heroText,
    required this.heroUnit,
    required this.lines,
    this.uptimeMs = 0,
    this.ttlMs = 3000,
    this.eventIdLow = 0,
    required this.receivedAt,
    this.isDemo = false,
    this.synthesizedFromV2 = false,
  });

  bool isExpiredAt(DateTime now) =>
      now.difference(receivedAt).inMilliseconds > ttlMs;

  /// 僅用於向下相容舊版 v2 韌體（不送 OLED Mirror 封包時）依同一份遙測還原畫面；
  /// v3/v4 韌體會直接透過 f65015a4 傳回實體 OLED 繪圖結構。
  factory OledMirrorFrame.fromTelemetryFallback(
    HelmetTelemetry t, {
    required bool bleConnected,
  }) {
    final now = t.receivedAt;
    if (t.alarmState == HelmetAlarmState.countdown) {
      return OledMirrorFrame(
        protocolVersion: t.protocolVersion,
        seq: t.seq,
        mode: OledFrameMode.countdown,
        navIcon: NavManeuver.none,
        invertedHeader: true,
        blanked: false,
        bigHero: true,
        navSplit: false,
        bleConnected: bleConnected,
        calibrated: t.imuCalibrated,
        authOk: t.authSessionValid,
        contrast: t.oledContrast,
        heroText: '${t.secondsLeft}s',
        heroUnit: 'CANCEL',
        lines: [
          t.activeEventId > 0
              ? 'ALERT #${t.activeEventId} (SILENT)'
              : 'COUNTDOWN (SILENT)',
          '',
          'PRESS BTN OR APP',
          t.buzzerMuted ? 'BUZZER MUTED BY APP' : 'BUZZER SILENT',
          '',
          t.gpsFix && t.latitude != null && t.longitude != null
              ? '${t.latitude!.toStringAsFixed(4)},${t.longitude!.toStringAsFixed(4)}'
              : 'GPS ${t.gpsReceiving ? "NO_FIX" : "NO_DATA"} V:${t.satsView}',
        ],
        uptimeMs: t.uptimeMs,
        ttlMs: t.ttlMs,
        eventIdLow: t.activeEventId & 0xFFFF,
        receivedAt: now,
        isDemo: t.isDemo,
        synthesizedFromV2: true,
      );
    }
    if (t.alarmState == HelmetAlarmState.alarm) {
      return OledMirrorFrame(
        protocolVersion: t.protocolVersion,
        seq: t.seq,
        mode: OledFrameMode.alarm,
        navIcon: NavManeuver.none,
        invertedHeader: true,
        blanked: false,
        bigHero: true,
        navSplit: false,
        bleConnected: bleConnected,
        calibrated: t.imuCalibrated,
        authOk: t.authSessionValid,
        contrast: t.oledContrast,
        heroText: 'ALARM!',
        heroUnit: 'ACTIVE',
        lines: [
          t.activeEventId > 0
              ? '!! ALARM #${t.activeEventId} !!'
              : '!! ALARM ACTIVE !!',
          '',
          t.buzzerMuted ? 'BUZZER MUTED BY APP' : 'BUZZER ACTIVE',
          'BTN(G41) TO SILENCE',
          t.imuValid ? 'CHECK RIDER' : 'IMU LOST / CHECK',
          t.gpsFix && t.latitude != null && t.longitude != null
              ? '${t.latitude!.toStringAsFixed(4)},${t.longitude!.toStringAsFixed(4)}'
              : 'GPS ${t.gpsReceiving ? "NO_FIX" : "NO_DATA"}',
        ],
        uptimeMs: t.uptimeMs,
        ttlMs: t.ttlMs,
        eventIdLow: t.activeEventId & 0xFFFF,
        receivedAt: now,
        isDemo: t.isDemo,
        synthesizedFromV2: true,
      );
    }
    if (t.alarmState == HelmetAlarmState.waitRecovery) {
      return OledMirrorFrame(
        protocolVersion: t.protocolVersion,
        seq: t.seq,
        mode: OledFrameMode.waitRecovery,
        navIcon: NavManeuver.none,
        invertedHeader: false,
        blanked: false,
        bigHero: false,
        navSplit: false,
        bleConnected: bleConnected,
        calibrated: t.imuCalibrated,
        authOk: t.authSessionValid,
        contrast: t.oledContrast,
        heroText: '',
        heroUnit: '',
        lines: [
          'WAIT_RECOVERY',
          'ALARM CANCELLED',
          'HOLD UPRIGHT 3s',
          'RELEASE BUTTON',
          '',
          t.imuValid && t.rollDeg != null && t.pitchDeg != null
              ? 'R ${t.rollDeg!.toStringAsFixed(0)}  P ${t.pitchDeg!.toStringAsFixed(0)}'
              : 'IMU LOST',
        ],
        uptimeMs: t.uptimeMs,
        ttlMs: t.ttlMs,
        receivedAt: now,
        isDemo: t.isDemo,
        synthesizedFromV2: true,
      );
    }
    if (t.oledMode == HelmetOledMode.sleep) {
      return OledMirrorFrame(
        protocolVersion: t.protocolVersion,
        seq: t.seq,
        mode: OledFrameMode.sleep,
        navIcon: NavManeuver.none,
        invertedHeader: false,
        blanked: true,
        bigHero: false,
        navSplit: false,
        bleConnected: bleConnected,
        calibrated: t.imuCalibrated,
        authOk: t.authSessionValid,
        contrast: t.oledContrast,
        heroText: '',
        heroUnit: '',
        lines: const ['OLED SLEEP MODE', '', '', '', '', ''],
        uptimeMs: t.uptimeMs,
        ttlMs: t.ttlMs,
        receivedAt: now,
        isDemo: t.isDemo,
        synthesizedFromV2: true,
      );
    }
    if (t.oledMode == HelmetOledMode.bigSpeed) {
      return OledMirrorFrame(
        protocolVersion: t.protocolVersion,
        seq: t.seq,
        mode: OledFrameMode.bigSpeed,
        navIcon: NavManeuver.none,
        invertedHeader: false,
        blanked: false,
        bigHero: true,
        navSplit: false,
        bleConnected: bleConnected,
        calibrated: t.imuCalibrated,
        authOk: t.authSessionValid,
        contrast: t.oledContrast,
        heroText: t.gpsSpeedValid && t.speedKmh != null
            ? t.speedKmh!.toStringAsFixed(1).padLeft(4)
            : '--.-',
        heroUnit: 'km/h',
        lines: [
          '${t.detectEnabled ? "ARM" : "PAU"} ${bleConnected ? "BT" : "--"} ${t.gpsFix ? "FIX" : (t.gpsReceiving ? "NOF" : "NOG")} S:${t.satsUsed}',
          '',
          '',
          '',
          t.imuValid && t.rollDeg != null && t.pitchDeg != null
              ? 'R${t.rollDeg!.toStringAsFixed(0).padLeft(3)} P${t.pitchDeg!.toStringAsFixed(0).padLeft(3)} ${t.imuCalibrated ? "CAL" : "RAW"}'
              : 'IMU LOST',
          'LED:${t.ledMode.code == 1
              ? "ON"
              : t.ledMode.code == 2
              ? "OFF"
              : "AUTO"} ${t.buzzerMuted ? "MUTE" : "SND"} T:${t.tiltThresholdDeg}',
        ],
        uptimeMs: t.uptimeMs,
        ttlMs: t.ttlMs,
        receivedAt: now,
        isDemo: t.isDemo,
        synthesizedFromV2: true,
      );
    }

    if (t.oledMode.code > HelmetOledMode.sleep.code) {
      return _extendedMode(t, bleConnected: bleConnected);
    }

    final stTag = t.alarmState == HelmetAlarmState.preTrigger
        ? 'TILT!'
        : (t.detectEnabled ? 'ARMED' : 'PAUSE');
    final btTag = bleConnected ? 'BT' : 'IND';
    final l0 = t.gpsFix
        ? '$stTag $btTag FIX S:${t.satsUsed}'
        : t.gpsReceiving
        ? '$stTag $btTag NOFIX V:${t.satsView}'
        : '$stTag $btTag NO GPS';
    final l1 = t.gpsSpeedValid && t.speedKmh != null
        ? 'SPD ${t.speedKmh!.toStringAsFixed(1).padLeft(4)} km/h'
        : t.gpsReceiving
        ? 'GPS RX OK U:${t.satsUsed} V:${t.satsView}'
        : 'GPS NO DATA (G14)';
    final l2 = t.gpsFix && t.latitude != null
        ? 'LAT ${t.latitude!.toStringAsFixed(5)}'
        : 'LAT --';
    final l3 = t.gpsFix && t.longitude != null
        ? 'LON ${t.longitude!.toStringAsFixed(5)}'
        : 'LON --';
    final l4 = t.imuValid && t.rollDeg != null && t.pitchDeg != null
        ? 'R${t.rollDeg!.toStringAsFixed(0).padLeft(3)} P${t.pitchDeg!.toStringAsFixed(0).padLeft(3)} ${t.imuCalibrated ? "C" : "R"} T:${t.tiltThresholdDeg}'
        : 'IMU LOST';
    final l5 = t.twTimeText != null
        ? 'TW ${t.twTimeText} ${t.buzzerMuted ? "MUTE" : "BLE"}'
        : 'LED:${t.ledMode.code == 1
              ? "ON"
              : t.ledMode.code == 2
              ? "OFF"
              : "AUTO"} ${t.buzzerMuted ? "MUTE" : "SND"} BLE';

    return OledMirrorFrame(
      protocolVersion: t.protocolVersion,
      seq: t.seq,
      mode: OledFrameMode.hud,
      navIcon: NavManeuver.none,
      invertedHeader: false,
      blanked: false,
      bigHero: false,
      navSplit: false,
      bleConnected: bleConnected,
      calibrated: t.imuCalibrated,
      authOk: t.authSessionValid,
      contrast: t.oledContrast,
      heroText: '',
      heroUnit: '',
      lines: [l0, l1, l2, l3, l4, l5],
      uptimeMs: t.uptimeMs,
      ttlMs: t.ttlMs,
      receivedAt: now,
      isDemo: t.isDemo,
      synthesizedFromV2: true,
    );
  }

  static OledMirrorFrame _extendedMode(
    HelmetTelemetry t, {
    required bool bleConnected,
  }) {
    final OledFrameMode mode;
    final List<String> lines;
    var hero = '';
    var unit = '';
    switch (t.oledMode) {
      case HelmetOledMode.clock:
        mode = OledFrameMode.clock;
        final time = t.twTimeText;
        final valid = t.gpsTimeValid && time != null && time.length == 8;
        hero = valid ? time.substring(0, 5) : '--:--';
        lines = [
          'TAIWAN TIME',
          hero,
          '',
          '',
          valid ? 'GPS TIME' : 'WAITING FOR GPS TIME',
          'UTC+8',
        ];
      case HelmetOledMode.course:
        mode = OledFrameMode.course;
        final course = t.courseDeg;
        final speed = t.speedKmh;
        final valid =
            t.gpsFix &&
            t.gpsCourseValid &&
            t.gpsSpeedValid &&
            course != null &&
            course.isFinite &&
            course >= 0 &&
            course <= 360 &&
            speed != null &&
            speed.isFinite &&
            speed >= 5;
        hero = '---';
        if (valid) {
          const directions = ['N', 'NE', 'E', 'SE', 'S', 'SW', 'W', 'NW'];
          hero = (course.round() % 360).toString().padLeft(3, '0');
          unit = directions[((course + 22.5) / 45).floor() % 8];
        }
        lines = [
          'GPS COURSE',
          valid ? '$hero DEG $unit' : '',
          '',
          '',
          valid ? 'DIRECTION OF TRAVEL' : 'NEEDS GPS + MOVEMENT',
          '',
        ];
      case HelmetOledMode.status:
        mode = OledFrameMode.status;
        final gps = t.gpsFix ? 'FIX' : (t.gpsReceiving ? 'NO_FIX' : 'NO_DATA');
        final imu = !t.imuValid
            ? 'IMU LOST'
            : (t.imuCalibrated ? 'IMU CALIBRATED' : 'IMU RAW');
        final monitor = !t.detectEnabled
            ? 'PAUSED'
            : (t.imuValid ? 'ON' : 'WAIT');
        lines = [
          'HELMET STATUS',
          'GPS $gps  SAT ${t.satsUsed}',
          imu,
          bleConnected ? 'BLE CONNECTED' : 'BLE OFFLINE',
          'FALL MONITOR $monitor',
          'LED ${t.ledOn ? "ON" : "OFF"}  SOUND ${t.buzzerMuted ? "MUTE" : "READY"}',
        ];
      default:
        throw ArgumentError.value(t.oledMode, 'oledMode');
    }

    return OledMirrorFrame(
      protocolVersion: t.protocolVersion,
      seq: t.seq,
      mode: mode,
      navIcon: NavManeuver.none,
      invertedHeader: false,
      blanked: false,
      bigHero: mode.usesLargeText,
      navSplit: false,
      bleConnected: bleConnected,
      calibrated: t.imuCalibrated,
      authOk: t.authSessionValid,
      contrast: t.oledContrast,
      heroText: hero,
      heroUnit: unit,
      lines: lines,
      uptimeMs: t.uptimeMs,
      ttlMs: t.ttlMs,
      receivedAt: t.receivedAt,
      isDemo: t.isDemo,
    );
  }
}

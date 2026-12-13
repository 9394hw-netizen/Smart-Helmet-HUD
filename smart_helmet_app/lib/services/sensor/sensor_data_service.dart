import 'dart:async';
import 'dart:math' as math;

import '../../core/constants/ble_constants.dart';
import '../../core/utils/geo_utils.dart';
import '../../models/helmet_telemetry.dart';
import '../../models/nav_models.dart';
import '../../models/oled_frame.dart';

/// 感測資料服務與高擬真 V4 Demo Mode 模擬器
/// - 實體連線模式：只忠實轉發 ESP32-S3 BLE 傳來之真實感測與 OLED 資料，絕不補造數值。
/// - Demo Mode：以 8 Hz 模擬完整 V4 硬體行為（含零點校正進度、多條件異常狀態機、事件 ID、HDOP、
///   OLED Mirror v4 全狀態版面），並於每一筆資料明確標記 `isDemo = true`。
class SensorDataService {
  static const int maxHistorySamples = 90;

  final _telemetryCtrl = StreamController<HelmetTelemetry>.broadcast();
  final _oledCtrl = StreamController<OledMirrorFrame>.broadcast();

  Stream<HelmetTelemetry> get telemetryStream => _telemetryCtrl.stream;
  Stream<OledMirrorFrame> get oledFrameStream => _oledCtrl.stream;

  final List<SensorSamplePoint> _history = [];
  List<SensorSamplePoint> get history => List.unmodifiable(_history);

  final List<DateTime> _recentRxTimestamps = [];
  double _measuredHz = 0.0;
  double get measuredHz => _measuredHz;

  HelmetTelemetry? _latestTelemetry;
  HelmetTelemetry? get latestTelemetry => _latestTelemetry;

  OledMirrorFrame? _latestOledFrame;
  OledMirrorFrame? get latestOledFrame => _latestOledFrame;

  // ==================== Demo Mode 內部虛擬安全帽 V4 狀態機 ====================
  Timer? _demoTimer;
  bool _demoRunning = false;
  int _demoSeq = 0;
  int _demoStartMs = 0;
  double _demoPhase = 0.0;

  final List<GeoPoint> _demoLoopPath = const [
    GeoPoint(25.033964, 121.564468),
    GeoPoint(25.033980, 121.559200),
    GeoPoint(25.033400, 121.553500),
    GeoPoint(25.033250, 121.547600),
    GeoPoint(25.033200, 121.542500),
    GeoPoint(25.029659, 121.536287),
    GeoPoint(25.029900, 121.545000),
    GeoPoint(25.031500, 121.556500),
  ];
  List<GeoPoint>? _demoFollowRoute;
  double _demoRouteProgress = 0.0;

  HelmetAlarmState _demoAlarmState = HelmetAlarmState.armed;
  DateTime? _demoStateAt;
  int _demoEventId = 0;
  bool _demoDetectEnabled = true;
  bool _demoBuzzerMuted = false;
  HelmetLedMode _demoLedMode = HelmetLedMode.auto;
  HelmetOledMode _demoOledMode = HelmetOledMode.hud;
  int _demoTiltThreshold = 60;
  int _demoContrast = 215;
  int _demoHz = 8;
  bool _demoButtonPressed = false;
  bool _demoImuCalibrated = true;
  DateTime? _demoCalibratingUntil;
  double _demoCalRollOffset = 1.8;
  double _demoCalPitchOffset = -0.9;
  DateTime? _demoBeepUntil;
  DateTime? _demoLedTestUntil;
  NavInstructionPayload? _demoActiveNav;

  bool get isDemoRunning => _demoRunning;

  void ingestHardwareTelemetry(HelmetTelemetry t) {
    if (_demoRunning) return;
    _recordTelemetry(t);
  }

  void ingestHardwareOledFrame(OledMirrorFrame frame) {
    if (_demoRunning) return;
    _latestOledFrame = frame;
    if (!_oledCtrl.isClosed) _oledCtrl.add(frame);
  }

  void clearState() {
    _latestTelemetry = null;
    _latestOledFrame = null;
    _history.clear();
    _recentRxTimestamps.clear();
    _measuredHz = 0.0;
  }

  void startDemoMode() {
    if (_demoRunning) return;
    _demoRunning = true;
    _demoStartMs = DateTime.now().millisecondsSinceEpoch;
    _demoSeq = 0;
    _history.clear();
    _recentRxTimestamps.clear();
    _restartDemoTimer();
  }

  void stopDemoMode() {
    _demoRunning = false;
    _demoTimer?.cancel();
    _demoTimer = null;
    _demoFollowRoute = null;
    _demoActiveNav = null;
    clearState();
  }

  void setDemoRoutePoints(List<GeoPoint>? routePoints) {
    _demoFollowRoute =
        (routePoints != null && routePoints.length >= 2) ? routePoints : null;
    _demoRouteProgress = 0.0;
  }

  void applyDemoNavInstruction(NavInstructionPayload nav) {
    if (!_demoRunning) return;
    _demoActiveNav = nav;
    _emitDemoTick();
  }

  void clearDemoNav() {
    _demoActiveNav = null;
    if (_demoRunning) _emitDemoTick();
  }

  void applyDemoCommand(int cmd, [int arg = 0]) {
    if (!_demoRunning) return;
    final now = DateTime.now();
    switch (cmd) {
      case BleConstants.cmdDismiss:
        if (_demoAlarmState == HelmetAlarmState.countdown ||
            _demoAlarmState == HelmetAlarmState.alarm) {
          _demoAlarmState = HelmetAlarmState.waitRecovery;
          _demoStateAt = now;
        }
        break;
      case BleConstants.cmdStartTest:
        _demoAlarmState = HelmetAlarmState.countdown;
        _demoStateAt = now;
        _demoEventId++;
        break;
      case BleConstants.cmdResetArmed:
        _demoAlarmState = HelmetAlarmState.armed;
        _demoStateAt = now;
        _demoBeepUntil = null;
        _demoLedTestUntil = null;
        break;
      case BleConstants.cmdSetDetect:
        _demoDetectEnabled = arg != 0;
        break;
      case BleConstants.cmdSetLedMode:
        _demoLedMode = HelmetLedMode.fromCode(arg);
        break;
      case BleConstants.cmdSetMute:
        _demoBuzzerMuted = arg != 0;
        if (_demoBuzzerMuted) _demoBeepUntil = null;
        break;
      case BleConstants.cmdBeepTest:
        if (!_demoBuzzerMuted) {
          final ms = arg == 0 ? 250 : (arg * 10).clamp(50, 2000);
          _demoBeepUntil = now.add(Duration(milliseconds: ms));
        }
        break;
      case BleConstants.cmdSetOledMode:
        _demoOledMode = HelmetOledMode.fromCode(arg);
        break;
      case BleConstants.cmdSetTiltDeg:
        _demoTiltThreshold = (arg == 45 || arg == 0)
            ? 45
            : ((arg == 75 || arg == 2) ? 75 : 60);
        break;
      case BleConstants.cmdSetOledBrightness:
        _demoContrast = arg.clamp(0, 255);
        break;
      case BleConstants.cmdLedTest:
        final ms = arg == 0 ? 1000 : (arg * 100).clamp(200, 5000);
        _demoLedTestUntil = now.add(Duration(milliseconds: ms));
        break;
      case BleConstants.cmdSetTelemetryHz:
        _demoHz = arg.clamp(1, 10);
        _restartDemoTimer();
        break;
      case BleConstants.cmdNavClear:
        _demoActiveNav = null;
        break;
      case BleConstants.cmdCalibrateImu:
        _demoCalibratingUntil = now.add(const Duration(milliseconds: 1500));
        break;
      case BleConstants.cmdClearCalibration:
        _demoImuCalibrated = false;
        _demoCalRollOffset = 0.0;
        _demoCalPitchOffset = 0.0;
        _demoCalibratingUntil = null;
        break;
      default:
        break;
    }
    _emitDemoTick();
  }

  void setDemoButtonPressed(bool pressed) {
    _demoButtonPressed = pressed;
    if (pressed &&
        (_demoAlarmState == HelmetAlarmState.countdown ||
            _demoAlarmState == HelmetAlarmState.alarm)) {
      _demoAlarmState = HelmetAlarmState.waitRecovery;
      _demoStateAt = DateTime.now();
    }
    if (_demoRunning) _emitDemoTick();
  }

  void _restartDemoTimer() {
    _demoTimer?.cancel();
    final intervalMs = (1000 / _demoHz).round().clamp(100, 1000);
    _demoTimer = Timer.periodic(
      Duration(milliseconds: intervalMs),
      (_) => _emitDemoTick(),
    );
    _emitDemoTick();
  }

  void _emitDemoTick() {
    final now = DateTime.now();
    final dtSec = 1.0 / _demoHz;
    _demoPhase += dtSec;
    _demoSeq = (_demoSeq + 1) & 0xFFFF;

    bool isCalibrating = false;
    int calProgress = 100;
    if (_demoCalibratingUntil != null) {
      final remMs = _demoCalibratingUntil!.difference(now).inMilliseconds;
      if (remMs <= 0) {
        _demoCalibratingUntil = null;
        _demoImuCalibrated = true;
        _demoCalRollOffset = 1.8;
        _demoCalPitchOffset = -0.9;
      } else {
        isCalibrating = true;
        calProgress = (((1500 - remMs) / 1500.0) * 100).round().clamp(0, 99);
      }
    }

    int secondsLeft = 0;
    if (_demoAlarmState == HelmetAlarmState.countdown && _demoStateAt != null) {
      final elapsedMs = now.difference(_demoStateAt!).inMilliseconds;
      if (elapsedMs >= 15000) {
        _demoAlarmState = HelmetAlarmState.alarm;
        _demoStateAt = now;
      } else {
        secondsLeft = ((15000 - elapsedMs + 999) ~/ 1000).clamp(0, 15);
      }
    } else if (_demoAlarmState == HelmetAlarmState.waitRecovery &&
        _demoStateAt != null) {
      if (now.difference(_demoStateAt!).inMilliseconds >= 3000 &&
          !_demoButtonPressed) {
        _demoAlarmState = HelmetAlarmState.armed;
        _demoStateAt = now;
      }
    }

    final isFall = _demoAlarmState == HelmetAlarmState.countdown ||
        _demoAlarmState == HelmetAlarmState.alarm;

    final speedKmh = (isFall || isCalibrating)
        ? 0.0
        : (38.0 +
                14.0 * math.sin(_demoPhase * 0.22) +
                4.0 * math.cos(_demoPhase * 0.7))
            .clamp(0.0, 68.0);

    final path = _demoFollowRoute ?? _demoLoopPath;
    final pos = _advanceAlongPath(path, speedKmh / 3.6 * dtSec);
    final nextIdx = (_demoRouteProgress.floor() + 1) % path.length;
    final course = GeoUtils.bearingDegrees(pos, path[nextIdx]);

    final roll = isCalibrating
        ? 0.2
        : isFall
            ? 68.0 + 1.5 * math.sin(_demoPhase * 3.0)
            : 14.0 * math.sin(_demoPhase * 0.45) +
                1.2 * math.sin(_demoPhase * 2.1);
    final pitch = isCalibrating
        ? 0.1
        : isFall
            ? -14.0 + math.cos(_demoPhase * 2.0)
            : 3.5 * math.cos(_demoPhase * 0.35) +
                0.8 * math.sin(_demoPhase * 3.0);

    final rollRad = roll * math.pi / 180.0;
    final pitchRad = pitch * math.pi / 180.0;
    final ax = -math.sin(pitchRad) + 0.03 * math.sin(_demoPhase * 6.0);
    final ay =
        math.sin(rollRad) * math.cos(pitchRad) + 0.02 * math.cos(_demoPhase * 5.0);
    final az =
        math.cos(rollRad) * math.cos(pitchRad) + 0.03 * math.sin(_demoPhase * 8.0);

    final msNow = now.millisecondsSinceEpoch;
    final stateElapsed =
        _demoStateAt != null ? now.difference(_demoStateAt!).inMilliseconds : 0;
    final autoLed = _demoAlarmState == HelmetAlarmState.countdown
        ? (stateElapsed % 1000) < 500
        : (_demoAlarmState == HelmetAlarmState.alarm &&
            (stateElapsed % 250) < 125);
    final ledTestOn =
        _demoLedTestUntil != null && now.isBefore(_demoLedTestUntil!);
    final ledOn = ledTestOn
        ? ((msNow % 200) < 100)
        : (_demoLedMode == HelmetLedMode.forceOn
            ? true
            : (_demoLedMode == HelmetLedMode.forceOff ? false : autoLed));

    final beepOn = _demoBeepUntil != null && now.isBefore(_demoBeepUntil!);
    final buzzerOn = !_demoBuzzerMuted &&
        (_demoAlarmState == HelmetAlarmState.alarm || beepOn);

    final twStr =
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}:${now.second.toString().padLeft(2, '0')}';

    final navActive = _demoActiveNav != null &&
        _demoActiveNav!.navState != HelmetNavState.idle;

    final telemetry = HelmetTelemetry(
      protocolVersion: 4,
      seq: _demoSeq,
      uptimeMs: msNow - _demoStartMs,
      receivedAt: now,
      isDemo: true,
      gpsFix: true,
      gpsSpeedValid: true,
      imuValid: true,
      gpsReceiving: true,
      detectEnabled: _demoDetectEnabled,
      buzzerMuted: _demoBuzzerMuted,
      ledOn: ledOn,
      buzzerOn: buzzerOn,
      buttonPressed: _demoButtonPressed,
      oledOk: true,
      navActive: navActive,
      batterySensorPresent: false, // 與實體硬體一致：無電量 ADC，絕不虛構電量
      gpsAltValid: true,
      gpsCourseValid: true,
      gpsTimeValid: true,
      hasLastFix: true,
      alarmState: _demoAlarmState,
      secondsLeft: secondsLeft,
      speedKmh: speedKmh,
      latitude: pos.lat,
      longitude: pos.lng,
      altitudeMeters: 16.4,
      courseDeg: course,
      satsUsed: 9,
      satsView: 12,
      firstSnr: 37,
      gpsBytes: 12000 + _demoSeq * 64,
      gpsChecksumOk: 180 + _demoSeq,
      gpsChecksumFail: 0,
      twTimeText: twStr,
      accelX: ax,
      accelY: ay,
      accelZ: az,
      rollDeg: roll,
      pitchDeg: pitch,
      ledMode: _demoLedMode,
      oledMode: _demoOledMode,
      supportsExtendedOledModes: true,
      tiltThresholdDeg: _demoTiltThreshold,
      telemetryHz: _demoHz,
      oledContrast: _demoContrast,
      batteryPercent: null,
      navState: navActive ? _demoActiveNav!.navState : HelmetNavState.idle,
      navManeuver: navActive ? _demoActiveNav!.maneuver : NavManeuver.none,
      fwMajor: 4,
      fwMinor: 3,
      ttlMs: 2500,
      activeEventId: _demoEventId,
      authSessionValid: true,
      imuCalibrated: _demoImuCalibrated,
      impactDetected: isFall,
      stationary: isFall || isCalibrating,
      peakImpactG: isFall ? 2.8 : 1.15,
      gpsHdop: 1.1,
      calRollOffsetDeg: _demoCalRollOffset,
      calPitchOffsetDeg: _demoCalPitchOffset,
    );

    _recordTelemetry(telemetry);

    final oledFrame = _buildDemoOledFrame(
      telemetry,
      _demoActiveNav,
      isCalibrating: isCalibrating,
      calProgress: calProgress,
    );
    _latestOledFrame = oledFrame;
    if (!_oledCtrl.isClosed) _oledCtrl.add(oledFrame);
  }

  GeoPoint _advanceAlongPath(List<GeoPoint> path, double stepMeters) {
    if (path.length < 2) return path.first;
    int idx = _demoRouteProgress.floor();
    if (idx >= path.length - 1) {
      if (_demoFollowRoute != null) {
        return path.last;
      }
      _demoRouteProgress = 0.0;
      idx = 0;
    }
    final segStart = path[idx];
    final segEnd = path[idx + 1];
    final segLen = math.max(1.0, GeoUtils.distanceMeters(segStart, segEnd));
    _demoRouteProgress += stepMeters / segLen;

    if (_demoRouteProgress >= path.length - 1) {
      if (_demoFollowRoute != null) {
        _demoRouteProgress = (path.length - 1).toDouble();
        return path.last;
      }
      _demoRouteProgress = 0.0;
    }

    final curIdx = _demoRouteProgress.floor().clamp(0, path.length - 2);
    final frac = (_demoRouteProgress - curIdx).clamp(0.0, 1.0);
    final a = path[curIdx];
    final b = path[curIdx + 1];
    return GeoPoint(
      a.lat + (b.lat - a.lat) * frac,
      a.lng + (b.lng - a.lng) * frac,
    );
  }

  OledMirrorFrame _buildDemoOledFrame(
    HelmetTelemetry t,
    NavInstructionPayload? nav, {
    required bool isCalibrating,
    required int calProgress,
  }) {
    final urgent = t.alarmState == HelmetAlarmState.countdown ||
        t.alarmState == HelmetAlarmState.alarm ||
        t.alarmState == HelmetAlarmState.waitRecovery;
    if (urgent) {
      return OledMirrorFrame.fromTelemetryFallback(t, bleConnected: true);
    }

    if (isCalibrating) {
      return OledMirrorFrame(
        protocolVersion: 4,
        seq: t.seq,
        mode: OledFrameMode.calibrating,
        navIcon: NavManeuver.none,
        invertedHeader: true,
        blanked: false,
        bigHero: true,
        navSplit: false,
        bleConnected: true,
        calibrated: false,
        authOk: true,
        contrast: t.oledContrast,
        heroText: '$calProgress%',
        heroUnit: 'STILL',
        lines: [
          'IMU CALIBRATING',
          '',
          'KEEP HELMET LEVEL',
          'DO NOT MOVE 1.5s',
          '',
          'DEMO V4 CALIBRATE',
        ],
        uptimeMs: t.uptimeMs,
        receivedAt: t.receivedAt,
        isDemo: true,
      );
    }

    final navActive = nav != null && nav.navState != HelmetNavState.idle;
    if (navActive || t.oledMode == HelmetOledMode.navigation) {
      if (!navActive) {
        return OledMirrorFrame(
          protocolVersion: 4,
          seq: t.seq,
          mode: OledFrameMode.navigation,
          navIcon: NavManeuver.straight,
          invertedHeader: false,
          blanked: false,
          bigHero: false,
          navSplit: true,
          bleConnected: true,
          calibrated: t.imuCalibrated,
          authOk: true,
          contrast: t.oledContrast,
          heroText: '--',
          heroUnit: '',
          lines: [
            'NAV READY BT4',
            '',
            'START ROUTE IN APP',
            'SAFE MONITOR: ON',
            '',
            '${(t.speedKmh ?? 0).toStringAsFixed(1).padLeft(4)}km/h BT4 S:${t.satsUsed}',
          ],
          uptimeMs: t.uptimeMs,
          receivedAt: t.receivedAt,
          isDemo: true,
        );
      }

      final isArrived = nav.navState == HelmetNavState.arrived;
      final isOff = nav.navState == HelmetNavState.offRoute;
      final sharpCurve = (nav.routeFlags & BleConstants.navFlagSharpCurve) != 0;
      final autoWarn = (nav.routeFlags & BleConstants.navFlagAutoWarning) != 0;
      final remText = nav.remainingDistanceMeters >= 1000
          ? '${(nav.remainingDistanceMeters / 1000.0).toStringAsFixed(1)}km'
          : '${nav.remainingDistanceMeters}m';
      final turnText = nav.turnDistanceMeters >= 1000
          ? '${(nav.turnDistanceMeters / 1000.0).toStringAsFixed(1)}km'
          : '${nav.turnDistanceMeters}m';

      return OledMirrorFrame(
        protocolVersion: 4,
        seq: t.seq,
        mode: OledFrameMode.navigation,
        navIcon: isArrived ? NavManeuver.arrive : nav.maneuver,
        invertedHeader: false,
        blanked: false,
        bigHero: false,
        navSplit: true,
        bleConnected: true,
        calibrated: t.imuCalibrated,
        authOk: true,
        contrast: t.oledContrast,
        heroText: isArrived ? 'DONE' : (isOff ? 'OFF-RT' : turnText),
        heroUnit: '',
        lines: [
          isArrived
              ? 'ARRIVED!'
              : (isOff
                  ? 'REROUTING...'
                  : (sharpCurve
                      ? 'CURVE! SLOW'
                      : (autoWarn ? 'CAR-RT CHECK' : nav.maneuver.asciiLabel))),
          '',
          nav.roadHintAscii.isNotEmpty ? nav.roadHintAscii : 'FOLLOW ROUTE',
          isArrived
              ? 'ROUTE COMPLETE'
              : (isOff ? 'CHECK ROAD' : 'REM $remText ${nav.etaMinutes}m'),
          '',
          '${(t.speedKmh ?? 0).toStringAsFixed(1).padLeft(4)}km/h BT4 S:${t.satsUsed}',
        ],
        uptimeMs: t.uptimeMs,
        receivedAt: t.receivedAt,
        isDemo: true,
      );
    }

    return OledMirrorFrame.fromTelemetryFallback(t, bleConnected: true);
  }

  void _recordTelemetry(HelmetTelemetry t) {
    _latestTelemetry = t;

    final now = t.receivedAt;
    _recentRxTimestamps.add(now);
    final cutoff = now.subtract(const Duration(seconds: 2));
    _recentRxTimestamps.removeWhere((ts) => ts.isBefore(cutoff));
    if (_recentRxTimestamps.length >= 2) {
      final spanSec = _recentRxTimestamps.last
              .difference(_recentRxTimestamps.first)
              .inMilliseconds /
          1000.0;
      _measuredHz = spanSec > 0.05
          ? ((_recentRxTimestamps.length - 1) / spanSec).clamp(0.0, 30.0)
          : 0.0;
    }

    if (t.imuValid &&
        t.accelX != null &&
        t.accelY != null &&
        t.accelZ != null) {
      _history.add(SensorSamplePoint(
        timestamp: now,
        ax: t.accelX!,
        ay: t.accelY!,
        az: t.accelZ!,
        roll: t.rollDeg ?? 0.0,
        pitch: t.pitchDeg ?? 0.0,
        speedKmh: t.speedKmh,
        alarmState: t.alarmState,
        impactDetected: t.impactDetected,
      ));
      if (_history.length > maxHistorySamples) {
        _history.removeRange(0, _history.length - maxHistorySamples);
      }
    }

    if (!_telemetryCtrl.isClosed) _telemetryCtrl.add(t);
  }

  Future<void> dispose() async {
    _demoTimer?.cancel();
    await _telemetryCtrl.close();
    await _oledCtrl.close();
  }
}

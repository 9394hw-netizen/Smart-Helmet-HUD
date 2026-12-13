import '../../models/helmet_telemetry.dart';
import '../../providers/helmet_app_provider.dart';
import '../../services/navigation/gps_quality_manager.dart';

enum CheckStatus {
  observed('已回報'),
  attention('需檢查'),
  unavailable('待確認'),
  urgent('警報中');

  const CheckStatus(this.label);
  final String label;
}

typedef HelmetCheck = ({String title, String detail, CheckStatus status});

List<HelmetCheck> inspectHelmet(HelmetAppState app, DateTime now) {
  final telemetry = app.telemetry;
  final demo = app.isDemoMode;
  final connected = app.isLiveConnected;
  final matchingTelemetry = telemetry != null && telemetry.isDemo == demo;
  final fresh =
      matchingTelemetry &&
      (demo || (connected && !app.ble.isDataStale)) &&
      !telemetry.isExpiredAt(now);

  final phoneFix = app.phoneFix;
  final phoneAvailable =
      !demo &&
      app.gpsState.source == ActiveGpsSource.phoneFallback &&
      app.gpsState.location != null &&
      !app.gpsState.rejectedJump &&
      !app.gpsState.isStale &&
      phoneFix != null &&
      phoneFix.isFreshAt(now);

  return [
    (
      title: '藍牙連線',
      detail: demo
          ? 'Demo 模擬中'
          : connected
          ? app.ble.deviceName ?? '已連線至安全帽'
          : app.ble.state.labelZh,
      status: connected ? CheckStatus.observed : CheckStatus.unavailable,
    ),
    (
      title: '即時遙測',
      detail: fresh
          ? '遙測正常'
          : matchingTelemetry && (demo || connected)
          ? '遙測已過期'
          : '等待安全帽傳送資料',
      status: fresh ? CheckStatus.observed : CheckStatus.unavailable,
    ),
    _checkGps(fresh ? telemetry : null, phoneAvailable, now),
    (
      title: '姿態感測器',
      detail: !fresh
          ? '等待有效遙測'
          : !telemetry.imuValid
          ? '姿態資料無效'
          : telemetry.protocolVersion >= 4 && !telemetry.imuCalibrated
          ? '姿態正常 · 可校正'
          : '已收到姿態資料',
      status: !fresh
          ? CheckStatus.unavailable
          : telemetry.imuValid
          ? CheckStatus.observed
          : CheckStatus.attention,
    ),
    _checkAlarm(fresh ? telemetry : null),
    (
      title: 'OLED 顯示',
      detail: !fresh
          ? '等待有效遙測'
          : !telemetry.oledOk
          ? '安全帽回報 OLED 異常'
          : '安全帽回報 ${telemetry.oledMode.labelZh}',
      status: !fresh
          ? CheckStatus.unavailable
          : telemetry.oledOk && telemetry.oledMode != HelmetOledMode.sleep
          ? CheckStatus.observed
          : CheckStatus.attention,
    ),
    (
      title: '電池資訊',
      detail: !fresh
          ? '等待有效遙測'
          : !telemetry.batterySensorPresent
          ? '裝置未提供電量'
          : telemetry.batteryPercent == null
          ? '等待電量讀值'
          : '安全帽回報 ${telemetry.batteryPercent}%',
      status:
          fresh &&
              telemetry.batterySensorPresent &&
              telemetry.batteryPercent != null
          ? CheckStatus.observed
          : CheckStatus.unavailable,
    ),
  ];
}

HelmetCheck _checkGps(
  HelmetTelemetry? telemetry,
  bool phoneAvailable,
  DateTime now,
) {
  const title = '定位來源';
  if (telemetry == null) {
    return (
      title: title,
      detail: phoneAvailable ? '手機定位可用' : '等待有效定位',
      status: CheckStatus.unavailable,
    );
  }
  final (grade, detail) = GpsQualityManager.evaluateHelmetQuality(
    telemetry,
    now,
  );
  if (grade.score >= GpsQualityGrade.fair.score) {
    return (
      title: title,
      detail: phoneAvailable ? '手機定位 · 安全帽 $detail' : detail,
      status: CheckStatus.observed,
    );
  }
  return (
    title: title,
    detail: phoneAvailable ? '手機定位可用，安全帽 $detail' : detail,
    status: CheckStatus.attention,
  );
}

HelmetCheck _checkAlarm(HelmetTelemetry? telemetry) {
  const title = '傾倒警報';
  if (telemetry == null) {
    return (title: title, detail: '等待有效遙測', status: CheckStatus.unavailable);
  }
  final alarm = telemetry.alarmState;
  final urgent =
      alarm == HelmetAlarmState.countdown || alarm == HelmetAlarmState.alarm;
  final status = urgent
      ? CheckStatus.urgent
      : (!telemetry.detectEnabled ||
            telemetry.buzzerMuted ||
            alarm != HelmetAlarmState.armed)
      ? CheckStatus.attention
      : CheckStatus.observed;
  final text = [
    if (!telemetry.detectEnabled) '傾倒偵測已停用',
    if (telemetry.detectEnabled || urgent) alarm.labelZh,
    if (alarm == HelmetAlarmState.countdown) '剩餘 ${telemetry.secondsLeft} 秒',
    if (telemetry.buzzerMuted) '蜂鳴器已靜音',
  ];
  return (title: title, detail: text.join(' · '), status: status);
}

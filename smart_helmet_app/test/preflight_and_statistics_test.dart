import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show NavigationBar;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_helmet_hud/features/preflight/preflight_report.dart';
import 'package:smart_helmet_hud/main.dart';
import 'package:smart_helmet_hud/models/helmet_telemetry.dart';
import 'package:smart_helmet_hud/models/ride_statistics.dart';
import 'package:smart_helmet_hud/providers/helmet_app_provider.dart';
import 'package:smart_helmet_hud/services/ble/ble_service.dart';
import 'package:smart_helmet_hud/services/database/local_database_service.dart';
import 'package:smart_helmet_hud/services/device/device_manager.dart';

void main() {
  test('preflight distinguishes missing, expired, live and demo telemetry', () {
    final now = DateTime(2026, 12, 3, 12);
    const real = DeviceSettingsState(demoMode: false);
    const connected = BleDiagnostics(state: BleLinkState.connected);
    final telemetry = _telemetry(now);

    final live = inspectHelmet(
      HelmetAppState(settings: real, ble: connected, telemetry: telemetry),
      now,
    );
    expect(_status(live, '藍牙連線'), CheckStatus.observed);
    expect(_status(live, '姿態感測器'), CheckStatus.observed);
    expect(_status(live, '定位來源'), CheckStatus.observed);
    final battery = live.singleWhere((check) => check.title == '電池資訊');
    expect(battery.status, CheckStatus.unavailable);
    expect(battery.detail, isNot(contains('%')));

    final expired = inspectHelmet(
      HelmetAppState(settings: real, ble: connected, telemetry: telemetry),
      now.add(const Duration(seconds: 4)),
    );
    expect(_status(expired, '即時遙測'), CheckStatus.unavailable);
    expect(_status(expired, '姿態感測器'), CheckStatus.unavailable);
    expect(_status(expired, '傾倒警報'), CheckStatus.unavailable);

    final disconnected = inspectHelmet(
      HelmetAppState(settings: real, telemetry: telemetry),
      now,
    );
    expect(_status(disconnected, '即時遙測'), CheckStatus.unavailable);

    final demo = inspectHelmet(
      HelmetAppState(ble: connected, telemetry: _telemetry(now, demo: true)),
      now,
    );
    expect(_status(demo, '藍牙連線'), CheckStatus.unavailable);
    expect(_status(demo, '即時遙測'), CheckStatus.observed);
    expect(
      _status(inspectHelmet(HelmetAppState(telemetry: telemetry), now), '即時遙測'),
      CheckStatus.unavailable,
    );
  });

  test('urgent alert stays visible during countdown with a muted buzzer', () {
    final now = DateTime(2026, 12, 3, 12);
    final state = HelmetAppState(
      telemetry: _telemetry(now, demo: true, alarm: HelmetAlarmState.countdown),
    );
    final alarm = inspectHelmet(
      state,
      now,
    ).singleWhere((check) => check.title == '傾倒警報');
    expect(alarm.status, CheckStatus.urgent);
    expect(alarm.detail, contains('剩餘 8 秒'));
    expect(alarm.detail, contains('蜂鳴器已靜音'));
  });

  test('statistics use local calendar days across month boundaries', () {
    final (start, end) = RideStatistics.range(DateTime(2026, 12, 3, 18), 7);
    expect(start, DateTime(2026, 11, 27));
    expect(end, DateTime(2026, 12, 4));

    final totals = RideStatistics.fromRows([
      for (var i = 0; i < 120; i++) _row(start, meters: 100, seconds: 30),
      _row(DateTime(2026, 12, 3, 10), meters: 200, seconds: 65),
      _row(DateTime(2026, 12, 3, 12), meters: 500, seconds: 25),
    ]);
    expect(totals.rideCount, 122);
    expect(totals.distanceMeters, 12700);
    expect(totals.durationSeconds, 3690);
    expect(totals.activeDays.first.day, DateTime(2026, 12, 3));
    expect(totals.activeDays.first.distanceMeters, 700);
    expect(totals.activeDays.last.rideCount, 120);
  });

  testWidgets('new dashboard and ride entries open both tool pages', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({'demo_mode': true});
    tester.view.physicalSize = const Size(1200, 2600);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final db = _StatisticsDb();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [localDbServiceProvider.overrideWithValue(db)],
        child: const SmartHelmetHudApp(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 350));
    await tester.tap(find.text('出發前檢查'));
    await tester.pumpAndSettle();
    expect(find.text('Demo 模擬檢查'), findsOneWidget);
    expect(find.text('藍牙連線'), findsOneWidget);
    expect(find.text('即時遙測'), findsOneWidget);

    final context = tester.element(find.text('Demo 模擬檢查'));
    Navigator.of(context).pop();
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.text('紀錄'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('騎乘統計'));
    await tester.pumpAndSettle();
    expect(find.text('模擬騎乘總覽'), findsOneWidget);
    expect(find.text('每日里程'), findsOneWidget);
    expect(db.isDemo, isTrue);
    expect(db.days, 7);

    await tester.tap(find.text('最近 30 天'));
    await tester.pumpAndSettle();
    expect(db.days, 30);
    await tester.tap(find.text('實體騎乘'));
    await tester.pumpAndSettle();
    expect(db.isDemo, isFalse);
    expect(find.text('這段期間沒有已完成的實體騎乘。'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

CheckStatus _status(List<HelmetCheck> checks, String title) =>
    checks.singleWhere((check) => check.title == title).status;

HelmetTelemetry _telemetry(
  DateTime now, {
  bool demo = false,
  HelmetAlarmState alarm = HelmetAlarmState.armed,
}) => HelmetTelemetry(
  protocolVersion: 4,
  seq: 1,
  uptimeMs: 10,
  receivedAt: now,
  isDemo: demo,
  gpsFix: true,
  gpsSpeedValid: true,
  imuValid: true,
  gpsReceiving: true,
  detectEnabled: true,
  buzzerMuted: alarm != HelmetAlarmState.armed,
  ledOn: false,
  buzzerOn: false,
  buttonPressed: false,
  oledOk: true,
  navActive: false,
  batterySensorPresent: false,
  gpsAltValid: false,
  gpsCourseValid: false,
  gpsTimeValid: false,
  hasLastFix: true,
  alarmState: alarm,
  secondsLeft: 8,
  latitude: 25,
  longitude: 121,
  satsUsed: 8,
  satsView: 10,
  gpsBytes: 100,
  gpsChecksumOk: 9,
  gpsChecksumFail: 0,
  ledMode: HelmetLedMode.auto,
  oledMode: HelmetOledMode.hud,
  tiltThresholdDeg: 60,
  telemetryHz: 2,
  oledContrast: 100,
  navState: HelmetNavState.idle,
  navManeuver: NavManeuver.none,
  fwMajor: 4,
  fwMinor: 2,
  imuCalibrated: true,
);

Map<String, Object?> _row(
  DateTime day, {
  required double meters,
  required int seconds,
}) => {
  'started_at': day.millisecondsSinceEpoch,
  'distance_meters': meters,
  'duration_seconds': seconds,
};

class _StatisticsDb extends LocalDatabaseService {
  bool? isDemo;
  int? days;

  @override
  Future<RideStatistics> getRideStatistics({
    required DateTime start,
    required DateTime end,
    required bool isDemo,
  }) async {
    this.isDemo = isDemo;
    days = DateTime.utc(
      end.year,
      end.month,
      end.day,
    ).difference(DateTime.utc(start.year, start.month, start.day)).inDays;
    return RideStatistics.fromRows([
      if (isDemo) _row(start, meters: 1500, seconds: 180),
    ]);
  }
}

import 'dart:convert';

import 'package:smart_helmet_hud/services/database/local_database_service.dart';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_helmet_hud/core/constants/ble_constants.dart';
import 'package:smart_helmet_hud/core/utils/geo_utils.dart';
import 'package:smart_helmet_hud/features/rides/track_replay.dart';
import 'package:smart_helmet_hud/main.dart';
import 'package:smart_helmet_hud/models/helmet_telemetry.dart';
import 'package:smart_helmet_hud/models/oled_frame.dart';
import 'package:smart_helmet_hud/models/ride_fix.dart';
import 'package:smart_helmet_hud/models/ride_models.dart';
import 'package:smart_helmet_hud/providers/helmet_app_provider.dart';
import 'package:smart_helmet_hud/services/device/smart_oled.dart';
import 'package:smart_helmet_hud/services/sync/sync_protocol.dart';

void main() {
  final start = DateTime.utc(2026);
  final frame = OledMirrorFrame(
    seq: 5,
    mode: OledFrameMode.navigation,
    navIcon: NavManeuver.right,
    invertedHeader: false,
    blanked: false,
    bigHero: false,
    navSplit: true,
    bleConnected: true,
    contrast: 100,
    heroText: '30m',
    heroUnit: '',
    lines: const ['R', '', 'DEMO ROAD', '', '', ''],
    receivedAt: start,
  );
  RideFix sample(int ms) => RideFix(
    25 + ms / 10000000,
    121,
    elapsedMs: ms,
    source: 'helmetNeo6m',
    roll: -5,
    pitch: 1.2,
    speed: 22,
    ax: 0.1,
    ay: -0.4,
    az: 1,
    alarm: HelmetAlarmState.armed,
    frame: frame,
  );
  test('長途回放背景編解碼保留每個樣本、段落與 OLED', () async {
    final record = RideRecord(
      startedAt: start,
      durationSeconds: 500,
      distanceMeters: 1000,
      avgSpeedKmh: 22,
      maxSpeedKmh: 22,
      alertCount: 0,
      isDemo: false,
      routePoints: List.generate(501, (i) => sample(i * 1000)),
      routeSegmentStarts: const {250, 500},
    );
    final row = await LocalDatabaseService.encodeFinishedRide(record);
    final decoded = (await LocalDatabaseService.decodeHistory([row])).single;
    expect(decoded.routeSegmentStarts, {250, 500});
    expect(decoded.routePoints, hasLength(501));
    expect((decoded.routePoints.last as RideFix).frame!.heroText, '30m');
  });
  testWidgets('倍速選單與逐點回放共同更新姿態及 OLED', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: TrackReplayPage.example()));
    await tester.tap(find.byTooltip('播放速度'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('4×'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('播放'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('定位點 3 / 12'), findsOneWidget);
    expect(find.text('28.0 km/h'), findsOneWidget);
    expect(find.text('-6.0°'), findsOneWidget);
    expect(find.text('OLED 畫面紀錄 · 大字速度'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  test('回放依不規則時間搜尋，跳過缺訊區段，舊軌跡依點序', () {
    final t = ReplayTrack([sample(100), sample(1100), sample(11100)], {2});
    expect(t.duration(4), const Duration(milliseconds: 2750));
    expect(t.index(.5), 1);
    expect(t.inGap(.5, 1), isTrue);
    expect(t.index(t.progress(1)), 1);
    expect(t.index(1), 2);
    expect(ReplayTrack([sample(1), sample(1)], {}).timed, isFalse);
    expect(ReplayTrack([sample(1), const GeoPoint(1, 1)], {}).timed, isFalse);
  });
  test('分片、草稿和資料庫保留姿態與 OLED，兩種同步序列化都排除新增欄位', () async {
    final points = [sample(0), sample(1000), sample(2000)];
    final ride = ActiveRideSession(
      startedAt: start,
      routePoints: points,
      routeSegmentStarts: {1},
    );
    final split = ride.extractFlushChunk(threshold: 2)!;
    final chunk = decodeRideTrack(
      encodeRideTrack(split.chunkPoints, split.chunkSegmentStarts),
    );
    expect(chunk.$2, {1});
    expect((chunk.$1.last as RideFix).frame!.navIcon, NavManeuver.right);
    final draft = ActiveRideSession.fromDraftJson(split.trimmed.toDraftJson());
    expect((draft.routePoints.single as RideFix).elapsedMs, 2000);
    final record = RideRecord(
      startedAt: start,
      durationSeconds: 2,
      distanceMeters: 10,
      avgSpeedKmh: 22,
      maxSpeedKmh: 22,
      alertCount: 0,
      isDemo: false,
      routePoints: points,
    );
    final restored =
        RideRecord.fromDbMap(record.toDbMap()).routePoints.last as RideFix;
    expect(restored.frame!.lines[2], 'DEMO ROAD');
    expect(
      [restored.roll, restored.pitch, restored.ax, restored.ay, restored.az],
      [-5, 1.2, 0.1, -0.4, 1],
    );
    final bundle = DataSyncBundle(rides: [record]);
    expect(jsonEncode(bundle.toJson()), isNot(contains('sample1')));
    final encoded = await DataSyncBundle.encodeForTransport(bundle);
    expect(jsonEncode(encoded.batches), isNot(contains('DEMO ROAD')));
    expect(jsonEncode(encoded.batches), contains('lat'));
  });
  test('過期畫面及損壞的感測資料不污染軌跡', () {
    final fix = RideFix.capture(
      const GeoPoint(25, 121),
      elapsedMs: 5000,
      source: 'demoSimulated',
      at: start.add(const Duration(seconds: 5)),
      mirror: frame,
      speed: double.nan,
    );
    expect(fix.frame, isNull);
    expect(fix.speed, isNull);
    final bad = sample(0).encodeSample()..last = [1, 2];
    final parsed = RideFix.decode(fix, bad) as RideFix;
    expect(parsed.frame, isNull);
    expect(parsed.speed, 22);
    expect(
      RideFix.decode(const GeoPoint(25, 121), [null]),
      isNot(isA<RideFix>()),
    );
  });
  HelmetOledMode? send(
    SmartOled policy,
    int sec,
    double? speed, {
    bool blocked = false,
    bool clock = true,
    HelmetOledMode current = HelmetOledMode.hud,
  }) => policy.observe(
    now: start.add(Duration(seconds: sec)),
    current: current,
    speed: speed,
    clockAvailable: clock,
    blocked: blocked,
  );
  test('智慧顯示阻擋警報與導航期間的切換，需連續穩定且不重送', () {
    final p = SmartOled();
    for (int i = 0; i < 6; i++) {
      expect(send(p, i, 30, blocked: i == 2), isNull);
    }
    expect(send(p, 6, 30), HelmetOledMode.bigSpeed);
    for (int i = 7; i < 14; i++) {
      expect(send(p, i, 30), isNull);
    }
    expect(send(p, 14, 30, current: HelmetOledMode.bigSpeed), isNull);
    expect(send(p, 15, 6, current: HelmetOledMode.bigSpeed), isNull);
  });
  test('停等八秒顯示時間，無時鐘能力回到標準，資料中斷重新計時', () {
    for (final clock in [true, false]) {
      final p = SmartOled();
      for (final i in [0, 1, 2, 10, 11, 12, 13, 14, 15, 16, 17]) {
        expect(
          send(p, i, 0, clock: clock, current: HelmetOledMode.bigSpeed),
          isNull,
        );
      }
      expect(
        send(p, 18, 0, clock: clock, current: HelmetOledMode.bigSpeed),
        clock ? HelmetOledMode.clock : HelmetOledMode.hud,
      );
    }
  });
  testWidgets('診斷不要求額外定位，關閉後釋放更新，手動指令退出智慧顯示', (tester) async {
    SharedPreferences.setMockInitialValues({'demo_mode': true});
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.35;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final c = ProviderContainer();
    addTearDown(c.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(container: c, child: const SmartHelmetHudApp()),
    );
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('我的'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('感測'));
    await tester.pumpAndSettle();
    final session = c.read(helmetAppProvider).locationSession;
    await tester.tap(find.byTooltip('GPS 即時診斷'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('Demo 模擬定位'), findsOneWidget);
    expect(c.read(helmetAppProvider).locationSession, session);
    expect(tester.takeException(), isNull);
    await tester.pageBack();
    await tester.pumpAndSettle();
    final ctrl = c.read(helmetAppProvider.notifier);
    ctrl.setSmartOled(true);
    expect(c.read(helmetAppProvider).smartOled, isTrue);
    await ctrl.sendHelmetCommand(
      BleConstants.cmdSetOledMode,
      HelmetOledMode.hud.code,
    );
    expect(c.read(helmetAppProvider).smartOled, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

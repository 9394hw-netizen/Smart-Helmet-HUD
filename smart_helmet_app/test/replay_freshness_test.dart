import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_helmet_hud/core/utils/geo_utils.dart';
import 'package:smart_helmet_hud/features/rides/track_replay.dart';
import 'package:smart_helmet_hud/models/helmet_telemetry.dart';
import 'package:smart_helmet_hud/models/oled_frame.dart';
import 'package:smart_helmet_hud/services/device/device_manager.dart';
import 'package:smart_helmet_hud/services/navigation/gps_quality_manager.dart';
import 'package:smart_helmet_hud/widgets/oled_mirror_widget.dart';

void main() {
  test('同一筆漂移定位重複解析不算三次，過濾期間不採用其速度與方向', () {
    final mgr = GpsQualityManager();
    final start = DateTime.utc(2026);
    ResolvedGpsState fix(int ms, int sample) => mgr.resolve(
      isDemoMode: false,
      telemetry: null,
      phoneFix: PhoneGpsFix(
        location: GeoPoint(sample == 0 ? 25 : 25.01, 121),
        accuracyMeters: 5,
        timestamp: start.add(Duration(milliseconds: sample)),
        speedKmh: 60,
        headingDeg: 45,
      ),
      allowPhoneFallback: true,
      preference: GpsSourcePreference.auto,
      now: start.add(Duration(milliseconds: ms)),
    );
    fix(0, 0);
    for (final t in [30, 100, 300, 1000]) {
      final result = fix(t, 30);
      expect(result.rejectedJump, isTrue);
      expect(result.location!.lat, 25);
      expect(result.speedKmh, isNull);
      expect(result.headingDeg, isNull);
    }
    expect(fix(1500, 1500).rejectedJump, isTrue);
    expect(fix(1600, 30).rejectedJump, isTrue);
    expect(fix(2000, 2000).location!.lat, 25.01);
  });
  test('回放不跨斷點計算距離，定位點重疊時仍置中', () {
    final track = ReplayTrack(
      const [GeoPoint(0, 0), GeoPoint(0, .001), GeoPoint(1, 1), GeoPoint(1, 1)],
      {2},
    );
    expect(track.meters[1], closeTo(111, 1));
    expect(track.meters.last, track.meters[1]);
    expect(track.segments, [1, 1, 2, 2]);
    final same = ReplayTrack(const [GeoPoint(1, 1), GeoPoint(1, 1)], {});
    expect(same.project(0, const Size(300, 250)), const Offset(150, 125));
  });
  testWidgets('小螢幕大字體可逐點、暫停、拖曳與重播，背景自動暫停', (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(360, 640),
            textScaler: TextScaler.linear(1.35),
          ),
          child: const TrackReplayPage.example(),
        ),
      ),
    );
    await tester.tap(find.byTooltip('下一點'));
    await tester.pump();
    expect(find.text('定位點 2 / 12'), findsOneWidget);
    await tester.tap(find.text('播放'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('暫停'), findsOneWidget);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(find.text('播放'), findsOneWidget);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.drag(find.byType(Slider), const Offset(320, 0));
    await tester.pumpAndSettle();
    expect(find.text('第 2 / 2 段'), findsOneWidget);
    await tester.tap(find.text('重播'));
    await tester.pump();
    expect(find.text('定位點 1 / 12'), findsOneWidget);
    await tester.tap(find.text('暫停'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
  testWidgets('藍牙仍連線時 OLED 獨立逾時且換幀後恢復', (tester) async {
    Widget screen(int seq) => MaterialApp(
      home: Scaffold(
        body: OledMirrorWidget(
          isConnected: true,
          isDataStale: false,
          isDemo: false,
          frame: OledMirrorFrame(
            seq: seq,
            mode: OledFrameMode.hud,
            navIcon: NavManeuver.none,
            invertedHeader: false,
            blanked: false,
            bigHero: false,
            navSplit: false,
            bleConnected: true,
            contrast: 100,
            heroText: '',
            heroUnit: '',
            lines: const ['', '', '', '', '', ''],
            ttlMs: 2000,
            receivedAt: DateTime.now(),
          ),
        ),
      ),
    );
    await tester.pumpWidget(screen(1));
    await tester.pump(const Duration(milliseconds: 1500));
    await tester.pumpWidget(screen(2));
    await tester.pump(const Duration(milliseconds: 800));
    expect(find.text('標準 HUD'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('等待新畫面'), findsOneWidget);
    await tester.pumpWidget(screen(3));
    expect(find.text('標準 HUD'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

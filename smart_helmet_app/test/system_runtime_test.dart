import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:smart_helmet_hud/features/settings/system_diagnostics_page.dart';
import 'package:smart_helmet_hud/core/utils/geo_utils.dart';
import 'package:smart_helmet_hud/models/ride_models.dart';
import 'package:smart_helmet_hud/services/background/native_session_bridge.dart';
import 'package:smart_helmet_hud/services/database/local_database_service.dart';
import 'package:smart_helmet_hud/services/sync/cross_device_sync_service.dart';

class _RealHttp extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('診斷輸出完整遮蔽模擬金鑰並保留一般文字', () {
    final mock = ['AI', 'za', 'x' * 34, '_'].join();
    expect(redactDiagnosticLog('測試 $mock 完成'), '測試 [API 金鑰] 完成');
    expect(redactDiagnosticLog('導航正常'), '導航正常');
  });
  Map<String, dynamic> frame(
    int speed, {
    String alarm = '待命',
    String detail = '',
  }) => {'speedText': '$speed', 'alarmState': alarm, 'subtitle': detail};
  late List<Map<String, dynamic>> sent;
  Future<void> send(Map<String, dynamic> payload) async => sent.add(payload);
  setUp(() => sent = []);

  test('動態島忽略未顯示的定位說明，有新資料時才在過期前續期', () async {
    var now = Duration.zero;
    final gate = SessionOverlayThrottle(ios: true, clock: () => now);
    gate.markStarted(frame(0));
    now = const Duration(seconds: 29);
    await gate.submit(frame(0, detail: '定位良好'), force: true, send: send);
    expect(sent, isEmpty);
    now = const Duration(seconds: 30);
    await gate.submit(frame(0), force: false, send: send);
    expect(sent, hasLength(1));
  });

  testWidgets('動態島節流只保留最新速度，警報與解除立即送出且不補發舊狀態', (tester) async {
    final gate = SessionOverlayThrottle(ios: true, clock: () => Duration.zero);
    gate.markStarted(frame(1));
    for (var speed = 2; speed <= 32; speed++) {
      await gate.submit(frame(speed), force: false, send: send);
    }
    await tester.pump(const Duration(milliseconds: 3999));
    expect(sent, isEmpty);
    await tester.pump(const Duration(milliseconds: 1));
    expect(sent.single['speedText'], '32');
    await gate.submit(frame(33), force: false, send: send);
    await gate.submit(frame(34, alarm: '警報'), force: false, send: send);
    await gate.submit(frame(35), force: false, send: send);
    await tester.pump(const Duration(seconds: 6));
    expect(sent.map((e) => e['speedText']), ['32', '34', '35']);
  });

  testWidgets('Android 通知合併、撤回及停止後清除待送資料', (tester) async {
    final gate = SessionOverlayThrottle(ios: false, clock: () => Duration.zero);
    gate.markStarted(frame(1));
    await gate.submit(frame(2), force: false, send: send);
    await gate.submit(frame(1), force: false, send: send);
    await tester.pump(const Duration(seconds: 2));
    expect(sent, isEmpty);
    await gate.submit(frame(3, detail: '良好'), force: false, send: send);
    await tester.pump(const Duration(milliseconds: 1500));
    expect(sent.single['subtitle'], '良好');
    await gate.submit(frame(4), force: false, send: send);
    gate.reset();
    await tester.pump(const Duration(seconds: 3));
    expect(sent, hasLength(1));
  });

  test('大量軌跡背景解析保留分段、順序與損壞紀錄摘要', () async {
    final ride = RideRecord(
      startedAt: DateTime(2026),
      durationSeconds: 3600,
      distanceMeters: 1000,
      avgSpeedKmh: 1,
      maxSpeedKmh: 3,
      alertCount: 0,
      isDemo: true,
      routePoints: List.generate(3200, (i) => GeoPoint(25 + i / 100000, 121)),
      routeSegmentStarts: const {1500},
    );
    final data = ride.toDbMap();
    expect((data['route_json'] as String).length, greaterThan(65536));
    final result = await LocalDatabaseService.decodeHistory([
      data,
      {...data, 'route_json': '['},
    ]);
    expect(result.first.toDbMap(), data);
    expect(result.last.routePoints, isEmpty);
    expect(result.last.durationSeconds, 3600);
  });

  test('網卡順序不應重連，換網後重建並重新完成雙向認證', () async {
    final previous = HttpOverrides.current;
    HttpOverrides.global = _RealHttp();
    addTearDown(() => HttpOverrides.global = previous);
    final host = CrossDeviceSyncService();
    final peer = CrossDeviceSyncService();
    addTearDown(host.dispose);
    addTearDown(peer.dispose);
    for (final s in [host, peer]) {
      await s.start(
        deviceId: s == host ? 'mac' : 'phone',
        deviceName: '測試',
        groupCode: 'TEST452',
        preferredWsPort: 0,
        enableUdpDiscovery: false,
      );
    }
    await host.refreshNetwork(
      readAddresses: () async => ['192.0.2.1', '192.0.2.2'],
    );
    final port = host.boundWsPort;
    expect(await peer.connectManualPeer('127.0.0.1:$port'), isTrue);
    await host.refreshNetwork(
      readAddresses: () async => ['192.0.2.2', '192.0.2.1'],
    );
    expect(host.boundWsPort, port);
    expect(host.peers.single.deviceId, 'phone');
    await host.refreshNetwork(readAddresses: () async => []);
    expect(host.localAddresses, isEmpty);
    await host.refreshNetwork(readAddresses: () async => ['192.0.2.3']);
    expect(host.localAddresses, ['192.0.2.3']);
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (host.peers.isEmpty && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(host.peers.single.deviceId, 'phone');
  });

  test('前景網卡查詢遲到不能重開已休眠的連線或覆蓋喚醒設定', () async {
    final service = CrossDeviceSyncService();
    addTearDown(service.dispose);
    await service.start(
      deviceId: 'work',
      deviceName: '測試',
      groupCode: 'TEST452',
      preferredWsPort: 0,
      enableUdpDiscovery: false,
    );
    final lateResult = Completer<List<String>>();
    final pending = service.refreshNetwork(
      readAddresses: () => lateResult.future,
    );
    await service.setPowerProfile(SyncPowerProfile.backgroundPaused);
    expect(service.boundWsPort, isNull);
    await service.onAppResumed();
    lateResult.complete(['192.0.2.55']);
    await pending;
    expect(service.localAddresses, isNot(contains('192.0.2.55')));
    expect(service.isRunning, isTrue);
    expect(service.powerProfile, SyncPowerProfile.foregroundActive);
  });
}

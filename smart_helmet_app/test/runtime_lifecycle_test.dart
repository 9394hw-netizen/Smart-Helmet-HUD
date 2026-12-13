import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_helmet_hud/features/dashboard/dashboard_page.dart';
import 'package:smart_helmet_hud/providers/cross_device_sync_provider.dart';
import 'package:smart_helmet_hud/providers/helmet_app_provider.dart';
import 'package:smart_helmet_hud/services/ble/ble_service.dart';
import 'package:smart_helmet_hud/services/device/device_manager.dart';
import 'package:smart_helmet_hud/services/sync/cross_device_sync_service.dart';

class _FourHelmets extends HelmetAppController {
  int wakes = 0;
  String? selected;

  @override
  void onMacWake() => wakes++;
  @override
  void setPrimaryHelmet(String deviceId) => selected = deviceId;
  @override
  void setDashboardMirrorVisible(bool visible) {}
  @override
  HelmetAppState build() => HelmetAppState(
    initialized: true,
    settings: const DeviceSettingsState(demoMode: false),
    ble: const BleDiagnostics(state: BleLinkState.connected, deviceName: '主機'),
    connectedHelmets: List.generate(
      4,
      (i) => BleConnectedDevice(
        id: 'helmet-$i',
        name: '第${i + 1}頂安全帽裝置名稱很長',
        isPrimary: i == 0,
        state: BleLinkState.connected,
        rssi: -60,
      ),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  testWidgets('四頂安全帽在 360×640 與 1.35 倍大字仍可切換最後一頂', (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final app = _FourHelmets();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [helmetAppProvider.overrideWith(() => app)],
        child: MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(1.35)),
            child: child!,
          ),
          home: DashboardPage(
            onOpenNavigation: () {},
            onOpenSafety: () {},
            onOpenSettings: () {},
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.textContaining('已連 4 台').first);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final button = find.text('設為主').last;
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(app.selected, 'helmet-3');
    await tester.pumpWidget(const SizedBox.shrink());
  });
  test('Mac 休眠停止連動，重複喚醒只恢復一次且移除橋接回呼', () async {
    final app = _FourHelmets();
    final container = ProviderContainer(
      overrides: [helmetAppProvider.overrideWith(() => app)],
    );
    final bridge = container.read(nativeSessionBridgeProvider);
    try {
      final ctrl = container.read(crossDeviceSyncProvider.notifier);
      await Future<void>.delayed(Duration.zero);
      await ctrl.setEnabled(true);
      final service = container.read(crossDeviceSyncServiceProvider);
      final sleep = bridge.onMacSleepChanged!;
      Future<SyncIncomingEvent> waitForRunning(bool value) => service.events
          .firstWhere(
            (event) =>
                event is SyncStatusChangedEvent && event.running == value,
          )
          .timeout(const Duration(seconds: 5));
      final stopped = waitForRunning(false);
      sleep(true);
      await stopped;
      expect(service.isPausedForBackground, isTrue);
      final resumed = waitForRunning(true);
      sleep(false);
      sleep(false);
      await resumed;
      expect(app.wakes, 1);
      expect(service.isRunning, isTrue);
      expect(service.boundWsPort, isNotNull);
      await ctrl.setEnabled(false);
    } finally {
      container.dispose();
    }
    expect(bridge.onMacSleepChanged, isNull);
  }, skip: !Platform.isMacOS);
}

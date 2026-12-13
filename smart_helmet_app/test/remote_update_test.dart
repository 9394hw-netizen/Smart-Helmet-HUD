import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_helmet_hud/main.dart';
import 'package:smart_helmet_hud/providers/remote_update_provider.dart';
import 'package:smart_helmet_hud/services/update/remote_update_service.dart';

class _FakeCodePushClient implements CodePushClient {
  _FakeCodePushClient({
    required this.available,
    this.currentPatch,
    this.checkResult = CodePushCheckResult.upToDate,
    this.throwOnCheck = false,
  });

  final bool available;
  int? currentPatch;
  int? nextPatch;
  CodePushCheckResult checkResult;
  bool throwOnCheck;
  bool throwOnDownload = false;
  Completer<CodePushCheckResult>? pendingCheck;
  Completer<int?>? pendingCurrentPatch;
  int checkCalls = 0;
  int downloadCalls = 0;

  @override
  bool get isAvailable => available;

  @override
  Future<int?> readCurrentPatchNumber() async {
    final pending = pendingCurrentPatch;
    return pending == null ? currentPatch : await pending.future;
  }

  @override
  Future<int?> readNextPatchNumber() async => nextPatch;

  @override
  Future<CodePushCheckResult> checkForUpdate() async {
    checkCalls++;
    if (throwOnCheck) throw Exception('network timeout');
    final pending = pendingCheck;
    return pending == null ? checkResult : await pending.future;
  }

  @override
  Future<void> downloadUpdate() async {
    downloadCalls++;
    if (throwOnDownload) throw Exception('download interrupted');
    nextPatch = (currentPatch ?? 0) + 1;
    checkResult = CodePushCheckResult.restartRequired;
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({
      'demo_mode': true,
      'auto_reconnect': false,
      'remote_update_auto_check': false,
    });
  });

  test('未啟用熱更新引擎時誠實回報一般建置且不拋例外', () async {
    final client = _FakeCodePushClient(available: false);
    final container = ProviderContainer(
      overrides: [codePushClientProvider.overrideWithValue(client)],
    );
    addTearDown(container.dispose);

    container.read(remoteUpdateProvider);
    await Future<void>.delayed(const Duration(milliseconds: 50));

    final initial = container.read(remoteUpdateProvider);
    expect(initial.isEngineAvailable, isFalse);
    expect(initial.phase, RemoteUpdatePhase.unavailable);
    expect(initial.shouldShowDashboardBanner, isFalse);

    await container.read(remoteUpdateProvider.notifier).checkForUpdate();
    expect(
      container.read(remoteUpdateProvider).phase,
      RemoteUpdatePhase.unavailable,
    );
    expect(client.checkCalls, 0);
  });

  test('偵測到新版熱更新並下載成功後轉為待重啟套用狀態', () async {
    final client = _FakeCodePushClient(
      available: true,
      currentPatch: 2,
      checkResult: CodePushCheckResult.outdated,
    );
    final container = ProviderContainer(
      overrides: [codePushClientProvider.overrideWithValue(client)],
    );
    addTearDown(container.dispose);

    container.read(remoteUpdateProvider);
    await Future<void>.delayed(const Duration(milliseconds: 50));

    final ctrl = container.read(remoteUpdateProvider.notifier);
    await ctrl.checkForUpdate();
    final found = container.read(remoteUpdateProvider);
    expect(found.phase, RemoteUpdatePhase.available);
    expect(found.shouldShowDashboardBanner, isTrue);
    expect(found.currentPatchLabel, 'Patch #2');

    await ctrl.downloadUpdate();
    final ready = container.read(remoteUpdateProvider);
    expect(ready.phase, RemoteUpdatePhase.restartRequired);
    expect(ready.nextPatchNumber, 3);
    expect(ready.shouldShowDashboardBanner, isTrue);
    expect(client.downloadCalls, 1);
  });

  test('檢查更新發生網路錯誤時安全轉為錯誤狀態並可恢復', () async {
    final client = _FakeCodePushClient(available: true, throwOnCheck: true);
    final container = ProviderContainer(
      overrides: [codePushClientProvider.overrideWithValue(client)],
    );
    addTearDown(container.dispose);

    container.read(remoteUpdateProvider);
    await Future<void>.delayed(const Duration(milliseconds: 50));

    final ctrl = container.read(remoteUpdateProvider.notifier);
    await ctrl.checkForUpdate();
    expect(container.read(remoteUpdateProvider).phase, RemoteUpdatePhase.error);
    expect(container.read(remoteUpdateProvider).errorMessage, isNotNull);

    client.throwOnCheck = false;
    client.checkResult = CodePushCheckResult.upToDate;
    await ctrl.checkForUpdate();
    expect(
      container.read(remoteUpdateProvider).phase,
      RemoteUpdatePhase.upToDate,
    );
  });

  test('可用的引擎遇到更新服務中斷時仍能重試', () async {
    final client = _FakeCodePushClient(
      available: true,
      checkResult: CodePushCheckResult.unavailable,
    );
    final container = ProviderContainer(
      overrides: [codePushClientProvider.overrideWithValue(client)],
    );
    addTearDown(container.dispose);
    final ctrl = container.read(remoteUpdateProvider.notifier);
    await ctrl.checkForUpdate();
    expect(container.read(remoteUpdateProvider).statusLabelZh, '更新暫時無法使用');

    client.checkResult = CodePushCheckResult.upToDate;
    await ctrl.checkForUpdate();
    expect(container.read(remoteUpdateProvider).statusLabelZh, '已是最新');
  });

  testWidgets('關閉自動更新會取消排程和進行中檢查後的自動下載', (tester) async {
    SharedPreferences.setMockInitialValues({'remote_update_auto_check': true});
    final client = _FakeCodePushClient(available: true);
    final container = ProviderContainer(
      overrides: [codePushClientProvider.overrideWithValue(client)],
    );
    addTearDown(container.dispose);
    final ctrl = container.read(remoteUpdateProvider.notifier);
    await tester.pump();
    await ctrl.setAutoCheckEnabled(false);
    await tester.pump(const Duration(seconds: 2));
    expect(client.checkCalls, 0);

    await ctrl.setAutoCheckEnabled(true);
    client.pendingCheck = Completer();
    final automatic = ctrl.checkAutomatically();
    await tester.pump();
    expect(client.checkCalls, 1);
    await ctrl.setAutoCheckEnabled(false);
    client.pendingCheck!.complete(CodePushCheckResult.outdated);
    await automatic;
    expect(
      container.read(remoteUpdateProvider).phase,
      RemoteUpdatePhase.available,
    );
    expect(client.downloadCalls, 0);

    await ctrl.downloadUpdate();
    expect(client.downloadCalls, 1);
  });

  test('檢查等待初始化，重疊請求只執行一次，回滾時清除舊補丁號', () async {
    final client = _FakeCodePushClient(available: true, currentPatch: 2)
      ..pendingCurrentPatch = Completer()
      ..nextPatch = 3
      ..checkResult = CodePushCheckResult.restartRequired;
    final container = ProviderContainer(
      overrides: [codePushClientProvider.overrideWithValue(client)],
    );
    addTearDown(container.dispose);
    final ctrl = container.read(remoteUpdateProvider.notifier);
    final first = ctrl.checkForUpdate();
    final duplicate = ctrl.checkForUpdate();
    expect(client.checkCalls, 0);
    client.pendingCurrentPatch!.complete(2);
    await Future.wait([first, duplicate]);
    expect(client.checkCalls, 1);
    expect(container.read(remoteUpdateProvider).nextPatchNumber, 3);

    client
      ..pendingCurrentPatch = null
      ..currentPatch = null
      ..nextPatch = null
      ..checkResult = CodePushCheckResult.upToDate;
    await ctrl.checkForUpdate();
    final rolledBack = container.read(remoteUpdateProvider);
    expect(rolledBack.phase, RemoteUpdatePhase.upToDate);
    expect(rolledBack.currentPatchLabel, '基準版');
    expect(rolledBack.nextPatchNumber, isNull);
    await ctrl.downloadUpdate();
    expect(client.downloadCalls, 0);
  });

  testWidgets('設定頁與首頁完整呈現遠端熱更新卡片並可互動下載', (tester) async {
    final client = _FakeCodePushClient(
      available: true,
      currentPatch: 1,
      checkResult: CodePushCheckResult.outdated,
    );

    tester.view.physicalSize = const Size(1080, 2280);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [codePushClientProvider.overrideWithValue(client)],
        child: const SmartHelmetHudApp(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 350));

    // 前往設定頁檢查遠端更新卡片
    await tester.tap(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.text('我的'),
      ),
    );
    await tester.pump(const Duration(milliseconds: 250));

    await tester.scrollUntilVisible(
      find.text('遠端更新 (OTA)'),
      220,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(find.text('遠端更新 (OTA)'));
    expect(find.text('遠端更新 (OTA)'), findsOneWidget);
    await tester.tap(find.text('遠端更新 (OTA)'));
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('檢查遠端更新'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('檢查遠端更新'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.text('有新版本'), findsOneWidget);
    expect(find.text('下載更新'), findsOneWidget);

    // 切回儀表頁應同步出現輕量更新橫幅
    await tester.tap(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.text('首頁'),
      ),
    );
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('發現新的遠端更新'), findsOneWidget);

    // 點擊橫幅上的下載鈕，轉為遠端新版已就緒
    await tester.tap(find.text('下載'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('遠端新版已就緒'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}

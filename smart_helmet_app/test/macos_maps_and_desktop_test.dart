import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_helmet_hud/main.dart';
import 'package:smart_helmet_hud/models/ride_statistics.dart';
import 'package:smart_helmet_hud/providers/helmet_app_provider.dart';
import 'package:smart_helmet_hud/providers/map_provider.dart';
import 'package:smart_helmet_hud/providers/remote_update_provider.dart';
import 'package:smart_helmet_hud/services/database/local_database_service.dart';
import 'package:smart_helmet_hud/services/device/device_manager.dart';
import 'package:smart_helmet_hud/widgets/desktop_layout.dart';

class _EmptyStatsDb extends LocalDatabaseService {
  @override
  Future<RideStatistics> getRideStatistics({
    required DateTime start,
    required DateTime end,
    required bool isDemo,
  }) async {
    return RideStatistics.fromRows(const []);
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('macOS MapProvider 支援 Google Maps 與 Apple 地圖並記住偏好，Android 保留 OSM 備援', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    final container = ProviderContainer();
    addTearDown(container.dispose);

    final initial = container.read(mapProvider);
    expect(initial.availableEngines, [
      NativeMapEngine.googleMaps,
      NativeMapEngine.appleMapKit,
      NativeMapEngine.openStreetMap,
    ]);
    expect(initial.usesOpenStreetMap, isFalse);

    container.read(mapProvider.notifier).setEngine(NativeMapEngine.appleMapKit);
    expect(container.read(mapProvider).engine, NativeMapEngine.appleMapKit);
    await Future<void>.delayed(const Duration(milliseconds: 50));

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('preferred_map_engine'), 'appleMapKit');

    // 重新建立容器應讀回已儲存的 Apple 地圖偏好
    final restoredContainer = ProviderContainer();
    addTearDown(restoredContainer.dispose);
    restoredContainer.read(mapProvider);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(
      restoredContainer.read(mapProvider).engine,
      NativeMapEngine.appleMapKit,
    );

    // 驗證 Android 無原生金鑰時仍維持 OpenStreetMap 公開版備援
    final previousNativeConfigured = DeviceManager.nativeMapsSdkConfigured;
    final previousAndroidRuntime = MapViewState.isAndroidRuntime;
    addTearDown(() {
      DeviceManager.setRuntimeNativeMapsSdkConfigured(previousNativeConfigured);
      MapViewState.isAndroidRuntime = previousAndroidRuntime;
    });
    DeviceManager.setRuntimeNativeMapsSdkConfigured(false);
    MapViewState.isAndroidRuntime = () => true;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    const androidState = MapViewState(engine: NativeMapEngine.googleMaps);
    expect(androidState.usesOpenStreetMap, isTrue);
  });

  testWidgets('macOS 寬視窗雙欄儀表板、雙欄感測與設定頁地圖引擎同步切換', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(1280, 820);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final container = ProviderContainer(
      overrides: [localDbServiceProvider.overrideWithValue(_EmptyStatsDb())],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const SmartHelmetHudApp(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 350));

    // 左側品牌展開側欄與雙欄儀表板無溢位
    final rail = find.byType(NavigationRail);
    expect(rail, findsOneWidget);
    expect(find.text('HUD Desktop'), findsOneWidget);
    expect(find.text('即時監控'), findsOneWidget);
    expect(find.text('OLED 128×64 即時鏡像'), findsOneWidget);
    expect(find.text('更新頻率'), findsOneWidget);
    expect(find.text('出發前檢查'), findsWidgets);
    expect(tester.takeException(), isNull);

    tester.view.physicalSize = const Size(1000, 820);
    await tester.pumpAndSettle();
    expect(find.text('即時監控'), findsNothing);
    expect(find.text('OLED 128×64 即時鏡像'), findsNothing);
    tester.view.physicalSize = const Size(1280, 820);
    await tester.pumpAndSettle();
    expect(find.text('OLED 128×64 即時鏡像'), findsOneWidget);
    // 切至感測頁驗證寬視窗雙欄折線圖無溢位
    await tester.tap(find.descendant(of: rail, matching: find.text('感測')));
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.textContaining('加速度'), findsWidgets);
    expect(tester.takeException(), isNull);

    // 切至設定頁驗證「內嵌地圖引擎」分段切換器
    await tester.tap(find.descendant(of: rail, matching: find.text('設定')));
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('內嵌地圖引擎'), findsOneWidget);
    await tester.tap(find.text('Apple 地圖').first);
    await tester.pump(const Duration(milliseconds: 150));
    expect(container.read(mapProvider).engine, NativeMapEngine.appleMapKit);

    // 驗證鍵盤快捷鍵 ⌘M 依序切換地圖引擎（Apple -> OSM -> Google）與 ⌘2 切換到導航頁
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pump(const Duration(milliseconds: 150));
    expect(container.read(mapProvider).engine, NativeMapEngine.openStreetMap);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pump(const Duration(milliseconds: 150));
    expect(container.read(mapProvider).engine, NativeMapEngine.googleMaps);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.digit2);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byTooltip('放大地圖'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('macOS 中等視窗（840px）切換至緊湊 NavigationRail 側邊欄', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(840, 700);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final container = ProviderContainer(
      overrides: [localDbServiceProvider.overrideWithValue(_EmptyStatsDb())],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const SmartHelmetHudApp(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 350));

    expect(find.byType(NavigationRail), findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('macOS 深度優化：隱藏無效 OTA 卡、安全頁雙欄、版本顯示、⌘D 切換深淺色與 ⌘/ 快捷鍵對話框', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(1320, 840);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final container = ProviderContainer(
      overrides: [localDbServiceProvider.overrideWithValue(_EmptyStatsDb())],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const SmartHelmetHudApp(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 350));

    final rail = find.byType(NavigationRail);
    expect(rail, findsOneWidget);
    // 側欄底部顯示版本號與快捷鍵說明
    expect(find.text(kAppVersionLabel), findsOneWidget);
    expect(find.text('快捷鍵 (⌘/)'), findsOneWidget);

    // 切至安全頁驗證寬視窗 DesktopTwoColumn 雙欄無溢位
    await tester.tap(find.descendant(of: rail, matching: find.text('安全')));
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byType(DesktopTwoColumn), findsOneWidget);
    expect(find.text('分享位置'), findsOneWidget);
    expect(find.text('傾倒偵測設定'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // 切至設定頁驗證 macOS 自動隱藏無效的「遠端更新 (OTA)」一般建置卡
    await tester.tap(find.descendant(of: rail, matching: find.text('設定')));
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('遠端更新 (OTA)'), findsNothing);
    expect(find.text('內嵌地圖引擎'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // 驗證快捷鍵 ⌘D 切換深／淺色外觀
    final beforeMode = container.read(helmetAppProvider).settings.themeMode;
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyD);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pump(const Duration(milliseconds: 200));
    final afterMode = container.read(helmetAppProvider).settings.themeMode;
    expect(afterMode, isNot(beforeMode));
    expect(afterMode == ThemeMode.dark || afterMode == ThemeMode.light, isTrue);

    // 驗證快捷鍵 ⌘/ 彈出鍵盤快捷鍵說明對話框並可正常關閉
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.slash);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('macOS 鍵盤快捷鍵'), findsOneWidget);
    expect(find.text('⌘R'), findsOneWidget);
    expect(find.text('⇧⌘D'), findsOneWidget);
    await tester.tap(find.text('關閉'));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('macOS 鍵盤快捷鍵'), findsNothing);

    // 驗證來自 macOS 系統選單列的切換地圖引擎回呼
    final engineBefore = container.read(mapProvider).engine;
    container
        .read(helmetAppProvider.notifier)
        .handleMacMenuAction('cycleMapEngine');
    await tester.pump(const Duration(milliseconds: 100));
    expect(container.read(mapProvider).engine, isNot(engineBefore));
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}

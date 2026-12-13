import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_helmet_hud/main.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('智慧安全帽 App 6 大頁面導覽、OLED 鏡像與安全確認對話框整合測試', (tester) async {
    // 模擬標準現代手機螢幕尺寸（412x915）
    tester.view.physicalSize = const Size(1236, 2745);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(const ProviderScope(child: SmartHelmetHudApp()));
    await tester.pump(const Duration(milliseconds: 350));

    // 1. 首頁儀表板：確認標題、Demo 橫幅、停車位置記憶與 OLED 鏡像存在
    expect(find.text('智慧安全帽 HUD'), findsOneWidget);
    expect(find.text('Demo 模擬'), findsOneWidget);
    expect(find.text('記錄騎乘'), findsOneWidget);
    expect(find.text('OLED 128×64 即時鏡像'), findsNothing);
    expect(find.text('停車位置記憶'), findsOneWidget);

    // 測試進入與退出全螢幕專注騎乘模式
    await tester.tap(find.byTooltip('全螢幕專注騎乘模式'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('退出專注'), findsOneWidget);
    expect(find.text('記停車'), findsOneWidget);
    await tester.tap(find.text('退出專注'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 200));

    final details = find.text('安全帽詳細資訊');
    await tester.scrollUntilVisible(
      details,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(details);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('OLED 128×64 即時鏡像'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('OLED 128×64 即時鏡像'), findsOneWidget);
    await tester.ensureVisible(details);
    await tester.tap(details);
    await tester.pumpAndSettle();
    expect(find.text('OLED 128×64 即時鏡像'), findsNothing);

    // 2. 驗證導航搜尋和地圖控制之間保留可操作的地圖空間
    await tester.tap(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.text('導航'),
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));
    final searchFieldRect = tester.getRect(find.byType(TextField).first);
    final mapMenuRect = tester.getRect(find.byTooltip('地圖選項'));
    expect(mapMenuRect.top, greaterThan(searchFieldRect.bottom + 300));
    expect(find.text('在 Google Maps 開啟'), findsNothing);

    // 3. 切換至「感測」分頁
    await tester.tap(find.descendant(
      of: find.byType(NavigationBar), matching: find.text('我的'),
    ));
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tap(find.text('感測'));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('即時感測'), findsOneWidget);
    expect(find.text('加速度 (g)'), findsOneWidget);

    // 4. 切換至「紀錄」分頁
    await tester.tap(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.text('紀錄'),
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('騎乘紀錄'), findsOneWidget);
    await tester.tap(find.byTooltip('示範軌跡回放'));
    await tester.pumpAndSettle();
    expect(find.text('Demo · 軌跡回放'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();

    // 5. 切換至「安全」分頁並驗證位置分享必先彈出二次確認對話框
    await tester.tap(find.descendant(
      of: find.byType(NavigationBar), matching: find.text('我的'),
    ));
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tap(find.text('安全'));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('安全與警報'), findsOneWidget);
    const safetyNote = 'App 不會自動撥打緊急電話。';
    expect(find.text(safetyNote), findsNothing);
    await tester.tap(find.byTooltip('安全說明'));
    await tester.pumpAndSettle();
    expect(find.text(safetyNote), findsOneWidget);
    await tester.tap(find.text('關閉'));
    await tester.pumpAndSettle();

    final shareBtn = find.text('分享位置');
    expect(find.text('緊急聯絡人姓名'), findsNothing);
    expect(shareBtn, findsOneWidget);
    await tester.tap(shareBtn);
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('確認分享目前位置'), findsOneWidget);
    expect(find.text('查看分享內容'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pump(const Duration(milliseconds: 250));

    // 6. 切換至「設定」分頁
    await tester.tap(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.text('我的'),
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('裝置與系統設定'), findsOneWidget);

    expect(find.text('OLED 顯示模式'), findsNothing);
    await tester.scrollUntilVisible(
      find.text('安全帽顯示'),
      180,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(find.text('安全帽顯示'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('安全帽顯示'));
    await tester.pumpAndSettle();
    expect(find.text('OLED 顯示模式'), findsOneWidget);
    final smart = find.text('OLED 智慧模式');
    await tester.ensureVisible(smart);
    await tester.pumpAndSettle();
    await tester.tap(smart);
    await tester.pumpAndSettle();
    expect(find.text('主帽限定 · 手動選模式會關閉'), findsOneWidget);
    await tester.ensureVisible(find.text('大字速度').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('大字速度').last);
    await tester.pumpAndSettle();
    expect(find.text('主帽限定 · 手動選模式會關閉'), findsNothing);
    await tester.tap(find.byTooltip('系統效能與診斷'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('省電模式'), findsOneWidget);
    expect(find.text('Demo（BLE 硬體停用）'), findsOneWidget);
    expect(find.text('無法取得'), findsNothing);
    await tester.tap(find.text('詳細數據'));
    await tester.pumpAndSettle();
    expect(find.text('無法取得'), findsWidgets);

    // 釋放 ProviderScope 清理模擬器 Timer
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}

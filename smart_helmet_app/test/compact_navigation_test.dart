import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_helmet_hud/widgets/compact_navigation.dart';

void main() {
  testWidgets('四個入口對應原始分頁，感測及安全共用我的入口', (tester) async {
    final taps = <int>[];
    for (final page in [0, 1, 2, 3, 4, 5]) {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            bottomNavigationBar: CompactNavigation(
              page: page,
              urgent: false,
              selectPage: taps.add,
            ),
          ),
        ),
      );
      final bar = tester.widget<NavigationBar>(find.byType(NavigationBar));
      expect(bar.destinations.length, 4);
      expect(bar.selectedIndex, [0, 1, 3, 2, 3, 3][page]);
    }
    for (final label in ['首頁', '導航', '紀錄', '我的']) {
      await tester.tap(find.text(label));
    }
    expect(taps, [0, 1, 3, 5]);
  });

  testWidgets('警報時第四入口直接進安全頁，解除後回到我的', (tester) async {
    final taps = <int>[];
    for (final urgent in [true, false]) {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            bottomNavigationBar: CompactNavigation(
              page: 1,
              urgent: urgent,
              selectPage: taps.add,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(urgent ? '警報' : '我的'));
    }
    expect(taps, [4, 5]);
  });
}

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_helmet_hud/core/theme/app_theme.dart';
import 'package:smart_helmet_hud/features/riding/focus_riding_page.dart';
import 'package:smart_helmet_hud/main.dart';
import 'package:smart_helmet_hud/services/device/device_manager.dart';

void main() {
  test(
    'upgrade opens in light appearance and stores later choices separately',
    () async {
      SharedPreferences.setMockInitialValues({'theme_mode': 'dark'});
      final device = DeviceManager();
      expect((await device.load()).themeMode, ThemeMode.light);
      await device.saveThemeMode(ThemeMode.dark);
      expect((await device.load()).themeMode, ThemeMode.dark);
      await device.saveThemeMode(ThemeMode.system);
      expect((await device.load()).themeMode, ThemeMode.system);
      await device.saveThemeMode(ThemeMode.light);
      expect((await device.load()).themeMode, ThemeMode.light);
    },
  );

  test('daylight status text meets contrast on cards and tinted badges', () {
    const tones = HudPalette.light;
    for (final tone in [
      tones.info,
      tones.infoMuted,
      tones.success,
      tones.warning,
      tones.danger,
      tones.accent,
    ]) {
      expect(_contrast(tone, AppColors.lightBg), greaterThanOrEqualTo(4.5));
      final tinted = Color.alphaBlend(
        tone.withValues(alpha: 0.16),
        AppColors.lightSurface,
      );
      expect(_contrast(tone, tinted), greaterThanOrEqualTo(4.5));
    }
    expect(_contrast(tones.info, tones.onInfo), greaterThanOrEqualTo(4.5));
    expect(_contrast(tones.danger, tones.onDanger), greaterThanOrEqualTo(4.5));
  });

  testWidgets('upgraded dashboard and focus riding both open in daylight', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({'theme_mode': 'dark'});
    tester.view.physicalSize = const Size(1200, 2600);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(const ProviderScope(child: SmartHelmetHudApp()));
    await tester.pump(const Duration(milliseconds: 350));
    final dashboard = tester.element(find.text('智慧安全帽 HUD'));
    expect(Theme.of(dashboard).brightness, Brightness.light);

    await tester.tap(find.byTooltip('全螢幕專注騎乘模式'));
    await tester.pumpAndSettle();
    final focus = find.descendant(
      of: find.byType(FocusRidingPage),
      matching: find.byType(Scaffold),
    );
    final focusContext = tester.element(focus);
    expect(Theme.of(focusContext).scaffoldBackgroundColor, AppColors.lightBg);
    expect(find.text('退出專注'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

double _contrast(Color a, Color b) {
  final first = a.computeLuminance() + 0.05;
  final second = b.computeLuminance() + 0.05;
  return first > second ? first / second : second / first;
}

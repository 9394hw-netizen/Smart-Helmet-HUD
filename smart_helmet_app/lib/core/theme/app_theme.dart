import 'package:material_ui/material_ui.dart';

/// 全站統一間距與圓角設計標記
class AppSpacing {
  AppSpacing._();

  static const double pageHorizontal = 16;
  static const double cardGap = 12;
  static const double sectionGap = 16;
  static const double cardPadding = 16;
  static const double controlHeight = 48;
  static const double heroControlHeight = 54;
}

class AppRadii {
  AppRadii._();

  static const double card = 20;
  static const double control = 14;
  static const double inner = 12;
  static const double pill = 999;
}

/// 智慧安全帽車載儀表設計色票（現代電鈷藍日間高質感 + 午夜星藍深色夜騎風格）
class AppColors {
  AppColors._();

  // 深色夜騎座艙色票（沉穩午夜藍黑 + 冰晶高光）
  static const Color darkBg = Color(0xFF080D1A);
  static const Color darkSurface = Color(0xFF111A2E);
  static const Color darkSurfaceElevated = Color(0xFF1A2742);
  static const Color darkBorder = Color(0xFF26385B);

  // 淺色晴空質感色票（通透冰霧白底 + 純白立體懸浮卡片）
  static const Color lightBg = Color(0xFFF6F8FC);
  static const Color lightSurface = Color(0xFFFFFFFF);
  static const Color lightSurfaceElevated = Color(0xFFEDF2FA);
  static const Color lightBorder = Color(0xFFDEE6F0);

  // 深色／亮點功能色票
  static const Color cyan = Color(0xFF38BDF8); // 冰晶天藍（主資訊、速度、導航）
  static const Color cyanSoft = Color(0xFF0284C7);
  static const Color safeGreen = Color(0xFF34D399); // 翡翠綠（正常狀態、GPS 鎖定）
  static const Color warningAmber = Color(0xFFFBBF24); // 暖陽琥珀（倒數中、模擬模式）
  static const Color dangerRed = Color(0xFFFB7185); // 玫瑰緋紅（警報、傾倒）
  static const Color accentPurple = Color(0xFFA78BFA); // 星雲紫羅蘭（感測輔色）

  // 實體 0.96 吋 SSD1306 OLED 模擬色票（藍白發光質感）
  static const Color oledBezel = Color(0xFF121622);
  static const Color oledScreenBg = Color(0xFF02060E);
  static const Color oledPixelCyan = Color(0xFF67E8F9);
  static const Color oledPixelYellow = Color(0xFFFDE047);
}

class HudPalette {
  const HudPalette({
    required this.info,
    required this.infoMuted,
    required this.success,
    required this.warning,
    required this.danger,
    required this.accent,
    required this.onInfo,
    required this.onDanger,
    required this.heroStart,
    required this.heroEnd,
    required this.dangerStart,
    required this.dangerEnd,
    required this.successStart,
    required this.successEnd,
    required this.warningStart,
    required this.warningEnd,
  });

  final Color info;
  final Color infoMuted;
  final Color success;
  final Color warning;
  final Color danger;
  final Color accent;
  final Color onInfo;
  final Color onDanger;

  // 高質感車載卡片微漸層起迄色
  final Color heroStart;
  final Color heroEnd;
  final Color dangerStart;
  final Color dangerEnd;
  final Color successStart;
  final Color successEnd;
  final Color warningStart;
  final Color warningEnd;

  // 日間模式：現代寶石電鈷藍 × 翡翠 × 琥珀焦糖 × 玫瑰緋紅 × 星雲紫
  // 所有 6 個語意色於 lightBg 與 16% 淡色徽章底皆經精算 >= 4.75:1 高對比
  static const light = HudPalette(
    info: Color(0xFF1D4ED8),
    infoMuted: Color(0xFF355389),
    success: Color(0xFF046C4E),
    warning: Color(0xFF9A4D00),
    danger: Color(0xFFBE123C),
    accent: Color(0xFF6D28D9),
    onInfo: Colors.white,
    onDanger: Colors.white,
    heroStart: Color(0xFF1D4ED8),
    heroEnd: Color(0xFF2563EB),
    dangerStart: Color(0xFFBE123C),
    dangerEnd: Color(0xFFE11D48),
    successStart: Color(0xFF047857),
    successEnd: Color(0xFF059669),
    warningStart: Color(0xFFB45309),
    warningEnd: Color(0xFFD97706),
  );

  static const dark = HudPalette(
    info: AppColors.cyan,
    infoMuted: AppColors.cyanSoft,
    success: AppColors.safeGreen,
    warning: AppColors.warningAmber,
    danger: AppColors.dangerRed,
    accent: AppColors.accentPurple,
    onInfo: AppColors.darkBg,
    onDanger: AppColors.darkBg,
    heroStart: Color(0xFF0EA5E9),
    heroEnd: Color(0xFF38BDF8),
    dangerStart: Color(0xFFE11D48),
    dangerEnd: Color(0xFFFB7185),
    successStart: Color(0xFF059669),
    successEnd: Color(0xFF34D399),
    warningStart: Color(0xFFD97706),
    warningEnd: Color(0xFFFBBF24),
  );
}

extension HudThemeContext on BuildContext {
  HudPalette get hudColors => Theme.of(this).brightness == Brightness.dark
      ? HudPalette.dark
      : HudPalette.light;
}

class AppTheme {
  AppTheme._();

  static TextTheme _buildTextTheme(TextTheme base, Color primary, Color muted) {
    return base.copyWith(
      headlineMedium: base.headlineMedium?.copyWith(
        fontWeight: FontWeight.w800,
        letterSpacing: -0.4,
        color: primary,
      ),
      titleLarge: base.titleLarge?.copyWith(
        fontSize: 20,
        fontWeight: FontWeight.w800,
        letterSpacing: -0.25,
        color: primary,
      ),
      titleMedium: base.titleMedium?.copyWith(
        fontSize: 15,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.05,
        color: primary,
      ),
      titleSmall: base.titleSmall?.copyWith(
        fontSize: 13.5,
        fontWeight: FontWeight.w700,
        color: primary,
      ),
      bodyMedium: base.bodyMedium?.copyWith(
        fontSize: 14,
        height: 1.4,
        color: primary,
      ),
      bodySmall: base.bodySmall?.copyWith(
        fontSize: 12.5,
        height: 1.35,
        color: muted,
      ),
      labelLarge: base.labelLarge?.copyWith(
        fontSize: 14,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.1,
      ),
      labelMedium: base.labelMedium?.copyWith(
        fontSize: 12,
        fontWeight: FontWeight.w600,
        color: muted,
      ),
    );
  }

  static ThemeData _applyCommonComponents(
    ThemeData base,
    ColorScheme scheme,
    HudPalette palette, {
    required bool isDark,
  }) {
    final textTheme = _buildTextTheme(
      base.textTheme,
      scheme.onSurface,
      scheme.onSurfaceVariant,
    );
    final buttonShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(AppRadii.control),
    );

    return base.copyWith(
      textTheme: textTheme,
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(0, AppSpacing.controlHeight),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          shape: buttonShape,
          elevation: 0,
          textStyle: const TextStyle(
            fontSize: 14.5,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.1,
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(0, AppSpacing.controlHeight),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          shape: buttonShape,
          side: BorderSide(color: scheme.outlineVariant, width: 1.2),
          textStyle: const TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          textStyle: const TextStyle(
            fontSize: 13.5,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          visualDensity: VisualDensity.comfortable,
          padding: const WidgetStatePropertyAll(
            EdgeInsets.symmetric(horizontal: 10, vertical: 10),
          ),
          shape: WidgetStatePropertyAll(
            RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppRadii.control),
            ),
          ),
          side: WidgetStatePropertyAll(
            BorderSide(color: scheme.outlineVariant, width: 1.1),
          ),
          backgroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.selected)) {
              return isDark
                  ? palette.info.withValues(alpha: 0.22)
                  : scheme.primaryContainer;
            }
            return scheme.surface;
          }),
          foregroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.selected)) {
              return isDark ? palette.info : scheme.onPrimaryContainer;
            }
            return scheme.onSurfaceVariant;
          }),
          textStyle: const WidgetStatePropertyAll(
            TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
          ),
        ),
      ),
      chipTheme: base.chipTheme.copyWith(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadii.pill),
        ),
        side: BorderSide(color: scheme.outlineVariant),
        selectedColor: isDark
            ? palette.info.withValues(alpha: 0.22)
            : scheme.primaryContainer,
        labelStyle: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w600,
          color: scheme.onSurface,
        ),
      ),
      expansionTileTheme: ExpansionTileThemeData(
        shape: const Border(),
        collapsedShape: const Border(),
        tilePadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        iconColor: scheme.onSurfaceVariant,
        collapsedIconColor: scheme.onSurfaceVariant,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: isDark
            ? AppColors.darkSurfaceElevated
            : scheme.surfaceContainerLow,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 14,
          vertical: 12,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppRadii.control),
          borderSide: BorderSide(color: scheme.outlineVariant),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppRadii.control),
          borderSide: BorderSide(color: scheme.outlineVariant),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppRadii.control),
          borderSide: BorderSide(color: palette.info, width: 1.6),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: scheme.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadii.card),
        ),
        titleTextStyle: textTheme.titleLarge?.copyWith(fontSize: 18),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: isDark
            ? AppColors.darkSurfaceElevated
            : const Color(0xFF0F172A),
        contentTextStyle: const TextStyle(
          color: Colors.white,
          fontSize: 13.5,
          fontWeight: FontWeight.w600,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadii.control),
        ),
      ),
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: isDark ? AppColors.darkSurface : AppColors.lightSurface,
        indicatorColor: isDark
            ? palette.info.withValues(alpha: 0.20)
            : const Color(0xFFE0EAFF),
        indicatorShape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadii.control),
        ),
        selectedIconTheme: IconThemeData(color: palette.info, size: 22),
        unselectedIconTheme: IconThemeData(
          color: scheme.onSurfaceVariant,
          size: 21,
        ),
        selectedLabelTextStyle: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w800,
          color: palette.info,
        ),
        unselectedLabelTextStyle: TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w600,
          color: scheme.onSurfaceVariant,
        ),
      ),
      scrollbarTheme: ScrollbarThemeData(
        radius: const Radius.circular(999),
        thickness: const WidgetStatePropertyAll(6),
        thumbColor: WidgetStateProperty.resolveWith((states) {
          final alpha = states.contains(WidgetState.hovered) ? 0.55 : 0.28;
          return scheme.onSurfaceVariant.withValues(alpha: alpha);
        }),
      ),
      tooltipTheme: TooltipThemeData(
        waitDuration: const Duration(milliseconds: 420),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        textStyle: const TextStyle(
          color: Colors.white,
          fontSize: 12,
          fontWeight: FontWeight.w600,
        ),
        decoration: BoxDecoration(
          color: isDark ? AppColors.darkSurfaceElevated : const Color(0xFF0F172A),
          borderRadius: BorderRadius.circular(8),
        ),
      ),
    );
  }

  static ThemeData darkTheme() {
    final base = ThemeData.dark(useMaterial3: true);
    final scheme = ColorScheme.dark(
      primary: AppColors.cyan,
      secondary: AppColors.safeGreen,
      error: AppColors.dangerRed,
      surface: AppColors.darkSurface,
      onPrimary: HudPalette.dark.onInfo,
      onError: HudPalette.dark.onDanger,
      onSurface: const Color(0xFFF1F5F9),
      onSurfaceVariant: const Color(0xFF94A3B8),
      surfaceContainerLow: AppColors.darkSurface,
      surfaceContainerHigh: AppColors.darkSurfaceElevated,
      surfaceContainerHighest: AppColors.darkSurfaceElevated,
      outline: const Color(0xFF3B4F78),
      outlineVariant: AppColors.darkBorder,
      primaryContainer: const Color(0xFF102A4C),
      onPrimaryContainer: AppColors.cyan,
      secondaryContainer: const Color(0xFF0D332B),
      onSecondaryContainer: AppColors.safeGreen,
    );

    return _applyCommonComponents(
      base.copyWith(
        scaffoldBackgroundColor: AppColors.darkBg,
        colorScheme: scheme,
        cardTheme: CardThemeData(
          color: AppColors.darkSurface,
          elevation: 0,
          margin: EdgeInsets.zero,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadii.card),
            side: const BorderSide(color: AppColors.darkBorder, width: 1),
          ),
        ),
        appBarTheme: const AppBarTheme(
          backgroundColor: AppColors.darkBg,
          foregroundColor: Color(0xFFF1F5F9),
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          scrolledUnderElevation: 0,
          centerTitle: false,
          titleSpacing: AppSpacing.pageHorizontal,
          titleTextStyle: TextStyle(
            fontSize: 21,
            fontWeight: FontWeight.w800,
            letterSpacing: -0.25,
            color: Color(0xFFF1F5F9),
          ),
        ),
        navigationBarTheme: NavigationBarThemeData(
          height: 70,
          backgroundColor: AppColors.darkSurface,
          surfaceTintColor: Colors.transparent,
          indicatorColor: AppColors.cyan.withValues(alpha: 0.18),
          iconTheme: WidgetStateProperty.resolveWith((states) {
            final selected = states.contains(WidgetState.selected);
            return IconThemeData(
              color: selected ? AppColors.cyan : const Color(0xFFA1B1C7),
              size: 22,
            );
          }),
          labelTextStyle: WidgetStateProperty.resolveWith((states) {
            final selected = states.contains(WidgetState.selected);
            return TextStyle(
              fontSize: 11,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              color: selected ? AppColors.cyan : const Color(0xFFA1B1C7),
            );
          }),
        ),
        dividerColor: AppColors.darkBorder,
        switchTheme: SwitchThemeData(
          thumbColor: WidgetStateProperty.resolveWith(
            (s) => s.contains(WidgetState.selected)
                ? AppColors.darkBg
                : Colors.white70,
          ),
          trackColor: WidgetStateProperty.resolveWith(
            (s) => s.contains(WidgetState.selected)
                ? AppColors.cyan
                : AppColors.darkBorder,
          ),
        ),
        sliderTheme: const SliderThemeData(
          activeTrackColor: AppColors.cyan,
          thumbColor: AppColors.cyan,
          inactiveTrackColor: AppColors.darkBorder,
        ),
      ),
      scheme,
      HudPalette.dark,
      isDark: true,
    );
  }

  static ThemeData lightTheme() {
    final base = ThemeData.light(useMaterial3: true);
    final scheme = ColorScheme.light(
      primary: HudPalette.light.info,
      secondary: HudPalette.light.success,
      error: HudPalette.light.danger,
      surface: AppColors.lightSurface,
      onPrimary: HudPalette.light.onInfo,
      onError: HudPalette.light.onDanger,
      onSurface: const Color(0xFF0F172A),
      onSurfaceVariant: const Color(0xFF475569),
      surfaceContainerLowest: AppColors.lightSurface,
      surfaceContainerLow: const Color(0xFFF8FAFE),
      surfaceContainer: AppColors.lightBg,
      surfaceContainerHigh: const Color(0xFFEEF3FB),
      surfaceContainerHighest: AppColors.lightSurfaceElevated,
      outline: const Color(0xFF64748B),
      outlineVariant: AppColors.lightBorder,
      primaryContainer: const Color(0xFFE0EAFF),
      onPrimaryContainer: const Color(0xFF173B9C),
      secondaryContainer: const Color(0xFFD8F3E8),
      onSecondaryContainer: const Color(0xFF064E3B),
      errorContainer: const Color(0xFFFFE4EA),
      onErrorContainer: const Color(0xFF881337),
    );

    return _applyCommonComponents(
      base.copyWith(
        scaffoldBackgroundColor: AppColors.lightBg,
        colorScheme: scheme,
        cardTheme: CardThemeData(
          color: AppColors.lightSurface,
          elevation: 0,
          margin: EdgeInsets.zero,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadii.card),
            side: const BorderSide(color: AppColors.lightBorder, width: 1),
          ),
        ),
        appBarTheme: const AppBarTheme(
          backgroundColor: AppColors.lightBg,
          foregroundColor: Color(0xFF0F172A),
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          scrolledUnderElevation: 0,
          centerTitle: false,
          titleSpacing: AppSpacing.pageHorizontal,
          titleTextStyle: TextStyle(
            fontSize: 21,
            fontWeight: FontWeight.w800,
            letterSpacing: -0.25,
            color: Color(0xFF0F172A),
          ),
        ),
        navigationBarTheme: NavigationBarThemeData(
          height: 70,
          backgroundColor: AppColors.lightSurface,
          surfaceTintColor: Colors.transparent,
          indicatorColor: const Color(0xFFE0EAFF),
          iconTheme: WidgetStateProperty.resolveWith((states) {
            final selected = states.contains(WidgetState.selected);
            return IconThemeData(
              color: selected ? HudPalette.light.info : const Color(0xFF52637A),
              size: 22,
            );
          }),
          labelTextStyle: WidgetStateProperty.resolveWith((states) {
            final selected = states.contains(WidgetState.selected);
            return TextStyle(
              fontSize: 11,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              color: selected ? HudPalette.light.info : const Color(0xFF52637A),
            );
          }),
        ),
        dividerColor: AppColors.lightBorder,
        hintColor: const Color(0xFF52637A),
        switchTheme: SwitchThemeData(
          thumbColor: WidgetStateProperty.resolveWith(
            (s) => s.contains(WidgetState.selected)
                ? Colors.white
                : const Color(0xFFFFFFFF),
          ),
          trackColor: WidgetStateProperty.resolveWith(
            (s) => s.contains(WidgetState.selected)
                ? HudPalette.light.info
                : const Color(0xFFCBD5E1),
          ),
          trackOutlineColor: WidgetStateProperty.resolveWith(
            (s) => s.contains(WidgetState.selected)
                ? Colors.transparent
                : const Color(0xFFB8C5D6),
          ),
        ),
        sliderTheme: SliderThemeData(
          activeTrackColor: HudPalette.light.info,
          thumbColor: HudPalette.light.info,
          inactiveTrackColor: const Color(0xFFDCE6F7),
          overlayColor: HudPalette.light.info.withValues(alpha: 0.12),
        ),
      ),
      scheme,
      HudPalette.light,
      isDark: false,
    );
  }
}

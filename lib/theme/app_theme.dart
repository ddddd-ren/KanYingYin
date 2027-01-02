import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:kanyingyin/utils/constants.dart';

/// 看影音统一主题入口，集中维护品牌颜色和桌面控件外观。
abstract final class AppTheme {
  static const Color brandBlue = Color(0xFF9DCEFF);
  static const Color lightBrandBlue = Color(0xFF356DA5);
  static const Color darkBackground = Color(0xFF101216);
  static const Color darkSurface = Color(0xFF191D23);
  static const Color darkRaisedSurface = Color(0xFF222932);
  static const Color lightBackground = Color(0xFFF5F6F8);
  static const Color lightRaisedSurface = Color(0xFFFFFFFF);

  // 暖色调深色主题变体
  static const Color warmDarkBackground = Color(0xFF1A1816);
  static const Color warmDarkSurface = Color(0xFF232220);
  static const Color warmDarkRaisedSurface = Color(0xFF2C2A27);

  static ThemeData light({String? fontFamily, Color? seedColor}) {
    final usesBrandColor = seedColor == null || seedColor == brandBlue;
    final scheme = ColorScheme.fromSeed(
      seedColor: seedColor ?? brandBlue,
      brightness: Brightness.light,
    ).copyWith(
      primary: usesBrandColor ? lightBrandBlue : null,
      onPrimary: usesBrandColor ? Colors.white : null,
      surface: lightBackground,
      surfaceContainerLowest: lightRaisedSurface,
      surfaceContainerLow: lightRaisedSurface,
      surfaceContainer: const Color(0xFFE9EDF1),
      surfaceContainerHigh: const Color(0xFFE2E7EC),
      surfaceContainerHighest: const Color(0xFFD9E0E6),
    );
    return _build(
      colorScheme: scheme,
      fontFamily: fontFamily,
      scaffoldBackgroundColor: lightBackground,
    );
  }

  static ThemeData dark({String? fontFamily, Color? seedColor}) {
    final usesBrandColor = seedColor == null || seedColor == brandBlue;
    final scheme = ColorScheme.fromSeed(
      seedColor: seedColor ?? brandBlue,
      brightness: Brightness.dark,
    ).copyWith(
      primary: usesBrandColor ? brandBlue : null,
      onPrimary: usesBrandColor ? const Color(0xFF0D2840) : null,
      surface: darkSurface,
      surfaceContainerLowest: darkBackground,
      surfaceContainerLow: const Color(0xFF15191F),
      surfaceContainer: darkSurface,
      surfaceContainerHigh: darkRaisedSurface,
      surfaceContainerHighest: const Color(0xFF2D3642),
    );
    return _build(
      colorScheme: scheme,
      fontFamily: fontFamily,
      scaffoldBackgroundColor: darkBackground,
    );
  }

  static ThemeData withOledBackground(ThemeData theme) {
    const background = Color(0xFF000000);
    return theme.copyWith(
      scaffoldBackgroundColor: background,
      colorScheme: theme.colorScheme.copyWith(
        surfaceContainerLowest: background,
      ),
    );
  }

  static ThemeData _build({
    required ColorScheme colorScheme,
    required String? fontFamily,
    required Color scaffoldBackgroundColor,
  }) {
    final textTheme = _buildTextTheme(fontFamily);
    final menuColor = colorScheme.brightness == Brightness.dark
        ? colorScheme.surfaceContainerHigh
        : lightRaisedSurface;
    final line = colorScheme.outlineVariant.withValues(alpha: 0.48);
    final selection = colorScheme.primary.withValues(alpha: 0.16);
    const controlRadius = BorderRadius.all(Radius.circular(8));
    const menuShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.all(Radius.circular(12)),
    );
    final base = ThemeData(
      useMaterial3: true,
      fontFamily: fontFamily,
      brightness: colorScheme.brightness,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: scaffoldBackgroundColor,
      textTheme: textTheme,
      progressIndicatorTheme: progressIndicatorTheme2024,
      sliderTheme: sliderTheme2024,
      pageTransitionsTheme: pageTransitionsTheme2024,
    );
    return base.copyWith(
      appBarTheme: AppBarThemeData(
        backgroundColor: scaffoldBackgroundColor,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        shadowColor: Colors.transparent,
      ),
      cardTheme: CardThemeData(
        margin: EdgeInsets.zero,
        elevation: 0,
        color: colorScheme.surfaceContainerLow,
        clipBehavior: Clip.antiAlias,
        shape: menuShape,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: colorScheme.brightness == Brightness.dark
            ? colorScheme.surface
            : lightRaisedSurface,
        surfaceTintColor: Colors.transparent,
        shadowColor: colorScheme.shadow.withValues(alpha: 0.28),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
        ),
      ),
      dividerTheme: DividerThemeData(color: line, thickness: 1),
      popupMenuTheme: PopupMenuThemeData(
        color: menuColor,
        surfaceTintColor: Colors.transparent,
        shadowColor: Colors.black.withValues(alpha: 0.42),
        elevation: 8,
        menuPadding: const EdgeInsets.symmetric(vertical: 6),
        shape: menuShape.copyWith(side: BorderSide(color: line)),
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          final disabled = states.contains(WidgetState.disabled);
          return base.textTheme.bodyMedium?.copyWith(
            color: colorScheme.onSurface.withValues(alpha: disabled ? 0.42 : 1),
          );
        }),
      ),
      menuTheme: MenuThemeData(
        style: MenuStyle(
          backgroundColor: WidgetStatePropertyAll(menuColor),
          surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
          shape: const WidgetStatePropertyAll(menuShape),
          side: WidgetStatePropertyAll(BorderSide(color: line)),
          padding: const WidgetStatePropertyAll(EdgeInsets.all(6)),
        ),
      ),
      menuButtonTheme: MenuButtonThemeData(
        style: ButtonStyle(
          shape: const WidgetStatePropertyAll(
            RoundedRectangleBorder(borderRadius: controlRadius),
          ),
          overlayColor: WidgetStatePropertyAll(selection),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: colorScheme.surfaceContainer,
        hoverColor: colorScheme.onSurface.withValues(alpha: 0.04),
        border: const OutlineInputBorder(
          borderRadius: controlRadius,
          borderSide: BorderSide.none,
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: controlRadius,
          borderSide: BorderSide(color: colorScheme.primary, width: 2),
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: colorScheme.surfaceContainerLow,
        elevation: 0,
        indicatorColor: selection,
        indicatorShape: const RoundedRectangleBorder(
          borderRadius: controlRadius,
        ),
      ),
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: colorScheme.surfaceContainerLow,
        elevation: 0,
        indicatorColor: selection,
        selectedIconTheme: IconThemeData(color: colorScheme.primary),
        indicatorShape: const RoundedRectangleBorder(
          borderRadius: controlRadius,
        ),
      ),
      tooltipTheme: TooltipThemeData(
        waitDuration: const Duration(milliseconds: 420),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: colorScheme.inverseSurface,
          borderRadius: controlRadius,
        ),
        textStyle: base.textTheme.bodySmall?.copyWith(
          color: colorScheme.onInverseSurface,
        ),
      ),
    );
  }

  /// 构建优化的文本主题，提升行高和层级清晰度
  static TextTheme _buildTextTheme(String? fontFamily) {
    return TextTheme(
      displayLarge: TextStyle(
        fontFamily: fontFamily,
        fontSize: 57,
        fontWeight: FontWeight.w400,
        height: 1.2,
        letterSpacing: -0.25,
      ),
      displayMedium: TextStyle(
        fontFamily: fontFamily,
        fontSize: 45,
        fontWeight: FontWeight.w400,
        height: 1.2,
      ),
      displaySmall: TextStyle(
        fontFamily: fontFamily,
        fontSize: 36,
        fontWeight: FontWeight.w400,
        height: 1.2,
      ),
      headlineLarge: TextStyle(
        fontFamily: fontFamily,
        fontSize: 32,
        fontWeight: FontWeight.w600,
        height: 1.3,
      ),
      headlineMedium: TextStyle(
        fontFamily: fontFamily,
        fontSize: 28,
        fontWeight: FontWeight.w600,
        height: 1.3,
      ),
      headlineSmall: TextStyle(
        fontFamily: fontFamily,
        fontSize: 24,
        fontWeight: FontWeight.w600,
        height: 1.3,
      ),
      titleLarge: TextStyle(
        fontFamily: fontFamily,
        fontSize: 22,
        fontWeight: FontWeight.w500,
        height: 1.4,
      ),
      titleMedium: TextStyle(
        fontFamily: fontFamily,
        fontSize: 16,
        fontWeight: FontWeight.w500,
        height: 1.5,
        letterSpacing: 0.15,
      ),
      titleSmall: TextStyle(
        fontFamily: fontFamily,
        fontSize: 14,
        fontWeight: FontWeight.w500,
        height: 1.5,
        letterSpacing: 0.1,
      ),
      bodyLarge: TextStyle(
        fontFamily: fontFamily,
        fontSize: 16,
        fontWeight: FontWeight.w400,
        height: 1.6,
        letterSpacing: 0.5,
      ),
      bodyMedium: TextStyle(
        fontFamily: fontFamily,
        fontSize: 14,
        fontWeight: FontWeight.w400,
        height: 1.6,
        letterSpacing: 0.25,
      ),
      bodySmall: TextStyle(
        fontFamily: fontFamily,
        fontSize: 12,
        fontWeight: FontWeight.w400,
        height: 1.5,
        letterSpacing: 0.4,
      ),
      labelLarge: TextStyle(
        fontFamily: fontFamily,
        fontSize: 14,
        fontWeight: FontWeight.w500,
        height: 1.4,
        letterSpacing: 0.1,
      ),
      labelMedium: TextStyle(
        fontFamily: fontFamily,
        fontSize: 12,
        fontWeight: FontWeight.w500,
        height: 1.4,
        letterSpacing: 0.5,
      ),
      labelSmall: TextStyle(
        fontFamily: fontFamily,
        fontSize: 11,
        fontWeight: FontWeight.w500,
        height: 1.4,
        letterSpacing: 0.5,
      ),
    );
  }
}

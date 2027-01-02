import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:kanyingyin/theme/app_theme.dart';

/// 播放区始终叠在视频上，控件对比度不随应用的明暗模式反转。
abstract final class PlayerControlStyle {
  static const topShade = BoxDecoration(
    gradient: LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [Color(0xCF030912), Color(0x90030912), Color(0x00030912)],
      stops: [0, 0.55, 1],
    ),
  );
  static const bottomShade = BoxDecoration(
    gradient: LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [Color(0x00030912), Color(0x88030912), Color(0xE6030912)],
      stops: [0, 0.42, 1],
    ),
  );
  static const toast = Color(0xD216202B);
  static const shadow = [
    Shadow(color: Colors.black87, blurRadius: 4, offset: Offset(0, 1)),
  ];
  static const label = TextStyle(
    color: Colors.white,
    fontWeight: FontWeight.w500,
    shadows: shadow,
  );
  static const detail = Color(0xFFD0D9E5);
  static const _selected = Color(0xFF285B84);
  static const _shape = RoundedRectangleBorder(
    borderRadius: BorderRadius.all(Radius.circular(8)),
  );
  static const trackMenu = MenuStyle(
    backgroundColor: WidgetStatePropertyAll(AppTheme.darkRaisedSurface),
    surfaceTintColor: WidgetStatePropertyAll(Colors.transparent),
    padding: WidgetStatePropertyAll(EdgeInsets.all(4)),
    shape: WidgetStatePropertyAll(
      RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(12))),
    ),
  );

  static ButtonStyle trigger(bool open) => ButtonStyle(
        foregroundColor: const WidgetStatePropertyAll(Colors.white),
        backgroundColor: WidgetStatePropertyAll(
          open ? _selected : Colors.transparent,
        ),
        overlayColor: const WidgetStatePropertyAll(Colors.white12),
        shape: const WidgetStatePropertyAll(_shape),
      );

  static ButtonStyle choice(BuildContext context, bool selected,
      {bool onVideo = false}) {
    final primary = Theme.of(context).colorScheme.primary;
    return ButtonStyle(
      foregroundColor: onVideo
          ? WidgetStateProperty.resolveWith((states) =>
              states.contains(WidgetState.disabled)
                  ? Colors.white54
                  : Colors.white)
          : null,
      backgroundColor: selected
          ? WidgetStatePropertyAll(
              onVideo ? _selected : primary.withValues(alpha: 0.13))
          : null,
      overlayColor:
          onVideo ? const WidgetStatePropertyAll(Colors.white12) : null,
      shape: const WidgetStatePropertyAll(_shape),
    );
  }

  static Widget check(BuildContext context, bool selected,
      {bool onVideo = false}) {
    return SizedBox(
      width: 18,
      child: selected
          ? Icon(
              Icons.check_rounded,
              size: 18,
              color: onVideo
                  ? Colors.white
                  : Theme.of(context).colorScheme.primary,
              semanticLabel: '已选中',
            )
          : null,
    );
  }

  static MenuItemButton menuChoice(
    BuildContext context, {
    required bool selected,
    required VoidCallback onPressed,
    required Widget child,
  }) =>
      MenuItemButton(
        onPressed: onPressed,
        style: choice(context, selected),
        trailingIcon: check(context, selected),
        child: child,
      );

  static Color progress(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    if (colors.primary == AppTheme.lightBrandBlue ||
        colors.primary == AppTheme.brandBlue) {
      return const Color(0xFF74CBFF);
    }
    return colors.brightness == Brightness.dark
        ? colors.primary
        : Color.lerp(colors.primary, Colors.white, 0.45)!;
  }
}

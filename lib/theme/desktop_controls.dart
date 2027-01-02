import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:kanyingyin/platform/app_platform_io.dart';
import 'package:kanyingyin/utils/constants.dart';

/// 仅应用在片库与设置，避免全局按钮尺寸影响视频控制栏。
abstract final class DesktopControls {
  static const radius = BorderRadius.all(Radius.circular(8));

  static double pageMargin(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    return width >= 960 ? 24 : (width >= 640 ? 16 : 12);
  }

  static bool _largeTarget(BuildContext context) {
    final platform = detectAppPlatform();
    return platform.isAndroid ||
        platform.touchscreen ||
        MediaQuery.accessibleNavigationOf(context);
  }

  static double extent(BuildContext context) => _largeTarget(context) ? 48 : 40;

  static ButtonStyle iconStyle(BuildContext context, {bool active = false}) {
    final size = Size.square(extent(context));
    return buttonStyle(context, active: active).copyWith(
      minimumSize: WidgetStatePropertyAll(size),
      fixedSize: WidgetStatePropertyAll(size),
      padding: const WidgetStatePropertyAll(EdgeInsets.zero),
    );
  }

  static ButtonStyle posterMenuStyle(BuildContext context) {
    final size = Size.square(_largeTarget(context) ? 48 : 32);
    return IconButton.styleFrom(
      minimumSize: size,
      maximumSize: size,
      padding: EdgeInsets.zero,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
  }

  static ButtonStyle buttonStyle(
    BuildContext context, {
    bool primary = false,
    bool active = false,
    double? height,
  }) {
    final colors = Theme.of(context).colorScheme;
    final size = extent(context);
    final minHeight = height != null && height > size ? height : size;
    return ButtonStyle(
      minimumSize: WidgetStatePropertyAll(Size(size, minHeight)),
      padding: WidgetStatePropertyAll(
        EdgeInsets.symmetric(horizontal: primary ? 16 : 12, vertical: 6),
      ),
      textStyle: WidgetStatePropertyAll(Theme.of(context).textTheme.labelLarge),
      iconSize: const WidgetStatePropertyAll(20),
      visualDensity: VisualDensity.standard,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      shape: const WidgetStatePropertyAll(
        RoundedRectangleBorder(borderRadius: radius),
      ),
      elevation: const WidgetStatePropertyAll(0),
      animationDuration: AppMotion.duration(context, AppMotion.press),
      splashFactory: NoSplash.splashFactory,
      overlayColor: const WidgetStatePropertyAll(Colors.transparent),
      side: WidgetStateProperty.resolveWith((states) {
        final focus = states.contains(WidgetState.focused) &&
            !states.contains(WidgetState.disabled);
        return BorderSide(
          color: !focus
              ? Colors.transparent
              : primary
                  ? colors.onPrimary
                  : colors.primary,
          width: 2,
        );
      }),
      foregroundColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.disabled)) {
          return colors.onSurface.withValues(alpha: 0.4);
        }
        if (primary) return colors.onPrimary;
        if (active || states.contains(WidgetState.selected)) {
          return colors.primary;
        }
        return colors.onSurface;
      }),
      backgroundColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.disabled)) {
          return primary
              ? colors.onSurface.withValues(alpha: 0.09)
              : Colors.transparent;
        }
        final pressed = states.contains(WidgetState.pressed);
        final hovered = states.contains(WidgetState.hovered);
        if (primary) {
          return Color.alphaBlend(
            pressed
                ? Colors.black.withValues(alpha: 0.14)
                : Colors.white.withValues(alpha: hovered ? 0.09 : 0),
            colors.primary,
          );
        }
        if (active || states.contains(WidgetState.selected)) {
          return colors.primary.withValues(
            alpha: pressed ? 0.26 : (hovered ? 0.21 : 0.16),
          );
        }
        return colors.onSurface.withValues(
          alpha: pressed ? 0.14 : (hovered ? 0.08 : 0),
        );
      }),
    );
  }
}

class DesktopIconButton extends StatelessWidget {
  const DesktopIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.active = false,
    this.focusNode,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final bool active;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) => IconButton(
        tooltip: tooltip,
        focusNode: focusNode,
        onPressed: onPressed,
        style: DesktopControls.iconStyle(context, active: active),
        icon: Icon(icon),
      );
}

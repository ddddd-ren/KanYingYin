import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:kanyingyin/utils/constants.dart';

/// 设置中心统一动效时序。
abstract final class SettingsMotion {
  static const Duration hoverDuration = AppMotion.hover;
  static const Duration pressDuration = AppMotion.press;
  static const Duration pageDuration = AppMotion.dialog;
  static const Duration contentDuration = AppMotion.dialog;
  static const Duration stateDuration = AppMotion.change;
  static const Duration reducedDuration = AppMotion.press;

  static const Curve hoverCurve = AppMotion.curve;
  static const Curve pageCurve = AppMotion.curve;

  static Duration duration(BuildContext context, Duration normal) {
    return AppMotion.duration(context, normal);
  }

  static bool isReduced(BuildContext context) {
    return MediaQuery.disableAnimationsOf(context);
  }

  static Widget pageTransition(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (isReduced(context)) return child;
    return FadeTransition(
      opacity: animation.drive(CurveTween(curve: pageCurve)),
      child: child,
    );
  }
}

import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:kanyingyin/utils/constants.dart';

abstract final class LogMotion {
  static const expandDuration = AppMotion.change;
  static const stateDuration = AppMotion.menu;
  static const reducedDuration = AppMotion.press;
  static const curve = AppMotion.curve;

  static Duration duration(BuildContext context, Duration normal) =>
      AppMotion.duration(context, normal);
}

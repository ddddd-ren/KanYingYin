import 'dart:io';

import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/theme/app_theme.dart';

void main() {
  test('默认深色主题使用石墨灰底色、冰蓝主色与不透明菜单', () {
    final theme = AppTheme.dark(fontFamily: 'MiSans');

    expect(theme.scaffoldBackgroundColor, const Color(0xFF101216));
    expect(theme.colorScheme.primary, const Color(0xFF9DCEFF));
    expect(theme.colorScheme.surface, const Color(0xFF191D23));
    expect(theme.popupMenuTheme.color, const Color(0xFF222932));
    expect(theme.textTheme.bodyMedium?.fontFamily, 'MiSans');
  });

  test('默认浅色主题保留品牌色并使用中性内容表面', () {
    final theme = AppTheme.light(fontFamily: 'MiSans');

    expect(theme.scaffoldBackgroundColor, const Color(0xFFF5F6F8));
    expect(theme.colorScheme.primary, const Color(0xFF356DA5));
    expect(theme.colorScheme.surface, const Color(0xFFF5F6F8));
    expect(theme.popupMenuTheme.color, Colors.white);
  });

  test('品牌主题统一卡片和对话框圆角', () {
    final theme = AppTheme.dark(fontFamily: 'MiSans');
    final cardShape = theme.cardTheme.shape! as RoundedRectangleBorder;
    final dialogShape = theme.dialogTheme.shape! as RoundedRectangleBorder;

    expect(cardShape.borderRadius, BorderRadius.circular(12));
    expect(dialogShape.borderRadius, BorderRadius.circular(16));
  });

  test('主题工厂不再暴露动态配色入口', () {
    final source = File('lib/theme/app_theme.dart').readAsStringSync();
    expect(source, isNot(contains('fromColorScheme')));
  });

  test('OLED 增强只把最底层背景改为纯黑', () {
    final base = AppTheme.dark(fontFamily: 'MiSans');
    final theme = AppTheme.withOledBackground(base);

    expect(theme.scaffoldBackgroundColor, Colors.black);
    expect(theme.colorScheme.surfaceContainerLowest, Colors.black);
    expect(theme.colorScheme.surface, AppTheme.darkSurface);
    expect(theme.colorScheme.primary, AppTheme.brandBlue);
  });

  test('外观设置复用统一主题工厂', () {
    final source =
        File('lib/pages/settings/theme_settings_page.dart').readAsStringSync();

    expect(source, contains('AppTheme.light('));
    expect(source, contains('AppTheme.dark('));
    expect(source, contains('AppTheme.withOledBackground('));
    expect(source, isNot(contains('Utils.oledDarkTheme(')));
    expect(source, isNot(contains('Color(0xFF00D4AA)')));
  });
}

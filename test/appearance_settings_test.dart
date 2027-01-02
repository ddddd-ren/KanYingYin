import 'dart:async';

import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/features/settings/application/typed_settings.dart';
import 'package:kanyingyin/features/settings/presentation/settings_presentation.dart';
import 'package:kanyingyin/pages/settings/theme_settings_page.dart';
import 'package:kanyingyin/platform/app_platform.dart';
import 'package:kanyingyin/platform/app_platform_io.dart';
import 'package:kanyingyin/providers/theme_provider.dart';
import 'package:kanyingyin/theme/app_theme.dart';
import 'package:provider/provider.dart';

class _Preferences extends Fake implements TypedSettings {
  final values = <String, Object?>{};
  Completer<void>? pending;
  int writes = 0;

  @override
  Object? get(String key, {Object? defaultValue}) =>
      values[key] ?? defaultValue;

  @override
  T getTyped<T>(String key, {required T defaultValue}) =>
      values[key] is T ? values[key] as T : defaultValue;

  @override
  Future<void> put<T>(String key, T value) async {
    writes++;
    if (pending != null) await pending!.future;
    values[key] = value;
  }
}

void main() {
  late _Preferences prefs;
  late ThemeProvider theme;

  setUp(() {
    prefs = _Preferences();
    theme = ThemeProvider();
    installAppPlatformCapabilities(AppPlatformCapabilities.windows);
  });

  tearDown(() {
    theme.dispose();
    installAppPlatformCapabilities(AppPlatformCapabilities.windows);
  });

  Future<void> showPage(WidgetTester tester, {double scale = 1}) async {
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: theme,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: Builder(builder: (context) {
            return MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: TextScaler.linear(scale),
                disableAnimations: true,
              ),
              child: ThemeSettingsPage(settings: prefs),
            );
          }),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder selectedMode(String name) => find.descendant(
        of: find.byKey(ValueKey('theme-mode-$name')),
        matching: find.byIcon(Icons.check_rounded),
      );

  testWidgets('设置转场只改变透明度，开启减少动效后直接显示', (tester) async {
    const child = Text('设置页');
    for (final reduced in [false, true]) {
      await tester.pumpWidget(MediaQuery(
        data: MediaQueryData(disableAnimations: reduced),
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: Builder(
              builder: (context) => SettingsMotion.pageTransition(
                    context,
                    const AlwaysStoppedAnimation(0.5),
                    const AlwaysStoppedAnimation(0.0),
                    child,
                  )),
        ),
      ));
      expect(find.byType(SlideTransition), findsNothing);
      expect(
          find.byType(FadeTransition), reduced ? findsNothing : findsOneWidget);
      expect(find.text('设置页'), findsOneWidget);
    }
  });

  testWidgets('三种模式仅在保存成功后切换，重复点击不重复写入，失败可重试', (tester) async {
    installAppPlatformCapabilities(AppPlatformCapabilities.android);
    await showPage(tester);
    expect(selectedMode('system'), findsOneWidget);
    expect(find.text('使用系统标题栏'), findsNothing);
    prefs.pending = Completer<void>();
    await tester.tap(find.text('深色'));
    await tester.pump();
    await tester.tap(find.text('浅色'));
    expect(prefs.writes, 1);
    expect(selectedMode('system'), findsOneWidget);
    prefs.pending!.completeError(StateError('模拟设置写入失败'));
    await tester.pumpAndSettle();
    expect(theme.themeMode, ThemeMode.system);
    expect(selectedMode('system'), findsOneWidget);
    expect(find.textContaining('外观设置保存失败'), findsOneWidget);
    prefs.pending = null;
    await tester.tap(find.text('深色'));
    await tester.pumpAndSettle();
    expect(theme.themeMode, ThemeMode.dark);
    expect(selectedMode('dark'), findsOneWidget);
    expect(prefs.values[SettingBoxKey.themeMode], 'dark');
    expect(tester.takeException(), isNull);
  });

  testWidgets('外观页保留旧版青色与 OLED，并允许从完整列表选择配色', (tester) async {
    prefs.values[SettingBoxKey.themeColor] = 'ff00d4aa';
    prefs.values[SettingBoxKey.oledEnhance] = true;
    await showPage(tester);
    expect(find.text('使用系统标题栏'), findsOneWidget);
    expect(find.byTooltip('青色'), findsOneWidget);
    expect(prefs.writes, 0);
    await tester.tap(find.text('使用系统字体'));
    await tester.pumpAndSettle();
    expect(theme.currentFontFamily, isNull);
    expect(theme.dark.scaffoldBackgroundColor, Colors.black);
    expect(prefs.values[SettingBoxKey.themeColor], 'ff00d4aa');
    await tester.tap(find.byTooltip('全部配色方案'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('绿色'));
    await tester.pumpAndSettle();
    expect(prefs.values[SettingBoxKey.themeColor],
        Colors.green.toARGB32().toRadixString(16));
    expect(theme.dark.scaffoldBackgroundColor, Colors.black);
    await tester.tap(find.byTooltip('冰蓝（默认）'));
    await tester.pumpAndSettle();
    expect(prefs.values[SettingBoxKey.themeColor], 'default');
    expect(theme.dark.colorScheme.primary, AppTheme.brandBlue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄窗和大字下三种主题与开关均可操作', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await showPage(tester, scale: 2);
    for (final name in ['跟随系统', '浅色', '深色']) {
      expect(find.text(name).hitTestable(), findsOneWidget);
    }
    await tester.scrollUntilVisible(find.text('OLED 优化').hitTestable(), 200);
    await tester.pumpAndSettle();
    await tester.tap(find.text('OLED 优化'));
    await tester.pumpAndSettle();
    expect(prefs.values[SettingBoxKey.oledEnhance], isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('设置行按下不位移，键盘焦点有独立描边，减少动效不超过 80 毫秒', (tester) async {
    var toggled = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: KSettingsSwitchTile(
            title: const Text('选项'),
            value: true,
            onChanged: (_) => toggled++,
          ),
        ),
      ),
    ));
    final title = find.text('选项');
    final before = tester.getRect(title);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    final tile = tester.widget<AnimatedContainer>(find
        .ancestor(
          of: title,
          matching: find.byType(AnimatedContainer),
        )
        .first);
    final decoration = tile.foregroundDecoration as BoxDecoration;
    final border = decoration.border! as Border;
    expect(border.top.width, 2);
    expect(border.top.color, isNot(Colors.transparent));
    expect(tile.duration, lessThanOrEqualTo(const Duration(milliseconds: 80)));
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    expect(toggled, 1);
    final gesture = await tester.startGesture(before.center);
    await tester.pump(const Duration(milliseconds: 150));
    expect(tester.getRect(title), before);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(toggled, 2);
    expect(tester.takeException(), isNull);
  });
}

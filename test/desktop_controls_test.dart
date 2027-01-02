import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/features/library/presentation/immersive_media_card.dart';
import 'package:kanyingyin/platform/app_platform.dart';
import 'package:kanyingyin/platform/app_platform_io.dart';
import 'package:kanyingyin/theme/app_theme.dart';
import 'package:kanyingyin/theme/desktop_controls.dart';
import 'package:kanyingyin/utils/constants.dart';
import 'package:kanyingyin/widgets/poster_cover.dart';

void main() {
  setUp(() {
    final original = detectAppPlatform();
    installAppPlatformCapabilities(AppPlatformCapabilities.windows);
    addTearDown(() => installAppPlatformCapabilities(original));
  });

  testWidgets('桌面图标按钮区分悬停、按下、选中、键盘焦点和禁用', (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.dark(),
      home: Scaffold(
        body: DesktopIconButton(
          icon: Icons.refresh,
          tooltip: '刷新',
          onPressed: () {},
        ),
      ),
    ));
    final finder = find.byType(IconButton);
    expect(tester.getSize(finder), const Size.square(40));
    final style = tester.widget<IconButton>(finder).style!;
    final background = style.backgroundColor!;
    expect(background.resolve({})!.a, 0);
    final hovered = background.resolve({WidgetState.hovered})!;
    final pressed = background.resolve({WidgetState.pressed})!;
    final selected = background.resolve({WidgetState.selected})!;
    expect(hovered.a, greaterThan(0));
    expect(pressed.a, greaterThan(hovered.a));
    expect(selected, isNot(hovered));
    expect(background.resolve({WidgetState.selected, WidgetState.hovered}),
        isNot(selected));
    expect(
        background.resolve({WidgetState.disabled, WidgetState.pressed})!.a, 0);
    expect(style.side!.resolve({WidgetState.focused})!.width, 2);
    expect(
        style.side!.resolve({WidgetState.focused})!.color, AppTheme.brandBlue);
    expect(style.side!.resolve({WidgetState.selected})!.color.a, 0);
    expect(
        style.side!
            .resolve({WidgetState.disabled, WidgetState.focused})!
            .color
            .a,
        0);
    expect(style.animationDuration, AppMotion.press);
  });

  testWidgets('触控与辅助导航扩大点击区，减少动效时菜单即时打开', (tester) async {
    for (final mobile in [false, true]) {
      installAppPlatformCapabilities(mobile
          ? AppPlatformCapabilities.android
          : AppPlatformCapabilities.windows);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: MediaQuery(
            data: MediaQueryData(
              accessibleNavigation: !mobile,
              disableAnimations: true,
            ),
            child: Builder(builder: (context) {
              expect(AppMotion.duration(context, AppMotion.dialog),
                  const Duration(milliseconds: 80));
              expect(
                  AppMotion.menuAnimation(context), AnimationStyle.noAnimation);
              expect(
                  DesktopControls.posterMenuStyle(context)
                      .minimumSize!
                      .resolve({}),
                  const Size.square(48));
              return DesktopIconButton(
                icon: Icons.close,
                tooltip: '关闭',
                onPressed: () {},
              );
            }),
          ),
        ),
      ));
      expect(tester.getSize(find.byType(IconButton)), const Size.square(48));
    }
  });

  testWidgets('海报墙始终保留 12 像素边距，工具栏继续随窗口宽度调整', (tester) async {
    for (final (width, expected) in [
      (639.0, 12.0),
      (640.0, 16.0),
      (959.0, 16.0),
      (960.0, 24.0),
    ]) {
      for (final scale in [1.0, 1.25, 1.5, 2.0]) {
        await tester.pumpWidget(MediaQuery(
          data: MediaQueryData(
            size: Size(width, 600),
            textScaler: TextScaler.linear(scale),
          ),
          child: Builder(builder: (context) {
            expect(DesktopControls.pageMargin(context), expected);
            expect(posterGridInsets, const EdgeInsets.all(12));
            expect(posterGridExtent, 300);
            expect(categoryPosterGridExtent, 280);
            return const SizedBox.shrink();
          }),
        ));
      }
    }
  });

  testWidgets('减少动效时悬停和键盘聚焦不移动海报，无图标题常驻且进度可朗读', (tester) async {
    var plays = 0;
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.dark(),
      home: Scaffold(
          body: MediaQuery(
        data: const MediaQueryData(
          textScaler: TextScaler.linear(2),
          disableAnimations: true,
        ),
        child: Center(
            child: SizedBox(
          width: 200,
          height: 300,
          child: ImmersiveMediaCard(
            title: '潮汐以北' * 10,
            subtitle: '第 1 季',
            watchProgress: 0.43,
            cover: const PosterCover.placeholder(),
            overlayMode: ImmersiveMediaCardOverlayMode.hover,
            trailing: DesktopIconButton(
              icon: Icons.more_vert,
              tooltip: '媒体操作',
              onPressed: () {},
            ),
            onTap: () => plays++,
          ),
        )),
      )),
    ));
    final poster = find.byKey(const ValueKey('poster-cover-placeholder'));
    final overlay = find.byKey(const ValueKey('poster-overlay'));
    final menu = find.byTooltip('媒体操作').hitTestable();
    expect(menu, findsOneWidget);
    expect(find.byKey(const ValueKey('poster-fallback-title')), findsOneWidget);
    expect(tester.widget<AnimatedOpacity>(overlay).opacity, 0);
    expect(tester.widget<AnimatedOpacity>(overlay).duration, AppMotion.press);
    final rect = tester.getRect(poster);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(rect.center);
    await tester.pumpAndSettle();
    expect(tester.widget<AnimatedOpacity>(overlay).opacity, 1);
    expect(tester.getRect(poster), rect);
    // 长标题无需给进度文案让位，底部进度条继续提供朗读值。
    final progress = tester.getSemantics(find.byType(LinearProgressIndicator));
    expect(progress.value, '43');
    expect(find.textContaining('已看 43%'), findsNothing);
    await mouse.moveTo(Offset.zero);
    await tester.pumpAndSettle();
    expect(menu, findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    expect(tester.widget<AnimatedOpacity>(overlay).opacity, 1);
    expect(menu, findsOneWidget);
    expect(tester.getRect(poster), rect);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(plays, 1);
    expect(tester.takeException(), isNull);
  });

  test('明暗主按钮的文字对比度达标，保留非默认的主题颜色', () {
    for (final theme in [AppTheme.dark(), AppTheme.light()]) {
      final colors = theme.colorScheme;
      final values = [
        colors.primary.computeLuminance(),
        colors.onPrimary.computeLuminance(),
      ]..sort();
      expect((values.last + 0.05) / (values.first + 0.05),
          greaterThanOrEqualTo(4.5));
      final custom = theme.brightness == Brightness.dark
          ? AppTheme.dark(seedColor: Colors.purple)
          : AppTheme.light(seedColor: Colors.purple);
      expect(custom.colorScheme.primary, isNot(colors.primary));
    }
  });
}

import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/features/settings/presentation/settings_presentation.dart';
import 'package:kanyingyin/platform/app_platform.dart';
import 'package:kanyingyin/platform/app_platform_io.dart';

void main() {
  testWidgets('统一设置导航项在 TV 下使用单一高对比焦点表面', (tester) async {
    installAppPlatformCapabilities(
      AppPlatformCapabilities.android.copyWith(television: true),
    );
    addTearDown(
      () => installAppPlatformCapabilities(AppPlatformCapabilities.windows),
    );
    var activated = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: KSettingsNavigationTile(
          title: const Text('测试 TMDB 连接'),
          onPressed: () => activated++,
        ),
      ),
    ));

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();

    expect(
      find.byKey(const ValueKey<String>('tv-settings-focused-surface')),
      findsOneWidget,
    );
    expect(find.text('当前选中 · 按确认执行'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    expect(activated, 1);
  });

  testWidgets('设置导航项转发点击并尊重禁用状态', (tester) async {
    var enabledPressed = 0;
    var disabledPressed = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: KSettingsList(
            sections: [
              KSettingsSection(
                title: const Text('导航'),
                tiles: [
                  KSettingsNavigationTile(
                    title: const Text('可用入口'),
                    onPressed: () => enabledPressed += 1,
                  ),
                  KSettingsNavigationTile(
                    title: const Text('禁用入口'),
                    enabled: false,
                    onPressed: () => disabledPressed += 1,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );

    await tester.tap(find.text('可用入口'));
    await tester.tap(find.text('禁用入口'));

    expect(enabledPressed, 1);
    expect(disabledPressed, 0);
  });

  testWidgets('设置开关和单选项保持强类型回调', (tester) async {
    bool? toggled;
    String? selected;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: KSettingsList(
            sections: [
              KSettingsSection(
                tiles: [
                  KSettingsSwitchTile(
                    title: const Text('硬件解码'),
                    value: false,
                    onChanged: (value) => toggled = value,
                  ),
                  KSettingsRadioTile<String>(
                    title: const Text('自动'),
                    value: 'auto',
                    groupValue: 'gpu',
                    onChanged: (value) => selected = value,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );

    await tester.tap(find.text('硬件解码'));
    await tester.tap(find.text('自动'));

    expect(toggled, isTrue);
    expect(selected, 'auto');
  });

  testWidgets('迁移适配器保持旧页面回调签名但使用新视觉', (tester) async {
    var navigated = false;
    bool? toggled;
    String? selected;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: KSettingsList(
            sections: [
              KSettingsSection(
                tiles: [
                  KSettingsTile<void>.navigation(
                    title: const Text('导航适配'),
                    onPressed: (_) => navigated = true,
                  ),
                  KSettingsTile<bool>.switchTile(
                    title: const Text('开关适配'),
                    initialValue: false,
                    onToggle: (value) => toggled = value,
                  ),
                  KSettingsTile<String>.radioTile(
                    title: const Text('单选适配'),
                    radioValue: 'gpu',
                    groupValue: 'auto',
                    onChanged: (value) => selected = value,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );

    await tester.tap(find.text('导航适配'));
    await tester.tap(find.text('开关适配'));
    await tester.tap(find.text('单选适配'));

    expect(navigated, isTrue);
    expect(toggled, isTrue);
    expect(selected, 'gpu');
  });

  testWidgets('迁移适配器允许禁用的单选项没有回调', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: KSettingsList(
            sections: [
              KSettingsSection(
                tiles: [
                  KSettingsTile<String>.radioTile(
                    title: const Text('不可用单选'),
                    radioValue: 'quality',
                    groupValue: 'off',
                    onChanged: null,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    expect(find.text('不可用单选'), findsOneWidget);
  });

  testWidgets('减少动画时使用不超过八十毫秒的动效', (tester) async {
    late Duration resolved;

    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: Builder(
            builder: (context) {
              resolved = SettingsMotion.duration(
                context,
                SettingsMotion.hoverDuration,
              );
              return const SizedBox();
            },
          ),
        ),
      ),
    );

    expect(resolved, lessThanOrEqualTo(const Duration(milliseconds: 80)));
  });

  testWidgets('设置项提供按钮和开关语义', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: KSettingsList(
            sections: [
              KSettingsSection(
                tiles: [
                  KSettingsNavigationTile(
                    title: const Text('进入播放设置'),
                    onPressed: () {},
                  ),
                  KSettingsSwitchTile(
                    title: const Text('后台播放'),
                    value: true,
                    onChanged: (_) {},
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );

    expect(
      tester.getSemantics(find.text('进入播放设置')),
      matchesSemantics(
        isButton: true,
        hasEnabledState: true,
        isEnabled: true,
        isFocusable: true,
        hasTapAction: true,
        hasFocusAction: true,
      ),
    );
    expect(
      tester.getSemantics(find.text('后台播放')),
      matchesSemantics(
        isEnabled: true,
        hasEnabledState: true,
        isFocusable: true,
        hasToggledState: true,
        isToggled: true,
        hasTapAction: true,
        hasFocusAction: true,
      ),
    );
  });

  testWidgets('统一设置框架为表单提供档案馆内容表面', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: KSettingsScaffold(
          title: '表单设置',
          body: SizedBox.expand(),
        ),
      ),
    );

    final surface = tester.widget<Material>(
      find.byKey(const ValueKey<String>('settings-page-surface')),
    );
    final shape = surface.shape as RoundedRectangleBorder;
    expect(shape.borderRadius, BorderRadius.circular(14));
    expect(shape.side, isNot(BorderSide.none));
    expect(surface.color, isNotNull);
  });
}

import 'dart:async';

import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_modular/flutter_modular.dart' show Modular;
import 'package:kanyingyin/app_widget.dart' show parseStoredThemeColor;
import 'package:kanyingyin/bean/dialog/dialog_helper.dart';
import 'package:kanyingyin/bean/settings/color_type.dart';
import 'package:kanyingyin/features/settings/application/typed_settings.dart';
import 'package:kanyingyin/features/settings/presentation/settings_presentation.dart';
import 'package:kanyingyin/features/settings/presentation/theme_mode_picker.dart';
import 'package:kanyingyin/platform/app_platform_io.dart';
import 'package:kanyingyin/providers/theme_provider.dart';
import 'package:kanyingyin/services/windows_app_shell_service.dart';
import 'package:kanyingyin/theme/app_theme.dart';
import 'package:kanyingyin/theme/desktop_controls.dart';
import 'package:kanyingyin/utils/constants.dart';
import 'package:provider/provider.dart';

class ThemeSettingsPage extends StatefulWidget {
  const ThemeSettingsPage({super.key, this.settings});

  final TypedSettings? settings;

  @override
  State<ThemeSettingsPage> createState() => _ThemeSettingsPageState();
}

class _ThemeSettingsPageState extends State<ThemeSettingsPage> {
  late final TypedSettings setting =
      widget.settings ?? Modular.get<TypedSettings>();
  late final ThemeProvider themeProvider;
  final appShellService = WindowsAppShellService();
  final _saving = <String>{};
  late ThemeMode _mode;
  late Color _color;
  late bool oledEnhance;
  late bool showWindowButton;
  late bool useSystemFont;

  @override
  void initState() {
    super.initState();
    themeProvider = context.read<ThemeProvider>();
    _mode = switch (setting.get(SettingBoxKey.themeMode)) {
      'dark' => ThemeMode.dark,
      'light' => ThemeMode.light,
      _ => ThemeMode.system,
    };
    _color = parseStoredThemeColor(setting.get(SettingBoxKey.themeColor));
    oledEnhance =
        setting.getTyped<bool>(SettingBoxKey.oledEnhance, defaultValue: false);
    showWindowButton = setting.getTyped<bool>(SettingBoxKey.showWindowButton,
        defaultValue: false);
    useSystemFont = setting.getTyped<bool>(SettingBoxKey.useSystemFont,
        defaultValue: false);
  }

  @override
  void dispose() {
    appShellService.dispose();
    super.dispose();
  }

  // 只在存储确认后更新选中态和全局主题，避免失败时留下错误的界面状态。
  Future<void> _save<T>(String key, T value, VoidCallback apply) async {
    if (_saving.contains(key)) return;
    setState(() => _saving.add(key));
    try {
      await setting.put<T>(key, value);
    } on Object {
      if (!mounted) return;
      setState(() => _saving.remove(key));
      AppDialog.showToast(
        context: context,
        message: '外观设置保存失败，已保留原设置。请检查存储空间和写入权限后重试。',
      );
      return;
    }
    if (!mounted) return;
    setState(() {
      _saving.remove(key);
      apply();
    });
  }

  void _updateTheme(ThemeMode mode) {
    if (_mode == mode) return;
    _save(SettingBoxKey.themeMode, mode.name, () {
      _mode = mode;
      themeProvider.setThemeMode(mode);
      if (detectAppPlatform().desktopShell) {
        unawaited(appShellService.syncBrightness(
          themeProvider.isEffectiveDark() ? Brightness.dark : Brightness.light,
        ));
      }
    });
  }

  void _rebuildTheme() {
    final font = themeProvider.currentFontFamily;
    final dark = AppTheme.dark(fontFamily: font, seedColor: _color);
    themeProvider.setTheme(
      AppTheme.light(fontFamily: font, seedColor: _color),
      oledEnhance ? AppTheme.withOledBackground(dark) : dark,
    );
  }

  void _setColor(Color color) {
    if (_color.toARGB32() == color.toARGB32()) return;
    final stored = color == AppTheme.brandBlue
        ? 'default'
        : color.toARGB32().toRadixString(16);
    _save(SettingBoxKey.themeColor, stored, () {
      _color = color;
      _rebuildTheme();
    });
  }

  @override
  Widget build(BuildContext context) {
    return KSettingsScaffold(
      title: '外观设置',
      maxWidth: 1000,
      body: KSettingsList(
        maxWidth: 1000,
        sections: [
          ThemeModePicker(
            value: _mode,
            onChanged:
                _saving.contains(SettingBoxKey.themeMode) ? null : _updateTheme,
          ),
          KSettingsSection(
            tiles: [
              KSettingsTile<void>(
                leading: const Icon(Icons.palette_outlined),
                title: const Text('配色方案'),
                trailing: _ColorChoices(
                  color: _color,
                  onChanged: _saving.contains(SettingBoxKey.themeColor)
                      ? null
                      : _setColor,
                ),
              ),
              KSettingsSwitchTile(
                leading: const Icon(Icons.text_fields_rounded),
                title: const Text('使用系统字体'),
                description: const Text('关闭后使用 MiSans 字体'),
                value: useSystemFont,
                enabled: !_saving.contains(SettingBoxKey.useSystemFont),
                onChanged: (value) =>
                    _save(SettingBoxKey.useSystemFont, value, () {
                  useSystemFont = value;
                  themeProvider.setFontFamily(value, notify: false);
                  _rebuildTheme();
                }),
              ),
              KSettingsSwitchTile(
                leading: const Icon(Icons.dark_mode_outlined),
                title: const Text('OLED 优化'),
                description: const Text('深色模式下使用纯黑背景'),
                value: oledEnhance,
                enabled: !_saving.contains(SettingBoxKey.oledEnhance),
                onChanged: (value) =>
                    _save(SettingBoxKey.oledEnhance, value, () {
                  oledEnhance = value;
                  _rebuildTheme();
                }),
              ),
            ],
          ),
          if (detectAppPlatform().desktopShell)
            KSettingsSection(
              tiles: [
                KSettingsSwitchTile(
                  leading: const Icon(Icons.web_asset_outlined),
                  title: const Text('使用系统标题栏'),
                  description: const Text('重启应用后生效'),
                  value: showWindowButton,
                  enabled: !_saving.contains(SettingBoxKey.showWindowButton),
                  onChanged: (value) =>
                      _save(SettingBoxKey.showWindowButton, value, () {
                    showWindowButton = value;
                  }),
                ),
              ],
            ),
        ],
      ),
    );
  }
}

class _ColorChoices extends StatelessWidget {
  const _ColorChoices({required this.color, required this.onChanged});

  final Color color;
  final ValueChanged<Color>? onChanged;

  @override
  Widget build(BuildContext context) {
    final extent = DesktopControls.extent(context);
    final current = colorThemeTypes.firstWhere(
      (entry) => entry.color.toARGB32() == color.toARGB32(),
      orElse: () => (color: color, label: '当前配色'),
    );
    final choices = [
      if (!colorThemeTypes.contains(current)) current,
      ...colorThemeTypes,
    ];
    return LayoutBuilder(builder: (context, constraints) {
      final count = (constraints.maxWidth ~/ extent - 1).clamp(0, 5);
      final visible = colorThemeTypes.take(count).toList();
      if (visible.isNotEmpty && !visible.contains(current)) {
        visible.last = current;
      }
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final item in visible)
            Semantics(
              checked: item == current,
              inMutuallyExclusiveGroup: true,
              child: IconButton(
                tooltip: item.label,
                style: DesktopControls.iconStyle(context),
                onPressed:
                    onChanged == null ? null : () => onChanged!(item.color),
                icon: _swatch(context, item),
              ),
            ),
          PopupMenuButton<Color>(
            tooltip: '全部配色方案',
            initialValue: current.color,
            enabled: onChanged != null,
            onSelected: onChanged,
            popUpAnimationStyle: AppMotion.menuAnimation(context),
            style: DesktopControls.iconStyle(context),
            icon: visible.isEmpty
                ? _swatch(context, current)
                : const Icon(Icons.more_horiz_rounded),
            itemBuilder: (_) => [
              for (final item in choices)
                PopupMenuItem(
                  value: item.color,
                  child: Row(
                    children: [
                      _swatch(context, item),
                      const SizedBox(width: 12),
                      Flexible(child: Text(item.label)),
                    ],
                  ),
                ),
            ],
          ),
        ],
      );
    });
  }

  Widget _swatch(BuildContext context, ColorTheme item) {
    final sample = item.color == AppTheme.brandBlue &&
            Theme.of(context).brightness == Brightness.light
        ? AppTheme.lightBrandBlue
        : item.color;
    return Container(
      alignment: Alignment.center,
      height: 24,
      width: 24,
      decoration: BoxDecoration(color: sample, shape: BoxShape.circle),
      child: item.color.toARGB32() == color.toARGB32()
          ? Icon(Icons.check_rounded,
              size: 17,
              color: sample.computeLuminance() > 0.18
                  ? Colors.black87
                  : Colors.white)
          : null,
    );
  }
}

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('设置主页恢复经典分组列表且保留全部入口', () {
    final source = File('lib/pages/my/my_page.dart').readAsStringSync();

    expect(source, contains('KSettingsList('));
    expect(source, contains('KSettingsSection('));
    expect(source, contains('KSettingsTile<void>.navigation('));
    expect(source, isNot(contains('SettingsHubCard(')));
    expect(source, isNot(contains('SettingsHubLayout.columnCountFor')));
    for (final section in <String>[
      '媒体库',
      '设置',
      '应用与外观',
      '其他',
    ]) {
      expect(source, contains("'$section'"), reason: '缺少 $section 分组');
    }
    for (final label in <String>[
      'TMDB 刮削',
      'AI 识别与分类',
      '存储',
      '备份与迁移',
      '网盘数据源',
      '媒体识别',
      '观看历史',
      '设备同步',
      '播放设置',
      '操作设置',
      '外观设置',
      '界面设置',
      '关于',
    ]) {
      expect(source, contains("'$label'"), reason: '缺少 $label 入口');
    }
    for (final path in <String>[
      '/settings/tmdb',
      '/settings/tmdb/vision',
      '/settings/storage',
      '/settings/backup-migration',
      '/settings/cloud-sources',
      '/settings/media-recognition',
      '/settings/history',
      '/settings/device-sync',
      '/settings/player',
      '/settings/keyboard',
      '/settings/theme',
      '/settings/interface',
      '/settings/about/',
    ]) {
      expect(
        source,
        contains("onOpenPath('$path')"),
      );
    }
    expect(source, contains('Modular.to.pushNamed(path)'));
  });

  test('设置子页和关于页共用遵循减少动效偏好的转场', () {
    final source =
        File('lib/pages/settings/settings_module.dart').readAsStringSync();

    expect(source, contains('SettingsMotion.pageDuration'));
    expect(
        source, contains('transitionBuilder: SettingsMotion.pageTransition'));
    expect('customTransition: _settingsTransition'.allMatches(source),
        hasLength(2));
    expect(source, contains('void _child('));
    expect(source, contains('_child(r, "/theme"'));
    expect(source, contains('_child(r, "/player"'));
    expect(source, contains('"/tmdb/transfer"'));
    expect(
      source,
      matches(RegExp(r'_child\(\s*r,\s*"/cloud-sources"')),
    );
  });
}

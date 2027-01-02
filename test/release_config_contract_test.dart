import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/core/app_version.dart';
import 'package:kanyingyin/platform/app_platform.dart';
import 'package:kanyingyin/utils/version_history.dart';

void main() {
  test('当前正式版发布文案与版本说明一致', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final releaseNotes = File('RELEASE_NOTES.md').readAsStringSync();
    final packageVersion = RegExp(
      r'^version:\s*(\d+\.\d+\.\d+)\+(\d+)$',
      multiLine: true,
    ).firstMatch(pubspec);
    expect(packageVersion, isNotNull);
    final version = packageVersion!.group(1)!;
    final buildNumber = packageVersion.group(2)!;
    final releaseNotesStart = releaseNotes.indexOf('## $version+$buildNumber');
    expect(releaseNotesStart, isNonNegative);
    final releaseNotesEnd = releaseNotes.indexOf(
      '\n## ',
      releaseNotesStart + 1,
    );
    final currentReleaseNotes =
        releaseNotesStart >= 0 && releaseNotesEnd > releaseNotesStart
            ? releaseNotes.substring(releaseNotesStart, releaseNotesEnd)
            : '';

    expect(currentReleaseNotes, contains('Windows EXE 安装器版本 $version'));
    final isPrerelease = version.startsWith('2.1.');
    expect(
      currentReleaseNotes,
      contains(isPrerelease
          ? 'Android 手机测试版：$version ($buildNumber)'
          : 'Android 正式版 1.0.17 (10017)'),
    );
    for (final text in <String>[
      '版本',
      if (!isPrerelease) '联动匹配',
      isPrerelease ? 'Windows 测试版' : 'Windows 正式版',
      isPrerelease ? 'Android 手机测试版' : 'Android 正式版',
      if (!isPrerelease) '匹配规则',
      '不会修改',
    ]) {
      expect(currentReleaseNotes, contains(text));
    }
    expect(currentReleaseNotes, isNot(contains('首次正式发布')));
  });

  test('当前正式版构建版本面一致', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final appVersion = File('lib/core/app_version.dart').readAsStringSync();
    final releaseNotes = File('RELEASE_NOTES.md').readAsStringSync();
    final updateDialogCopy = File('UPDATE_DIALOG_COPY.md').readAsStringSync();
    final versionHistory =
        File('lib/utils/version_history.dart').readAsStringSync();
    final gradle = File('android/app/build.gradle.kts').readAsStringSync();
    final androidScript =
        File('tool/android/build_signed_release.ps1').readAsStringSync();
    final packageVersion = RegExp(
      r'^version:\s*(\d+\.\d+\.\d+)\+(\d+)$',
      multiLine: true,
    ).firstMatch(pubspec);
    expect(packageVersion, isNotNull);
    final version = packageVersion!.group(1)!;
    final buildNumber = packageVersion.group(2)!;

    final isPrerelease = version.startsWith('2.1.');
    expect(pubspec, contains('msix_version: $version.0'));
    expect(appVersion, contains("current = '$version'"));
    expect(releaseNotes, contains('## $version+$buildNumber'));
    expect(updateDialogCopy, contains('应用版本 $version'));
    expect(
      updateDialogCopy,
      contains('Windows EXE 安装器版本 $version'),
    );
    expect(
      updateDialogCopy,
      contains(isPrerelease
          ? 'Android 手机测试版：$version ($buildNumber)'
          : 'Android 手机正式版 1.0.17 (10017)'),
    );
    expect(versionHistory, contains("version: '$version'"));
    expect(gradle,
        contains('val isPrerelease = windowsVersionName.startsWith("2.1.")'));
    expect(gradle, contains('val androidVersionName = if (isPrerelease)'));
    expect(gradle, contains('val androidVersionCode = if (isPrerelease)'));
    expect(androidScript, contains(r'$isPrerelease ='));
    expect(androidScript, contains('\$androidVersion = if'));
    expect(androidScript, contains('\$androidVersionCode = if'));
    expect(gradle, contains('else "1.0.17"'));
    expect(gradle, contains('else 10017'));
    expect(androidScript, contains("else { '1.0.17' }"));
    expect(androidScript, contains('else { 10017 }'));
    expect(
      displayVersionForPlatform(AppVersion.current, AppPlatformKind.android),
      '1.0.17',
    );
    final installer =
        File('tool/windows/installer/看影音测试版.iss').readAsStringSync();
    expect(installer, contains('#define MyAppVersion "$version"'));
  });

  test('正式版下载链接和发布正文使用同一组双端安装包', () {
    final version = RegExp(r'^version: ([\d.]+)\+', multiLine: true)
        .firstMatch(File('pubspec.yaml').readAsStringSync())!
        .group(1)!;
    if (version.startsWith('2.1.')) return;
    final body = File('docs/releases/v$version.md').readAsStringSync();
    final readme = File('README.md').readAsStringSync();
    final headings = RegExp(r'^\*\*(.+)\*\*$', multiLine: true)
        .allMatches(body)
        .map((match) => match.group(1));
    expect(headings, ['更新内容', 'Android 版本说明', 'Windows 版本说明', '下载包']);
    expect(body, contains('Android 应用版本 1.0.17（versionCode 10017）'));
    expect(body, contains('Windows 应用及安装器版本 $version'));
    expect(
        body,
        isNot(
            matches(RegExp('测试版|首次正式发布|Android TV|综合|调试中|资源搜索|磁力转存|[：:；;]'))));
    final artifacts = [
      'KanYingYin-$version.exe',
      'KanYingYin-1.0.17.apk',
      'KanYingYin-1.0.17.aab',
    ];
    expect(
      RegExp(r'`(KanYingYin-[^`]+)`').allMatches(body).map((m) => m.group(1)),
      artifacts,
    );
    for (final name in artifacts) {
      expect(readme, contains('/releases/download/v$version/$name)'));
    }
    final androidCopy =
        body.split('**Android 版本说明**').last.split('**Windows 版本说明**').first;
    for (final text in [
      '联动匹配',
      '人工匹配',
      '不同画质',
      '撤销',
      '匹配规则',
      'TMDB',
      '显示进度',
      '中文提示',
      'AI 识别超时',
      '网盘支持查找视频上级',
      '蓝光目录结构',
      '重复选择同一音轨或字幕',
      '不会修改'
    ]) {
      expect(androidCopy, contains(text));
    }
    for (final text in ['全屏', '窗口', '本地和网盘支持查找视频上级', '大型本地索引', '自定义显示剧名']) {
      expect(androidCopy, isNot(contains(text)));
    }
  });

  test('正式历史和 README 保留上一正式版已发布内容', () {
    final notes = File('RELEASE_NOTES.md').readAsStringSync();
    final copy = File('UPDATE_DIALOG_COPY.md').readAsStringSync();
    final readme = File('README.md').readAsStringSync();
    expect(notes, contains('## 1.0.20+10020'));
    expect(copy, contains('历史文案（Windows 1.0.20 / Android 1.0.16）'));
    for (final text in ['综艺', 'OpenList、115', '跨网盘搜索', 'TMDB ID', 'SUP']) {
      expect(readme, contains(text));
    }
  });

  test('直接依赖使用与锁文件兼容的明确约束', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();

    expect(pubspec, contains('synchronized: ^3.4.0'));
    expect(pubspec, contains('material_color_utilities: ^0.13.0'));
    expect(pubspec, contains('path: ^1.9.1'));
    expect(
      RegExp(
        r'^\s+(synchronized|material_color_utilities|path):\s+any\s*$',
        multiLine: true,
      ).hasMatch(pubspec),
      isFalse,
    );
  });

  test('分析器启用全部严格类型检查', () {
    final options = File('analysis_options.yaml').readAsStringSync();

    expect(options, contains('strict-casts: true'));
    expect(options, contains('strict-inference: true'));
    expect(options, contains('strict-raw-types: true'));
  });

  test('仓库不保存本机证书路径且默认发布使用 EXE 构建脚本', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final readme = File('README.md').readAsStringSync();

    expect(pubspec, isNot(contains('certificate_path:')));
    expect(pubspec, contains('sign_msix: false'));
    expect(readme, contains('tool\\windows\\build_exe_release.ps1'));
    expect(readme, isNot(contains('--certificate-password')));
  });
}

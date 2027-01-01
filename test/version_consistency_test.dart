import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/utils/app_identity.dart';

void main() {
  test('当前 Windows 与 Android 手机版本文案保持一致', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final gradle = File('android/app/build.gradle.kts').readAsStringSync();
    final releaseNotes = File('RELEASE_NOTES.md').readAsStringSync();
    final readme = File('README.md').readAsStringSync();
    final versionHistory =
        File('lib/utils/version_history.dart').readAsStringSync();
    final packageVersion = RegExp(
      r'^version:\s*(\d+\.\d+\.\d+)\+(\d+)$',
      multiLine: true,
    ).firstMatch(pubspec);
    expect(packageVersion, isNotNull);
    final expectedVersion = packageVersion!.group(1)!;
    final expectedBuildNumber = packageVersion.group(2)!;
    final isPrerelease = expectedVersion.startsWith('2.1.');
    expect(gradle, contains('val androidVersionName = if (isPrerelease)'));
    expect(gradle, contains('val androidVersionCode = if (isPrerelease)'));

    final readmeIdentity = RegExp(
      r'^\|\s*Windows 包标识\s*\|\s*`([^`]+)`\s*\|$',
      multiLine: true,
    ).firstMatch(readme)?.group(1);

    expect(readmeIdentity, AppIdentity.windowsIdentity);
    expect(releaseNotes, contains('## $expectedVersion+$expectedBuildNumber'));
    expect(
        releaseNotes,
        contains(isPrerelease
            ? 'Windows EXE 安装器版本：$expectedVersion'
            : 'Windows EXE 安装器版本：$expectedVersion'));
    expect(
      releaseNotes,
      contains(isPrerelease
          ? 'Android 手机测试版：$expectedVersion ($expectedBuildNumber)'
          : 'Android 正式版：1.0.16 (10016)'),
    );
    expect(
      readme,
      contains('| 支持平台 | Windows 10/11 x64；Android 7.0+（API 24+） |'),
    );
    expect(readme, contains('| 安装格式 | EXE / APK |'));
    expect(readme, contains('OpenList'));
    expect(readme, isNot(matches(RegExp(r'OpenList[^\n]*(调试|不建议使用)'))));
    expect(versionHistory, contains("version: '$expectedVersion'"));
    final versionHistoryListStart = versionHistory.indexOf(
      'const List<VersionHistory> versionHistoryList',
    );
    expect(versionHistoryListStart, isNonNegative);

    final releaseNotesStart =
        releaseNotes.indexOf('## $expectedVersion+$expectedBuildNumber');
    expect(releaseNotesStart, isNonNegative);
    final releaseNotesEnd = releaseNotes.indexOf(
      '\n## ',
      releaseNotesStart + 1,
    );
    final currentReleaseNotes = releaseNotes.substring(
      releaseNotesStart,
      releaseNotesEnd == -1 ? releaseNotes.length : releaseNotesEnd,
    );
    final versionHistoryStart = versionHistory.indexOf(
      "version: '$expectedVersion'",
      versionHistoryListStart,
    );
    expect(versionHistoryStart, isNonNegative);
    final versionHistoryEnd = versionHistory.indexOf(
      '  VersionHistory(',
      versionHistoryStart + 1,
    );
    final currentVersionHistory = versionHistory.substring(
      versionHistoryStart,
      versionHistoryEnd == -1 ? versionHistory.length : versionHistoryEnd,
    );
    for (final currentCopy in <String>[
      currentReleaseNotes,
      currentVersionHistory
    ]) {
      for (final text in <String>['网盘', '不会修改']) {
        expect(currentCopy, contains(text));
      }
      if (currentCopy == currentReleaseNotes) {
        for (final text in ['版本', 'Windows', 'Android']) {
          expect(currentCopy, contains(text));
        }
      } else if (isPrerelease) {
        expect(currentCopy, contains('Windows'));
      } else {
        expect(currentCopy, contains('实时全屏过渡'));
      }
      if (isPrerelease) {
        expect(currentCopy, contains('测试版'));
      } else {
        expect(currentCopy, isNot(contains('测试版')));
      }
    }
    expect(currentReleaseNotes.contains('测试版'), isPrerelease);
    expect(currentVersionHistory.contains('isPrerelease: true'), isPrerelease);
  });
}

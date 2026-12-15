import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final projectRoot = _findProjectRoot();

  test('关于页面仅显示看影音自身内容', () {
    final source = File('lib/pages/about/about_page.dart').readAsStringSync();
    for (final text in [
      '外部链接',
      '项目主页',
      '代码仓库',
      '图标创作',
      '番剧索引',
      '以图搜番',
    ]) {
      expect(source, isNot(contains(text)));
    }
  });

  test('许可证页使用看影音应用名', () {
    final source = File('lib/pages/about/about_module.dart').readAsStringSync();

    expect(source, contains("applicationName: '看影音'"));
    final oldName = String.fromCharCodes([23601, 30475]);
    expect(source, isNot(contains("applicationName: '$oldName'")));
  });

  test('关于与许可证显示当前平台的版本号，不直接显示仓库标签版本', () {
    for (final file in ['about_page.dart', 'about_module.dart']) {
      final source = File('lib/pages/about/$file').readAsStringSync();
      expect(source, contains('displayVersionForPlatform('), reason: file);
    }
    final updates = File('lib/app/bindings/infrastructure_bindings.dart')
        .readAsStringSync();
    expect(updates, contains('SemanticVersion.parse(AppVersion.current)'));
  });

  test('README 和关于页面不展示 Kazumi', () {
    final readme = File('README.md').readAsStringSync();
    final about = File('lib/pages/about/about_page.dart').readAsStringSync();

    expect(readme, isNot(contains('Kazumi')));
    expect(about, isNot(contains('Kazumi')));
    expect(about, contains('开源许可与致谢'));
    expect(about, contains('开源许可证'));
  });

  test('清除缓存下方显示统一的当前版本', () {
    final source = File('lib/pages/about/about_page.dart').readAsStringSync();
    final clearCacheIndex = source.indexOf("'清除缓存'");
    final currentVersionIndex = source.indexOf("'当前版本'");

    expect(clearCacheIndex, greaterThanOrEqualTo(0));
    expect(currentVersionIndex, greaterThan(clearCacheIndex));
    expect(
      source,
      contains('package:kanyingyin/core/app_version.dart'),
    );
    expect(source, contains('AppVersion.current'));
    expect(source, isNot(contains("Text('2.1.30')")));
  });

  test('当前版本下方提供当前平台更新说明入口', () {
    final source = File('lib/pages/about/about_page.dart').readAsStringSync();
    final currentVersionIndex = source.indexOf("'当前版本'");
    final updateNotesIndex = source.indexOf("'更新说明'");

    expect(updateNotesIndex, greaterThan(currentVersionIndex));
    expect(source, contains("'查看当前版本的更新内容'"));
    expect(source, contains('versionHistoryForCurrent('));
    expect(source, contains('AppVersion.current'));
    expect(source, contains('detectAppPlatform().kind'));
    expect(
      source,
      contains('VersionChangelogDialog(versions: versions)'),
    );
    expect(source, contains("'当前版本暂无更新说明'"));
    expect(source, isNot(contains('SettingBoxKey.lastSeenVersion')));
  });

  test('当前版本下方提供 GitHub 正式版手动检查入口', () {
    final source = File('lib/pages/about/about_page.dart').readAsStringSync();
    final currentVersionIndex = source.indexOf("'当前版本'");
    final checkUpdateIndex = source.indexOf("'检查更新'");
    final updateNotesIndex = source.indexOf("'更新说明'");

    expect(checkUpdateIndex, greaterThan(currentVersionIndex));
    expect(updateNotesIndex, greaterThan(checkUpdateIndex));
    expect(source, contains("'从 GitHub 检查最新正式版本'"));
    expect(source, contains('Modular.get<AppUpdateFlow>().runManual()'));
    expect(source, contains('_checkingUpdate'));
  });

  test('持续集成仅保留 Windows 质量门禁与发布', () {
    for (final workflowPath in [
      '.github/workflows/pr.yaml',
      '.github/workflows/release.yaml',
    ]) {
      final workflow = File(
        '${projectRoot.path}${Platform.pathSeparator}'
        '${workflowPath.replaceAll('/', Platform.pathSeparator)}',
      ).readAsStringSync();

      expect(workflow, contains('runs-on: windows-latest'),
          reason: workflowPath);
      expect(workflow, contains('flutter test --no-pub'), reason: workflowPath);
      expect(workflow, contains('flutter build windows --release --no-pub'),
          reason: workflowPath);
      expect(workflow, isNot(contains('assets/linux/')), reason: workflowPath);
      if (workflowPath.endsWith('release.yaml')) {
        expect(
          workflow,
          contains('"KanYingYin-\$env:APP_VERSION.exe"'),
          reason: '正式版流水线必须生成不含测试版字样的 GitHub 资产名',
        );
        expect(
          workflow,
          contains(
            'files: build/windows/exe_output/KanYingYin-\${{ env.APP_VERSION }}.exe',
          ),
          reason: '正式版流水线必须上传 ASCII 文件名',
        );
      }
    }
  });
}

Directory _findProjectRoot() {
  var directory = Directory.current.absolute;
  while (true) {
    if (File('${directory.path}${Platform.pathSeparator}pubspec.yaml')
        .existsSync()) {
      return directory;
    }
    final parent = directory.parent;
    if (parent.path == directory.path) {
      throw StateError('无法定位项目根目录');
    }
    directory = parent;
  }
}

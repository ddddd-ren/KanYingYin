import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:kanyingyin/features/settings/presentation/settings_presentation.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kanyingyin/bean/dialog/dialog_helper.dart';
import 'package:kanyingyin/core/app_version.dart';
import 'package:kanyingyin/features/app_update/presentation/app_update_flow.dart';
import 'package:kanyingyin/features/settings/application/typed_settings.dart';
import 'package:kanyingyin/features/version/presentation/version_changelog_dialog.dart';
import 'package:kanyingyin/platform/app_platform_io.dart';
import 'package:kanyingyin/services/local_image_cache_service.dart';
import 'package:kanyingyin/utils/utils.dart';
import 'package:kanyingyin/utils/version_history.dart';

class AboutPage extends StatefulWidget {
  const AboutPage({super.key, this.cacheService});

  final LocalImageCacheService? cacheService;

  @override
  State<AboutPage> createState() => _AboutPageState();
}

class _AboutPageState extends State<AboutPage> {
  final exitBehaviorTitles = <String>['退出看影音', '最小化至托盘', '每次都询问'];
  final TypedSettings setting = Modular.get<TypedSettings>();
  late int exitBehavior = setting.getTyped<int>(
    SettingBoxKey.exitBehavior,
    defaultValue: 2,
  );
  double _cacheSizeMB = -1;
  bool _checkingUpdate = false;
  final MenuController menuController = MenuController();
  late final LocalImageCacheService _cacheService;

  @override
  void initState() {
    super.initState();
    _cacheService = widget.cacheService ?? LocalImageCacheService();
    _getCacheSize();
  }

  void onBackPressed(BuildContext context) {
    if (AppDialog.observer.hasAppDialog) {
      AppDialog.dismiss<void>();
      return;
    }
  }

  Future<void> _getCacheSize() async {
    try {
      final totalSizeBytes = await _cacheService.sizeBytes();
      if (!mounted) return;
      setState(() {
        _cacheSizeMB = totalSizeBytes / (1024 * 1024);
      });
    } on Object {
      if (!mounted) return;
      setState(() {
        _cacheSizeMB = 0;
      });
    }
  }

  Future<bool> _clearCache() async {
    final cleared = await _cacheService.tryClear();
    if (cleared) await _getCacheSize();
    return cleared;
  }

  void _showCacheDialog() {
    AppDialog.show<void>(
      builder: (context) {
        return AlertDialog(
          title: const Text('缓存管理'),
          content: const Text('缓存用于显示本地媒体封面，清除后需要重新加载。确认要清除缓存吗？'),
          actions: [
            TextButton(
              onPressed: () {
                AppDialog.dismiss<void>();
              },
              child: Text(
                '取消',
                style: TextStyle(color: Theme.of(context).colorScheme.outline),
              ),
            ),
            TextButton(
              onPressed: () async {
                AppDialog.dismiss<void>();
                final cleared = await _clearCache();
                AppDialog.showToast(
                  message: cleared ? '缓存已清理' : '清理缓存失败，请稍后重试',
                );
              },
              child: const Text('确认'),
            ),
          ],
        );
      },
    );
  }

  void _showCurrentVersionChangelog() {
    final versions = versionHistoryForCurrent(
      AppVersion.current,
      platform: detectAppPlatform().kind,
    );
    if (versions.isEmpty) {
      AppDialog.showToast(message: '当前版本暂无更新说明');
      return;
    }
    AppDialog.show<void>(
      builder: (context) => VersionChangelogDialog(versions: versions),
    );
  }

  Future<void> _checkForUpdates() async {
    if (_checkingUpdate) return;
    setState(() => _checkingUpdate = true);
    try {
      await Modular.get<AppUpdateFlow>().runManual();
    } finally {
      if (mounted) setState(() => _checkingUpdate = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final fontFamily = Theme.of(context).textTheme.bodyMedium?.fontFamily;
    return PopScope(
      canPop: true,
      onPopInvokedWithResult: (bool didPop, Object? result) async {
        onBackPressed(context);
      },
      child: KSettingsScaffold(
        title: '关于',
        description: '查看版本、开源许可、日志和缓存信息。',
        body: KSettingsList(
          maxWidth: 1000,
          sections: [
            KSettingsSection(
              title: Text(
                '开源许可与致谢',
                style: TextStyle(fontFamily: fontFamily),
              ),
              tiles: [
                KSettingsTile<void>.navigation(
                  onPressed: (_) {
                    Modular.to.pushNamed('/settings/about/license');
                  },
                  title:
                      Text('开源许可证', style: TextStyle(fontFamily: fontFamily)),
                  description: Text('查看所有开源许可证',
                      style: TextStyle(fontFamily: fontFamily)),
                ),
              ],
            ),
            if (Utils.isDesktop()) // 之后如果有非桌面平台的新选项可以移除
              KSettingsSection(
                title: Text('默认行为', style: TextStyle(fontFamily: fontFamily)),
                tiles: [
                  KSettingsTile<void>.navigation(
                    onPressed: (_) {
                      if (menuController.isOpen) {
                        menuController.close();
                      } else {
                        menuController.open();
                      }
                    },
                    title:
                        Text('关闭时', style: TextStyle(fontFamily: fontFamily)),
                    value: MenuAnchor(
                      consumeOutsideTap: true,
                      controller: menuController,
                      builder: (_, __, ___) {
                        return Text(exitBehaviorTitles[exitBehavior]);
                      },
                      menuChildren: [
                        for (int i = 0; i < 3; i++)
                          MenuItemButton(
                            requestFocusOnHover: false,
                            onPressed: () {
                              exitBehavior = i;
                              setting.put(SettingBoxKey.exitBehavior, i);
                              setState(() {});
                            },
                            child: Container(
                              height: 48,
                              constraints: BoxConstraints(minWidth: 112),
                              child: Align(
                                alignment: Alignment.centerLeft,
                                child: Text(
                                  exitBehaviorTitles[i],
                                  style: TextStyle(
                                    color: i == exitBehavior
                                        ? Theme.of(context).colorScheme.primary
                                        : null,
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            KSettingsSection(
              tiles: [
                KSettingsTile<void>.navigation(
                  onPressed: (_) {
                    Modular.to.pushNamed('/settings/about/logs');
                  },
                  title: Text('错误日志', style: TextStyle(fontFamily: fontFamily)),
                ),
              ],
            ),
            KSettingsSection(
              tiles: [
                KSettingsTile<void>.navigation(
                  onPressed: (_) {
                    _showCacheDialog();
                  },
                  title: Text('清除缓存', style: TextStyle(fontFamily: fontFamily)),
                  value: _cacheSizeMB == -1
                      ? Text('统计中...', style: TextStyle(fontFamily: fontFamily))
                      : Text('${_cacheSizeMB.toStringAsFixed(2)}MB',
                          style: TextStyle(fontFamily: fontFamily)),
                ),
                KSettingsTile<void>(
                  title: Text(
                    '当前版本',
                    style: TextStyle(fontFamily: fontFamily),
                  ),
                  trailing: Text(
                    displayVersionForPlatform(
                      AppVersion.current,
                      detectAppPlatform().kind,
                    ),
                    style: TextStyle(fontFamily: fontFamily),
                  ),
                ),
                KSettingsTile<void>.navigation(
                  onPressed: (_) => _checkForUpdates(),
                  title: Text('检查更新', style: TextStyle(fontFamily: fontFamily)),
                  description: Text(
                    '从 GitHub 检查最新正式版本',
                    style: TextStyle(fontFamily: fontFamily),
                  ),
                  value: _checkingUpdate
                      ? const SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : null,
                ),
                KSettingsTile<void>.navigation(
                  onPressed: (_) => _showCurrentVersionChangelog(),
                  title: Text('更新说明', style: TextStyle(fontFamily: fontFamily)),
                  description: Text(
                    '查看当前版本的更新内容',
                    style: TextStyle(fontFamily: fontFamily),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

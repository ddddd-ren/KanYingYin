import 'dart:async';

import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kanyingyin/bean/widget/embedded_native_control_area.dart';
import 'package:kanyingyin/features/settings/application/typed_settings.dart';
import 'package:kanyingyin/features/resource_search/magnet_transfers.dart';
import 'package:kanyingyin/features/tv/presentation/tv_back_navigation_guard.dart';
import 'package:kanyingyin/pages/navigation/navigation_config.dart';
import 'package:kanyingyin/bean/dialog/dialog_helper.dart';
import 'package:synchronized/synchronized.dart';
import 'package:kanyingyin/utils/constants.dart';
import 'package:kanyingyin/utils/utils.dart';
import 'package:kanyingyin/bean/appbar/desktop_window_controls.dart';
import 'package:kanyingyin/bean/appbar/drag_to_move_bar.dart';
import 'package:provider/provider.dart';
import 'package:kanyingyin/pages/menu/adaptive_navigation_shell.dart';
import 'package:kanyingyin/providers/theme_provider.dart';
import 'package:kanyingyin/platform/app_platform_io.dart';

class ScaffoldMenu extends StatefulWidget {
  const ScaffoldMenu({super.key});

  @override
  State<ScaffoldMenu> createState() => _ScaffoldMenu();
}

class NavigationBarState extends ChangeNotifier {
  late int _selectedIndex = getDefaultSelectedIndex();
  bool _isHide = false;
  final _navigationLock = Lock();
  int _navigationRequest = 0;

  int get selectedIndex => _selectedIndex;

  bool get isHide => _isHide;

  int getDefaultSelectedIndex() {
    final defaultPage = Modular.get<TypedSettings>().get(
      SettingBoxKey.defaultStartupPage,
      defaultValue: defaultStartupPage,
    );
    return resolveNavigationIndex(defaultPage is String ? defaultPage : null);
  }

  void updateSelectedIndex(int pageIndex) {
    if (_selectedIndex == pageIndex) return;
    _selectedIndex = pageIndex;
    notifyListeners();
  }

  Future<void> selectDestination(BuildContext context, int index) async {
    final request = ++_navigationRequest;
    final sourceRoute = ModalRoute.of(context);
    final sourcePath = Modular.to.path;
    updateSelectedIndex(index);

    // 事件尾合并连点，让同轮打开的播放器或弹窗先完成路由解析。
    await Future<void>.delayed(Duration.zero);
    await _navigationLock.synchronized(() async {
      if (request != _navigationRequest || !context.mounted) return;
      final current = Modular.to.path;
      if (sourceRoute?.isCurrent != true ||
          !current.startsWith('/tab/') ||
          AppDialog.observer.hasAppDialog) {
        updateSelectedIndex(resolveNavigationIndex(sourcePath));
        return;
      }
      final target = appNavigationDestinations[index].defaultStartupPath;
      if (current == target) return;
      final router = Modular.routerConfig;
      try {
        // Modular 解析时即登记模块，已开始的解析必须配对提交并释放旧模块。
        final configuration = await router.routeInformationParser!
            .parseRouteInformation(RouteInformation(uri: Uri.parse(target)));
        await router.routerDelegate.setNewRoutePath(configuration);
      } on Object {
        if (request == _navigationRequest && context.mounted) {
          updateSelectedIndex(resolveNavigationIndex(Modular.to.path));
        }
        rethrow;
      }
    });
  }

  void hideNavigate() {
    _isHide = true;
    notifyListeners();
  }

  void showNavigate() {
    _isHide = false;
    notifyListeners();
  }
}

class _ScaffoldMenu extends State<ScaffoldMenu> {
  bool _savingTheme = false;

  Future<void> _changeThemeMode(ThemeMode mode) async {
    if (_savingTheme) return;
    final provider = Provider.of<ThemeProvider>(context, listen: false);
    _savingTheme = true;
    try {
      await Modular.get<TypedSettings>().put(
        SettingBoxKey.themeMode,
        mode == ThemeMode.dark ? 'dark' : 'light',
      );
      if (mounted) provider.setThemeMode(mode);
    } on Object {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(content: Text('无法保存外观设置，已保留原来的主题。请重试。')),
      );
    } finally {
      _savingTheme = false;
    }
  }

  @override
  void initState() {
    super.initState();
    if (resourceSearchAvailable) {
      final history = Modular.get<TypedSettings>().readRaw(
        SettingBoxKey.quarkMagnetHistory,
      );
      if (history is List && history.isNotEmpty) {
        Modular.get<MagnetTransfers>();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider(
      create: (context) => NavigationBarState(),
      child: Consumer<NavigationBarState>(
        builder: (context, state, _) {
          final capabilities = detectAppPlatform();
          return TvBackNavigationGuard(
            enabled: capabilities.isAndroidTv,
            child: AdaptiveNavigationShell(
              capabilities: capabilities,
              selectedIndex: state.selectedIndex,
              destinations: appNavigationDestinations,
              navigationHidden: state.isHide,
              topBar:
                  _showCustomWindowControls ? _desktopTitleBar(context) : null,
              navigationWrapper: (child) => EmbeddedNativeControlArea(
                child: AnimatedOpacity(
                  duration: AppMotion.duration(context, AppMotion.change),
                  opacity: state.isHide ? 0 : 1,
                  child: child,
                ),
              ),
              onDestinationSelected: (index) =>
                  unawaited(state.selectDestination(context, index)),
              onThemeModeChanged: _changeThemeMode,
              content: const RouterOutlet(),
            ),
          );
        },
      ),
    );
  }

  bool get _showCustomWindowControls =>
      Utils.isDesktop() &&
      !Modular.get<TypedSettings>().getTyped<bool>(
        SettingBoxKey.showWindowButton,
        defaultValue: false,
      );

  Widget _desktopTitleBar(BuildContext context) {
    return ColoredBox(
      key: const ValueKey<String>('desktop-title-bar'),
      color: Theme.of(context).scaffoldBackgroundColor,
      child: const Row(
        children: [
          Expanded(
            child: DragToMoveArea(child: SizedBox(height: 40)),
          ),
          DesktopWindowControls(),
        ],
      ),
    );
  }
}

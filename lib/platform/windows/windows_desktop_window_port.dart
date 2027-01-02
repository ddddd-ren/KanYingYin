import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:kanyingyin/platform/app_bootstrap.dart';
import 'package:kanyingyin/theme/app_theme.dart';
import 'package:kanyingyin/utils/app_identity.dart';
import 'package:kanyingyin/utils/windows_startup_trace.dart';
import 'package:window_manager/window_manager.dart';

class WindowsDesktopWindowPort implements DesktopWindowPort {
  bool _shown = false;

  @override
  Future<void> initialize({
    required bool showWindowButtons,
    required bool lowResolution,
  }) async {
    if (_shown) {
      if (!showWindowButtons) {
        await windowManager.setTitleBarStyle(TitleBarStyle.hidden,
            windowButtonVisibility: false);
      }
      return;
    }
    await windowManager.ensureInitialized();
    final windowOptions = WindowOptions(
      size: lowResolution ? const Size(840, 600) : const Size(1280, 860),
      center: true,
      skipTaskbar: false,
      titleBarStyle:
          !showWindowButtons ? TitleBarStyle.hidden : TitleBarStyle.normal,
      windowButtonVisibility: showWindowButtons,
      title: AppIdentity.displayName,
    );
    await windowManager.waitUntilReadyToShow(windowOptions);
    await windowManager.show();
    _shown = true;
    WindowsStartupTrace.windowShown();
    await windowManager.focus();
  }

  @override
  Future<void> showStorageFailureWindow() async {
    if (_shown) return;
    await windowManager.ensureInitialized();
    await windowManager.waitUntilReadyToShow(null, () async {
      // Windows 原生窗口默认禁止自动显示，等待 Flutter 首帧准备后再显示可避免闪烁。
      await windowManager.show();
      await windowManager.focus();
    });
  }
}

/// 启动时不依赖设置、路由或网盘服务，避免大索引打开前一直没有窗口。
class WindowsStartupView extends StatelessWidget {
  const WindowsStartupView({super.key});

  @override
  Widget build(BuildContext context) {
    final dark = MediaQuery.platformBrightnessOf(context) == Brightness.dark;
    return Directionality(
      textDirection: TextDirection.ltr,
      child: ColoredBox(
        color: dark ? AppTheme.darkBackground : AppTheme.lightBackground,
        child: Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Image.asset('assets/images/logo/logo_rounded.png',
                width: 72, height: 72, cacheWidth: 144),
            const SizedBox(height: 16),
            Text(AppIdentity.displayName,
                style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w600,
                    color: dark ? Colors.white : AppTheme.darkSurface)),
            const SizedBox(height: 16),
            const SizedBox(
                width: 108,
                child: LinearProgressIndicator(
                    minHeight: 3,
                    color: AppTheme.brandBlue,
                    backgroundColor: Color(0x2078A9D4))),
          ]),
        ),
      ),
    );
  }
}

import 'package:flutter/widgets.dart';
import 'package:flutter/services.dart';
import 'package:kanyingyin/platform/android/android_system_service.dart';
import 'package:kanyingyin/platform/app_platform_io.dart';
import 'package:kanyingyin/utils/logger.dart';

class WindowUtils {
  static final liveFullscreen = ValueNotifier<bool>(true);
  static final lastFullscreenReport = ValueNotifier<String?>(null);

  static Future<void> _transition(String method) async {
    const platform = MethodChannel('com.kanyingyin.player/intent');
    final timer = Stopwatch()..start();
    await platform.invokeMethod<void>(method);
    timer.stop();
    final action = method == 'enterFullscreen' ? '进入全屏' : '退出全屏';
    final report = 'Fullscreen $action · 窗口切换 ${timer.elapsedMilliseconds} ms';
    lastFullscreenReport.value = report;
    AppLogger().i(report);
  }

  static const AndroidSystemService _androidSystem = AndroidSystemService();

  static Future<void> enterWindowsFullscreen() async {
    try {
      await _transition('enterFullscreen');
    } on PlatformException catch (e) {
      AppLogger().e("进入 Windows 原生全屏失败：'${e.message}'。");
      rethrow;
    }
  }

  static Future<void> exitWindowsFullscreen() async {
    try {
      await _transition('exitFullscreen');
    } on PlatformException catch (e) {
      AppLogger().e("退出 Windows 原生全屏失败：'${e.message}'。");
      rethrow;
    }
  }

  static Future<void> enterFullScreen({bool lockOrientation = true}) async {
    if (detectAppPlatform().desktopShell) {
      await enterWindowsFullscreen();
      return;
    }
    if (lockOrientation) {
      await SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
    }
    await _androidSystem.setImmersive(true);
  }

  static Future<void> exitFullScreen({bool lockOrientation = true}) async {
    if (detectAppPlatform().desktopShell) {
      await exitWindowsFullscreen();
      return;
    }
    await _androidSystem.setImmersive(false);
    if (lockOrientation) {
      final view = WidgetsBinding.instance.platformDispatcher.views.first;
      final isTablet =
          view.physicalSize.shortestSide / view.devicePixelRatio >= 600;
      await SystemChrome.setPreferredOrientations(
        preferredOrientationsAfterPlayback(
          isAndroidTv: detectAppPlatform().isAndroidTv,
          isTablet: isTablet,
        ),
      );
    }
  }

  static List<DeviceOrientation> preferredOrientationsAfterPlayback({
    required bool isAndroidTv,
    required bool isTablet,
  }) =>
      isAndroidTv || isTablet
          ? const [
              DeviceOrientation.landscapeLeft,
              DeviceOrientation.landscapeRight,
            ]
          : const [DeviceOrientation.portraitUp];
}

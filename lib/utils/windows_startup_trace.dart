import 'dart:async';

import 'package:flutter/scheduler.dart';
import 'package:kanyingyin/utils/logger.dart';

/// 只在 Windows 主入口启用。让出首帧给窗口，再恢复网盘，不依赖网速。
abstract final class WindowsStartupTrace {
  static final _clock = Stopwatch();
  static final _shown = Completer<void>();
  static Future<void>? _shell;
  static Future<void>? get pendingShell => _shell;
  static bool _cached = false;
  static bool get enabled => _clock.isRunning;

  static void begin() => _clock.start();

  static Future<void> firstFrame() async {
    await SchedulerBinding.instance.endOfFrame
        .timeout(const Duration(seconds: 1));
    _mark('first-frame');
  }

  static void storageReady() {
    if (_clock.isRunning) _mark('storage-ready');
  }

  static void waitForWindow() {
    if (!_clock.isRunning) return;
    final frame = SchedulerBinding.instance.endOfFrame;
    _shell = Future.wait([frame, _shown.future])
        .then<void>((_) => _mark('home-frame'))
        .timeout(const Duration(seconds: 5),
            onTimeout: () => _mark('window-timeout'))
        .whenComplete(() => _shell = null);
  }

  static void windowShown() {
    if (!_clock.isRunning || _shown.isCompleted) return;
    _mark('window-shown');
    _shown.complete();
  }

  static Future<void>? nextPaint() => !_clock.isRunning
      ? null
      : SchedulerBinding.instance.endOfFrame
          .timeout(const Duration(seconds: 1), onTimeout: () {});

  static void cacheReady() {
    if (!_clock.isRunning || _cached) return;
    _cached = true;
    _mark('cloud-cache-ready');
  }

  static void _mark(String stage) => AppLogger().i(
        'Startup: stage=$stage elapsedMs=${_clock.elapsedMilliseconds}',
        forceLog: true,
      );
}

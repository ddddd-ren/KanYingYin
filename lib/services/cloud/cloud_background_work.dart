import 'dart:async';
import 'dart:collection';

/// 自动刮削共用两个名额。开始播放时只暂停下一批后台请求，不中断已发出的请求。
class CloudBackgroundWork {
  static final shared = CloudBackgroundWork();

  final _waiting = Queue<Completer<void>>();
  int _active = 0;
  int _players = 0;
  int _streams = 0;
  bool get streaming => _streams > 0;

  void Function() beginStream() {
    _streams++;
    var released = false;
    return () {
      if (released) return;
      released = true;
      _streams--;
      _drain();
    };
  }

  Completer<void>? _idle;

  Future<void>? get playbackPending => _idle?.future;

  Future<T> prioritizePlayback<T>(Future<T> Function() resolve) async {
    _players++;
    _idle ??= Completer<void>();
    try {
      return await resolve();
    } finally {
      if (--_players == 0) {
        _idle!.complete();
        _idle = null;
      }
    }
  }

  Future<T> automatic<T>(Future<T> Function() task) async {
    if (_active >= (streaming ? 1 : 2)) {
      final next = Completer<void>();
      _waiting.addLast(next);
      await next.future;
    } else {
      _active++;
    }
    try {
      if (streaming) {
        await Future<void>.delayed(const Duration(milliseconds: 350));
      }
      while (_idle != null) {
        await _idle!.future;
      }
      return await task();
    } finally {
      _active--;
      _drain();
    }
  }

  void _drain() {
    while (_waiting.isNotEmpty && _active < (streaming ? 1 : 2)) {
      _active++;
      _waiting.removeFirst().complete();
    }
  }
}

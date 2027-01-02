import 'package:flutter/foundation.dart';
import 'package:kanyingyin/features/history/domain/playback_history_entry.dart';

/// 片库只读取播放记录并订阅变化，记录与清除仍由观看历史功能负责。
abstract interface class PlaybackHistoryReader implements Listenable {
  List<PlaybackHistoryEntry> get entries;

  Future<void> ensureLoaded();
}

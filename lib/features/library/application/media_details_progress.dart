import 'package:kanyingyin/features/history/domain/playback_history_entry.dart';
import 'package:kanyingyin/features/library/application/media_watch_state.dart';
import 'package:kanyingyin/features/player/application/player_bookmark.dart';
import 'package:kanyingyin/features/settings/application/typed_settings.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/services/cloud/cloud_media_library.dart';

typedef MediaResumeTarget = ({
  MediaLibraryEpisode episode,
  PlaybackHistoryEntry history,
});

/// 与播放器共用观看历史。手工的已看标记可以阻止续播，不能凭它推测播放位置。
class MediaDetailsProgress {
  MediaDetailsProgress(
    Iterable<PlaybackHistoryEntry> entries, {
    this.watchStates = const {},
  }) {
    for (final entry in entries) {
      if (!entry.isCloud) {
        _local[entry.stableKey] = entry;
        continue;
      }
      final key = (entry.sourceId, entry.remoteId, entry.mediaPath);
      _cloud[key] = _cloud.containsKey(key) ? null : entry;
    }
  }

  final Map<String, MediaWatchState> watchStates;
  final _local = <String, PlaybackHistoryEntry>{};
  final _cloud = <(String, String?, String), PlaybackHistoryEntry?>{};

  static Map<String, MediaWatchState> readWatchStates(TypedSettings? settings) {
    if (settings == null) return const {};
    try {
      return MediaWatchStateRepository(TypedSettingsPlayerBookmarkStorage(
        settings,
        storageKey: SettingBoxKey.mediaWatchStates,
      )).loadAll();
    } on Object {
      // 设置暂时不可读时，详情和手动播放仍可用。
      return const {};
    }
  }

  PlaybackHistoryEntry? historyFor(MediaLibraryEpisode episode) {
    final local = episode.localItem;
    final history = local != null
        ? _local['local|${local.location.stableId}']
        : _cloud[(
            episode.sourceId,
            episode.remoteId,
            episode.remotePath ?? ''
          )];
    if (history == null ||
        history.sourceId != episode.sourceId ||
        history.updatedAt.millisecondsSinceEpoch <= 0 ||
        episode.modifiedAt?.isAfter(history.updatedAt) == true ||
        (local != null &&
            mediaWatchKey(localPath: history.mediaPath) !=
                mediaWatchKeyForEpisode(episode))) {
      return null;
    }
    return history;
  }

  MediaWatchState? stateFor(MediaLibraryEpisode episode) {
    final state = mediaWatchStateForEpisode(episode, watchStates);
    final history = historyFor(episode);
    if (history == null ||
        state?.watched == true ||
        (state?.position == Duration.zero &&
            state!.updatedAt.isAfter(history.updatedAt))) {
      return state;
    }
    return MediaWatchState(
      watched: history.isCompleted,
      position: history.position,
      duration: history.duration,
      updatedAt: history.updatedAt,
    );
  }

  /// 调用方只传入已经确定的一个版本。重复集号和借用文件必须手选。
  MediaResumeTarget? latest(
    MediaLibrarySeries series,
    List<MediaLibraryEpisode> episodes,
  ) {
    if (!series.isAvailable ||
        ((series.mediaType ?? series.tmdbMetadata?.mediaType) ==
                TmdbMediaType.movie &&
            episodes.length != 1)) {
      return null;
    }
    final seen = <(int?, int)>{};
    final identities = <String>{};
    MediaResumeTarget? result;
    var ambiguousTime = false;
    for (final episode in episodes) {
      final number = episode.episodeNumber;
      if (!identities.add(episode.stableId) ||
          (number != null && !seen.add((episode.seasonNumber, number)))) {
        return null;
      }
      if (!episode.isAvailable ||
          episode.sourceKind != series.sourceKind ||
          episode.sourceId != series.sourceId ||
          episode.sharedFromVersionLabel != null) {
        continue;
      }
      final history = historyFor(episode);
      if (history == null ||
          history.durationSeconds <= 0 ||
          history.resumePosition <= Duration.zero) {
        continue;
      }
      final state = stateFor(episode);
      if (state == null || state.watched || state.position <= Duration.zero) {
        continue;
      }
      if (result == null ||
          history.updatedAt.isAfter(result.history.updatedAt)) {
        result = (episode: episode, history: history);
        ambiguousTime = false;
      } else if (history.updatedAt.isAtSameMomentAs(result.history.updatedAt)) {
        ambiguousTime = true;
      }
    }
    return ambiguousTime ? null : result;
  }
}

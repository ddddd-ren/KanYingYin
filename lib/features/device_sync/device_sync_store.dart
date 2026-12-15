import 'package:kanyingyin/features/history/application/playback_history_repository.dart';
import 'package:kanyingyin/features/history/domain/playback_history_entry.dart';
import 'package:kanyingyin/features/library/application/media_library_user_state.dart';
import 'package:kanyingyin/features/library/application/media_library_user_state_repository.dart';
import 'package:kanyingyin/features/library/application/media_watch_state.dart';
import 'package:kanyingyin/features/player/application/player_bookmark.dart';
import 'package:kanyingyin/features/settings/application/typed_settings.dart';
import 'package:kanyingyin/services/cloud/cloud_media_library.dart';

/// 用户数据局域网同步的存储和合并边界。
///
/// 只发送稳定的 TMDB 作品/剧集标识和用户标记。未识别的作品不会按标题猜测，
/// 本地路径、远程路径、网盘来源、视频文件、账号和 API Key 均不会进入负载。
class DeviceSyncStore {
  DeviceSyncStore(
    this.settings,
    this.libraryProvider, {
    MediaLibraryUserStateRepository? stateRepository,
  }) : stateRepository = stateRepository ??
            MediaLibraryUserStateRepository(
              storage: _SettingsUserStateStorage(settings),
            );

  final TypedSettings settings;
  final Future<List<MediaLibrarySeries>> Function() libraryProvider;
  final MediaLibraryUserStateRepository stateRepository;

  Future<Map<String, Object?>> exchange([
    Map<String, Object?>? incoming,
  ]) async {
    if (incoming != null) await _merge(incoming);
    final payload = await _buildPayload();
    await settings.write(SettingBoxKey.deviceSyncMirror, payload['records']);
    return payload;
  }

  Future<Map<String, Object?>> _buildPayload() async {
    final series = await libraryProvider();
    final descriptors = _descriptors(series);
    final states = await stateRepository.getAll();
    final previous = _readRecords(settings.readRaw(
      SettingBoxKey.deviceSyncMirror,
      defaultValue: const <Object?>[],
    ));
    final records = <Map<String, Object?>>[];
    final present = <String>{};
    for (final descriptor in descriptors.values) {
      present.add(descriptor.identity);
      final state = states[descriptor.key];
      final watch = _watchFor(descriptor);
      final record = <String, Object?>{
        'identity': descriptor.identity,
        'updatedAtMillis':
            state?.updatedAt?.millisecondsSinceEpoch ?? _newTimestamp(),
        'statePresent': state != null,
        if (state != null) ..._stateJson(state),
        if (watch.isNotEmpty) 'watch': watch,
      };
      final history = _historyFor(descriptor);
      if (history.isNotEmpty) record['history'] = history;
      records.add(record);
    }
    for (final previousRecord in previous) {
      final identity = previousRecord['identity']?.toString();
      if (identity == null || identity.isEmpty || present.contains(identity)) {
        continue;
      }
      // 空状态是取消收藏/移除待看的有效同步操作，保留删除标记避免旧设备复活。
      records.add(<String, Object?>{
        'identity': identity,
        'deleted': true,
        'updatedAtMillis': _newTimestamp(),
      });
    }
    return <String, Object?>{
      'format': 'kyy-device-sync',
      'version': 1,
      'device': 'user-state',
      'records': records,
    };
  }

  Future<void> _merge(Map<String, Object?> payload) async {
    if (payload['format'] != 'kyy-device-sync' ||
        payload['version'] != 1 ||
        payload['records'] is! List) {
      throw const FormatException('同步数据格式无效');
    }
    final series = _descriptors(await libraryProvider());
    final incoming = _readRecords(payload['records']);
    final previous = _readRecords(
      settings.readRaw(SettingBoxKey.deviceSyncMirror),
    );
    final previousByIdentity = <String, Map<String, Object?>>{
      for (final record in previous)
        if (record['identity'] is String) record['identity']! as String: record,
    };
    final states = await stateRepository.getAll();
    final watchRepository = MediaWatchStateRepository(
      TypedSettingsPlayerBookmarkStorage(
        settings,
        storageKey: SettingBoxKey.mediaWatchStates,
      ),
    );
    final watchStates = watchRepository.loadAll();
    final historyRepository = PlaybackHistoryRepository(
      storage: _SettingsHistoryStorage(settings),
    );
    final histories = await historyRepository.getAll();
    var changed = false;
    for (final record in incoming) {
      final identity = record['identity']?.toString() ?? '';
      final descriptor = series[identity];
      if (identity.isEmpty || descriptor == null) continue;
      final incomingAt = _date(record['updatedAtMillis']);
      final previousAt =
          _date(previousByIdentity[identity]?['updatedAtMillis']);
      if (previousByIdentity.containsKey(identity) &&
          previousAt.isAfter(incomingAt)) {
        continue;
      }
      final existing = states[descriptor.key];
      final existingAt = existing?.updatedAt;
      if (record['deleted'] == true) {
        if (existingAt != null && existingAt.isAfter(incomingAt)) continue;
        if (existing != null) {
          await _clearSyncedState(descriptor, existing, incomingAt);
          changed = true;
        }
        continue;
      }
      if (record['statePresent'] == false) {
        if (existingAt != null && existingAt.isAfter(incomingAt)) continue;
        if (existing != null) {
          await _clearSyncedState(descriptor, existing, incomingAt);
          changed = true;
        }
      }
      final state = _stateFrom(record, incomingAt, existing);
      if (!state.isEmpty) {
        await stateRepository.save(descriptor.key, state);
        changed = true;
      }
      final rawWatch = record['watch'];
      if (rawWatch is List) {
        for (final item in rawWatch.whereType<Map<Object?, Object?>>()) {
          final watch = _watchFrom(item);
          final episode =
              descriptor.episodeByIdentity[item['identity']?.toString() ?? ''];
          if (watch == null || episode == null) continue;
          final key = mediaWatchKeyForEpisode(episode);
          final old = watchStates[key];
          if (old == null || !old.updatedAt.isAfter(watch.updatedAt)) {
            watchStates[key] = watch;
            changed = true;
          }
          final history = _historyFromWatch(watch, descriptor, episode);
          final oldHistory = histories
              .where((value) => value.stableKey == history.stableKey)
              .firstOrNull;
          if (oldHistory == null ||
              !oldHistory.updatedAt.isAfter(history.updatedAt)) {
            histories
              ..removeWhere((value) => value.stableKey == history.stableKey)
              ..add(history);
            changed = true;
          }
        }
      }
      final rawHistory = record['history'];
      if (rawHistory is List) {
        for (final item in rawHistory.whereType<Map<Object?, Object?>>()) {
          final episode =
              descriptor.episodeByIdentity[item['identity']?.toString() ?? ''];
          final history = _historyFrom(item, descriptor, episode);
          if (history == null) continue;
          histories
              .removeWhere((value) => value.stableKey == history.stableKey);
          histories.add(history);
          changed = true;
        }
      }
    }
    if (changed) {
      await _writeWatchStates(watchRepository, watchStates);
      await historyRepository.mergeAll(histories);
    }
    await settings.write(SettingBoxKey.deviceSyncMirror, incoming);
  }

  Future<void> _writeWatchStates(
    MediaWatchStateRepository repository,
    Map<String, MediaWatchState> states,
  ) async {
    // Repository 没有暴露批量替换，使用其存储边界保持并发锁和变更通知。
    final storage = TypedSettingsPlayerBookmarkStorage(
      settings,
      storageKey: SettingBoxKey.mediaWatchStates,
    );
    await storage.write(<String, Object?>{
      for (final entry in states.entries) entry.key: entry.value.toJson(),
    });
    MediaWatchStateRepository.changes.value++;
  }

  Future<void> _clearSyncedState(
    _SeriesDescriptor descriptor,
    MediaLibraryUserState state,
    DateTime updatedAt,
  ) async {
    final localState = MediaLibraryUserState(
      mediaIds: state.mediaIds,
      updatedAt: updatedAt,
      categoryOverride: state.categoryOverride,
      genreOverride: state.genreOverride,
      aiClassified: state.aiClassified,
      aiClassificationIdentity: state.aiClassificationIdentity,
    );
    if (localState.isEmpty && localState.mediaIds.isEmpty) {
      await stateRepository.remove(descriptor.key);
    } else {
      await stateRepository.save(descriptor.key, localState);
    }
  }

  Map<String, Object?> _stateJson(MediaLibraryUserState state) =>
      <String, Object?>{
        'favorite': state.favorite,
        'watchLater': state.watchLater,
        'collections': state.collections,
      };

  MediaLibraryUserState _stateFrom(
    Map<String, Object?> record,
    DateTime updatedAt,
    MediaLibraryUserState? old,
  ) {
    final incomingCollections = record['collections'] is List
        ? (record['collections'] as List).whereType<String>()
        : const <String>[];
    final isOlder =
        old?.updatedAt != null && updatedAt.isBefore(old!.updatedAt!);
    return MediaLibraryUserState(
      favorite: isOlder
          ? old.favorite || record['favorite'] == true
          : record['favorite'] == true,
      watchLater: isOlder
          ? old.watchLater || record['watchLater'] == true
          : record['watchLater'] == true,
      collections: isOlder
          ? {...old.collections, ...incomingCollections}.toList()
          : incomingCollections.toList(),
      mediaIds: old?.mediaIds ?? const <String>[],
      updatedAt: isOlder ? old.updatedAt : updatedAt,
      categoryOverride: old?.categoryOverride,
      genreOverride: old?.genreOverride,
      aiClassified: old?.aiClassified ?? false,
      aiClassificationIdentity: old?.aiClassificationIdentity,
    );
  }

  List<Map<String, Object?>> _watchFor(_SeriesDescriptor descriptor) {
    final raw = settings.readRaw(SettingBoxKey.mediaWatchStates);
    if (raw is! Map<Object?, Object?>) return <Map<String, Object?>>[];
    final result = <Map<String, Object?>>[];
    for (final episode in descriptor.episodes) {
      final state = raw[mediaWatchKeyForEpisode(episode)];
      if (state is! Map) continue;
      try {
        final parsed =
            MediaWatchState.fromJson(Map<Object?, Object?>.from(state));
        result.add(<String, Object?>{
          'identity': descriptor.episodeIdentity(episode),
          ...parsed.toJson(),
        });
      } on Object {
        // 忽略损坏的单条记录。
      }
    }
    return result;
  }

  List<Map<String, Object?>> _historyFor(_SeriesDescriptor descriptor) {
    final raw = settings.readRaw(SettingBoxKey.playbackHistory);
    if (raw is! List) return <Map<String, Object?>>[];
    final result = <Map<String, Object?>>[];
    final byKey = <String, MediaLibraryEpisode>{
      for (final episode in descriptor.episodes)
        mediaWatchKeyForEpisode(episode): episode,
    };
    for (final value in raw.whereType<Map<Object?, Object?>>()) {
      try {
        final entry =
            PlaybackHistoryEntry.fromJson(Map<Object?, Object?>.from(value));
        final episode = byKey[entry.stableKey];
        if (episode == null) continue;
        result.add(<String, Object?>{
          'identity': descriptor.episodeIdentity(episode),
          'positionSeconds': entry.positionSeconds,
          'durationSeconds': entry.durationSeconds,
          'updatedAtMillis': entry.updatedAt.millisecondsSinceEpoch,
        });
      } on Object {
        // 忽略损坏的历史。
      }
    }
    return result;
  }

  static MediaWatchState? _watchFrom(Map<Object?, Object?> item) {
    try {
      return MediaWatchState.fromJson(Map<Object?, Object?>.from(item));
    } on Object {
      return null;
    }
  }

  PlaybackHistoryEntry? _historyFrom(
    Map<Object?, Object?> item,
    _SeriesDescriptor descriptor,
    MediaLibraryEpisode? episode,
  ) {
    if (episode == null) return null;
    final position = _int(item['positionSeconds']);
    final duration = _int(item['durationSeconds']);
    if (position < 0 || duration < 0 || position > duration) return null;
    final isCloud = episode.sourceKind == MediaSourceKind.cloud;
    final path = episode.localItem?.path ?? episode.remotePath ?? episode.name;
    return PlaybackHistoryEntry(
      stableKey: isCloud
          ? mediaWatchKeyForEpisode(episode)
          : mediaWatchKeyForEpisode(episode),
      source:
          isCloud ? PlaybackHistorySource.cloud : PlaybackHistorySource.local,
      sourceId: episode.sourceId,
      seriesTitle: descriptor.title,
      episodeTitle: episode.name,
      mediaPath: path,
      remoteId: episode.remoteId,
      episodeIndex: episode.episodeNumber ?? 1,
      positionSeconds: position,
      durationSeconds: duration,
      updatedAt: _date(item['updatedAtMillis']),
    );
  }

  PlaybackHistoryEntry _historyFromWatch(
    MediaWatchState watch,
    _SeriesDescriptor descriptor,
    MediaLibraryEpisode episode,
  ) {
    final isCloud = episode.sourceKind == MediaSourceKind.cloud;
    return PlaybackHistoryEntry(
      stableKey: mediaWatchKeyForEpisode(episode),
      source:
          isCloud ? PlaybackHistorySource.cloud : PlaybackHistorySource.local,
      sourceId: episode.sourceId,
      seriesTitle: descriptor.title,
      episodeTitle: episode.name,
      mediaPath: episode.localItem?.path ?? episode.remotePath ?? episode.name,
      remoteId: episode.remoteId,
      episodeIndex: episode.episodeNumber ?? 1,
      positionSeconds: watch.position.inSeconds,
      durationSeconds: watch.duration.inSeconds,
      updatedAt: watch.updatedAt,
    );
  }

  Map<String, _SeriesDescriptor> _descriptors(
    Iterable<MediaLibrarySeries> series,
  ) =>
      <String, _SeriesDescriptor>{
        for (final value in series)
          if (_identityFor(value) != null)
            _identityFor(value)!: _SeriesDescriptor(value),
      };

  static String? _identityFor(MediaLibrarySeries series) {
    final metadata = series.tmdbMetadata;
    if (metadata == null || metadata.id <= 0) return null;
    return 'tmdb:${metadata.mediaType.name}:${metadata.id}';
  }

  static List<Map<String, Object?>> _readRecords(Object? raw) {
    if (raw is! List) return <Map<String, Object?>>[];
    return [
      for (final item in raw)
        if (item is Map<Object?, Object?>) Map<String, Object?>.from(item),
    ];
  }

  static int _int(Object? value) =>
      value is num ? value.toInt() : int.tryParse('$value') ?? 0;
  static DateTime _date(Object? value) => DateTime.fromMillisecondsSinceEpoch(
        _int(value).clamp(0, 8640000000000000),
        isUtc: true,
      ).toLocal();
  static int _newTimestamp() => DateTime.now().millisecondsSinceEpoch;
}

class _SeriesDescriptor {
  _SeriesDescriptor(this.series);
  final MediaLibrarySeries series;
  String get key => series.key;
  String get identity => DeviceSyncStore._identityFor(series)!;
  String get title => series.title;
  List<MediaLibraryEpisode> get episodes => series.episodes;
  MediaLibraryEpisode? get episode => null;
  String episodeIdentity(MediaLibraryEpisode episode) {
    final season = episode.seasonNumber ?? 0;
    final number = episode.episodeNumber ?? 0;
    return '$identity:$season:$number';
  }

  Map<String, MediaLibraryEpisode> get episodeByIdentity => {
        for (final item in episodes) episodeIdentity(item): item,
      };
}

class _SettingsUserStateStorage implements MediaLibraryUserStateStorage {
  _SettingsUserStateStorage(this.settings);
  final TypedSettings settings;
  @override
  Object get synchronizationIdentity => settings;
  @override
  Future<Map<String, Object?>> read() async {
    final value = settings.readRaw(SettingBoxKey.mediaLibraryUserStates);
    return value is Map<Object?, Object?>
        ? Map<String, Object?>.from(value)
        : <String, Object?>{};
  }

  @override
  Future<void> write(Map<String, Object?> value) =>
      settings.write(SettingBoxKey.mediaLibraryUserStates, value);
}

class _SettingsHistoryStorage implements PlaybackHistoryStorage {
  _SettingsHistoryStorage(this.settings);
  final TypedSettings settings;
  @override
  Object get synchronizationIdentity => settings;
  @override
  Future<List<Object?>> read() async {
    final value = settings.readRaw(SettingBoxKey.playbackHistory);
    return value is List<Object?> ? List<Object?>.from(value) : <Object?>[];
  }

  @override
  Future<void> write(List<Object?> records) =>
      settings.write(SettingBoxKey.playbackHistory, records);
}

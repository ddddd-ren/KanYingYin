import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:kanyingyin/modules/cloud/cloud_file_entry.dart';
import 'package:kanyingyin/modules/cloud/cloud_media_index_item.dart';
import 'package:kanyingyin/modules/cloud/cloud_media_tree.dart';
import 'package:kanyingyin/modules/cloud/cloud_source.dart';
import 'package:kanyingyin/modules/media/media_name_analysis.dart';
import 'package:kanyingyin/repositories/cloud_media_index_repository.dart';
import 'package:kanyingyin/repositories/cloud_episode_match_rule_repository.dart';
import 'package:kanyingyin/repositories/cloud_series_match_rule_repository.dart';
import 'package:kanyingyin/repositories/cloud_work_tmdb_repository.dart';
import 'package:kanyingyin/services/cloud/cloud_drive_client.dart';
import 'package:kanyingyin/services/cloud/cloud_background_work.dart';
import 'package:kanyingyin/services/cloud/cloud_episode_binding.dart';
import 'package:kanyingyin/services/cloud/cloud_episode_index_repair.dart';
import 'package:kanyingyin/services/cloud/cloud_media_path_parser.dart';
import 'package:kanyingyin/services/cloud/cloud_media_tree_resolver.dart';
import 'package:kanyingyin/services/cloud/cloud_remote_ref.dart';
import 'package:kanyingyin/services/cloud/cloud_series_identity_resolver.dart';
import 'package:kanyingyin/services/cloud/cloud_source_badge.dart';
import 'package:kanyingyin/services/cloud/cloud_subtitle_matcher.dart';
import 'package:kanyingyin/services/cloud/openlist/openlist_client.dart';
import 'package:kanyingyin/services/cloud/openlist_address.dart';
import 'package:kanyingyin/services/local_episode_parser.dart';
import 'package:kanyingyin/services/local_subtitle_matcher.dart';
import 'package:kanyingyin/services/local_video_file_types.dart';
import 'package:kanyingyin/services/subtitle_search_scope.dart';
import 'package:kanyingyin/services/tmdb/tmdb_episode_matcher.dart';
import 'package:kanyingyin/utils/logger.dart';
import 'package:path/path.dart' as p;
import 'package:synchronized/synchronized.dart';

class CloudScanCancellationToken {
  bool _cancelled = false;
  final _cancelledSignal = Completer<void>();
  Completer<void>? _resumeSignal;
  bool _paused = false;
  bool get isCancelled => _cancelled;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _cancelledSignal.complete();
    _signalResume();
  }

  void pause() {
    if (_cancelled) return;
    _paused = true;
    _resumeSignal ??= Completer<void>();
  }

  void resume() {
    _paused = false;
    _signalResume();
  }

  Future<bool> checkpoint() async {
    if (!_cancelled && CloudBackgroundWork.shared.streaming) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    while (!_cancelled) {
      if (_paused) {
        await (_resumeSignal ??= Completer<void>()).future;
      } else if (CloudBackgroundWork.shared.playbackPending
          case final pending?) {
        await Future.any([pending, _cancelledSignal.future]);
      } else {
        break;
      }
    }
    return !_cancelled;
  }

  void _signalResume() {
    final signal = _resumeSignal;
    _resumeSignal = null;
    if (signal != null && !signal.isCompleted) signal.complete();
  }
}

class CloudScanInProgressException implements Exception {
  const CloudScanInProgressException(this.sourceId);
  final String sourceId;
}

class CloudMediaScanProgress {
  const CloudMediaScanProgress(
      {required this.scanned, required this.currentPath});
  final int scanned;
  final String currentPath;
}

class CloudMediaScanResult {
  const CloudMediaScanResult({
    required this.scanned,
    required this.skipped,
    required this.failures,
    required this.failedPaths,
    required this.cancelled,
    this.videoCount = 0,
    this.indexChanged = false,
    this.filteredBySizeCount = 0,
    this.failureTypes = const {},
    this.minSizeBytes = 1024 * 1024,
    this.matchedSubtitleCount = 0,
    this.changes = const <CloudMediaIndexChange>[],
  });
  final int scanned;
  final int skipped;
  final int failures;
  final List<String> failedPaths;
  final bool cancelled;
  final int videoCount;
  final bool indexChanged;
  final int filteredBySizeCount;
  final Set<CloudDriveErrorType> failureTypes;
  final int minSizeBytes;
  final int matchedSubtitleCount;
  final List<CloudMediaIndexChange> changes;
}

enum CloudMediaIndexChangeKind { added, removed, updated, rematched, failed }

class CloudMediaIndexChange {
  const CloudMediaIndexChange({
    required this.kind,
    required this.path,
    this.before,
    this.after,
    this.message,
  });

  final CloudMediaIndexChangeKind kind;
  final String path;
  final CloudMediaIndexItem? before;
  final CloudMediaIndexItem? after;
  final String? message;
}

class CloudMediaIndexer {
  static const int _defaultMinRecognizedVideoSizeBytes = 1024 * 1024;
  static final Expando<Set<String>> _activeSourcesByStorage =
      Expando<Set<String>>();

  /// 局部入库也会记录根目录列表，只有目录树齐全时才能跳过启动扫描。
  static bool hasDirectoryCache(
      CloudSource source, CloudMediaIndexSnapshot snapshot) {
    final roots = [
      for (final root in source.remoteRoots) _normalizePath(root.path),
    ];
    final directories = snapshot.directoryEntries;
    if (roots.isEmpty ||
        !_sameStringSet(snapshot.indexedRoots, roots) ||
        !roots.every(directories.containsKey)) {
      return false;
    }
    for (final entries in directories.values) {
      for (final entry in entries) {
        if (entry.isDirectory && !directories.containsKey(entry.remotePath)) {
          return false;
        }
      }
    }
    return true;
  }

  // 两个挂载可能指向同一 115 账号，避免并行遍历。播放与其它网盘不占用此锁。
  static final _scan115Locks = Expando<Lock>();

  CloudMediaIndexer({
    required CloudMediaIndexRepository repository,
    CloudMediaPathParser? mediaPathParser,
    LocalEpisodeParser? episodeParser,
    CloudSeriesMatchRuleRepository? seriesMatchRuleRepository,
    CloudEpisodeMatchRuleRepository? episodeMatchRuleRepository,
    CloudWorkTmdbRepository? workTmdbRepository,
    CloudSeriesIdentityResolver? seriesIdentityResolver,
    CloudMediaTreeResolver? mediaTreeResolver,
    int Function()? minRecognizedVideoSizeBytesProvider,
    this.maxConcurrentDirectoryRequests = 3,
  })  : assert(maxConcurrentDirectoryRequests >= 2 &&
            maxConcurrentDirectoryRequests <= 4),
        _repository = repository,
        _mediaPathParser = mediaPathParser ?? CloudMediaPathParser(),
        _episodeParser = episodeParser ?? LocalEpisodeParser(),
        _seriesMatchRuleRepository = seriesMatchRuleRepository,
        _episodeMatchRuleRepository = episodeMatchRuleRepository,
        _workTmdbRepository = workTmdbRepository,
        _seriesIdentityResolver =
            seriesIdentityResolver ?? CloudSeriesIdentityResolver(),
        _mediaTreeResolver =
            mediaTreeResolver ?? const CloudMediaTreeResolver(),
        _minRecognizedVideoSizeBytesProvider =
            minRecognizedVideoSizeBytesProvider;

  final CloudMediaIndexRepository _repository;
  final CloudMediaPathParser _mediaPathParser;
  final LocalEpisodeParser _episodeParser;
  final CloudSeriesMatchRuleRepository? _seriesMatchRuleRepository;
  final CloudEpisodeMatchRuleRepository? _episodeMatchRuleRepository;
  final CloudWorkTmdbRepository? _workTmdbRepository;
  final CloudSeriesIdentityResolver _seriesIdentityResolver;
  final CloudMediaTreeResolver _mediaTreeResolver;
  final int Function()? _minRecognizedVideoSizeBytesProvider;
  final int maxConcurrentDirectoryRequests;

  Future<CloudMediaScanResult> scan({
    required CloudSource source,
    required CloudDriveClient client,
    CloudScanCancellationToken? cancellationToken,
    CloudRemoteRef? directory,
    bool protectOpenList = false,
    bool refreshOpenList = false,
    String? openListProvider,
    Future<void> Function()? verifyRoots,
    void Function(CloudMediaScanProgress progress)? onProgress,
  }) async {
    final activeSources =
        _activeSourcesByStorage[_repository.coordinationIdentity] ??=
            <String>{};
    if (!activeSources.add(source.id)) {
      throw CloudScanInProgressException(source.id);
    }
    final token = cancellationToken ?? CloudScanCancellationToken();
    try {
      final minSizeBytes = _minRecognizedVideoSizeBytesProvider?.call() ??
          _defaultMinRecognizedVideoSizeBytes;
      final serial = source.type == CloudSourceType.p115 ||
          source.type == CloudSourceType.openList &&
              (protectOpenList ||
                  source.openList115Roots.isNotEmpty ||
                  OpenListAddress.isLocal(source.baseUrl));
      Future<CloudMediaScanResult> run() async {
        final result = await _scan(
            source, client, token, onProgress, minSizeBytes, directory, serial,
            refreshOpenList: refreshOpenList,
            openListProvider: openListProvider);
        if (!result.cancelled &&
            openListProvider == null &&
            result.failures == 0 &&
            await token.checkpoint()) {
          await verifyRoots?.call();
        }
        return result;
      }

      if (!serial) return await run();
      final lock = _scan115Locks[_repository.coordinationIdentity] ??= Lock();
      const cancelled = CloudMediaScanResult(
          scanned: 0,
          skipped: 0,
          failures: 0,
          failedPaths: [],
          cancelled: true);
      var started = false;
      final pending = lock.synchronized(() async {
        if (token.isCancelled) return cancelled;
        started = true;
        return run();
      });
      // 等待扫描时可立即取消。已经开始的请求须安全结束后才能释放客户端。
      return await Future.any([
        pending,
        token._cancelledSignal.future.then((_) async {
          if (started) return pending;
          return cancelled;
        })
      ]);
    } finally {
      activeSources.remove(source.id);
    }
  }

  Future<CloudMediaScanResult> _scan(
    CloudSource source,
    CloudDriveClient client,
    CloudScanCancellationToken token,
    void Function(CloudMediaScanProgress progress)? onProgress,
    int minSizeBytes,
    CloudRemoteRef? directory,
    bool serial, {
    required bool refreshOpenList,
    required String? openListProvider,
  }) async {
    final previous = await _repository.snapshot(source.id);
    final rootRefs = source.remoteRoots
        .map((root) => CloudRemoteRef(
              id: root.id,
              path: _normalizePath(root.path),
            ))
        .toList(growable: false);
    final roots = rootRefs.map((root) => root.path).toList(growable: false);
    if (directory != null &&
        (source.type != CloudSourceType.openList ||
            directory.id != directory.path ||
            _normalizePath(directory.path) != directory.path ||
            !_isSafeEntryPath(directory.path, directory.path, roots))) {
      throw const CloudDriveException(CloudDriveErrorType.notFound);
    }
    // 同一 OpenList 可能挂载多个网盘。只枚举选中的根目录，保存时仍保留完整配置。
    if (openListProvider != null &&
        (source.type != CloudSourceType.openList || directory != null)) {
      throw const CloudDriveException(CloudDriveErrorType.notFound);
    }
    final matchesProvider = openListProvider == null
        ? null
        : source.providerPathMatcher(openListProvider);
    bool inMount(String path) => matchesProvider?.call(path) ?? true;
    final selected = directory != null
        ? [directory]
        : openListProvider == null
            ? rootRefs
            : rootRefs
                .where((root) => inMount(root.path))
                .toList(growable: false);
    if (openListProvider != null && selected.isEmpty) {
      throw const CloudDriveException(CloudDriveErrorType.notFound);
    }
    final scanRoots = selected.map((root) => root.path).toList(growable: false);
    final subtitleRoots = directory == null ? scanRoots : roots;
    final queue = Queue<CloudRemoteRef>.from(selected);
    final queued = <String>{
      for (final root in selected) '${root.id}|${root.path}',
    };
    final directoryEntries = <String, List<CloudFileEntry>>{};
    final fingerprints = <String, String>{};
    final failedPaths = <String>[];
    final failureTypes = <CloudDriveErrorType>{};
    final filteredPaths = <String>{};
    var scanned = 0;
    var skipped = 0;
    final hasCachedPathsOutsideRoots = previous.directoryEntries.keys
            .any((path) => !_pathWithinRoots(path, roots)) ||
        previous.items.any((item) => !_pathWithinRoots(item.remotePath, roots));
    final recognitionStale =
        previous.items.any((item) => item.needsRecognitionRefresh);
    var changed = recognitionStale ||
        previous.directoryEntries.isEmpty ||
        !_sameStringSet(previous.indexedRoots, roots) ||
        hasCachedPathsOutsideRoots;

    final batchSize = serial ? 1 : maxConcurrentDirectoryRequests;
    while (queue.isNotEmpty && await token.checkpoint()) {
      if (serial && (scanned > 0 || failedPaths.isNotEmpty)) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
        if (!await token.checkpoint()) break;
      }
      final batch = <CloudRemoteRef>[];
      while (queue.isNotEmpty && batch.length < batchSize) {
        batch.add(queue.removeFirst());
      }
      final results = await Future.wait(batch.map((reference) async {
        try {
          return _DirectoryResult(
            reference,
            refreshOpenList && client is OpenListClient
                ? await client.listDirectory(reference, refresh: true)
                : await client.listDirectory(reference),
          );
        } on CloudDriveException catch (error) {
          if (error.type == CloudDriveErrorType.rateLimited) rethrow;
          return _DirectoryResult(reference, null, error.type);
        } on Object {
          return _DirectoryResult(reference, null);
        }
      }));
      if (!await token.checkpoint()) break;
      for (final result in results) {
        onProgress?.call(CloudMediaScanProgress(
          scanned: scanned,
          currentPath: result.reference.path,
        ));
        if (result.entries == null) {
          failedPaths.add(result.reference.path);
          if (result.errorType != null) failureTypes.add(result.errorType!);
          _copyCachedSubtree(
            result.reference.path,
            previous,
            directoryEntries,
            fingerprints,
            minSizeBytes,
          );
          continue;
        }
        scanned++;
        final entries = <CloudFileEntry>[];
        for (final entry in result.entries!) {
          final normalizedPath = _normalizePath(entry.remotePath);
          if (!_isSafeEntryPath(entry.remotePath, normalizedPath, scanRoots)) {
            failedPaths.add(entry.remotePath);
            changed = true;
            continue;
          }
          if (!entry.isDirectory && !inMount(normalizedPath)) continue;
          if (!entry.isDirectory &&
              LocalVideoFileTypes.isVideoPath(entry.name) &&
              !LocalVideoFileTypes.isRecognizedVideoSize(entry.size,
                  minSizeBytes: minSizeBytes)) {
            filteredPaths.add(normalizedPath);
          }
          entries.add(CloudFileEntry(
            id: entry.id,
            remotePath: normalizedPath,
            name: entry.name,
            size: entry.size,
            modifiedAt: entry.modifiedAt,
            isDirectory: entry.isDirectory,
          ));
        }
        final directoryPath = result.reference.path;
        final fingerprint = _fingerprint(directoryPath, entries, minSizeBytes);
        fingerprints[directoryPath] = fingerprint;
        if (previous.fingerprints[directoryPath] == fingerprint) {
          skipped++;
        } else {
          changed = true;
        }
        directoryEntries[directoryPath] = List<CloudFileEntry>.from(entries);
        for (final entry in entries) {
          final path = _normalizePath(entry.remotePath);
          if (entry.isDirectory && inMount(path)) {
            final key = '${entry.id}|$path';
            if (queued.add(key)) {
              queue.add(CloudRemoteRef(id: entry.id, path: path));
            }
          }
        }
      }
    }

    if (!await token.checkpoint()) {
      return CloudMediaScanResult(
        scanned: scanned,
        filteredBySizeCount: filteredPaths.length,
        failureTypes: Set.unmodifiable(failureTypes),
        minSizeBytes: minSizeBytes,
        skipped: skipped,
        failures: failedPaths.length,
        failedPaths: failedPaths,
        cancelled: true,
        videoCount: previous.items
            .where((item) => LocalVideoFileTypes.isRecognizedVideoSize(
                item.size,
                minSizeBytes: minSizeBytes))
            .length,
        matchedSubtitleCount: previous.items
            .where((item) => LocalVideoFileTypes.isRecognizedVideoSize(
                item.size,
                minSizeBytes: minSizeBytes))
            .fold<int>(
              0,
              (total, item) => total + item.subtitlePaths.length,
            ),
      );
    }
    final allEntries = <String, CloudFileEntry>{};
    for (final entries in directoryEntries.values) {
      for (final entry in entries) {
        if (!entry.isDirectory) {
          allEntries[_normalizePath(entry.remotePath)] = entry;
        }
      }
    }
    final videos = <CloudFileEntry>[];
    final subtitles = CloudSubtitleIndex();
    final videosByDirectory = <String, List<CloudFileEntry>>{};
    for (final entry in allEntries.values) {
      if (LocalVideoFileTypes.isRecognizedVideo(
        entry.name,
        size: entry.size,
        minSizeBytes: minSizeBytes,
      )) {
        videos.add(entry);
        final dir = _normalizePath(p.posix.dirname(entry.remotePath));
        (videosByDirectory[dir] ??= []).add(entry);
      } else if (LocalSubtitleMatcher.isSupportedSubtitlePath(entry.name)) {
        subtitles.add(entry);
      }
    }
    final scopes = <String, SubtitleSearchScope>{};
    SubtitleSearchScope scopeFor(String dir) => scopes.putIfAbsent(
          dir,
          () => CloudSubtitleIndex.scopeForRoots(subtitleRoots, dir),
        );
    if (directory != null) {
      // 局部刷新只读同一来源上级的旧快照，不额外发起网盘请求。
      final ancestors = {
        for (final dir in videosByDirectory.keys)
          for (final path in scopeFor(dir).directories.skip(1))
            if (!_pathWithinRoots(path, scanRoots)) path,
      };
      for (final path in ancestors) {
        for (final entry
            in previous.directoryEntries[path] ?? const <CloudFileEntry>[]) {
          if (!entry.isDirectory) {
            subtitles.add(entry);
          } else if (CloudSubtitleMatcher.isFolder(entry.name) &&
              !_pathWithinRoots(entry.remotePath, scanRoots)) {
            previous.directoryEntries[entry.remotePath]?.forEach(subtitles.add);
          }
        }
      }
    }
    final matchers = <String, CloudSubtitleMatcher?>{};
    List<CloudRemoteRef> matchSubtitles(String dir, String path) {
      final files = videosByDirectory[dir];
      if (files == null) return const [];
      final matcher = matchers.putIfAbsent(
          dir,
          () =>
              subtitles.matcher(files, scopeFor(dir), parser: _episodeParser));
      return matcher?.match(path) ?? const [];
    }

    if (!changed && failedPaths.isEmpty) {
      // 季度目录和人工规则可能晚于文件指纹入库。只核对本轮扫描范围。
      final scoped = previous.items
          .where((item) =>
              _pathWithinRoots(item.remotePath, scanRoots) &&
              inMount(item.remotePath) &&
              LocalVideoFileTypes.isRecognizedVideoSize(item.size,
                  minSizeBytes: minSizeBytes))
          .toList(growable: false);
      final repair = await CloudEpisodeIndexRepair.load(
        sourceId: source.id,
        items: scoped,
        ruleRepository: _episodeMatchRuleRepository,
        workRepository: _workTmdbRepository,
      );
      final repairs = {...repair.repairs(scoped)};
      // 旧索引可能漏了上级字幕，或把同盘的其他片段误当作单电影字幕。
      for (final item in scoped) {
        final dir = p.posix.dirname(item.remotePath);
        final refs = matchSubtitles(dir, item.remotePath);
        if (refs.length == item.subtitleRefs.length &&
            refs
                .asMap()
                .entries
                .every((e) => e.value == item.subtitleRefs[e.key])) {
          continue;
        }
        repairs[item.remotePath] =
            (repairs[item.remotePath] ?? item).copyWith(subtitleRefs: refs);
      }
      final saved = repairs.isNotEmpty &&
          await repair.save(_repository, scoped, repairs,
              isCurrent: () => !token.isCancelled);
      return CloudMediaScanResult(
        scanned: scanned,
        filteredBySizeCount: filteredPaths.length,
        failureTypes: Set.unmodifiable(failureTypes),
        minSizeBytes: minSizeBytes,
        skipped: skipped,
        failures: 0,
        failedPaths: const <String>[],
        cancelled: token.isCancelled,
        indexChanged: saved,
        changes: saved
            ? _buildChanges(
                scoped,
                scoped.map((item) => repairs[item.remotePath] ?? item),
                const [])
            : const [],
        videoCount: previous.items
            .where((item) => LocalVideoFileTypes.isRecognizedVideoSize(
                item.size,
                minSizeBytes: minSizeBytes))
            .length,
        matchedSubtitleCount: previous.items
            .where((item) => LocalVideoFileTypes.isRecognizedVideoSize(
                item.size,
                minSizeBytes: minSizeBytes))
            .fold<int>(
              0,
              (total, item) =>
                  total +
                  (saved ? repairs[item.remotePath] ?? item : item)
                      .subtitlePaths
                      .length,
            ),
      );
    }
    final tree = _mediaTreeResolver.resolve(
      sourceId: source.id,
      configuredRoots: scanRoots,
      directoryEntries: directoryEntries,
      minSizeBytes: minSizeBytes,
    );
    final episodesByPath =
        <String, ({CloudWorkIdentity work, CloudEpisodeIdentity episode})>{
      for (final work in tree.works)
        for (final season in work.seasons)
          for (final episode in season.episodes)
            _normalizePath(episode.entry.remotePath): (
              work: work,
              episode: episode,
            ),
    };
    final standaloneWorksByPath = <String, CloudWorkIdentity>{
      for (final work in tree.works)
        for (final video in work.standaloneVideos)
          _normalizePath(video.remotePath): work,
    };
    final excludedPaths = <String>{
      ...tree.ignored.map((entry) => _normalizePath(entry.remotePath)),
    };
    final previousByPath = {
      for (final item in previous.items) _normalizePath(item.remotePath): item
    };
    final items = <String, CloudMediaIndexItem>{};
    for (final entry in videos) {
      final normalizedPath = _normalizePath(entry.remotePath);
      if (excludedPaths.contains(normalizedPath)) continue;
      final pathMatch = _mediaPathParser.parse(entry.remotePath);
      if (pathMatch.hasSeasonConflict) {
        AppLogger().w(
          '网盘剧集季号冲突，保留原名待确认：${entry.remotePath} '
          '文件名=${pathMatch.seasonNumber} '
          '文件夹=${pathMatch.folderSeasonNumber}',
        );
      }
      final directory = _normalizePath(p.posix.dirname(entry.remotePath));
      final subtitleRefs = matchSubtitles(directory, entry.remotePath);
      // 分类目录里唯一的纯集号文件缺少作品身份，保留原文件入口和同名字幕。
      final looseEpisode = pathMatch.seriesName == null &&
          pathMatch.seasonNumber == null &&
          pathMatch.episodeNumber != null &&
          videosByDirectory[directory]!.length == 1 &&
          CloudMediaPathParser.isGenericDirectory(p.posix.basename(directory));
      final resolvedEpisode =
          looseEpisode ? null : episodesByPath[normalizedPath];
      final standaloneWork =
          looseEpisode ? null : standaloneWorksByPath[normalizedPath];
      final sharedAnalysis = _mediaTreeResolver.nameAnalyzer.analyze(
        entry.name,
        isDirectory: false,
      );
      final trustStandaloneWork = standaloneWork != null &&
          sharedAnalysis.role != MediaNodeRole.episode;
      final resolvedWork = resolvedEpisode?.work ??
          (pathMatch.isEpisode && !trustStandaloneWork ? null : standaloneWork);
      final episodeIdentity = resolvedEpisode?.episode;
      final hasEpisodeEvidence = episodeIdentity != null ||
          (pathMatch.isEpisode && !trustStandaloneWork);
      final isSpecial = !trustStandaloneWork &&
          (episodeIdentity?.seasonNumber == 0 ||
              pathMatch.seasonNumber == 0 ||
              TmdbEpisodeMatcher.isSpecial(entry.remotePath));
      final standaloneReleaseTags =
          standaloneWork?.releaseTagsFor(entry) ?? const MediaReleaseTags();
      items[normalizedPath] = CloudMediaIndexItem(
        sourceId: source.id,
        remoteId: entry.id,
        remotePath: normalizedPath,
        name: entry.name,
        remoteName: entry.name,
        displayName: pathMatch.hasSeasonConflict
            ? entry.name
            : episodeIdentity?.displayName ?? entry.name,
        workKey: resolvedWork?.workKey,
        workRootId: resolvedWork?.root.id,
        workRootPath: resolvedWork?.root.remotePath,
        size: entry.size,
        modifiedAt: entry.modifiedAt,
        seriesName: resolvedWork?.displayTitle ??
            _seriesName(entry.name, pathMatch.seriesName),
        seasonNumber: isSpecial
            ? 0
            : episodeIdentity?.seasonNumber ??
                (trustStandaloneWork ? null : pathMatch.seasonNumber),
        episodeNumber: isSpecial
            ? episodeIdentity?.episodeNumber
            : episodeIdentity?.episodeNumber ??
                (trustStandaloneWork || looseEpisode
                    ? null
                    : pathMatch.episodeNumber),
        episodeMatchPending: pathMatch.hasSeasonConflict ||
            (isSpecial && episodeIdentity?.episodeNumber == null),
        absoluteEpisodeNumber: resolvedWork?.usesAbsoluteNumbers == true
            ? episodeIdentity?.episodeNumber
            : null,
        mediaType: isSpecial
            ? CloudMediaType.special
            : hasEpisodeEvidence
                ? CloudMediaType.episode
                : CloudMediaType.movie,
        subtitlePaths: subtitleRefs.map((reference) => reference.path).toList(),
        subtitleRefs: subtitleRefs,
        recognitionVersion: CloudMediaIndexItem.currentRecognitionVersion,
        releaseTags: episodeIdentity?.releaseTags ?? standaloneReleaseTags,
      );
    }
    for (final path in items.keys.toList()) {
      final old = previousByPath[path];
      final current = items[path]!;
      if (old == null ||
          old.remoteId != current.remoteId ||
          old.remotePath != current.remotePath) {
        continue;
      }
      if (old.hasSavedMatch) {
        items[path] = old.withScannedFile(current);
        continue;
      }
      if (current.absoluteEpisodeNumber != null &&
          current.workKey != old.workKey) {
        continue;
      }
      final keepSeason = current.absoluteEpisodeNumber != null &&
          old.absoluteEpisodeNumber == current.absoluteEpisodeNumber;
      final base = keepSeason
          ? current.withEpisodeMapping(
              seasonNumber: old.seasonNumber,
              episodeNumber: old.episodeNumber,
              absoluteEpisodeNumber: old.absoluteEpisodeNumber,
              keepOriginal:
                  old.episodeNumber == null || old.episodeMatchPending,
              manualEpisodeOverride: old.manualEpisodeOverride,
              episodeMatchPending: old.episodeMatchPending,
            )
          : current;
      items[path] = base.copyWith(
        displayName: keepSeason ? old.displayName : null,
        tmdbId: old.tmdbId,
        tmdbTitle: old.tmdbTitle,
        tmdbOriginalTitle: old.tmdbOriginalTitle,
        tmdbOverview: old.tmdbOverview,
        tmdbRating: old.tmdbRating,
        tmdbPosterUrl: old.tmdbPosterUrl,
        tmdbBackdropUrl: old.tmdbBackdropUrl,
        posterCachePath: old.posterCachePath,
        tmdbGenres: old.tmdbGenres,
      );
    }
    final rules = await _seriesMatchRuleRepository?.getBySource(source.id);
    final scannedPaths = {
      for (final path in items.keys)
        if (!_pathWithinRoots(path, failedPaths)) path,
    };
    var hasEpisodeRepairs = false;
    var cancelledBeforeWrite = false;
    Future<Map<String, CloudMediaIndexItem>?> resolveScanMatches(
        List<CloudMediaIndexItem> merged) async {
      // 只处理本次成功读取的文件，不把缓存回填的失败子树或其他挂载卷入联动。
      final scoped =
          merged.where((file) => scannedPaths.contains(file.remotePath));
      final repair = await CloudEpisodeIndexRepair.load(
        sourceId: source.id,
        items: scoped,
        ruleRepository: _episodeMatchRuleRepository,
        workRepository: _workTmdbRepository,
      );
      if (token.isCancelled) {
        cancelledBeforeWrite = true;
        return null;
      }
      final episodeRepairs = repair.repairs(scoped.map((file) {
        final old = previousByPath[file.remotePath];
        if (!file.hasSavedMatch &&
            old != null &&
            old.remoteId == file.remoteId &&
            old.remotePath == file.remotePath &&
            repair.isExcluded(old)) {
          return old.withScannedFile(file);
        }
        return file;
      }));
      hasEpisodeRepairs = episodeRepairs.isNotEmpty;
      items.addEntries(merged.map((file) => MapEntry(file.remotePath, file)));
      items.addAll(episodeRepairs);
      // 先恢复逐文件选择和排除项，再让系列规则处理尚未匹配的文件。
      if (rules == null || rules.isEmpty) return episodeRepairs;
      final updates = {...episodeRepairs};
      final rulesByKey = {
        for (final rule in rules) rule.stableKey: rule,
      };
      final byRule = <String, List<CloudMediaIndexItem>>{};
      for (final entry in videos) {
        final identity = _seriesIdentityResolver.resolve(
          sourceId: source.id,
          remotePath: entry.remotePath,
          size: entry.size,
          minSizeBytes: minSizeBytes,
        );
        final rule = identity == null ? null : rulesByKey[identity.stableKey];
        final path = _normalizePath(entry.remotePath);
        final item = items[path];
        if (rule == null ||
            item == null ||
            !scannedPaths.contains(path) ||
            item.hasSavedMatch ||
            !rule.accepts(entry.remotePath)) {
          continue;
        }
        final metadata = rule.metadata;
        if (item.absoluteEpisodeNumber != null) {
          final titles = episodesByPath[path]!
              .work
              .titleCandidates
              .map(CloudSeriesIdentityResolver.normalizeSeriesName)
              .toSet();
          if (![metadata.title, metadata.originalTitle, ...metadata.aliases]
              .whereType<String>()
              .map(CloudSeriesIdentityResolver.normalizeSeriesName)
              .any(titles.contains)) {
            continue;
          }
        }
        (byRule[rule.stableKey] ??= []).add(item);
      }
      for (final batch in byRule.entries) {
        final rule = rulesByKey[batch.key]!;
        for (final item in CloudEpisodeBinding.sync(
            batch.value, rule.metadata, rule.posterCachePath)) {
          items[item.remotePath] = item;
          updates[item.remotePath] = item;
        }
      }
      return updates;
    }

    if (directory != null ||
        openListProvider != null ||
        failedPaths.isNotEmpty) {
      // 旧索引可能没有目录缓存。只替换成功读取的范围，保留其余视频和手动匹配。
      bool retain(String path) =>
          _pathWithinRoots(path, roots) &&
          (!_pathWithinRoots(path, scanRoots) ||
              !inMount(path) ||
              _pathWithinRoots(path, failedPaths));
      for (final old in previous.items) {
        final path = _normalizePath(old.remotePath);
        if (retain(path)) items[path] = old;
      }
      for (final entry in previous.directoryEntries.entries) {
        if (retain(entry.key)) directoryEntries[entry.key] = entry.value;
      }
      for (final entry in previous.fingerprints.entries) {
        if (retain(entry.key)) fingerprints[entry.key] = entry.value;
      }
    }
    final visible = items.values.where((item) =>
        LocalVideoFileTypes.isRecognizedVideoSize(item.size,
            minSizeBytes: minSizeBytes));
    final visibleCount = visible.length;
    final matchedSubtitleCount = visible.fold<int>(
        0, (total, item) => total + item.subtitlePaths.length);
    for (final old in previous.items) {
      final path = _normalizePath(old.remotePath);
      final current = allEntries[path];
      if (current != null &&
          current.id == old.remoteId &&
          LocalVideoFileTypes.isVideoPath(current.name) &&
          !LocalVideoFileTypes.isRecognizedVideoSize(current.size,
              minSizeBytes: minSizeBytes)) {
        items[path] =
            old.copyWith(size: current.size, modifiedAt: current.modifiedAt);
      }
    }
    CloudMediaScanResult cancelledResult() => CloudMediaScanResult(
          scanned: scanned,
          skipped: skipped,
          failures: failedPaths.length,
          failedPaths: failedPaths,
          cancelled: true,
          videoCount: previous.items.length,
          matchedSubtitleCount: previous.items.fold<int>(
            0,
            (total, item) => total + item.subtitlePaths.length,
          ),
          filteredBySizeCount: filteredPaths.length,
          failureTypes: Set.unmodifiable(failureTypes),
          minSizeBytes: minSizeBytes,
        );
    if (!await token.checkpoint()) return cancelledResult();
    if (changed || failedPaths.isNotEmpty) {
      await _repository.replaceSource(
        source.id,
        items.values.toList(),
        fingerprints,
        directoryEntries,
        roots,
        scanBaseline: previous.items,
        resolveScanMatches: resolveScanMatches,
      );
      if (cancelledBeforeWrite) return cancelledResult();
    }
    final changes = _buildChanges(previous.items, items.values, failedPaths);
    return CloudMediaScanResult(
      scanned: scanned,
      filteredBySizeCount: filteredPaths.length,
      failureTypes: Set.unmodifiable(failureTypes),
      minSizeBytes: minSizeBytes,
      skipped: skipped,
      failures: failedPaths.length,
      failedPaths: failedPaths,
      cancelled: false,
      videoCount: visibleCount,
      indexChanged: changed || hasEpisodeRepairs,
      matchedSubtitleCount: matchedSubtitleCount,
      changes: List<CloudMediaIndexChange>.unmodifiable(changes),
    );
  }

  List<CloudMediaIndexChange> _buildChanges(
    Iterable<CloudMediaIndexItem> previous,
    Iterable<CloudMediaIndexItem> current,
    Iterable<String> failedPaths,
  ) {
    final oldByPath = <String, CloudMediaIndexItem>{
      for (final item in previous) _normalizePath(item.remotePath): item,
    };
    final currentByPath = <String, CloudMediaIndexItem>{
      for (final item in current) _normalizePath(item.remotePath): item,
    };
    final changes = <CloudMediaIndexChange>[];
    for (final entry in currentByPath.entries) {
      final old = oldByPath[entry.key];
      final item = entry.value;
      if (old == null) {
        changes.add(CloudMediaIndexChange(
          kind: CloudMediaIndexChangeKind.added,
          path: item.remotePath,
          after: item,
        ));
      } else if (old.remoteId != item.remoteId ||
          old.tmdbId != item.tmdbId ||
          old.tmdbTitle != item.tmdbTitle ||
          old.tmdbOverview != item.tmdbOverview ||
          old.mediaType != item.mediaType ||
          old.seriesName != item.seriesName ||
          old.seasonNumber != item.seasonNumber ||
          old.episodeNumber != item.episodeNumber) {
        changes.add(CloudMediaIndexChange(
          kind: old.tmdbId != item.tmdbId && old.tmdbId != null
              ? CloudMediaIndexChangeKind.rematched
              : CloudMediaIndexChangeKind.updated,
          path: item.remotePath,
          before: old,
          after: item,
        ));
      } else if (old.size != item.size ||
          old.modifiedAt != item.modifiedAt ||
          old.subtitlePaths.join('|') != item.subtitlePaths.join('|')) {
        changes.add(CloudMediaIndexChange(
          kind: CloudMediaIndexChangeKind.updated,
          path: item.remotePath,
          before: old,
          after: item,
        ));
      }
    }
    for (final entry in oldByPath.entries) {
      if (currentByPath.containsKey(entry.key)) continue;
      changes.add(CloudMediaIndexChange(
        kind: CloudMediaIndexChangeKind.removed,
        path: entry.value.remotePath,
        before: entry.value,
      ));
    }
    for (final path in failedPaths) {
      changes.add(CloudMediaIndexChange(
        kind: CloudMediaIndexChangeKind.failed,
        path: path,
        message: '目录读取失败，已保留原有索引',
      ));
    }
    return changes;
  }

  static String _seriesName(String fileName, String? parsed) {
    final value = parsed?.trim().isNotEmpty == true
        ? parsed!.trim()
        : p.basenameWithoutExtension(fileName);
    return value
        .replaceAll(
          RegExp(
              r'[\s._-]+(?:ova|oad|sp|special|nced|ncop|特别篇|番外)(?:[\s._-]*\d+)?$',
              caseSensitive: false),
          '',
        )
        .trim();
  }

  static String _fingerprint(
    String path,
    List<CloudFileEntry> entries,
    int minSizeBytes,
  ) {
    final children = entries
        .map((entry) => <String, Object?>{
              'id': entry.id,
              'name': entry.name,
              'remotePath': _normalizePath(entry.remotePath),
              'isDirectory': entry.isDirectory,
              'size': entry.size,
              'modifiedAt': entry.modifiedAt?.toUtc().toIso8601String() ?? '',
            })
        .map((value) => (value: value, encoded: jsonEncode(value)))
        .toList()
      ..sort((a, b) => a.encoded.compareTo(b.encoded));
    return sha256
        .convert(utf8.encode(jsonEncode(<String, Object?>{
          'path': _normalizePath(path),
          'minSizeBytes': minSizeBytes,
          'children': children.map((child) => child.value).toList(),
        })))
        .toString();
  }

  static void _copyCachedSubtree(
    String directory,
    CloudMediaIndexSnapshot previous,
    Map<String, List<CloudFileEntry>> directoryEntries,
    Map<String, String> fingerprints,
    int minSizeBytes,
  ) {
    final normalized = _normalizePath(directory);
    final prefix = normalized == '/' ? '/' : '$normalized/';
    for (final entry in previous.directoryEntries.entries) {
      if (entry.key == normalized || entry.key.startsWith(prefix)) {
        directoryEntries[entry.key] = List<CloudFileEntry>.from(entry.value);
      }
    }
    for (final entry in previous.fingerprints.entries) {
      if (entry.key == normalized || entry.key.startsWith(prefix)) {
        final cachedEntries = previous.directoryEntries[entry.key];
        fingerprints[entry.key] = cachedEntries == null
            ? entry.value
            : _fingerprint(entry.key, cachedEntries, minSizeBytes);
      }
    }
  }

  static String _normalizePath(String value) {
    final normalized = p.posix.normalize(value.replaceAll('\\', '/'));
    return normalized.startsWith('/') ? normalized : '/$normalized';
  }

  static bool _isSafeEntryPath(
    String rawPath,
    String normalizedPath,
    List<String> roots,
  ) {
    final slashPath = rawPath.replaceAll('\\', '/');
    if (!slashPath.startsWith('/') || slashPath.split('/').contains('..')) {
      return false;
    }
    return _pathWithinRoots(normalizedPath, roots);
  }

  static bool _pathWithinRoots(String path, List<String> roots) => roots.any(
        (root) => root == '/' || path == root || path.startsWith('$root/'),
      );

  static bool _sameStringSet(List<String> first, List<String> second) {
    if (first.length != second.length) return false;
    final values = first.toSet();
    return values.length == second.length && second.every(values.contains);
  }
}

class _DirectoryResult {
  const _DirectoryResult(this.reference, this.entries, [this.errorType]);
  final CloudRemoteRef reference;
  final List<CloudFileEntry>? entries;
  final CloudDriveErrorType? errorType;
}

import 'dart:io';

import 'package:kanyingyin/modules/local/local_media_index_item.dart';
import 'package:kanyingyin/repositories/local_media_index_repository.dart';
import 'package:kanyingyin/services/local_episode_parser.dart';
import 'package:kanyingyin/services/local_subtitle_matcher.dart';
import 'package:kanyingyin/utils/logger.dart';
import 'package:path/path.dart' as p;

class LocalMediaIndexMetadataRefreshResult {
  final int checkedCount;
  final int refreshedCount;
  final int skippedCount;

  const LocalMediaIndexMetadataRefreshResult({
    required this.checkedCount,
    required this.refreshedCount,
    required this.skippedCount,
  });
}

typedef LocalMediaIndexMetadataRefreshCancelChecker = bool Function();
typedef LocalMediaIndexMetadataProgress = void Function(
    int current, int total, String fileName);

class LocalMediaIndexMetadataRefresher {
  LocalMediaIndexMetadataRefresher({
    LocalEpisodeParser? episodeParser,
    LocalSubtitleMatcher? subtitleMatcher,
  })  : _episodeParser = episodeParser ?? LocalEpisodeParser(),
        _subtitleMatcher = subtitleMatcher ?? LocalSubtitleMatcher();

  final LocalEpisodeParser _episodeParser;
  final LocalSubtitleMatcher _subtitleMatcher;

  bool needsRefresh(LocalMediaIndexItem item) {
    return !item.hasCurrentDerivedMetadata;
  }

  Future<LocalMediaIndexItem> refreshItem(
    LocalMediaIndexItem item, {
    DateTime? indexedAt,
    LocalSubtitleScanSession? scanSession,
  }) async {
    if (!needsRefresh(item)) return item;

    final parsedInfo =
        item.manualOverride ? null : _episodeParser.parse(item.path);
    final preserveMapping = !item.canAutoScrapeTmdb ||
        item.episodeMatchPending ||
        item.episodeRecognitionVersion >=
                LocalMediaIndexItem.currentEpisodeRecognitionVersion &&
            item.episodeNumber != null;
    final subtitlePath = await _subtitleMatcher.findForVideo(
      item.path,
      scanSession:
          scanSession ?? LocalSubtitleScanSession(sourcePath: item.sourcePath),
    );
    return LocalMediaIndexItem(
      path: item.path,
      name: item.name,
      parentPath: item.parentPath,
      sourcePath: item.sourcePath,
      size: item.size,
      modified: item.modified,
      cover: item.cover,
      subtitlePath: subtitlePath ?? item.subtitlePath,
      durationMillis: item.durationMillis,
      videoWidth: item.videoWidth,
      videoHeight: item.videoHeight,
      seriesName: preserveMapping
          ? _manualSeriesNameFor(item)
          : _autoSeriesNameFor(item, parsedInfo?.seriesName),
      seasonNumber:
          preserveMapping ? item.seasonNumber : parsedInfo?.seasonNumber,
      episodeNumber:
          preserveMapping ? item.episodeNumber : parsedInfo?.episodeNumber,
      episodeTitle:
          preserveMapping ? item.episodeTitle : parsedInfo?.episodeTitle,
      releaseGroup: item.manualOverride
          ? item.releaseGroup
          : parsedInfo?.releaseGroup ?? item.releaseGroup,
      resolution: item.manualOverride
          ? item.resolution
          : parsedInfo?.resolution ?? item.resolution,
      source:
          item.manualOverride ? item.source : parsedInfo?.source ?? item.source,
      codec: item.manualOverride ? item.codec : parsedInfo?.codec ?? item.codec,
      originalNames: item.originalNames,
      tmdb: item.tmdb,
      tmdbIdentity: item.tmdbIdentity,
      titleLocked: item.titleLocked,
      posterLocked: item.posterLocked,
      overviewLocked: item.overviewLocked,
      scrapeStatus: item.scrapeStatus,
      tmdbMatchOrigin: item.tmdbMatchOrigin,
      tmdbRuleVersion: item.tmdbRuleVersion,
      manualOverride: item.manualOverride,
      episodeLinkDisabled: item.episodeLinkDisabled,
      episodeRecognitionVersion: item.episodeRecognitionVersion,
      episodeMatchPending: item.episodeMatchPending,
      pathFingerprint: item.pathFingerprint,
      derivedMetadataVersion: LocalMediaIndexItem.currentDerivedMetadataVersion,
      indexedAt: indexedAt ?? item.indexedAt,
    );
  }

  Future<LocalMediaIndexMetadataRefreshResult> refreshRepository(
    ILocalMediaIndexRepository repository, {
    LocalMediaIndexMetadataRefreshCancelChecker? isCancelled,
    LocalMediaIndexMetadataProgress? onProgress,
  }) async {
    bool cancelled() => isCancelled?.call() ?? false;
    if (cancelled()) {
      return const LocalMediaIndexMetadataRefreshResult(
        checkedCount: 0,
        refreshedCount: 0,
        skippedCount: 0,
      );
    }
    final items = repository.getAll();
    final stale = items
        .where((item) => item.location.isFile && needsRefresh(item))
        .toList(growable: false);
    final staleSources = stale.map((item) => item.sourceLocation).toSet();
    // 首次异步读盘前固定来源版本，期间被移除的来源不会被旧任务写回。
    final snapshots = [
      for (final source in staleSources) repository.captureSource(source),
    ];
    var refreshedCount = 0;
    var skippedCount = 0;
    var current = 0;
    final updates = <LocalMediaSourceSnapshot, List<LocalMediaIndexItem>>{};
    final changedCounts = <LocalMediaSourceSnapshot, int>{};
    for (final snapshot in snapshots) {
      if (cancelled()) break;
      final scanSession =
          LocalSubtitleScanSession(sourcePath: snapshot.location.value);
      for (var i = 0; i < snapshot.items.length; i++) {
        final item = snapshot.items[i];
        if (!item.location.isFile || !needsRefresh(item)) continue;
        if (cancelled()) break;
        onProgress?.call(++current, stale.length, item.name);
        if (cancelled()) break;
        try {
          if (!await File(item.path).exists()) {
            skippedCount++;
            continue;
          }
          if (cancelled()) break;
          final refreshed = await refreshItem(item,
              indexedAt: DateTime.now(), scanSession: scanSession);
          if (cancelled()) break;
          final next = updates.putIfAbsent(snapshot, snapshot.items.toList);
          next[i] = refreshed;
          changedCounts[snapshot] = (changedCounts[snapshot] ?? 0) + 1;
        } catch (e, stackTrace) {
          skippedCount++;
          AppLogger().w(
            'LocalMediaIndexMetadataRefresher: failed to refresh ${item.path}',
            error: e,
            stackTrace: stackTrace,
          );
        }
      }
    }
    for (final entry in updates.entries) {
      if (cancelled()) break;
      final saved = await repository.commitSource(
        entry.key,
        entry.value,
        isCancelled: isCancelled,
      );
      if (saved) refreshedCount += changedCounts[entry.key]!;
    }

    return LocalMediaIndexMetadataRefreshResult(
      checkedCount: items.length,
      refreshedCount: refreshedCount,
      skippedCount: skippedCount,
    );
  }

  String _manualSeriesNameFor(LocalMediaIndexItem item) {
    final current = item.seriesName.trim();
    if (current.isNotEmpty) return current;
    return p.basename(item.parentPath);
  }

  String _autoSeriesNameFor(
      LocalMediaIndexItem item, String? parsedSeriesName) {
    final parsed = parsedSeriesName?.trim();
    if (parsed != null && parsed.isNotEmpty) return parsed;
    return p.basename(item.parentPath);
  }
}

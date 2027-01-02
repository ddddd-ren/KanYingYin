import 'package:kanyingyin/features/episode_matching/domain/episode_link_plan.dart';
import 'package:kanyingyin/features/episode_matching/domain/manual_episode_match.dart';
import 'package:kanyingyin/modules/local/local_media_index_item.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/repositories/local_media_index_repository.dart';
import 'package:kanyingyin/services/media_directory_analyzer.dart';
import 'package:kanyingyin/services/tmdb/local_tmdb_episode_binding.dart';
import 'package:kanyingyin/services/tmdb/tmdb_episode_matcher.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_subject.dart';
import 'package:path/path.dart' as p;

/// 只读原始文件名和已有索引。离线、目录暂时不可访问时也可以整理旧海报。
final class LocalEpisodeRecognition {
  const LocalEpisodeRecognition();

  static const _version = LocalMediaIndexItem.currentEpisodeRecognitionVersion;
  static const _planner = EpisodeLinkPlanner();
  static final _emptyBrackets = RegExp(r'\(\s*\)|（\s*）|\[\s*\]|【\s*】');

  static bool _canRepair(LocalMediaIndexItem item) =>
      item.canAutoScrapeTmdb ||
      !item.hasManualTmdbEdits &&
          !item.episodeLinkDisabled &&
          item.tmdbMatchOrigin == TmdbMatchOrigin.automatic &&
          item.tmdb?.mediaType == TmdbMediaType.movie;

  static ManualEpisodeMatchItem matchItem(LocalMediaIndexItem item) =>
      ManualEpisodeMatchItem(
        resourceId: item.id,
        sourceId: item.sourceLocation.stableId,
        originalName: item.name,
        originalPath: item.location.isFile
            ? item.path
            : '${item.parentLocation.stableId}/${item.name}',
        seriesKey: item.seriesName,
        parentName: p.basename(item.parentPath),
        existingSeasonNumber: item.seasonNumber,
        existingEpisodeNumber: item.episodeNumber,
        automaticSeasonNumber: item.seasonNumber,
        automaticEpisodeNumber: item.episodeNumber,
        tmdbId: item.tmdb?.id ??
            int.tryParse(item.effectiveTmdbIdentity?.split(':').last ?? ''),
        manualOverride: item.hasManualTmdbEdits || item.episodeLinkDisabled,
      );

  /// 扫描与升级共用。只处理发生变化的目录，避免每次启动重新解析整个媒体库。
  Map<String, LocalMediaIndexItem> derive(
    Iterable<LocalMediaIndexItem> items, {
    String? Function(String)? customTitle,
    Set<String>? changedDirectories,
  }) {
    final updates = <String, LocalMediaIndexItem>{};
    for (final directory in _directories(items).values) {
      if (changedDirectories
                  ?.contains(directory.first.parentLocation.stableId) !=
              true &&
          directory.every((item) =>
              !_canRepair(item) ||
              item.episodeRecognitionVersion >= _version)) {
        continue;
      }
      final overrides = customTitle?.call(directory.first.parentPath);
      final analysis = const MediaDirectoryAnalyzer()
          .analyze(directory.map((item) => item.episodeSourcePath));
      // 已经按同一原名核实的中文剧名仍可作为本地检索名，避免升级后改回外文。
      final knownNames = {
        for (final item in directory)
          if (item.tmdb?.mediaType == TmdbMediaType.tv &&
              !item.episodeLinkDisabled &&
              item.seriesName.trim().isNotEmpty &&
              !_emptyBrackets.hasMatch(item.seriesName))
            if (analysis[item.episodeSourcePath] case final entry?
                when entry.isEpisode)
              (entry.identity, entry.seasonNumber, item.seriesName),
      };
      for (final item in directory) {
        if (!_canRepair(item)) continue;
        final result = analysis[item.episodeSourcePath];
        var updated = item;
        final wrongMovie = item.tmdbMatchOrigin == TmdbMatchOrigin.automatic &&
            item.tmdb?.mediaType == TmdbMediaType.movie;
        if (result != null &&
            result.isEpisode &&
            !result.hasSeasonConflict &&
            result.episodeNumber != null) {
          final tags = result.releaseTags;
          updated = item
              .copyWith(
                releaseGroup: tags.releaseGroup,
                source: tags.source,
                resolution: tags.resolution,
                codec: tags.codec,
                clearTmdb: wrongMovie,
                clearTmdbIdentity: wrongMovie,
                scrapeStatus: wrongMovie ? TmdbScrapeStatus.pending : null,
              )
              .withEpisodeMapping(
                seriesName: overrides ??
                    (knownNames.contains((
                      result.identity,
                      result.seasonNumber,
                      item.seriesName
                    ))
                        ? item.seriesName
                        : result.title),
                seasonNumber: result.seasonNumber,
                episodeNumber: result.episodeNumber,
                manualOverride: false,
              );
        } else if (overrides == null &&
            _emptyBrackets.hasMatch(item.seriesName)) {
          final cleaned = item.seriesName
              .replaceAll(_emptyBrackets, ' ')
              .replaceAll(RegExp(r'\s+'), ' ')
              .trim();
          if (cleaned.isNotEmpty) {
            updated = item.copyWith(seriesName: cleaned);
          }
        }
        if (item.episodeRecognitionVersion < _version || updated != item) {
          updates[item.id] =
              updated.copyWith(episodeRecognitionVersion: _version);
        }
      }
    }
    return updates;
  }

  /// 原始路径、人工确认的标准季集及同一条索引里的 TMDB 目录共同构成持久规则。
  /// 人工未给出具体集号时，只接受 TMDB 目录能唯一验证的原始编号。
  Map<String, LocalMediaIndexItem> inherit(
      Iterable<LocalMediaIndexItem> items) {
    final updates = <String, LocalMediaIndexItem>{};
    for (final directory in _directories(items).values) {
      if (!directory.any((item) => item.canAutoScrapeTmdb)) continue;
      final anchors = <int, List<LocalMediaIndexItem>>{};
      for (final item in directory) {
        final metadata = item.tmdb;
        if (metadata == null ||
            metadata.mediaType != TmdbMediaType.tv ||
            item.effectiveTmdbIdentity != 'tv:${metadata.id}' ||
            item.episodeLinkDisabled ||
            item.tmdbMatchOrigin != TmdbMatchOrigin.manual &&
                !item.manualOverride ||
            item.manualOverride && item.episodeNumber == null ||
            item.seasonNumber == 0) {
          continue;
        }
        (anchors[metadata.id] ??= []).add(item);
      }
      if (anchors.isEmpty) continue;
      final inputs = directory.map(matchItem).toList();
      final byId = {for (final item in directory) item.id: item};
      for (final group in anchors.values) {
        final metadata = group.map((item) => item.tmdb!).reduce((a, b) =>
            _catalogSize(a) > _catalogSize(b) ||
                    _catalogSize(a) == _catalogSize(b) &&
                        a.matchedAt.isAfter(b.matchedAt)
                ? a
                : b);
        if (_catalogSize(metadata) == 0) continue;
        final confirmed = <ManualEpisodeAssignment>[];
        for (final item in group) {
          int? season = item.seasonNumber;
          int? episode = item.episodeNumber;
          if (!item.manualOverride &&
              (episode == null || season == null || item.episodeMatchPending)) {
            final decision = const TmdbEpisodeMatcher().match(
                metadata, [LocalTmdbEpisodeBinding.source(item)])[item.id];
            if (decision?.episode == null) continue;
            season = decision!.seasonNumber;
            episode = decision.episodeNumber;
          }
          if (season == null || episode == null) continue;
          confirmed.add(ManualEpisodeAssignment.mapped(
              resourceId: item.id,
              seasonNumber: season,
              episodeNumber: episode));
        }
        final plan = _planner.plan(
            metadata: metadata, items: inputs, anchors: confirmed);
        final batch = LocalTmdbMetadataBatch(metadata);
        for (final assignment in plan.automatic) {
          final item = byId[assignment.resourceId]!;
          if (!item.canAutoScrapeTmdb) continue;
          updates[item.id] = item.withEpisodeMapping(
            seasonNumber: assignment.seasonNumber,
            episodeNumber: assignment.episodeNumber,
            manualOverride: false,
            metadata: batch.forItem(item),
            matchOrigin: TmdbMatchOrigin.automatic,
          );
        }
      }
    }
    return updates;
  }

  Future<int> repair(
    ILocalMediaIndexRepository repository, {
    String? Function(String)? customTitle,
    bool Function()? cancelled,
  }) async {
    final snapshot = repository.getAll();
    final updates = derive(snapshot, customTitle: customTitle);
    if (updates.isEmpty || cancelled?.call() == true) return 0;
    final repaired = [for (final item in snapshot) updates[item.id] ?? item];
    updates.addAll(inherit(repaired));
    final affected =
        updates.values.map((i) => i.parentLocation.stableId).toSet();
    await repository.replaceEpisodeMatches(updates, originals: {
      for (final item in snapshot)
        if (affected.contains(item.parentLocation.stableId)) item.id: item,
    });
    return updates.length;
  }

  static int _catalogSize(TmdbMetadata metadata) => metadata.seasons
      .fold<int>(0, (count, season) => count + season.episodes.length);

  static Map<(String, String), List<LocalMediaIndexItem>> _directories(
      Iterable<LocalMediaIndexItem> items) {
    final directories = <(String, String), List<LocalMediaIndexItem>>{};
    for (final item in items) {
      final key = (item.sourceLocation.stableId, item.parentLocation.stableId);
      (directories[key] ??= []).add(item);
    }
    return directories;
  }
}

import 'package:kanyingyin/modules/local/local_media_index_item.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/services/tmdb/tmdb_episode_matcher.dart';
import 'package:kanyingyin/services/tmdb/tmdb_metadata_merge_policy.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_options.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_subject.dart';
import 'package:path/path.dart' as p;

/// 每次匹配只为同一份旧资料和锁定组合合并一次全季目录。
class LocalTmdbMetadataBatch {
  LocalTmdbMetadataBatch(
    this.metadata, {
    this.options = const TmdbScrapeOptions.defaults(),
    this.mergePolicy = const TmdbMetadataMergePolicy(),
  });

  final TmdbMetadata metadata;
  final TmdbScrapeOptions options;
  final TmdbMetadataMergePolicy mergePolicy;
  final _merged =
      Map<TmdbMetadata?, Map<(bool, bool, bool), TmdbMetadata>>.identity();

  TmdbMetadata forItem(LocalMediaIndexItem item) {
    if (item.tmdb == null &&
        options.fetchPoster &&
        options.fetchBackdrop &&
        options.scrapeEpisodeNames) {
      return metadata;
    }
    final variants = _merged.putIfAbsent(item.tmdb, () => {});
    final locks = (item.titleLocked, item.overviewLocked, item.posterLocked);
    return variants.putIfAbsent(
      locks,
      () => mergePolicy.merge(
        existing: item.tmdb,
        fetched: metadata,
        options: options,
        locks: TmdbFieldLocks(
          title: item.titleLocked,
          overview: item.overviewLocked,
          poster: item.posterLocked,
        ),
        matchConfidence: metadata.matchConfidence,
      ),
    );
  }
}

/// 只计算本地文件的作品资料与季集映射，供刮削、离线继承和修复预览共用。
class LocalTmdbEpisodeBinding {
  const LocalTmdbEpisodeBinding();

  static String seriesKey(LocalMediaIndexItem item) =>
      item.seriesName.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

  static (String, String, String) scope(LocalMediaIndexItem item) => (
        item.sourceLocation.stableId,
        item.parentLocation.stableId,
        seriesKey(item),
      );

  static TmdbEpisodeSource source(LocalMediaIndexItem item) {
    final duration = item.durationMillis;
    return TmdbEpisodeSource(
      id: item.id,
      path: item.episodeSourcePath,
      seasonNumber: item.seasonNumber,
      episodeNumber: item.episodeNumber,
      special: item.seasonNumber == 0,
      runtimeMinutes:
          duration == null || duration <= 0 ? null : (duration / 60000).round(),
      manual: item.manualOverride,
    );
  }

  static final _titleSeparators = RegExp(r'[^\p{L}\p{N}]', unicode: true);

  static String _titleKey(String text) =>
      text.toLowerCase().replaceAll(_titleSeparators, '');

  /// 剧集目录可能位于作品根目录下一层。只提供可核对的身份，不能据此直接绑定。
  static Map<String, TmdbMetadata> specialCandidates(
    Iterable<LocalMediaIndexItem> items, {
    Set<String>? itemIds,
  }) {
    final targets = <(String, String), List<LocalMediaIndexItem>>{};
    for (final item in items) {
      if (itemIds != null && !itemIds.contains(item.id)) continue;
      if (!item.location.isFile ||
          item.episodeNumber != null ||
          (item.seasonNumber ?? 0) != 0 ||
          item.effectiveTmdbIdentity != null ||
          item.manualOverride ||
          item.titleLocked ||
          item.posterLocked ||
          item.overviewLocked ||
          item.tmdbMatchOrigin == TmdbMatchOrigin.manual) {
        continue;
      }
      final root = (
        item.sourceLocation.stableId,
        LocalMediaIndexItem.normalizePath(item.parentPath)
      );
      (targets[root] ??= []).add(item);
    }
    if (targets.isEmpty) return {};
    final anchors = <(String, String), Map<int, LocalMediaIndexItem>>{};
    for (final item in items) {
      final metadata = item.tmdb;
      if (metadata == null ||
          metadata.mediaType != TmdbMediaType.tv ||
          metadata.id <= 0 ||
          item.effectiveTmdbIdentity != 'tv:${metadata.id}' ||
          item.scrapeStatus != TmdbScrapeStatus.matched ||
          !item.location.isFile ||
          item.tmdbMatchOrigin != TmdbMatchOrigin.manual &&
              (!metadata.matchConfidence.isFinite ||
                  metadata.matchConfidence < 0.8)) {
        continue;
      }
      for (final directory in {item.parentPath, p.dirname(item.parentPath)}) {
        final root = (
          item.sourceLocation.stableId,
          LocalMediaIndexItem.normalizePath(directory)
        );
        if (!targets.containsKey(root)) continue;
        final byId = anchors[root] ??= {};
        final previous = byId[metadata.id]?.tmdb;
        if (previous == null ||
            metadata.matchedAt.isAfter(previous.matchedAt)) {
          byId[metadata.id] = item;
        }
      }
    }
    final result = <String, TmdbMetadata>{};
    for (final entry in targets.entries) {
      final anchor = anchors[entry.key]?.values.singleOrNull;
      if (anchor == null) continue;
      final metadata = anchor.tmdb!;
      final names = [
        metadata.title,
        if (metadata.originalTitle != null) metadata.originalTitle!,
        ...metadata.aliases,
        anchor.seriesName,
      ].map(_titleKey).where((name) => name.length >= 2).toSet();
      final root = _titleKey(p.basename(entry.key.$2));
      for (final item in entry.value) {
        final stem = _titleKey(p.basenameWithoutExtension(item.path));
        if (!names.contains(root) && !names.any(stem.contains)) continue;
        result[item.id] = metadata;
      }
    }
    return result;
  }

  Map<String, LocalMediaIndexItem> namedSpecials(
    Iterable<LocalMediaIndexItem> items, {
    Map<String, TmdbMetadata>? candidates,
    TmdbScrapeOptions options = const TmdbScrapeOptions.defaults(),
  }) {
    final available = candidates ?? specialCandidates(items);
    if (available.isEmpty) return {};
    final groups = Map<TmdbMetadata, List<LocalMediaIndexItem>>.identity();
    for (final item in items) {
      final metadata = available[item.id];
      if (metadata != null) (groups[metadata] ??= []).add(item);
    }
    final result = <String, LocalMediaIndexItem>{};
    for (final group in groups.entries) {
      final metadata = group.key;
      final decisions =
          const TmdbEpisodeMatcher().match(metadata, group.value.map(source));
      final batch = LocalTmdbMetadataBatch(metadata, options: options);
      for (final item in group.value) {
        final decision = decisions[item.id];
        if (decision == null ||
            !decision.matched ||
            (!decision.matchedByTitle &&
                !TmdbEpisodeMatcher.isSpecial(item.episodeSourcePath)) ||
            decision.seasonNumber != 0 ||
            decision.episode == null) {
          continue;
        }
        result[item.id] = item.withEpisodeMapping(
          seasonNumber: 0,
          episodeNumber: decision.episodeNumber,
          manualOverride: false,
          metadata: batch.forItem(item),
          matchOrigin: TmdbMatchOrigin.automatic,
        );
      }
    }
    return result;
  }

  /// 手动选集或单文件刮削只能带动同一目录、同一作品的可确认文件。
  Map<String, LocalMediaIndexItem> inherit({
    required List<LocalMediaIndexItem> anchors,
    required Iterable<LocalMediaIndexItem> siblings,
    required TmdbMetadata metadata,
    required TmdbMatchOrigin matchOrigin,
    bool requireEpisodeMatch = false,
    TmdbScrapeOptions options = const TmdbScrapeOptions.defaults(),
    TmdbMetadataMergePolicy mergePolicy = const TmdbMetadataMergePolicy(),
  }) {
    if (anchors.isEmpty) return {};
    final identity = 'tv:${metadata.id}';
    final anchorIds = anchors.map((item) => item.id).toSet();
    final scopeKey = scope(anchors.first);
    final candidates = <LocalMediaIndexItem>[];
    if (metadata.mediaType == TmdbMediaType.tv &&
        scopeKey.$3.isNotEmpty &&
        anchors.every((item) => scope(item) == scopeKey)) {
      for (final item in siblings) {
        if (anchorIds.contains(item.id) || scope(item) != scopeKey) continue;
        final existing = item.effectiveTmdbIdentity;
        if (existing != null && existing != identity) {
          candidates.clear();
          break;
        }
        if (item.manualOverride && item.episodeNumber == null) continue;
        candidates.add(item);
      }
    }

    final decisions = <String, TmdbEpisodeDecision>{};
    final results = apply(
      [...anchors, ...candidates],
      metadata,
      decisions: decisions,
      matchOrigin: matchOrigin,
      options: options,
      mergePolicy: mergePolicy,
    );
    if (decisions.values.any((decision) => decision.catalogConflict)) {
      return {};
    }
    final hasEpisodeCatalog =
        metadata.seasons.any((season) => season.episodes.isNotEmpty);
    final anchorSeasons = <int>{
      for (final item in anchors)
        if (decisions[item.id]?.matched == true || !hasEpisodeCatalog)
          if (results[item.id]?.seasonNumber case final int season) season,
    };
    final updates = <String, LocalMediaIndexItem>{
      for (final id in anchorIds)
        if (results[id] case final value?) id: value,
    };
    for (final item in candidates) {
      if (item.manualOverride ||
          item.titleLocked ||
          item.posterLocked ||
          item.overviewLocked ||
          item.tmdbMatchOrigin == TmdbMatchOrigin.manual ||
          item.tmdb != null && !item.episodeMatchPending) {
        continue;
      }
      final updated = results[item.id];
      if (updated == null) continue;
      if (!anchorSeasons.contains(updated.seasonNumber)) continue;
      final decision = decisions[item.id];
      // 老索引可能仅有季度摘要，可继承同季作品资料，不能据此认定具体集名。
      if (requireEpisodeMatch && decision?.episode == null) continue;
      if (hasEpisodeCatalog && decision?.matched != true) continue;
      updates[item.id] = updated;
    }
    return updates;
  }

  Map<String, LocalMediaIndexItem> apply(
    Iterable<LocalMediaIndexItem> items,
    TmdbMetadata metadata, {
    TmdbMatchOrigin? matchOrigin,
    Map<String, TmdbEpisodeDecision>? decisions,
    TmdbScrapeOptions options = const TmdbScrapeOptions.defaults(),
    TmdbMetadataMergePolicy mergePolicy = const TmdbMetadataMergePolicy(),
  }) {
    final identity = '${metadata.mediaType.name}:${metadata.id}';
    final groups = <(String, String, String), List<LocalMediaIndexItem>>{};
    for (final item in items) {
      final existing = item.effectiveTmdbIdentity;
      if (existing != null && existing != identity) continue;
      groups.putIfAbsent(scope(item), () => []).add(item);
    }
    final updates = <String, LocalMediaIndexItem>{};
    final batch = LocalTmdbMetadataBatch(
      metadata,
      options: options,
      mergePolicy: mergePolicy,
    );
    final incomplete = metadata.seasons.isEmpty ||
        metadata.seasons.any((season) => season.needsRetry);
    for (final group in groups.values) {
      final previous = incomplete
          ? group.map((item) => item.tmdb).nonNulls.firstOrNull
          : null;
      final catalog = previous == null
          ? metadata
          : mergePolicy.merge(
              existing: previous,
              fetched: metadata,
              options: const TmdbScrapeOptions.defaults(),
              matchConfidence: metadata.matchConfidence,
            );
      final matches = metadata.mediaType == TmdbMediaType.tv
          ? const TmdbEpisodeMatcher().match(catalog, group.map(source))
          : const <String, TmdbEpisodeDecision>{};
      final hasEpisodeCatalog =
          catalog.seasons.any((season) => season.episodes.isNotEmpty);
      decisions?.addAll(matches);
      for (final item in group) {
        final decision = matches[item.id];
        final automatic = decision != null && !item.manualOverride;
        final pending = automatic && !decision.matched;
        final useEvidence =
            automatic && (decision.matched || hasEpisodeCatalog);
        updates[item.id] = item.withEpisodeMapping(
          seasonNumber: useEvidence ? decision.seasonNumber : item.seasonNumber,
          episodeNumber:
              useEvidence ? decision.episodeNumber : item.episodeNumber,
          manualOverride: item.manualOverride,
          episodeMatchPending: pending,
          metadata: batch.forItem(item),
          matchOrigin: item.tmdbMatchOrigin == TmdbMatchOrigin.manual
              ? TmdbMatchOrigin.manual
              : matchOrigin,
        );
      }
    }
    return updates;
  }
}

import 'package:kanyingyin/modules/cloud/cloud_media_index_item.dart';
import 'package:kanyingyin/modules/cloud/cloud_media_tree.dart';
import 'package:kanyingyin/modules/cloud/cloud_work_tmdb_record.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/services/cloud/cloud_remote_ref.dart';
import 'package:kanyingyin/services/cloud/cloud_series_identity_resolver.dart';
import 'package:kanyingyin/services/tmdb/tmdb_episode_matcher.dart';
import 'package:kanyingyin/services/tmdb/tmdb_episode_title_resolver.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_options.dart';
import 'package:path/path.dart' as p;

final class CloudEpisodeCatalogConflict extends StateError {
  CloudEpisodeCatalogConflict() : super('目录中的正片集数超过候选作品的总集数，请核对 TMDB 作品');
}

/// 同一作品在不同目录可能从 01 重新编号。仅在原始目录内收集匹配证据。
abstract final class CloudEpisodeBinding {
  static void checkWorkCatalog(CloudWorkIdentity work, TmdbMetadata metadata) {
    if (metadata.mediaType != TmdbMediaType.tv || work.seasons.isEmpty) return;
    _checkCatalog(metadata, [
      for (final season in work.seasons)
        for (final episode in season.episodes)
          TmdbEpisodeSource(
            id: episode.entry.remotePath,
            path: episode.entry.remotePath,
            seasonNumber: episode.seasonNumber,
            episodeNumber: episode.episodeNumber,
            absoluteEpisodeNumber: work.usesAbsoluteNumbers ? episode.episodeNumber : null,
            special: episode.seasonNumber == 0,
          ),
    ]);
  }

  static void checkIndexedCatalog(
    Iterable<CloudMediaIndexItem> items,
    TmdbMetadata metadata,
  ) {
    if (metadata.mediaType != TmdbMediaType.tv) return;
    final groups = <(String, String), List<TmdbEpisodeSource>>{};
    for (final item in items) {
      final identity = item.workKey ??
          CloudSeriesIdentityResolver.normalizeSeriesName(item.seriesName);
      (groups[(item.sourceId, identity)] ??= []).add(_source(item));
    }
    for (final group in groups.values) {
      _checkCatalog(metadata, group);
    }
  }

  static void checkTargetCatalog(
    List<CloudMediaIndexItem> items,
    TmdbMetadata metadata,
    CloudRemoteRef target, {
    bool directory = false,
  }) {
    final path = CloudSeriesIdentityResolver.normalizeRemotePath(target.path);
    if (directory) {
      final prefix = path == '/' ? '/' : '$path/';
      checkIndexedCatalog(
          items.where((item) => item.remotePath.startsWith(prefix)), metadata);
      return;
    }
    final anchor = items.where((item) =>
        item.remoteId == target.id && item.remotePath == path).firstOrNull;
    if (anchor == null) return;
    final parent = p.posix.dirname(path);
    final series = CloudSeriesIdentityResolver.normalizeSeriesName(anchor.seriesName);
    checkIndexedCatalog(items.where((item) =>
        item.workKey == anchor.workKey &&
        p.posix.dirname(item.remotePath) == parent &&
        (item.workKey != null ||
            CloudSeriesIdentityResolver.normalizeSeriesName(item.seriesName) == series)),
        metadata);
  }

  static void _checkCatalog(TmdbMetadata metadata, List<TmdbEpisodeSource> files) {
    if (files.length < 2) return;
    final matches = const TmdbEpisodeMatcher().match(metadata, files);
    if (matches.values.any((match) => match.catalogConflict)) {
      throw CloudEpisodeCatalogConflict();
    }
  }

  static TmdbEpisodeSource _source(CloudMediaIndexItem item) => TmdbEpisodeSource(
        id: item.remotePath,
        path: item.remotePath,
        seasonNumber: item.seasonNumber,
        episodeNumber: item.episodeNumber,
        absoluteEpisodeNumber: item.absoluteEpisodeNumber,
        special: item.mediaType == CloudMediaType.special,
        manual: item.manualEpisodeOverride,
      );

  static List<CloudMediaIndexItem> bind(
    Iterable<CloudMediaIndexItem> items,
    TmdbMetadata metadata, {
    Map<String, TmdbEpisodeDecision>? decisions,
    TmdbScrapeOptions options = const TmdbScrapeOptions.defaults(),
  }) {
    final result = items.toList(growable: false);
    if (metadata.mediaType != TmdbMediaType.tv) return result;
    final batches = <(String, String, String, String), List<int>>{};
    for (var i = 0; i < result.length; i++) {
      final item = result[i];
      if (item.tmdbId != null && item.tmdbId != metadata.id) continue;
      final directory = p.posix.dirname(
          CloudSeriesIdentityResolver.normalizeRemotePath(item.remotePath));
      final identity = item.workKey ??
          CloudSeriesIdentityResolver.normalizeSeriesName(item.seriesName);
      final pattern = CloudSeriesIdentityResolver.numberingPattern(item.remotePath);
      (batches[(item.sourceId, directory, identity, pattern)] ??= []).add(i);
    }
    for (final indexes in batches.values) {
      final matches = const TmdbEpisodeMatcher().match(
        metadata,
        indexes.map((index) => _source(result[index])),
      );
      decisions?.addAll(matches);
      for (final index in indexes) {
        final item = result[index];
        final decision = matches[item.remotePath];
        if (decision == null || item.manualEpisodeOverride) continue;
        if (!decision.matched) {
          // 特别篇缺资料时只标明类别，不把篇内序号当作 TMDB 第 0 季集号。
          final explicitSpecial = RegExp(r'S0{1,2}E\d+', caseSensitive: false)
              .hasMatch(item.remoteName);
          result[index] = item.withEpisodeMapping(
            seasonNumber: decision.seasonNumber,
            episodeNumber: decision.seasonNumber == 0 && !explicitSpecial
                ? null
                : decision.episodeNumber,
            absoluteEpisodeNumber: item.absoluteEpisodeNumber,
            keepOriginal: true,
            episodeMatchPending: true,
          );
          continue;
        }
        final season = decision.seasonNumber;
        final episode = decision.episodeNumber;
        if (season == null || episode == null) continue;
        final mapped = item.withEpisodeMapping(
          seasonNumber: season,
          episodeNumber: episode,
          absoluteEpisodeNumber: item.absoluteEpisodeNumber,
          keepOriginal: false,
        );
        result[index] = mapped.copyWith(
          displayName: const TmdbEpisodeTitleResolver().resolveWithExtension(
            seriesTitle: metadata.title,
            seasonNumber: season,
            episodeNumber: episode,
            episodeName: options.scrapeEpisodeNames ? decision.episode?.name : null,
            originalFileName: item.remoteName,
          ),
        );
      }
    }
    return result;
  }

  static List<CloudMediaIndexItem> sync(
    List<CloudMediaIndexItem> items,
    TmdbMetadata metadata,
    String? posterCachePath, {
    bool useWorkTitle = false,
    bool preserveExisting = false,
  }) {
    final enriched = items.map((item) {
      if ((preserveExisting || item.manualEpisodeOverride) &&
          item.tmdbId != null &&
          item.tmdbId != metadata.id) {
        return item;
      }
      final base = useWorkTitle && !item.manualEpisodeOverride &&
              !(preserveExisting && item.tmdbId != null)
          ? item.withEffectiveWorkTitle(metadata.title)
          : item;
      return base.replaceTmdb(
        tmdbId: metadata.id,
        tmdbTitle: metadata.title,
        tmdbOriginalTitle: metadata.originalTitle,
        tmdbOverview: metadata.overview,
        tmdbRating: metadata.rating,
        tmdbPosterUrl: metadata.imageOverride.poster ?? metadata.posterUrl,
        tmdbBackdropUrl: metadata.imageOverride.backdrop ?? metadata.backdropUrl,
        tmdbGenres: metadata.genres,
        posterCachePath: posterCachePath,
      );
    }).toList(growable: false);
    final decisions = <String, TmdbEpisodeDecision>{};
    final mapped = preserveExisting && items.every((item) => item.tmdbId != null)
        ? enriched
        : bind(enriched, metadata, decisions: decisions);
    for (var i = 0; i < mapped.length; i++) {
      if (decisions[items[i].remotePath]?.catalogConflict == true) {
        mapped[i] = items[i];
        continue;
      }
      if (preserveExisting && items[i].tmdbId != null) {
        mapped[i] = enriched[i];
      }
      final item = mapped[i];
      if (item.tmdbId != metadata.id) continue;
      final poster = metadata.imageOverride.seasonPosters[item.seasonNumber];
      if (poster != null) mapped[i] = item.copyWith(tmdbPosterUrl: poster);
    }
    return mapped;
  }

  static List<CloudMediaIndexItem> syncWorks(
    List<CloudMediaIndexItem> items,
    Map<String, CloudWorkTmdbRecord> records,
  ) {
    final batches = <String, List<CloudMediaIndexItem>>{};
    for (final item in items) {
      final record = records[item.workKey];
      if (record == null ||
          record.sourceId != item.sourceId ||
          record.metadata == null ||
          record.status != CloudWorkTmdbStatus.matched ||
          (item.tmdbId != null && item.tmdbId != record.metadata!.id)) {
        continue;
      }
      (batches[record.workKey] ??= []).add(item);
    }
    final byPath = <(String, String, String), CloudMediaIndexItem>{};
    for (final batch in batches.entries) {
      final record = records[batch.key]!;
      final mapped = sync(batch.value, record.metadata!, record.posterCachePath,
          useWorkTitle: true, preserveExisting: true);
      for (final item in mapped) {
        byPath[(item.sourceId, item.remoteId, item.remotePath)] = item;
      }
    }
    return [
      for (final item in items)
        byPath[(item.sourceId, item.remoteId, item.remotePath)] ?? item,
    ];
  }
}

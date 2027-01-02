import 'package:kanyingyin/modules/cloud/cloud_media_index_item.dart';
import 'package:kanyingyin/modules/cloud/cloud_media_tree.dart';
import 'package:kanyingyin/modules/cloud/cloud_work_tmdb_record.dart';
import 'package:kanyingyin/modules/local/tmdb_image_metadata.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/services/cloud/cloud_remote_ref.dart';
import 'package:kanyingyin/services/cloud/cloud_series_identity_resolver.dart';
import 'package:kanyingyin/services/tmdb/tmdb_episode_matcher.dart';
import 'package:kanyingyin/services/tmdb/tmdb_episode_title_resolver.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_options.dart';
import 'package:path/path.dart' as p;

typedef CloudImageEdit = ({TmdbImageKind kind, int? seasonNumber});

final class CloudEpisodeCatalogConflict extends StateError {
  CloudEpisodeCatalogConflict() : super('目录中的正片集数超过候选作品的总集数，请核对 TMDB 作品');
}

/// 同一作品在不同目录可能从 01 重新编号。仅在原始目录内收集匹配证据。
abstract final class CloudEpisodeBinding {
  /// 电影和电视剧的 TMDB 编号各自独立，不能仅凭数字相同继承资料。
  static bool sameWork(CloudMediaIndexItem item, TmdbMetadata metadata) {
    if (item.tmdbId != metadata.id) return false;
    return _sameType(item, metadata);
  }

  /// 旧目录中可能同时有电影和正剧。补全缺失资料时也要核对类型。
  static bool canInherit(CloudMediaIndexItem item, TmdbMetadata metadata) =>
      !item.episodeLinkExcluded &&
      (item.tmdbId == null || item.tmdbId == metadata.id) &&
      _sameType(item, metadata);

  static bool _sameType(CloudMediaIndexItem item, TmdbMetadata metadata) {
    return switch (item.mediaType) {
      CloudMediaType.movie => metadata.mediaType == TmdbMediaType.movie,
      CloudMediaType.episode ||
      CloudMediaType.series ||
      CloudMediaType.special =>
        metadata.mediaType == TmdbMediaType.tv,
      CloudMediaType.unknown => metadata.mediaType == TmdbMediaType.tv ||
          (item.seasonNumber == null && item.episodeNumber == null),
    };
  }

  /// 地址与缓存必须来自同一张海报。旧记录可能只留下季度缓存。
  static ({String? url, String? cachePath}) posterFor(
    TmdbMetadata metadata,
    int? seasonNumber,
    String? workCachePath,
  ) {
    String? present(String? value) =>
        value == null || value.trim().isEmpty ? null : value;
    final tv = metadata.mediaType == TmdbMediaType.tv;
    final season = seasonNumber == null || !tv
        ? null
        : metadata.seasons
            .where((season) => season.seasonNumber == seasonNumber)
            .firstOrNull;
    final override = (tv
            ? present(metadata.imageOverride.seasonPosters[seasonNumber])
            : null) ??
        present(season?.imageOverride.poster) ??
        present(metadata.imageOverride.poster);
    if (override != null) return (url: override, cachePath: null);
    final url = present(season?.posterUrl);
    final cached = present(season?.posterCachePath);
    if (url != null || cached != null) {
      return (url: url ?? present(metadata.posterUrl), cachePath: cached);
    }
    return (
      url: present(metadata.posterUrl),
      cachePath: present(workCachePath)
    );
  }

  static CloudMediaIndexItem withMetadata(
    CloudMediaIndexItem item,
    TmdbMetadata metadata,
    String? workCachePath,
  ) {
    final movie = metadata.mediaType == TmdbMediaType.movie;
    final poster =
        posterFor(metadata, movie ? null : item.seasonNumber, workCachePath);
    final result = item.replaceTmdb(
      tmdbId: metadata.id,
      tmdbTitle: metadata.title,
      tmdbOriginalTitle: metadata.originalTitle,
      tmdbOverview: metadata.overview,
      tmdbRating: metadata.rating,
      tmdbPosterUrl: poster.url,
      tmdbBackdropUrl: metadata.imageOverride.backdrop ?? metadata.backdropUrl,
      tmdbGenres: metadata.genres,
      posterCachePath: poster.cachePath,
    );
    return movie ? result.asMovie() : result;
  }

  /// 已由联动规划器核对过实际季度目录的集号，不再按文件名二次推断。
  static CloudMediaIndexItem linkedEpisode(
    CloudMediaIndexItem file,
    TmdbMetadata metadata, {
    required int seasonNumber,
    required int episodeNumber,
    required bool manual,
    CloudWorkTmdbRecord? work,
  }) {
    final episode = metadata.seasons
        .where((season) => season.seasonNumber == seasonNumber)
        .single
        .episodes
        .where((episode) => episode.episodeNumber == episodeNumber)
        .single;
    final title = work?.effectiveTitle(metadata.title) ?? metadata.title;
    final mapped = file
        .withEpisodeMapping(
          seasonNumber: seasonNumber,
          episodeNumber: episodeNumber,
          tmdbId: metadata.id,
          keepOriginal: false,
          manualEpisodeOverride: manual,
          workKey: work?.workKey,
          workRootId: work?.workRootId,
          workRootPath: work?.workRootPath,
        )
        .copyWith(
          recognitionVersion: CloudMediaIndexItem.currentRecognitionVersion,
          seriesName: title,
          displayName: const TmdbEpisodeTitleResolver().resolveWithExtension(
            seriesTitle: title,
            seasonNumber: seasonNumber,
            episodeNumber: episodeNumber,
            episodeName: episode.name,
            originalFileName: file.remoteName,
          ),
        );
    return withMetadata(mapped, metadata, work?.posterCachePath);
  }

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
            absoluteEpisodeNumber:
                work.usesAbsoluteNumbers ? episode.episodeNumber : null,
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
    final anchor = items
        .where((item) => item.remoteId == target.id && item.remotePath == path)
        .firstOrNull;
    if (anchor == null) return;
    final parent = p.posix.dirname(path);
    final series =
        CloudSeriesIdentityResolver.normalizeSeriesName(anchor.seriesName);
    checkIndexedCatalog(
        items.where((item) =>
            item.workKey == anchor.workKey &&
            p.posix.dirname(item.remotePath) == parent &&
            (item.workKey != null ||
                CloudSeriesIdentityResolver.normalizeSeriesName(
                        item.seriesName) ==
                    series)),
        metadata);
  }

  static void _checkCatalog(
      TmdbMetadata metadata, List<TmdbEpisodeSource> files) {
    if (files.length < 2) return;
    final matches = const TmdbEpisodeMatcher().match(metadata, files);
    if (matches.values.any((match) => match.catalogConflict)) {
      throw CloudEpisodeCatalogConflict();
    }
  }

  static TmdbEpisodeSource _source(CloudMediaIndexItem item) =>
      TmdbEpisodeSource(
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
      if (item.episodeLinkExcluded) continue;
      if (item.tmdbId != null && item.tmdbId != metadata.id) continue;
      final directory = p.posix.dirname(
          CloudSeriesIdentityResolver.normalizeRemotePath(item.remotePath));
      final identity = item.workKey ??
          CloudSeriesIdentityResolver.normalizeSeriesName(item.seriesName);
      final pattern =
          CloudSeriesIdentityResolver.numberingPattern(item.remotePath);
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
            episodeName:
                options.scrapeEpisodeNames ? decision.episode?.name : null,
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
    CloudImageEdit? imageEdit,
  }) {
    final result = items.toList(growable: false);
    final positions = <int>[];
    final eligible = <CloudMediaIndexItem>[];
    for (var index = 0; index < items.length; index++) {
      final item = items[index];
      if (item.episodeLinkExcluded) continue;
      if (imageEdit != null) {
        // 剧照只保存在季集资料中，季度海报不可改动其他季的图片。
        final changePoster = imageEdit.kind == TmdbImageKind.poster;
        if (!sameWork(item, metadata) ||
            imageEdit.kind == TmdbImageKind.still ||
            (changePoster &&
                imageEdit.seasonNumber != null &&
                imageEdit.seasonNumber != item.seasonNumber)) {
          continue;
        }
        final poster = changePoster
            ? posterFor(metadata, item.seasonNumber, posterCachePath)
            : (url: item.tmdbPosterUrl, cachePath: item.posterCachePath);
        result[index] = item.replaceTmdb(
          tmdbId: metadata.id,
          tmdbTitle: item.tmdbTitle,
          tmdbOriginalTitle: item.tmdbOriginalTitle,
          tmdbOverview: item.tmdbOverview,
          tmdbRating: item.tmdbRating,
          tmdbPosterUrl: poster.url,
          tmdbBackdropUrl: changePoster
              ? item.tmdbBackdropUrl
              : metadata.imageOverride.backdrop ?? metadata.backdropUrl,
          posterCachePath: poster.cachePath,
        );
        continue;
      }
      if (preserveExisting && item.hasSavedMatch) {
        // 旧集仍可作为相邻新集的编号依据，不参与本次写回。
        if (sameWork(item, metadata)) {
          positions.add(index);
          eligible.add(item);
        }
        continue;
      }
      if ((item.manualEpisodeOverride &&
              metadata.mediaType == TmdbMediaType.movie) ||
          (preserveExisting || item.manualEpisodeOverride) &&
              item.tmdbId != null &&
              !sameWork(item, metadata)) {
        continue;
      }
      final base = useWorkTitle && !item.manualEpisodeOverride
          ? item.withEffectiveWorkTitle(metadata.title)
          : item;
      positions.add(index);
      eligible.add(base.tmdbId == null || base.tmdbId == metadata.id
          ? base
          : base.copyWith(tmdbId: metadata.id));
    }
    final decisions = <String, TmdbEpisodeDecision>{};
    final mapped =
        preserveExisting && eligible.every((item) => item.tmdbId != null)
            ? eligible
            : bind(eligible, metadata, decisions: decisions);
    for (var i = 0; i < mapped.length; i++) {
      final index = positions[i];
      final original = items[index];
      if (decisions[original.remotePath]?.catalogConflict == true) continue;
      if (preserveExisting && original.hasSavedMatch) continue;
      result[index] = withMetadata(mapped[i], metadata, posterCachePath);
    }
    return result;
  }

  static List<CloudMediaIndexItem> syncWorks(
    List<CloudMediaIndexItem> items,
    Map<String, CloudWorkTmdbRecord> records, {
    CloudImageEdit? imageEdit,
  }) {
    final batches = <String, List<CloudMediaIndexItem>>{};
    for (final item in items) {
      final record = records[item.workKey];
      if (record == null ||
          record.workKey != item.workKey ||
          record.sourceId != item.sourceId ||
          record.metadata == null ||
          record.status != CloudWorkTmdbStatus.matched ||
          !canInherit(item, record.metadata!)) {
        continue;
      }
      (batches[record.workKey] ??= []).add(item);
    }
    final byPath = <(String, String, String), CloudMediaIndexItem>{};
    for (final batch in batches.entries) {
      final record = records[batch.key]!;
      final mapped = sync(batch.value, record.metadata!, record.posterCachePath,
          useWorkTitle: true, preserveExisting: true, imageEdit: imageEdit);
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

import 'package:kanyingyin/services/cloud/cloud_source_badge.dart';
import 'package:kanyingyin/modules/cloud/cloud_media_index_item.dart';
import 'package:kanyingyin/modules/cloud/cloud_source.dart';
import 'package:kanyingyin/modules/cloud/cloud_work_tmdb_record.dart';
import 'package:kanyingyin/modules/local/local_media_index_item.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/modules/media/media_name_analysis.dart';
import 'package:kanyingyin/services/local_media_library_builder.dart';
import 'package:kanyingyin/services/cloud/cloud_media_grouping_metadata.dart';
import 'package:kanyingyin/services/cloud/cloud_remote_ref.dart';
import 'package:kanyingyin/services/cloud/cloud_work_grouping_policy.dart';
import 'package:kanyingyin/services/tmdb/tmdb_episode_section.dart';
import 'package:kanyingyin/services/tmdb/tmdb_episode_title_resolver.dart';
import 'package:path/path.dart' as p;

enum MediaSourceKind { local, cloud }

class MediaLibraryEpisode {
  const MediaLibraryEpisode._({
    required this.stableId,
    required this.name,
    required this.sourceKind,
    required this.sourceId,
    required this.sourceName,
    required this.isAvailable,
    this.localItem,
    this.remoteId,
    this.remotePath,
    this.tmdbTitle,
    this.tmdbOriginalTitle,
    this.tmdbOverview,
    this.tmdbRating,
    this.tmdbPosterUrl,
    this.tmdbBackdropUrl,
    this.posterCachePath,
    this.size,
    this.modifiedAt,
    this.seasonNumber,
    this.episodeNumber,
    this.episodeSection,
    this.playbackVersionKey,
    this.sharedFromVersionLabel,
    this.subtitleRemotePaths = const <String>[],
    this.subtitleRemoteRefs = const <CloudRemoteRef>[],
    this.releaseTags = const MediaReleaseTags(),
  });

  factory MediaLibraryEpisode.local({
    required String stableId,
    required String name,
    required LocalMediaIndexItem localItem,
    bool isAvailable = true,
  }) {
    if (stableId.isEmpty) throw ArgumentError.value(stableId, 'stableId');
    return MediaLibraryEpisode._(
      stableId: stableId,
      name: name,
      sourceKind: MediaSourceKind.local,
      sourceId: 'local',
      sourceName: '本地',
      isAvailable: isAvailable,
      localItem: localItem,
      size: localItem.size,
      modifiedAt: localItem.modified,
      seasonNumber: localItem.seasonNumber,
      episodeNumber: localItem.episodeNumber,
      episodeSection: localItem.episodeSection,
      releaseTags: MediaReleaseTags(
        resolution: localItem.resolution,
        source: localItem.source,
        codec: localItem.codec,
        releaseGroup: localItem.releaseGroup,
      ),
    );
  }

  factory MediaLibraryEpisode.cloud({
    required String stableId,
    required String name,
    required String sourceId,
    required String sourceName,
    required bool isAvailable,
    required String remoteId,
    required String remotePath,
    String? tmdbTitle,
    String? tmdbOriginalTitle,
    String? tmdbOverview,
    double? tmdbRating,
    String? tmdbPosterUrl,
    String? tmdbBackdropUrl,
    String? posterCachePath,
    int? size,
    DateTime? modifiedAt,
    int? seasonNumber,
    int? episodeNumber,
    TmdbEpisodeSection? episodeSection,
    String? playbackVersionKey,
    String? sharedFromVersionLabel,
    List<String> subtitleRemotePaths = const <String>[],
    List<CloudRemoteRef> subtitleRemoteRefs = const <CloudRemoteRef>[],
    MediaReleaseTags releaseTags = const MediaReleaseTags(),
  }) {
    if (sourceId.isEmpty ||
        remoteId.isEmpty ||
        remotePath.isEmpty ||
        stableId.isEmpty) {
      throw ArgumentError('云媒体必须提供来源、稳定标识和远程路径');
    }
    return MediaLibraryEpisode._(
      stableId: '$sourceId|$stableId',
      name: name,
      sourceKind: MediaSourceKind.cloud,
      sourceId: sourceId,
      sourceName: sourceName,
      isAvailable: isAvailable,
      remoteId: remoteId,
      remotePath: remotePath,
      tmdbTitle: tmdbTitle,
      tmdbOriginalTitle: tmdbOriginalTitle,
      tmdbOverview: tmdbOverview,
      tmdbRating: tmdbRating,
      tmdbPosterUrl: tmdbPosterUrl,
      tmdbBackdropUrl: tmdbBackdropUrl,
      posterCachePath: posterCachePath,
      size: size,
      modifiedAt: modifiedAt,
      seasonNumber: seasonNumber,
      episodeNumber: episodeNumber,
      episodeSection: episodeSection,
      playbackVersionKey: playbackVersionKey,
      sharedFromVersionLabel: sharedFromVersionLabel,
      subtitleRemotePaths: subtitleRemotePaths,
      subtitleRemoteRefs: subtitleRemoteRefs,
      releaseTags: releaseTags,
    );
  }

  final String stableId;
  final String name;
  final MediaSourceKind sourceKind;
  final String sourceId;
  final String sourceName;
  final bool isAvailable;
  final LocalMediaIndexItem? localItem;
  final String? remoteId;
  final String? remotePath;
  final String? tmdbTitle;
  final String? tmdbOriginalTitle;
  final String? tmdbOverview;
  final double? tmdbRating;
  final String? tmdbPosterUrl;
  final String? tmdbBackdropUrl;
  final String? posterCachePath;
  final int? size;
  final DateTime? modifiedAt;
  final int? seasonNumber;
  final int? episodeNumber;
  final TmdbEpisodeSection? episodeSection;
  int? get displaySeasonNumber => episodeSection?.seasonHint ?? seasonNumber;
  int? get displayEpisodeNumber =>
      episodeSection?.byEpisode[episodeNumber]?.ordinal ?? episodeNumber;
  final String? playbackVersionKey;
  final String? sharedFromVersionLabel;
  final List<String> subtitleRemotePaths;
  final List<CloudRemoteRef> subtitleRemoteRefs;
  final MediaReleaseTags releaseTags;
}

class MediaLibrarySeries {
  const MediaLibrarySeries({
    required this.key,
    required this.seriesKey,
    required this.title,
    required this.sourceKind,
    required this.sourceId,
    required this.sourceName,
    this.sourceBadge,
    this.sourceDescription,
    required this.isAvailable,
    required this.episodes,
    this.versions = const <MediaLibraryVersionGroup>[],
    this.genres = const <String>[],
    this.tmdbTitle,
    this.tmdbOverview,
    this.tmdbRating,
    this.tmdbReleaseDate,
    this.tmdbPosterUrl,
    this.posterCachePath,
    this.mediaType,
    this.tmdbMetadata,
    this.legacySeriesTitles = const <String>[],
  });

  final String key;
  final String seriesKey;
  final String title;
  final MediaSourceKind sourceKind;
  final String sourceId;
  final String sourceName;
  final String? sourceBadge;
  final String? sourceDescription;
  final bool isAvailable;
  final List<MediaLibraryEpisode> episodes;
  final List<MediaLibraryVersionGroup> versions;
  final List<String> genres;
  final String? tmdbTitle;
  final String? tmdbOverview;
  final double? tmdbRating;
  final String? tmdbReleaseDate;
  final String? tmdbPosterUrl;
  final String? posterCachePath;
  final TmdbMediaType? mediaType;
  final TmdbMetadata? tmdbMetadata;
  final List<String> legacySeriesTitles;

  List<MediaLibraryEpisode> playbackEpisodesFor(MediaLibraryEpisode selected) {
    final key = selected.playbackVersionKey;
    final playlist = key == null
        ? episodes
        : versions
            .firstWhere((version) => version.key == key,
                orElse: () => throw ArgumentError('选中的剧集版本已不存在'))
            .episodes;
    if (playlist.where((item) => item.stableId == selected.stableId).length !=
        1) {
      throw ArgumentError('选中的剧集不在播放列表中');
    }
    return playlist;
  }
}

class MediaLibraryVersionGroup {
  const MediaLibraryVersionGroup({
    required this.key,
    required this.label,
    required this.episodes,
  });

  final String key;
  final String label;
  final List<MediaLibraryEpisode> episodes;
}

class MediaLibrarySourceFilter {
  const MediaLibrarySourceFilter(this.id, this.label, this.kind);
  final String id;
  final String label;
  final MediaSourceKind? kind;
}

class CloudMediaLibrary {
  const CloudMediaLibrary({required this.series, required this.filters});
  final List<MediaLibrarySeries> series;
  final List<MediaLibrarySourceFilter> filters;

  List<MediaLibrarySeries> filterBySource(String sourceId) => sourceId == 'all'
      ? List<MediaLibrarySeries>.unmodifiable(series)
      : series
          .where((item) => item.sourceId == sourceId)
          .toList(growable: false);
}

class CloudMediaLibraryAggregator {
  const CloudMediaLibraryAggregator({
    CloudWorkGroupingPolicy workGroupingPolicy =
        const CloudWorkGroupingPolicy(),
  }) : _workGroupingPolicy = workGroupingPolicy;

  final CloudWorkGroupingPolicy _workGroupingPolicy;

  CloudMediaLibrary build({
    required Iterable<LocalMediaIndexItem> localItems,
    required Iterable<CloudMediaIndexItem> cloudItems,
    required Iterable<CloudSource> cloudSources,
    Map<String, bool> localSourceAvailability = const {},
    Set<String> missingLocalIds = const {},
    Map<String, String> localSourceNames = const {},
    Map<String, String> localSourceTitlesByMediaId = const <String, String>{},
    Map<String, List<String>> localLegacyTitlesByMediaId =
        const <String, List<String>>{},
    Map<String, CloudWorkTmdbRecord> workRecordsByKey =
        const <String, CloudWorkTmdbRecord>{},
  }) {
    final sources = {for (final source in cloudSources) source.id: source};
    final result = <MediaLibrarySeries>[];
    for (final local in const LocalMediaLibraryBuilder().buildSeries(
      localItems,
      sourceTitlesByMediaId: localSourceTitlesByMediaId,
      legacyTitlesByMediaId: localLegacyTitlesByMediaId,
    )) {
      final metadata = _localMetadata(local.episodes);
      final sourceKey = local.episodes.first.sourceLocation.stableId;
      final sourceAvailable = localSourceAvailability[sourceKey] ?? true;
      final available = sourceAvailable &&
          (missingLocalIds.isEmpty ||
              local.episodes.any((item) => !missingLocalIds.contains(item.id)));
      result.add(MediaLibrarySeries(
        key: 'local|${local.key}',
        seriesKey: local.key,
        title: local.title,
        legacySeriesTitles: local.legacySeriesTitles,
        sourceKind: MediaSourceKind.local,
        sourceId: 'local',
        sourceName: localSourceNames[sourceKey] ?? '本地',
        isAvailable: available,
        mediaType: metadata?.mediaType ?? _localMediaType(local.episodes),
        genres: _uniqueGenres(
          local.episodes.expand(
            (item) => item.tmdb?.genres ?? const <String>[],
          ),
        ),
        tmdbTitle: metadata?.title,
        tmdbOverview: metadata?.overview,
        tmdbRating: metadata?.rating,
        tmdbReleaseDate: metadata?.releaseDate,
        tmdbPosterUrl: metadata?.posterUrl,
        posterCachePath: local.cover,
        tmdbMetadata: metadata,
        episodes: local.episodes
            .map((item) => MediaLibraryEpisode.local(
                  stableId: item.id,
                  name: item.episodeMatchPending
                      ? item.name
                      : _episodeDisplayName(
                          item.name,
                          item.tmdb ?? metadata,
                          item.seasonNumber,
                          item.episodeNumber,
                          seriesTitle: local.title,
                          section: item.episodeSection,
                        ),
                  localItem: item,
                  isAvailable:
                      sourceAvailable && !missingLocalIds.contains(item.id),
                ))
            .toList(growable: false),
      ));
    }

    final availableCloudItems = cloudItems
        .where((item) => sources[item.sourceId]?.enabled == true)
        .toList(growable: false);
    final groups = <String, List<CloudMediaIndexItem>>{};
    final sections = Map<CloudMediaIndexItem, TmdbEpisodeSection>.identity();
    for (final item in availableCloudItems) {
      final record = _recordForItem(item, workRecordsByKey);
      final section = !item.episodeMatchPending &&
              item.mediaType != CloudMediaType.movie &&
              record?.status == CloudWorkTmdbStatus.matched
          ? TmdbEpisodeSection.displayFor(
              record?.metadata, item.seasonNumber, item.episodeNumber)
          : null;
      if (section != null) sections[item] = section;
      groups
          .putIfAbsent(
            _cloudGroupKey(item, record, section),
            () => [],
          )
          .add(item);
    }
    for (final entry in groups.entries) {
      final items = entry.value;
      final section = sections[items.first];
      items.sort((a, b) => _compareCloudEpisodes(a, b, section));
      final source = sources[items.first.sourceId];
      final indexedMetadata = _metadataItem(items);
      final workRecord = _workRecord(items, workRecordsByKey);
      final workMetadata = workRecord?.metadata;
      final seasonNumber = CloudMediaGroupingMetadata.seasonNumber(items.first);
      final seasonMetadata = _seasonMetadata(
        workMetadata,
        seasonNumber,
      );
      final recognizedTitle = indexedMetadata?.tmdbTitle ??
          (items.first.seriesName.trim().isEmpty
              ? items.first.name
              : items.first.seriesName.trim());
      final effectiveTitle =
          workRecord?.effectiveTitle(recognizedTitle) ?? recognizedTitle;
      final title = _cloudGroupTitle(items.first, effectiveTitle, section);
      final posterOverride =
          workMetadata?.imageOverride.posterForSeason(seasonNumber);
      final posterUrl = posterOverride ??
          seasonMetadata?.posterUrl ??
          workMetadata?.posterUrl ??
          indexedMetadata?.tmdbPosterUrl;
      final posterCachePath = posterOverride == null
          ? seasonMetadata?.posterCachePath ??
              workRecord?.posterCachePath ??
              indexedMetadata?.posterCachePath
          : null;
      final mediaType = workMetadata?.mediaType ?? _cloudMediaType(items);
      final genres = workMetadata?.genres.isNotEmpty == true
          ? workMetadata!.genres
          : _uniqueGenres(items.expand((item) => item.tmdbGenres));
      result.add(MediaLibrarySeries(
        key: entry.key,
        seriesKey: items.first.seriesName.trim(),
        title: title,
        legacySeriesTitles: {
          for (final item in items) ...[
            item.seriesName,
            item.remoteName,
            item.displayName,
          ],
        }.toList(growable: false),
        sourceKind: MediaSourceKind.cloud,
        sourceId: items.first.sourceId,
        sourceName: source?.name ?? items.first.sourceId,
        sourceBadge: source?.badgeForPath(items.first.remotePath),
        sourceDescription: source
            ?.badgeDescription(source.badgeForPath(items.first.remotePath)),
        isAvailable: source?.enabled == true,
        mediaType: mediaType,
        genres: _uniqueGenres(genres),
        tmdbTitle: workMetadata?.title ?? indexedMetadata?.tmdbTitle,
        tmdbOverview: workMetadata?.overview ?? indexedMetadata?.tmdbOverview,
        tmdbRating: workMetadata?.rating ?? indexedMetadata?.tmdbRating,
        tmdbReleaseDate: workMetadata?.releaseDate,
        tmdbPosterUrl: posterUrl,
        posterCachePath: posterCachePath,
        tmdbMetadata: workMetadata,
        episodes: items
            .map((item) => MediaLibraryEpisode.cloud(
                  stableId: item.remoteId,
                  name: _cloudEpisodeTitle(
                    item,
                    workMetadata,
                    effectiveTitle: effectiveTitle,
                    section: section,
                  ),
                  sourceId: item.sourceId,
                  sourceName: source?.name ?? item.sourceId,
                  isAvailable: source?.enabled == true,
                  remoteId: item.remoteId,
                  remotePath: item.remotePath,
                  tmdbTitle: workMetadata?.title ?? item.tmdbTitle,
                  tmdbOriginalTitle:
                      workMetadata?.originalTitle ?? item.tmdbOriginalTitle,
                  tmdbOverview: workMetadata?.overview ?? item.tmdbOverview,
                  tmdbRating: workMetadata?.rating ?? item.tmdbRating,
                  tmdbPosterUrl: posterUrl ?? item.tmdbPosterUrl,
                  tmdbBackdropUrl:
                      workMetadata?.backdropUrl ?? item.tmdbBackdropUrl,
                  posterCachePath: posterCachePath ?? item.posterCachePath,
                  size: item.size,
                  modifiedAt: item.modifiedAt,
                  seasonNumber: CloudMediaGroupingMetadata.seasonNumber(item),
                  episodeNumber: item.episodeNumber,
                  episodeSection: section,
                  subtitleRemotePaths: item.subtitlePaths,
                  subtitleRemoteRefs: item.subtitleRefs,
                ))
            .toList(growable: false),
      ));
    }
    result.sort((a, b) {
      final source = a.sourceId.compareTo(b.sourceId);
      return source != 0 ? source : a.title.compareTo(b.title);
    });
    final filters = <MediaLibrarySourceFilter>[
      const MediaLibrarySourceFilter('all', '全部', null),
      const MediaLibrarySourceFilter('local', '本地', MediaSourceKind.local),
      ...sources.values.where((source) => source.enabled).map((source) =>
          MediaLibrarySourceFilter(
              source.id, source.name, MediaSourceKind.cloud))
    ];
    return CloudMediaLibrary(series: result, filters: filters);
  }

  static CloudMediaIndexItem? _metadataItem(List<CloudMediaIndexItem> items) {
    for (final item in items) {
      if (item.tmdbTitle?.trim().isNotEmpty == true ||
          item.tmdbOverview?.trim().isNotEmpty == true ||
          item.tmdbPosterUrl?.trim().isNotEmpty == true ||
          item.posterCachePath?.trim().isNotEmpty == true ||
          item.tmdbRating != null) {
        return item;
      }
    }
    return null;
  }

  static TmdbMetadata? _localMetadata(List<LocalMediaIndexItem> items) {
    for (final item in items) {
      if (item.tmdb != null) return item.tmdb;
    }
    return null;
  }

  static TmdbMediaType _localMediaType(List<LocalMediaIndexItem> items) {
    final isSeries = items.any(
      (item) =>
          (item.seasonNumber != null && item.seasonNumber! >= 0) ||
          (item.episodeNumber != null && item.episodeNumber! > 0),
    );
    return isSeries ? TmdbMediaType.tv : TmdbMediaType.movie;
  }

  String _cloudGroupKey(
    CloudMediaIndexItem item,
    CloudWorkTmdbRecord? record,
    TmdbEpisodeSection? section,
  ) {
    final workKey = item.workKey?.trim() ?? '';
    final groupKey = _workGroupingPolicy.matchedGroupKey(
            item.sourceId, record) ??
        (item.tmdbId != null
            ? '${item.sourceId}|tmdb|${item.mediaType == CloudMediaType.movie ? 'movie' : 'tv'}|${item.tmdbId}'
            : workKey.isNotEmpty
                ? '${item.sourceId}|work|$workKey'
                : '${item.sourceId}|series|${p.posix.dirname(item.remotePath)}|${item.seriesName.trim().toLowerCase()}');
    final suffix = section == null ? '' : '|section:${section.displayKey}';
    return '$groupKey|${_groupVariant(item)}$suffix';
  }

  static CloudWorkTmdbRecord? _recordForItem(
    CloudMediaIndexItem item,
    Map<String, CloudWorkTmdbRecord> records,
  ) {
    final record = records[item.workKey];
    if (record == null ||
        record.sourceId != item.sourceId ||
        record.workKey != item.workKey ||
        (item.tmdbId != null && record.metadata?.id != item.tmdbId)) {
      return null;
    }
    return record;
  }

  static CloudWorkTmdbRecord? _workRecord(
    List<CloudMediaIndexItem> items,
    Map<String, CloudWorkTmdbRecord> records,
  ) {
    for (final item in items) {
      final workKey = item.workKey;
      if (workKey == null || workKey.isEmpty) continue;
      final record = _recordForItem(item, records);
      if (record?.metadata != null) return record;
    }
    return null;
  }

  static TmdbSeasonMetadata? _seasonMetadata(
    TmdbMetadata? metadata,
    int? seasonNumber,
  ) {
    if (metadata == null || seasonNumber == null) return null;
    for (final season in metadata.seasons) {
      if (season.seasonNumber == seasonNumber) return season;
    }
    return null;
  }

  static TmdbMediaType? _cloudMediaType(List<CloudMediaIndexItem> items) {
    if (items.any(
      (item) =>
          item.mediaType == CloudMediaType.series ||
          item.mediaType == CloudMediaType.episode ||
          item.mediaType == CloudMediaType.special,
    )) {
      return TmdbMediaType.tv;
    }
    if (items.any((item) => item.mediaType == CloudMediaType.movie)) {
      return TmdbMediaType.movie;
    }
    return null;
  }

  static String _cloudGroupTitle(CloudMediaIndexItem item, String? tmdbTitle,
      TmdbEpisodeSection? section) {
    final scrapedName = tmdbTitle?.trim() ?? '';
    final name = scrapedName.isNotEmpty
        ? scrapedName
        : item.seriesName.trim().isEmpty
            ? item.name
            : item.seriesName.trim();
    final season =
        section?.seasonHint ?? CloudMediaGroupingMetadata.seasonNumber(item);
    if (season == 0) return '$name 特别篇';
    if (season != null && season > 0) {
      return '$name S${season.toString().padLeft(2, '0')}';
    }
    return name;
  }

  static String _cloudEpisodeTitle(
    CloudMediaIndexItem item,
    TmdbMetadata? workMetadata, {
    required String effectiveTitle,
    required TmdbEpisodeSection? section,
  }) {
    if (item.episodeMatchPending ||
        (item.manualEpisodeOverride && item.episodeNumber == null) ||
        (item.mediaType == CloudMediaType.episode &&
            item.seasonNumber == null)) {
      return item.remoteName;
    }
    final metadata = workMetadata ??
        (item.tmdbTitle?.trim().isNotEmpty == true
            ? TmdbMetadata(
                id: item.tmdbId ?? 0,
                mediaType: TmdbMediaType.tv,
                title: item.tmdbTitle!.trim(),
                originalTitle: item.tmdbOriginalTitle,
                language: 'zh-CN',
                matchedAt: DateTime.fromMillisecondsSinceEpoch(0),
                matchConfidence: 0,
              )
            : null);
    return _episodeDisplayName(
      item.name,
      metadata,
      item.seasonNumber,
      item.episodeNumber,
      seriesTitle: effectiveTitle,
      section: section,
    );
  }

  static String _episodeDisplayName(String originalName, TmdbMetadata? metadata,
      int? seasonNumber, int? episodeNumber,
      {String? seriesTitle, TmdbEpisodeSection? section}) {
    final episodeName = _episodeName(metadata, seasonNumber, episodeNumber);
    return const TmdbEpisodeTitleResolver().resolveWithExtension(
      seriesTitle: seriesTitle ?? metadata?.title,
      seasonNumber: section?.seasonHint ?? seasonNumber,
      episodeNumber:
          section?.byEpisode[episodeNumber]?.ordinal ?? episodeNumber,
      episodeName: episodeName,
      originalFileName: originalName,
    );
  }

  static String? _episodeName(
    TmdbMetadata? metadata,
    int? seasonNumber,
    int? episodeNumber,
  ) {
    if (metadata == null || seasonNumber == null || episodeNumber == null) {
      return null;
    }
    for (final season in metadata.seasons) {
      if (season.seasonNumber != seasonNumber) continue;
      for (final episode in season.episodes) {
        if (episode.episodeNumber == episodeNumber &&
            episode.name.trim().isNotEmpty) {
          return episode.name;
        }
      }
    }
    return null;
  }

  static String _groupVariant(CloudMediaIndexItem item) {
    final season = CloudMediaGroupingMetadata.seasonNumber(item);
    if (season == 0) return 'special';
    if (season == null && item.mediaType == CloudMediaType.episode) {
      return 'season:unknown|${p.posix.dirname(item.remotePath)}';
    }
    return 'season:${season ?? 'unknown'}';
  }

  static int _compareCloudEpisodes(CloudMediaIndexItem a, CloudMediaIndexItem b,
      TmdbEpisodeSection? section) {
    int ordinal(CloudMediaIndexItem item) =>
        section?.byEpisode[item.episodeNumber]?.ordinal ??
        item.episodeNumber ??
        0;
    final episode = ordinal(a).compareTo(ordinal(b));
    return episode != 0 ? episode : a.name.compareTo(b.name);
  }
}

List<String> _uniqueGenres(Iterable<String> values) {
  final result = <String>[];
  for (final value in values) {
    final genre = value.trim();
    if (genre.isNotEmpty && !result.contains(genre)) result.add(genre);
  }
  return List<String>.unmodifiable(result);
}

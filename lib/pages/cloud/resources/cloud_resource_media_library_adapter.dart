import 'package:kanyingyin/services/cloud/cloud_source_badge.dart';
import 'package:kanyingyin/modules/cloud/cloud_file_entry.dart';
import 'package:kanyingyin/modules/cloud/cloud_media_index_item.dart';
import 'package:kanyingyin/modules/cloud/cloud_resource_tmdb_record.dart';
import 'package:kanyingyin/modules/cloud/cloud_source.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resource_collection.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_group_poster.dart';
import 'package:kanyingyin/services/cloud/cloud_media_library.dart';
import 'package:kanyingyin/services/cloud/cloud_remote_ref.dart';
import 'package:kanyingyin/services/tmdb/tmdb_episode_section.dart';

class CloudResourceMediaLibraryAdapter {
  const CloudResourceMediaLibraryAdapter();

  List<MediaLibrarySeries> convert({
    required CloudSource source,
    required CloudResourceCollection collection,
    required Iterable<CloudMediaIndexItem> indexedItems,
  }) {
    final indexedByIdentity = <String, CloudMediaIndexItem>{
      for (final item in indexedItems)
        if (item.sourceId == source.id)
          cloudResourceTmdbKey(
            sourceId: source.id,
            remoteId: item.remoteId,
            remotePath: item.remotePath,
          ): item,
    };
    final legacyTitleOwners = <String, Set<String>>{};
    for (final group in collection.groups) {
      for (final title in group.legacySeriesTitles) {
        legacyTitleOwners.putIfAbsent(title, () => {}).add(group.workKey);
      }
    }
    return collection.groups
        .map((group) => _series(
              source,
              group,
              indexedByIdentity,
              group.legacySeriesTitles
                  .where((title) => legacyTitleOwners[title]?.length == 1)
                  .toList(growable: false),
            ))
        .toList(growable: false);
  }

  MediaLibrarySeries _series(
    CloudSource source,
    CloudResourceMediaGroup group,
    Map<String, CloudMediaIndexItem> indexedByIdentity,
    List<String> legacySeriesTitles,
  ) {
    CloudMediaIndexItem? indexedFor(CloudFileEntry video) =>
        indexedByIdentity[cloudResourceTmdbKey(
          sourceId: source.id,
          remoteId: video.id,
          remotePath: video.remotePath,
        )];

    // 旧索引可能残留另一种媒体的资料，文件位置、字幕和季集仍然有效。
    final useIndexedMetadata = !group.hasConflictingWork;
    final indexed = useIndexedMetadata
        ? group.videos.map(indexedFor).whereType<CloudMediaIndexItem>()
        : const <CloudMediaIndexItem>[];
    final firstItem = indexed.firstOrNull;
    final legacy = group.record;
    final confidence =
        legacy?.sourceId == source.id ? legacy?.verifiedConfidence : null;
    final metadata = group.workRecord?.metadata ??
        (confidence == null
            ? null
            : legacy?.toMetadata(matchConfidence: confidence));
    final genres = _genres(
      metadata?.genres,
      legacy?.genres,
      indexed.expand((item) => item.tmdbGenres),
    );
    final resolved = cloudGroupPoster(group);
    final useIndex = !group.isWorkScoped &&
        group.workRecord == null &&
        legacy == null &&
        resolved.url == null &&
        resolved.cachePath == null;
    final poster = useIndex
        ? (url: firstItem?.tmdbPosterUrl, cachePath: firstItem?.posterCachePath)
        : resolved;
    final seasonPosters = <int, ({String? url, String? cachePath})>{};
    MediaLibraryEpisode episodeFor(CloudFileEntry video, {String? versionKey}) {
      final item = indexedFor(video);
      final number = video.seasonNumber ?? item?.seasonNumber;
      final selected = group.seasonNumber == null && number != null && !useIndex
          ? seasonPosters.putIfAbsent(
              number, () => cloudGroupPoster(group, seasonNumber: number))
          : poster;
      return _episode(
        source,
        video,
        item,
        metadata: metadata,
        episodeSection: group.episodeSection,
        legacy: legacy,
        useIndexedMetadata: useIndexedMetadata,
        posterUrl: selected.url,
        posterCachePath: selected.cachePath,
        playbackVersionKey: versionKey,
      );
    }

    final versions = group.versions.isNotEmpty
        ? group.versions
        : group.seasons.any((season) => season.versions.isNotEmpty)
            ? [
                for (final season in group.seasons)
                  if (season.versions.isEmpty)
                    CloudResourceVersionGroup(
                      key: '${group.stableKey}|season:${season.seasonNumber}',
                      label: season.seasonNumber == null
                          ? '未识别季度'
                          : '第 ${season.seasonNumber} 季',
                      videos: season.videos,
                    )
                  else
                    for (final version in season.versions)
                      CloudResourceVersionGroup(
                        key: version.key,
                        label: group.seasons.length > 1
                            ? '第 ${season.seasonNumber} 季 · ${version.label}'
                            : version.label,
                        videos: version.videos,
                      ),
              ]
            : const <CloudResourceVersionGroup>[];

    return MediaLibrarySeries(
      key: group.stableKey,
      seriesKey: group.workKey,
      title: group.displayName,
      legacySeriesTitles: legacySeriesTitles,
      sourceKind: MediaSourceKind.cloud,
      sourceId: source.id,
      sourceName: source.name,
      sourceBadge:
          source.badgeForPath(group.videos.firstOrNull?.remotePath ?? ''),
      sourceDescription: source.badgeDescription(
          source.badgeForPath(group.videos.firstOrNull?.remotePath ?? '')),
      isAvailable: source.enabled,
      mediaType: metadata?.mediaType ??
          legacy?.mediaType ??
          (group.isSeries ? TmdbMediaType.tv : TmdbMediaType.movie),
      genres: genres,
      tmdbMetadata: metadata,
      tmdbTitle: metadata?.title ?? legacy?.title ?? firstItem?.tmdbTitle,
      tmdbOverview:
          metadata?.overview ?? legacy?.overview ?? firstItem?.tmdbOverview,
      tmdbRating: metadata?.rating ?? legacy?.rating ?? firstItem?.tmdbRating,
      tmdbReleaseDate: metadata?.releaseDate ?? legacy?.releaseDate,
      tmdbPosterUrl: poster.url,
      posterCachePath: poster.cachePath,
      versions: versions
          .map((version) => MediaLibraryVersionGroup(
                key: version.key,
                label: version.label,
                episodes: version.videos
                    .map((video) => episodeFor(video, versionKey: version.key))
                    .toList(growable: false),
              ))
          .toList(growable: false),
      episodes: group.videos.map(episodeFor).toList(growable: false),
    );
  }

  MediaLibraryEpisode _episode(
    CloudSource source,
    CloudFileEntry video,
    CloudMediaIndexItem? item, {
    required TmdbMetadata? metadata,
    required TmdbEpisodeSection? episodeSection,
    required CloudResourceTmdbRecord? legacy,
    required bool useIndexedMetadata,
    required String? posterUrl,
    required String? posterCachePath,
    String? playbackVersionKey,
  }) {
    final remoteId = video.id.trim().isEmpty ? video.remotePath : video.id;
    final fallback = useIndexedMetadata ? item : null;
    return MediaLibraryEpisode.cloud(
      stableId: remoteId,
      name: video.name,
      sourceId: source.id,
      sourceName: source.name,
      isAvailable: source.enabled,
      remoteId: remoteId,
      remotePath: video.remotePath,
      tmdbTitle: metadata?.title ?? legacy?.title ?? fallback?.tmdbTitle,
      tmdbOriginalTitle: metadata?.originalTitle ??
          legacy?.originalTitle ??
          fallback?.tmdbOriginalTitle,
      tmdbOverview:
          metadata?.overview ?? legacy?.overview ?? fallback?.tmdbOverview,
      tmdbRating: metadata?.rating ?? legacy?.rating ?? fallback?.tmdbRating,
      tmdbPosterUrl: posterUrl,
      tmdbBackdropUrl: metadata?.imageOverride.backdrop ??
          metadata?.backdropUrl ??
          legacy?.imageOverride.backdrop ??
          legacy?.backdropUrl ??
          fallback?.tmdbBackdropUrl,
      posterCachePath: posterCachePath,
      size: video.size,
      modifiedAt: video.modifiedAt,
      seasonNumber: video.seasonNumber ?? item?.seasonNumber,
      episodeSection: episodeSection,
      episodeNumber: item?.episodeMatchPending == true
          ? null
          : video.episodeNumber ?? item?.episodeNumber,
      playbackVersionKey: playbackVersionKey ?? video.playbackVersionKey,
      sharedFromVersionLabel: video.sharedFromVersionLabel,
      subtitleRemotePaths: item?.subtitlePaths ?? const <String>[],
      subtitleRemoteRefs: item?.subtitleRefs ?? const <CloudRemoteRef>[],
      releaseTags: video.releaseTags,
    );
  }

  List<String> _genres(
    List<String>? workGenres,
    List<String>? legacyGenres,
    Iterable<String> indexedGenres,
  ) {
    final preferred = workGenres?.isNotEmpty == true
        ? workGenres!
        : legacyGenres?.isNotEmpty == true
            ? legacyGenres!
            : indexedGenres;
    return preferred
        .map((genre) => genre.trim())
        .where((genre) => genre.isNotEmpty)
        .toSet()
        .toList(growable: false);
  }
}

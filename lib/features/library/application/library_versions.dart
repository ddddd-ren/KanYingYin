import 'dart:convert';

import 'package:kanyingyin/features/library/application/media_card_info.dart';
import 'package:kanyingyin/features/library/application/media_technical_badges.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/services/cloud/cloud_media_library.dart';
import 'package:path/path.dart' as p;

/// 版本列表仅用来比较和选择，播放时始终交回原始作品和真实文件。
class LibraryVersion {
  LibraryVersion(this.series, this.label, this.episodes, String? versionKey)
      : key = jsonEncode(
            [series.sourceKind.name, series.sourceId, series.key, versionKey]);

  final MediaLibrarySeries series;
  final String key;
  final String label;
  final List<MediaLibraryEpisode> episodes;
  bool get available =>
      series.isAvailable && episodes.any((item) => item.isAvailable);
  late final String technicalSummary = _technicalSummary();

  String _technicalSummary() {
    final resolution = <String>{};
    final codecs = <String>{};
    final ranges = <String>{};
    var bytes = 0;
    var unknownSize = false;
    for (final episode in episodes) {
      final local = episode.localItem;
      final size = episode.size ?? 0;
      if (size <= 0) unknownSize = true;
      if (size > 0) bytes += size;
      final badges = episodeBadges(episode);
      final parsedResolution = badges
          .where((badge) => badge.kind == MediaTechnicalBadgeKind.resolution)
          .firstOrNull
          ?.label;
      final fallback = local?.videoWidth != null && local?.videoHeight != null
          ? '${local!.videoWidth}×${local.videoHeight}'
          : episode.releaseTags.resolution;
      resolution.add(parsedResolution ?? fallback ?? '分辨率未知');
      final videoCodecs =
          badges.where((badge) => badge.kind == MediaTechnicalBadgeKind.codec);
      if (videoCodecs.isEmpty) codecs.add('编码未知');
      codecs.addAll(videoCodecs.map((badge) => badge.label));
      final dynamicRange = badges.where((badge) =>
          badge.kind == MediaTechnicalBadgeKind.hdr ||
          badge.kind == MediaTechnicalBadgeKind.dolbyVision);
      ranges.addAll(dynamicRange.map((badge) => badge.label));
      if (dynamicRange.isEmpty) ranges.add('HDR 未知');
    }
    return [
      resolution.join(' / '),
      codecs.join(' / '),
      ranges.join(' / '),
      if (bytes > 0)
        '${unknownSize ? '至少 ' : ''}${UnifiedMediaCardInfoBuilder.formatBytes(bytes)}'
      else
        '大小未知',
    ].join(' · ');
  }

  static List<MediaTechnicalBadge> episodeBadges(MediaLibraryEpisode episode) {
    final local = episode.localItem;
    return const MediaTechnicalBadgeResolver().resolve(
      names: [
        episode.name,
        if (local != null) local.path,
        if (local != null) ...local.originalNames,
        if (episode.remotePath != null) episode.remotePath!,
      ],
      releaseTags: [episode.releaseTags],
      resolution: local?.resolution,
      videoWidth: local?.videoWidth,
      videoHeight: local?.videoHeight,
    );
  }
}

class LibraryVersionIndex {
  LibraryVersionIndex(Iterable<MediaLibrarySeries> series) {
    for (final item in series) {
      final scope = scopeFor(item);
      _byScope.putIfAbsent(scope, () => []).add(item);
    }
  }

  final _byScope = <String, List<MediaLibrarySeries>>{};
  final _scopes = <MediaLibrarySeries, String>{};
  final _versions = <MediaLibrarySeries, List<LibraryVersion>>{};

  String scopeFor(MediaLibrarySeries series) => _scopes.putIfAbsent(
        series,
        () =>
            trustedIdentity(series) ??
            jsonEncode([series.sourceKind.name, series.sourceId, series.key]),
      );

  String? preferredFor(
      MediaLibrarySeries series, String? Function(String) read) {
    final scope = scopeFor(series);
    final current = read(scope);
    if (current != null || !scope.startsWith('tmdb:tv:')) return current;
    // 旧版按整部剧保存偏好，仅在当前季确实包含该版本时沿用。
    final legacy = read('tmdb:tv:${series.tmdbMetadata!.id}');
    if (legacy == null) return null;
    return optionsFor(series).any((option) => option.key == legacy)
        ? legacy
        : null;
  }

  static String? trustedIdentity(MediaLibrarySeries series) {
    final metadata = series.tmdbMetadata;
    if (metadata == null ||
        metadata.id <= 0 ||
        metadata.title.trim().isEmpty ||
        !metadata.matchConfidence.isFinite ||
        metadata.matchConfidence < 0.8 ||
        metadata.matchConfidence > 1 ||
        (series.mediaType != null && series.mediaType != metadata.mediaType)) {
      return null;
    }
    for (final episode in series.episodes) {
      final local = episode.localItem;
      if (local == null) continue;
      final item = local.tmdb;
      if (local.episodeMatchPending ||
          local.effectiveTmdbIdentity !=
              '${metadata.mediaType.name}:${metadata.id}' ||
          (item != null &&
              (item.id != metadata.id ||
                  item.mediaType != metadata.mediaType ||
                  !item.matchConfidence.isFinite ||
                  item.matchConfidence < .8 ||
                  item.matchConfidence > 1))) {
        return null;
      }
    }
    final identity = 'tmdb:${metadata.mediaType.name}:${metadata.id}';
    if (metadata.mediaType != TmdbMediaType.tv) return identity;
    final seasons = <int>{};
    final arrangements = <String?>{};
    for (final episode in series.episodes) {
      final season = episode.seasonNumber;
      if (season == null || season < 0) return null;
      seasons.add(season);
      arrangements.add(episode.episodeSection?.displayKey);
    }
    if (seasons.isEmpty || arrangements.length != 1) return null;
    final section = arrangements.single;
    final suffix = section == null ? '' : ':section:$section';
    return '$identity:seasons:${(seasons.toList()..sort()).join(',')}$suffix';
  }

  List<LibraryVersion> optionsFor(MediaLibrarySeries original) {
    final matches = _byScope[scopeFor(original)] ?? const [];
    final episodes = original.tmdbMetadata?.mediaType == TmdbMediaType.tv
        ? _episodeNumbers(original.episodes).toSet()
        : null;
    return [
      ..._versions.putIfAbsent(original, () => versionsOf(original)),
      for (final other in matches)
        if (other.key != original.key || other.sourceId != original.sourceId)
          for (final version
              in _versions.putIfAbsent(other, () => versionsOf(other)))
            if (episodes == null ||
                _episodeNumbers(version.episodes).any(episodes.contains))
              version,
    ];
  }

  // 互补目录和从其他版本借来的集数都不能证明存在另一份同集文件。
  static Iterable<(int, int)> _episodeNumbers(
      Iterable<MediaLibraryEpisode> episodes) sync* {
    for (final episode in episodes) {
      final season = episode.seasonNumber;
      final number = episode.episodeNumber;
      if (season != null &&
          season >= 0 &&
          number != null &&
          number > 0 &&
          episode.sharedFromVersionLabel == null) {
        yield (season, number);
      }
    }
  }

  static List<LibraryVersion> versionsOf(MediaLibrarySeries series) {
    if (series.versions.isNotEmpty) {
      return [
        for (final group in series.versions)
          if (group.episodes.isNotEmpty)
            LibraryVersion(series, group.label, group.episodes, group.key),
      ];
    }
    final episodes = series.episodes;
    if (episodes.length > 1 &&
        (series.mediaType ?? series.tmdbMetadata?.mediaType) ==
            TmdbMediaType.movie &&
        trustedIdentity(series) != null) {
      return [
        for (final episode in episodes)
          LibraryVersion(
              series,
              episode.localItem?.name ??
                  p.posix.basename(episode.remotePath ?? episode.name),
              [episode],
              episode.stableId),
      ];
    }
    // 已确认同季同集有多个发行规格时才拆分，避免普通剧集因为单集画质变化被切开。
    if (episodes.length > 1 &&
        series.sourceKind == MediaSourceKind.local &&
        series.tmdbMetadata?.mediaType == TmdbMediaType.tv &&
        trustedIdentity(series) != null) {
      final seen = <(int, int), String>{};
      final groups = <String, List<MediaLibraryEpisode>>{};
      final proven = <String>{};
      final multipleSeasons = episodes.any(
        (episode) => episode.seasonNumber != episodes.first.seasonNumber,
      );
      for (final episode in episodes) {
        final local = episode.localItem;
        final profile = jsonEncode([
          if (multipleSeasons) episode.seasonNumber,
          local?.parentPath,
          local?.releaseGroup,
          local?.resolution,
          local?.codec
        ]);
        groups.putIfAbsent(profile, () => []).add(episode);
        final season = episode.seasonNumber;
        final number = episode.episodeNumber;
        if (season == null ||
            number == null ||
            season < 0 ||
            number <= 0 ||
            episode.sharedFromVersionLabel != null) {
          continue;
        }
        final previous = seen.putIfAbsent((season, number), () => profile);
        if (previous != profile) {
          proven.addAll([previous, profile]);
        }
      }
      // 不把独立存放的互补集或未知集单列为版本，也不猜测它们属于哪一套。
      if (proven.length > 1 && proven.length == groups.length) {
        return [
          for (final group in groups.entries)
            LibraryVersion(
                series,
                group.value.first.localItem?.name ?? group.value.first.name,
                group.value,
                group.key),
        ];
      }
    }
    return [LibraryVersion(series, series.sourceName, episodes, null)];
  }

  static List<MediaLibraryEpisode> playlistFor(
      MediaLibrarySeries series, MediaLibraryEpisode selected) {
    if (series.versions.isNotEmpty) return series.playbackEpisodesFor(selected);
    return versionsOf(series)
        .singleWhere((option) =>
            option.episodes.any((e) => e.stableId == selected.stableId))
        .episodes;
  }
}

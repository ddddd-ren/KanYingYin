import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:kanyingyin/features/library/application/media_library_classification.dart';
import 'package:kanyingyin/features/library/application/media_library_user_state.dart';
import 'package:kanyingyin/features/library/application/media_technical_badges.dart';
import 'package:kanyingyin/features/library/presentation/immersive_media_card.dart';
import 'package:kanyingyin/features/library/application/media_card_info.dart';
import 'package:kanyingyin/features/library/application/media_poster_summary.dart';
import 'package:kanyingyin/modules/cloud/cloud_file_entry.dart';
import 'package:kanyingyin/modules/cloud/cloud_resource_tmdb_record.dart';
import 'package:kanyingyin/modules/cloud/cloud_work_tmdb_record.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resource_collection.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_group_poster.dart';
import 'package:kanyingyin/services/cloud/cloud_media_library.dart';

enum CloudResourceCardKind { media, directory }

class CloudResourceCardViewData {
  CloudResourceCardViewData({
    required this.kind,
    required this.title,
    required this.subtitle,
    required this.details,
    required List<ImmersiveMediaCardBadge> badges,
    required this.isScraping,
    this.unifiedSubtitle = '',
    this.unifiedDetails = '',
    this.posterSummary,
    this.unifiedBadges = const <ImmersiveMediaCardBadge>[],
    this.technicalBadges = const <MediaTechnicalBadge>[],
    this.posterCachePath,
    this.posterUrl,
  }) : badges = List<ImmersiveMediaCardBadge>.unmodifiable(badges);

  factory CloudResourceCardViewData.fromEntry({
    required CloudFileEntry entry,
    required CloudResourceTmdbRecord? record,
    required bool scraping,
    required bool hasSubtitle,
    String sourceName = '',
    String? fallbackTitle,
    CloudResourceMediaGroup? group,
    MediaLibrarySeries? librarySeries,
    MediaLibraryUserState? userState,
    MediaClassificationMode classificationMode =
        MediaClassificationMode.conservative,
  }) {
    final hasMetadata = record?.status == CloudResourceTmdbStatus.matched ||
        record?.status == CloudResourceTmdbStatus.conflict;
    final poster = group == null
        ? null
        : cloudGroupPoster(group,
            seasonNumber: group.seasonNumber ?? entry.seasonNumber);
    final override = record?.imageOverride.posterForSeason(entry.seasonNumber);
    final kind = !entry.isDirectory || hasMetadata
        ? CloudResourceCardKind.media
        : CloudResourceCardKind.directory;
    final cached =
        record == null && librarySeries?.tmdbTitle?.trim().isNotEmpty == true
            ? librarySeries
            : null;
    final effectiveTitle =
        (record?.customTitle ?? record?.title ?? cached?.tmdbTitle)?.trim();
    final title =
        group?.isSeries == true && (group?.displaySeasonNumber ?? 0) > 1
            ? group!.displayName
            : effectiveTitle != null && effectiveTitle.isNotEmpty
                ? effectiveTitle
                : fallbackTitle ?? record?.effectiveTitle ?? entry.name;
    final badges = <ImmersiveMediaCardBadge>[];
    final status = _episodeStatus(
        group,
        _scrapeBadge(
          record?.status ??
              (cached == null ? null : CloudResourceTmdbStatus.matched),
          scraping: scraping,
        ));
    if (kind == CloudResourceCardKind.media) {
      if (!entry.isDirectory && hasSubtitle) {
        badges.add(
          const ImmersiveMediaCardBadge(
            icon: Icons.closed_caption_outlined,
            label: '有字幕',
          ),
        );
      }
      badges.add(status);
    }

    final series = kind == CloudResourceCardKind.directory
        ? null
        : librarySeries ??
            MediaLibrarySeries(
              key: entry.id,
              seriesKey: record?.effectiveTitle ?? entry.name,
              title: title,
              sourceKind: MediaSourceKind.cloud,
              sourceId: entry.id,
              sourceName: sourceName.isEmpty ? '网盘' : '来源：$sourceName',
              isAvailable: true,
              episodes: [
                MediaLibraryEpisode.cloud(
                  stableId: entry.id,
                  name: entry.name,
                  sourceId: entry.id,
                  sourceName: sourceName.isEmpty ? '网盘' : '来源：$sourceName',
                  isAvailable: true,
                  remoteId: entry.id,
                  remotePath: entry.remotePath,
                  size: entry.size,
                  modifiedAt: entry.modifiedAt,
                  seasonNumber: entry.seasonNumber,
                  episodeNumber: entry.episodeNumber,
                  episodeSection: group?.episodeSection,
                  subtitleRemotePaths:
                      hasSubtitle ? const ['/subtitle.srt'] : const [],
                  releaseTags: entry.releaseTags,
                ),
              ],
              tmdbTitle: hasMetadata ? record?.title : null,
              tmdbRating: hasMetadata ? record?.rating : null,
              tmdbReleaseDate: hasMetadata ? record?.releaseDate : null,
              tmdbPosterUrl: hasMetadata
                  ? poster?.url ?? override ?? record?.posterUrl
                  : null,
              mediaType: record?.mediaType ??
                  (entry.seasonNumber != null || entry.episodeNumber != null
                      ? TmdbMediaType.tv
                      : TmdbMediaType.movie),
              genres: record?.genres ?? const [],
            );
    final unified = series != null
        ? UnifiedMediaCardInfoBuilder.forSeries(
            series,
            scrapeBadge: status,
            userState: userState,
            classificationMode: classificationMode,
          )
        : null;
    final details = <String>[];
    final rating = hasMetadata ? record?.rating : null;
    if (rating != null) details.add('${rating.toStringAsFixed(1)} ★');
    if (series != null &&
        (hasMetadata ||
            librarySeries != null ||
            userState?.categoryOverride != null)) {
      final label = _classificationLabel(series, userState, classificationMode);
      if (label != null) details.add(label);
    }
    final year = hasMetadata ? _releaseYear(record?.releaseDate) : null;
    if (year != null) details.add(year);
    if (!entry.isDirectory) {
      details.add(_formatBytes(entry.size));
      final modifiedAt = entry.modifiedAt;
      if (modifiedAt != null) details.add(_formatDate(modifiedAt));
    }
    return CloudResourceCardViewData(
      kind: kind,
      title: title,
      subtitle: title == entry.name ? '' : entry.name,
      details: details.join('  ·  '),
      badges: badges,
      isScraping: scraping,
      unifiedSubtitle: unified?.subtitle ?? '',
      unifiedDetails: unified?.details ?? '',
      posterSummary: unified?.posterSummary,
      unifiedBadges: unified?.badges ?? const <ImmersiveMediaCardBadge>[],
      technicalBadges:
          unified?.technicalBadges ?? const <MediaTechnicalBadge>[],
      posterCachePath: hasMetadata
          ? poster != null
              ? poster.cachePath
              : override == null
                  ? record?.posterCachePath
                  : null
          : cached?.posterCachePath,
      posterUrl: hasMetadata
          ? poster?.url ?? override ?? record?.posterUrl
          : cached?.tmdbPosterUrl,
    );
  }

  factory CloudResourceCardViewData.fromGroup({
    required CloudResourceMediaGroup group,
    required bool scraping,
    bool hasSubtitle = false,
    String sourceName = '',
    MediaLibrarySeries? librarySeries,
    MediaLibraryUserState? userState,
    MediaClassificationMode classificationMode =
        MediaClassificationMode.conservative,
  }) {
    final record = group.workRecord;
    final matched = record?.status == CloudWorkTmdbStatus.matched ||
        group.record?.status == CloudResourceTmdbStatus.matched;
    final metadata = record?.metadata ??
        group.record?.toMetadata(
            matchConfidence: group.record?.verifiedConfidence ?? 0);
    final poster = cloudGroupPoster(group);
    final series = librarySeries ??
        MediaLibrarySeries(
          key: group.stableKey,
          seriesKey: group.seriesName,
          title: group.displayName,
          sourceKind: MediaSourceKind.cloud,
          sourceId: sourceName,
          sourceName: sourceName.isEmpty ? '网盘' : '来源：$sourceName',
          isAvailable: true,
          episodes: [
            for (final video in group.videos)
              MediaLibraryEpisode.cloud(
                stableId: video.id,
                name: video.name,
                sourceId: sourceName.isEmpty ? 'cloud' : sourceName,
                sourceName: sourceName.isEmpty ? '网盘' : '来源：$sourceName',
                isAvailable: true,
                remoteId: video.id,
                remotePath: video.remotePath,
                size: video.size,
                modifiedAt: video.modifiedAt,
                seasonNumber: video.seasonNumber,
                episodeNumber: video.episodeNumber,
                episodeSection: group.episodeSection,
                subtitleRemotePaths:
                    hasSubtitle ? const ['/subtitle.srt'] : const [],
                releaseTags: video.releaseTags,
              ),
          ],
          tmdbTitle: matched ? metadata?.title : null,
          tmdbRating: matched ? metadata?.rating : null,
          tmdbReleaseDate: matched ? metadata?.releaseDate : null,
          tmdbPosterUrl: matched ? poster.url : null,
          mediaType: metadata?.mediaType ?? group.record?.mediaType,
          genres: metadata?.genres ?? group.record?.genres ?? const [],
          tmdbMetadata: metadata,
        );
    final status = _episodeStatus(group, _groupBadge(group, scraping));
    final unified = UnifiedMediaCardInfoBuilder.forSeries(
      series,
      scrapeBadge: status,
      userState: userState,
      classificationMode: classificationMode,
    );
    final details = <String>[];
    final rating = metadata?.rating;
    if (rating != null) details.add('${rating.toStringAsFixed(1)} ★');
    final label = _classificationLabel(series, userState, classificationMode);
    if (label != null) details.add(label);
    final year = _releaseYear(metadata?.releaseDate);
    if (year != null) details.add(year);
    if (group.isSeries) {
      details.add('${group.uniqueEpisodeCount} 集');
    } else if (group.videos.isNotEmpty) {
      details.add(_formatBytes(group.videos.first.size));
    }
    return CloudResourceCardViewData(
      kind: CloudResourceCardKind.media,
      title: group.displayName,
      subtitle: '',
      details: details.join('  ·  '),
      badges: <ImmersiveMediaCardBadge>[status],
      isScraping: scraping,
      unifiedSubtitle: unified.subtitle,
      unifiedDetails: unified.details,
      posterSummary: unified.posterSummary,
      unifiedBadges: unified.badges,
      technicalBadges: unified.technicalBadges,
      posterCachePath: matched ? poster.cachePath : null,
      posterUrl: matched ? poster.url : null,
    );
  }

  final CloudResourceCardKind kind;
  final String title;
  final String subtitle;
  final String details;
  final List<ImmersiveMediaCardBadge> badges;
  final bool isScraping;
  final String unifiedSubtitle;
  final String unifiedDetails;
  final MediaPosterSummary? posterSummary;
  final List<ImmersiveMediaCardBadge> unifiedBadges;
  final List<MediaTechnicalBadge> technicalBadges;
  final String? posterCachePath;
  final String? posterUrl;

  static ImmersiveMediaCardBadge _episodeStatus(
          CloudResourceMediaGroup? group, ImmersiveMediaCardBadge badge) =>
      badge.label == '已刮削' && group?.missingEpisodeTitles == true
          ? const ImmersiveMediaCardBadge(
              icon: Icons.image_search_outlined, label: '集名待补全')
          : badge;

  static ImmersiveMediaCardBadge _groupBadge(
          CloudResourceMediaGroup group, bool scraping) =>
      group.hasConflictingWork
          ? _workScrapeBadge(CloudWorkTmdbStatus.conflict, scraping: scraping)
          : group.isWorkScoped && group.workRecord != null
              ? _workScrapeBadge(group.workRecord?.status, scraping: scraping)
              : _scrapeBadge(group.record?.status, scraping: scraping);

  static String scrapeLabel(CloudResourceMediaGroup group) =>
      _episodeStatus(group, _groupBadge(group, false)).label;

  static ImmersiveMediaCardBadge _scrapeBadge(
    CloudResourceTmdbStatus? status, {
    required bool scraping,
  }) {
    if (scraping) {
      return const ImmersiveMediaCardBadge(
        icon: Icons.image_search_outlined,
        label: '刮削中',
        loading: true,
      );
    }
    final label = switch (status) {
      CloudResourceTmdbStatus.matched => '已刮削',
      CloudResourceTmdbStatus.unmatched => '未匹配',
      CloudResourceTmdbStatus.failed => '刮削失败',
      CloudResourceTmdbStatus.conflict => '需要确认',
      CloudResourceTmdbStatus.unchecked || null => '未刮削',
    };
    return ImmersiveMediaCardBadge(
      icon: Icons.image_search_outlined,
      label: label,
    );
  }

  static ImmersiveMediaCardBadge _workScrapeBadge(
    CloudWorkTmdbStatus? status, {
    required bool scraping,
  }) {
    if (scraping) {
      return const ImmersiveMediaCardBadge(
        icon: Icons.image_search_outlined,
        label: '刮削中',
        loading: true,
      );
    }
    final label = switch (status) {
      CloudWorkTmdbStatus.matched => '已刮削',
      CloudWorkTmdbStatus.unmatched => '未匹配',
      CloudWorkTmdbStatus.failed => '刮削失败',
      CloudWorkTmdbStatus.conflict => '需要确认',
      CloudWorkTmdbStatus.unchecked || null => '未刮削',
    };
    return ImmersiveMediaCardBadge(
      icon: Icons.image_search_outlined,
      label: label,
    );
  }

  static String? _classificationLabel(
    MediaLibrarySeries series,
    MediaLibraryUserState? userState,
    MediaClassificationMode mode,
  ) {
    final result = const MediaClassificationResolver()
        .resolve(series, state: userState, mode: mode);
    if (result.categories.isNotEmpty) return result.categories.join(' · ');
    if (userState?.categoryOverride != null) return '未分类';
    return switch (series.mediaType) {
      TmdbMediaType.movie => '影片',
      TmdbMediaType.tv => '剧集',
      null => null,
    };
  }

  static String? _releaseYear(String? releaseDate) {
    if (releaseDate == null) return null;
    final match = RegExp(r'^(\d{4})').firstMatch(releaseDate.trim());
    if (match == null) return null;
    final year = int.tryParse(match.group(1)!);
    return year != null && year >= 1000 ? year.toString() : null;
  }

  static String _formatBytes(int bytes) {
    if (bytes >= 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
    }
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    if (bytes >= 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '$bytes B';
  }

  static String _formatDate(DateTime value) {
    final month = value.month.toString().padLeft(2, '0');
    final day = value.day.toString().padLeft(2, '0');
    return '${value.year}-$month-$day';
  }
}

import 'package:kanyingyin/modules/cloud/cloud_file_entry.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_group_poster.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resource_collection.dart';
import 'package:kanyingyin/services/cloud/cloud_playback_resolver.dart';
import 'package:kanyingyin/services/cloud/cloud_remote_ref.dart';

typedef CloudResourceSubtitleResolver = CloudRemoteRef? Function(
  CloudFileEntry video,
);

class CloudResourcePlaybackRequest {
  CloudResourcePlaybackRequest({
    required this.seriesTitle,
    this.workKey,
    this.legacySeriesTitles = const <String>[],
    required List<CloudPlaybackTarget> targets,
    required this.selectedStableId,
  }) : targets = List<CloudPlaybackTarget>.unmodifiable(targets);

  final String seriesTitle;
  final String? workKey;
  final List<String> legacySeriesTitles;
  final List<CloudPlaybackTarget> targets;
  final String selectedStableId;
}

CloudResourcePlaybackRequest buildCloudResourcePlaybackRequest({
  required String sourceId,
  required CloudResourceMediaGroup group,
  required CloudFileEntry selected,
  required CloudResourceSubtitleResolver subtitleFor,
  List<String>? legacySeriesTitles,
}) {
  List<CloudFileEntry>? seasonVideos;
  final versionKey = selected.playbackVersionKey;
  if (versionKey != null) {
    final versions = [
      ...group.versions,
      ...group.seasons.expand((season) => season.versions),
    ];
    for (final version in versions) {
      if (version.key == versionKey) {
        seasonVideos = version.videos;
        break;
      }
    }
    if (seasonVideos == null) throw ArgumentError('选中的剧集版本已不存在');
  }
  for (final season in group.seasons) {
    if (seasonVideos != null) break;
    if (season.videos.any((video) => _sameEntry(video, selected))) {
      seasonVideos = season.videos;
      break;
    }
  }
  final videos = seasonVideos ?? group.videos;
  final posters = <int?, ({String? url, String? cachePath})>{};
  final targets = videos.map((video) {
    final subtitle = subtitleFor(video);
    final seasonNumber = group.seasonNumber ?? video.seasonNumber;
    final poster = posters.putIfAbsent(
      seasonNumber,
      () => cloudGroupPoster(group, seasonNumber: seasonNumber),
    );
    return CloudPlaybackTarget(
      sourceId: sourceId,
      remoteId: video.id,
      remotePath: video.remotePath,
      stableId: '$sourceId:${video.id}:${video.remotePath}',
      title: video.name,
      episodeNumber: video.episodeNumber,
      subtitleRemoteId: subtitle?.id,
      subtitleRemotePath: subtitle?.path,
      posterUrl: poster.url,
      posterCachePath: poster.cachePath,
      size: video.size,
      modifiedAt: video.modifiedAt,
    );
  }).toList(growable: false);
  final selectedTargets = targets
      .where(
        (target) =>
            target.remoteId == selected.id &&
            target.remotePath == selected.remotePath,
      )
      .toList(growable: false);
  if (selectedTargets.length != 1) {
    throw ArgumentError('选中的网盘视频不在播放列表中');
  }
  return CloudResourcePlaybackRequest(
    seriesTitle: group.displayName,
    workKey: group.workKey,
    legacySeriesTitles: legacySeriesTitles ?? group.legacySeriesTitles,
    targets: targets,
    selectedStableId: selectedTargets.single.stableId,
  );
}

bool _sameEntry(CloudFileEntry first, CloudFileEntry second) =>
    first.id == second.id && first.remotePath == second.remotePath;

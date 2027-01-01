import 'package:kanyingyin/modules/cloud/cloud_media_index_item.dart';
import 'package:kanyingyin/modules/cloud/cloud_media_tree.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/services/numbered_episode_name.dart';

/// 从已确认剧目的正季集数算出区间，按原始编号定位，不能按文件列表下标推算。
class CloudNumberedEpisodes {
  CloudNumberedEpisodes(TmdbMetadata metadata) {
    if (metadata.mediaType != TmdbMediaType.tv) return;
    final seasons = metadata.seasons.where((s) => s.seasonNumber > 0).toList()
      ..sort((a, b) => a.seasonNumber.compareTo(b.seasonNumber));
    var total = 0;
    for (final season in seasons) {
      if (season.seasonNumber != _ends.length + 1 || season.episodeCount <= 0) {
        _ends.clear();
        return;
      }
      total += season.episodeCount;
      _ends.add(total);
    }
  }

  final _ends = <int>[];

  bool get hasSeasonCounts => _ends.isNotEmpty;

  (int, int)? position(int number) {
    if (number < 1) return null;
    for (var i = 0; i < _ends.length; i++) {
      if (number <= _ends[i]) {
        return (i + 1, number - (i == 0 ? 0 : _ends[i - 1]));
      }
    }
    return null;
  }

  CloudMediaIndexItem map(CloudMediaIndexItem item) {
    final number = item.absoluteEpisodeNumber;
    if (number == null || item.manualEpisodeOverride) return item;
    final mapped = position(number);
    if (mapped == null ||
        (item.seasonNumber == mapped.$1 && item.episodeNumber == mapped.$2)) {
      return item;
    }
    return item
        .copyWith(seasonNumber: mapped.$1, episodeNumber: mapped.$2)
        .withEffectiveWorkTitle(item.seriesName);
  }

  static bool _canRepair(CloudMediaIndexItem item) {
    if (item.manualEpisodeOverride ||
        item.tmdbId != null ||
        item.episodeMatchPending ||
        item.absoluteEpisodeNumber != null ||
        CloudWorkIdentity.hasAbsoluteNumbers(item.workKey)) {
      return false;
    }
    if (item.mediaType == CloudMediaType.movie) {
      return item.workKey?.contains('|movie|') == true &&
          item.seasonNumber == null &&
          item.episodeNumber == null;
    }
    return item.mediaType == CloudMediaType.episode &&
        item.workKey?.contains('|work|') == true &&
        item.seasonNumber == 1 &&
        item.episodeNumber != null;
  }

  /// 旧版可能保存成独立电影或目录下的单季。已指定的季集和已迁移的记录不重复推算。
  static Map<String, CloudMediaIndexItem> repairs(
      List<CloudMediaIndexItem> items, List<CloudWorkIdentity> works) {
    if (!works.any((work) => work.usesAbsoluteNumbers)) return const {};
    final old = {
      for (final item in items)
        if (_canRepair(item)) item.remotePath: item,
    };
    if (old.isEmpty) return const {};
    final result = <String, CloudMediaIndexItem>{};
    for (final work in works.where((w) => w.usesAbsoluteNumbers)) {
      for (final episode in work.seasons.expand((s) => s.episodes)) {
        final item = old[episode.entry.remotePath];
        if (item == null ||
            item.sourceId != work.sourceId ||
            item.remoteId != episode.entry.id) {
          continue;
        }
        if (item.mediaType == CloudMediaType.episode &&
            NumberedEpisodeName.parse(item.remoteName)?.number !=
                item.episodeNumber) {
          continue;
        }
        result[item.remotePath] = CloudMediaIndexItem(
          sourceId: item.sourceId,
          remoteId: item.remoteId,
          remotePath: item.remotePath,
          name: item.name,
          remoteName: item.remoteName,
          displayName: episode.displayName,
          workKey: work.workKey,
          workRootId: work.root.id,
          workRootPath: work.root.remotePath,
          size: item.size,
          modifiedAt: item.modifiedAt,
          seriesName: work.displayTitle,
          seasonNumber: episode.seasonNumber,
          episodeNumber: episode.episodeNumber,
          absoluteEpisodeNumber: episode.episodeNumber,
          mediaType: CloudMediaType.episode,
          subtitlePaths: item.subtitlePaths,
          subtitleRefs: item.subtitleRefs,
          releaseTags: item.releaseTags,
        );
      }
    }
    return result;
  }
}

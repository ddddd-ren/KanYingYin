part of 'cloud_unified_collection.dart';

enum CloudWallDisplay {
  collection('合集'),
  season('分季'),
  episode('分集');

  const CloudWallDisplay(this.label);
  final String label;

  static CloudWallDisplay restore(Object? saved) =>
      values.where((mode) => mode.name == saved).firstOrNull ?? season;
}

// 在来源筛选和同季版本核对之后投影，不把临时展示键写回索引。
List<CloudWallCard> _projectCards(
    Iterable<CloudWallCard> input, CloudWallDisplay display, CloudWallSort sort,
    {required bool merge}) {
  final result = <CloudWallCard>[];
  final bySeries = <(String?, String), List<CloudWallCard>>{};
  for (final card in input) {
    final group = card.first.group;
    if (!group.isSeries) {
      result.add(card);
    } else if (display == CloudWallDisplay.episode) {
      result.addAll(_episodes(card));
    } else if (group.seasonNumber == null) {
      result.add(card);
    } else {
      // 已合并的同季版本均已通过完整的版本键核验。未确认的同名资源
      // 只允许在同一来源内单独成组，不能借另一季的编号加入已确认的合集。
      final identity = card.first._match?.identity;
      final title = group.seriesName.trim().toLowerCase();
      if (identity == null &&
          (group.workRecord != null || group.record != null || title.isEmpty)) {
        result.add(card);
        continue;
      }
      final scope = merge && identity != null ? null : card.first.source.id;
      (bySeries[(scope, identity ?? 'title:$title')] ??= []).add(card);
    }
  }
  for (final seasons in bySeries.values) {
    final numbers =
        seasons.map((c) => c.first.group.displaySeasonNumber).toSet();
    if (numbers.length < 2 ||
        (numbers.length != seasons.length &&
            seasons.first.first._match == null)) {
      result.addAll(seasons);
      continue;
    }
    seasons.sort((a, b) {
      final order = a.first.group.displaySeasonNumber!
          .compareTo(b.first.group.displaySeasonNumber!);
      return order != 0
          ? order
          : a.first.source.id.compareTo(b.first.source.id);
    });
    result.add(CloudWallCard(seasons.first.members, parts: seasons));
  }
  int updated(CloudWallCard card) => card.parts.isEmpty
      ? card.first.updated
      : card.parts.fold<int>(
          0,
          (time, part) =>
              part.first.updated > time ? part.first.updated : time);
  result.sort((a, b) {
    final order = switch (sort) {
      CloudWallSort.size => b.totalBytes.compareTo(a.totalBytes),
      CloudWallSort.recent => updated(b).compareTo(updated(a)),
      CloudWallSort.title => 0,
    };
    if (order != 0) return order;
    final title =
        a.seriesTitle.toLowerCase().compareTo(b.seriesTitle.toLowerCase());
    if (title != 0) return title;
    final x = a.first.group, y = b.first.group;
    final season =
        (x.displaySeasonNumber ?? -1).compareTo(y.displaySeasonNumber ?? -1);
    if (season != 0) return season;
    final episode = (x.displayEpisodeNumber(x.anchor) ?? -1)
        .compareTo(y.displayEpisodeNumber(y.anchor) ?? -1);
    return episode != 0 ? episode : x.stableKey.compareTo(y.stableKey);
  });
  return result;
}

Iterable<CloudWallCard> _episodes(CloudWallCard card) sync* {
  // 集号不明时每个文件独立。已有多版本按原版本键保留，选中后仍播放原季度列表。
  final episodes = <String, List<CloudWallResource>>{};
  for (final member in card.members) {
    final group = member.group;
    final buckets = <String, List<CloudFileEntry>>{};
    final separateFiles = group.hasPendingEpisodes ||
        (group.versions.isEmpty && member._match == null);
    final repeated = <int>{};
    if (separateFiles) {
      final seen = <int>{};
      for (final video in group.videos) {
        final number = video.episodeNumber;
        if (number != null && !seen.add(number)) repeated.add(number);
      }
    }
    String keyOf(CloudFileEntry file) {
      final number = file.episodeNumber;
      return number == null || number <= 0 || repeated.contains(number)
          ? 'file:${file.id}|${file.remotePath}'
          : number.toString();
    }

    for (final file in group.videos) {
      (buckets[keyOf(file)] ??= []).add(file);
    }
    final versions = <String, List<CloudResourceVersionGroup>>{};
    for (final version in group.versions.isNotEmpty
        ? group.versions
        : group.seasons.expand((s) => s.versions)) {
      for (final file in version.videos) {
        (versions[keyOf(file)] ??= []).add(CloudResourceVersionGroup(
            key: version.key, label: version.label, videos: [file]));
      }
    }
    for (final entry in buckets.entries) {
      final files = entry.value;
      final selected = CloudResourceSeasonGroup(
          seasonNumber: group.seasonNumber,
          videos: files,
          uniqueEpisodeCount: 1,
          metadata: group.seasonMetadata,
          versions: versions[entry.key]);
      final slice = CloudResourceMediaGroup(
          stableKey: '${group.stableKey}|episode:${entry.key}',
          workKey: group.workKey,
          workKeys: group.workKeys,
          displayName:
              files.first.name.replaceFirst(RegExp(r'\.[a-zA-Z0-9]{2,5}$'), ''),
          seriesName: group.seriesName,
          isSeries: true,
          videos: files,
          seasons: [selected],
          uniqueEpisodeCount: 1,
          seasonNumber: group.seasonNumber,
          episodeSection: group.episodeSection,
          seasonMetadata: group.seasonMetadata,
          record: group.record,
          workRecord: group.workRecord,
          isWorkScoped: group.isWorkScoped,
          hasPendingEpisodes: group.hasPendingEpisodes,
          hasConflictingWork: group.hasConflictingWork,
          versions: selected.versions);
      (episodes[entry.key] ??= [])
          .add(CloudWallResource(member.owner, slice, seasonResource: member));
    }
  }
  for (final members in episodes.values) {
    yield CloudWallCard(members);
  }
}

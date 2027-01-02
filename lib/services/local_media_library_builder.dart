import 'package:kanyingyin/modules/local/local_file_item.dart';
import 'package:kanyingyin/modules/local/local_media_index_item.dart';
import 'package:kanyingyin/modules/local/local_media_series_key.dart';
import 'package:kanyingyin/services/local_series_grouper.dart';
import 'package:path/path.dart' as p;

class LocalMediaLibraryBuilder {
  const LocalMediaLibraryBuilder();

  List<LocalMediaSeries> buildSeries(
    Iterable<LocalMediaIndexItem> items, {
    Map<String, String> sourceTitlesByMediaId = const <String, String>{},
    Map<String, List<String>> legacyTitlesByMediaId =
        const <String, List<String>>{},
  }) {
    // 重叠来源可收录同一路径。用本次投影对象取回对应索引，避免后一个来源覆盖前一个。
    final indexed = Map<LocalFileItem, LocalMediaIndexItem>.identity();
    final bySource = <String, List<LocalFileItem>>{};
    for (final item in items) {
      final file = item.toFileItem();
      indexed[file] = item;
      (bySource[item.sourceLocation.stableId] ??= []).add(file);
    }
    final grouped = bySource.values.expand(const LocalSeriesGrouper().group);

    final series = grouped.expand((group) {
      final episodes = group.episodes
          .map((item) => indexed[item]!)
          .toList(growable: false)
        ..sort(_compareEpisodes);
      final title = group.title.trim();
      final identity = episodes
          .map((item) => item.effectiveTmdbIdentity)
          .whereType<String>()
          .firstOrNull;
      final bySourceTitle = <String, List<LocalMediaIndexItem>>{};
      for (final episode in episodes) {
        final sourceTitle = sourceTitlesByMediaId[episode.id]?.trim();
        final displayTitle = sourceTitle?.isNotEmpty == true
            ? sourceTitle!
            : title.isEmpty
                ? _fallbackTitle(episode)
                : title;
        bySourceTitle.putIfAbsent(displayTitle, () => []).add(episode);
      }
      return bySourceTitle.entries.map((entry) => LocalMediaSeries(
            key: LocalMediaSeriesKey.build(
              sourceId: entry.value.first.sourceLocation.stableId,
              title: title,
              tmdbIdentity: identity,
              part: bySourceTitle.length > 1 ? entry.key : null,
            ),
            title: entry.key,
            legacyTitle: title,
            legacySeriesTitles: legacySeriesTitlesFor(
              entry.value.map((item) => item.id),
              legacyTitlesByMediaId,
            ),
            episodes: entry.value,
          ));
    }).toList();

    series.sort((a, b) {
      final modified = b.latestModified.compareTo(a.latestModified);
      if (modified != 0) return modified;
      return a.title.toLowerCase().compareTo(b.title.toLowerCase());
    });
    return series;
  }

  static List<String> legacySeriesTitlesFor(
    Iterable<String> mediaIds,
    Map<String, List<String>> titlesByMediaId,
  ) {
    final ids = mediaIds.toList(growable: false);
    if (ids.isEmpty) return const <String>[];
    return (titlesByMediaId[ids.first] ?? const <String>[])
        .where((title) =>
            ids.every((id) => (titlesByMediaId[id] ?? const <String>[]).any(
                  (candidate) => candidate.toLowerCase() == title.toLowerCase(),
                )))
        .toList(growable: false);
  }

  String _fallbackTitle(LocalMediaIndexItem item) {
    return item.seriesName.trim().isEmpty
        ? p.basename(item.parentPath)
        : item.seriesName;
  }

  int _compareEpisodes(
    LocalMediaIndexItem a,
    LocalMediaIndexItem b,
  ) {
    final season =
        (a.displaySeasonNumber ?? 0).compareTo(b.displaySeasonNumber ?? 0);
    if (season != 0) return season;
    final episode =
        (a.displayEpisodeNumber ?? 0).compareTo(b.displayEpisodeNumber ?? 0);
    if (episode != 0) return episode;
    return a.name.toLowerCase().compareTo(b.name.toLowerCase());
  }
}

class LocalMediaSeries {
  final String key;
  final String title;
  final String? legacyTitle;
  final List<String> legacySeriesTitles;
  final int? seasonNumber;
  final List<LocalMediaIndexItem> episodes;

  const LocalMediaSeries({
    required this.key,
    required this.title,
    required this.episodes,
    this.legacyTitle,
    this.legacySeriesTitles = const <String>[],
    this.seasonNumber,
  });

  int get episodeCount => episodes.length;

  String get displayTitle {
    final season = seasonNumber;
    if (season == 0) return '$title 特别篇';
    if (season != null && season > 0) {
      return '$title S${season.toString().padLeft(2, '0')}';
    }
    return title;
  }

  String? get cover {
    for (final item in episodes) {
      final value = item.cover;
      if (value != null && value.isNotEmpty) return value;
    }
    return null;
  }

  DateTime get latestModified {
    if (episodes.isEmpty) {
      return DateTime.fromMillisecondsSinceEpoch(0);
    }
    return episodes
        .map((item) => item.modified)
        .reduce((a, b) => a.isAfter(b) ? a : b);
  }
}

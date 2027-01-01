import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/services/episode_name_parser.dart';
import 'package:kanyingyin/services/media_name_analyzer.dart';

/// 一套 TMDB 编排中的一个分组。跨标准季的分组按保存所需的标准季拆开，
/// 组内序号仍按拆分前的完整顺序计算。
final class TmdbEpisodeSection {
  TmdbEpisodeSection._(this.group, this.seasonNumber, this.items);

  final TmdbEpisodeGroup group;
  final int seasonNumber;
  final List<TmdbSectionEpisode> items;

  String get name => items.first.entry.groupName;
  int get groupOrder => items.first.entry.groupOrder;
  (String, int, int) get key => (group.id, groupOrder, seasonNumber);

  // 分组排序可能从 0 开始，也可能含特别篇，不能直接当成季号。
  late final int? seasonHint = seasonFromName(name);
  late final byEpisode = {
    for (final item in items) item.entry.episodeNumber: item,
  };
  late final byOrdinal = {for (final item in items) item.ordinal: item};

  bool sameMappingAs(TmdbEpisodeSection other) {
    if (key != other.key ||
        seasonHint != other.seasonHint ||
        items.length != other.items.length) {
      return false;
    }
    for (final (index, item) in items.indexed) {
      final next = other.items[index];
      if (item.ordinal != next.ordinal ||
          item.entry.episodeId != next.entry.episodeId ||
          item.entry.episodeNumber != next.entry.episodeNumber) {
        return false;
      }
    }
    return true;
  }

  static final _ordinalSeason = RegExp(
    r'(?<![a-z0-9])(\d{1,2})(?:st|nd|rd|th)[ ._-]*season(?![a-z0-9])',
    caseSensitive: false,
  );

  static int? seasonFromName(String name) {
    if (MediaNameAnalyzer.isMultiSeasonDirectory(name)) return null;
    final match = MediaNameAnalyzer.directorySeasonPattern.firstMatch(name);
    return EpisodeNameParser.parseNumber(
        match?[1] ?? match?[2] ?? _ordinalSeason.firstMatch(name)?[1]);
  }

  static final _cache = Expando<List<TmdbEpisodeSection>>();
  static final _displayCache = Expando<Map<(int, int), TmdbEpisodeSection>>();

  /// 展示时只拆分唯一正季的季度编排。不同平台的排序和真实多季均保留标准号。
  static TmdbEpisodeSection? displayFor(
    TmdbMetadata? metadata,
    int? seasonNumber,
    int? episodeNumber,
  ) {
    if (metadata == null ||
        metadata.id <= 0 ||
        metadata.episodeGroups.isEmpty ||
        seasonNumber == null ||
        seasonNumber <= 0 ||
        episodeNumber == null ||
        episodeNumber <= 0) {
      return null;
    }
    final display = _displayCache[metadata] ??= _displaySections(metadata);
    return display[(seasonNumber, episodeNumber)];
  }

  /// 旧索引可能把展示季写成待确认的标准季。只有唯一可展示的分组能解释该值。
  static TmdbEpisodeSection? virtualSeason(TmdbMetadata metadata, int? hint) {
    if (hint == null || hint <= 0) return null;
    final section = verified(metadata)
        .where((s) => s.group.type == 6 && s.seasonHint == hint)
        .singleOrNull;
    if (section == null || section.seasonNumber == hint) return null;
    return displayFor(metadata, section.seasonNumber,
        section.items.first.entry.episodeNumber);
  }

  static Map<(int, int), TmdbEpisodeSection> _displaySections(
      TmdbMetadata metadata) {
    final regular = metadata.seasons
        .where((season) =>
            season.seasonNumber > 0 &&
            (season.id > 0 ||
                season.episodeCount > 0 ||
                season.episodes.isNotEmpty))
        .singleOrNull;
    if (regular == null) return const {};
    final sections = verified(metadata)
        .where((section) =>
            section.group.type == 6 &&
            section.seasonNumber == regular.seasonNumber &&
            (section.seasonHint ?? 0) > 0)
        .toList();
    if (sections.isEmpty ||
        sections.map((s) => s.group.id).toSet().length != 1 ||
        sections.map((s) => s.seasonHint).toSet().length != sections.length) {
      return const {};
    }
    final result = <(int, int), TmdbEpisodeSection>{};
    for (final section in sections) {
      // 特别篇混入正片、组内缺号或同一集出现两次时不能推断分季。
      if (section.items.last.ordinal != section.items.length ||
          section.group.entries
                  .where((entry) => entry.groupOrder == section.groupOrder)
                  .length !=
              section.items.length) {
        return const {};
      }
      for (final item in section.items) {
        final position = (section.seasonNumber, item.entry.episodeNumber);
        if (result.containsKey(position)) return const {};
        result[position] = section;
      }
    }
    return result;
  }

  String get displayKey =>
      '${group.id}:$groupOrder:${seasonHint ?? seasonNumber}';

  static List<TmdbEpisodeSection> verified(TmdbMetadata metadata) {
    if (metadata.mediaType != TmdbMediaType.tv ||
        metadata.episodeGroups.isEmpty) {
      return const [];
    }
    return _cache[metadata] ??= List.unmodifiable(_build(metadata));
  }

  static Iterable<TmdbEpisodeSection> _build(TmdbMetadata metadata) sync* {
    final catalog = <(int, int), TmdbEpisodeMetadata>{};
    final duplicates = <(int, int)>{};
    final episodeIds = <int>{};
    final duplicateIds = <int>{};
    for (final season in metadata.seasons) {
      for (final episode in season.episodes) {
        final position = (season.seasonNumber, episode.episodeNumber);
        if (catalog.containsKey(position)) duplicates.add(position);
        if (!episodeIds.add(episode.id)) duplicateIds.add(episode.id);
        catalog[position] = episode;
      }
    }
    for (final group in metadata.episodeGroups) {
      if (group.id.trim().isEmpty ||
          group.entries.length < (group.episodeCount ?? 0)) {
        continue;
      }
      final sections = <int, List<TmdbEpisodeGroupEntry>>{};
      for (final entry in group.entries) {
        (sections[entry.groupOrder] ??= []).add(entry);
      }
      for (final order in sections.keys.toList()..sort()) {
        final entries = sections[order]!
          ..sort((a, b) => a.order.compareTo(b.order));
        final ids = <int>{};
        final bySeason = <int, List<TmdbSectionEpisode>>{};
        for (final (index, entry) in entries.indexed) {
          final position = (entry.seasonNumber, entry.episodeNumber);
          final episode = catalog[position];
          // 先核验完整分组。过滤坏记录后再编序会把后面的文件全部错移。
          if (entry.groupName != entries.first.groupName ||
              entry.order != index ||
              entry.episodeId <= 0 ||
              entry.episodeNumber <= 0 ||
              duplicateIds.contains(entry.episodeId) ||
              !ids.add(entry.episodeId) ||
              duplicates.contains(position) ||
              episode == null ||
              episode.id != entry.episodeId) {
            bySeason.clear();
            break;
          }
          (bySeason[entry.seasonNumber] ??= []).add((
            ordinal: index + 1,
            entry: entry,
            episode: episode,
          ));
        }
        for (final item in bySeason.entries) {
          yield TmdbEpisodeSection._(
            group,
            item.key,
            List.unmodifiable(item.value),
          );
        }
      }
    }
  }
}

/// ordinal 是供文件名及界面使用的组内序号，entry 保留 TMDB 原始顺序和标准坐标。
typedef TmdbSectionEpisode = ({
  int ordinal,
  TmdbEpisodeGroupEntry entry,
  TmdbEpisodeMetadata episode,
});

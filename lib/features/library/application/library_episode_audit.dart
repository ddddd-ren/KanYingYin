import 'package:kanyingyin/services/cloud/cloud_media_library.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';

class LibrarySeasonAudit {
  const LibrarySeasonAudit({
    required this.number,
    required this.expected,
    required this.present,
    required this.missing,
    required this.unaired,
    required this.uncertain,
    required this.duplicates,
    required this.shared,
  });

  final int number;
  final int? expected;
  final Set<int> present;
  final List<int> missing;
  final List<int> unaired;
  final List<int> uncertain;
  final List<int> duplicates;
  final List<int> shared;

  bool get hasProblems =>
      missing.isNotEmpty ||
      unaired.isNotEmpty ||
      uncertain.isNotEmpty ||
      duplicates.isNotEmpty;
}

class LibraryEpisodeAudit {
  const LibraryEpisodeAudit({
    required this.isSeries,
    required this.seasons,
    required this.specialCount,
    required this.invalidCount,
  });

  final bool isSeries;
  final List<LibrarySeasonAudit> seasons;
  final int specialCount;
  final int invalidCount;

  bool get hasProblems =>
      invalidCount > 0 || seasons.any((season) => season.hasProblems);

  static LibraryEpisodeAudit inspect(
    MediaLibrarySeries series, {
    DateTime? today,
  }) {
    final isSeries = series.mediaType == null
        ? series.episodes.any((episode) =>
            episode.seasonNumber != null || episode.episodeNumber != null)
        : series.mediaType!.name == 'tv';
    if (!isSeries) {
      return const LibraryEpisodeAudit(
          isSeries: false, seasons: [], specialCount: 0, invalidCount: 0);
    }
    final now = today ?? DateTime.now();
    final metadata = series.tmdbMetadata;
    final groups = <int, List<MediaLibraryEpisode>>{};
    var specialCount = 0;
    var invalidCount = 0;
    for (final episode in series.episodes) {
      final season = episode.displaySeasonNumber;
      final number = episode.displayEpisodeNumber;
      if (season == null || number == null || number <= 0 || season < 0) {
        if (season == 0 || number == 0) {
          specialCount++;
        } else {
          invalidCount++;
        }
        continue;
      }
      if (season == 0) {
        specialCount++;
        continue;
      }
      groups.putIfAbsent(season, () => []).add(episode);
    }
    final expectedSeasons = <int, TmdbSeasonMetadata>{
      for (final season in metadata?.seasons ?? const <TmdbSeasonMetadata>[])
        if (season.seasonNumber > 0) season.seasonNumber: season,
    };
    final seasons = <LibrarySeasonAudit>[];
    // 作品资料含完整季表，缺集统计只检查媒体库已有文件的季度。
    for (final number in groups.keys.toList()..sort()) {
      final episodes = groups[number]!;
      final numbers = <int>{};
      final duplicates = <int>{};
      for (final episode in episodes) {
        final current = episode.displayEpisodeNumber;
        if (current != null) numbers.add(current);
      }
      final versionGroups = series.versions;
      if (versionGroups.isEmpty) {
        final seen = <int>{};
        for (final episode in episodes) {
          final current = episode.displayEpisodeNumber;
          if (current != null && !seen.add(current)) duplicates.add(current);
        }
      } else {
        for (final version in versionGroups) {
          final seen = <int>{};
          for (final episode in version.episodes.where(
            (item) =>
                item.displaySeasonNumber == number &&
                item.displayEpisodeNumber != null,
          )) {
            final current = episode.displayEpisodeNumber!;
            if (!seen.add(current)) duplicates.add(current);
          }
        }
      }
      // 缺集只检查当前展示组，播出日期仍从对应的标准单集读取。
      final section = episodes.first.episodeSection;
      final expectedMetadata = expectedSeasons[number];
      final int? expected =
          section?.items.length ?? expectedMetadata?.episodeCount;
      final missing = <int>[];
      final unaired = <int>[];
      final uncertain = <int>[];
      if (expected != null && expected > 0) {
        for (var index = 1; index <= expected; index++) {
          if (numbers.contains(index)) continue;
          final info = section?.byOrdinal[index]?.episode ??
              expectedMetadata?.episodes
                  .where((episode) => episode.episodeNumber == index)
                  .firstOrNull;
          final airDate = info?.airDate;
          final parsedDate =
              airDate == null ? null : DateTime.tryParse(airDate);
          if (parsedDate != null && parsedDate.isAfter(now)) {
            unaired.add(index);
          } else if (parsedDate == null) {
            uncertain.add(index);
          } else {
            missing.add(index);
          }
        }
      } else {
        // 没有季集资料时只报告能从当前文件序列推断出的内部空洞，标为待核实。
        final max =
            numbers.fold<int>(0, (value, item) => item > value ? item : value);
        for (var index = 1; index < max; index++) {
          if (!numbers.contains(index)) uncertain.add(index);
        }
      }
      final shared = episodes
          .where((episode) =>
              episode.sharedFromVersionLabel?.trim().isNotEmpty == true)
          .map((episode) => episode.displayEpisodeNumber!)
          .toSet()
          .toList()
        ..sort();
      seasons.add(LibrarySeasonAudit(
        number: number,
        expected: expected,
        present: numbers,
        missing: missing,
        unaired: unaired,
        uncertain: uncertain,
        duplicates: duplicates.toList()..sort(),
        shared: shared,
      ));
    }
    return LibraryEpisodeAudit(
      isSeries: true,
      seasons: seasons,
      specialCount: specialCount,
      invalidCount: invalidCount,
    );
  }
}

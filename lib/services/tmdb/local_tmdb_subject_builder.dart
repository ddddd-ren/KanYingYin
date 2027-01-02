import 'package:kanyingyin/modules/local/local_media_index_item.dart';
import 'package:kanyingyin/services/media_directory_analyzer.dart';
import 'package:kanyingyin/services/media_name_analyzer.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_subject.dart';
import 'package:path/path.dart' as p;

class LocalTmdbSubjectBuilder {
  const LocalTmdbSubjectBuilder();

  TmdbScrapeSubject build({
    required String seriesName,
    required List<LocalMediaIndexItem> items,
  }) {
    final candidates = <String>[];
    final seen = <String>{};
    final sources = <String>{};
    int? year;
    void addCandidate(String? value) {
      final normalized = value?.trim();
      if (normalized == null || normalized.isEmpty) return;
      if (!seen.add(normalized.toLowerCase())) return;
      candidates.add(normalized);
    }

    addCandidate(seriesName);
    for (final item in items) {
      addCandidate(item.seriesName);
      if (p.normalize(item.parentPath) != p.normalize(item.sourcePath)) {
        final parent = p.basename(item.parentPath);
        if (!MediaDirectoryAnalyzer.isGenericDirectory(parent)) {
          addCandidate(parent);
          sources.add(parent);
        }
      }
      final name = p.basename(item.name);
      if (sources.length < 8) sources.add(name);
      for (final original in item.originalNames) {
        final file = p.posix.basename(original.replaceAll('\\', '/'));
        if (sources.length < 8 && file.isNotEmpty) sources.add(file);
      }
      if (item.episodeNumber != null) {
        final parsed =
            const MediaNameAnalyzer().analyze(name, isDirectory: false);
        year ??= parsed.year;
        if (parsed.episodeNumber != null) {
          // 已解析出的分集标题不能成为独立作品检索词。
          parsed.titleCandidates.forEach(addCandidate);
          continue;
        }
      }
      addCandidate(p.basenameWithoutExtension(name));
    }

    final seasons = items
        .map((item) => item.seasonNumber)
        .whereType<int>()
        .where((value) => value >= 0)
        .toSet();
    final episodes = items
        .map((item) => item.episodeNumber)
        .whereType<int>()
        .where((value) => value > 0)
        .toSet();
    final origins = items.map((item) => item.tmdbMatchOrigin).toSet();
    final versions = items.map((item) => item.tmdbRuleVersion).toList();

    return TmdbScrapeSubject(
      stableKey: seriesName.trim().toLowerCase(),
      titleCandidates: candidates,
      sourceNames: sources.toList(growable: false),
      year: year,
      seasonNumbers: seasons,
      episodeNumbers: episodes,
      mediaEvidence: seasons.isNotEmpty || episodes.isNotEmpty
          ? TmdbMediaEvidence.tv
          : items.length == 1
              ? TmdbMediaEvidence.movie
              : TmdbMediaEvidence.unknown,
      existingMetadata: items.map((item) => item.tmdb).nonNulls.firstOrNull,
      fieldLocks: TmdbFieldLocks(
        title: items.any((item) => item.titleLocked),
        overview: items.any((item) => item.overviewLocked),
        poster: items.any((item) => item.posterLocked),
      ),
      matchOrigin: origins.contains(TmdbMatchOrigin.manual)
          ? TmdbMatchOrigin.manual
          : origins.length == 1 && origins.first == TmdbMatchOrigin.automatic
              ? TmdbMatchOrigin.automatic
              : TmdbMatchOrigin.legacyUnknown,
      ruleVersion: versions.isEmpty
          ? 0
          : versions.reduce((left, right) => left < right ? left : right),
    );
  }
}

import 'package:flutter/foundation.dart';
import 'package:kanyingyin/services/episode_name_parser.dart';
import 'package:kanyingyin/services/local_episode_parser.dart';
import 'package:kanyingyin/services/media_directory_analyzer.dart';

@immutable
class CloudMediaPathMatch {
  const CloudMediaPathMatch({
    this.seriesName,
    this.seasonNumber,
    this.episodeNumber,
    this.folderSeasonNumber,
    this.hasSeasonConflict = false,
  });

  final String? seriesName;
  final int? seasonNumber;
  final int? episodeNumber;
  final int? folderSeasonNumber;
  final bool hasSeasonConflict;

  bool get isEpisode =>
      seriesName?.trim().isNotEmpty == true &&
      episodeNumber != null &&
      episodeNumber! > 0;
}

class CloudMediaPathParser {
  CloudMediaPathParser({LocalEpisodeParser? episodeParser})
      : _episodeParser = episodeParser ?? LocalEpisodeParser();

  final LocalEpisodeParser _episodeParser;

  static bool isGenericDirectory(String name) =>
      MediaDirectoryAnalyzer.isGenericDirectory(name);

  CloudMediaPathMatch parse(String remotePath) {
    final path = remotePath.trim().replaceAll('\\', '/');
    final entry = _episodeParser.directoryAnalyzer.analyze([path])[path]!;
    final info = _episodeParser.fromEntry(entry);
    final standalone = entry.analysis.titleCandidates.isEmpty &&
        entry.analysis.episodeNumber != null &&
        !entry.isSpecial;
    final zeroSeason = info == null && entry.episodeNumber == null
        ? EpisodeNameParser.zeroEpisodeSeason(entry.analysis.originalName)
        : null;
    return CloudMediaPathMatch(
      seriesName: info?.seriesName,
      seasonNumber: info?.seasonNumber ??
          (standalone ? entry.seasonNumber : zeroSeason),
      episodeNumber:
          info?.episodeNumber ?? (standalone ? entry.episodeNumber : null),
      folderSeasonNumber: entry.folderSeasonNumber,
      hasSeasonConflict: entry.hasSeasonConflict ||
          zeroSeason != null &&
              entry.folderSeasonNumber != null &&
              zeroSeason != entry.folderSeasonNumber,
    );
  }
}

import 'package:kanyingyin/modules/local/local_episode_info.dart';
import 'package:kanyingyin/modules/media/media_name_analysis.dart';
import 'package:kanyingyin/services/episode_name_parser.dart';
import 'package:kanyingyin/services/media_directory_analyzer.dart';
import 'package:kanyingyin/services/media_name_analyzer.dart';

/// 本地扫描和字幕匹配只负责把共享解析结果投影为本地展示字段。
class LocalEpisodeParser {
  LocalEpisodeParser({MediaNameAnalyzer? nameAnalyzer})
      : directoryAnalyzer = MediaDirectoryAnalyzer(
          nameAnalyzer: nameAnalyzer ?? const MediaNameAnalyzer(),
        );

  final MediaDirectoryAnalyzer directoryAnalyzer;

  LocalEpisodeInfo? parse(String filePath) =>
      fromEntry(directoryAnalyzer.analyze([filePath])[filePath]!);

  LocalEpisodeInfo? fromEntry(MediaDirectoryEntry entry) {
    final special = entry.isSpecial;
    final number = entry.episodeNumber;
    final title = entry.title.replaceAll(RegExp(r'[\s._\-]+'), ' ').trim();
    if (title.isEmpty ||
        entry.contentHint == MediaContentHint.movie ||
        entry.contentHint == MediaContentHint.extra ||
        !special && !entry.isEpisode && !entry.hasSeasonConflict) {
      return null;
    }
    final tags = entry.releaseTags;
    return LocalEpisodeInfo(
      seriesName: title,
      seasonNumber: entry.seasonNumber,
      episodeNumber: number,
      episodeTitle: special && number == null
          ? EpisodeNameParser.withoutExtension(entry.analysis.originalName)
          : entry.episodeTitle,
      releaseGroup: tags.releaseGroup,
      resolution: tags.resolution,
      source: tags.source,
      codec: tags.codec,
    );
  }
}

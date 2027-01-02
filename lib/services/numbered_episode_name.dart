import 'package:kanyingyin/modules/media/media_name_analysis.dart';
import 'package:kanyingyin/services/media_name_analyzer.dart';
import 'package:path/path.dart' as p;

/// 不带季号的原始文件名。裸数字只作为候选，需同目录、同剧名的其他集佐证。
class NumberedEpisodeName {
  const NumberedEpisodeName(this.title, this.number, this.explicit);

  final String title;
  final int number;
  final bool explicit;

  // 同一套合集中，221～720 对应《疾风传》1～500。独立命名的续作不套用偏移。
  bool get isNarutoCollection =>
      (title.toLowerCase() == 'naruto' || title == '火影忍者') && number <= 720;
  int get seriesOffset => isNarutoCollection && number > 220 ? 220 : 0;
  int get seriesEpisode => number - seriesOffset;

  static NumberedEpisodeName? parse(String filename) => fromAnalysis(
        const MediaNameAnalyzer().analyze(
          p.posix.basename(filename.replaceAll('\\', '/')),
          isDirectory: false,
        ),
      );

  static NumberedEpisodeName? fromAnalysis(MediaNameAnalysis analysis) {
    if (!analysis.isAbsoluteNumber ||
        analysis.episodeNumber == null ||
        analysis.titleCandidates.isEmpty) {
      return null;
    }
    return NumberedEpisodeName(analysis.titleCandidates.first,
        analysis.episodeNumber!, !analysis.isCandidate);
  }
}

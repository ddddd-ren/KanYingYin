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

  static final _episode = RegExp(
    r'^(.+?)[\s._\-–—－]*第\s*(\d{1,4})\s*[集话話]$',
  );
  static final _suffix = RegExp(
    r'^(.+?)(?:\s*[-–—－_]\s*|[.\s]+(?=\d{2,4}$))(\d{1,4})$',
  );
  static final _joined = RegExp(r'^(.+?[a-zA-Z\u3400-\u9fff》])(\d{3,4})$');
  static final _paddedDash = RegExp(r'[-–—－]\s*\d{3,4}$');
  static final _letters =
      RegExp(r'[a-zA-Z\u3040-\u30ff\u3400-\u9fff\uac00-\ud7af]');
  static final _other = RegExp(
    r'剧场版|特别篇|特别版|电影版|预告|花絮|第[零〇一二两三四五六七八九十\d]+[季部]|'
    r'\b(?:OVA|OAD|SP|Movie|Special|Season\s*\d+|S\d{1,2}(?:E\d+)?|'
    r'\d{3,4}p|[248]K|x26[45]|HEVC|WEB[- .]?DL|BluRay|BDRip)\b|'
    r'S\d{1,2}EP?$|(?:^|[ ._-])(?:\d{1,4}|[xh]|avc|hevc|part|cd|disc|e|ep|episode)$',
    caseSensitive: false,
  );

  static NumberedEpisodeName? parse(String filename) {
    final stem = p.basenameWithoutExtension(filename).trim();
    final marked = _episode.firstMatch(stem);
    final match =
        marked ?? _suffix.firstMatch(stem) ?? _joined.firstMatch(stem);
    if (match == null) return null;
    final number = int.parse(match[2]!);
    if (number == 0 || marked == null && number >= 1900 && number <= 2099) {
      return null;
    }
    var title = match[1]!.trim();
    final quoted = title.startsWith('《') && title.endsWith('》');
    if (quoted) title = title.substring(1, title.length - 1).trim();
    if (title.isEmpty || _other.hasMatch(title) || !_letters.hasMatch(title)) {
      return null;
    }
    final looksLikeResolution =
        const {480, 576, 720, 1080, 1440, 2160, 4320}.contains(number);
    return NumberedEpisodeName(
        title,
        number,
        marked != null ||
            quoted ||
            !looksLikeResolution && _paddedDash.hasMatch(stem));
  }
}

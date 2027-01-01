import 'package:kanyingyin/modules/local/tmdb_metadata.dart';

const int currentTmdbRuleVersion = 5;

enum TmdbMediaEvidence { movie, tv, unknown }

enum TmdbMatchOrigin { automatic, manual, legacyUnknown }

class TmdbAutomaticMatchCancelled implements Exception {
  const TmdbAutomaticMatchCancelled();
}

class TmdbFieldLocks {
  const TmdbFieldLocks({
    this.title = false,
    this.overview = false,
    this.poster = false,
  });

  final bool title;
  final bool overview;
  final bool poster;
}

class TmdbScrapeSubject {
  const TmdbScrapeSubject({
    required this.stableKey,
    required this.titleCandidates,
    this.sourceNames = const <String>[],
    this.manualSearchTitle,
    this.year,
    this.seasonNumbers = const <int>{},
    this.episodeNumbers = const <int>{},
    this.mediaEvidence = TmdbMediaEvidence.unknown,
    this.existingMetadata,
    this.fieldLocks = const TmdbFieldLocks(),
    this.matchOrigin = TmdbMatchOrigin.legacyUnknown,
    this.ruleVersion = 0,
  });

  final String stableKey;
  final List<String> titleCandidates;
  final List<String> sourceNames;
  final String? manualSearchTitle;
  final int? year;
  final Set<int> seasonNumbers;
  final Set<int> episodeNumbers;
  final TmdbMediaEvidence mediaEvidence;
  final TmdbMetadata? existingMetadata;
  final TmdbFieldLocks fieldLocks;
  final TmdbMatchOrigin matchOrigin;
  final int ruleVersion;

  // 独立电影片名也可能含 OVA 或 Special。只有目录、尾缀、编号等
  // 结构证据才可覆盖单文件推断的电影类型。
  static final _specialMarker = RegExp(
    r'特别篇|特別篇|特別編|特别编|番外篇?|第\s*[0零〇]+\s*季|'
    r'(?<![a-z0-9])(?:(?:season[ ._-]*|s)0{1,2}(?=e\d|[^a-z0-9]|$)|'
    r'(?:ova|oad|sp|specials?|extras?)(?=[ ._#-]*\d{1,3}(?!\d)|[\s\]】)）]*(?:$|[/\\]|\.[a-z0-9]{2,4}$)))',
    caseSensitive: false,
  );

  static final _labelOnly = RegExp(
    r'^(?:s\d{1,2}(?:e\d{1,4})?|season\d{1,2}|(?:e|ep|episode)\d{1,4}|'
    r'(?:ova|oad|sp|specials?|extras?|特别篇|特別篇|特別編|特别编|番外篇?)\d{0,4}|'
    r'第[零〇一二两三四五六七八九十百\d]+[季话話集])$',
    caseSensitive: false,
  );

  bool get hasSpecialEvidence =>
      seasonNumbers.contains(0) ||
      sourceNames.any(_specialMarker.hasMatch) ||
      titleCandidates.any(_specialMarker.hasMatch);

  bool get hasEpisodeEvidence =>
      seasonNumbers.any((number) => number >= 0) ||
      episodeNumbers.any((number) => number > 0) ||
      hasSpecialEvidence;

  static bool isEpisodeLabel(String value) =>
      _labelOnly.hasMatch(value.replaceAll(RegExp(r'[\s._#\[\]【】()（）-]'), ''));

  static String? titleBeforeSpecial(String value) {
    final marker = _specialMarker.firstMatch(value);
    if (marker == null) return null;
    return value
        .substring(0, marker.start)
        .replaceFirst(RegExp(r'[\s._:：\-\[【(（]+$'), '')
        .trim();
  }
}

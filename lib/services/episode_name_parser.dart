/// 共享剧集名称匹配结果。
///
/// 该结果只描述文件名中的结构化信息。发布组、画质和音轨等清理由
/// 调用方根据自己的输出模型继续处理。
class EpisodeNameMatch {
  const EpisodeNameMatch({
    required this.series,
    required this.episodeNumber,
    required this.kind,
    this.seasonNumber,
    this.episodeEndNumber,
    this.episodeTitle = '',
  });

  final String series;
  final int? seasonNumber;
  final int episodeNumber;
  final int? episodeEndNumber;
  final String episodeTitle;
  final EpisodeNameMatchKind kind;

  bool get isBareNumber =>
      kind == EpisodeNameMatchKind.separatedNumber ||
      kind == EpisodeNameMatchKind.joinedNumber;
}

enum EpisodeNameMatchKind {
  seasonEpisode,
  chineseSeasonEpisode,
  chineseEpisode,
  japaneseSono,
  taskEpisode,
  englishEpisode,
  bracketedNumber,
  separatedNumber,
  joinedNumber,
}

/// 统一识别常见剧集文件名结构。
///
/// 这个类只负责结构识别，不判断文件是不是视频，也不清理发布标签。
class EpisodeNameParser {
  const EpisodeNameParser();

  static const _numberChars = r'零〇一二两三四五六七八九十百千万\d';
  static final _fullWidthDigits = RegExp(r'[０-９]');
  static final RegExp _mediaExtensionPattern = RegExp(
    r'\.(?:mp4|mkv|avi|mov|wmv|flv|webm|m4v|ts|m2ts|mts|mpg|mpeg|vob|rm|rmvb|'
    r'3gp|asf|ogv|f4v|divx|mp3|flac|wav|aac|m4a|ogg|opus|wma|ape|alac|ac3|'
    r'eac3|dts|mka|aiff|aif|amr|tak|tta|wv|dsf|dff|ass|srt|vtt|ssa|sup)$',
    caseSensitive: false,
  );

  static final RegExp _seasonEpisodePattern = RegExp(
    r'^(?<series>.*?)[\s._\-\[\(]*S(?<season>\d{1,2})'
    r'(?:[\s._-]*EP?[\s._-]*|\s*[-–—]\s*(?!(?:19|20)\d{2}(?!\d)))'
    r'(?<episode>\d{1,4})(?!\d|[ipk](?:\d{2,3})?(?![a-z0-9])|bit|audio|\s*[x×]\s*\d{3,4})'
    r'(?:\s*[-~至]\s*E?(?<episodeEnd>\d{1,4})(?!\d|[ipk]|bit|audio))?'
    r'(?<title>.*)$',
    caseSensitive: false,
  );

  static final RegExp _chineseSeasonEpisodePattern = RegExp(
    '^(?<series>.*?)第\\s*(?<season>[$_numberChars]{1,4})\\s*[季部]'
    '\\s*第\\s*(?<episode>[$_numberChars]{1,4})(?![$_numberChars])'
    '(?:\\s*[-~至]\\s*(?<episodeEnd>[$_numberChars]{1,4})(?![$_numberChars]))?'
    '\\s*[话話集幕](?<title>.*)\$',
    unicode: true,
  );

  static final RegExp _chineseEpisodePattern = RegExp(
    '^(?<series>.*?)第\\s*(?<episode>[$_numberChars]{1,4})'
    '(?![$_numberChars])(?:\\s*[-~至]\\s*(?<episodeEnd>[$_numberChars]{1,4}))?'
    '\\s*[话話集幕](?<title>.*)\$',
    unicode: true,
  );

  static final RegExp _japaneseSonoPattern = RegExp(
    r'^(?<series>.*?)(?:その)\s*(?<episode>\d{1,2})(?!\d)(?<title>.*)$',
    unicode: true,
  );

  static final RegExp _taskEpisodePattern = RegExp(
    r'^(?<series>Task)[\s._-]*(?<episode>\d{1,3})(?!\d)(?<title>.*)$',
    caseSensitive: false,
  );

  static final RegExp _englishEpisodePattern = RegExp(
    r'^(?:(?<series>.*?)[\s._\-\[]+)?(?:Episode|EP?)\s*[._-]?\s*'
    r'(?<episode>\d{1,4})(?!\d)(?<title>.*)$',
    caseSensitive: false,
  );

  static final RegExp _bracketedNumberPattern = RegExp(
    r'^(?<series>.*?)\[(?<episode>\d{1,4})\](?<title>.*)$',
  );

  // 方括号内的点分集号不向外扩展，避免把音轨和发布规格当作正文。
  static final RegExp _separatedNumberPattern = RegExp(
    r'^(?<series>.+)[\s._\-]+(?<episode>\d{1,2})(?!\d)(?<title>.*)$',
    unicode: true,
  );

  static final _suffix = RegExp(
    r'^(.+?)(?:\s*[-–—－_]\s*|[.\s]+)(\d{1,4})$',
  );
  static final _joined = RegExp(
    r'^(.+?[a-zA-Z\u3040-\u30ff\u3400-\u9fff》])(\d{2,4})$',
  );
  static final _letters =
      RegExp(r'[a-zA-Z\u3040-\u30ff\u3400-\u9fff\uac00-\ud7af]');
  static final _notSeries = RegExp(
    r'剧场版|劇場版|特别篇|特别版|电影版|预告|花絮|'
    r'\b(?:OVA|OAD|SP|Movie|Special|Season\s*\d+|S\d{1,2}(?:E\d+)?|'
    r'\d{3,4}p|[248]K|x26[45]|HEVC|WEB[- .]?DL|BluRay|BDRip)\b|'
    r'S\d{1,2}EP?$|(?:^|[ ._-])(?:[xh]|avc|hevc|part|cd|disc|vol|e|ep|episode)$',
    caseSensitive: false,
  );

  static String withoutExtension(String name) =>
      name.trim().replaceFirst(_mediaExtensionPattern, '').trim();

  /// 日文发布名常用全角数字，仅在解析副本中转换，原文件名保持不变。
  static String normalizeDigits(String value) => value.replaceAllMapped(
        _fullWidthDigits,
        (match) => String.fromCharCode(match[0]!.codeUnitAt(0) - 0xfee0),
      );

  /// 第零集不参加常规集号匹配，但文件中的明确季号可用于独立资源展示。
  static int? zeroEpisodeSeason(String name) {
    final match = _seasonEpisodePattern.firstMatch(normalizeDigits(name));
    if (match == null || int.tryParse(match.namedGroup('episode')!) != 0) {
      return null;
    }
    return int.tryParse(match.namedGroup('season')!);
  }

  /// 输入已经剥离发布规格的文件名，分开明确的分集格式和需目录佐证的尾号。
  EpisodeNameMatch? parseTrailingNumber(
    String stem, {
    bool tagged = false,
    bool hasReleaseSpecs = false,
  }) {
    final separated = _suffix.firstMatch(stem);
    final match = separated ?? _joined.firstMatch(stem);
    if (match == null) return null;
    final text = match[2]!;
    final number = int.parse(text);
    final title = match[1]!.trim();
    if (number <= 0 ||
        number >= 1900 && number <= 2099 ||
        !_letters.hasMatch(title) ||
        _notSeries.hasMatch(title)) {
      return null;
    }
    final dash = RegExp(r'[-–—－_]\s*\d+$').hasMatch(stem);
    if (text.length == 1 && !dash && !tagged) return null;
    if (separated != null &&
        !dash &&
        text.length >= 3 &&
        !text.startsWith('0') &&
        !tagged &&
        !hasReleaseSpecs) {
      return null;
    }
    // 标题末尾带数字时必须存在清楚的分隔，例如“作品 2 - 07”。
    if (!dash && RegExp(r'(?:^|[ ._-])\d{1,4}$').hasMatch(title)) return null;
    return EpisodeNameMatch(
      series: title,
      episodeNumber: number,
      kind: separated == null
          ? EpisodeNameMatchKind.joinedNumber
          : EpisodeNameMatchKind.separatedNumber,
    );
  }

  /// 从文件名或目录名中提取共享剧集结构。
  ///
  /// 带扩展名的输入会先去掉扩展名。对于 `[发布组][剧名.09]` 这类资源，
  /// 优先解析包含集号的内部方括号，确保第二个方括号的剧名不会被发布组
  /// 覆盖。
  EpisodeNameMatch? parse(String value, {bool isDirectory = false}) {
    var source = value.trim();
    if (!isDirectory) {
      source = withoutExtension(source);
    }
    source = _normalize(source);
    if (source.isEmpty) return null;

    final bracketContents = RegExp(
      r'\[([^\]]+)\]|【([^】]+)】',
      unicode: true,
    ).allMatches(source).toList(growable: false);
    for (var index = 0; index < bracketContents.length; index++) {
      final bracket = bracketContents[index];
      final content = (bracket.group(1) ?? bracket.group(2) ?? '').trim();
      if (content.isEmpty) continue;
      final inner = _parseFlat(content, allowSeparatedNumber: true);
      if (inner != null &&
          index >= 2 &&
          _isExplicitBracketEpisode(content, inner)) {
        final previousBracket = bracketContents[index - 1];
        final previousContent =
            (previousBracket.group(1) ?? previousBracket.group(2) ?? '').trim();
        if (previousContent.isNotEmpty) {
          return EpisodeNameMatch(
            series: previousContent,
            seasonNumber: inner.seasonNumber,
            episodeNumber: inner.episodeNumber,
            episodeEndNumber: inner.episodeEndNumber,
            episodeTitle: inner.episodeTitle,
            kind: inner.kind,
          );
        }
      }
      if (inner != null &&
          inner.series.trim().isNotEmpty &&
          (!inner.isBareNumber || inner.episodeTitle.trim().isEmpty)) {
        return inner;
      }
    }
    return _parseFlat(source);
  }

  bool _isExplicitBracketEpisode(String content, EpisodeNameMatch match) {
    if (!match.isBareNumber) return true;
    return RegExp(
      r'^[A-Za-z]{2,20}[\s._-]+\s*\d{1,3}(?!\d)',
      caseSensitive: false,
    ).hasMatch(content.trim());
  }

  EpisodeNameMatch? _parseFlat(
    String source, {
    bool allowSeparatedNumber = false,
  }) {
    final patterns = <(RegExp, EpisodeNameMatchKind, bool)>[
      (_seasonEpisodePattern, EpisodeNameMatchKind.seasonEpisode, true),
      (
        _chineseSeasonEpisodePattern,
        EpisodeNameMatchKind.chineseSeasonEpisode,
        true
      ),
      (_chineseEpisodePattern, EpisodeNameMatchKind.chineseEpisode, true),
      (_japaneseSonoPattern, EpisodeNameMatchKind.japaneseSono, true),
      (_taskEpisodePattern, EpisodeNameMatchKind.taskEpisode, true),
      (_englishEpisodePattern, EpisodeNameMatchKind.englishEpisode, true),
      (_bracketedNumberPattern, EpisodeNameMatchKind.bracketedNumber, true),
      if (allowSeparatedNumber)
        (_separatedNumberPattern, EpisodeNameMatchKind.separatedNumber, false),
    ];

    for (final (pattern, kind, explicit) in patterns) {
      final match = pattern.firstMatch(source);
      if (match == null) continue;

      final episodeNumber = parseNumber(_namedGroup(match, 'episode'));
      if (episodeNumber == null || episodeNumber <= 0) continue;
      if (kind == EpisodeNameMatchKind.bracketedNumber &&
          episodeNumber >= 1900 &&
          episodeNumber <= 2099) {
        continue;
      }
      final seasonNumber = parseNumber(_namedGroup(match, 'season'));
      final episodeEndNumber = parseNumber(_namedGroup(match, 'episodeEnd'));
      final series = (_namedGroup(match, 'series') ?? '').trim();
      final title = (_namedGroup(match, 'title') ?? '').trim();
      if (!explicit && _looksLikeMovieSuffix(series, episodeNumber, title)) {
        continue;
      }
      return EpisodeNameMatch(
        series: series,
        seasonNumber: seasonNumber,
        episodeNumber: episodeNumber,
        episodeEndNumber: episodeEndNumber,
        episodeTitle: title,
        kind: kind,
      );
    }
    return null;
  }

  String? _namedGroup(RegExpMatch match, String name) {
    if (!match.groupNames.contains(name)) return null;
    return match.namedGroup(name);
  }

  String _normalize(String value) {
    return normalizeDigits(value)
        .replaceAll('【', '[')
        .replaceAll('】', ']')
        .replaceAll(RegExp(r'[\u3000]+', unicode: true), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  static int? parseNumber(String? value) {
    final text = value?.trim();
    if (text == null || text.isEmpty) return null;
    final arabic = int.tryParse(text);
    if (arabic != null) return arabic;
    if (text == '零' || text == '〇') return 0;

    const digits = <String, int>{
      '零': 0,
      '〇': 0,
      '一': 1,
      '二': 2,
      '两': 2,
      '三': 3,
      '四': 4,
      '五': 5,
      '六': 6,
      '七': 7,
      '八': 8,
      '九': 9,
    };
    const units = <String, int>{
      '十': 10,
      '百': 100,
      '千': 1000,
      '万': 10000,
    };

    if (text.split('').every(digits.containsKey)) {
      return int.tryParse(text.split('').map((c) => digits[c]).join());
    }

    var total = 0;
    var current = 0;
    var hasChineseDigit = false;
    for (final char in text.split('')) {
      final digit = digits[char];
      if (digit != null) {
        hasChineseDigit = true;
        current = digit;
        continue;
      }
      final unit = units[char];
      if (unit == null) return null;
      if (!hasChineseDigit && current == 0 && total == 0) {
        total = unit;
        hasChineseDigit = true;
        continue;
      }
      if (!hasChineseDigit) return null;
      if (current == 0) current = 1;
      total += current * unit;
      current = 0;
    }
    if (!hasChineseDigit) return null;
    final result = total + current;
    return result > 0 ? result : null;
  }

  bool _looksLikeMovieSuffix(String series, int episode, String title) {
    if (episode > 99) return true;
    if ((episode == 4 || episode == 8) &&
        title.trimLeft().toLowerCase().startsWith('k')) {
      return true;
    }
    if (RegExp(
      r'(?:^|[\s._-])(?:season|part|disc|episode)$',
      caseSensitive: false,
    ).hasMatch(series.trim())) {
      return true;
    }
    if (RegExp(
      r'(?:^|[\s._-])ova$',
      caseSensitive: false,
    ).hasMatch(series.trim())) {
      return true;
    }
    if (RegExp(r'^\s*[季部]|合集|全集', unicode: true).hasMatch(title)) {
      return true;
    }
    if (RegExp(
      r'(?:^|[\s._-]|\[|【|\()'
      r'(?:ddp|dts|aac|flac|hevc|h(?:264|265)|'
      r'web[\s._-]?dl|webrip|bluray|bdrip|(?:360|480|720|1080|1440|2160)p|'
      r'4k|8k|hdr|atmos)\s*\d*(?:\.\d+)?$',
      caseSensitive: false,
    ).hasMatch(series.trim())) {
      return true;
    }
    if (title.trim().isNotEmpty &&
        RegExp(
          r'^\s*(?:19|20)\d{2}\b',
          caseSensitive: false,
        ).hasMatch(title)) {
      return true;
    }
    return RegExp(
      r'\b(?:19|20)\d{2}\b',
      caseSensitive: false,
    ).hasMatch(series);
  }
}

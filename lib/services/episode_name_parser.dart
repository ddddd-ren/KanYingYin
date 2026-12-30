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

  bool get isBareNumber => kind == EpisodeNameMatchKind.separatedNumber;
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
}

/// 统一识别常见剧集文件名结构。
///
/// 这个类只负责结构识别，不判断文件是不是视频，也不清理发布标签。
class EpisodeNameParser {
  const EpisodeNameParser();

  static const _numberChars = r'零〇一二两三四五六七八九十百千万\d';
  static final RegExp _mediaExtensionPattern = RegExp(
    r'\.(?:mp4|mkv|avi|mov|wmv|flv|webm|m4v|ts|m2ts|mts|mpg|mpeg|vob|rm|rmvb|'
    r'3gp|asf|ogv|f4v|divx|mp3|flac|wav|aac|m4a|ogg|opus|wma|ape|alac|ac3|'
    r'eac3|dts|mka|aiff|aif|amr|tak|tta|wv|dsf|dff)$',
    caseSensitive: false,
  );

  static final RegExp _seasonEpisodePattern = RegExp(
    r'^(?<series>.*?)[\s._\-\[\(]*S(?<season>\d{1,2})E'
    r'(?<episode>\d{1,3})(?!\d)'
    r'(?:\s*[-~至]\s*E?(?<episodeEnd>\d{1,3})(?!\d))?'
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
    '(?![$_numberChars])\\s*[话話集幕](?<title>.*)\$',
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
    r'^(?<series>.*?)[\s._\-]+(?:EP|Episode)\s*'
    r'(?<episode>\d{1,3})(?!\d)(?<title>.*)$',
    caseSensitive: false,
  );

  static final RegExp _bracketedNumberPattern = RegExp(
    r'^(?<series>.+?)\[(?<episode>\d{1,2})\](?<title>.*)$',
  );

  // 只把两位以内的分隔数字作为共享裸集号。三位数字继续交给已有的
  // NumberedEpisodeName 和本地专用规则，避免把年份或数字电影名误判为剧集。
  static final RegExp _separatedNumberPattern = RegExp(
    r'^(?<series>.+)[\s._\-]+(?<episode>\d{1,2})(?!\d)(?<title>.*)$',
    unicode: true,
  );

  /// 从文件名或目录名中提取共享剧集结构。
  ///
  /// 带扩展名的输入会先去掉扩展名。对于 `[发布组][剧名.09]` 这类资源，
  /// 优先解析包含集号的内部方括号，确保第二个方括号的剧名不会被发布组
  /// 覆盖。
  EpisodeNameMatch? parse(String value, {bool isDirectory = false}) {
    var source = value.trim();
    if (!isDirectory) {
      source = source.replaceFirst(_mediaExtensionPattern, '').trim();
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
    return value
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

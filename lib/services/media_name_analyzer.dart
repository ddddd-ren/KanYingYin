import 'package:kanyingyin/modules/media/media_name_analysis.dart';
import 'package:kanyingyin/services/episode_name_parser.dart';

class MediaNameAnalyzer {
  const MediaNameAnalyzer();

  static const _episodeNameParser = EpisodeNameParser();

  static final RegExp _advertisementPattern = RegExp(
    r'更多.*(?:资源|访问)|全网搜索|防走失|神秘入口|请访问|'
    r'(?:www\.|https?://)|(?:^|[\s._-])[\w-]+\.(?:vip|com|net)(?:$|[\s._-])',
    caseSensitive: false,
    unicode: true,
  );
  static final RegExp _versionPattern = RegExp(
    r'导演剪辑版|加长版|重剪版|最终章',
    caseSensitive: false,
    unicode: true,
  );
  static final RegExp _theatricalPattern = RegExp(
    r'剧场版|劇場版|电影版|電影版|映画版|\bThe[\s._-]+Movie\b|\bMovie\b',
    caseSensitive: false,
    unicode: true,
  );
  static final _ovaPattern =
      RegExp(r'(?<![a-z])OVA(?![a-z])', caseSensitive: false);
  static final _oadPattern =
      RegExp(r'(?<![a-z])OAD(?![a-z])', caseSensitive: false);
  static final RegExp _specialPattern = RegExp(
    r'特别篇|特別篇|特別編|特别编|特别版|番外篇?|(?<![a-z])SP(?:ECIALS?)?(?![a-z])',
    caseSensitive: false,
    unicode: true,
  );
  static final _extraPattern = RegExp(
    r'花絮|预告|預告|幕后|幕後|制作特辑|製作特輯|'
    r'(?<![a-z])(?:extras?|trailers?|teasers?|making[ ._-]*of|behind[ ._-]*the[ ._-]*scenes)(?![a-z])',
    caseSensitive: false,
  );
  static final directorySeasonPattern = RegExp(
    r'(?<![a-z0-9])(?:season|s)[ ._-]*(\d{1,2})(?![a-z0-9])|'
    r'第\s*([零〇一二两三四五六七八九十百\d]+)\s*[季部]',
    caseSensitive: false,
  );
  static final RegExp _delimitedEpisodePattern = RegExp(
    r'\s+[-–—]\s+(\d{1,4})(?!\d|[pki]|bit|audio)',
    caseSensitive: false,
    unicode: true,
  );
  static final RegExp _standaloneEpisodePattern = RegExp(
    r'^(?:EP?|Episode)?\s*(\d{1,4})\s*$',
    caseSensitive: false,
  );
  static const _dimensions =
      r'\d{3,4}\s*[x×]\s*\d{3,4}|\d{3,4}[pi](?:\d{2,3})?';
  static final RegExp _videoDimensions = RegExp(
    '(?<![a-z0-9])(?:$_dimensions)(?![a-z0-9])',
    caseSensitive: false,
  );
  static final RegExp _resolutionPattern = RegExp(
    '(?<![a-z0-9])($_dimensions|4K|8K|UHD)(?![a-z0-9])',
    caseSensitive: false,
  );
  static final RegExp _sourcePattern = RegExp(
    r'(?<![a-z0-9])((?:Hami|HBOMax|TVING|KKTV)(?=[\s._-]+WEB[\s._-]?DL(?![a-z0-9]))|'
    r'WEB[\s._-]?DL|WEBRip|REMUX|BDMV|BDRip|BluRay|UHD(?:\s*BluRay)?|BD|TVRip|HDTV|'
    r'DVDRip|HD-DVD|NF|AMZN|DSNP|ATVP|HMAX|HULU|CR)(?![a-z0-9])',
    caseSensitive: false,
  );
  static final RegExp _codecPattern = RegExp(
    r'(?<![A-Za-z0-9])(x264|x265|xvid|H[ ._-]?26[45]|HEVC|AVC|AV1|VP9|MPEG[\s._-]*2|MPEG[\s._-]*4)(?![A-Za-z0-9])',
    caseSensitive: false,
  );
  static final RegExp _audioCodecPattern = RegExp(
    r'(?<![A-Za-z0-9])(TrueHD|DTS[\s._-]*(?:HD[\s._-]*MA|X)?[\s._-]*\d(?:\.\d)?|DTS(?:[\s._-]*(?:HD[\s._-]*MA|X))?|AC-?3|AAC|FLAC|LPCM|MP3|Opus|Vorbis)(?:[\s._-]*(?:2\.0|5\.1|7\.1))?(?![A-Za-z0-9])',
    caseSensitive: false,
  );
  static final RegExp _audioTrackCountPattern = RegExp(
    r'(?<![A-Za-z0-9])\d{1,2}[\s._-]*Audio(?![A-Za-z0-9])',
    caseSensitive: false,
  );
  static final RegExp _bitDepthPattern = RegExp(
    r'(?<![A-Za-z0-9])(?:Main10|Ma10p|Hi10p|8bit|10bit|12bit)(?![A-Za-z0-9])',
    caseSensitive: false,
  );
  static final RegExp _trailingChecksumPattern = RegExp(
    r'[\[(][0-9A-F]{8}[\])]\s*$',
    caseSensitive: false,
  );
  static final RegExp _dvPattern = RegExp(
    r'\b(?:DV|Dolby[\s._-]*Vision)\b',
    caseSensitive: false,
  );
  static final RegExp _hdrPattern = RegExp(
    r'(?<![A-Za-z0-9])(?:HDR(?:10(?:\+|Plus)?)?|HLG)(?![A-Za-z0-9])',
    caseSensitive: false,
  );
  static final RegExp _ddpPattern = RegExp(
    r'\b(?:DDP|EAC3)(?:[\s._-]*(\d(?:\.\d)?))?\b',
    caseSensitive: false,
  );
  static final RegExp _atmosPattern = RegExp(
    r'\bAtmos\b',
    caseSensitive: false,
  );
  static final RegExp _bitratePattern = RegExp(
    r'高码率|低码率|(?<![A-Za-z0-9])HQ(?![A-Za-z0-9])|(?<![A-Za-z0-9])LQ(?![A-Za-z0-9])',
    caseSensitive: false,
    unicode: true,
  );
  static final RegExp _subtitlePattern = RegExp(
    r'(?:内封|内嵌)(?:简繁英|简繁|简中|繁中|简体中字|繁体中字|中文字幕|中字|双语字幕|字幕)|'
    r'中文字幕|简繁英字幕|简繁字幕|(?<![a-z])(?:CHS|CHT|GB|BIG5)(?![a-z])',
    caseSensitive: false,
    unicode: true,
  );
  static final RegExp _subtitleTrackCountPattern = RegExp(
    r'\b(?:SRT|ASS|SSA|VTT)\s*[x×]\s*\d+\b',
    caseSensitive: false,
    unicode: true,
  );
  static final RegExp _languagePattern = RegExp(
    r'国语|国配|日语|粤语|英语|双语',
    caseSensitive: false,
    unicode: true,
  );
  static final RegExp _yearPattern = RegExp(
    r'(?<![^\s._（(【\[])((?:19|20)\d{2})(?=$|[\s._）)】\]])',
  );
  static final RegExp _leadingReleaseGroupPattern = RegExp(
    r'^(?:\[([^\]]{2,32})\]|【([^】]{2,32})】)',
    unicode: true,
  );
  static final RegExp _trailingReleaseGroupPattern = RegExp(
    r'(?:[-._ ](?:SGF|FGT|LeloveTV|BlackTV|DreamHD|HotWEB|ColorTV|ZeroTV|Huawei|Xiaomi|SSDSSE))\s*$',
    caseSensitive: false,
  );
  static final _emptyWrappers = RegExp(
    r'\([\s._&+\-–—]*\)|（[\s._&+\-–—]*）|\[[\s._&+\-–—]*\]|【[\s._&+\-–—]*】|「[\s._&+\-–—]*」',
  );
  static final RegExp _transparentDirectoryPattern = RegExp(
    r'^(?:(?:内嵌|内封)[\s._-]*)?'
    r'(?:中字|中文字幕|简中|繁中|简体中字|繁体中字|字幕|外挂字幕|双语字幕)'
    r'(?:版|版本)?$|^(?:sub|subs|subtitle|subtitles)$|'
    r'^(?:高码率|低码率|原画|超清)$',
    caseSensitive: false,
    unicode: true,
  );

  MediaNameAnalysis analyze(
    String name, {
    required bool isDirectory,
  }) {
    final base =
        isDirectory ? name.trim() : EpisodeNameParser.withoutExtension(name);
    final normalized = _normalize(base);
    if (_advertisementPattern.hasMatch(normalized)) {
      return MediaNameAnalysis(
        originalName: name,
        role: MediaNodeRole.advertisement,
        confidence: 1,
        evidence: const ['advertisement-token'],
      );
    }
    // 先从原名提取规格。结构匹配仅使用去掉规格后的文本，避免把声道、位深当作集号。
    final tags = _releaseTags(normalized);
    final hint = _contentHint(normalized);
    final year = _year(normalized);
    final version = _versionPattern.firstMatch(normalized);
    final transparent = isDirectory && isTransparentDirectoryName(normalized);
    final stripped = cleanReleaseTokens(normalized)
        .replaceFirst(RegExp(r'[\s._]+$'), '')
        .trim();
    final structural = tags.releaseGroup == null
        ? stripped
        : stripped.replaceFirst(_leadingReleaseGroupPattern, '').trim();
    final marked = _episodeNameParser.parse(stripped, isDirectory: true);
    final seasonText = normalized.split('内附').first;
    final seasonMatch = isMultiSeasonDirectory(seasonText)
        ? null
        : directorySeasonPattern.firstMatch(seasonText);
    final season = marked?.seasonNumber ??
        EpisodeNameParser.parseNumber(seasonMatch?[1] ?? seasonMatch?[2]);
    final standalone = !isDirectory && marked == null
        ? _standaloneEpisodePattern.firstMatch(structural)
        : null;
    final standaloneNumber = int.tryParse(standalone?[1] ?? '');
    final numeric = standaloneNumber != null &&
        standaloneNumber > 0 &&
        (standaloneNumber < 1900 || standaloneNumber > 2099);
    final hasReleaseSpecs =
        tags.source != null || tags.resolution != null || tags.codec != null;
    final tagged = hasReleaseSpecs || tags.releaseGroup != null;
    final suffix = !isDirectory &&
            marked == null &&
            !numeric &&
            hint == MediaContentHint.unknown &&
            version == null
        ? _episodeNameParser.parseTrailingNumber(
            structural.replaceAll(directorySeasonPattern, ' ').trim(),
            tagged: tags.releaseGroup != null &&
                (tags.source != null || tags.resolution != null),
            hasReleaseSpecs: hasReleaseSpecs,
          )
        : null;
    final dash = _delimitedEpisodePattern.firstMatch(structural);
    final dashNumber = int.tryParse(dash?[1] ?? '');
    final useDash = !isDirectory &&
        hint == MediaContentHint.unknown &&
        dashNumber != null &&
        dashNumber > 0 &&
        (dashNumber < 1900 || dashNumber > 2099);
    final episode = marked?.episodeNumber ??
        (numeric ? standaloneNumber : null) ??
        suffix?.episodeNumber ??
        (useDash ? dashNumber : null);
    final joined = suffix?.kind == EpisodeNameMatchKind.joinedNumber;
    final padded = RegExp(r'(?:^|[\s._–—－-])0\d{1,3}$').hasMatch(structural);
    final quoted = structural.startsWith('《') && structural.contains('》');
    final specAfterNumber =
        RegExp(r'\d\s*(?:[\[（(【]|[._-]+\D)').hasMatch(normalized);
    final explicitDash = RegExp(r'[-–—－]\s*\d{3,4}$').hasMatch(structural) &&
        !const {480, 576, 720, 1080, 1440, 2160, 4320}.contains(episode);
    // 空格后的三四位数字也可能是片名的一部分，即使有画质标签也需其他集佐证。
    final candidate = suffix != null &&
        season == null &&
        !quoted &&
        !useDash &&
        !explicitDash &&
        (joined ||
            !padded && (!specAfterNumber || suffix.episodeNumber >= 100) ||
            !tagged ||
            year != null &&
                !RegExp(r'[（(\[【](?:19|20)\d{2}[）)\]】]').hasMatch(normalized));
    final absolute = season == null &&
        hint == MediaContentHint.unknown &&
        (suffix != null ||
            marked?.kind == EpisodeNameMatchKind.chineseEpisode &&
                marked!.series.isNotEmpty &&
                marked.episodeTitle.trim().isEmpty);
    final role = transparent || version != null
        ? MediaNodeRole.version
        : episode != null && (!candidate || joined)
            ? MediaNodeRole.episode
            : season != null
                ? MediaNodeRole.season
                : normalized.isEmpty
                    ? MediaNodeRole.unknown
                    : MediaNodeRole.work;
    final main = marked?.series ??
        suffix?.series ??
        (numeric
            ? ''
            : useDash
                ? structural.substring(0, dash!.start)
                : structural);
    final titleCandidates = transparent
        ? const <String>[]
        : _titleCandidates(
            main,
            releaseGroup: tags.releaseGroup,
            year: year,
            unmodified: normalized == structural &&
                role == MediaNodeRole.work &&
                year == null &&
                suffix == null &&
                !_needsCleanup.hasMatch(normalized),
          );
    final rawTail = marked?.episodeTitle ??
        (useDash && suffix == null ? structural.substring(dash!.end) : '');
    final tail =
        _trimSeparators(rawTail.replaceAll(RegExp(r'[\[\]【】()（）]'), ' '));
    return MediaNameAnalysis(
      originalName: name,
      role: role,
      titleCandidates: titleCandidates,
      seasonNumber: season,
      episodeNumber: episode,
      episodeEndNumber: marked?.episodeEndNumber,
      episodeTitle: tail.isEmpty ? null : tail,
      isCandidate: candidate,
      isAbsoluteNumber: absolute,
      year: year,
      releaseTags: tags,
      contentHint: hint,
      confidence: candidate
          ? 0.6
          : switch (role) {
              MediaNodeRole.advertisement => 1,
              MediaNodeRole.season ||
              MediaNodeRole.episode ||
              MediaNodeRole.version =>
                0.9,
              MediaNodeRole.work => 0.7,
              MediaNodeRole.unknown => 0,
            },
      evidence: [
        if (version != null) _versionEvidence(version[0]!),
        if (season != null) 'season-token',
        if (episode != null) 'episode-token',
        if (suffix != null) joined ? 'joined-number' : 'separated-number',
        if (candidate) 'candidate-number',
        if (numeric) 'standalone-number',
        if (marked != null) marked.kind.name,
        if (tags.resolution != null) 'resolution-token',
        if (tags.source != null) 'source-token',
        if (tags.codec != null) 'codec-token',
      ],
    );
  }

  static String withoutVideoDimensions(String value) =>
      value.replaceAll(_videoDimensions, ' ');

  /// 未获目录佐证的编号不能从独立影片标题里删掉，例如带画质的三位数字片名。
  List<String> standaloneTitles(MediaNameAnalysis analysis) {
    if (!analysis.isCandidate) return analysis.titleCandidates;
    return analyze(
      EpisodeNameParser.withoutExtension(analysis.originalName),
      isDirectory: true,
    ).titleCandidates;
  }

  // 合季目录中的多个季号只说明收录范围，不能当作单个文件的季度。
  static bool isMultiSeasonDirectory(String name) {
    int? first;
    for (final match in directorySeasonPattern.allMatches(name)) {
      final season = EpisodeNameParser.parseNumber(match[1] ?? match[2]);
      if (season == null) continue;
      first ??= season;
      if (first != season) return true;
    }
    return false;
  }

  static String? dimensionForNumber(String value, int number) {
    for (final match in _videoDimensions.allMatches(value)) {
      final tag = match[0]!;
      if (tag.split(RegExp(r'\D+')).any((n) => int.tryParse(n) == number)) {
        return tag;
      }
    }
    return null;
  }

  static String removeEmptyWrappers(String value) {
    var current = value;
    while (true) {
      final next = current.replaceAll(_emptyWrappers, ' ');
      if (next == current) return current.trim();
      current = next;
    }
  }

  String cleanReleaseTokens(String value) {
    return removeEmptyWrappers(value
            .replaceAll(_resolutionPattern, ' ')
            .replaceAll(_sourcePattern, ' ')
            .replaceAll(_codecPattern, ' ')
            .replaceAll(_audioCodecPattern, ' ')
            .replaceAll(_audioTrackCountPattern, ' ')
            .replaceAll(_bitDepthPattern, ' ')
            .replaceAll(_trailingChecksumPattern, ' ')
            .replaceAll(_dvPattern, ' ')
            .replaceAll(_hdrPattern, ' ')
            .replaceAll(_ddpPattern, ' ')
            .replaceAll(_atmosPattern, ' ')
            .replaceAll(_bitratePattern, ' ')
            .replaceAll(_subtitlePattern, ' ')
            .replaceAll(_subtitleTrackCountPattern, ' ')
            .replaceAll(_languagePattern, ' ')
            .replaceAll(_trailingReleaseGroupPattern, ' '))
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  bool isTransparentDirectoryName(String name) {
    final normalized = _normalize(name);
    if (_transparentDirectoryPattern.hasMatch(normalized)) return true;
    final remaining = cleanReleaseTokens(normalized)
        .replaceAll(RegExp(r'[\[\]【】()（）《》]', unicode: true), ' ')
        .replaceAll(RegExp(r'全\s*\d+\s*集|全集', unicode: true), ' ')
        .replaceAll(_resolutionPattern, ' ')
        .replaceAll(_bitratePattern, ' ')
        .replaceAll(_subtitlePattern, ' ')
        .replaceAll(RegExp(r'[\s._&+\-–—]+', unicode: true), '')
        .trim();
    return remaining.isEmpty;
  }

  String _normalize(String value) {
    return EpisodeNameParser.normalizeDigits(value)
        .replaceAll(RegExp(r'[\u3000]+', unicode: true), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  MediaReleaseTags _releaseTags(String value) {
    final resolution = _resolutionPattern.firstMatch(value)?.group(1);
    final source = _sourcePattern.firstMatch(value)?.group(1);
    final codec = _codecPattern.firstMatch(value)?.group(1);
    final bitrate = _bitratePattern.firstMatch(value)?.group(0);
    final ddp = _ddpPattern.firstMatch(value);
    final audioCodecs = _audioCodecPattern
        .allMatches(value)
        .map((match) => _canonicalAudioCodec(match.group(1)!))
        .toSet();
    final subtitles = _subtitlePattern
        .allMatches(value)
        .map((match) => match.group(0)!)
        .toSet()
        .toList(growable: false);
    final subtitleTracks = _subtitleTrackCountPattern
        .allMatches(value)
        .map((match) => match.group(0)!)
        .toSet();
    final releaseGroup = _releaseGroup(value);
    return MediaReleaseTags(
      resolution: _canonicalResolution(resolution),
      bitrate: bitrate,
      source: _canonicalSource(source),
      codec: codec?.replaceAll(RegExp(r'[ ._-]'), '').toUpperCase(),
      dynamicRange: <String>[
        if (_dvPattern.hasMatch(value)) 'DV',
        if (_hdrPattern.hasMatch(value)) 'HDR',
      ],
      audio: <String>[
        if (ddp != null) ddp.group(1) == null ? 'DDP' : 'DDP ${ddp.group(1)}',
        ...audioCodecs,
        if (_atmosPattern.hasMatch(value)) 'Atmos',
        ..._languagePattern
            .allMatches(value)
            .map((match) => match.group(0)!)
            .toSet(),
      ],
      subtitles: <String>[...subtitles, ...subtitleTracks],
      releaseGroup: releaseGroup,
    );
  }

  String? _releaseGroup(String value) {
    final match = _leadingReleaseGroupPattern.firstMatch(value);
    final group = (match?.group(1) ?? match?.group(2))?.trim();
    if (group != null &&
        group.isNotEmpty &&
        !_isReleaseNoise(group) &&
        !RegExp(r'^\d+$').hasMatch(group)) {
      final rest = cleanReleaseTokens(value.substring(match!.end));
      if (rest.isNotEmpty && !RegExp(r'^[\s.()（）\d]+$').hasMatch(rest)) {
        return group;
      }
    }
    return _trailingReleaseGroupPattern
        .firstMatch(value)?[0]
        ?.substring(1)
        .trim();
  }

  static final _needsCleanup =
      RegExp(r'^\d{4,}[\s._-]+|全\s*\d+\s*集|全集|内附|[《》【】\[\]]|\.[a-zA-Z]|_');
  static final _trimming = RegExp(r'^[\s&+.,_\-–—:：]+|[\s&+.,_\-–—:：]+$');
  static String _trimSeparators(String text) =>
      text.replaceAll(_trimming, '').replaceAll(RegExp(r'\s+'), ' ').trim();

  List<String> _titleCandidates(
    String value, {
    required String? releaseGroup,
    required int? year,
    required bool unmodified,
  }) {
    if (value.isEmpty) return const [];
    if (unmodified) return [value];
    var cleaned = value;
    if (releaseGroup != null) {
      final leading = _leadingReleaseGroupPattern.firstMatch(value);
      if (leading != null && (leading[1] ?? leading[2]) == releaseGroup) {
        cleaned = value.substring(leading.end);
      }
    }
    cleaned = cleaned
        .replaceFirst(RegExp(r'^\d{5,}[\s._-]+'), '')
        .replaceAll(directorySeasonPattern, ' ')
        .replaceAll(_versionPattern, ' ')
        .replaceAll(RegExp(r'全\s*\d+\s*集|全集|完结'), ' ')
        .replaceAll(RegExp(r'内附.*$'), ' ');
    if (year != null) {
      cleaned = cleaned.replaceFirst(RegExp('(?<!\\d)$year(?!\\d)'), ' ');
    }
    cleaned = removeEmptyWrappers(cleaned);
    if (releaseGroup == null &&
        RegExp(r'^\[[a-zA-Z]{2,8}\]$').hasMatch(cleaned)) {
      return [cleaned];
    }
    final candidates = <String>[];
    void add(String? title) {
      if (title == null) return;
      final text = _trimSeparators(title
          .replaceAll(RegExp(r'[《》【】\[\]]'), ' ')
          .replaceAll(RegExp(r'[._]+'), ' '));
      if (text.isNotEmpty && !candidates.contains(text)) candidates.add(text);
    }

    final quoted = RegExp(r'《([^》]+)》').firstMatch(cleaned);
    add(quoted?[1]);
    final parts = cleaned.split(RegExp(r'\s*(?:[|｜/／]|\]\s*\[|】\s*【)\s*'));
    if (parts.length > 1) {
      for (final part in parts) {
        add(part);
      }
    } else {
      final alias = RegExp(r'^(.+?)\s*[（(]([^()（）]+)[）)]$').firstMatch(cleaned);
      if (alias != null && _differentScripts(alias[1]!, alias[2]!)) {
        add(alias[1]);
        add(alias[2]);
      } else {
        add(cleaned);
      }
    }
    return candidates;
  }

  static bool _differentScripts(String left, String right) {
    final cjk = RegExp(r'[\u3040-\u30ff\u3400-\u9fff]');
    return cjk.hasMatch(left) != cjk.hasMatch(right);
  }

  int? _year(String value) {
    if (RegExp(r'^\d{4}$').hasMatch(value)) return null;
    final matches = _yearPattern.allMatches(value);
    if (matches.isEmpty) return null;
    final match = matches.last;
    final year = int.parse(match[1]!);
    // 未来的四位尾号更常是正式片名。带括号的年份按明确标注处理。
    if (year > DateTime.now().year + 2 &&
        (match.start == 0 || !'（(【['.contains(value[match.start - 1]))) {
      return null;
    }
    if (match.start == 0 &&
        cleanReleaseTokens(value.substring(match.end))
            .replaceAll(RegExp(r'[\s._-]+'), '')
            .isEmpty) {
      return null;
    }
    return year;
  }

  bool _isReleaseNoise(String value) {
    return _resolutionPattern.hasMatch(value) ||
        _sourcePattern.hasMatch(value) ||
        _codecPattern.hasMatch(value);
  }

  String? _canonicalResolution(String? value) {
    if (value == null) return null;
    final lower =
        value.toLowerCase().replaceAll('×', 'x').replaceAll(RegExp(r'\s+'), '');
    if (lower == '4k' ||
        lower == '8k' ||
        lower == 'uhd' ||
        lower == '3840x2160' ||
        lower == '2160x3840') {
      return lower == '8k' ? '8K' : '4K';
    }
    return lower;
  }

  String? _canonicalSource(String? value) {
    if (value == null) return null;
    return switch (value.toLowerCase().replaceAll(RegExp(r'[\s._]'), '-')) {
      'web-dl' || 'webdl' => 'Web-DL',
      'webrip' => 'WEBRip',
      'bdrip' => 'BDRip',
      'bluray' => 'BluRay',
      'remux' => 'Remux',
      'bdmv' => 'BDMV',
      'uhd-bluray' => 'UHD BluRay',
      'dvdrip' => 'DVDRip',
      'hd-dvd' => 'HD-DVD',
      'nf' => 'Netflix',
      'amzn' => 'Amazon',
      'dsnp' => 'Disney+',
      'atvp' => 'Apple TV+',
      'hmax' => 'Max',
      'hulu' => 'Hulu',
      'cr' => 'Crunchyroll',
      'hami' => 'Hami Video',
      'hbomax' => 'Max',
      'tving' => 'TVING',
      'kktv' => 'KKTV',
      'bd' => 'BD',
      'tvrip' => 'TVRip',
      'hdtv' => 'HDTV',
      _ => value,
    };
  }

  String _canonicalAudioCodec(String value) {
    final channelMatch = RegExp(
      r'^DTS[\s._-]*(\d(?:[._]\d)?)$',
      caseSensitive: false,
    ).firstMatch(value.trim());
    if (channelMatch != null) {
      return 'DTS ${channelMatch.group(1)!.replaceAll('_', '.')}';
    }
    final normalized = value.replaceAll(RegExp(r'[\s._-]+'), '').toLowerCase();
    final dtsChannel = RegExp(r'^dts([0-9].*)$').firstMatch(normalized);
    if (dtsChannel != null) return 'DTS ${dtsChannel.group(1)}';
    return switch (normalized) {
      'truehd' => 'TrueHD',
      'lpcm' => 'LPCM',
      'opus' => 'Opus',
      'vorbis' => 'Vorbis',
      'aac' => 'AAC',
      'flac' => 'FLAC',
      'mp3' => 'MP3',
      'ac3' => 'AC3',
      'dts' => 'DTS',
      'dtshdma' => 'DTS-HD MA',
      'dtsx' => 'DTS-X',
      _ => value.toUpperCase(),
    };
  }

  String _versionEvidence(String value) {
    if (value.contains('导演剪辑版')) return 'director-cut';
    if (value.contains('加长版')) return 'extended-cut';
    if (value.contains('重剪版')) return 'recut';
    if (value.contains('特别篇')) return 'special';
    return 'version';
  }

  MediaContentHint _contentHint(String value) {
    if (_extraPattern.hasMatch(value)) return MediaContentHint.extra;
    if (_theatricalPattern.hasMatch(value)) return MediaContentHint.movie;
    if (_ovaPattern.hasMatch(value)) return MediaContentHint.ova;
    if (_oadPattern.hasMatch(value)) return MediaContentHint.oad;
    if (_specialPattern.hasMatch(value)) return MediaContentHint.special;
    return MediaContentHint.unknown;
  }
}

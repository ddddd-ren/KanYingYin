import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/services/episode_name_parser.dart';
import 'package:kanyingyin/services/media_name_analyzer.dart';
import 'package:path/path.dart' as p;

/// 已确认属于同一部作品的文件。path 必须是未经重命名的原始路径。
final class TmdbEpisodeSource {
  const TmdbEpisodeSource({
    required this.id,
    required this.path,
    this.seasonNumber,
    this.episodeNumber,
    this.absoluteEpisodeNumber,
    this.special = false,
    this.manual = false,
    this.runtimeMinutes,
  });

  final String id;
  final String path;
  final int? seasonNumber;
  final int? episodeNumber;
  final int? absoluteEpisodeNumber;
  final bool special;
  final bool manual;
  final int? runtimeMinutes;
}

final class TmdbEpisodeDecision {
  const TmdbEpisodeDecision._(
    this.seasonNumber,
    this.episodeNumber,
    this.episode,
    this.reason, {
    required this.matched,
    this.catalogConflict = false,
    this.matchedByTitle = false,
  });

  final int? seasonNumber;
  final int? episodeNumber;
  final TmdbEpisodeMetadata? episode;
  final String reason;
  final bool matched;
  final bool catalogConflict;
  final bool matchedByTitle;
}

typedef _Position = (int, int);

/// 同一目录内联合判断编号方式。来源、作品身份和人工保护由调用方先行校验。
final class TmdbEpisodeMatcher {
  const TmdbEpisodeMatcher();

  // 各目录共享同一份不可变的 TMDB 快照，目录释放后索引也能被回收。
  static final _catalogs = Expando<_Catalog>();

  static final _special = RegExp(
    r'特别篇|特別篇|特別編|特别编|番外篇?|第\s*[0零〇]+\s*季|'
    r'(?<![a-z0-9])(?:(?:season[ ._-]*|s)0{1,2}(?=e\d|[^a-z0-9]|$)|'
    r'(?:ova|oad|sp|specials?|extras?)(?=\d|[^a-z]|$))',
    caseSensitive: false,
  );

  static final _regularContent = RegExp(
    r'(?<![a-z])tv(?![a-z])|正[片剧劇編]|本[篇編传傳]|'
    r'(?<![a-z0-9])(?:s|season)[ ._-]*0?[1-9]\d?(?!\d)|'
    r'第\s*[一二两三四五六七八九十百1-9]\d*\s*季|'
    r'(?:全集|全\s*\d+\s*[集话話]|\d+\s*[-~至]\s*\d+)\s*[+＋&＆、]',
    caseSensitive: false,
  );

  static bool isMixedCollection(String name) =>
      _special.hasMatch(name) && _regularContent.hasMatch(name);

  static bool isSpecial(String path) {
    final normalized = path.replaceAll('\\', '/');
    final file = p.posix.basename(normalized);
    if (_special.hasMatch(file)) return true;
    // 合集目录只描述收录范围，不能把正片一并划到第零季。
    final parent = p.posix.basename(p.posix.dirname(normalized));
    return _special.hasMatch(parent) && !_regularContent.hasMatch(parent);
  }

  Map<String, TmdbEpisodeDecision> match(
    TmdbMetadata metadata,
    Iterable<TmdbEpisodeSource> files,
  ) {
    final catalog = _catalogs[metadata] ??= _Catalog(metadata);
    final directories = <String, List<_FileEvidence>>{};
    for (final file in files) {
      final evidence = _FileEvidence(file);
      (directories[evidence.directory] ??= []).add(evidence);
    }
    final result = <String, TmdbEpisodeDecision>{};
    for (final batch in directories.values) {
      catalog.checkNumbering(batch);
      final hint = catalog.directorySeason(batch);
      for (final file in batch) {
        result[file.source.id] = catalog.resolve(file, hint);
      }
    }
    return result;
  }
}

final class _FileEvidence {
  _FileEvidence(this.source) {
    final path = source.path.replaceAll('\\', '/');
    directory = p.posix.dirname(path);
    final parent = p.posix.basename(directory);
    final grandParent = p.posix.basename(p.posix.dirname(directory));
    final stem = p.posix.basenameWithoutExtension(path);
    final episodeText = MediaNameAnalyzer.withoutVideoDimensions(stem);
    final parsed = const EpisodeNameParser().parse(episodeText);
    hasSeasonEpisode = parsed?.seasonNumber != null;
    final fileSeason = _readSeason(stem) ?? parsed?.seasonNumber;
    final parentSeason = MediaNameAnalyzer.isMultiSeasonDirectory(parent)
        ? null
        : _readSeason(parent) ??
            (MediaNameAnalyzer.isMultiSeasonDirectory(grandParent)
                ? null
                : _readSeason(grandParent));
    explicitSeason = fileSeason ?? parentSeason;
    final marker = TmdbEpisodeMatcher.isSpecial('$parent/$stem');
    final staleSpecial = !source.manual &&
        !marker &&
        TmdbEpisodeMatcher.isMixedCollection(parent);
    special = marker ||
        explicitSeason == 0 ||
        !staleSpecial && (source.special || source.seasonNumber == 0);
    conflicting = fileSeason != null &&
            parentSeason != null &&
            fileSeason != parentSeason &&
            !(special && fileSeason == 0) ||
        special && fileSeason != null && fileSeason > 0;
    // 正季目录中也会夹带 OVA，其父目录季号不适用于特别篇。
    if (special && fileSeason == null && parentSeason != 0) {
      explicitSeason = null;
    }
    final numberedExtra = _extraNumber.firstMatch(episodeText);
    absolute = int.tryParse(_absolute.firstMatch(stem)?[1] ?? '') ??
        source.absoluteEpisodeNumber;
    rawNumber = hasSeasonEpisode
        ? parsed!.episodeNumber
        : int.tryParse(numberedExtra?[1] ?? '') ??
            parsed?.episodeNumber ??
            int.tryParse(_number.firstMatch(episodeText)?[1] ?? '') ??
            absolute;
    number = rawNumber ?? source.episodeNumber;
    final cleaned = stem.replaceAll(_releaseTags, ' ');
    name = _key(cleaned);
    segments = {
      if (parsed != null) _key(parsed.episodeTitle),
      for (final part in cleaned.split(_brackets)) _key(part),
    };
    hasChapter = _chapter.hasMatch(cleaned.toLowerCase()) ||
        _chapterNumber.hasMatch(cleaned.toLowerCase());
    parentName = _key(parent);
    // 季名中的数字必须出现在同一段标题内，不能跨过剧名与集号的括号。
    titleParts = {
      for (final part in parent.split(_brackets)) _key(part),
      for (final part in (parsed?.series ?? cleaned).split(_brackets))
        _key(part),
    }..remove('');
    year = _year.firstMatch('$stem $parent')?[0];
    multiEpisode = parsed?.episodeEndNumber != null &&
        parsed?.episodeEndNumber != parsed?.episodeNumber;
  }

  final TmdbEpisodeSource source;
  late final String directory;
  late final String parentName;
  late final String name;
  late final Set<String> segments;
  late final Set<String> titleParts;
  late final bool hasChapter;
  late final bool hasSeasonEpisode;
  late final String? year;
  late final int? rawNumber;
  late final int? number;
  int? explicitSeason;
  int? absolute;
  bool exceedsCatalog = false;
  late final bool special;
  late final bool conflicting;
  late final bool multiEpisode;

  static final _season = RegExp(
    r'(?<![a-z0-9])(?:s|season)[ ._-]*(\d{1,2})(?=e\d|[^0-9a-z]|$)|'
    r'第\s*([零〇一二两三四五六七八九十百\d]+)\s*[季部]',
    caseSensitive: false,
  );
  static final _number = RegExp(
    r'(?:^|[\s._\-\[【]|(?:^|[^a-z])(?:ep|e))(\d{1,3})(?:$|[\]】])',
    caseSensitive: false,
  );
  static final _absolute = RegExp(
    r'(?:\babs(?:olute)?[\s._#-]*|[总總]第?\s*)(\d{1,5})(?!\d)',
    caseSensitive: false,
  );
  static final _brackets = RegExp(r'[\[\]【】()]');
  static final _extraNumber = RegExp(
    r'(?<![a-z])(?:ova|oad|sp|special|特别篇|番外篇?)[\s._\-\[\]【】#]*(\d{1,3})(?!\d|[pi]|[x×]\s*\d)',
    caseSensitive: false,
  );
  static final _year = RegExp(r'(?<!\d)(?:19|20)\d{2}(?!\d)');
  static final _releaseTags = RegExp(
    r'[\[(【](?:\d{3,4}[pi]|[48]K|(?:x|h\.?)26[45]|hevc|aac|flac|'
    r'web[- .]?dl|bdrip|blu[- .]?ray)[^\])】]*[\])】]',
    caseSensitive: false,
  );

  static int? _readSeason(String text) {
    final match = _season.firstMatch(text);
    return EpisodeNameParser.parseNumber(match?[1] ?? match?[2]);
  }

  TmdbEpisodeDecision pending(String reason) => TmdbEpisodeDecision._(
        special ? 0 : explicitSeason,
        number,
        null,
        reason,
        matched: false,
        catalogConflict: exceedsCatalog,
      );
}

final _separator = RegExp(r'[^a-z0-9\u3040-\u30ff\u3400-\u9fff\uac00-\ud7af]');
final _chapter = RegExp(
  r'(?<![a-z])(?:special[\W_]+)?(?:act|part|chapter|special)[\W_]+(viii|vii|iii|vi|iv|ix|ii|i|v|x)(?![a-z])',
);
final _chapterNumber = RegExp(
    r'(?:第([一二三四五六七八九十\d]+)[章节節]|(?<![a-z])(?:special[\W_]+)?(?:act|chapter|part)[\W_]*(\d+))');
final _specialTitleNumber = RegExp(r'(?<=\s)special[\W_]+(\d+)(?!\d)');
final _longVowel = RegExp(r'([a-z])uu(?=[a-z])');
final _generic = RegExp(
  r'^(?:season|episode|ep|e|ova|oad|sp|specials?|extras?|第)?\d*(?:季|集|话|話|部)?$|^(?:特别篇|特別篇|番外篇)$',
);

String _key(String value) {
  const numerals = [
    'i',
    'ii',
    'iii',
    'iv',
    'v',
    'vi',
    'vii',
    'viii',
    'ix',
    'x'
  ];
  return value
      .toLowerCase()
      .replaceAll('é', 'e')
      .replaceAllMapped(_longVowel, (m) => '${m[1]}u')
      .replaceAllMapped(_chapter, (m) => '${numerals.indexOf(m[1]!) + 1}')
      .replaceAllMapped(_specialTitleNumber, (m) => m[1]!)
      .replaceAllMapped(
          _chapterNumber,
          (m) =>
              EpisodeNameParser.parseNumber(m[1] ?? m[2])?.toString() ?? m[0]!)
      .replaceAll(_separator, '');
}

final class _Catalog {
  _Catalog(TmdbMetadata metadata) {
    if (metadata.mediaType != TmdbMediaType.tv) return;
    seriesNames.addAll([
      metadata.title,
      ...metadata.aliases,
      if (metadata.originalTitle != null) metadata.originalTitle!,
    ].map(_key).where((name) => name.length >= 2));
    for (final season in metadata.seasons) {
      final s = season.seasonNumber;
      if (s < 0) continue;
      seasons[s] = season;
      for (final name in [season.name, ...season.aliases]) {
        final key = _key(name);
        if (s > 0 && key.length >= 2 && !_generic.hasMatch(key)) {
          (seasonNames[key] ??= {}).add(s);
        }
      }
      for (final episode in season.episodes) {
        final position = (s, episode.episodeNumber);
        episodes[position] = episode;
        for (final name in [episode.name, ...episode.aliases]) {
          final key = _key(name);
          if (key.length < 2 ||
              _generic.hasMatch(key) ||
              seriesNames.contains(key)) {
            continue;
          }
          _addTitle(key, position);
          for (final series in seriesNames) {
            if (!key.startsWith(series)) continue;
            final subtitle = key.substring(series.length);
            if (subtitle.length >= 2 && !_generic.hasMatch(subtitle)) {
              _addTitle(subtitle, position);
            }
          }
        }
      }
    }
    for (final group in metadata.episodeGroups) {
      final name = _key(group.name);
      final parts = <String, String>{};
      for (final entry in group.entries) {
        final position = (entry.seasonNumber, entry.episodeNumber);
        if (entry.episodeId <= 0 || episodes[position]?.id != entry.episodeId) {
          continue;
        }
        final part =
            parts.putIfAbsent(entry.groupName, () => _key(entry.groupName));
        (groups[entry.order + 1] ??= []).add((
          type: group.type,
          name: name,
          part: part,
          position: position,
        ));
      }
    }
  }

  final groups =
      <int, List<({int type, String name, String part, _Position position})>>{};
  final seasons = <int, TmdbSeasonMetadata>{};
  final episodes = <_Position, TmdbEpisodeMetadata>{};
  final seriesNames = <String>{};
  final seasonNames = <String, Set<int>>{};
  final titles = <String, Map<String, Set<_Position>>>{};
  late final regular = seasons.values.where((s) => s.seasonNumber > 0).toList()
    ..sort((a, b) => a.seasonNumber.compareTo(b.seasonNumber));

  void _addTitle(String key, _Position position) {
    final bucket = titles[key.substring(0, 2)] ??= {};
    (bucket[key] ??= {}).add(position);
  }

  void checkNumbering(List<_FileEvidence> batch) {
    if (seasons.isEmpty ||
        (regular.isEmpty &&
            (seasons[0]!.needsRetry || seasons[0]!.episodes.isEmpty)) ||
        regular.any((s) => s.needsRetry || s.episodeCount <= 0)) {
      return;
    }
    final files = batch
        .where((f) =>
            !f.special &&
            !f.multiEpisode &&
            !f.source.manual &&
            f.rawNumber != null)
        .toList();
    if (files.length < 2) return;
    final total = regular.fold<int>(0, (sum, s) => sum + s.episodeCount);
    final numbers = files.map((f) => f.rawNumber!).toSet();
    // 防止只有几集的独立 OVA 被错选为整部正片，连开头几集也不能据此改写。
    if (numbers.length > total && numbers.where((n) => n > total).length >= 2) {
      for (final file in batch) {
        file.exceedsCatalog = true;
      }
      return;
    }
    if (regular.length < 2 ||
        numbers.length != total ||
        files.length != total ||
        numbers.any((n) => n < 1 || n > total) ||
        files.any((f) =>
            f.explicitSeason != null ||
            f.conflicting ||
            _namedSeasons(f).isNotEmpty)) {
      return;
    }
    for (final file in files) {
      file.absolute ??= file.rawNumber;
    }
  }

  // 旧索引常把未知季写成 1。仅用原始文件和人工指定作为整批推断的依据。
  int? directorySeason(List<_FileEvidence> batch) {
    // 同一目录可以同时放正剧和带独立季名的续季，两组的 01 不能互相抵消。
    final files = batch
        .where((f) =>
            !f.special && !f.multiEpisode && _namedSeasons(f).isEmpty)
        .toList();
    if (files.isEmpty || files.any((f) => f.conflicting)) return null;
    final anchors = <int>{};
    for (final file in files) {
      final source = file.source;
      if (source.manual &&
          source.seasonNumber != null &&
          file.rawNumber != null &&
          file.rawNumber == source.episodeNumber &&
          source.seasonNumber! > 0) {
        anchors.add(source.seasonNumber!);
      } else if (file.explicitSeason != null) {
        anchors.add(file.explicitSeason!);
      }
    }
    if (anchors.isNotEmpty) return anchors.singleOrNull;
    final numbers = files.map((f) => f.number).whereType<int>().toSet();
    if (numbers.length < 2 ||
        numbers.length != files.length ||
        regular.any((s) => s.needsRetry)) {
      return null;
    }
    final parent = files.first.parentName;
    final year =
        files.map((f) => f.year).whereType<String>().toSet().singleOrNull;
    final possible = regular
        .where((s) => numbers.every((n) => n > 0 && n <= s.episodeCount));
    if (year != null) {
      final byYear = possible.where((s) => s.airDate?.startsWith(year) == true);
      if (byYear.length == 1) return byYear.single.seasonNumber;
    }
    final exactSeries = files.every(
        (file) => seriesNames.any(file.titleParts.contains));
    if (!exactSeries && !seriesNames.any(parent.contains)) return null;
    final complete = possible.where((s) => s.episodeCount == numbers.length);
    if (complete.length != 1) return null;
    // 仅靠集数容易把缺集目录误判为较短季度，必须再有剧名或唯一范围佐证。
    final season = complete.single;
    if (possible.length == 1 ||
        exactSeries && season.seasonNumber == 1) {
      return season.seasonNumber;
    }
    return null;
  }

  TmdbEpisodeDecision resolve(_FileEvidence file, int? directoryHint) {
    final source = file.source;
    if (source.manual) {
      final s = source.seasonNumber;
      final n = source.episodeNumber;
      return TmdbEpisodeDecision._(
          s, n, s != null && n != null ? episodes[(s, n)] : null, '保留人工选择',
          matched: s != null && n != null && s >= 0 && n > 0);
    }
    if (seasons.isEmpty) return file.pending('缺少季度资料');
    if (file.multiEpisode) return file.pending('一个文件包含多集');
    if (file.exceedsCatalog) return file.pending('目录集数超出整部剧的集数，请核对作品');
    if (file.conflicting) return file.pending('文件与目录的季号或内容类型冲突');
    final number = file.number;
    final explicit = file.explicitSeason;
    final named = file.special ? <int>{} : _namedSeasons(file);
    if (explicit != null && named.isNotEmpty && !named.contains(explicit)) {
      return file.pending('篇章名与标注季号冲突');
    }
    final season = file.special ? 0 : explicit ?? named.singleOrNull;
    final titled = _byTitle(file, season);
    if (titled.length > 1) return file.pending('多个剧集标题相同');
    if (titled.isNotEmpty) {
      final position = titled.single;
      if (season != null && position.$1 != season) {
        return file.pending('单集标题与标注季号冲突');
      }
      if (explicit != null &&
          (!file.hasChapter || file.hasSeasonEpisode) &&
          number != null &&
          position.$2 != number &&
          _exists((explicit, number))) {
        return file.pending('单集标题与标注集号冲突');
      }
      if (season == null && seasons.values.any((s) => s.needsRetry)) {
        return file.pending('其他季度资料尚未补齐');
      }
      return _at(file, position, '单集标题与 TMDB 匹配', matchedByTitle: true);
    }
    if (file.special && file.hasChapter && !file.hasSeasonEpisode) {
      return file.pending('特别篇的篇章序号缺少对应集名');
    }
    if (number == null || number <= 0) return file.pending('缺少可核对的集号或标题');
    if (explicit != null) return _at(file, (explicit, number), '原始季集编号');
    final grouped = _byGroup(file, number);
    if (grouped.length > 1) return file.pending('多种剧集排序对应不同集数');
    if (grouped.isNotEmpty) return _at(file, grouped.single, 'TMDB 剧集分组');
    if (file.special) {
      if (seasons[0] == null) return file.pending('TMDB 暂无特别篇资料');
      if (seasons[0]!.episodes.isEmpty || seasons[0]!.needsRetry) {
        return file.pending('特别篇资料尚未补齐');
      }
      return _at(file, (0, number), '特别篇编号');
    }
    if (named.length > 1) return file.pending('同一篇章对应多个季度');
    if (season != null) return _at(file, (season, number), '季度或篇章名称');
    if (file.absolute != null) {
      var remaining = file.absolute!;
      for (var i = 0; i < regular.length; i++) {
        final current = regular[i];
        if (current.seasonNumber != i + 1 ||
            current.episodeCount <= 0 ||
            current.needsRetry) {
          break;
        }
        if (remaining <= current.episodeCount) {
          return _at(file, (current.seasonNumber, remaining), '正季连续编号');
        }
        remaining -= current.episodeCount;
      }
      return file.pending('正季连续编号超出已知范围');
    }
    if (directoryHint != null) {
      return _at(file, (directoryHint, number), '同目录季号、年份或整季编号');
    }
    if (regular.length == 1) {
      return _at(file, (regular.single.seasonNumber, number), '作品仅有一个正季');
    }
    return file.pending('多个季度均可能包含此集');
  }

  Set<int> _namedSeasons(_FileEvidence file) {
    final result = <int>{};
    var longest = 0;
    for (final entry in seasonNames.entries) {
      final key = entry.key;
      if (seriesNames.contains(key) || key.length < longest) continue;
      if (!file.titleParts.any((part) => part.contains(key))) continue;
      if (_endsInDigit.hasMatch(key) && !file.titleParts.any((part) =>
          part.endsWith(key) || part.contains('$key第'))) {
        continue;
      }
      if (key.length > longest) result.clear();
      longest = key.length;
      result.addAll(entry.value);
    }
    if (result.isNotEmpty) return result;
    for (final name in seriesNames) {
      if (!file.parentName.startsWith(name)) continue;
      final suffix = file.parentName.substring(name.length);
      if (suffix.length > 2) continue;
      final season = int.tryParse(suffix);
      if (season != null && season > 0 && seasons.containsKey(season)) {
        result.add(season);
      }
    }
    return result;
  }

  static final _endsInDigit = RegExp(r'\d$');

  Set<_Position> _byTitle(_FileEvidence file, int? season) {
    final matches = <_Position>{};
    var longest = 0;
    for (var offset = 0; offset + 1 < file.name.length; offset++) {
      final bucket = titles[file.name.substring(offset, offset + 2)];
      if (bucket == null) continue;
      for (final entry in bucket.entries) {
        final key = entry.key;
        if (key.length < longest || !file.name.startsWith(key, offset)) {
          continue;
        }
        if (!file.segments.contains(key) &&
            !seriesNames
                .any((series) => file.segments.contains('$series$key')) &&
            !(key.length >= 5 && file.name.endsWith(key))) {
          continue;
        }
        if (seriesNames.any((name) =>
            name.contains(key) &&
            file.name.contains(name) &&
            !file.segments.contains(key))) {
          continue;
        }
        if (key.length > longest) matches.clear();
        longest = key.length;
        matches.addAll(entry.value);
      }
    }
    if (matches.length < 2) return matches;
    final inSeason = matches.where((pos) => pos.$1 == season).toSet();
    if (inSeason.isNotEmpty) {
      matches.retainAll(inSeason);
      if (matches.length == 1) return matches;
    }
    final runtime = file.source.runtimeMinutes;
    final year = file.year;
    final narrowed = matches.where((position) {
      final episode = episodes[position]!;
      if (runtime != null &&
          episode.runtime != null &&
          (runtime - episode.runtime!).abs() > 2) {
        return false;
      }
      return year == null ||
          episode.airDate == null ||
          episode.airDate!.startsWith(year);
    }).toSet();
    return narrowed.isEmpty ? matches : narrowed;
  }

  Set<_Position> _byGroup(_FileEvidence file, int number) {
    final result = <_Position>{};
    bool named(String key, int minLength) =>
        key.length >= minLength &&
        !_generic.hasMatch(key) &&
        !seriesNames.contains(key) &&
        (file.parentName.contains(key) || file.name.contains(key));
    for (final order in {number, if (file.absolute != null) file.absolute!}) {
      final entries = groups[order];
      if (entries == null) continue;
      for (final entry in entries) {
        if (file.special != (entry.position.$1 == 0)) continue;
        final absolute = entry.type == 2 && file.absolute != null;
        if (order != (absolute ? file.absolute : number)) continue;
        if (absolute || named(entry.name, 3) || named(entry.part, 2)) {
          result.add(entry.position);
        }
      }
    }
    return result;
  }

  bool _exists(_Position position) {
    final season = seasons[position.$1];
    if (season == null || position.$2 <= 0) return false;
    if (episodes.containsKey(position)) return true;
    return season.episodes.isEmpty &&
        !season.needsRetry &&
        position.$2 <= season.episodeCount;
  }

  TmdbEpisodeDecision _at(_FileEvidence file, _Position position, String reason,
      {bool matchedByTitle = false}) {
    if (!_exists(position)) return file.pending('季集编号超出范围或逐集资料缺失');
    return TmdbEpisodeDecision._(
      position.$1,
      position.$2,
      episodes[position],
      reason,
      matched: true,
      matchedByTitle: matchedByTitle,
    );
  }
}

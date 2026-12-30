import 'package:kanyingyin/modules/cloud/cloud_file_entry.dart';
import 'package:kanyingyin/services/cloud/cloud_remote_ref.dart';
import 'package:kanyingyin/services/local_episode_parser.dart';
import 'package:kanyingyin/services/local_subtitle_matcher.dart';
import 'package:path/path.dart' as p;

/// 每个视频目录只解析一次。调用方只传入同源的直属文件和允许的字幕目录。
class CloudSubtitleMatcher {
  CloudSubtitleMatcher(
      Iterable<CloudFileEntry> videos, Iterable<CloudFileEntry> subtitles,
      {LocalEpisodeParser? parser, this.linkedFolder = false}) {
    final episodeParser = parser ?? LocalEpisodeParser();
    for (final video in videos) {
      _videos[video.remotePath] = _Name(video, episodeParser);
    }
    for (final sub in subtitles) {
      if (sub.isDirectory ||
          !LocalSubtitleMatcher.isSupportedSubtitlePath(sub.name)) {
        continue;
      }
      final parsed = _Name(sub, episodeParser);
      _subs.add(parsed);
    }
    final episodes = _videos.values.where((v) => v.number != null);
    _singleSeries = episodes.map((v) => v.title).toSet().length == 1 &&
        episodes.map((v) => v.season).nonNulls.toSet().length <= 1;
    if (_singleSeries) {
      final keys = episodes.map((v) => v.key).toSet();
      for (final sub in _subs) {
        if (sub.number == null || !keys.contains(sub.key)) continue;
        for (final word in sub.words) {
          (_pairedWords[word] ??= {}).add(sub.number!);
        }
      }
    }
  }

  final bool linkedFolder;
  final _videos = <String, _Name>{};
  final _subs = <_Name>[];
  late final bool _singleSeries;
  final _pairedWords = <String, Set<int>>{};

  static bool isFolder(String name) => const {
        'subs',
        'sub',
        'subtitle',
        'subtitles',
        '字幕',
        '字幕文件',
        '外挂字幕',
        '中文字幕',
        '字幕组',
        '外挂',
        'ass',
        'srt',
        'sup',
      }.contains(name.trim().toLowerCase());

  static int preference(String name) {
    final lower = name.toLowerCase();
    var score = 0;
    if (RegExp(r'中文|国语|简|繁|双语|中英|英中|中字|中日|日中|汉化|ch[st]|chi\b|zh\b|zho\b|gb\b')
        .hasMatch(lower)) {
      score += 8;
    }
    if (RegExp(r'简|chs|zh[-_]cn').hasMatch(lower)) score += 2;
    if (RegExp(r'双语|中英|英中|中日|日中|特效').hasMatch(lower)) score += 3;
    return score;
  }

  List<CloudRemoteRef> match(String videoPath) {
    final video = _videos[videoPath];
    if (video == null) return const [];
    final results = <({CloudRemoteRef ref, int score})>[];
    for (final sub in _subs) {
      final exact = video.base == sub.base;
      if (!exact) {
        if (sub.kind != video.kind ||
            (video.season != null &&
                sub.season != null &&
                video.season != sub.season)) {
          continue;
        }
        final named = sub.base.startsWith('${video.base}.') &&
            _language.hasMatch(sub.base.substring(video.base.length + 1));
        if (!named && (video.number != null || sub.number != null)) {
          if (video.number == null || video.number != sub.number) continue;
          final sameTitle = video.title.isNotEmpty && video.title == sub.title;
          // 不同压制组和译名至少要有连续多集证据及共同的作品关键词。
          final related = video.words.any((word) =>
              sub.words.contains(word) &&
              (_pairedWords[word]?.length ?? 0) >= 2);
          if (!sameTitle &&
              !related &&
              !(linkedFolder &&
                  _singleSeries &&
                  _subs
                          .where((s) => s.key == video.key)
                          .map((s) => s.title)
                          .toSet()
                          .length ==
                      1)) {
            continue;
          }
          if (sub.season == null &&
              video.season != null &&
              _videos.values.any((v) =>
                  v.key == video.key &&
                  v.season != null &&
                  v.season != video.season)) {
            continue;
          }
        } else if (!named && (_videos.length != 1 || video.kind.isNotEmpty)) {
          continue;
        }
      }
      results.add((
        ref: CloudRemoteRef(id: sub.file.id, path: sub.file.remotePath),
        score: preference(sub.file.name) * 2 + (exact ? 1 : 0),
      ));
    }
    results.sort((a, b) => a.score == b.score
        ? a.ref.path.compareTo(b.ref.path)
        : b.score.compareTo(a.score));
    return results.map((r) => r.ref).toList(growable: false);
  }

  static final _language = RegExp(
      r'^(?:ch[st]|zh|zho|eng?|chi|gb|简|繁|中|国|特效|双语|forced|default|sdh)');
  static final _special = RegExp(
      r'(?:^|[\d\s._·\-\[\]【(])(ova|oad|sp(?:ecial)?|nced|ncop|特别篇|番外)(?=$|[\d\s._·\-\[\]】)])',
      caseSensitive: false);

  static String kindOf(String name) {
    final kind =
        _special.firstMatch(p.posix.basename(name))?.group(1)?.toLowerCase();
    return switch (kind) {
      null => '',
      '特别篇' || 'special' || '番外' => 'sp',
      _ => kind,
    };
  }
}

class _Name {
  _Name(this.file, LocalEpisodeParser parser) {
    base = p.posix.basenameWithoutExtension(file.name).toLowerCase();
    final parsed = parser.parse(file.remotePath);
    final label = _label.firstMatch(base);
    number = int.tryParse(label?.group(1) ?? '') ?? parsed?.episodeNumber;
    season = int.tryParse(_season.firstMatch(base)?.group(1) ?? '') ??
        parsed?.seasonNumber;
    kind = CloudSubtitleMatcher.kindOf(file.name);
    final raw = label != null
        ? base.substring(0, label.start).trim().replaceFirst(_group, '')
        : parsed?.seriesName.toLowerCase() ?? base;
    title = raw.replaceAll(RegExp(r'[\s._·\-\[\]【】()]+'), '');
    words = RegExp(r'[a-z]{4,}')
        .allMatches(raw)
        .map((m) => m[0]!)
        .where((word) => !const {
              'season',
              'episode',
              'special',
              'series',
              'movie',
              'bdrip',
              'hevc',
              'bluray',
              'webdl',
              'flac'
            }.contains(word))
        .toSet();
  }

  static final _label = RegExp(
      r'(?:[\[【(]|(?:^|[\s._-])(?=(?:sp|ova|oad|特别篇)))\s*(?:sp|ova|oad|特别篇)?[ ·._-]*(\d{1,3})(?:[ ·._-]*(?:sp|ova|oad|特别篇|番外))?\s*(?=[\]】). _-]|$)');
  static final _season = RegExp(r'(?:\bs|season[ ._-]*)(\d{1,2})(?:e|\b)');
  static final _group = RegExp(r'^\[[^\]]+\]\s*(?=.)');
  final CloudFileEntry file;
  late final String base;
  late final String title;
  late final Set<String> words;
  late final String kind;
  late final int? number;
  late final int? season;
  (int?, String) get key => (number, kind);
}

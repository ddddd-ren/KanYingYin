import 'package:kanyingyin/modules/cloud/cloud_file_entry.dart';
import 'package:kanyingyin/modules/cloud/cloud_source.dart';
import 'package:kanyingyin/services/cloud/cloud_remote_ref.dart';
import 'package:kanyingyin/services/cloud/cloud_source_path_scope.dart';
import 'package:kanyingyin/services/local_episode_parser.dart';
import 'package:kanyingyin/services/local_subtitle_matcher.dart';
import 'package:kanyingyin/services/subtitle_search_scope.dart';
import 'package:path/path.dart' as p;

/// 同一来源内按目录和文件名建立索引，避免每个子目录重复解析上级的全部字幕。
final class CloudSubtitleIndex {
  final _buckets = <String, Map<String, List<CloudFileEntry>>>{};

  static SubtitleSearchScope scopeFor(CloudSource source, String dir) {
    return scopeForRoots(source.remoteRoots.map((ref) => ref.path), dir);
  }

  static SubtitleSearchScope scopeForRoots(Iterable<String> roots, String dir) {
    // 嵌套挂载取最具体的根，不能从一个挂载回溯到另一个挂载。
    String? root;
    for (final reference in roots) {
      final path = CloudSourcePathScope.normalizePath(reference);
      if ((path == dir || path == '/' || dir.startsWith('$path/')) &&
          (root == null || root.length < path.length)) {
        root = path;
      }
    }
    return SubtitleSearchScope(dir,
        paths: p.posix,
        allows: (path) =>
            root != null &&
            (path == root || root == '/' || path.startsWith('$root/')));
  }

  void add(CloudFileEntry file) {
    if (file.isDirectory ||
        !LocalSubtitleMatcher.isSupportedSubtitlePath(file.name)) {
      return;
    }
    final key = SubtitleSearchScope.subtitleKey(
        p.posix.basenameWithoutExtension(file.name));
    void addTo(String dir) {
      final bucket = _buckets[dir] ??= {};
      (bucket[key] ??= []).add(file);
    }

    final parent = p.posix.dirname(file.remotePath);
    addTo(parent);
    if (CloudSubtitleMatcher.isFolder(p.posix.basename(parent))) {
      addTo(p.posix.dirname(parent));
    }
  }

  CloudSubtitleMatcher? matcher(
    List<CloudFileEntry> videos,
    SubtitleSearchScope scope, {
    LocalEpisodeParser? parser,
  }) {
    if (scope.directories.isEmpty) return null;
    final subs = <String, CloudFileEntry>{};
    late final keys = {
      for (final file in videos) ...[
        SubtitleSearchScope.nameKey(
            p.posix.basenameWithoutExtension(file.name)),
        ...scope.workKeys(file.name),
      ],
    };
    for (final dir in scope.directories) {
      final bucket = _buckets[dir];
      if (bucket == null) continue;
      final groups = dir == scope.directories.first
          ? bucket.values
          : keys.map((key) => bucket[key]).nonNulls;
      for (final group in groups) {
        for (final file in group) {
          subs[file.remotePath] = file;
        }
      }
    }
    if (subs.isEmpty) return null;
    return CloudSubtitleMatcher(videos, subs.values,
        parser: parser, scope: scope);
  }
}

/// 每个视频目录只解析一次。手动关联的字幕文件夹独立匹配。
class CloudSubtitleMatcher {
  CloudSubtitleMatcher(
      Iterable<CloudFileEntry> videos, Iterable<CloudFileEntry> subtitles,
      {LocalEpisodeParser? parser, this.linkedFolder = false, this.scope}) {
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
  final SubtitleSearchScope? scope;
  final _videos = <String, _Name>{};
  final _subs = <_Name>[];
  late final bool _singleSeries;
  final _pairedWords = <String, Set<int>>{};

  static bool isFolder(String name) =>
      SubtitleSearchScope.isSubtitleFolder(name);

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
      final named = exact || sub.subtitleKey == video.nameKey;
      final work = !named &&
          (scope?.workKeys(video.file.name).contains(sub.subtitleKey) ?? false);
      final nearby = linkedFolder ||
          sub.directory == video.directory ||
          (isFolder(p.posix.basename(sub.directory)) &&
              p.posix.dirname(sub.directory) == video.directory);
      if (!named && !work) {
        if (!nearby || (scope?.isDisc ?? false)) continue;
        if (sub.kind != video.kind ||
            (video.season != null &&
                sub.season != null &&
                video.season != sub.season)) {
          continue;
        }
        if (video.number != null || sub.number != null) {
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
        } else if (_videos.length != 1 || video.kind.isNotEmpty) {
          continue;
        }
      }
      results.add((
        ref: CloudRemoteRef(id: sub.file.id, path: sub.file.remotePath),
        score: (named ? 100 : 0) +
            (nearby ? 40 : 0) +
            preference(sub.file.name) * 2 +
            (exact ? 1 : 0),
      ));
    }
    results.sort((a, b) => a.score == b.score
        ? a.ref.path.compareTo(b.ref.path)
        : b.score.compareTo(a.score));
    return results.map((r) => r.ref).toList(growable: false);
  }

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
  late final directory = p.posix.dirname(file.remotePath);
  late final nameKey = SubtitleSearchScope.nameKey(base);
  late final subtitleKey = SubtitleSearchScope.subtitleKey(base);
  late final String title;
  late final Set<String> words;
  late final String kind;
  late final int? number;
  late final int? season;
  (int?, String) get key => (number, kind);
}

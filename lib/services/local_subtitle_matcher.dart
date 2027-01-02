import 'dart:io';

import 'package:kanyingyin/modules/local/local_episode_info.dart';
import 'package:kanyingyin/services/local_media_entry_provider.dart';
import 'package:kanyingyin/services/local_episode_parser.dart';
import 'package:kanyingyin/services/subtitle_search_scope.dart';
import 'package:path/path.dart' as p;

/// 仅在一次扫描内复用目录候选，避免影响后续扫描和播放时的实时读取。
class LocalSubtitleScanSession {
  LocalSubtitleScanSession({String? sourcePath})
      : _root = sourcePath == null ? null : p.normalize(sourcePath);

  final String? _root;
  final _directories = <String, Future<_SubtitleDirectory>>{};
  final _scopes = <String, SubtitleSearchScope>{};
  final _episodes = <String, LocalEpisodeInfo?>{};
  final _candidates = <String, Future<_SubtitleCandidates>>{};
  final _changed = <String>{};
  final _withSubtitles = <String>{};
  final _unavailable = <String>{};

  bool _allows(String path) =>
      _root == null || p.equals(_root, path) || p.isWithin(_root, path);

  SubtitleSearchScope _scope(String dir) => _scopes.putIfAbsent(
        dir,
        () => SubtitleSearchScope(dir,
            paths: p.context, allows: _allows, allowRoot: _root != null),
      );

  /// 索引已枚举过文件系统，只保存候选路径，避免每个目录再次读盘。
  void rememberDirectory(String dir, List<LocalMediaEntry> entries,
      {required bool changed}) {
    final contents = _SubtitleDirectory();
    for (final entry in entries) {
      contents.add(entry.location.value, entry.name, entry.isDirectory);
    }
    final path = p.normalize(dir);
    _directories[path] = Future.value(contents);
    for (final base in _bases(path)) {
      if (changed) _changed.add(base);
      if (contents.files.isNotEmpty) _withSubtitles.add(base);
    }
  }

  Iterable<String> _bases(String path) sync* {
    yield path;
    if (SubtitleSearchScope.isSubtitleFolder(p.basename(path))) {
      yield p.dirname(path);
    }
  }

  void markUnavailable(String dir) {
    final path = p.normalize(dir);
    _directories[path] = Future.value(_SubtitleDirectory());
    _unavailable.addAll(_bases(path));
  }

  bool needsRefresh(String dir, {required bool unmatched}) {
    final scope = _scope(dir);
    return !scope.directories.any(_unavailable.contains) &&
        (scope.directories.any(_changed.contains) ||
            unmatched && scope.directories.any(_withSubtitles.contains));
  }
}

class LocalSubtitleMatcher {
  LocalSubtitleMatcher({
    LocalEpisodeParser? episodeParser,
  }) : _episodeParser = episodeParser ?? LocalEpisodeParser();

  final LocalEpisodeParser _episodeParser;

  static const subtitleExtensions = {
    '.ass',
    '.ssa',
    '.srt',
    '.sup',
    '.vtt',
  };

  static bool isSupportedSubtitlePath(String path) {
    return subtitleExtensions.contains(p.extension(path).toLowerCase());
  }

  LocalMediaEntry? findForEntry({
    required LocalMediaEntry video,
    required List<LocalMediaEntry> siblings,
  }) {
    final videoBaseName = p.basenameWithoutExtension(video.name);
    final candidates = <_EntrySubtitleScore>[];
    for (final entry in siblings) {
      if (entry.isDirectory || !isSupportedSubtitlePath(entry.name)) continue;
      final sameName = _isSameName(entry.name, videoBaseName) ||
          SubtitleSearchScope.subtitleKey(
                  p.basenameWithoutExtension(entry.name)) ==
              SubtitleSearchScope.nameKey(videoBaseName);
      final episodeMatch = _matchesEpisode(
        videoEpisodePath: video.name,
        subtitlePath: entry.name,
      );
      if (!sameName && !episodeMatch) continue;
      candidates.add(_EntrySubtitleScore(
        entry: entry,
        score: _SubtitleScore(
          path: entry.location.stableId,
          priority: _subtitlePriority(
            sameName: sameName,
            inSubtitleDirectory: false,
            episodeMatch: episodeMatch,
          ),
          score: _scoreSubtitle(
            videoPath: video.name,
            subtitlePath: entry.name,
            sameName: sameName,
            inSubtitleDirectory: false,
            episodeMatch: episodeMatch,
          ),
          autoSelectable: true,
        ),
      ));
    }
    if (candidates.isEmpty) return null;
    candidates.sort(
      (left, right) => _compareSubtitleScore(left.score, right.score),
    );
    return candidates.first.entry;
  }

  Future<String?> findForVideo(
    String videoPath, {
    LocalSubtitleScanSession? scanSession,
  }) async {
    final scored =
        (await _scoredSubtitleCandidates(videoPath, scanSession: scanSession))
            .where((candidate) => candidate.autoSelectable)
            .toList();
    if (scored.isEmpty) return null;

    scored.sort(_compareSubtitleScore);
    return scored.first.path;
  }

  Future<List<String>> findAllForVideo(String videoPath,
      {String? sourcePath}) async {
    final scored = await _scoredSubtitleCandidates(
      videoPath,
      scanSession: LocalSubtitleScanSession(sourcePath: sourcePath),
    );
    scored.sort(_compareSubtitleScore);
    return scored.map((candidate) => candidate.path).toList(growable: false);
  }

  Future<List<_SubtitleScore>> _scoredSubtitleCandidates(
    String videoPath, {
    LocalSubtitleScanSession? scanSession,
  }) async {
    if (videoPath.startsWith('content://')) return [];
    final videoDir = p.normalize(p.dirname(videoPath));
    final videoBaseName = p.basenameWithoutExtension(videoPath).toLowerCase();
    final videoKey = SubtitleSearchScope.nameKey(videoBaseName);
    final session = scanSession ?? LocalSubtitleScanSession();
    final scope = session._scope(videoDir);
    late final workKeys = scope.workKeys(p.basename(videoPath));
    late final videoEpisode = _episodeParser.parse(videoPath);
    final scored = <_SubtitleScore>[];
    final seen = <String>{};
    for (final dir in scope.directories) {
      final nearby = dir == videoDir;
      final candidates = await session._candidates.putIfAbsent(
        dir,
        () => _subtitleCandidates(dir, session),
      );
      if (candidates.files.isEmpty) continue;
      final relevant =
          nearby ? candidates.files : candidates.named({videoKey, ...workKeys});
      for (final candidate in relevant) {
        if (!seen.add(candidate.path)) continue;
        final exact = candidate.base == videoBaseName;
        final named = exact || candidate.key == videoKey;
        final work = !named && workKeys.contains(candidate.key);
        // 上级可能是整个媒体库。集号相同或仅有一份字幕都不足以认定作品。
        if (!nearby && !named && !work) continue;
        final episodeMatch = !named &&
            !work &&
            !scope.isDisc &&
            videoEpisode != null &&
            _sameEpisode(
                videoEpisode,
                session._episodes.putIfAbsent(candidate.path,
                    () => _episodeParser.parse(candidate.path)));
        final inSub = p.dirname(candidate.path) != dir;
        scored.add(_SubtitleScore(
          path: candidate.path,
          priority: exact && nearby
              ? 0
              : named
                  ? 1
                  : work
                      ? 2
                      : episodeMatch
                          ? (inSub ? 3 : 4)
                          : 5,
          score: (nearby ? 50 : 0) +
              (exact ? 20 : 0) +
              (inSub ? 0 : 10) +
              _languageScore(candidate.base),
          autoSelectable: named || work || episodeMatch,
        ));
      }
    }

    return scored;
  }

  bool _matchesEpisode({
    required String videoEpisodePath,
    required String subtitlePath,
  }) {
    return _sameEpisode(_episodeParser.parse(videoEpisodePath),
        _episodeParser.parse(subtitlePath));
  }

  bool _sameEpisode(
      LocalEpisodeInfo? videoEpisode, LocalEpisodeInfo? subtitleEpisode) {
    if (videoEpisode == null || subtitleEpisode == null) return false;
    if (videoEpisode.episodeNumber == null ||
        subtitleEpisode.episodeNumber != videoEpisode.episodeNumber) {
      return false;
    }
    if ((videoEpisode.seasonNumber == 0) !=
        (subtitleEpisode.seasonNumber == 0)) {
      return false;
    }
    if (videoEpisode.seasonNumber != null &&
        subtitleEpisode.seasonNumber != null &&
        videoEpisode.seasonNumber != subtitleEpisode.seasonNumber) {
      return false;
    }
    return _normalizeTitle(videoEpisode.seriesName) ==
        _normalizeTitle(subtitleEpisode.seriesName);
  }

  int _compareSubtitleScore(_SubtitleScore a, _SubtitleScore b) {
    final priority = a.priority.compareTo(b.priority);
    if (priority != 0) return priority;

    final score = b.score.compareTo(a.score);
    if (score != 0) return score;

    return a.path.compareTo(b.path);
  }

  int _subtitlePriority({
    required bool sameName,
    required bool inSubtitleDirectory,
    required bool episodeMatch,
  }) {
    if (sameName) return 0;
    if (inSubtitleDirectory) return 1;
    if (episodeMatch) return 2;
    return 3;
  }

  bool _isSameName(String subtitlePath, String baseName) {
    return p.basenameWithoutExtension(subtitlePath).toLowerCase() ==
        baseName.toLowerCase();
  }

  Future<_SubtitleCandidates> _subtitleCandidates(
      String dir, LocalSubtitleScanSession session) async {
    Future<_SubtitleDirectory> read(String path) =>
        session._directories.putIfAbsent(path, () => _readDirectory(path));
    final contents = await read(dir);
    final candidates = [...contents.files];
    for (final folder in contents.folders) {
      candidates.addAll((await read(folder)).files);
    }
    return _SubtitleCandidates(candidates);
  }

  Future<_SubtitleDirectory> _readDirectory(String dirPath) async {
    final contents = _SubtitleDirectory();
    try {
      await for (final entry in Directory(dirPath).list(followLinks: false)) {
        if (entry is Link) continue;
        contents.add(entry.path, p.basename(entry.path), entry is Directory);
      }
    } on FileSystemException {
      // 某一级不可访问时，继续尝试其他允许的目录。
    }
    return contents;
  }

  int _scoreSubtitle({
    required String videoPath,
    required String subtitlePath,
    required bool sameName,
    required bool inSubtitleDirectory,
    required bool episodeMatch,
  }) {
    var score = 0;
    final videoDir = p.dirname(videoPath);
    if (sameName) {
      score += 100;
    }
    if (inSubtitleDirectory) {
      score += 60;
    }
    if (episodeMatch) {
      score += 50;
    }
    if (p.dirname(subtitlePath) == videoDir) {
      score += 30;
    }

    final videoEpisode = _episodeParser.parse(videoPath);
    final subtitleEpisode = _episodeParser.parse(subtitlePath);
    if (videoEpisode != null && subtitleEpisode != null) {
      if (_normalizeTitle(videoEpisode.seriesName) ==
          _normalizeTitle(subtitleEpisode.seriesName)) {
        score += 20;
      }
    }

    return score +
        _languageScore(p.basenameWithoutExtension(subtitlePath).toLowerCase());
  }

  int _languageScore(String name) {
    var score = 0;
    if (name.contains('sc') || name.contains('chs') || name.contains('gb')) {
      score += 6;
    }
    if (name.contains('zh') || name.contains('简')) {
      score += 5;
    }
    if (name.contains('tc') || name.contains('cht') || name.contains('繁')) {
      score += 3;
    }
    return score;
  }

  String _normalizeTitle(String value) {
    return value
        .toLowerCase()
        .replaceAll(RegExp(r'[\s._\-\[\]\(\)\u3000]+'), '');
  }
}

class _SubtitleCandidates {
  _SubtitleCandidates(this.files);

  final List<_SubtitleCandidate> files;
  late final _byKey = _index();

  Map<String, List<_SubtitleCandidate>> _index() {
    final result = <String, List<_SubtitleCandidate>>{};
    for (final file in files) {
      (result[file.key] ??= []).add(file);
    }
    return result;
  }

  Iterable<_SubtitleCandidate> named(Set<String> keys) =>
      keys.map((key) => _byKey[key]).nonNulls.expand((files) => files);
}

class _SubtitleCandidate {
  final String path;
  late final base = p.basenameWithoutExtension(path).toLowerCase();
  late final key = SubtitleSearchScope.subtitleKey(base);

  _SubtitleCandidate(this.path);
}

class _SubtitleDirectory {
  final files = <_SubtitleCandidate>[];
  final folders = <String>[];

  void add(String path, String name, bool directory) {
    if (directory) {
      if (SubtitleSearchScope.isSubtitleFolder(name)) folders.add(path);
    } else if (LocalSubtitleMatcher.isSupportedSubtitlePath(name)) {
      files.add(_SubtitleCandidate(path));
    }
  }
}

class _SubtitleScore {
  final String path;
  final int priority;
  final int score;
  final bool autoSelectable;

  const _SubtitleScore({
    required this.path,
    required this.priority,
    required this.score,
    required this.autoSelectable,
  });
}

class _EntrySubtitleScore {
  const _EntrySubtitleScore({
    required this.entry,
    required this.score,
  });

  final LocalMediaEntry entry;
  final _SubtitleScore score;
}

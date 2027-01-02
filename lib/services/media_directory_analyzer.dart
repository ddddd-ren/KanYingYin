import 'package:kanyingyin/modules/media/media_name_analysis.dart';
import 'package:kanyingyin/services/media_name_analyzer.dart';
import 'package:path/path.dart' as p;

/// 原始路径的解析结果。身份不含来源、目录和季度，跨来源使用前须先隔离来源。
final class MediaDirectoryEntry {
  const MediaDirectoryEntry._({
    required this.path,
    required this.analysis,
    required this.title,
    required this.aliases,
    required this.year,
    required this.seasonNumber,
    required this.folderSeasonNumber,
    required this.episodeNumber,
    required this.contentHint,
    required this.releaseTags,
    required this.confidence,
    required this.isCandidate,
    required this.evidence,
  });

  final String path;
  final MediaNameAnalysis analysis;
  final String title;
  final List<String> aliases;
  final int? year;
  final int? seasonNumber;
  final int? folderSeasonNumber;
  final int? episodeNumber;
  final MediaContentHint contentHint;
  final MediaReleaseTags releaseTags;
  final double confidence;
  final bool isCandidate;
  final List<String> evidence;

  String? get episodeTitle => analysis.episodeTitle;
  bool get hasSeasonConflict =>
      !isSpecial &&
      analysis.seasonNumber != null &&
      folderSeasonNumber != null &&
      analysis.seasonNumber != folderSeasonNumber;
  bool get isSpecial =>
      seasonNumber == 0 ||
      contentHint == MediaContentHint.special ||
      contentHint == MediaContentHint.ova ||
      contentHint == MediaContentHint.oad ||
      contentHint == MediaContentHint.extra;
  bool get isEpisode =>
      !isCandidate &&
      !isSpecial &&
      !hasSeasonConflict &&
      contentHint != MediaContentHint.movie &&
      title.isNotEmpty &&
      (episodeNumber ?? 0) > 0 &&
      confidence >= 0.85;
  bool get isAbsoluteNumber =>
      isEpisode && seasonNumber == null && analysis.isAbsoluteNumber;
  String get identity {
    final key = MediaDirectoryAnalyzer.normalizeTitle(title);
    if (key.isEmpty) return '';
    final kind = isSpecial && contentHint == MediaContentHint.unknown
        ? MediaContentHint.special
        : contentHint;
    return '$key|${year ?? ''}|${kind.name}';
  }
}

/// 同一来源内按原始目录分别推断。只数不同集号，同一集的多个版本不增加证据。
final class MediaDirectoryAnalyzer {
  const MediaDirectoryAnalyzer({this.nameAnalyzer = const MediaNameAnalyzer()});

  final MediaNameAnalyzer nameAnalyzer;

  static String normalizeTitle(String value) =>
      value.trim().toLowerCase().replaceAll(RegExp(r'[\s._\-–—]+'), ' ');

  static bool isGenericDirectory(String value) =>
      const {
        '.',
        '/',
        '影视',
        '电影',
        '电视剧',
        '剧集',
        'tv',
        'shows',
        'series',
        '动漫',
        '综艺',
        '綜藝',
        'anime',
        '媒体',
        'media',
        '视频',
        'video',
        'videos',
        '网盘',
        '夸克网盘',
        '已整理',
        'movies',
        '下载',
        'downloads',
        '合集',
        '混合',
        '混合目录',
        '百度网盘',
        '115网盘',
        'openlist',
      }.contains(value.trim().toLowerCase()) ||
      RegExp(r'^[a-z]:$', caseSensitive: false).hasMatch(value);

  static final _specialDirectory = RegExp(
    r'^(?:ova|oad|sp|specials?|特别篇|特別篇|特別編|番外篇?|花絮|预告|預告|extras?|trailers?|剧场版|劇場版|电影版)$',
    caseSensitive: false,
  );
  static final _specialMarker = RegExp(
    r'(?<![a-z])(?:ova|oad|sp(?:ecials?)?|extras?|trailers?)(?![a-z])|'
    r'特别篇|特別篇|特別編|番外篇?|花絮|预告|預告|幕后|幕後',
    caseSensitive: false,
  );
  static final _specialNumber = RegExp(
    r'^[\s._\-\[\]【】()]*?(?:第|EP?|#)?\s*(\d{1,4})(?!\d|[pPkK]|[bB]it)',
    caseSensitive: false,
  );

  Map<String, MediaDirectoryEntry> analyze(Iterable<String> paths) {
    final folders = <String, List<(String, MediaNameAnalysis)>>{};
    for (final path in paths) {
      final normalized = path.replaceAll('\\', '/');
      final parent = p.posix.dirname(normalized);
      final name = p.posix.basename(normalized);
      (folders[parent] ??= [])
          .add((path, nameAnalyzer.analyze(name, isDirectory: false)));
    }
    final result = <String, MediaDirectoryEntry>{};
    for (final folder in folders.entries) {
      final context = _context(folder.key);
      final numbers = <(String, int?, int?), Set<int>>{};
      final titles = <String>{};
      for (final (_, file) in folder.value) {
        if (file.contentHint != MediaContentHint.unknown ||
            file.seasonNumber == 0 ||
            file.episodeNumber == null ||
            file.titleCandidates.isEmpty) {
          continue;
        }
        final title = normalizeTitle(file.titleCandidates.first);
        final key = (
          title,
          file.year ?? context.year,
          file.seasonNumber ?? context.season
        );
        (numbers[key] ??= {}).add(file.episodeNumber!);
        titles.add(title);
      }
      for (final (path, file) in folder.value) {
        final original = file.titleCandidates.firstOrNull;
        final parentTitle = context.titles.firstOrNull;
        final singleWork = titles.length < 2;
        final fileKey = normalizeTitle(original ?? '');
        final year = file.year ?? context.year;
        var season = file.seasonNumber ?? context.season;
        var number = file.episodeNumber;
        var hint = file.contentHint == MediaContentHint.unknown
            ? context.hint
            : file.contentHint;
        var title = original ?? (number == null ? '' : parentTitle ?? '');
        final special = season == 0 ||
            hint != MediaContentHint.unknown && hint != MediaContentHint.movie;
        if (special) {
          season = 0;
          if (hint == MediaContentHint.unknown) hint = MediaContentHint.special;
          final stem = nameAnalyzer.cleanReleaseTokens(
              p.posix.basenameWithoutExtension(file.originalName));
          final marker = _specialMarker.firstMatch(stem);
          if (marker != null) {
            final prefix = stem
                .substring(0, marker.start)
                .replaceAll(RegExp(r'[\s._\-\[【(]+$'), '')
                .trim();
            final suffix = stem.substring(marker.end);
            number ??=
                int.tryParse(_specialNumber.firstMatch(suffix)?[1] ?? '');
            title = prefix.isEmpty
                ? (parentTitle ?? '')
                : nameAnalyzer
                        .analyze(prefix, isDirectory: true)
                        .titleCandidates
                        .firstOrNull ??
                    prefix;
          } else if (parentTitle != null && file.seasonNumber != 0) {
            title = parentTitle;
          }
        }
        final corroborated = file.isCandidate &&
            (numbers[(fileKey, year, season)]?.length ?? 0) >= 2;
        final conflict = !special &&
            file.seasonNumber != null &&
            context.season != null &&
            file.seasonNumber != context.season;
        final ambiguousParent = original == null &&
            number != null &&
            (!singleWork && !titles.contains(normalizeTitle(title)) ||
                title.isEmpty);
        final candidate = !special &&
            hint != MediaContentHint.movie &&
            number != null &&
            (file.isCandidate && !corroborated || ambiguousParent || conflict);
        final aliases = <String>{
          ...file.titleCandidates,
          if (singleWork &&
              number != null &&
              !special &&
              (file.year == null ||
                  context.year == null ||
                  file.year == context.year))
            ...context.titles,
        }..removeWhere(
            (value) => normalizeTitle(value) == normalizeTitle(title));
        result[path] = MediaDirectoryEntry._(
          path: path,
          analysis: file,
          title: title,
          aliases: List.unmodifiable(aliases),
          year: year,
          seasonNumber: season,
          folderSeasonNumber: context.season,
          episodeNumber: number,
          contentHint: hint,
          releaseTags: file.releaseTags.inherit(context.tags),
          confidence: conflict || ambiguousParent
              ? 0.3
              : candidate
                  ? 0.6
                  : corroborated
                      ? 0.95
                      : file.confidence,
          isCandidate: candidate,
          evidence: List.unmodifiable([
            ...file.evidence,
            if (corroborated) 'sibling-episodes',
            if (original == null && title.isNotEmpty) 'directory-title',
            if (context.season != null) 'directory-season',
            if (conflict) 'season-conflict',
            if (ambiguousParent) 'ambiguous-directory',
          ]),
        );
      }
    }
    return result;
  }

  _DirectoryContext _context(String directory) {
    var current = directory;
    int? season;
    int? year;
    var tags = const MediaReleaseTags();
    var hint = MediaContentHint.unknown;
    var titles = const <String>[];
    while (current != '.' && current != '/' && current.isNotEmpty) {
      final name = p.posix.basename(current);
      if (isGenericDirectory(name)) break;
      final analysis = nameAnalyzer.analyze(name, isDirectory: true);
      final marker = _specialDirectory.hasMatch(name);
      if (marker) hint = analysis.contentHint;
      season ??= analysis.seasonNumber;
      year ??= analysis.year;
      tags = tags.inherit(analysis.releaseTags);
      if (!marker &&
          analysis.role != MediaNodeRole.advertisement &&
          !nameAnalyzer.isTransparentDirectoryName(name)) {
        titles = analysis.titleCandidates
            .where((t) => !isGenericDirectory(t))
            .toList();
        if (titles.isNotEmpty || analysis.seasonNumber == null) break;
      }
      final parent = p.posix.dirname(current);
      if (current == parent) break;
      current = parent;
    }
    return _DirectoryContext(titles, season, year, tags, hint);
  }
}

final class _DirectoryContext {
  const _DirectoryContext(
      this.titles, this.season, this.year, this.tags, this.hint);
  final List<String> titles;
  final int? season;
  final int? year;
  final MediaReleaseTags tags;
  final MediaContentHint hint;
}

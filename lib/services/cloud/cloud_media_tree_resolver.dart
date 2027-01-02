import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:kanyingyin/modules/cloud/cloud_file_entry.dart';
import 'package:kanyingyin/modules/cloud/cloud_media_tree.dart';
import 'package:kanyingyin/modules/media/media_name_analysis.dart';
import 'package:kanyingyin/services/cloud/cloud_media_path_parser.dart';
import 'package:kanyingyin/services/cloud/cloud_series_identity_resolver.dart';
import 'package:kanyingyin/services/episode_name_parser.dart';
import 'package:kanyingyin/services/media_directory_analyzer.dart';
import 'package:kanyingyin/services/local_video_file_types.dart';
import 'package:kanyingyin/services/media_name_analyzer.dart';
import 'package:kanyingyin/services/numbered_episode_name.dart';
import 'package:path/path.dart' as p;

class CloudMediaTreeResolver {
  const CloudMediaTreeResolver({
    this.nameAnalyzer = const MediaNameAnalyzer(),
  });

  final MediaNameAnalyzer nameAnalyzer;

  CloudMediaTree resolve({
    required String sourceId,
    required List<String> configuredRoots,
    required Map<String, List<CloudFileEntry>> directoryEntries,
    required int minSizeBytes,
  }) {
    final normalizedSourceId = sourceId.trim();
    if (normalizedSourceId.isEmpty) {
      throw ArgumentError.value(sourceId, 'sourceId', '来源标识不能为空');
    }
    final context = _ResolutionContext(
      sourceId: normalizedSourceId,
      directoryEntries: <String, List<CloudFileEntry>>{
        for (final entry in directoryEntries.entries)
          CloudSeriesIdentityResolver.normalizeRemotePath(entry.key):
              entry.value,
      },
      minSizeBytes: minSizeBytes,
      nameAnalyzer: nameAnalyzer,
    );
    final roots = configuredRoots
        .map(CloudSeriesIdentityResolver.normalizeRemotePath)
        .toSet()
        .toList()
      ..sort((first, second) => first.length.compareTo(second.length));
    final canonicalRoots = <String>[];
    for (final root in roots) {
      final isNested = canonicalRoots.any(
        (parent) =>
            root == parent || parent == '/' || root.startsWith('$parent/'),
      );
      if (!isNested) canonicalRoots.add(root);
    }
    for (final root in canonicalRoots) {
      context.discoverConfiguredRoot(root);
    }
    return context.build();
  }
}

class _ResolutionContext {
  _ResolutionContext({
    required this.sourceId,
    required this.directoryEntries,
    required this.minSizeBytes,
    required this.nameAnalyzer,
  });

  final String sourceId;
  final Map<String, List<CloudFileEntry>> directoryEntries;
  final int minSizeBytes;
  final MediaNameAnalyzer nameAnalyzer;
  // 每次扫描只分析实际访问的目录。目录内共享候选集号证据，不跨来源缓存。
  final _directoryAnalysis = <String, Map<String, MediaDirectoryEntry>>{};
  late final _directoryAnalyzer =
      MediaDirectoryAnalyzer(nameAnalyzer: nameAnalyzer);

  MediaDirectoryEntry _entry(CloudFileEntry file) {
    final folder = p.posix.dirname(_pathOf(file));
    final entries = _directoryAnalysis.putIfAbsent(
        folder,
        () => _directoryAnalyzer.analyze([
              for (final entry
                  in directoryEntries[folder] ?? const <CloudFileEntry>[])
                if (!entry.isDirectory && _isRecognizedVideo(entry))
                  entry.remotePath,
            ]));
    return entries.putIfAbsent(file.remotePath,
        () => _directoryAnalyzer.analyze([file.remotePath])[file.remotePath]!);
  }

  final List<CloudWorkIdentity> _works = <CloudWorkIdentity>[];
  final List<CloudFileEntry> _ignored = <CloudFileEntry>[];
  final List<CloudMediaTreeConflict> _conflicts = <CloudMediaTreeConflict>[];
  final Set<String> _visitedDirectories = <String>{};
  final Set<String> _resolvedWorkRoots = <String>{};
  final Set<String> _ignoredKeys = <String>{};

  static final RegExp _leadingEpisodePattern = RegExp(
    r'^(\d{1,3})[\s._-]+\S',
    unicode: true,
  );
  static final _standaloneFeature = RegExp(
    r'剧场版|劇場版|电影|電影|演唱[会會]|音乐会|音樂會|ライブツアー|コンサート|'
    r'\b(?:movies?|theatrical|concert|live[ ._-]*tour)\b',
    caseSensitive: false,
  );

  void discoverConfiguredRoot(String directoryPath) {
    if (_hasIndependentSeasonFolders(directoryPath)) {
      discover(directoryPath);
      return;
    }
    final directoryName = p.posix.basename(directoryPath);
    final directoryAnalysis = nameAnalyzer.analyze(
      directoryName,
      isDirectory: true,
    );
    final excludesConfiguredRootTitle =
        directoryAnalysis.role == MediaNodeRole.advertisement;
    final specialRoot = _specialDirectory(directoryName);
    final isStructuralRoot = specialRoot ||
        nameAnalyzer.isTransparentDirectoryName(directoryName) ||
        directoryAnalysis.role == MediaNodeRole.season;
    final containsOnlyEpisodeVideos = _containsOnlyEpisodeVideos(
      directoryPath,
    );
    final containsOnlyStructuralDirectories =
        _containsOnlyStructuralDirectories(directoryPath);
    if ((isStructuralRoot ||
            containsOnlyEpisodeVideos ||
            containsOnlyStructuralDirectories) &&
        _containsRecognizedVideo(directoryPath, <String>{})) {
      final workName = !isStructuralRoot
          ? directoryName.trim()
          : specialRoot
              ? _nearestWorkName(directoryPath)
              : directoryAnalysis.titleCandidates.firstOrNull ??
                  _nearestWorkName(directoryPath);
      if (workName != null && workName.isNotEmpty) {
        _resolveDirectoryWork(
          CloudFileEntry(
            id: '',
            remotePath: directoryPath,
            name: workName,
            size: 0,
            modifiedAt: null,
            isDirectory: true,
          ),
          configuredSeasonNumber:
              specialRoot ? 0 : directoryAnalysis.seasonNumber,
          configuredReleaseTags: directoryAnalysis.releaseTags,
          configuredYear: directoryAnalysis.year,
          configuredDirectoryName: directoryName,
          includeRootTitleCandidates: !excludesConfiguredRootTitle,
        );
        return;
      }
    }
    discover(directoryPath);
  }

  bool _containsOnlyEpisodeVideos(String directoryPath) {
    final videos = (directoryEntries[directoryPath] ?? const <CloudFileEntry>[])
        .where((entry) => !entry.isDirectory && _isRecognizedVideo(entry))
        .toList(growable: false);
    if (videos.isEmpty || !videos.every(_hasEpisodeEvidence)) return false;
    final series = videos
        .map((entry) => _entry(entry).identity)
        .where((name) => name.isNotEmpty)
        .toSet();
    return series.length <= 1;
  }

  // “剧集/甲剧 第一季”和“剧集/乙剧 第一季”各自属于独立作品。
  // 纯季号目录仍继承父作品，不能按不同语言的分集文件名拆开。
  bool _hasIndependentSeasonFolders(String directoryPath) {
    final generic = CloudMediaPathParser.isGenericDirectory(
      p.posix.basename(directoryPath),
    );
    final names = <String>{};
    for (final entry
        in directoryEntries[directoryPath] ?? const <CloudFileEntry>[]) {
      if (!entry.isDirectory ||
          !MediaNameAnalyzer.directorySeasonPattern.hasMatch(entry.name)) {
        continue;
      }
      final child = nameAnalyzer.analyze(entry.name, isDirectory: true);
      if (child.role != MediaNodeRole.season || child.titleCandidates.isEmpty) {
        continue;
      }
      names.add(
          MediaDirectoryAnalyzer.normalizeTitle(child.titleCandidates.first));
      if (generic || names.length > 1) return true;
    }
    return false;
  }

  bool _containsOnlyStructuralDirectories(String directoryPath) {
    final entries = directoryEntries[directoryPath] ?? const <CloudFileEntry>[];
    if (entries.any(
      (entry) => !entry.isDirectory && _isRecognizedVideo(entry),
    )) {
      return false;
    }
    final contentDirectories = entries
        .where(
          (entry) =>
              entry.isDirectory &&
              _containsRecognizedVideo(_pathOf(entry), <String>{}),
        )
        .toList(growable: false);
    return contentDirectories.isNotEmpty &&
        contentDirectories.every((entry) {
          final analysis = nameAnalyzer.analyze(
            entry.name,
            isDirectory: true,
          );
          if (_specialDirectory(entry.name) ||
              _isChapterDirectory(directoryPath, entry.name)) {
            return true;
          }
          final isStructuralDirectory = analysis.role == MediaNodeRole.season ||
              nameAnalyzer.isTransparentDirectoryName(entry.name);
          return isStructuralDirectory &&
              _containsOnlyEpisodeVideosRecursively(
                _pathOf(entry),
                <String>{},
              );
        });
  }

  bool _containsOnlyEpisodeVideosRecursively(
    String directoryPath,
    Set<String> visited,
  ) {
    if (!visited.add(directoryPath)) return false;
    var foundVideo = false;
    final entries = directoryEntries[directoryPath] ?? const <CloudFileEntry>[];
    for (final entry in entries) {
      if (entry.isDirectory) {
        final childPath = _pathOf(entry);
        if (!_containsRecognizedVideo(childPath, <String>{})) continue;
        if (!_containsOnlyEpisodeVideosRecursively(
          childPath,
          visited,
        )) {
          return false;
        }
        foundVideo = true;
        continue;
      }
      if (!_isRecognizedVideo(entry)) continue;
      foundVideo = true;
      if (!_hasEpisodeEvidence(entry)) return false;
    }
    return foundVideo;
  }

  void discover(String directoryPath) {
    if (!_visitedDirectories.add(directoryPath)) return;
    final entries = directoryEntries[directoryPath] ?? const <CloudFileEntry>[];
    final directVideos = <CloudFileEntry>[];
    for (final entry in entries) {
      final analysis = nameAnalyzer.analyze(
        entry.name,
        isDirectory: entry.isDirectory,
      );
      if (_shouldIgnoreAdvertisement(entry, analysis)) {
        _ignoreTree(entry);
        continue;
      }
      if (entry.isDirectory) {
        final path = _pathOf(entry);
        if (_isWorkRoot(path)) {
          _resolveDirectoryWork(
            entry,
            includeRootTitleCandidates:
                analysis.role != MediaNodeRole.advertisement,
          );
        } else {
          discover(path);
        }
        continue;
      }
      if (_isRecognizedVideo(entry)) {
        directVideos.add(entry);
      } else {
        _ignore(entry);
      }
    }
    _resolveNumberedSeries(directVideos);
    final promotedPaths = _resolveFlatEpisodeWorks(
      directoryPath,
      directVideos,
    );
    for (final video in directVideos) {
      if (!promotedPaths.contains(_pathOf(video))) {
        _resolveStandaloneFile(video);
      }
    }
  }

  /// 只有没有明确季号且采用连续编号的作品才进入总集号映射。
  /// 同一作品的方括号、短横线和带规格尾号共享一个键，不按文件顺序补号。
  void _resolveNumberedSeries(List<CloudFileEntry> videos, {String? workRoot}) {
    final batches = <(String, String), List<CloudFileEntry>>{};
    for (final file in videos) {
      final entry = _entry(file);
      if (!entry.isEpisode) continue;
      var folder = p.posix.dirname(_pathOf(file));
      // 只合并同一作品下已确认的画质版本。弱尾号仍需在原目录内独立取得佐证。
      while (workRoot != null &&
          p.posix.isWithin(workRoot, folder) &&
          nameAnalyzer.isTransparentDirectoryName(p.posix.basename(folder))) {
        folder = p.posix.dirname(folder);
      }
      (batches[(folder, entry.identity)] ??= []).add(file);
    }
    final promoted = <String>{};
    for (final batch in batches.entries) {
      final files = batch.value;
      if (!files.any((f) => _entry(f).isAbsoluteNumber) ||
          files.any((f) => _entry(f).seasonNumber != null)) {
        continue;
      }
      final folder = batch.key.$1;
      final firstEntry = _entry(files.first);
      final normalized =
          MediaDirectoryAnalyzer.normalizeTitle(firstEntry.title);
      final name = firstEntry.year == null
          ? normalized
          : '$normalized|${firstEntry.year}';
      final parts = <int, List<_FlatEpisodeCandidate>>{};
      for (final file in files) {
        final entry = _entry(file);
        final parsed =
            NumberedEpisodeName(entry.title, entry.episodeNumber!, true);
        final offset = parsed.seriesOffset;
        final titles = !parsed.isNarutoCollection
            ? [entry.title, ...entry.aliases]
            : offset == 0
                ? ['火影忍者', 'Naruto']
                : ['火影忍者疾风传', 'Naruto Shippuden'];
        (parts[offset] ??= []).add(_FlatEpisodeCandidate(
          entry: file,
          seriesName: titles.first,
          titleCandidates: titles,
          seasonNumber: null,
          episodeNumber: parsed.seriesEpisode,
          releaseTags: entry.releaseTags,
        ));
        promoted.add(_pathOf(file));
      }
      for (final part in parts.entries) {
        final candidates = part.value;
        final first = candidates.first;
        final digest = sha256.convert(
            utf8.encode(jsonEncode([sourceId, folder, name, part.key])));
        final id = 'numbered-${digest.toString().substring(0, 24)}';
        final key = '$sourceId|work|$id';
        _works.add(CloudWorkIdentity(
          sourceId: sourceId,
          workKey: key,
          root: CloudFileEntry(
              id: id,
              remotePath: folder,
              name: first.seriesName,
              size: 0,
              modifiedAt: null,
              isDirectory: true),
          remoteName: first.seriesName,
          displayTitle: first.seriesName,
          titleCandidates: candidates
              .expand((item) => item.titleCandidates)
              .toSet()
              .toList(),
          seasons: [
            _flatSeason(
                workKey: key,
                displayTitle: first.seriesName,
                seasonNumber: null,
                candidates: candidates)
          ],
        ));
      }
    }
    _resolvedWorkRoots.addAll(promoted);
    videos.removeWhere((file) => promoted.contains(_pathOf(file)));
  }

  _FlatEpisodeCandidate? _episodeCandidate(CloudFileEntry file) {
    final entry = _entry(file);
    if (entry.contentHint == MediaContentHint.extra ||
        entry.contentHint == MediaContentHint.movie ||
        !entry.isSpecial && !entry.isEpisode) {
      return null;
    }
    final title = entry.title.isNotEmpty ? entry.title : _specialTitle(file);
    if (title.isEmpty) return null;
    return _FlatEpisodeCandidate(
      entry: file,
      seriesName: title,
      titleCandidates: [title, if (!entry.isSpecial) ...entry.aliases],
      seasonNumber: entry.seasonNumber,
      episodeNumber: entry.isSpecial
          ? _explicitSpecialNumber(file.name)
          : entry.episodeNumber,
      releaseTags: entry.releaseTags,
    );
  }

  bool _hasEpisodeEvidence(CloudFileEntry file) {
    final entry = _entry(file);
    return entry.isEpisode ||
        entry.isSpecial && entry.contentHint != MediaContentHint.extra;
  }

  // 只有文件明确给出多部作品时才拆分。纯编号章节仍交给上级作品和季度目录。
  Set<String> _splitMixedEpisodes(
      String directory, List<CloudFileEntry> videos) {
    final identities = <String>{
      for (final file in videos)
        if (_entry(file).isEpisode &&
            _entry(file).analysis.titleCandidates.isNotEmpty)
          _entry(file).identity,
    };
    if (identities.length < 2) return const {};
    return _resolveFlatEpisodeWorks(directory, videos);
  }

  Set<String> _resolveFlatEpisodeWorks(
    String directoryPath,
    List<CloudFileEntry> videos,
  ) {
    final groups = <String, List<_FlatEpisodeCandidate>>{};
    for (final video in videos) {
      final candidate = _episodeCandidate(video);
      if (candidate == null) continue;
      final normalized =
          MediaDirectoryAnalyzer.normalizeTitle(candidate.seriesName);
      if (normalized.isEmpty) continue;
      final year = _entry(video).year;
      final identity = year == null ? normalized : '$normalized|$year';
      groups.putIfAbsent(identity, () => <_FlatEpisodeCandidate>[]).add(
            candidate,
          );
    }
    final promoted = <String>{};
    for (final groupEntry in groups.entries) {
      final candidates = groupEntry.value;
      final digest = sha256
          .convert(
            utf8.encode('$sourceId|$directoryPath|${groupEntry.key}'),
          )
          .toString();
      final rootId = 'flat-${digest.substring(0, 24)}';
      final workKey = '$sourceId|work|$rootId';
      final titleCandidates = <String>[];
      for (final candidate in candidates) {
        for (final title in candidate.titleCandidates) {
          _addUnique(titleCandidates, title);
        }
      }
      final displayTitle = titleCandidates.first;
      final seasons = <int?, List<_FlatEpisodeCandidate>>{};
      for (final candidate in candidates) {
        seasons
            .putIfAbsent(
              candidate.seasonNumber,
              () => <_FlatEpisodeCandidate>[],
            )
            .add(candidate);
        final path = _pathOf(candidate.entry);
        promoted.add(path);
        _resolvedWorkRoots.add(path);
      }
      final seasonNumbers = seasons.keys.toList(growable: false)
        ..sort(_compareNumbers);
      _works.add(
        CloudWorkIdentity(
          sourceId: sourceId,
          workKey: workKey,
          root: CloudFileEntry(
            id: rootId,
            remotePath: directoryPath,
            name: displayTitle,
            size: 0,
            modifiedAt: null,
            isDirectory: true,
          ),
          remoteName: displayTitle,
          displayTitle: displayTitle,
          titleCandidates: List<String>.unmodifiable(titleCandidates),
          seasons: <CloudSeasonIdentity>[
            for (final seasonNumber in seasonNumbers)
              _flatSeason(
                workKey: workKey,
                displayTitle: displayTitle,
                seasonNumber: seasonNumber,
                candidates: seasons[seasonNumber]!,
              ),
          ],
        ),
      );
    }
    return promoted;
  }

  CloudSeasonIdentity _flatSeason({
    required String workKey,
    required String displayTitle,
    required int? seasonNumber,
    required List<_FlatEpisodeCandidate> candidates,
  }) {
    candidates.sort((first, second) {
      final episode =
          _compareNumbers(first.episodeNumber, second.episodeNumber);
      return episode != 0
          ? episode
          : first.entry.remotePath.compareTo(second.entry.remotePath);
    });
    return CloudSeasonIdentity(
      workKey: workKey,
      seasonNumber: seasonNumber,
      displayName: _seasonDisplayName(displayTitle, seasonNumber),
      remoteDirectories: const <CloudFileEntry>[],
      year: _entry(candidates.first.entry).year,
      episodes: <CloudEpisodeIdentity>[
        for (final candidate in candidates)
          CloudEpisodeIdentity(
            entry: candidate.entry,
            remoteName: candidate.entry.name,
            displayName: _episodeDisplayName(
              displayTitle,
              seasonNumber,
              candidate.episodeNumber,
              candidate.entry.name,
            ),
            seasonNumber: seasonNumber,
            episodeNumber: candidate.episodeNumber,
            releaseTags: candidate.releaseTags,
          ),
      ],
    );
  }

  CloudMediaTree build() {
    _works.sort((first, second) {
      final path = first.root.remotePath.compareTo(second.root.remotePath);
      return path != 0 ? path : first.workKey.compareTo(second.workKey);
    });
    return CloudMediaTree(
      sourceId: sourceId,
      works: List<CloudWorkIdentity>.unmodifiable(_works),
      ignored: List<CloudFileEntry>.unmodifiable(_ignored),
      conflicts: List<CloudMediaTreeConflict>.unmodifiable(_conflicts),
    );
  }

  bool _isWorkRoot(String directoryPath) {
    if (_hasIndependentSeasonFolders(directoryPath)) return false;
    final entries = directoryEntries[directoryPath] ?? const <CloudFileEntry>[];
    for (final entry in entries) {
      final analysis = nameAnalyzer.analyze(
        entry.name,
        isDirectory: entry.isDirectory,
      );
      if (_shouldIgnoreAdvertisement(entry, analysis)) continue;
      if (!entry.isDirectory && _isRecognizedVideo(entry)) return true;
      if (entry.isDirectory &&
          ((analysis.role == MediaNodeRole.season &&
                  analysis.seasonNumber != null) ||
              _specialDirectory(entry.name) ||
              _isChapterDirectory(directoryPath, entry.name)) &&
          _containsRecognizedVideo(_pathOf(entry), <String>{})) {
        return true;
      }
      if (entry.isDirectory &&
          nameAnalyzer.isTransparentDirectoryName(entry.name) &&
          _containsRecognizedVideo(_pathOf(entry), <String>{})) {
        return true;
      }
    }
    return false;
  }

  bool _containsRecognizedVideo(String directoryPath, Set<String> visited) {
    if (!visited.add(directoryPath)) return false;
    final entries = directoryEntries[directoryPath] ?? const <CloudFileEntry>[];
    for (final entry in entries) {
      final analysis = nameAnalyzer.analyze(
        entry.name,
        isDirectory: entry.isDirectory,
      );
      if (analysis.role == MediaNodeRole.advertisement && !entry.isDirectory) {
        continue;
      }
      if (!entry.isDirectory && _isRecognizedVideo(entry)) return true;
      if (entry.isDirectory &&
          _containsRecognizedVideo(_pathOf(entry), visited)) {
        return true;
      }
    }
    return false;
  }

  void _resolveDirectoryWork(
    CloudFileEntry root, {
    int? configuredSeasonNumber,
    MediaReleaseTags configuredReleaseTags = const MediaReleaseTags(),
    int? configuredYear,
    String? configuredDirectoryName,
    bool includeRootTitleCandidates = true,
  }) {
    final rootPath = _pathOf(root);
    if (!_resolvedWorkRoots.add(rootPath)) return;
    final rootAnalysis = nameAnalyzer.analyze(root.name, isDirectory: true);
    final workKey = workKeyFor(sourceId, root);
    final builders = <int?, _SeasonBuilder>{};
    final standaloneVideos = <CloudFileEntry>[];
    final standaloneReleaseTags = <String, MediaReleaseTags>{};
    final transparentDirectories = <CloudFileEntry>[];
    final aliases = <String>[];
    final entries = directoryEntries[rootPath] ?? const <CloudFileEntry>[];
    if (configuredSeasonNumber == null &&
        rootAnalysis.role == MediaNodeRole.season) {
      configuredSeasonNumber = rootAnalysis.seasonNumber;
      configuredYear = rootAnalysis.year;
      configuredReleaseTags = rootAnalysis.releaseTags;
    }
    if (configuredSeasonNumber != null) {
      final builder = builders.putIfAbsent(
        configuredSeasonNumber,
        _SeasonBuilder.new,
      );
      builder
        ..directories.add(
          CloudFileEntry(
            id: root.id,
            remotePath: root.remotePath,
            name: configuredDirectoryName ?? root.name,
            size: 0,
            modifiedAt: null,
            isDirectory: true,
          ),
        )
        ..year = configuredYear;
      _collectSeasonEpisodes(
        directoryPath: rootPath,
        folderSeasonNumber: configuredSeasonNumber,
        inheritedReleaseTags: configuredReleaseTags,
        episodes: builder.episodes,
        builders: builders,
        aliases: aliases,
        visited: <String>{},
      );
    } else {
      for (final entry in entries) {
        final analysis = nameAnalyzer.analyze(
          entry.name,
          isDirectory: entry.isDirectory,
        );
        if (_shouldIgnoreAdvertisement(entry, analysis)) {
          _ignoreTree(entry);
          continue;
        }
        if (entry.isDirectory &&
            ((analysis.role == MediaNodeRole.season &&
                    analysis.seasonNumber != null) ||
                _specialDirectory(entry.name))) {
          final seasonNumber =
              _specialDirectory(entry.name) ? 0 : analysis.seasonNumber!;
          final builder = builders.putIfAbsent(
            seasonNumber,
            _SeasonBuilder.new,
          );
          builder.directories.add(entry);
          builder.year ??= analysis.year;
          _collectSeasonEpisodes(
            directoryPath: _pathOf(entry),
            folderSeasonNumber: seasonNumber,
            inheritedReleaseTags:
                analysis.releaseTags.inherit(rootAnalysis.releaseTags),
            episodes: builder.episodes,
            builders: builders,
            aliases: aliases,
            visited: <String>{},
          );
        } else if (!entry.isDirectory && _isRecognizedVideo(entry)) {
          standaloneVideos.add(entry);
          standaloneReleaseTags[_pathOf(entry)] = _entry(entry).releaseTags;
        } else if (entry.isDirectory) {
          if (nameAnalyzer.isTransparentDirectoryName(entry.name)) {
            transparentDirectories.add(entry);
          }
          _collectStandaloneVideos(
            directoryPath: _pathOf(entry),
            videos: standaloneVideos,
            inheritedReleaseTags:
                analysis.releaseTags.inherit(rootAnalysis.releaseTags),
            releaseTagsByEntry: standaloneReleaseTags,
            visited: <String>{},
          );
        } else {
          _ignore(entry);
        }
      }
      if (rootAnalysis.seasonNumber == null) {
        _resolveNumberedSeries(standaloneVideos, workRoot: rootPath);
      }
      final split = _splitMixedEpisodes(rootPath, standaloneVideos);
      standaloneVideos.removeWhere((file) => split.contains(_pathOf(file)));
      _promoteImplicitEpisodes(
        root: root,
        builders: builders,
        standaloneVideos: standaloneVideos,
        releaseTagsByEntry: standaloneReleaseTags,
        transparentDirectories: transparentDirectories,
        aliases: aliases,
        defaultSeasonNumber: rootAnalysis.seasonNumber,
      );
    }

    // 季度目录里也会放无集号的独立电影、演出，不能沿用整季的作品键。
    for (final builder in builders.values) {
      builder.episodes.removeWhere((episode) {
        final video = episode.entry;
        final hint = _entry(video).contentHint;
        if (hint != MediaContentHint.extra &&
            hint != MediaContentHint.movie &&
            (episode.episodeNumber != null ||
                !_standaloneFeature.hasMatch(video.name))) {
          return false;
        }
        standaloneVideos.add(video);
        standaloneReleaseTags[_pathOf(video)] = episode.releaseTags;
        return true;
      });
    }
    builders.removeWhere((_, builder) => builder.episodes.isEmpty);
    final seasonNumbers = builders.keys.toList(growable: false)
      ..sort(_compareNumbers);
    final titleCandidates = _workTitleCandidates(
      root,
      rootAnalysis,
      seasonNumbers.nonNulls.toList(growable: false),
      aliases,
      includeRootTitleCandidates: includeRootTitleCandidates,
    );
    final displayTitle = titleCandidates.first;
    final seasons = <CloudSeasonIdentity>[];
    for (final seasonNumber in seasonNumbers) {
      final builder = builders[seasonNumber]!;
      builder.directories.sort(
        (first, second) => first.remotePath.compareTo(second.remotePath),
      );
      builder.episodes.sort((first, second) {
        final number =
            _compareNumbers(first.episodeNumber, second.episodeNumber);
        return number != 0
            ? number
            : first.entry.remotePath.compareTo(second.entry.remotePath);
      });
      seasons.add(
        CloudSeasonIdentity(
          workKey: workKey,
          seasonNumber: seasonNumber,
          displayName: _seasonDisplayName(displayTitle, seasonNumber),
          remoteDirectories:
              List<CloudFileEntry>.unmodifiable(builder.directories),
          episodes: List<CloudEpisodeIdentity>.unmodifiable(
            builder.episodes.map(
              (episode) => CloudEpisodeIdentity(
                entry: episode.entry,
                remoteName: episode.entry.name,
                displayName: _episodeDisplayName(
                  displayTitle,
                  seasonNumber,
                  episode.episodeNumber,
                  episode.entry.name,
                ),
                seasonNumber: seasonNumber,
                episodeNumber: episode.episodeNumber,
                releaseTags: episode.releaseTags,
              ),
            ),
          ),
          year: builder.year,
        ),
      );
    }
    if (seasons.isNotEmpty) {
      _works.add(
        CloudWorkIdentity(
          sourceId: sourceId,
          workKey: workKey,
          root: root,
          remoteName: root.name,
          displayTitle: displayTitle,
          titleCandidates: List<String>.unmodifiable(titleCandidates),
          seasons: List<CloudSeasonIdentity>.unmodifiable(seasons),
        ),
      );
    }
    _addStandaloneMovieWorks(
      root: root,
      videos: standaloneVideos,
      releaseTagsByEntry: standaloneReleaseTags,
    );
  }

  void _addStandaloneMovieWorks({
    required CloudFileEntry root,
    required List<CloudFileEntry> videos,
    required Map<String, MediaReleaseTags> releaseTagsByEntry,
  }) {
    final groups = <String, _MovieBuilder>{};
    for (final video in videos) {
      final analysis = _entry(video).analysis;
      final titles = nameAnalyzer.standaloneTitles(analysis);
      final candidates = titles.isEmpty
          ? <String>[p.basenameWithoutExtension(video.name).trim()]
          : titles;
      final displayTitle = candidates.first;
      final identityKey = _movieIdentityKey(analysis, video, displayTitle);
      final builder = groups.putIfAbsent(
        identityKey,
        () => _MovieBuilder(
          identityKey: identityKey,
          displayTitle: displayTitle,
        ),
      );
      builder.videos.add(video);
      for (final candidate in candidates) {
        _addUnique(builder.titleCandidates, candidate);
      }
      builder.releaseTags[_pathOf(video)] =
          releaseTagsByEntry[_pathOf(video)] ?? analysis.releaseTags;
    }
    for (final builder in groups.values) {
      builder.videos.sort(
        (first, second) => first.remotePath.compareTo(second.remotePath),
      );
      _works.add(
        CloudWorkIdentity(
          sourceId: sourceId,
          workKey: movieWorkKeyFor(sourceId, root, builder.identityKey),
          root: root,
          remoteName: root.name,
          displayTitle: builder.displayTitle,
          titleCandidates: List<String>.unmodifiable(builder.titleCandidates),
          seasons: const <CloudSeasonIdentity>[],
          standaloneVideos: List<CloudFileEntry>.unmodifiable(builder.videos),
          standaloneReleaseTags: builder.releaseTags,
        ),
      );
    }
  }

  String _movieIdentityKey(
    MediaNameAnalysis analysis,
    CloudFileEntry entry,
    String displayTitle,
  ) {
    final normalizedTitle = displayTitle.trim().toLowerCase();
    if (normalizedTitle.isEmpty) return 'remote:${_pathOf(entry)}';
    return '$normalizedTitle|${analysis.year ?? 0}';
  }

  void _collectStandaloneVideos({
    required String directoryPath,
    required List<CloudFileEntry> videos,
    required MediaReleaseTags inheritedReleaseTags,
    required Map<String, MediaReleaseTags> releaseTagsByEntry,
    required Set<String> visited,
  }) {
    if (!visited.add(directoryPath)) return;
    final entries = directoryEntries[directoryPath] ?? const <CloudFileEntry>[];
    for (final entry in entries) {
      final analysis = nameAnalyzer.analyze(
        entry.name,
        isDirectory: entry.isDirectory,
      );
      if (_shouldIgnoreAdvertisement(entry, analysis)) {
        _ignoreTree(entry);
      } else if (entry.isDirectory) {
        _collectStandaloneVideos(
          directoryPath: _pathOf(entry),
          videos: videos,
          inheritedReleaseTags: _mergeReleaseTags(
            analysis.releaseTags,
            inheritedReleaseTags,
          ),
          releaseTagsByEntry: releaseTagsByEntry,
          visited: visited,
        );
      } else if (_isRecognizedVideo(entry)) {
        videos.add(entry);
        releaseTagsByEntry[_pathOf(entry)] = _mergeReleaseTags(
          analysis.releaseTags,
          inheritedReleaseTags,
        );
      } else {
        _ignore(entry);
      }
    }
  }

  void _promoteImplicitEpisodes({
    required CloudFileEntry root,
    required Map<int?, _SeasonBuilder> builders,
    required List<CloudFileEntry> standaloneVideos,
    required Map<String, MediaReleaseTags> releaseTagsByEntry,
    required List<CloudFileEntry> transparentDirectories,
    required List<String> aliases,
    int? defaultSeasonNumber,
  }) {
    standaloneVideos.removeWhere((video) {
      final entry = _entry(video);
      if (!entry.isSpecial || entry.contentHint == MediaContentHint.extra) {
        return false;
      }
      final builder = builders.putIfAbsent(0, _SeasonBuilder.new);
      builder.episodes.add(_ParsedEpisode(
        entry: video,
        episodeNumber: _explicitSpecialNumber(video.name),
        releaseTags:
            releaseTagsByEntry[_pathOf(video)] ?? const MediaReleaseTags(),
      ));
      return true;
    });
    if (standaloneVideos.isEmpty) return;
    final parsed = <({
      CloudFileEntry entry,
      int? seasonNumber,
      int episodeNumber,
      MediaReleaseTags releaseTags,
    })>[];
    for (final video in standaloneVideos) {
      final entry = _entry(video);
      if (!entry.isEpisode) continue;
      for (final title in entry.analysis.titleCandidates) {
        _addUnique(aliases, title);
      }
      parsed.add((
        entry: video,
        seasonNumber: entry.seasonNumber ?? defaultSeasonNumber,
        episodeNumber: entry.episodeNumber!,
        releaseTags: releaseTagsByEntry[_pathOf(video)] ?? entry.releaseTags,
      ));
    }
    if (parsed.isEmpty && builders.isEmpty) return;
    final episodePaths = parsed.map((item) => _pathOf(item.entry)).toSet();
    standaloneVideos.removeWhere(
      (video) => episodePaths.contains(_pathOf(video)),
    );
    final seasonNumbers = parsed.map((item) => item.seasonNumber).toSet();
    for (final item in parsed) {
      final builder = builders.putIfAbsent(
        item.seasonNumber,
        _SeasonBuilder.new,
      );
      builder.episodes.add(
        _ParsedEpisode(
          entry: item.entry,
          episodeNumber: item.episodeNumber,
          releaseTags: item.releaseTags,
        ),
      );
    }
    if (seasonNumbers.length == 1) {
      builders[seasonNumbers.single]!.directories.addAll(
            transparentDirectories,
          );
    }
    if (builders.isEmpty) return;
    final title = nameAnalyzer.cleanReleaseTokens(root.name).toLowerCase();
    final directoryNames = {
      for (final item in parsed)
        p.posix.basename(p.posix.dirname(item.entry.remotePath)).toLowerCase(),
    };
    // 正剧目录中的同名无编号附篇保留为待匹配文件，只有 TMDB 单集标题能确认身份。
    standaloneVideos.removeWhere((video) {
      final stem = p.posix.basenameWithoutExtension(video.name).toLowerCase();
      final words =
          stem.split(RegExp(r'[^a-z0-9]+')).where((word) => word.isNotEmpty);
      final prefix = words.take(2).join(' ');
      final related = title.length >= 2 && stem.contains(title) ||
          prefix.length >= 6 &&
              directoryNames.any((name) => name
                  .replaceAll(RegExp(r'[^a-z0-9]+'), ' ')
                  .trim()
                  .startsWith('$prefix '));
      if (!related ||
          _entry(video).contentHint != MediaContentHint.unknown ||
          _entry(video).isCandidate ||
          _standaloneFeature.hasMatch(stem) ||
          RegExp(r'最终话|最終話|剪辑|director.?s cut', caseSensitive: false)
              .hasMatch(stem)) {
        return false;
      }
      builders
          .putIfAbsent(null, _SeasonBuilder.new)
          .episodes
          .add(_ParsedEpisode(
            entry: video,
            episodeNumber: null,
            releaseTags:
                releaseTagsByEntry[_pathOf(video)] ?? const MediaReleaseTags(),
          ));
      return true;
    });
  }

  void _collectSeasonEpisodes({
    required String directoryPath,
    required int folderSeasonNumber,
    required MediaReleaseTags inheritedReleaseTags,
    required List<_ParsedEpisode> episodes,
    required Map<int?, _SeasonBuilder> builders,
    required List<String> aliases,
    required Set<String> visited,
  }) {
    if (!visited.add(directoryPath)) return;
    final entries = directoryEntries[directoryPath] ?? const <CloudFileEntry>[];
    final split = _splitMixedEpisodes(directoryPath, [
      for (final file in entries)
        if (!file.isDirectory && _isRecognizedVideo(file)) file,
    ]);
    for (final entry in entries) {
      if (split.contains(_pathOf(entry))) continue;
      final analysis = nameAnalyzer.analyze(
        entry.name,
        isDirectory: entry.isDirectory,
      );
      if (_shouldIgnoreAdvertisement(entry, analysis)) {
        _ignoreTree(entry);
        continue;
      }
      if (entry.isDirectory) {
        _collectSeasonEpisodes(
          directoryPath: _pathOf(entry),
          folderSeasonNumber: folderSeasonNumber,
          inheritedReleaseTags: _mergeReleaseTags(
            analysis.releaseTags,
            inheritedReleaseTags,
          ),
          episodes: episodes,
          builders: builders,
          aliases: aliases,
          visited: visited,
        );
        continue;
      }
      if (!_isRecognizedVideo(entry)) {
        _ignore(entry);
        continue;
      }
      final parsed = _entry(entry);
      final detectedSeason = analysis.seasonNumber;
      final special = folderSeasonNumber == 0 || parsed.isSpecial;
      if (special) {
        builders.putIfAbsent(0, _SeasonBuilder.new).episodes.add(
              _ParsedEpisode(
                entry: entry,
                episodeNumber: _explicitSpecialNumber(entry.name),
                releaseTags: _mergeReleaseTags(
                    analysis.releaseTags, inheritedReleaseTags),
              ),
            );
        continue;
      }
      if (detectedSeason != null && detectedSeason != folderSeasonNumber) {
        _conflicts.add(
          CloudMediaTreeConflict(
            entry: entry,
            folderSeasonNumber: folderSeasonNumber,
            detectedSeasonNumber: detectedSeason,
          ),
        );
        continue;
      }
      final episodeNumber = parsed.isEpisode ? parsed.episodeNumber : null;
      final leadingEpisodeNumber =
          episodeNumber == null ? _leadingEpisodeNumber(entry.name) : null;
      final resolvedEpisodeNumber = episodeNumber ?? leadingEpisodeNumber;
      if (resolvedEpisodeNumber == null || resolvedEpisodeNumber <= 0) {
        episodes.add(_ParsedEpisode(
          entry: entry,
          episodeNumber: null,
          releaseTags:
              _mergeReleaseTags(analysis.releaseTags, inheritedReleaseTags),
        ));
        continue;
      }
      if (leadingEpisodeNumber == null) {
        for (final candidate in analysis.titleCandidates) {
          _addUnique(aliases, candidate);
        }
      }
      episodes.add(
        _ParsedEpisode(
          entry: entry,
          episodeNumber: resolvedEpisodeNumber,
          releaseTags: _mergeReleaseTags(
            analysis.releaseTags,
            inheritedReleaseTags,
          ),
        ),
      );
    }
  }

  int? _leadingEpisodeNumber(String fileName) {
    final baseName = p.basenameWithoutExtension(fileName).trim();
    final match = _leadingEpisodePattern.firstMatch(baseName);
    return match == null ? null : int.tryParse(match.group(1)!);
  }

  void _resolveStandaloneFile(CloudFileEntry entry) {
    final path = _pathOf(entry);
    if (!_resolvedWorkRoots.add(path)) return;
    final analysis = _entry(entry).analysis;
    final titles = nameAnalyzer.standaloneTitles(analysis);
    final candidates = titles.isEmpty
        ? <String>[p.basenameWithoutExtension(entry.name).trim()]
        : titles;
    _works.add(
      CloudWorkIdentity(
        sourceId: sourceId,
        workKey: movieWorkKeyFor(
          sourceId,
          entry,
          _movieIdentityKey(analysis, entry, candidates.first),
        ),
        root: entry,
        remoteName: entry.name,
        displayTitle: candidates.first,
        titleCandidates: List<String>.unmodifiable(candidates),
        seasons: const <CloudSeasonIdentity>[],
        standaloneVideos: <CloudFileEntry>[entry],
        standaloneReleaseTags: <String, MediaReleaseTags>{
          _pathOf(entry): _entry(entry).releaseTags,
        },
      ),
    );
  }

  List<String> _workTitleCandidates(
    CloudFileEntry root,
    MediaNameAnalysis rootAnalysis,
    List<int> seasonNumbers,
    List<String> aliases, {
    required bool includeRootTitleCandidates,
  }) {
    final result = <String>[];
    for (final alias in aliases) {
      _addUnique(result, alias);
    }
    final sourceCandidates = includeRootTitleCandidates
        ? (rootAnalysis.titleCandidates.isEmpty
            ? <String>[root.name.trim()]
            : rootAnalysis.titleCandidates)
        : const <String>[];
    final highestSeason = seasonNumbers.isEmpty ? null : seasonNumbers.last;
    for (final candidate in sourceCandidates) {
      final normalized = _withoutCollectionSeasonSuffix(
        candidate,
        seasonNumbers,
        highestSeason,
      );
      _addUnique(result, normalized);
      _addUnique(result, candidate);
    }
    if (result.isEmpty) _addUnique(result, root.name.trim());
    return result;
  }

  bool _shouldIgnoreAdvertisement(
    CloudFileEntry entry,
    MediaNameAnalysis analysis,
  ) {
    if (analysis.role != MediaNodeRole.advertisement) return false;
    if (!entry.isDirectory) return true;
    return !_containsRecognizedVideo(_pathOf(entry), <String>{});
  }

  String _withoutCollectionSeasonSuffix(
    String candidate,
    List<int> seasonNumbers,
    int? highestSeason,
  ) {
    if (seasonNumbers.length < 2 || highestSeason == null) return candidate;
    final match = RegExp(r'^(.*\D)(\d{1,2})$').firstMatch(candidate.trim());
    if (match == null || int.tryParse(match.group(2)!) != highestSeason) {
      return candidate;
    }
    final title = match.group(1)!.trimRight();
    return title.isEmpty ? candidate : title;
  }

  String _episodeDisplayName(
    String title,
    int? seasonNumber,
    int? episodeNumber,
    String remoteName,
  ) {
    if (seasonNumber == null || episodeNumber == null) return remoteName;
    final season = seasonNumber.toString().padLeft(2, '0');
    final episode = episodeNumber.toString().padLeft(2, '0');
    return '$title S${season}E$episode${p.extension(remoteName)}';
  }

  static int _compareNumbers(int? first, int? second) =>
      (first ?? -1).compareTo(second ?? -1);

  static String _seasonDisplayName(String title, int? season) =>
      switch (season) {
        null => '$title 待确认',
        0 => '$title 特别篇',
        _ => '$title 第 $season 季',
      };

  static bool _specialDirectory(String name) => RegExp(
        r'^(?:s00|season[ ._-]*0{1,2}|第[0零〇]季|ova|oad|sp|specials?|特别篇|特別篇|番外篇?)$',
        caseSensitive: false,
      ).hasMatch(name.trim());

  static bool _isChapterDirectory(String parent, String name) {
    final title = p.posix.basename(parent).trim().toLowerCase();
    final child = name.trim().toLowerCase();
    if (title.length < 2 ||
        CloudMediaPathParser.isGenericDirectory(title) ||
        RegExp(r'剧场版|劇場版|电影|movie').hasMatch(child)) {
      return false;
    }
    return child.startsWith(title) && child.length > title.length ||
        RegExp(r'(?:篇|篇章|章)$').hasMatch(child);
  }

  static int? _explicitSpecialNumber(String name) {
    final parsed = const EpisodeNameParser().parse(name);
    return parsed?.seasonNumber == 0 ? parsed?.episodeNumber : null;
  }

  String _specialTitle(CloudFileEntry entry) {
    final stem = p.posix.basenameWithoutExtension(entry.name);
    final marker = RegExp(
      r'(?<![a-z0-9])(?:s00e|ova|oad|sp(?:ecials?)?)(?![a-z])|特别篇|特別篇|番外',
      caseSensitive: false,
    ).firstMatch(stem);
    final prefix = marker == null ? stem : stem.substring(0, marker.start);
    final title = nameAnalyzer
        .cleanReleaseTokens(prefix)
        .replaceAll(RegExp(r'[\s._\-\[【]+$'), '')
        .trim();
    if (title.isNotEmpty) return title;
    final directory = p.posix.dirname(entry.remotePath);
    return _nearestWorkName(directory) ?? p.posix.basename(directory);
  }

  MediaReleaseTags _mergeReleaseTags(
    MediaReleaseTags primary,
    MediaReleaseTags fallback,
  ) {
    return primary.inherit(fallback);
  }

  bool _isRecognizedVideo(CloudFileEntry entry) {
    return LocalVideoFileTypes.isRecognizedVideo(
      entry.remotePath,
      size: entry.size,
      minSizeBytes: minSizeBytes,
    );
  }

  void _ignoreTree(CloudFileEntry entry) {
    _ignore(entry);
    if (!entry.isDirectory) return;
    final entries =
        directoryEntries[_pathOf(entry)] ?? const <CloudFileEntry>[];
    for (final child in entries) {
      _ignoreTree(child);
    }
  }

  void _ignore(CloudFileEntry entry) {
    final key = entry.id.trim().isEmpty ? _pathOf(entry) : entry.id.trim();
    if (_ignoredKeys.add(key)) _ignored.add(entry);
  }

  String _pathOf(CloudFileEntry entry) =>
      CloudSeriesIdentityResolver.normalizeRemotePath(entry.remotePath);

  String? _nearestWorkName(String directoryPath) {
    var parent = p.posix.dirname(directoryPath);
    while (parent != '.' && parent != '/' && parent.isNotEmpty) {
      final candidate = p.posix.basename(parent).trim();
      final analysis = nameAnalyzer.analyze(candidate, isDirectory: true);
      if (candidate.isNotEmpty &&
          !nameAnalyzer.isTransparentDirectoryName(candidate) &&
          analysis.role != MediaNodeRole.season) {
        return candidate;
      }
      parent = p.posix.dirname(parent);
    }
    return null;
  }

  void _addUnique(List<String> values, String value) {
    final normalized = value.trim();
    if (normalized.isEmpty) return;
    if (!values
        .any((current) => current.toLowerCase() == normalized.toLowerCase())) {
      values.add(normalized);
    }
  }

  String workKeyFor(String sourceId, CloudFileEntry root) {
    final stableRoot = root.id.trim().isEmpty
        ? CloudSeriesIdentityResolver.normalizeRemotePath(root.remotePath)
        : root.id.trim();
    return '$sourceId|work|$stableRoot';
  }

  String movieWorkKeyFor(
    String sourceId,
    CloudFileEntry root,
    String identityKey,
  ) {
    final stableBoundary = '${root.id.trim()}|${_pathOf(root)}';
    final digest =
        sha256.convert(utf8.encode('$stableBoundary|$identityKey')).toString();
    return '$sourceId|movie|$digest';
  }
}

class _SeasonBuilder {
  _SeasonBuilder();

  final List<CloudFileEntry> directories = <CloudFileEntry>[];
  final List<_ParsedEpisode> episodes = <_ParsedEpisode>[];
  int? year;
}

class _MovieBuilder {
  _MovieBuilder({
    required this.identityKey,
    required this.displayTitle,
  });

  final String identityKey;
  final String displayTitle;
  final List<String> titleCandidates = <String>[];
  final List<CloudFileEntry> videos = <CloudFileEntry>[];
  final Map<String, MediaReleaseTags> releaseTags =
      <String, MediaReleaseTags>{};
}

class _ParsedEpisode {
  const _ParsedEpisode({
    required this.entry,
    required this.episodeNumber,
    required this.releaseTags,
  });

  final CloudFileEntry entry;
  final int? episodeNumber;
  final MediaReleaseTags releaseTags;
}

class _FlatEpisodeCandidate {
  const _FlatEpisodeCandidate({
    required this.entry,
    required this.seriesName,
    required this.titleCandidates,
    required this.seasonNumber,
    required this.episodeNumber,
    required this.releaseTags,
  });

  final CloudFileEntry entry;
  final String seriesName;
  final List<String> titleCandidates;
  final int? seasonNumber;
  final int? episodeNumber;
  final MediaReleaseTags releaseTags;
}

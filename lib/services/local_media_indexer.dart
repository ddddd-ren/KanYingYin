import 'dart:async';
import 'dart:io';

import 'package:kanyingyin/features/episode_matching/application/local_episode_recognition.dart';
import 'package:kanyingyin/modules/local/local_episode_info.dart';
import 'package:kanyingyin/modules/local/local_media_index_item.dart';
import 'package:kanyingyin/modules/local/media_location.dart';
import 'package:kanyingyin/repositories/local_media_index_repository.dart';
import 'package:kanyingyin/repositories/local_series_title_override_repository.dart';
import 'package:kanyingyin/services/android_document_cache.dart';
import 'package:kanyingyin/services/file_system_media_entry_provider.dart';
import 'package:kanyingyin/services/local_episode_parser.dart';
import 'package:kanyingyin/services/local_media_entry_provider.dart';
import 'package:kanyingyin/services/local_media_index_metadata_refresher.dart';
import 'package:kanyingyin/services/local_media_probe.dart';
import 'package:kanyingyin/services/local_subtitle_matcher.dart';
import 'package:kanyingyin/services/local_cover_finder.dart';
import 'package:kanyingyin/services/local_thumbnail_cache.dart';
import 'package:kanyingyin/services/local_video_file_types.dart';
import 'package:kanyingyin/services/media_name_analyzer.dart';
import 'package:kanyingyin/utils/logger.dart';
import 'package:path/path.dart' as p;

typedef LocalMediaIndexProgressCallback = void Function(
  LocalMediaIndexProgress progress,
);

typedef LocalMediaIndexCancelChecker = bool Function();
typedef LocalMediaIndexCheckpoint = Future<bool> Function();

abstract class ILocalMediaIndexer {
  Future<LocalMediaIndexResult> indexSource(
    String sourcePath, {
    LocalMediaIndexProgressCallback? onProgress,
    LocalMediaIndexCancelChecker? isCancelled,
    LocalMediaIndexCheckpoint? checkpoint,
    bool enrichMediaInfo,
    bool generateThumbnails,
  });
}

abstract interface class ILocalMediaLocationIndexer {
  Future<LocalMediaIndexResult> indexSourceLocation(
    MediaLocation sourceLocation, {
    LocalMediaIndexProgressCallback? onProgress,
    LocalMediaIndexCancelChecker? isCancelled,
    LocalMediaIndexCheckpoint? checkpoint,
    bool enrichMediaInfo = false,
    bool generateThumbnails = false,
  });
}

class LocalMediaIndexFailure {
  final String path;
  final String message;
  final bool requiresAuthorization;

  const LocalMediaIndexFailure({
    required this.path,
    required this.message,
    this.requiresAuthorization = false,
  });
}

enum LocalMediaIndexChangeKind { added, updated, removed, failed }

class LocalMediaIndexChange {
  final LocalMediaIndexChangeKind kind;
  final String path;
  final String? message;
  final LocalMediaIndexItem? before;
  final LocalMediaIndexItem? after;

  const LocalMediaIndexChange({
    required this.kind,
    required this.path,
    this.message,
    this.before,
    this.after,
  });
}

List<LocalMediaIndexChange> buildLocalMediaIndexChanges({
  required Iterable<LocalMediaIndexItem> previous,
  required Iterable<LocalMediaIndexItem> current,
  required Iterable<LocalMediaIndexFailure> failures,
}) {
  final oldById = <String, LocalMediaIndexItem>{
    for (final item in previous) item.id: item,
  };
  final changes = <LocalMediaIndexChange>[];
  final matchedOldIds = <String>{};
  for (final item in current) {
    final old = oldById[item.id];
    if (old == null) {
      changes.add(LocalMediaIndexChange(
        kind: LocalMediaIndexChangeKind.added,
        path: item.path,
        after: item,
      ));
      continue;
    }
    matchedOldIds.add(old.id);
    if (_indexItemContentChanged(old, item)) {
      changes.add(LocalMediaIndexChange(
        kind: LocalMediaIndexChangeKind.updated,
        path: item.path,
        before: old,
        after: item,
      ));
    }
  }
  for (final item in previous) {
    if (matchedOldIds.contains(item.id) ||
        current.any((candidate) => candidate.id == item.id)) {
      continue;
    }
    changes.add(LocalMediaIndexChange(
      kind: LocalMediaIndexChangeKind.removed,
      path: item.path,
      before: item,
    ));
  }
  for (final failure in failures) {
    changes.add(LocalMediaIndexChange(
      kind: LocalMediaIndexChangeKind.failed,
      path: failure.path,
      message: failure.message,
    ));
  }
  return List<LocalMediaIndexChange>.unmodifiable(changes);
}

bool _indexItemContentChanged(
  LocalMediaIndexItem old,
  LocalMediaIndexItem current,
) {
  return old.path != current.path ||
      old.name != current.name ||
      old.size != current.size ||
      old.modified != current.modified ||
      old.cover != current.cover ||
      old.subtitlePath != current.subtitlePath ||
      old.durationMillis != current.durationMillis ||
      old.videoWidth != current.videoWidth ||
      old.videoHeight != current.videoHeight ||
      old.seriesName != current.seriesName ||
      old.seasonNumber != current.seasonNumber ||
      old.episodeNumber != current.episodeNumber ||
      old.episodeTitle != current.episodeTitle ||
      old.releaseGroup != current.releaseGroup ||
      old.resolution != current.resolution ||
      old.source != current.source ||
      old.codec != current.codec ||
      old.pathFingerprint != current.pathFingerprint;
}

class LocalMediaIndexProgress {
  final String sourcePath;
  final String currentPath;
  final int current;
  final int total;
  final LocalMediaIndexPhase phase;

  const LocalMediaIndexProgress({
    required this.sourcePath,
    required this.currentPath,
    required this.current,
    required this.total,
    required this.phase,
  });

  double get progress {
    if (total <= 0) return 0;
    return (current / total).clamp(0, 1);
  }

  String get label {
    return switch (phase) {
      LocalMediaIndexPhase.collecting => '正在整理媒体文件',
      LocalMediaIndexPhase.indexing => '正在更新媒体库索引',
      LocalMediaIndexPhase.saving => '正在保存媒体库索引',
      LocalMediaIndexPhase.finished => '媒体库索引已更新',
    };
  }
}

enum LocalMediaIndexPhase {
  collecting,
  indexing,
  saving,
  finished,
}

class LocalMediaIndexResult {
  final String sourcePath;
  final List<LocalMediaIndexItem> items;
  final int addedCount;
  final int updatedCount;
  final int reusedCount;
  final int removedCount;
  final int skippedCount;
  final int filteredBySizeCount;
  final bool cancelled;
  final bool sourceAccessible;
  final List<LocalMediaIndexFailure> failures;
  final List<LocalMediaIndexChange> changes;
  final Map<String, String> mediaIdAliases;

  const LocalMediaIndexResult({
    required this.sourcePath,
    required this.items,
    required this.addedCount,
    required this.updatedCount,
    required this.reusedCount,
    required this.removedCount,
    required this.skippedCount,
    this.filteredBySizeCount = 0,
    this.cancelled = false,
    this.sourceAccessible = true,
    this.failures = const <LocalMediaIndexFailure>[],
    this.changes = const <LocalMediaIndexChange>[],
    this.mediaIdAliases = const <String, String>{},
  });

  int get totalCount => items.length;
}

class LocalMediaIndexer
    implements ILocalMediaIndexer, ILocalMediaLocationIndexer {
  LocalMediaIndexer({
    ILocalMediaIndexRepository? repository,
    LocalEpisodeParser? episodeParser,
    LocalSubtitleMatcher? subtitleMatcher,
    ILocalMediaProbe? mediaProbe,
    LocalCoverFinder? coverFinder,
    LocalMediaIndexMetadataRefresher? metadataRefresher,
    ILocalSeriesTitleOverrideRepository? seriesTitleOverrideRepository,
    List<LocalMediaEntryProvider>? entryProviders,
    AndroidDocumentCache? documentCache,
    int minRecognizedVideoSizeBytes =
        LocalVideoFileTypes.minRecognizedVideoSizeBytes,
    int Function()? minRecognizedVideoSizeBytesProvider,
  })  : _repository = repository ?? LocalMediaIndexRepository(),
        _episodeParser = episodeParser ?? LocalEpisodeParser(),
        _subtitleMatcher = subtitleMatcher ?? LocalSubtitleMatcher(),
        _mediaProbe = mediaProbe ?? MediaKitLocalMediaProbe(),
        _coverFinder = coverFinder ?? LocalCoverFinder(),
        _entryProviders = entryProviders ??
            const <LocalMediaEntryProvider>[
              FileSystemMediaEntryProvider(),
            ],
        _documentCache = documentCache,
        _metadataRefresher = metadataRefresher ??
            LocalMediaIndexMetadataRefresher(
              episodeParser: episodeParser,
              subtitleMatcher: subtitleMatcher,
            ),
        _seriesTitleOverrideRepository = seriesTitleOverrideRepository ??
            LocalSeriesTitleOverrideRepository(),
        _minRecognizedVideoSizeBytesProvider =
            minRecognizedVideoSizeBytesProvider ??
                (() => minRecognizedVideoSizeBytes);

  final ILocalMediaIndexRepository _repository;
  final LocalEpisodeParser _episodeParser;
  final LocalSubtitleMatcher _subtitleMatcher;
  final ILocalMediaProbe _mediaProbe;
  final LocalCoverFinder _coverFinder;
  final List<LocalMediaEntryProvider> _entryProviders;
  final AndroidDocumentCache? _documentCache;
  final LocalMediaIndexMetadataRefresher _metadataRefresher;
  final MediaNameAnalyzer _nameAnalyzer = const MediaNameAnalyzer();
  final ILocalSeriesTitleOverrideRepository _seriesTitleOverrideRepository;
  final int Function() _minRecognizedVideoSizeBytesProvider;

  @override
  Future<LocalMediaIndexResult> indexSource(
    String sourcePath, {
    LocalMediaIndexProgressCallback? onProgress,
    LocalMediaIndexCancelChecker? isCancelled,
    LocalMediaIndexCheckpoint? checkpoint,
    bool enrichMediaInfo = false,
    bool generateThumbnails = false,
  }) async {
    return indexSourceLocation(
      MediaLocation.file(sourcePath),
      onProgress: onProgress,
      isCancelled: isCancelled,
      checkpoint: checkpoint,
      enrichMediaInfo: enrichMediaInfo,
      generateThumbnails: generateThumbnails,
    );
  }

  @override
  Future<LocalMediaIndexResult> indexSourceLocation(
    MediaLocation sourceLocation, {
    LocalMediaIndexProgressCallback? onProgress,
    LocalMediaIndexCancelChecker? isCancelled,
    LocalMediaIndexCheckpoint? checkpoint,
    bool enrichMediaInfo = false,
    bool generateThumbnails = false,
  }) async {
    final sourcePath = sourceLocation.value;
    final subtitleSession = LocalSubtitleScanSession(sourcePath: sourcePath);
    final minSizeBytes = _minRecognizedVideoSizeBytesProvider();
    final provider = _providerFor(sourceLocation);
    final sourceSnapshot = _repository.captureSource(sourceLocation);
    final previousSourceItems = sourceSnapshot.items;
    Future<bool> shouldStop() async {
      if (isCancelled?.call() == true) return true;
      return checkpoint != null && !await checkpoint();
    }

    try {
      if (!await provider.canAccess(sourceLocation)) {
        if (sourceLocation.isDocument) {
          return _inaccessibleDocumentResult(
            sourceLocation,
            previousSourceItems,
            '目录授权已失效，请重新授权',
            requiresAuthorization: true,
          );
        }
        return _inaccessibleDocumentResult(
          sourceLocation,
          previousSourceItems,
          '媒体目录暂时不可访问，已保留旧索引',
        );
      }
    } on Object catch (error, stackTrace) {
      if (sourceLocation.isDocument) {
        AppLogger().w(
          'LocalMediaIndexer: document authorization check failed',
          error: error,
          stackTrace: stackTrace,
        );
        return _inaccessibleDocumentResult(
          sourceLocation,
          previousSourceItems,
          error.toString(),
        );
      }
      return _inaccessibleDocumentResult(
        sourceLocation,
        previousSourceItems,
        '媒体目录访问失败，已保留旧索引',
      );
    }

    onProgress?.call(LocalMediaIndexProgress(
      sourcePath: sourcePath,
      currentPath: sourcePath,
      current: 0,
      total: 0,
      phase: LocalMediaIndexPhase.collecting,
    ));

    final files = <_LocatedMediaEntry>[];
    final directoryFingerprints = <String, String>{};
    final previousDirectoryFingerprints =
        _repository.getDirectoryFingerprintsForLocation(sourceLocation);
    final previousByDirectory = <String, List<LocalMediaIndexItem>>{};
    for (final item in previousSourceItems) {
      previousByDirectory
          .putIfAbsent(_directoryId(item.parentLocation), () => [])
          .add(item);
    }
    final reusedDirectoryIds = <String>{};
    var skippedCount = 0;
    var filteredBySizeCount = 0;
    final filteredEntries = <String, LocalMediaEntry>{};
    final failures = <LocalMediaIndexFailure>[];
    final failedDirectories = <String>[];

    Future<void> collectDirectory(
      MediaLocation directory,
      String logicalDirectory,
    ) async {
      if (await shouldStop()) return;
      final dirId = _directoryId(directory);
      List<LocalMediaEntry> entries;
      try {
        entries = await provider.listChildren(directory);
      } on Object catch (error, stackTrace) {
        if (directory.isFile) subtitleSession.markUnavailable(directory.value);
        failedDirectories.add(logicalDirectory);
        skippedCount++;
        failures.add(LocalMediaIndexFailure(
          path: directory.value,
          message: error.toString(),
        ));
        AppLogger().w(
          'LocalMediaIndexer: skip directory ${directory.value}',
          error: error,
          stackTrace: stackTrace,
        );
        return;
      }

      final fingerprint = _directoryFingerprint(
        entries,
        minSizeBytes: minSizeBytes,
      );
      directoryFingerprints[dirId] = fingerprint;
      if (directory.isFile) {
        subtitleSession.rememberDirectory(directory.value, entries,
            changed: previousDirectoryFingerprints[dirId] != fingerprint);
      }
      final previousItems =
          previousByDirectory[dirId] ?? const <LocalMediaIndexItem>[];
      final unchanged = previousDirectoryFingerprints[dirId] == fingerprint &&
          previousItems.isNotEmpty &&
          previousItems.every(
            (item) =>
                item.location.isDocument ||
                !_metadataRefresher.needsRefresh(item),
          ) &&
          previousItems.every((item) => LocalVideoFileTypes.isRecognizedVideo(
                item.name,
                size: item.size,
                minSizeBytes: minSizeBytes,
              ));
      if (unchanged) {
        reusedDirectoryIds.add(dirId);
      }

      for (final entry in entries) {
        if (await shouldStop()) return;
        try {
          final name = entry.name;
          if (name.startsWith('.')) {
            skippedCount++;
            continue;
          }
          if (entry.isDirectory) {
            if (LocalVideoFileTypes.isWindowsSystemDirectory(name)) {
              skippedCount++;
              continue;
            }
            await collectDirectory(
              entry.location,
              p.join(logicalDirectory, name),
            );
            continue;
          }
          if (!LocalVideoFileTypes.isVideoPath(name)) continue;
          if (!LocalVideoFileTypes.isRecognizedVideoSize(
            entry.size,
            minSizeBytes: minSizeBytes,
          )) {
            filteredBySizeCount++;
            filteredEntries[_entryId(entry)] = entry;
            skippedCount++;
            continue;
          }
          if (unchanged) continue;
          String? subtitlePath;
          String? coverPath;
          final documentCache = _documentCache;
          if (entry.location.isDocument && documentCache != null) {
            final subtitle = _subtitleMatcher.findForEntry(
              video: entry,
              siblings: entries,
            );
            if (subtitle != null) {
              try {
                subtitlePath = await documentCache.cacheSubtitle(subtitle);
              } on Object catch (error, stackTrace) {
                failures.add(LocalMediaIndexFailure(
                  path: subtitle.location.value,
                  message: error.toString(),
                ));
                AppLogger().w(
                  'LocalMediaIndexer: failed to cache document subtitle',
                  error: error,
                  stackTrace: stackTrace,
                );
              }
            }
            final cover = _coverFinder.findForEntry(
              video: entry,
              siblings: entries,
            );
            if (cover != null) {
              try {
                coverPath = await documentCache.cacheCover(cover);
              } on Object catch (error, stackTrace) {
                failures.add(LocalMediaIndexFailure(
                  path: cover.location.value,
                  message: error.toString(),
                ));
                AppLogger().w(
                  'LocalMediaIndexer: failed to cache document cover',
                  error: error,
                  stackTrace: stackTrace,
                );
              }
            }
          }
          files.add(_LocatedMediaEntry(
            entry: entry,
            parentLocation: directory,
            logicalPath: entry.location.isFile
                ? entry.location.value
                : p.join(logicalDirectory, name),
            logicalParentPath: logicalDirectory,
            subtitlePath: subtitlePath,
            coverPath: coverPath,
          ));
        } on Object catch (error, stackTrace) {
          skippedCount++;
          failures.add(LocalMediaIndexFailure(
            path: entry.location.value,
            message: error.toString(),
          ));
          AppLogger().w(
            'LocalMediaIndexer: skip entity ${entry.location.value}',
            error: error,
            stackTrace: stackTrace,
          );
        }
      }
    }

    await collectDirectory(sourceLocation, '');
    if (await shouldStop()) {
      return LocalMediaIndexResult(
        sourcePath: sourcePath,
        items: previousSourceItems,
        addedCount: 0,
        updatedCount: 0,
        reusedCount: 0,
        removedCount: 0,
        skippedCount: skippedCount,
        filteredBySizeCount: filteredBySizeCount,
        cancelled: true,
        failures: failures,
      );
    }

    final previous = {
      for (final item in previousSourceItems) item.id: item,
    };
    final retainedFiltered = <LocalMediaIndexItem>[];
    for (final id in filteredEntries.keys) {
      final old = previous.remove(id);
      if (old != null && _isSameEntry(old, filteredEntries[id]!)) {
        retainedFiltered.add(old);
      }
    }
    final currentMoveSignatureCounts = <String, int>{};
    final currentIds = <String>{};
    for (final located in files) {
      currentIds.add(_entryId(located.entry));
      final signature = _moveSignature(
        located.entry.size,
        located.entry.modified,
      );
      currentMoveSignatureCounts.update(
        signature,
        (count) => count + 1,
        ifAbsent: () => 1,
      );
    }
    final indexed = <LocalMediaIndexItem>[];
    var addedCount = 0;
    var updatedCount = 0;
    var reusedCount = 0;
    var inheritedCount = 0;
    var migratedCount = 0;
    final mediaIdAliases = <String, String>{};
    var migrationConflictCount = 0;

    Future<LocalMediaIndexItem> reuseFile(LocalMediaIndexItem item) async {
      final check = subtitleSession.needsRefresh(
        item.parentPath,
        unmatched: item.subtitlePath == null,
      );
      final path = check
          ? await _subtitleMatcher.findForVideo(item.path,
              scanSession: subtitleSession)
          : item.subtitlePath;
      if (path == item.subtitlePath) {
        reusedCount++;
      } else {
        updatedCount++;
      }
      return item.copyWith(
        indexedAt: DateTime.now(),
        subtitlePath: path,
        clearSubtitle: path == null,
      );
    }

    for (final dirId in reusedDirectoryIds) {
      final items = previousByDirectory[dirId] ?? const <LocalMediaIndexItem>[];
      for (final item in items) {
        previous.remove(item.id);
        if (item.location.isFile) {
          indexed.add(await reuseFile(item));
        } else {
          indexed.add(item.copyWith(indexedAt: DateTime.now()));
          reusedCount++;
        }
      }
    }

    for (final item in previousSourceItems) {
      final relative = item.location.isFile
          ? p.relative(item.path, from: sourcePath)
          : item.path;
      if (failedDirectories.any((directory) =>
          directory.isEmpty ||
          relative == directory ||
          p.isWithin(directory, relative))) {
        if (previous.remove(item.id) != null) {
          indexed.add(item);
          reusedCount++;
        }
      }
    }

    for (var i = 0; i < files.length; i++) {
      if (await shouldStop()) {
        return LocalMediaIndexResult(
          sourcePath: sourcePath,
          items: _repository.getBySourceLocation(sourceLocation),
          addedCount: addedCount,
          updatedCount: updatedCount,
          reusedCount: reusedCount,
          removedCount: 0,
          skippedCount: skippedCount,
          filteredBySizeCount: filteredBySizeCount,
          cancelled: true,
          failures: failures,
        );
      }
      final located = files[i];
      final entry = located.entry;
      final current = i + 1;
      if (i == 0 || current % 25 == 0 || current == files.length) {
        onProgress?.call(LocalMediaIndexProgress(
          sourcePath: sourcePath,
          currentPath: entry.location.value,
          current: current,
          total: files.length,
          phase: LocalMediaIndexPhase.indexing,
        ));
      }

      LocalMediaIndexItem? oldItem;
      try {
        oldItem = previous.remove(_entryId(entry));
        if (oldItem != null && _isSameEntry(oldItem, entry)) {
          if (entry.location.isFile &&
              _metadataRefresher.needsRefresh(oldItem)) {
            indexed.add(await _metadataRefresher.refreshItem(
              oldItem,
              indexedAt: DateTime.now(),
              scanSession: subtitleSession,
            ));
            updatedCount++;
          } else if (entry.location.isFile) {
            indexed.add(await reuseFile(oldItem));
          } else {
            final coverPath = oldItem.posterLocked ? null : located.coverPath;
            final companionChanged = entry.location.isDocument &&
                ((located.subtitlePath != null &&
                        located.subtitlePath != oldItem.subtitlePath) ||
                    (coverPath != null && coverPath != oldItem.cover));
            indexed.add(oldItem.copyWith(
              subtitlePath: located.subtitlePath,
              cover: coverPath,
              indexedAt: DateTime.now(),
            ));
            if (companionChanged) {
              updatedCount++;
            } else {
              reusedCount++;
            }
          }
          continue;
        }
        final moveCandidate = oldItem == null
            ? _uniqueMoveCandidate(
                entry,
                remaining: previous.values
                    .where((item) => !currentIds.contains(item.id)),
                currentSignatureCounts: currentMoveSignatureCounts,
              )
            : null;

        final episodeInfo = _episodeParser.parse(located.logicalPath);
        final seriesTitleOverride = _seriesTitleOverrideRepository
            .getForDirectory(located.parentLocation.value);
        final effectiveEpisodeInfo =
            seriesTitleOverride == null || episodeInfo == null
                ? episodeInfo
                : LocalEpisodeInfo(
                    seriesName: seriesTitleOverride,
                    seasonNumber: episodeInfo.seasonNumber,
                    episodeNumber: episodeInfo.episodeNumber,
                    episodeTitle: episodeInfo.episodeTitle,
                    releaseGroup: episodeInfo.releaseGroup,
                    resolution: episodeInfo.resolution,
                    source: episodeInfo.source,
                    codec: episodeInfo.codec,
                  );
        final documentMediaInfo = entry.location.isDocument && enrichMediaInfo
            ? await _mediaProbe.probe(entry.location.value)
            : null;
        var documentCover = located.coverPath;
        if (entry.location.isDocument &&
            documentCover == null &&
            generateThumbnails) {
          documentCover = await _mediaProbe.captureThumbnail(
            entry.location.value,
            await LocalThumbnailCache.pathForLocation(entry.location),
          );
        }
        final item = entry.location.isFile
            ? await _buildFileItem(
                entry,
                subtitleSession: subtitleSession,
                sourceLocation: sourceLocation,
                episodeInfo: effectiveEpisodeInfo,
                seriesNameOverride: _standaloneRootTitle(
                  entry,
                  sourceLocation: sourceLocation,
                  episodeInfo: effectiveEpisodeInfo,
                ),
                enrichMediaInfo: enrichMediaInfo,
                generateThumbnails: generateThumbnails,
              )
            : LocalMediaIndexItem(
                location: entry.location,
                name: entry.name,
                parentLocation: located.parentLocation,
                sourceLocation: sourceLocation,
                size: entry.size,
                modified: entry.modified,
                seriesName: seriesTitleOverride ??
                    episodeInfo?.seriesName ??
                    p.basename(located.logicalParentPath),
                seasonNumber: episodeInfo?.seasonNumber,
                episodeNumber: episodeInfo?.episodeNumber,
                episodeTitle: episodeInfo?.episodeTitle,
                releaseGroup: episodeInfo?.releaseGroup,
                resolution: episodeInfo?.resolution,
                source: episodeInfo?.source,
                codec: episodeInfo?.codec,
                cover: documentCover,
                subtitlePath: located.subtitlePath,
                durationMillis: documentMediaInfo?.duration?.inMilliseconds,
                videoWidth: documentMediaInfo?.width,
                videoHeight: documentMediaInfo?.height,
                pathFingerprint: _entryFingerprint(entry),
                indexedAt: DateTime.now(),
              );
        // 先用当前文件独立判断身份，旧手动季集和技术信息只能在确认后继承。
        final resolvedItem = seriesTitleOverride == null
            ? item
            : item.copyWith(seriesName: seriesTitleOverride);
        final canMigrate = moveCandidate != null &&
            _mediaInfoCompatible(moveCandidate, resolvedItem);
        if (canMigrate) {
          previous.remove(moveCandidate.id);
          mediaIdAliases[moveCandidate.id] = resolvedItem.id;
        }
        final inheritedFrom = oldItem ?? (canMigrate ? moveCandidate : null);
        final canInherit = inheritedFrom != null &&
            (canMigrate ||
                _mediaInfoCompatible(inheritedFrom, resolvedItem) &&
                    _logicalIdentityMatches(resolvedItem, inheritedFrom));
        indexed.add(canInherit
            ? _inheritTrustedState(resolvedItem, inheritedFrom)
            : resolvedItem);
        if (oldItem != null || canMigrate) {
          updatedCount++;
          if (canMigrate) {
            migratedCount++;
          } else if (canInherit) {
            inheritedCount++;
          }
        } else {
          addedCount++;
          if (_hasMoveSignatureConflict(
            entry,
            remaining: previous.values,
            currentSignatureCounts: currentMoveSignatureCounts,
          )) {
            migrationConflictCount++;
          }
        }
      } catch (e) {
        if (oldItem != null) indexed.add(oldItem);
        skippedCount++;
        failures.add(LocalMediaIndexFailure(
          path: entry.location.value,
          message: e.toString(),
        ));
        AppLogger().w(
          'LocalMediaIndexer: failed to index ${entry.location.value}',
          error: e,
        );
      }
    }

    const recognition = LocalEpisodeRecognition();
    final changesById = recognition.derive(
      indexed,
      customTitle: _seriesTitleOverrideRepository.getForDirectory,
      changedDirectories: {
        for (final file in files) file.parentLocation.stableId,
      },
    );
    for (var i = 0; i < indexed.length; i++) {
      indexed[i] = changesById[indexed[i].id] ?? indexed[i];
    }
    indexed.sort(_compareItems);
    onProgress?.call(LocalMediaIndexProgress(
      sourcePath: sourcePath,
      currentPath: sourcePath,
      current: files.length,
      total: files.length,
      phase: LocalMediaIndexPhase.saving,
    ));
    if (await shouldStop()) {
      return LocalMediaIndexResult(
        sourcePath: sourcePath,
        items: _repository.getBySourceLocation(sourceLocation),
        addedCount: addedCount,
        updatedCount: updatedCount,
        reusedCount: reusedCount,
        removedCount: 0,
        skippedCount: skippedCount,
        filteredBySizeCount: filteredBySizeCount,
        cancelled: true,
        failures: failures,
      );
    }
    final committed = await _repository.commitSource(
      sourceSnapshot,
      [...indexed, ...retainedFiltered],
      fingerprints: directoryFingerprints,
      mediaIdAliases: mediaIdAliases,
      inheritEpisodes: (items) => recognition.inherit(
        items.where((item) => !filteredEntries.containsKey(item.id)),
      ),
      isCancelled: isCancelled,
    );
    if (!committed || isCancelled?.call() == true) {
      return LocalMediaIndexResult(
        sourcePath: sourcePath,
        items: _repository.getBySourceLocation(sourceLocation),
        addedCount: addedCount,
        updatedCount: updatedCount,
        reusedCount: reusedCount,
        removedCount: 0,
        skippedCount: skippedCount,
        filteredBySizeCount: filteredBySizeCount,
        cancelled: true,
        failures: failures,
      );
    }
    indexed
      ..clear()
      ..addAll(_repository.getBySourceLocation(sourceLocation).where((item) =>
          LocalVideoFileTypes.isRecognizedVideoSize(item.size,
              minSizeBytes: minSizeBytes)));
    AppLogger().i(
      'LocalMediaIndexer: source=${sourceLocation.stableId} '
      'inherited=$inheritedCount migrated=$migratedCount '
      'migrationConflicts=$migrationConflictCount',
    );

    onProgress?.call(LocalMediaIndexProgress(
      sourcePath: sourcePath,
      currentPath: sourcePath,
      current: files.length,
      total: files.length,
      phase: LocalMediaIndexPhase.finished,
    ));

    final changes = buildLocalMediaIndexChanges(
      previous: previousSourceItems
          .where((item) => !filteredEntries.containsKey(item.id)),
      current: indexed,
      failures: failures,
    );
    return LocalMediaIndexResult(
      sourcePath: sourcePath,
      items: indexed,
      addedCount: addedCount,
      updatedCount: updatedCount,
      reusedCount: reusedCount,
      removedCount: previous.length,
      skippedCount: skippedCount,
      filteredBySizeCount: filteredBySizeCount,
      sourceAccessible: !failedDirectories.contains(''),
      failures: failures,
      changes: changes,
      mediaIdAliases: Map.unmodifiable(mediaIdAliases),
    );
  }

  String _directoryFingerprint(
    List<LocalMediaEntry> entries, {
    required int minSizeBytes,
  }) {
    final parts = <String>[];
    for (final entry in entries) {
      final type = entry.isDirectory ? 'D' : 'F';
      parts.add(
        '$type|${entry.location.stableId}|${entry.name.toLowerCase()}|${entry.size}|${entry.modified.millisecondsSinceEpoch}|${entry.mimeType ?? ''}',
      );
    }
    parts.sort();
    return 'minSizeBytes=$minSizeBytes\n${parts.join('\n')}';
  }

  Future<LocalMediaIndexItem> _buildFileItem(
    LocalMediaEntry entry, {
    required LocalSubtitleScanSession subtitleSession,
    required MediaLocation sourceLocation,
    required LocalEpisodeInfo? episodeInfo,
    String? seriesNameOverride,
    required bool enrichMediaInfo,
    required bool generateThumbnails,
  }) async {
    final file = File(entry.location.value);
    final stat = await file.stat();
    final mediaInfo =
        enrichMediaInfo ? await _mediaProbe.probe(file.path) : null;
    final cover = await _coverFinder.findVideoCover(file.path) ??
        (generateThumbnails
            ? await _mediaProbe.captureThumbnail(
                file.path,
                LocalThumbnailCache.pathForVideo(file.path),
              )
            : null);
    final indexed = LocalMediaIndexItem.fromFile(
      file: file,
      stat: stat,
      sourcePath: sourceLocation.value,
      cover: cover,
      subtitlePath: await _subtitleMatcher.findForVideo(
        file.path,
        scanSession: subtitleSession,
      ),
      episodeInfo: episodeInfo,
      duration: mediaInfo?.duration,
      videoWidth: mediaInfo?.width,
      videoHeight: mediaInfo?.height,
    );
    if (seriesNameOverride == null || seriesNameOverride.isEmpty) {
      return indexed;
    }
    return indexed.copyWith(seriesName: seriesNameOverride);
  }

  String? _standaloneRootTitle(
    LocalMediaEntry entry, {
    required MediaLocation sourceLocation,
    required LocalEpisodeInfo? episodeInfo,
  }) {
    if (episodeInfo != null || !entry.location.isFile) return null;
    final parent = p.normalize(p.dirname(entry.location.value));
    final source = p.normalize(sourceLocation.value);
    if (parent.toLowerCase() != source.toLowerCase()) return null;
    return _nameAnalyzer
        .analyze(entry.name, isDirectory: false)
        .titleCandidates
        .firstOrNull;
  }

  LocalMediaIndexResult _inaccessibleDocumentResult(
    MediaLocation sourceLocation,
    List<LocalMediaIndexItem> previousItems,
    String message, {
    bool requiresAuthorization = false,
  }) {
    final failures = <LocalMediaIndexFailure>[
      LocalMediaIndexFailure(
        path: sourceLocation.value,
        message: message,
        requiresAuthorization: requiresAuthorization,
      ),
    ];
    return LocalMediaIndexResult(
      sourcePath: sourceLocation.value,
      items: previousItems,
      addedCount: 0,
      updatedCount: 0,
      reusedCount: previousItems.length,
      removedCount: 0,
      skippedCount: 1,
      sourceAccessible: false,
      failures: failures,
      changes: buildLocalMediaIndexChanges(
        previous: previousItems,
        current: previousItems,
        failures: failures,
      ),
    );
  }

  LocalMediaEntryProvider _providerFor(MediaLocation location) {
    for (final provider in _entryProviders) {
      if (provider.supports(location)) return provider;
    }
    throw UnsupportedError('没有可用于该媒体位置的索引器: ${location.kind.name}');
  }

  String _directoryId(MediaLocation location) => location.isFile
      ? LocalMediaIndexItem.normalizePath(location.value)
      : location.stableId;

  String _entryId(LocalMediaEntry entry) => entry.location.isFile
      ? LocalMediaIndexItem.normalizePath(entry.location.value)
      : entry.location.stableId;

  bool _isSameEntry(LocalMediaIndexItem item, LocalMediaEntry entry) {
    return item.size == entry.size &&
        item.modified.millisecondsSinceEpoch ==
            entry.modified.millisecondsSinceEpoch &&
        item.pathFingerprint == _entryFingerprint(entry);
  }

  LocalMediaIndexItem? _uniqueMoveCandidate(
    LocalMediaEntry entry, {
    required Iterable<LocalMediaIndexItem> remaining,
    required Map<String, int> currentSignatureCounts,
  }) {
    final signature = _moveSignature(entry.size, entry.modified);
    if (currentSignatureCounts[signature] != 1) return null;
    final matches = remaining
        .where(
          (item) => _moveSignature(item.size, item.modified) == signature,
        )
        .take(2)
        .toList(growable: false);
    return matches.length == 1 ? matches.single : null;
  }

  bool _hasMoveSignatureConflict(
    LocalMediaEntry entry, {
    required Iterable<LocalMediaIndexItem> remaining,
    required Map<String, int> currentSignatureCounts,
  }) {
    final signature = _moveSignature(entry.size, entry.modified);
    final oldMatches = remaining
        .where(
          (item) => _moveSignature(item.size, item.modified) == signature,
        )
        .take(2)
        .length;
    return oldMatches > 0 &&
        (oldMatches > 1 || currentSignatureCounts[signature] != 1);
  }

  String _moveSignature(int size, DateTime modified) =>
      '$size|${modified.millisecondsSinceEpoch}';

  bool _mediaInfoCompatible(
    LocalMediaIndexItem previous,
    LocalMediaIndexItem current,
  ) {
    if (previous.durationMillis != null &&
        current.durationMillis != null &&
        previous.durationMillis != current.durationMillis) {
      return false;
    }
    if (previous.videoWidth != null &&
        current.videoWidth != null &&
        previous.videoWidth != current.videoWidth) {
      return false;
    }
    if (previous.videoHeight != null &&
        current.videoHeight != null &&
        previous.videoHeight != current.videoHeight) {
      return false;
    }
    return true;
  }

  bool _logicalIdentityMatches(
    LocalMediaIndexItem current,
    LocalMediaIndexItem previous,
  ) {
    if (current.id == previous.id &&
        current.name == previous.name &&
        current.size == previous.size &&
        current.modified.millisecondsSinceEpoch ==
            previous.modified.millisecondsSinceEpoch) {
      return true;
    }
    final currentEpisode = current.seasonNumber == 0 ||
        (current.seasonNumber ?? 0) > 0 && (current.episodeNumber ?? 0) > 0;
    final previousEpisode = previous.seasonNumber == 0 ||
        (previous.seasonNumber ?? 0) > 0 && (previous.episodeNumber ?? 0) > 0;
    if (currentEpisode != previousEpisode ||
        _normalizeSeries(current.seriesName) !=
            _normalizeSeries(previous.seriesName)) {
      return false;
    }
    return !currentEpisode ||
        (current.seasonNumber == previous.seasonNumber &&
            current.episodeNumber == previous.episodeNumber);
  }

  String _normalizeSeries(String value) =>
      value.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

  LocalMediaIndexItem _inheritTrustedState(
    LocalMediaIndexItem current,
    LocalMediaIndexItem previous,
  ) {
    var inherited = current;
    if (!previous.canAutoScrapeTmdb || previous.episodeMatchPending) {
      inherited = inherited.withEpisodeMapping(
        seriesName: previous.seriesName,
        seasonNumber: previous.seasonNumber,
        episodeNumber: previous.episodeNumber,
        manualOverride: previous.manualOverride,
      );
    }
    return inherited.copyWith(
      cover: previous.posterLocked
          ? previous.cover ?? current.cover
          : current.cover ?? previous.cover,
      episodeTitle: !previous.canAutoScrapeTmdb ? previous.episodeTitle : null,
      subtitlePath: current.subtitlePath ?? previous.subtitlePath,
      durationMillis: current.durationMillis ?? previous.durationMillis,
      videoWidth: current.videoWidth ?? previous.videoWidth,
      videoHeight: current.videoHeight ?? previous.videoHeight,
      releaseGroup: previous.manualOverride
          ? previous.releaseGroup
          : current.releaseGroup,
      resolution:
          previous.manualOverride ? previous.resolution : current.resolution,
      source: previous.manualOverride ? previous.source : current.source,
      codec: previous.manualOverride ? previous.codec : current.codec,
      originalNames: previous.originalNames,
      tmdb: previous.tmdb,
      tmdbIdentity: previous.tmdbIdentity,
      titleLocked: previous.titleLocked,
      posterLocked: previous.posterLocked,
      overviewLocked: previous.overviewLocked,
      scrapeStatus: previous.scrapeStatus,
      tmdbMatchOrigin: previous.tmdbMatchOrigin,
      tmdbRuleVersion: previous.tmdbRuleVersion,
      manualOverride: previous.manualOverride,
      episodeLinkDisabled: previous.episodeLinkDisabled,
      episodeMatchPending: previous.episodeMatchPending,
    );
  }

  String _entryFingerprint(LocalMediaEntry entry) {
    return LocalMediaIndexItem.buildLocationFingerprint(
      location: entry.location,
      name: entry.name,
      size: entry.size,
      modified: entry.modified,
      mimeType: entry.mimeType,
    );
  }

  int _compareItems(LocalMediaIndexItem a, LocalMediaIndexItem b) {
    final series =
        a.seriesKey.toLowerCase().compareTo(b.seriesKey.toLowerCase());
    if (series != 0) return series;
    final season = (a.seasonNumber ?? 0).compareTo(b.seasonNumber ?? 0);
    if (season != 0) return season;
    final episode = (a.episodeNumber ?? 0).compareTo(b.episodeNumber ?? 0);
    if (episode != 0) return episode;
    return a.name.toLowerCase().compareTo(b.name.toLowerCase());
  }
}

class _LocatedMediaEntry {
  const _LocatedMediaEntry({
    required this.entry,
    required this.parentLocation,
    required this.logicalPath,
    required this.logicalParentPath,
    this.subtitlePath,
    this.coverPath,
  });

  final LocalMediaEntry entry;
  final MediaLocation parentLocation;
  final String logicalPath;
  final String logicalParentPath;
  final String? subtitlePath;
  final String? coverPath;
}

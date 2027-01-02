import 'package:kanyingyin/modules/local/local_file_item.dart';
import 'package:kanyingyin/modules/local/media_location.dart';
import 'package:kanyingyin/services/file_system_media_entry_provider.dart';
import 'package:kanyingyin/services/local_episode_parser.dart';
import 'package:kanyingyin/services/local_subtitle_matcher.dart';
import 'package:kanyingyin/services/local_cover_finder.dart';
import 'package:kanyingyin/services/local_media_entry_provider.dart';
import 'package:kanyingyin/services/local_video_file_types.dart';
import 'package:kanyingyin/utils/logger.dart';
import 'package:path/path.dart' as p;

abstract class ILocalMediaScanner {
  Future<LocalScanResult> scan(
    String path, {
    required LocalSortMode sortMode,
    required bool ascending,
    bool Function()? isCancelled,
  });
}

class LocalDirectoryScanProgress {
  const LocalDirectoryScanProgress({
    required this.processedEntries,
    required this.videoCount,
    required this.newItems,
  });

  final int processedEntries;
  final int videoCount;
  final List<LocalFileItem> newItems;
}

abstract interface class IProgressiveLocalMediaScanner
    implements ILocalMediaScanner {
  @override
  Future<LocalScanResult> scan(
    String path, {
    required LocalSortMode sortMode,
    required bool ascending,
    bool Function()? isCancelled,
    bool recursive = true,
    Map<MediaLocation, LocalFileItem> cachedItems = const {},
    void Function(LocalDirectoryScanProgress)? onProgress,
  });
}

class LocalDirectoryScanCancelled implements Exception {
  const LocalDirectoryScanCancelled();
}

class LocalMediaScanner implements IProgressiveLocalMediaScanner {
  LocalMediaScanner({
    LocalEpisodeParser? episodeParser,
    LocalSubtitleMatcher? subtitleMatcher,
    LocalCoverFinder? coverFinder,
    List<LocalMediaEntryProvider>? entryProviders,
    int minRecognizedVideoSizeBytes =
        LocalVideoFileTypes.minRecognizedVideoSizeBytes,
    int Function()? minRecognizedVideoSizeBytesProvider,
  })  : _episodeParser = episodeParser ?? LocalEpisodeParser(),
        _subtitleMatcher = subtitleMatcher ?? LocalSubtitleMatcher(),
        _coverFinder = coverFinder ?? LocalCoverFinder(),
        _entryProviders = entryProviders ??
            const <LocalMediaEntryProvider>[
              FileSystemMediaEntryProvider(),
            ],
        _minRecognizedVideoSizeBytesProvider =
            minRecognizedVideoSizeBytesProvider ??
                (() => minRecognizedVideoSizeBytes);

  final LocalEpisodeParser _episodeParser;
  final LocalSubtitleMatcher _subtitleMatcher;
  final LocalCoverFinder _coverFinder;
  final List<LocalMediaEntryProvider> _entryProviders;
  final int Function() _minRecognizedVideoSizeBytesProvider;

  @override
  Future<LocalScanResult> scan(
    String path, {
    required LocalSortMode sortMode,
    required bool ascending,
    bool Function()? isCancelled,
    bool recursive = true,
    Map<MediaLocation, LocalFileItem> cachedItems = const {},
    void Function(LocalDirectoryScanProgress)? onProgress,
  }) async {
    return scanLocation(
      MediaLocation.file(path),
      sortMode: sortMode,
      ascending: ascending,
      isCancelled: isCancelled,
      recursive: recursive,
      cachedItems: cachedItems,
      onProgress: onProgress,
    );
  }

  Future<LocalScanResult> scanLocation(
    MediaLocation location, {
    required LocalSortMode sortMode,
    required bool ascending,
    bool Function()? isCancelled,
    bool recursive = true,
    Map<MediaLocation, LocalFileItem> cachedItems = const {},
    void Function(LocalDirectoryScanProgress)? onProgress,
  }) async {
    bool cancelled() => isCancelled?.call() ?? false;
    if (cancelled()) throw const LocalDirectoryScanCancelled();
    final minSizeBytes = _minRecognizedVideoSizeBytesProvider();
    final subtitleSession =
        LocalSubtitleScanSession(sourcePath: location.value);
    final items = <LocalFileItem>[];
    var skippedCount = 0;
    var filteredBySizeCount = 0;
    var sourceAccessible = true;
    var hasUnscannedDirectories = false;
    final failedPaths = <String>[];
    var processedEntries = 0;
    final provider = _providerFor(location);
    var published = 0;
    var reportedEntries = 0;
    final elapsed = Stopwatch()..start();

    void publish({bool flush = false}) {
      if (onProgress == null || cancelled()) return;
      if (reportedEntries == processedEntries && published == items.length) {
        return;
      }
      // 首个视频立即展示。后续只传新增条目，避免反复复制整个目录。
      if (!flush &&
          !(published == 0 && items.isNotEmpty) &&
          items.length - published < 32 &&
          processedEntries - reportedEntries < 128 &&
          elapsed.elapsedMilliseconds < 150) {
        return;
      }
      onProgress(LocalDirectoryScanProgress(
        processedEntries: processedEntries,
        videoCount: items.length,
        newItems: items.sublist(published),
      ));
      published = items.length;
      reportedEntries = processedEntries;
      elapsed.reset();
    }

    Stream<LocalMediaEntry> entriesFor(MediaLocation directory) async* {
      if (provider is FileSystemMediaEntryProvider) {
        yield* provider.streamChildren(directory, isCancelled: isCancelled);
      } else {
        for (final entry in await provider.listChildren(directory)) {
          if (cancelled()) return;
          yield entry;
        }
      }
    }

    Future<void> collectDirectory(
      MediaLocation directory,
      String logicalDirectory,
    ) async {
      if (cancelled()) return;
      final children = <LocalMediaEntry>[];
      final pendingDetails = <int>[];
      try {
        await for (final entry in entriesFor(directory)) {
          if (++processedEntries % 64 == 0) {
            await Future<void>.delayed(Duration.zero);
          }
          if (cancelled()) return;
          try {
            final name = entry.name;
            if (name.startsWith('.') ||
                (entry.isDirectory &&
                    LocalVideoFileTypes.isWindowsSystemDirectory(name))) {
              skippedCount++;
              continue;
            }
            if (entry.isDirectory) {
              if (recursive) {
                children.add(entry);
              } else {
                hasUnscannedDirectories = true;
              }
              continue;
            }
            if (!LocalVideoFileTypes.isVideoPath(name)) {
              skippedCount++;
              continue;
            }
            if (!LocalVideoFileTypes.isRecognizedVideoSize(
              entry.size,
              minSizeBytes: minSizeBytes,
            )) {
              filteredBySizeCount++;
              skippedCount++;
              continue;
            }
            final cached = cachedItems[entry.location];
            if (cached != null &&
                cached.size == entry.size &&
                cached.modified.millisecondsSinceEpoch ==
                    entry.modified.millisecondsSinceEpoch) {
              items.add(cached);
              continue;
            }
            final displayPath = entry.location.isFile
                ? entry.location.value
                : p.join(logicalDirectory, name);
            final item = LocalFileItem(
              location: entry.location,
              name: name,
              size: entry.size,
              modified: entry.modified,
              isDirectory: false,
              isVideo: true,
              episodeInfo: _episodeParser.parse(displayPath),
            );
            if (entry.location.isFile) pendingDetails.add(items.length);
            items.add(item);
          } catch (e) {
            failedPaths.add(entry.location.value);
            skippedCount++;
            AppLogger().w(
              'LocalMediaScanner: skip entry ${entry.location.value}: $e',
            );
          } finally {
            publish();
          }
          if (cancelled()) return;
        }
      } on Object catch (error) {
        failedPaths.add(directory.value);
        skippedCount++;
        if (directory == location) sourceAccessible = false;
        AppLogger().w('LocalMediaScanner: 读取目录失败 $directory: $error');
      }

      // 先交付可播放的视频，再查封面和字幕。递归前先关闭本层目录流。
      publish(flush: directory == location);
      for (final index in pendingDetails) {
        if (cancelled()) return;
        final item = items[index];
        try {
          final cover = await _coverFinder.findVideoCover(item.path);
          if (cancelled()) return;
          items[index] = item.copyWith(
            cover: cover,
            subtitlePath: await _subtitleMatcher.findForVideo(
              item.path,
              scanSession: subtitleSession,
            ),
          );
        } catch (e) {
          failedPaths.add(item.path);
          AppLogger().w('LocalMediaScanner: 读取封面或字幕失败 ${item.path}: $e');
        }
      }
      for (final child in children) {
        if (cancelled()) return;
        await collectDirectory(
          child.location,
          p.join(logicalDirectory, child.name),
        );
      }
    }

    try {
      if (!await provider.canAccess(location)) {
        throw StateError('媒体位置不可访问');
      }
      await collectDirectory(location, '');
    } catch (e) {
      sourceAccessible = false;
      failedPaths.add(location.value);
      skippedCount++;
      AppLogger().w(
        'LocalMediaScanner: skip directory ${location.value}: $e',
      );
    }

    // 已经取消的目录不能把不完整的结果当成一次成功扫描。
    publish(flush: true);
    if (cancelled()) throw const LocalDirectoryScanCancelled();
    sortItems(items, sortMode, ascending);
    return LocalScanResult(
      currentPath: location.value,
      items: items,
      skippedCount: skippedCount,
      filteredBySizeCount: filteredBySizeCount,
      failedPaths: List.unmodifiable(failedPaths),
      sourceAccessible: sourceAccessible,
      hasUnscannedDirectories: hasUnscannedDirectories,
      minSizeBytes: minSizeBytes,
    );
  }

  LocalMediaEntryProvider _providerFor(MediaLocation location) {
    for (final provider in _entryProviders) {
      if (provider.supports(location)) return provider;
    }
    throw UnsupportedError('没有可用于该媒体位置的扫描器: ${location.kind.name}');
  }

  static void sortItems(
    List<LocalFileItem> items,
    LocalSortMode sortMode,
    bool ascending,
  ) {
    final names = <String, List<_NaturalNamePart>>{};
    List<_NaturalNamePart> parts(String name) =>
        names.putIfAbsent(name, () => _splitNaturalParts(name));
    items.sort((a, b) {
      if (a.isDirectory && !b.isDirectory) return -1;
      if (!a.isDirectory && b.isDirectory) return 1;
      final cmp = switch (sortMode) {
        LocalSortMode.size => a.size.compareTo(b.size),
        LocalSortMode.modified => a.modified.compareTo(b.modified),
        LocalSortMode.name => _compareNaturalName(parts(a.name), parts(b.name)),
      };
      return ascending ? cmp : -cmp;
    });
  }

  static int _compareNaturalName(
      List<_NaturalNamePart> leftParts, List<_NaturalNamePart> rightParts) {
    final length = leftParts.length < rightParts.length
        ? leftParts.length
        : rightParts.length;

    for (var i = 0; i < length; i++) {
      final leftPart = leftParts[i];
      final rightPart = rightParts[i];
      final cmp = leftPart.compareTo(rightPart);
      if (cmp != 0) return cmp;
    }
    return leftParts.length.compareTo(rightParts.length);
  }

  static List<_NaturalNamePart> _splitNaturalParts(String value) {
    final matches = RegExp(r'\d+|\D+').allMatches(value);
    return [
      for (final match in matches) _NaturalNamePart.from(match.group(0) ?? ''),
    ];
  }
}

class _NaturalNamePart {
  final String text;
  final int? number;

  const _NaturalNamePart({
    required this.text,
    required this.number,
  });

  factory _NaturalNamePart.from(String value) {
    return _NaturalNamePart(
      text: value.toLowerCase(),
      number: int.tryParse(value),
    );
  }

  int compareTo(_NaturalNamePart other) {
    final leftNumber = number;
    final rightNumber = other.number;
    if (leftNumber != null && rightNumber != null) {
      final cmp = leftNumber.compareTo(rightNumber);
      if (cmp != 0) return cmp;
      return text.length.compareTo(other.text.length);
    }
    return text.compareTo(other.text);
  }
}

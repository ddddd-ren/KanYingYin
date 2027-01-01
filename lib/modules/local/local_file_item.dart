import 'package:kanyingyin/modules/local/local_episode_info.dart';
import 'package:kanyingyin/modules/local/media_location.dart';

enum LocalSortMode {
  name('name'),
  size('size'),
  modified('modified');

  const LocalSortMode(this.value);

  final String value;

  static LocalSortMode fromValue(String value) {
    return LocalSortMode.values.firstWhere(
      (mode) => mode.value == value,
      orElse: () => LocalSortMode.name,
    );
  }
}

class LocalScanResult {
  final String currentPath;
  final List<LocalFileItem> items;
  final int skippedCount;
  final int filteredBySizeCount;
  final List<String> failedPaths;
  final bool sourceAccessible;
  final bool hasUnscannedDirectories;
  final int minSizeBytes;

  const LocalScanResult({
    required this.currentPath,
    required this.items,
    required this.skippedCount,
    this.filteredBySizeCount = 0,
    this.failedPaths = const [],
    this.sourceAccessible = true,
    this.hasUnscannedDirectories = false,
    this.minSizeBytes = 800 * 1024 * 1024,
  });
}

class LocalFileItem {
  final MediaLocation location;
  String get path => location.value;
  final String name;
  final int size;
  final DateTime modified;
  final bool isDirectory;
  final bool isVideo;
  final String? cover;
  final String? subtitlePath;
  final Duration? duration;
  final int? videoWidth;
  final int? videoHeight;
  final LocalEpisodeInfo? episodeInfo;
  final String? releaseGroup;
  final String? resolution;
  final String? source;
  final String? codec;

  /// 由外部来源核对得到的原名称，用于补充技术标签解析。
  final List<String> originalNames;
  final String? seriesTitleOverride;
  final String? tmdbIdentity;

  LocalFileItem({
    String? path,
    MediaLocation? location,
    required this.name,
    required this.size,
    required this.modified,
    required this.isDirectory,
    required this.isVideo,
    this.cover,
    this.subtitlePath,
    this.duration,
    this.videoWidth,
    this.videoHeight,
    this.episodeInfo,
    this.releaseGroup,
    this.resolution,
    this.source,
    this.codec,
    Iterable<String> originalNames = const <String>[],
    this.seriesTitleOverride,
    this.tmdbIdentity,
  })  : originalNames = List<String>.unmodifiable(originalNames),
        assert(path != null || location != null),
        assert(path == null || location == null),
        location = location ?? MediaLocation.file(path!);

  String get extension {
    final dot = name.lastIndexOf('.');
    return dot >= 0 ? name.substring(dot + 1).toUpperCase() : '';
  }

  String get formattedSize {
    if (isDirectory) return '';
    if (size < 1024) return '$size B';
    if (size < 1024 * 1024) return '${(size / 1024).toStringAsFixed(1)} KB';
    if (size < 1024 * 1024 * 1024) {
      return '${(size / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(size / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
  }

  String get formattedModified {
    String twoDigits(int value) => value.toString().padLeft(2, '0');
    return '${modified.year}-${twoDigits(modified.month)}-${twoDigits(modified.day)}';
  }

  bool get hasSubtitle => subtitlePath != null && subtitlePath!.isNotEmpty;

  bool get hasEpisodeInfo => episodeInfo != null;

  bool get hasMediaInfo {
    return duration != null ||
        ((videoWidth ?? 0) > 0 && (videoHeight ?? 0) > 0);
  }

  String get formattedDuration {
    final value = duration;
    if (value == null || value <= Duration.zero) return '';
    String twoDigits(int value) => value.toString().padLeft(2, '0');
    final hours = value.inHours;
    final minutes = value.inMinutes.remainder(60);
    final seconds = value.inSeconds.remainder(60);
    if (hours > 0) {
      return '$hours:${twoDigits(minutes)}:${twoDigits(seconds)}';
    }
    return '${twoDigits(minutes)}:${twoDigits(seconds)}';
  }

  String get formattedResolution {
    final parsed = resolution;
    if (parsed != null && parsed.isNotEmpty) return parsed;
    final width = videoWidth ?? 0;
    final height = videoHeight ?? 0;
    if (width <= 0 || height <= 0) return '';
    return '${width}x$height';
  }

  LocalFileItem copyWith({
    String? path,
    MediaLocation? location,
    String? name,
    int? size,
    DateTime? modified,
    bool? isDirectory,
    bool? isVideo,
    String? cover,
    String? subtitlePath,
    Duration? duration,
    int? videoWidth,
    int? videoHeight,
    LocalEpisodeInfo? episodeInfo,
    String? releaseGroup,
    String? resolution,
    String? source,
    String? codec,
    Iterable<String>? originalNames,
    String? seriesTitleOverride,
    String? tmdbIdentity,
  }) {
    assert(path == null || location == null);
    return LocalFileItem(
      location: location ?? (path == null ? this.location : null),
      path: path,
      name: name ?? this.name,
      size: size ?? this.size,
      modified: modified ?? this.modified,
      isDirectory: isDirectory ?? this.isDirectory,
      isVideo: isVideo ?? this.isVideo,
      cover: cover ?? this.cover,
      subtitlePath: subtitlePath ?? this.subtitlePath,
      duration: duration ?? this.duration,
      videoWidth: videoWidth ?? this.videoWidth,
      videoHeight: videoHeight ?? this.videoHeight,
      episodeInfo: episodeInfo ?? this.episodeInfo,
      releaseGroup: releaseGroup ?? this.releaseGroup,
      resolution: resolution ?? this.resolution,
      source: source ?? this.source,
      codec: codec ?? this.codec,
      originalNames: originalNames ?? this.originalNames,
      seriesTitleOverride: seriesTitleOverride ?? this.seriesTitleOverride,
      tmdbIdentity: tmdbIdentity ?? this.tmdbIdentity,
    );
  }
}

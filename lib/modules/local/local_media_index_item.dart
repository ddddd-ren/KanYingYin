import 'dart:io';

import 'package:kanyingyin/modules/local/local_episode_info.dart';
import 'package:kanyingyin/modules/local/local_file_item.dart';
import 'package:kanyingyin/modules/local/media_location.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/services/tmdb/tmdb_episode_section.dart';
import 'package:kanyingyin/services/tmdb/tmdb_episode_title_resolver.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_subject.dart';
import 'package:path/path.dart' as p;

class LocalMediaIndexItem {
  static const int pathFingerprintVersion = 2;
  static const int currentDerivedMetadataVersion = 5;
  static const int currentEpisodeRecognitionVersion = 1;

  final MediaLocation location;
  String get path => location.value;
  final String name;
  final MediaLocation parentLocation;
  String get parentPath => parentLocation.value;
  final MediaLocation sourceLocation;
  String get sourcePath => sourceLocation.value;
  final int size;
  final DateTime modified;
  final String? cover;
  final String? subtitlePath;
  final int? durationMillis;
  final int? videoWidth;
  final int? videoHeight;
  final String seriesName;
  final int? seasonNumber;
  final int? episodeNumber;
  final String? episodeTitle;
  final String? releaseGroup;
  final String? resolution;
  final String? source;
  final String? codec;

  /// 由外部来源核对得到的原名称，用于补充技术标签解析。
  // shortcut: 只保存外部已核对的名称，不在扫描时猜测夸克记录；接入可用历史 API 后再自动填充。
  final List<String> originalNames;
  final TmdbMetadata? tmdb;
  final String? tmdbIdentity;
  final bool titleLocked;
  final bool posterLocked;
  final bool overviewLocked;
  final TmdbScrapeStatus scrapeStatus;
  final TmdbMatchOrigin tmdbMatchOrigin;
  final int tmdbRuleVersion;
  final bool manualOverride;

  /// 仅匹配当前文件、明确取消或撤销过的文件，不再参与自动联动。
  final bool episodeLinkDisabled;
  final int episodeRecognitionVersion;

  /// 作品已确认，但当前文件的季集证据不足，展示时保留原名。
  final bool episodeMatchPending;
  final String pathFingerprint;
  final int derivedMetadataVersion;
  final DateTime indexedAt;

  LocalMediaIndexItem({
    String? path,
    MediaLocation? location,
    required this.name,
    String? parentPath,
    MediaLocation? parentLocation,
    String? sourcePath,
    MediaLocation? sourceLocation,
    required this.size,
    required this.modified,
    required this.seriesName,
    required this.indexedAt,
    this.cover,
    this.subtitlePath,
    this.durationMillis,
    this.videoWidth,
    this.videoHeight,
    this.seasonNumber,
    this.episodeNumber,
    this.episodeTitle,
    this.releaseGroup,
    this.resolution,
    this.source,
    this.codec,
    Iterable<String> originalNames = const <String>[],
    this.tmdb,
    this.tmdbIdentity,
    this.titleLocked = false,
    this.posterLocked = false,
    this.overviewLocked = false,
    this.scrapeStatus = TmdbScrapeStatus.none,
    this.tmdbMatchOrigin = TmdbMatchOrigin.legacyUnknown,
    this.tmdbRuleVersion = 0,
    this.manualOverride = false,
    this.episodeLinkDisabled = false,
    this.episodeRecognitionVersion = 0,
    this.episodeMatchPending = false,
    String? pathFingerprint,
    this.derivedMetadataVersion = currentDerivedMetadataVersion,
  })  : originalNames = List<String>.unmodifiable(originalNames),
        assert(path != null || location != null),
        assert(path == null || location == null),
        assert(parentPath != null || parentLocation != null),
        assert(parentPath == null || parentLocation == null),
        assert(sourcePath != null || sourceLocation != null),
        assert(sourcePath == null || sourceLocation == null),
        location = location ?? MediaLocation.file(path!),
        parentLocation = parentLocation ?? MediaLocation.file(parentPath!),
        sourceLocation = sourceLocation ?? MediaLocation.file(sourcePath!),
        pathFingerprint = pathFingerprint ?? '';

  factory LocalMediaIndexItem.fromFile({
    required File file,
    required FileStat stat,
    required String sourcePath,
    String? cover,
    String? subtitlePath,
    LocalEpisodeInfo? episodeInfo,
    Duration? duration,
    int? videoWidth,
    int? videoHeight,
    Iterable<String> originalNames = const <String>[],
    DateTime? indexedAt,
  }) {
    final fileName = p.basename(file.path);
    return LocalMediaIndexItem(
      path: file.path,
      name: fileName,
      parentPath: p.dirname(file.path),
      sourcePath: sourcePath,
      size: stat.size,
      modified: stat.modified,
      cover: cover,
      subtitlePath: subtitlePath,
      durationMillis: duration?.inMilliseconds,
      videoWidth: videoWidth,
      videoHeight: videoHeight,
      seriesName: episodeInfo?.seriesName ?? p.basename(p.dirname(file.path)),
      seasonNumber: episodeInfo?.seasonNumber,
      episodeNumber: episodeInfo?.episodeNumber,
      episodeTitle: episodeInfo?.episodeTitle,
      releaseGroup: episodeInfo?.releaseGroup,
      resolution: episodeInfo?.resolution,
      source: episodeInfo?.source,
      codec: episodeInfo?.codec,
      originalNames: originalNames,
      manualOverride: false,
      pathFingerprint: buildPathFingerprint(file.path, stat),
      derivedMetadataVersion: currentDerivedMetadataVersion,
      indexedAt: indexedAt ?? DateTime.now(),
    );
  }

  factory LocalMediaIndexItem.fromJson(
    Map<String, dynamic> json, {
    TmdbMetadata? sharedTmdb,
  }) {
    MediaLocation readLocation(String key, String legacyKey) {
      final raw = json[key];
      if (raw is Map) {
        return MediaLocation.fromJson(Map<Object?, Object?>.from(raw));
      }
      return MediaLocation.file(json[legacyKey] as String? ?? '');
    }

    final location = readLocation('location', 'path');
    final parentLocation = readLocation('parentLocation', 'parentPath');
    final sourceLocation = readLocation('sourceLocation', 'sourcePath');
    return LocalMediaIndexItem(
      location: location,
      name: json['name'] as String? ?? '',
      parentLocation: parentLocation,
      sourceLocation: sourceLocation,
      size: _asInt(json['size']),
      modified: _dateFromMillis(json['modifiedMillis']),
      cover: _asNullableString(json['cover']),
      subtitlePath: _asNullableString(json['subtitlePath']),
      durationMillis: _asNullableInt(json['durationMillis']),
      videoWidth: _asNullableInt(json['videoWidth']),
      videoHeight: _asNullableInt(json['videoHeight']),
      seriesName: json['seriesName'] as String? ?? '',
      seasonNumber: _asNullableInt(json['seasonNumber']),
      episodeNumber: _asNullableInt(json['episodeNumber']),
      episodeTitle: _asNullableString(json['episodeTitle']),
      releaseGroup: _asNullableString(json['releaseGroup']),
      resolution: _asNullableString(json['resolution']),
      source: _asNullableString(json['source']),
      codec: _asNullableString(json['codec']),
      originalNames: _asStringList(json['originalNames']),
      tmdb: sharedTmdb ?? _parseTmdb(json),
      tmdbIdentity: _asNullableString(json['tmdbIdentity']),
      titleLocked: json['titleLocked'] == true,
      posterLocked: json['posterLocked'] == true,
      overviewLocked: json['overviewLocked'] == true,
      scrapeStatus: _parseScrapeStatus(json['scrapeStatus']),
      tmdbMatchOrigin: _parseTmdbMatchOrigin(json['tmdbMatchOrigin']),
      tmdbRuleVersion: _asInt(json['tmdbRuleVersion']),
      manualOverride: json['manualOverride'] == true,
      episodeLinkDisabled: json['episodeLinkDisabled'] == true,
      episodeRecognitionVersion: _asInt(json['episodeRecognitionVersion']),
      episodeMatchPending: json['episodeMatchPending'] == true,
      pathFingerprint: _asNullableString(json['pathFingerprint']) ??
          _fallbackFingerprint(
            json['path'] as String? ?? '',
            _asInt(json['size']),
            _dateFromMillis(json['modifiedMillis']),
          ),
      derivedMetadataVersion:
          _asInt(json['derivedMetadataVersion'] ?? json['metadataVersion']),
      indexedAt: _dateFromMillis(json['indexedAtMillis']),
    );
  }

  Map<String, dynamic> toJson({bool includeTmdb = true}) {
    return {
      'location': location.toJson(),
      'path': path,
      'name': name,
      'parentLocation': parentLocation.toJson(),
      'parentPath': parentPath,
      'sourceLocation': sourceLocation.toJson(),
      'sourcePath': sourcePath,
      'size': size,
      'modifiedMillis': modified.millisecondsSinceEpoch,
      if (cover != null && cover!.isNotEmpty) 'cover': cover,
      if (subtitlePath != null && subtitlePath!.isNotEmpty)
        'subtitlePath': subtitlePath,
      if (durationMillis != null) 'durationMillis': durationMillis,
      if (videoWidth != null) 'videoWidth': videoWidth,
      if (videoHeight != null) 'videoHeight': videoHeight,
      'seriesName': seriesName,
      if (seasonNumber != null) 'seasonNumber': seasonNumber,
      if (episodeNumber != null) 'episodeNumber': episodeNumber,
      if (episodeTitle != null && episodeTitle!.isNotEmpty)
        'episodeTitle': episodeTitle,
      if (releaseGroup != null && releaseGroup!.isNotEmpty)
        'releaseGroup': releaseGroup,
      if (resolution != null && resolution!.isNotEmpty)
        'resolution': resolution,
      if (source != null && source!.isNotEmpty) 'source': source,
      if (codec != null && codec!.isNotEmpty) 'codec': codec,
      if (originalNames.isNotEmpty) 'originalNames': originalNames,
      if (includeTmdb && tmdb != null) 'tmdb': tmdb!.toJson(),
      if (tmdbIdentity != null && tmdbIdentity!.isNotEmpty)
        'tmdbIdentity': tmdbIdentity,
      if (titleLocked) 'titleLocked': true,
      if (posterLocked) 'posterLocked': true,
      if (overviewLocked) 'overviewLocked': true,
      if (scrapeStatus != TmdbScrapeStatus.none)
        'scrapeStatus': scrapeStatus.name,
      if (tmdbMatchOrigin != TmdbMatchOrigin.legacyUnknown)
        'tmdbMatchOrigin': tmdbMatchOrigin.name,
      if (tmdbRuleVersion > 0) 'tmdbRuleVersion': tmdbRuleVersion,
      if (manualOverride) 'manualOverride': manualOverride,
      if (episodeLinkDisabled) 'episodeLinkDisabled': true,
      if (episodeRecognitionVersion > 0)
        'episodeRecognitionVersion': episodeRecognitionVersion,
      if (episodeMatchPending) 'episodeMatchPending': true,
      'pathFingerprint': pathFingerprint,
      'derivedMetadataVersion': derivedMetadataVersion,
      'indexedAtMillis': indexedAt.millisecondsSinceEpoch,
    };
  }

  String get id => location.isFile ? normalizePath(path) : location.stableId;

  String get episodeSourcePath =>
      location.isFile ? path : p.join(seriesName, name);

  bool get hasCurrentDerivedMetadata =>
      derivedMetadataVersion >= currentDerivedMetadataVersion;

  TmdbEpisodeSection? get episodeSection {
    final metadata = tmdb;
    if (episodeMatchPending ||
        metadata == null ||
        effectiveTmdbIdentity != 'tv:${metadata.id}') {
      return null;
    }
    return TmdbEpisodeSection.displayFor(metadata, seasonNumber, episodeNumber);
  }

  int? get displaySeasonNumber => episodeSection?.seasonHint ?? seasonNumber;
  int? get displayEpisodeNumber =>
      episodeSection?.byEpisode[episodeNumber]?.ordinal ?? episodeNumber;

  String get displayTitle {
    if (episodeMatchPending) return name;
    final info = displayEpisodeInfo;
    final originalTitle = info?.displayTitle ?? name;
    final episodeName = tmdbEpisodeName;
    if (episodeName == null || episodeName.trim().isEmpty) {
      return originalTitle;
    }
    return const TmdbEpisodeTitleResolver().resolve(
      seriesTitle: tmdb?.title,
      seasonNumber: displaySeasonNumber,
      episodeNumber: displayEpisodeNumber,
      episodeName: episodeName,
      originalFileName: originalTitle,
    );
  }

  String get episodeDisplayTitle {
    if (episodeMatchPending) return name;
    final info = displayEpisodeInfo;
    final title = tmdbEpisodeName?.trim();
    if (info == null || title == null || title.isEmpty) {
      return info?.displayTitle ?? name;
    }
    return '${info.episodeLabel}  $title';
  }

  String playbackTitleFor(String sourceTitle) {
    if (episodeMatchPending) return p.basenameWithoutExtension(name);
    return const TmdbEpisodeTitleResolver().resolve(
      seriesTitle: sourceTitle,
      seasonNumber: displaySeasonNumber,
      episodeNumber: displayEpisodeNumber,
      episodeName: tmdbEpisodeName ?? episodeTitle,
      originalFileName: p.basenameWithoutExtension(name),
    );
  }

  /// TMDB 有逐集名称时只改变展示标题，不改变原始文件路径或播放身份。
  String? get tmdbEpisodeName {
    if (episodeMatchPending) return null;
    final metadata = tmdb;
    final seasonNumber = this.seasonNumber;
    final episodeNumber = this.episodeNumber;
    if (metadata == null || seasonNumber == null || episodeNumber == null) {
      return null;
    }
    for (final season in metadata.seasons) {
      if (season.seasonNumber != seasonNumber) continue;
      for (final episode in season.episodes) {
        if (episode.episodeNumber == episodeNumber &&
            episode.name.trim().isNotEmpty) {
          return episode.name;
        }
      }
    }
    return null;
  }

  bool get hasTmdbEpisodeTitle => tmdbEpisodeName != null;

  bool get hasManualTmdbEdits =>
      manualOverride ||
      tmdbMatchOrigin == TmdbMatchOrigin.manual ||
      titleLocked ||
      posterLocked ||
      overviewLocked;

  /// 旧索引的匹配状态、身份和资料可能不齐全，任一存在都应保留原结果。
  bool get canAutoScrapeTmdb =>
      !episodeLinkDisabled &&
      tmdb == null &&
      effectiveTmdbIdentity == null &&
      scrapeStatus != TmdbScrapeStatus.matched &&
      !hasManualTmdbEdits;

  bool get needsTmdbEpisodeHydration {
    final metadata = tmdb;
    if (metadata == null || metadata.mediaType != TmdbMediaType.tv) {
      return false;
    }
    if (metadata.seasons.any((season) => season.needsRetry)) return true;
    if (manualOverride && episodeNumber == null) return false;
    if (episodeNumber == null && seasonNumber != 0) return false;
    if (metadata.seasons.isEmpty) return true;
    if (episodeMatchPending) return false;
    if (seasonNumber == null) return !manualOverride;
    return !hasTmdbEpisodeTitle;
  }

  String get seriesKey {
    final normalizedSeries =
        seriesName.trim().isEmpty ? p.basename(parentPath) : seriesName.trim();
    final season = seasonNumber;
    if (season != null && season >= 0) {
      return '$normalizedSeries#S$season';
    }
    return normalizedSeries;
  }

  LocalEpisodeInfo? get episodeInfo =>
      _episodeInfo(seasonNumber, episodeNumber);

  LocalEpisodeInfo? get displayEpisodeInfo =>
      _episodeInfo(displaySeasonNumber, displayEpisodeNumber);

  LocalEpisodeInfo? _episodeInfo(int? season, int? episode) {
    if (episode == null && season != 0) return null;
    if (episode != null && episode <= 0) return null;
    return LocalEpisodeInfo(
      seriesName: seriesName,
      seasonNumber: season,
      episodeNumber: episode,
      episodeTitle: episodeTitle,
      releaseGroup: releaseGroup,
      resolution: resolution,
      source: source,
      codec: codec,
    );
  }

  String? get effectiveTmdbIdentity {
    final explicit = tmdbIdentity?.trim();
    if (explicit != null && explicit.isNotEmpty) return explicit;
    final metadata = tmdb;
    if (metadata == null || metadata.id <= 0) return null;
    return '${metadata.mediaType.name}:${metadata.id}';
  }

  bool isSameFile(FileStat stat) {
    return size == stat.size &&
        modified.millisecondsSinceEpoch ==
            stat.modified.millisecondsSinceEpoch &&
        pathFingerprint == buildPathFingerprint(path, stat);
  }

  LocalFileItem toFileItem() {
    return LocalFileItem(
      location: location,
      name: name,
      size: size,
      modified: modified,
      isDirectory: false,
      isVideo: true,
      cover: cover,
      subtitlePath: subtitlePath,
      duration: durationMillis == null
          ? null
          : Duration(milliseconds: durationMillis!),
      videoWidth: videoWidth,
      videoHeight: videoHeight,
      episodeInfo: displayEpisodeInfo,
      releaseGroup: releaseGroup,
      resolution: resolution,
      source: source,
      codec: codec,
      originalNames: originalNames,
      tmdbIdentity: effectiveTmdbIdentity,
    );
  }

  LocalMediaIndexItem copyWith({
    String? path,
    MediaLocation? location,
    String? name,
    String? parentPath,
    MediaLocation? parentLocation,
    String? sourcePath,
    MediaLocation? sourceLocation,
    int? size,
    DateTime? modified,
    String? cover,
    String? subtitlePath,
    bool clearSubtitle = false,
    int? durationMillis,
    int? videoWidth,
    int? videoHeight,
    String? seriesName,
    int? seasonNumber,
    int? episodeNumber,
    String? episodeTitle,
    String? releaseGroup,
    String? resolution,
    String? source,
    String? codec,
    Iterable<String>? originalNames,
    TmdbMetadata? tmdb,
    String? tmdbIdentity,
    bool clearTmdb = false,
    bool clearTmdbIdentity = false,
    bool? titleLocked,
    bool? posterLocked,
    bool? overviewLocked,
    TmdbScrapeStatus? scrapeStatus,
    TmdbMatchOrigin? tmdbMatchOrigin,
    int? tmdbRuleVersion,
    bool? manualOverride,
    bool? episodeLinkDisabled,
    int? episodeRecognitionVersion,
    bool? episodeMatchPending,
    String? pathFingerprint,
    int? derivedMetadataVersion,
    DateTime? indexedAt,
  }) {
    assert(path == null || location == null);
    assert(parentPath == null || parentLocation == null);
    assert(sourcePath == null || sourceLocation == null);
    return LocalMediaIndexItem(
      location: location ?? (path == null ? this.location : null),
      path: path,
      name: name ?? this.name,
      parentLocation:
          parentLocation ?? (parentPath == null ? this.parentLocation : null),
      parentPath: parentPath,
      sourceLocation:
          sourceLocation ?? (sourcePath == null ? this.sourceLocation : null),
      sourcePath: sourcePath,
      size: size ?? this.size,
      modified: modified ?? this.modified,
      cover: cover ?? this.cover,
      subtitlePath: clearSubtitle ? null : subtitlePath ?? this.subtitlePath,
      durationMillis: durationMillis ?? this.durationMillis,
      videoWidth: videoWidth ?? this.videoWidth,
      videoHeight: videoHeight ?? this.videoHeight,
      seriesName: seriesName ?? this.seriesName,
      seasonNumber: seasonNumber ?? this.seasonNumber,
      episodeNumber: episodeNumber ?? this.episodeNumber,
      episodeTitle: episodeTitle ?? this.episodeTitle,
      releaseGroup: releaseGroup ?? this.releaseGroup,
      resolution: resolution ?? this.resolution,
      source: source ?? this.source,
      codec: codec ?? this.codec,
      originalNames: originalNames ?? this.originalNames,
      tmdb: clearTmdb ? null : tmdb ?? this.tmdb,
      tmdbIdentity:
          clearTmdbIdentity ? null : tmdbIdentity ?? this.tmdbIdentity,
      titleLocked: titleLocked ?? this.titleLocked,
      posterLocked: posterLocked ?? this.posterLocked,
      overviewLocked: overviewLocked ?? this.overviewLocked,
      scrapeStatus: scrapeStatus ?? this.scrapeStatus,
      tmdbMatchOrigin: tmdbMatchOrigin ?? this.tmdbMatchOrigin,
      tmdbRuleVersion: tmdbRuleVersion ?? this.tmdbRuleVersion,
      manualOverride: manualOverride ?? this.manualOverride,
      episodeLinkDisabled: episodeLinkDisabled ?? this.episodeLinkDisabled,
      episodeRecognitionVersion:
          episodeRecognitionVersion ?? this.episodeRecognitionVersion,
      episodeMatchPending: episodeMatchPending ?? this.episodeMatchPending,
      pathFingerprint: pathFingerprint ?? this.pathFingerprint,
      derivedMetadataVersion:
          derivedMetadataVersion ?? this.derivedMetadataVersion,
      indexedAt: indexedAt ?? this.indexedAt,
    );
  }

  LocalMediaIndexItem withEpisodeMapping({
    required int? seasonNumber,
    required int? episodeNumber,
    required bool manualOverride,
    bool episodeMatchPending = false,
    TmdbMetadata? metadata,
    TmdbMatchOrigin? matchOrigin,
    String? seriesName,
  }) {
    final effectiveMetadata = metadata ?? tmdb;
    return LocalMediaIndexItem(
      location: location,
      name: name,
      parentLocation: parentLocation,
      sourceLocation: sourceLocation,
      size: size,
      modified: modified,
      seriesName: seriesName ?? this.seriesName,
      indexedAt: indexedAt,
      cover: cover,
      subtitlePath: subtitlePath,
      durationMillis: durationMillis,
      videoWidth: videoWidth,
      videoHeight: videoHeight,
      seasonNumber: seasonNumber,
      episodeNumber: episodeNumber,
      episodeTitle: episodeTitle,
      releaseGroup: releaseGroup,
      resolution: resolution,
      source: source,
      codec: codec,
      originalNames: originalNames,
      tmdb: effectiveMetadata,
      tmdbIdentity: metadata == null
          ? tmdbIdentity
          : '${metadata.mediaType.name}:${metadata.id}',
      titleLocked: titleLocked,
      posterLocked: posterLocked,
      overviewLocked: overviewLocked,
      scrapeStatus:
          effectiveMetadata == null ? scrapeStatus : TmdbScrapeStatus.matched,
      tmdbMatchOrigin: matchOrigin ?? tmdbMatchOrigin,
      tmdbRuleVersion:
          metadata == null ? tmdbRuleVersion : currentTmdbRuleVersion,
      manualOverride: manualOverride,
      episodeLinkDisabled: episodeLinkDisabled,
      episodeRecognitionVersion: episodeRecognitionVersion,
      episodeMatchPending: episodeMatchPending,
      pathFingerprint: pathFingerprint,
      derivedMetadataVersion: derivedMetadataVersion,
    );
  }

  static String normalizePath(String path) {
    return p.normalize(path).toLowerCase();
  }

  static String buildPathFingerprint(String path, FileStat stat) {
    return _fallbackFingerprint(path, stat.size, stat.modified);
  }

  static String buildLocationFingerprint({
    required MediaLocation location,
    required String name,
    required int size,
    required DateTime modified,
    String? mimeType,
  }) {
    if (location.isFile) {
      return _fallbackFingerprint(location.value, size, modified);
    }
    return 'v$pathFingerprintVersion|${location.stableId}|${name.toLowerCase()}|$size|${modified.millisecondsSinceEpoch}|${mimeType ?? ''}';
  }

  static String _fallbackFingerprint(String path, int size, DateTime modified) {
    return 'v$pathFingerprintVersion|${normalizePath(path)}|$size|${modified.millisecondsSinceEpoch}';
  }

  static int _asInt(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse(value?.toString() ?? '') ?? 0;
  }

  static int? _asNullableInt(Object? value) {
    if (value == null) return null;
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse(value.toString());
  }

  static String? _asNullableString(Object? value) {
    final text = value?.toString().trim();
    return text == null || text.isEmpty ? null : text;
  }

  static List<String> _asStringList(Object? value) {
    if (value is! List) return const <String>[];
    final result = <String>[];
    for (final item in value.whereType<String>()) {
      final text = item.trim();
      if (text.isNotEmpty && !result.contains(text)) result.add(text);
    }
    return List<String>.unmodifiable(result);
  }

  static DateTime _dateFromMillis(Object? value) {
    final millis = _asInt(value);
    if (millis <= 0) return DateTime.fromMillisecondsSinceEpoch(0);
    return DateTime.fromMillisecondsSinceEpoch(millis);
  }

  static TmdbMetadata? _parseTmdb(Map<String, dynamic> json) {
    final rawTmdb = json['tmdb'];
    if (rawTmdb is Map) {
      try {
        return TmdbMetadata.fromJson(Map<String, dynamic>.from(rawTmdb));
      } on Object {
        return null;
      }
    }
    return null;
  }

  static TmdbScrapeStatus _parseScrapeStatus(Object? value) {
    return TmdbScrapeStatus.values.firstWhere(
      (status) => status.name == value,
      orElse: () => TmdbScrapeStatus.none,
    );
  }

  static TmdbMatchOrigin _parseTmdbMatchOrigin(Object? value) {
    return TmdbMatchOrigin.values.firstWhere(
      (origin) => origin.name == value,
      orElse: () => TmdbMatchOrigin.legacyUnknown,
    );
  }
}

import 'package:kanyingyin/modules/cloud/cloud_file_entry.dart';
import 'package:kanyingyin/modules/cloud/cloud_media_index_item.dart';
import 'package:kanyingyin/modules/media/media_name_analysis.dart';
import 'package:kanyingyin/repositories/cloud_match_write.dart';
import 'package:kanyingyin/services/cloud/cloud_remote_ref.dart';
import 'package:kanyingyin/utils/storage.dart';
import 'package:kanyingyin/utils/library_performance_trace.dart';
import 'package:synchronized/synchronized.dart';

abstract interface class CloudMediaIndexStorage {
  Object get synchronizationIdentity;
  Future<Map<String, Object?>> read();
  Future<void> write(Map<String, Object?> value);
}

class HiveCloudMediaIndexStorage implements CloudMediaIndexStorage {
  static final Object _identity = Object();

  @override
  Object get synchronizationIdentity => _identity;

  @override
  Future<Map<String, Object?>> read() async {
    final value = GStorage.setting.get(
      SettingBoxKey.cloudMediaIndex,
      defaultValue: const <String, Object?>{},
    );
    return value is Map
        ? Map<String, Object?>.from(value)
        : <String, Object?>{};
  }

  @override
  Future<void> write(Map<String, Object?> value) =>
      GStorage.setting.put(SettingBoxKey.cloudMediaIndex, value);
}

class MemoryCloudMediaIndexStorage implements CloudMediaIndexStorage {
  Map<String, Object?> _value = <String, Object?>{};

  @override
  Object get synchronizationIdentity => this;

  @override
  Future<Map<String, Object?>> read() async =>
      Map<String, Object?>.from(_value);

  @override
  Future<void> write(Map<String, Object?> value) async {
    _value = Map<String, Object?>.from(value);
  }
}

class CloudMediaIndexSnapshot {
  const CloudMediaIndexSnapshot({
    required this.items,
    required this.fingerprints,
    required this.directoryEntries,
    required this.indexedRoots,
  });
  final List<CloudMediaIndexItem> items;
  final Map<String, String> fingerprints;
  final Map<String, List<CloudFileEntry>> directoryEntries;
  final List<String> indexedRoots;
}

class CloudMediaIndexRepository {
  static final Expando<Lock> _locks = Expando<Lock>();

  CloudMediaIndexRepository({
    CloudMediaIndexStorage? storage,
    LibraryPerformanceTrace? performanceTrace,
  })  : _storage = storage ?? HiveCloudMediaIndexStorage(),
        _performanceTrace = performanceTrace ?? LibraryPerformanceTrace() {
    final identity = _storage.synchronizationIdentity;
    _lock = _locks[identity] ??= Lock();
  }

  final CloudMediaIndexStorage _storage;
  final LibraryPerformanceTrace _performanceTrace;
  late final Lock _lock;
  Object get coordinationIdentity => _storage.synchronizationIdentity;

  Future<List<CloudMediaIndexItem>> getBySource(String sourceId) async =>
      (await snapshot(sourceId)).items;

  Future<CloudMediaIndexSnapshot> snapshot(String sourceId) async =>
      _performanceTrace.measureAsync(
        LibraryPerformanceStage.cloudIndexRead,
        () async => _snapshotFromData(sourceId, await _storage.read()),
        count: (snapshot) => snapshot.items.length,
      );

  static List<CloudMediaIndexItem> _sourceItems(
    String sourceId,
    Map<String, Object?> data,
  ) {
    final items = <CloudMediaIndexItem>[];
    final rawItems = data['items'];
    if (rawItems is List) {
      for (final raw in rawItems.whereType<Map<Object?, Object?>>()) {
        if (raw['sourceId'] != sourceId) continue;
        try {
          final item = _itemFromJson(Map<String, Object?>.from(raw));
          if (item.sourceId == sourceId) items.add(item);
        } on Object {
          continue;
        }
      }
    }
    return items;
  }

  static CloudMediaIndexSnapshot _snapshotFromData(
    String sourceId,
    Map<String, Object?> data,
  ) {
    final items = _sourceItems(sourceId, data);
    final fingerprints = <String, String>{};
    final rawFingerprints = data['fingerprints'];
    if (rawFingerprints is Map) {
      for (final entry in rawFingerprints.entries) {
        if (entry.key is String && entry.value is String) {
          final key = entry.key as String;
          if (key.startsWith('$sourceId|')) {
            fingerprints[key.substring(sourceId.length + 1)] =
                entry.value as String;
          }
        }
      }
    }
    final directoryEntries = <String, List<CloudFileEntry>>{};
    final rawDirectories = data['directoryEntries'];
    if (rawDirectories is Map) {
      for (final entry in rawDirectories.entries) {
        if (entry.key is! String ||
            !(entry.key as String).startsWith('$sourceId|') ||
            entry.value is! List) {
          continue;
        }
        final children = <CloudFileEntry>[];
        for (final raw in (entry.value as List<Object?>)
            .whereType<Map<Object?, Object?>>()) {
          try {
            children.add(_entryFromJson(Map<String, Object?>.from(raw)));
          } on Object {
            continue;
          }
        }
        directoryEntries[(entry.key as String).substring(sourceId.length + 1)] =
            children;
      }
    }
    final indexedRoots = <String>[];
    final rawIndexedRoots = data['indexedRoots'];
    if (rawIndexedRoots is Map && rawIndexedRoots[sourceId] is List) {
      indexedRoots.addAll(
        (rawIndexedRoots[sourceId] as List).whereType<String>(),
      );
    }
    return CloudMediaIndexSnapshot(
      items: items,
      fingerprints: fingerprints,
      directoryEntries: directoryEntries,
      indexedRoots: indexedRoots,
    );
  }

  Future<CloudMediaIndexSnapshot> removeSource(String sourceId) =>
      _lock.synchronized(() async {
        final data = await _storage.read();
        final removed = _snapshotFromData(sourceId, data);
        final retainedItems = <Object?>[];
        final rawItems = data['items'];
        if (rawItems is List) {
          for (final raw in rawItems) {
            if (raw is Map && raw['sourceId'] == sourceId) continue;
            retainedItems.add(raw);
          }
        }
        final retainedFingerprints = <String, Object?>{};
        final rawFingerprints = data['fingerprints'];
        if (rawFingerprints is Map) {
          for (final entry in rawFingerprints.entries) {
            if (entry.key is String &&
                !(entry.key as String).startsWith('$sourceId|')) {
              retainedFingerprints[entry.key as String] = entry.value;
            }
          }
        }
        final retainedDirectories = <String, Object?>{};
        final rawDirectories = data['directoryEntries'];
        if (rawDirectories is Map) {
          for (final entry in rawDirectories.entries) {
            if (entry.key is String &&
                !(entry.key as String).startsWith('$sourceId|')) {
              retainedDirectories[entry.key as String] = entry.value;
            }
          }
        }
        final retainedIndexedRoots = <String, Object?>{};
        final rawIndexedRoots = data['indexedRoots'];
        if (rawIndexedRoots is Map) {
          for (final entry in rawIndexedRoots.entries) {
            if (entry.key is String && entry.key != sourceId) {
              retainedIndexedRoots[entry.key as String] = entry.value;
            }
          }
        }
        await _storage.write(<String, Object?>{
          ...data,
          'items': retainedItems,
          'fingerprints': retainedFingerprints,
          'directoryEntries': retainedDirectories,
          'indexedRoots': retainedIndexedRoots,
        });
        return removed;
      });

  Future<void> replaceSource(
    String sourceId,
    List<CloudMediaIndexItem> items,
    Map<String, String> fingerprints,
    Map<String, List<CloudFileEntry>> directoryEntries,
    List<String> indexedRoots, {
    List<CloudMediaIndexItem>? scanBaseline,
    Future<Map<String, CloudMediaIndexItem>?> Function(
        List<CloudMediaIndexItem> merged)? resolveScanMatches,
  }) =>
      _lock.synchronized(() async {
        final data = await _storage.read();
        // 扫描可能持续数分钟。提交时重新核对完整匹配资料，包含单独换图或更名。
        final concurrent = <(String, String), CloudMediaIndexItem>{};
        if (scanBaseline != null) {
          final before = {
            for (final item in scanBaseline)
              (item.remoteId, item.remotePath): item,
          };
          for (final item in _sourceItems(sourceId, data)) {
            final key = (item.remoteId, item.remotePath);
            final old = before[key];
            if (old == null ||
                item.hasSavedMatch ||
                !sameItem(old, item)) {
              concurrent[key] = item;
            }
          }
        }
        final retainedItems = <Object?>[];
        final rawItems = data['items'];
        if (rawItems is List) {
          for (final raw in rawItems.whereType<Map<Object?, Object?>>()) {
            if (raw['sourceId'] != sourceId) retainedItems.add(raw);
          }
        }
        final merged = concurrent.isEmpty
            ? items
            : [
                for (final file in items)
                  concurrent[(file.remoteId, file.remotePath)]
                          ?.withScannedFile(file) ??
                      file,
              ];
        // 新文件的映射依赖其他文件。持锁合并最新人工结果后才能判断，避免沿用已撤销的联动。
        final matches = await resolveScanMatches?.call(List.unmodifiable(merged));
        // 查询本地规则期间用户仍可取消扫描，空结果表示整批不写入。
        if (resolveScanMatches != null && matches == null) return;
        for (final file in merged) {
          final next = matches?[file.remotePath] ?? file;
          if (next.sourceId != file.sourceId ||
              next.remoteId != file.remoteId ||
              next.remotePath != file.remotePath) {
            throw StateError('扫描匹配不能改变网盘文件身份');
          }
          retainedItems.add(_itemToJson(
              concurrent.containsKey((file.remoteId, file.remotePath))
                  ? file
                  : next));
        }
        final retainedFingerprints = <String, Object?>{};
        final rawFingerprints = data['fingerprints'];
        if (rawFingerprints is Map) {
          for (final entry in rawFingerprints.entries) {
            if (entry.key is String &&
                !('${entry.key}').startsWith('$sourceId|')) {
              retainedFingerprints[entry.key as String] = entry.value;
            }
          }
        }
        for (final entry in fingerprints.entries) {
          retainedFingerprints['$sourceId|${entry.key}'] = entry.value;
        }
        final retainedDirectories = <String, Object?>{};
        final rawDirectories = data['directoryEntries'];
        if (rawDirectories is Map) {
          for (final entry in rawDirectories.entries) {
            if (entry.key is String &&
                !('${entry.key}').startsWith('$sourceId|')) {
              retainedDirectories[entry.key as String] = entry.value;
            }
          }
        }
        for (final entry in directoryEntries.entries) {
          retainedDirectories['$sourceId|${entry.key}'] =
              entry.value.map(_entryToJson).toList(growable: false);
        }
        final retainedIndexedRoots = <String, Object?>{};
        final rawIndexedRoots = data['indexedRoots'];
        if (rawIndexedRoots is Map) {
          for (final entry in rawIndexedRoots.entries) {
            if (entry.key is String && entry.key != sourceId) {
              retainedIndexedRoots[entry.key as String] = entry.value;
            }
          }
        }
        retainedIndexedRoots[sourceId] = indexedRoots;
        await _storage.write(<String, Object?>{
          'items': retainedItems,
          'fingerprints': retainedFingerprints,
          'directoryEntries': retainedDirectories,
          'indexedRoots': retainedIndexedRoots,
        });
      });

  Future<int> updateMatching(
    String sourceId,
    bool Function(CloudMediaIndexItem item) matches,
    CloudMediaIndexItem Function(CloudMediaIndexItem item) update,
  ) =>
      updateMatchingBatch(sourceId, matches,
          (items) => items.map(update).toList(growable: false));

  /// 在同一把锁内按目录批量判断季集，提交时保留原始文件顺序与身份。
  /// 文件身份校验通过后才保存关联记录，回调内不能再次写入此索引。
  Future<int> updateMatchingBatch(
    String sourceId,
    bool Function(CloudMediaIndexItem item) matches,
    List<CloudMediaIndexItem> Function(List<CloudMediaIndexItem> items)
        update, {
    Future<void> Function()? beforeWrite,
    Future<void> Function(Future<void> Function() commit)? transaction,
  }) =>
      _lock.synchronized(() async {
        final data = await _storage.read();
        final rawItems = data['items'];
        if (rawItems is! List) return 0;
        final selected = <CloudMediaIndexItem>[];
        final positions = <int>[];
        final items = List<Object?>.of(rawItems);
        for (var index = 0; index < items.length; index++) {
          final raw = items[index];
          if (raw is! Map || raw['sourceId'] != sourceId) continue;
          final CloudMediaIndexItem item;
          try {
            item = _itemFromJson(Map<String, Object?>.from(raw));
          } on Object {
            // 损坏的旧索引仍原样保留，业务判断和映射失败则整批取消。
            continue;
          }
          if (matches(item)) {
            selected.add(item);
            positions.add(index);
          }
        }
        if (selected.isEmpty) return 0;
        final updated = update(List.unmodifiable(selected));
        if (updated.length != selected.length) {
          throw StateError('批量更新不能改变网盘索引条数');
        }
        var changed = false;
        for (var i = 0; i < selected.length; i++) {
          final item = selected[i];
          final next = updated[i];
          if (identical(next, item)) continue;
          if (next.sourceId != sourceId ||
              next.remoteId != item.remoteId ||
              next.remotePath != item.remotePath) {
            throw StateError('批量更新不能改变网盘文件身份');
          }
          final position = positions[i];
          final encoded = _itemToJson(next);
          if (!sameCloudValue(items[position], encoded)) {
            items[position] = encoded;
            changed = true;
          }
        }
        if (beforeWrite != null) await beforeWrite();
        // 调用方用命中数确认匹配成功。即使没有写入，也保留原返回语义。
        Future<void> commit() async {
          if (!changed) return;
          await writeCloudMatch(
            read: _storage.read,
            write: _storage.write,
            original: data,
            updated: <String, Object?>{...data, 'items': items},
            commit: transaction == null ? null : () async {},
          );
        }
        if (transaction == null) {
          await commit();
        } else {
          await transaction(commit);
        }
        return selected.length;
      });

  static bool sameItem(CloudMediaIndexItem first, CloudMediaIndexItem second) =>
      identical(first, second) ||
      sameCloudValue(_itemToJson(first), _itemToJson(second));

  static CloudMediaIndexItem _itemFromJson(Map<String, Object?> json) {
    String requiredString(String key) {
      final value = json[key];
      if (value is! String || value.isEmpty) throw const FormatException();
      return value;
    }

    final size = json['size'];
    if (size is! int) throw const FormatException();
    return CloudMediaIndexItem(
      sourceId: requiredString('sourceId'),
      remoteId: requiredString('remoteId'),
      remotePath: requiredString('remotePath'),
      name: requiredString('name'),
      remoteName: json['remoteName'] as String? ?? requiredString('name'),
      displayName: json['displayName'] as String? ?? requiredString('name'),
      workKey: json['workKey'] as String?,
      workRootId: json['workRootId'] as String?,
      workRootPath: json['workRootPath'] as String?,
      size: size,
      modifiedAt: DateTime.tryParse(
          json['modifiedAt'] is String ? json['modifiedAt'] as String : ''),
      seriesName: requiredString('seriesName'),
      seasonNumber:
          json['seasonNumber'] is int ? json['seasonNumber'] as int : null,
      episodeNumber:
          json['episodeNumber'] is int ? json['episodeNumber'] as int : null,
      absoluteEpisodeNumber: json['absoluteEpisodeNumber'] as int?,
      manualEpisodeOverride: json['manualEpisodeOverride'] == true,
      episodeLinkExcluded: json['episodeLinkExcluded'] == true,
      episodeMatchPending: json['episodeMatchPending'] == true,
      mediaType: CloudMediaType.values.firstWhere(
        (value) => value.name == json['mediaType'],
        orElse: () => CloudMediaType.unknown,
      ),
      subtitlePaths: json['subtitlePaths'] is List
          ? (json['subtitlePaths'] as List).whereType<String>().toList()
          : const <String>[],
      subtitleRefs: json['subtitleRefs'] is List
          ? (json['subtitleRefs'] as List)
              .whereType<Map<Object?, Object?>>()
              .map((value) => CloudRemoteRef.fromJson(
                    Map<String, dynamic>.from(value),
                  ))
              .toList(growable: false)
          : const <CloudRemoteRef>[],
      tmdbId: json['tmdbId'] is int ? json['tmdbId'] as int : null,
      tmdbTitle: json['tmdbTitle'] as String?,
      tmdbOriginalTitle: json['tmdbOriginalTitle'] as String?,
      tmdbOverview: json['tmdbOverview'] as String?,
      tmdbRating: json['tmdbRating'] is num
          ? (json['tmdbRating'] as num).toDouble()
          : null,
      tmdbPosterUrl: json['tmdbPosterUrl'] as String?,
      tmdbBackdropUrl: json['tmdbBackdropUrl'] as String?,
      posterCachePath: json['posterCachePath'] as String?,
      tmdbGenres: json['tmdbGenres'] is List
          ? (json['tmdbGenres'] as List)
              .whereType<String>()
              .toList(growable: false)
          : const <String>[],
      recognitionVersion: json['recognitionVersion'] is int
          ? json['recognitionVersion'] as int
          : 0,
      releaseTags: json['releaseTags'] is Map
          ? MediaReleaseTags.fromJson(
              Map<String, Object?>.from(json['releaseTags'] as Map),
            )
          : const MediaReleaseTags(),
    );
  }

  static Map<String, Object?> _itemToJson(CloudMediaIndexItem item) =>
      <String, Object?>{
        'sourceId': item.sourceId,
        'remoteId': item.remoteId,
        'remotePath': item.remotePath,
        'name': item.name,
        'remoteName': item.remoteName,
        'displayName': item.displayName,
        'workKey': item.workKey,
        'workRootId': item.workRootId,
        'workRootPath': item.workRootPath,
        'size': item.size,
        'modifiedAt': item.modifiedAt?.toIso8601String(),
        'seriesName': item.seriesName,
        'seasonNumber': item.seasonNumber,
        'episodeNumber': item.episodeNumber,
        if (item.absoluteEpisodeNumber != null)
          'absoluteEpisodeNumber': item.absoluteEpisodeNumber,
        if (item.manualEpisodeOverride) 'manualEpisodeOverride': true,
        if (item.episodeLinkExcluded) 'episodeLinkExcluded': true,
        if (item.episodeMatchPending) 'episodeMatchPending': true,
        'mediaType': item.mediaType.name,
        'subtitlePaths': item.subtitlePaths,
        'subtitleRefs':
            item.subtitleRefs.map((value) => value.toJson()).toList(),
        'tmdbId': item.tmdbId,
        'tmdbTitle': item.tmdbTitle,
        'tmdbOriginalTitle': item.tmdbOriginalTitle,
        'tmdbOverview': item.tmdbOverview,
        'tmdbRating': item.tmdbRating,
        'tmdbPosterUrl': item.tmdbPosterUrl,
        'tmdbBackdropUrl': item.tmdbBackdropUrl,
        'posterCachePath': item.posterCachePath,
        if (item.tmdbGenres.isNotEmpty) 'tmdbGenres': item.tmdbGenres,
        'recognitionVersion': item.recognitionVersion,
        'releaseTags': item.releaseTags.toJson(),
      };

  static CloudFileEntry _entryFromJson(Map<String, Object?> json) {
    final id = json['id'];
    final remotePath = json['remotePath'];
    final name = json['name'];
    final size = json['size'];
    final isDirectory = json['isDirectory'];
    if (id is! String ||
        remotePath is! String ||
        name is! String ||
        size is! int ||
        isDirectory is! bool) {
      throw const FormatException();
    }
    return CloudFileEntry(
      id: id,
      remotePath: remotePath,
      name: name,
      size: size,
      modifiedAt: DateTime.tryParse(
        json['modifiedAt'] is String ? json['modifiedAt'] as String : '',
      ),
      isDirectory: isDirectory,
    );
  }

  static Map<String, Object?> _entryToJson(CloudFileEntry entry) =>
      <String, Object?>{
        'id': entry.id,
        'remotePath': entry.remotePath,
        'name': entry.name,
        'size': entry.size,
        'modifiedAt': entry.modifiedAt?.toIso8601String(),
        'isDirectory': entry.isDirectory,
      };
}

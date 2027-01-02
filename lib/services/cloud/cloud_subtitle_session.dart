import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:kanyingyin/modules/cloud/cloud_file_entry.dart';
import 'package:kanyingyin/modules/cloud/cloud_source.dart';
import 'package:kanyingyin/repositories/cloud_media_index_repository.dart';
import 'package:kanyingyin/services/cloud/cloud_drive_client.dart';
import 'package:kanyingyin/services/cloud/cloud_remote_ref.dart';
import 'package:kanyingyin/services/cloud/cloud_source_path_scope.dart';
import 'package:kanyingyin/services/cloud/cloud_subtitle_cache.dart';
import 'package:kanyingyin/services/cloud/cloud_subtitle_matcher.dart';
import 'package:kanyingyin/services/cloud/openlist/openlist_client.dart';
import 'package:kanyingyin/services/local_subtitle_matcher.dart';
import 'package:kanyingyin/services/local_video_file_types.dart';
import 'package:path/path.dart' as p;

/// 播放成功后才取目录和下载字幕。每次请求独立持有客户端，避免占用视频连接。
class CloudSubtitleSession {
  CloudSubtitleSession({
    required this.source,
    required this.video,
    required this.createClient,
    required this.cache,
    required this.route,
    this.initial,
    CloudMediaIndexRepository? repository,
  }) : _repository = repository ?? CloudMediaIndexRepository();

  final CloudSource source;
  final CloudRemoteRef video;
  final CloudRemoteRef? initial;
  final String? route;
  final Future<CloudDriveClient> Function() createClient;
  final CloudSubtitleCache cache;
  final CloudMediaIndexRepository _repository;
  final _directories = <String, CloudRemoteRef>{};
  static final _recent = <String, DateTime>{};
  String get directory => p.posix.dirname(video.path);
  String get fileKey => _key('file', video.path);
  String get folderKey => _key('folder', directory);
  String _key(String kind, String path) =>
      'cloudSub.$kind.${sha256.convert(utf8.encode(jsonEncode([
            source.id,
            source.baseUrl,
            path
          ])))}';

  bool allows(String path) =>
      path.startsWith('/') &&
      !path.contains('\\') &&
      p.posix.normalize(path) == path &&
      CloudSourcePathScope.containsSourcePath(source, path);

  CloudRemoteRef? restore(Object? raw) {
    if (raw is! Map || raw['id'] is! String || raw['path'] is! String) {
      return null;
    }
    final path = raw['path'] as String;
    return allows(path)
        ? CloudRemoteRef(id: raw['id'] as String, path: path)
        : null;
  }

  CloudRemoteRef? folder(String path) {
    if (!allows(path)) return null;
    return _directories[path] ??
        source.remoteRoots.where((ref) => ref.path == path).firstOrNull ??
        (source.type == CloudSourceType.openList
            ? CloudRemoteRef(id: path, path: path)
            : null);
  }

  Future<T> _withClient<T>(Future<T> Function(CloudDriveClient) action) async {
    final client = await createClient();
    try {
      return await action(client);
    } finally {
      await client.close();
    }
  }

  Future<List<CloudFileEntry>> browse(CloudRemoteRef dir,
      {bool refresh = false}) async {
    if (!allows(dir.path)) {
      throw const CloudDriveException(CloudDriveErrorType.permission);
    }
    return _withClient((client) async {
      final now = DateTime.now();
      _recent.removeWhere((_, date) => !date.isAfter(now));
      final key = _key('refresh', dir.path);
      late List<CloudFileEntry> entries;
      if (client is OpenListClient && refresh && !_recent.containsKey(key)) {
        _recent[key] = now.add(const Duration(seconds: 30));
        try {
          entries = await client.listDirectory(dir, refresh: true);
        } on CloudDriveException catch (error) {
          if (error.type != CloudDriveErrorType.permission) rethrow;
          entries = await client.listDirectory(dir);
        }
      } else {
        entries = await client.listDirectory(dir);
      }
      final children = entries
          .where((entry) =>
              allows(entry.remotePath) &&
              p.posix.dirname(entry.remotePath) == dir.path &&
              entry.name == p.posix.basename(entry.remotePath))
          .toList();
      for (final entry in children.where((e) => e.isDirectory)) {
        _directories[entry.remotePath] = ref(entry);
      }
      return children;
    });
  }

  static CloudRemoteRef ref(CloudFileEntry file) =>
      CloudRemoteRef(id: file.id, path: file.remotePath);

  Future<List<CloudRemoteRef>> discover({
    CloudRemoteRef? preferred,
    CloudRemoteRef? linked,
    bool refresh = false,
  }) async {
    if (!allows(video.path)) return const [];
    final scope = CloudSubtitleIndex.scopeFor(source, directory);
    final candidates = <String, CloudRemoteRef>{};
    void add(CloudRemoteRef? item) {
      if (item != null &&
          allows(item.path) &&
          LocalSubtitleMatcher.isSupportedSubtitlePath(item.path)) {
        candidates[item.path] = item;
      }
    }

    add(preferred);
    add(initial);
    try {
      final snapshot = await _repository.snapshot(source.id);
      for (final ancestor in scope.directories) {
        final parent = p.posix.dirname(ancestor);
        if (parent == ancestor || !allows(parent)) continue;
        final entry = snapshot.directoryEntries[parent]
            ?.where((e) => e.isDirectory && e.remotePath == ancestor)
            .firstOrNull;
        if (entry != null) {
          _directories[ancestor] = ref(entry);
        }
      }
      for (final item in snapshot.items) {
        if (item.remotePath != video.path) continue;
        for (final sub in item.subtitleRefs) {
          add(sub);
        }
        break;
      }
    } on Object {
      // 媒体库未建立时仍可直接从资源页播放。
    }
    final dir = folder(directory);
    if (dir == null ||
        (!refresh &&
            linked == null &&
            ((route == null && !scope.isDisc) || candidates.isNotEmpty))) {
      return candidates.values.toList();
    }
    try {
      final visited = <String, Future<List<CloudFileEntry>>>{};
      Future<List<CloudFileEntry>> read(CloudRemoteRef folder) =>
          visited.putIfAbsent(folder.path,
              () => browse(folder, refresh: refresh || candidates.isEmpty));
      final entries = await read(dir);
      final videos = entries
          .where(
              (e) => !e.isDirectory && LocalVideoFileTypes.isVideoPath(e.name))
          .toList();
      final ids = {for (final item in videos) item.remotePath: item.id};
      if (!ids.containsKey(video.path) ||
          (source.type != CloudSourceType.openList &&
              ids[video.path] != video.id)) {
        return candidates.values.toList();
      }
      final subs = CloudSubtitleIndex();
      var complete = true;
      Future<List<CloudFileEntry>> readOptional(CloudRemoteRef? folder) async {
        if (folder == null) {
          complete = false;
          return const [];
        }
        try {
          return await read(folder);
        } on CloudDriveException catch (error) {
          if (error.type == CloudDriveErrorType.rateLimited) rethrow;
        } on Object {
          // 上级或某个字幕文件夹不可读时，保留其余可用结果及旧索引。
        }
        complete = false;
        return const [];
      }

      for (final path in scope.directories) {
        final children =
            path == directory ? entries : await readOptional(folder(path));
        for (final child in children) {
          if (!child.isDirectory) {
            subs.add(child);
          } else if (CloudSubtitleMatcher.isFolder(child.name)) {
            (await readOptional(ref(child))).forEach(subs.add);
          }
        }
      }
      final standard = subs.matcher(videos, scope);
      final linkedMatcher = linked == null
          ? null
          : CloudSubtitleMatcher(videos, await read(linked),
              linkedFolder: true);
      final matches = <String, List<CloudRemoteRef>>{};
      for (final item in videos) {
        final found = <CloudRemoteRef>{
          ...?linkedMatcher?.match(item.remotePath),
          ...?standard?.match(item.remotePath),
        };
        matches[item.remotePath] = found.toList();
      }
      final fallback =
          complete ? const <CloudRemoteRef>[] : candidates.values.toList();
      candidates.clear();
      add(preferred);
      for (final sub in matches[video.path]!) {
        add(sub);
      }
      for (final sub in fallback) {
        candidates.putIfAbsent(sub.path, () => sub);
      }
      if (complete) {
        // 仅替换本目录的字幕字段，保留同期写入的手动刮削和其他来源。
        await _repository.updateMatching(
            source.id,
            (item) => ids[item.remotePath] == item.remoteId,
            (item) => item.copyWith(subtitleRefs: matches[item.remotePath]));
      }
    } on Object {
      if (refresh) rethrow;
    }
    return candidates.values.toList();
  }

  Future<String?> download(CloudRemoteRef sub) async {
    if (!allows(sub.path) ||
        !LocalSubtitleMatcher.isSupportedSubtitlePath(sub.path)) {
      return null;
    }
    return _withClient((client) async {
      final file = await client.getFile(sub);
      if (file.remotePath != sub.path ||
          file.name != p.posix.basename(sub.path)) {
        return null;
      }
      return cache.cacheBeforePlayback(
          sourceId: source.id,
          subtitle: file,
          client: client,
          sourceType: source.type,
          openListBaseUrl:
              source.type == CloudSourceType.openList ? source.baseUrl : null,
          allowSelfSigned: source.allowSelfSignedCertificate);
    });
  }
}

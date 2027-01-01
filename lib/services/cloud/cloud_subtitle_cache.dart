import 'dart:io';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:kanyingyin/modules/cloud/cloud_file_entry.dart';
import 'package:kanyingyin/modules/cloud/cloud_source.dart';
import 'package:kanyingyin/services/cloud/baidu/baidu_request_policy.dart';
import 'package:kanyingyin/services/cloud/cloud_cache_directories.dart';
import 'package:kanyingyin/services/cloud/cloud_drive_client.dart';
import 'package:kanyingyin/services/cloud/cloud_playback_transport.dart';
import 'package:kanyingyin/services/cloud/cloud_remote_ref.dart';
import 'package:kanyingyin/services/cloud/openlist_address.dart';
import 'package:kanyingyin/services/cloud/quark/quark_request_policy.dart';
import 'package:kanyingyin/services/cloud/xunlei/xunlei_request_policy.dart';
import 'package:kanyingyin/services/local_subtitle_matcher.dart';
import 'package:path/path.dart' as p;

typedef CloudResourceDownloader = Future<List<int>> Function(
  CloudPlaybackResource resource,
);

class CloudSubtitleCache {
  static final Map<String, Future<String?>> _inFlight =
      <String, Future<String?>>{};

  CloudSubtitleCache(
      {Directory? cacheRoot, CloudResourceDownloader? downloader})
      : _cacheRoot = cacheRoot,
        _downloader = downloader;

  static const int maxSubtitleSizeBytes = 20 * 1024 * 1024;
  static const int maxSupSizeBytes = 200 << 20;
  static int limit(String name) => p.extension(name).toLowerCase() == '.sup'
      ? maxSupSizeBytes
      : maxSubtitleSizeBytes;
  final Directory? _cacheRoot;
  final CloudResourceDownloader? _downloader;

  Future<String?> cacheBeforePlayback({
    required String sourceId,
    required CloudFileEntry subtitle,
    required CloudDriveClient client,
    CloudSourceType? sourceType,
    String? openListBaseUrl,
    bool allowSelfSigned = false,
  }) async {
    if (subtitle.isDirectory ||
        subtitle.size > limit(subtitle.name) ||
        !LocalSubtitleMatcher.isSupportedSubtitlePath(subtitle.name)) {
      return null;
    }
    final root = _cacheRoot ?? await defaultCloudCacheRoot();
    final cacheKey = _stableSegment(jsonEncode(<String, Object?>{
      'sourceId': sourceId,
      'stableId': subtitle.id,
      'remotePath': subtitle.remotePath,
      'modifiedAt': subtitle.modifiedAt?.toUtc().toIso8601String(),
      'size': subtitle.size,
    }));
    final extension = p.extension(subtitle.name).toLowerCase();
    final directory = CloudCacheDirectories.subtitleSource(root, sourceId);
    final sourceLease = CloudCacheOperationCoordinator.tryBegin(directory);
    if (sourceLease == null) return null;
    final file = File(p.join(directory.path, '$cacheKey$extension'));
    final flightKey = p.normalize(file.absolute.path).toLowerCase();
    final existing = _inFlight[flightKey];
    try {
      if (existing != null) return await existing;
      final operation = _downloadAtomically(
        directory: directory,
        file: file,
        subtitle: subtitle,
        client: client,
        sourceType: sourceType,
        openListBaseUrl: openListBaseUrl,
        allowSelfSigned: allowSelfSigned,
        isCurrent: () => sourceLease.isCurrent,
      );
      _inFlight[flightKey] = operation;
      try {
        return await operation;
      } finally {
        if (identical(_inFlight[flightKey], operation)) {
          _inFlight.remove(flightKey);
        }
      }
    } finally {
      sourceLease.release();
    }
  }

  Future<String?> _downloadAtomically({
    required Directory directory,
    required File file,
    required CloudFileEntry subtitle,
    required CloudDriveClient client,
    required CloudSourceType? sourceType,
    required String? openListBaseUrl,
    required bool allowSelfSigned,
    required bool Function() isCurrent,
  }) async {
    final temporary = File('${file.path}.download');
    final binary = file.path.endsWith('.sup');
    final maximum = limit(subtitle.name);
    try {
      if (!isCurrent()) return null;
      await directory.create(recursive: true);
      if (!isCurrent()) return null;
      if (await file.exists()) {
        final length = await file.length();
        if (length == 0 || length > maximum) return null;
        if (!binary) await _normalizeText(file);
        await file.setLastModified(DateTime.now());
        return file.path;
      }
      final resource = await client.resolvePlayback(CloudRemoteRef(
        id: subtitle.id,
        path: subtitle.remotePath,
      ));
      if (await temporary.exists()) await temporary.delete();
      if (_downloader case final download?) {
        final bytes = await download(resource);
        if (bytes.isEmpty || bytes.length > maximum || !isCurrent()) {
          return null;
        }
        await temporary.writeAsBytes(bytes, flush: true);
      } else {
        await _download(resource, temporary, maximum, isCurrent, sourceType,
            openListBaseUrl, allowSelfSigned);
        if (subtitle.size > 0 && await temporary.length() != subtitle.size) {
          return null;
        }
      }
      if (!binary) await _normalizeText(temporary);
      if (!isCurrent()) return null;
      await temporary.rename(file.path);
      return file.path;
    } on Object {
      return null;
    } finally {
      try {
        if (await temporary.exists()) await temporary.delete();
      } on Object {
        // 临时文件清理失败不影响播放回退。
      }
    }
  }

  static Future<void> _normalizeText(File file) async {
    final bytes = await file.readAsBytes();
    final normalized = _normalizeRepeatedUtf8Bom(bytes);
    if (!identical(bytes, normalized)) {
      await file.writeAsBytes(normalized, flush: true);
    }
  }

  static Future<void> _download(
      CloudPlaybackResource resource,
      File target,
      int maximum,
      bool Function() current,
      CloudSourceType? sourceType,
      String? base,
      bool selfSigned) async {
    const timeout = Duration(seconds: 20);
    final original = resource.uri;
    final restricted = resource.transport == CloudPlaybackTransport.rangeRelay;
    final proxy = base != null && OpenListAddress.isProxyUrl(base, original);
    bool allowed(Uri uri, int hop) {
      if (!restricted) return uri.origin == original.origin;
      return switch (sourceType) {
        CloudSourceType.quark =>
          const QuarkRequestPolicy().isTrustedOriginalDownloadUri(uri),
        CloudSourceType.baidu => hop == 0
            ? const BaiduRequestPolicy().isOfficialDownloadUri(uri)
            : const BaiduRequestPolicy().isSafeDownloadRedirectUri(uri),
        CloudSourceType.xunlei =>
          const XunleiRequestPolicy().isTrustedDownloadUri(uri),
        _ => proxy
            ? OpenListAddress.isProxyUrl(base, uri)
            : isTrusted115Download(uri),
      };
    }

    final http = (proxy && selfSigned
        ? OpenListAddress.createHttpClient(base, allowSelfSigned: true)
        : HttpClient())
      ..connectionTimeout = timeout
      ..autoUncompress = false;
    if (resource.networkRoute == PlaybackNetworkRoute.direct) {
      http.findProxy = (_) => 'DIRECT';
    }
    try {
      var uri = original;
      for (var hop = 0; hop <= 5; hop++) {
        if (!current() ||
            uri.userInfo.isNotEmpty ||
            !uri.hasAuthority ||
            !const {'http', 'https'}.contains(uri.scheme) ||
            !allowed(uri, hop)) {
          throw const HttpException('字幕下载地址无效');
        }
        final request = await http.getUrl(uri).timeout(timeout);
        request.followRedirects = false;
        for (final entry in resource.headers.entries) {
          if (entry.key.toLowerCase() == HttpHeaders.userAgentHeader ||
              (uri.origin == original.origin &&
                  (!restricted || sourceType == CloudSourceType.quark))) {
            request.headers.set(entry.key, entry.value);
          }
        }
        request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
        final response = await request.close().timeout(timeout);
        if (response.isRedirect) {
          final location = response.headers.value(HttpHeaders.locationHeader);
          if (location == null) break;
          (await response.detachSocket()).destroy();
          uri = uri.resolve(location);
          continue;
        }
        if (response.statusCode != HttpStatus.ok ||
            response.contentLength > maximum) {
          break;
        }
        var length = 0;
        final sink = target.openWrite();
        try {
          await sink.addStream(response.timeout(timeout).map((chunk) {
            length += chunk.length;
            if (!current() || length > maximum) {
              throw const HttpException('字幕下载已中止');
            }
            return chunk;
          }));
          if (length > 0) return;
        } finally {
          await sink.close();
        }
        break;
      }
      throw const HttpException('字幕下载未完成');
    } finally {
      http.close(force: true);
    }
  }

  Future<int> cleanExpired({
    DateTime? now,
    Duration maxAge = const Duration(days: 30),
  }) async {
    final root = _cacheRoot ?? await defaultCloudCacheRoot();
    final directory = CloudCacheDirectories.subtitleRoot(root);
    if (!await directory.exists()) return 0;
    final cutoff = (now ?? DateTime.now()).subtract(maxAge);
    var removed = 0;
    await for (final entity
        in directory.list(recursive: true, followLinks: false)) {
      if (entity is! File) continue;
      try {
        final stat = await entity.stat();
        if (stat.modified.isBefore(cutoff)) {
          await entity.delete();
          removed++;
        }
      } on Object {
        continue;
      }
    }
    return removed;
  }

  Future<void> clearSource(String sourceId) async {
    final root = _cacheRoot ?? await defaultCloudCacheRoot();
    await clearSourceFromRoot(cacheRoot: root, sourceId: sourceId);
  }

  Future<void> removeSource(String sourceId) => clearSource(sourceId);

  static Future<void> removeSourceFromRoot({
    required Directory cacheRoot,
    required String sourceId,
  }) =>
      clearSourceFromRoot(cacheRoot: cacheRoot, sourceId: sourceId);

  static Future<void> clearSourceFromRoot({
    required Directory cacheRoot,
    required String sourceId,
  }) =>
      CloudCacheOperationCoordinator.clearSource(
        CloudCacheDirectories.subtitleSource(cacheRoot, sourceId),
      );

  static String _stableSegment(String value) =>
      sha256.convert(utf8.encode(value)).toString();

  static List<int> _normalizeRepeatedUtf8Bom(List<int> bytes) {
    const bom = <int>[0xEF, 0xBB, 0xBF];
    var offset = 0;
    while (offset + bom.length <= bytes.length &&
        bytes[offset] == bom[0] &&
        bytes[offset + 1] == bom[1] &&
        bytes[offset + 2] == bom[2]) {
      offset += bom.length;
    }
    if (offset <= bom.length) return bytes;
    return <int>[...bom, ...bytes.sublist(offset)];
  }
}

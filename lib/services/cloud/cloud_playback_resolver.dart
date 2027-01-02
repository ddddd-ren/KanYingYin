import 'dart:async';
import 'dart:io';

import 'package:kanyingyin/modules/cloud/cloud_source.dart';
import 'package:kanyingyin/repositories/cloud_source_repository.dart';
import 'package:kanyingyin/services/cloud/cloud_credential_store.dart';
import 'package:kanyingyin/services/cloud/cloud_background_work.dart';
import 'package:kanyingyin/services/cloud/cloud_drive_client.dart';
import 'package:kanyingyin/services/cloud/cloud_playback_transport.dart';
import 'package:kanyingyin/services/cloud/cloud_subtitle_cache.dart';
import 'package:kanyingyin/services/cloud/cloud_subtitle_session.dart';
import 'package:kanyingyin/services/cloud/cloud_remote_ref.dart';
import 'package:kanyingyin/services/cloud/cloud_provider_registry.dart';
import 'package:kanyingyin/services/cloud/openlist_address.dart';
import 'package:kanyingyin/services/cloud/cloud_source_badge.dart';
import 'package:kanyingyin/services/cloud/range/cloud_range_relay_service.dart';
import 'package:kanyingyin/services/cloud/range/cloud_range_remote_reader.dart';
import 'package:kanyingyin/services/cloud/quark/quark_request_policy.dart';
import 'package:kanyingyin/utils/logger.dart';
import 'package:path/path.dart' as p;

typedef CloudPlaybackClientFactory = CloudDriveClient Function(
  CloudSource source,
  CloudCredentialStore credentialStore,
  bool allowSelfSignedCertificate,
);

typedef CloudPlaybackInitializer = Future<CloudResolvedPlayback> Function(
  CloudPlaybackTarget target, {
  CloudPlaybackRequestToken? requestToken,
});

class CloudPlaybackTarget {
  const CloudPlaybackTarget({
    required this.sourceId,
    this.remoteId = '',
    required this.remotePath,
    required this.stableId,
    required this.title,
    this.episodeNumber,
    this.subtitleRemotePath,
    this.subtitleRemoteId,
    this.posterUrl,
    this.posterCachePath,
    this.size,
    this.modifiedAt,
  });

  final String sourceId;
  final String remoteId;
  final String remotePath;
  final String stableId;
  final String title;
  final int? episodeNumber;
  final String? subtitleRemotePath;
  final String? subtitleRemoteId;
  final String? posterUrl;
  final String? posterCachePath;
  final int? size;
  final DateTime? modifiedAt;

  String get subtitleOffsetKey => cloudSubtitleOffsetKey(sourceId, remotePath);

  String? get subtitleDisplayName {
    final path = subtitleRemotePath?.trim();
    if (path == null || path.isEmpty) return null;
    final name = p.posix.basename(path.replaceAll('\\', '/')).trim();
    return name.isEmpty ? null : name;
  }
}

class CloudResolvedPlayback {
  const CloudResolvedPlayback({
    required this.target,
    required this.videoUrl,
    required this.httpHeaders,
    this.subtitlePath,
    this.cloudSubtitles,
    this.networkRoute = PlaybackNetworkRoute.inheritProxy,
    this.cloudProviderName,
    this.transport = CloudPlaybackTransport.direct,
    this.lease,
    this.totalBytes,
  });

  final CloudPlaybackTarget target;
  final String videoUrl;
  final Map<String, String> httpHeaders;
  final String? subtitlePath;
  final CloudSubtitleSession? cloudSubtitles;
  final PlaybackNetworkRoute networkRoute;
  final String? cloudProviderName;
  final CloudPlaybackTransport transport;
  final CloudPlaybackLease? lease;
  final int? totalBytes;
}

class CloudPlaybackHttpException implements Exception {
  const CloudPlaybackHttpException(this.statusCode);

  final int statusCode;
}

/// 不展示上游异常文本，避免输出临时签名、用户目录和账号信息。
String cloudPlaybackErrorMessage(Object error) => switch (error) {
      CloudPlaybackCancelled() ||
      CloudDriveException(type: CloudDriveErrorType.cancelled) =>
        '已取消播放',
      CloudDriveException(
        addressIssue: CloudPlaybackAddressIssue.missingLink
      ) =>
        'OpenList 未返回播放直链，请检查挂载目录的下载或代理设置',
      CloudDriveException(
        addressIssue: CloudPlaybackAddressIssue.malformedLink
      ) =>
        'OpenList 返回的直链格式无效，请检查服务地址和挂载设置',
      CloudDriveException(
        addressIssue: CloudPlaybackAddressIssue.unsupportedProtocol
      ) =>
        'OpenList 直链协议不支持，请使用 HTTP 或 HTTPS 播放地址',
      CloudDriveException(
        addressIssue: CloudPlaybackAddressIssue.unsupported115Source
      ) =>
        '当前 OpenList 服务地址不支持 115 取链，请检查来源设置',
      CloudDriveException(
        addressIssue: CloudPlaybackAddressIssue.unsupported115Download
      ) =>
        'OpenList 返回的 115 下载地址不受支持，请检查 115 挂载或同源代理设置',
      CloudDriveException(
        type: CloudDriveErrorType.authentication ||
            CloudDriveErrorType.invalidPassword ||
            CloudDriveErrorType.verificationRequired
      ) =>
        '网盘授权已失效，请在网盘设置中重新登录',
      CloudDriveException(type: CloudDriveErrorType.permission) =>
        '当前账号没有读取权限，请检查网盘或挂载目录权限',
      CloudDriveException(type: CloudDriveErrorType.rateLimited) ||
      CloudPlaybackHttpException(statusCode: 429) =>
        '网盘请求过于频繁，请稍后重试',
      CloudDriveException(type: CloudDriveErrorType.expiredLink) ||
      CloudRangeRemoteAuthenticationException() ||
      CloudPlaybackHttpException(statusCode: 401 || 403 || 410 || 412) =>
        '播放链接已失效，请重新点播。若仍失败，请检查网盘授权',
      CloudDriveException(type: CloudDriveErrorType.notFound) =>
        '未找到网盘文件，请刷新目录后重试',
      CloudDriveException(
        type: CloudDriveErrorType.incompatible ||
            CloudDriveErrorType.invalidAddress
      ) ||
      CloudRangeRemoteProtocolException(untrustedAddress: true) =>
        '当前播放地址暂不支持，请检查网盘直链或更新看影音',
      CloudDriveException(type: CloudDriveErrorType.timeout) ||
      CloudRangeRemoteTransportException(timedOut: true) ||
      TimeoutException() =>
        '网盘连接超时，请检查网络或切换线路后重试',
      CloudDriveException(type: CloudDriveErrorType.network) ||
      CloudRangeRemoteTransportException() ||
      SocketException() =>
        '无法连接网盘，请检查网络或 OpenList 服务',
      CloudDriveException(type: CloudDriveErrorType.certificate) ||
      HandshakeException() =>
        '无法验证播放服务的安全证书，请检查连接设置',
      CloudRangeRemoteProtocolException() => '视频分段读取异常，请检查线路是否支持分段读取或切换来源',
      _ => '网盘视频加载失败，请稍后重试或切换来源',
    };

String cloudPlaybackErrorDetails(Object error) {
  final host = error is CloudDriveException ? error.downloadHost : null;
  // 只记录公开 CDN 域名，其他来源的主机和所有路径、查询参数均不写入日志。
  final publicHost = host != null &&
      RegExp(r'^(?:[a-z0-9-]{1,63}\.)?115cdn\.(?:net|com)$').hasMatch(host);
  return 'errorType=${error.runtimeType}'
      '${error is CloudDriveException ? ' reason=${error.type.name}' : ''}'
      '${error is CloudDriveException && error.addressIssue != null ? ' addressIssue=${error.addressIssue!.name}' : ''}'
      '${publicHost ? ' host=$host' : ''}';
}

bool shouldRefreshCloudLink(Object error) {
  if (error is CloudPlaybackHttpException) {
    return error.statusCode == 401 ||
        error.statusCode == 403 ||
        error.statusCode == 410 ||
        error.statusCode == 412;
  }
  if (error is String) {
    final decoderFailure = RegExp(
      r'\b(?:codec|decoder|decoding)\b',
      caseSensitive: false,
    ).hasMatch(error);
    return RegExp(
          r'\b(?:http status|http error|status code)\s*[:=]?\s*(?:401|403|410|412)\b',
          caseSensitive: false,
        ).hasMatch(error) ||
        (!decoderFailure &&
            RegExp(
              r'\bfailed to open\b',
              caseSensitive: false,
            ).hasMatch(error)) ||
        RegExp(
          r'\b(?:expiredlink|expired link|signature expired)\b',
          caseSensitive: false,
        ).hasMatch(error);
  }
  return error is CloudDriveException &&
      (error.type == CloudDriveErrorType.authentication ||
          error.type == CloudDriveErrorType.permission ||
          error.type == CloudDriveErrorType.expiredLink);
}

class CloudLinkRefreshGuard {
  bool _used = false;

  bool tryAcquire(Object error) {
    if (_used || !shouldRefreshCloudLink(error)) return false;
    _used = true;
    return true;
  }

  void reset() => _used = false;
}

class CloudPlaybackSessionToken {
  const CloudPlaybackSessionToken(this.generation);
  final int generation;
}

class CloudPlaybackRequestToken {
  CloudPlaybackRequestToken(this.sessionGeneration, this.requestId);
  final int sessionGeneration;
  final int requestId;

  // 只登记取链和探测期间的资源，已交接给播放器的租约由播放器释放。
  final _pending = <Future<void> Function()>{};
  bool _cancelled = false;
  bool get isCancelled => _cancelled;

  void _throwIfCancelled() {
    if (_cancelled) throw const CloudPlaybackCancelled();
  }

  void _cancel() {
    if (_cancelled) return;
    _cancelled = true;
    for (final close in _pending) {
      Future<void>.sync(close).ignore();
    }
    _pending.clear();
  }
}

class CloudPlaybackOperationCoordinator {
  int _sessionGeneration = 0;
  int _requestId = 0;
  CloudPlaybackRequestToken? _current;

  void cancelRequest() {
    _current?._cancel();
    _current = null;
  }

  CloudPlaybackSessionToken beginSession() {
    cancelRequest();
    _sessionGeneration++;
    _requestId = 0;
    return CloudPlaybackSessionToken(_sessionGeneration);
  }

  CloudPlaybackRequestToken beginRequest(CloudPlaybackSessionToken session) {
    if (session.generation != _sessionGeneration) {
      return CloudPlaybackRequestToken(session.generation, -1).._cancel();
    }
    cancelRequest();
    return _current =
        CloudPlaybackRequestToken(session.generation, ++_requestId);
  }

  bool isCurrent(CloudPlaybackRequestToken request) =>
      identical(_current, request) && !request.isCancelled;
}

class CloudPlaybackNavigationCoordinator {
  int _generation = 0;
  bool _busy = false;

  int? tryBegin() {
    if (_busy) return null;
    _busy = true;
    return ++_generation;
  }

  bool isCurrent(int generation) => _busy && generation == _generation;

  void invalidate() {
    _generation++;
    _busy = false;
  }

  void finish(int generation) {
    if (generation == _generation) _busy = false;
  }
}

class PlayerMediaToken {
  const PlayerMediaToken(this.generation, this.stableKey);
  final int generation;
  final String? stableKey;
}

class PlayerLifecycleToken {
  const PlayerLifecycleToken(this.generation);
  final int generation;
}

class PlayerLifecycleCoordinator {
  int _generation = 0;
  bool _active = false;

  PlayerLifecycleToken activate() {
    _active = true;
    return PlayerLifecycleToken(++_generation);
  }

  void invalidate() {
    _active = false;
    _generation++;
  }

  bool isCurrent(PlayerLifecycleToken token) =>
      _active && token.generation == _generation;
}

class PlayerMediaOperationCoordinator {
  int _generation = 0;
  bool _refreshing = false;
  final CloudLinkRefreshGuard _refreshGuard = CloudLinkRefreshGuard();

  PlayerMediaToken beginMedia(
    String? stableKey, {
    bool preserveRefreshState = false,
  }) {
    _generation++;
    if (!preserveRefreshState) {
      _refreshing = false;
      _refreshGuard.reset();
    }
    return PlayerMediaToken(_generation, stableKey);
  }

  bool isCurrent(PlayerMediaToken token) => token.generation == _generation;

  void invalidate() {
    _generation++;
    _refreshing = false;
  }

  bool tryBeginRefresh(PlayerMediaToken token, Object error) {
    if (!isCurrent(token) || _refreshing) return false;
    if (!_refreshGuard.tryAcquire(error)) return false;
    _refreshing = true;
    return true;
  }

  void finishRefresh(PlayerMediaToken token) {
    if (isCurrent(token)) _refreshing = false;
  }
}

String sanitizeMediaDescription(
  String value, {
  required bool isLocalPlayback,
}) {
  if (isLocalPlayback) {
    final normalized = value.replaceAll('\\', '/');
    final name = p.posix.basename(normalized);
    return name.isEmpty ? '本地文件' : name;
  }
  final uri = Uri.tryParse(value);
  if (uri == null || !uri.hasScheme || uri.host.isEmpty) return '远程媒体';
  final port = uri.hasPort ? ':${uri.port}' : '';
  return '${uri.scheme}://${uri.host}$port';
}

final RegExp _remoteMediaUriPattern = RegExp(
  "(?:https?|ftp|rtsp|rtmp)://[^\\s<>\\[\\]{}()\"']+",
  caseSensitive: false,
);

String sanitizeMediaDiagnosticText(
  String value, {
  required bool isLocalPlayback,
}) {
  if (isLocalPlayback) return value;
  return value.replaceAllMapped(_remoteMediaUriPattern, (match) {
    return sanitizeMediaDescription(
      match.group(0)!,
      isLocalPlayback: false,
    );
  });
}

String cloudSubtitleOffsetKey(String sourceId, String remotePath) {
  final normalized =
      p.posix.normalize(remotePath.replaceAll('\\', '/')).toLowerCase();
  return 'cloud:$sourceId:$normalized';
}

enum OpenListPlaybackRoute { direct, proxy }

class CloudPlaybackCancelled implements Exception {
  const CloudPlaybackCancelled();
  @override
  String toString() => '已取消播放';
}

typedef ConfirmOpenListRoute = Future<bool> Function(CloudSource source,
    CloudPlaybackTarget target, OpenListPlaybackRoute route);

class CloudPlaybackResolver {
  CloudPlaybackResolver({
    CloudSourceRepository? sourceRepository,
    CloudCredentialStore? credentialStore,
    CloudPlaybackClientFactory? clientFactory,
    CloudProviderRegistry? providerRegistry,
    CloudSubtitleCache? subtitleCache,
    CloudRangeRelayStarter? relayStarter,
    this.confirmOpenListRoute,
  })  : _sourceRepository = sourceRepository ?? CloudSourceRepository(),
        _credentialStore = credentialStore ?? SecureCloudCredentialStore(),
        _providerRegistry = providerRegistry ??
            CloudProviderRegistry(
              clientFactories: clientFactory == null
                  ? const <CloudSourceType, CloudProviderClientFactory>{}
                  : <CloudSourceType, CloudProviderClientFactory>{
                      for (final type in CloudSourceType.values)
                        type: clientFactory,
                    },
            ),
        _subtitleCache = subtitleCache ?? CloudSubtitleCache(),
        _relayStarter = relayStarter ?? CloudRangeRelayService().start;

  final CloudSourceRepository _sourceRepository;
  final CloudCredentialStore _credentialStore;
  final CloudProviderRegistry _providerRegistry;
  final CloudSubtitleCache _subtitleCache;
  final CloudRangeRelayStarter _relayStarter;
  final ConfirmOpenListRoute? confirmOpenListRoute;

  Future<CloudResolvedPlayback> resolve(
    CloudPlaybackTarget target, {
    CloudPlaybackRequestToken? requestToken,
  }) =>
      CloudBackgroundWork.shared
          .prioritizePlayback(() => _resolve(target, requestToken));

  Future<CloudResolvedPlayback> _resolve(
    CloudPlaybackTarget target,
    CloudPlaybackRequestToken? requestToken,
  ) async {
    requestToken?._throwIfCancelled();
    final timer = Stopwatch()..start();
    final source = await _sourceRepository.getById(target.sourceId);
    requestToken?._throwIfCancelled();
    if (source == null || !source.enabled) {
      throw StateError('网盘来源不存在或已停用');
    }
    var stage = 'resolve';
    void mark(String name) => AppLogger().i(
        'CloudPlayback: provider=${source.type.name} stage=$name elapsedMs=${timer.elapsedMilliseconds}');
    try {
      final resource = await _fetchResource(source, target, requestToken);
      requestToken?._throwIfCancelled();
      mark('resolved');
      stage = 'route';
      final server = source.type == CloudSourceType.openList &&
          source.connection == CloudConnection.server &&
          resource.transport == CloudPlaybackTransport.rangeRelay;
      if (server) {
        final route = OpenListAddress.isProxyUrl(source.baseUrl, resource.uri)
            ? OpenListPlaybackRoute.proxy
            : OpenListPlaybackRoute.direct;
        final confirm = confirmOpenListRoute;
        final allowed = confirm == null
            ? route == OpenListPlaybackRoute.direct
            : await confirm(source, target, route);
        requestToken?._throwIfCancelled();
        if (!allowed) throw const CloudPlaybackCancelled();
      }
      final is115 = resource.transport == CloudPlaybackTransport.rangeRelay &&
          (source.type == CloudSourceType.openList ||
              source.type == CloudSourceType.p115);
      final route = !is115
          ? null
          : source.type == CloudSourceType.openList &&
                  OpenListAddress.isProxyUrl(source.baseUrl, resource.uri)
              ? '${source.connection == CloudConnection.server ? '服务器' : '本机'} OpenList 中转'
              : '115 直连';
      final subtitleRemotePath = target.subtitleRemotePath;
      final subtitles = CloudSubtitleSession(
        source: source,
        video: _remoteRef(target),
        initial: subtitleRemotePath == null
            ? null
            : CloudRemoteRef(
                id: target.subtitleRemoteId ?? subtitleRemotePath,
                path: subtitleRemotePath),
        cache: _subtitleCache,
        route: route,
        createClient: () async {
          final current = await _sourceRepository.getById(source.id);
          if (current == null ||
              !current.enabled ||
              current.type != source.type ||
              current.connection != source.connection ||
              current.allowSelfSignedCertificate !=
                  source.allowSelfSignedCertificate ||
              current.baseUrl != source.baseUrl ||
              current.remoteRoots
                  .toSet()
                  .difference(source.remoteRoots.toSet())
                  .isNotEmpty ||
              source.remoteRoots
                  .toSet()
                  .difference(current.remoteRoots.toSet())
                  .isNotEmpty) {
            throw const CloudDriveException(CloudDriveErrorType.cancelled);
          }
          return _providerRegistry.createClient(current, _credentialStore);
        },
      );
      var videoUri = resource.uri;
      var httpHeaders = Map<String, String>.unmodifiable(resource.headers);
      var networkRoute = resource.networkRoute;
      var transport = resource.transport;
      CloudPlaybackLease? lease;
      int? totalBytes;
      if (transport == CloudPlaybackTransport.rangeRelay) {
        stage = 'range-probe';
        CloudRangeRemoteReader? reader;
        try {
          reader = _providerRegistry.createRangeReader(
            source: source,
            resource: resource,
            refreshResource: () =>
                CloudBackgroundWork.shared.prioritizePlayback(
              () =>
                  _refreshRangeResource(source, target, resource, requestToken),
            ),
            credentialStore: _credentialStore,
          );
          final closeReader = reader.close;
          requestToken?._pending.add(closeReader);
          final CloudRangeRelayPlayback relay;
          try {
            relay = await _relayStarter(
              reader: reader,
              providerKey: source.id,
              providerName: _providerRegistry.providerName(source.type),
              providerType: source.type,
            );
          } finally {
            requestToken?._pending.remove(closeReader);
          }
          if (requestToken?.isCancelled == true) {
            await relay.lease.close();
            throw const CloudPlaybackCancelled();
          }
          videoUri = relay.uri;
          httpHeaders = const <String, String>{};
          networkRoute = PlaybackNetworkRoute.direct;
          lease = relay.lease;
          totalBytes = relay.totalLength;
          mark('range-ready');
        } on Object {
          requestToken?._throwIfCancelled();
          await reader?.close();
          requestToken?._throwIfCancelled();
          if (source.type != CloudSourceType.quark ||
              !const QuarkRequestPolicy()
                  .isTrustedOriginalDownloadUri(resource.uri)) {
            rethrow;
          }
          transport = CloudPlaybackTransport.direct;
        }
      }
      mark('prepared');
      return CloudResolvedPlayback(
        target: target,
        videoUrl: videoUri.toString(),
        httpHeaders: httpHeaders,
        cloudSubtitles: subtitles,
        networkRoute: networkRoute,
        transport: transport,
        lease: lease,
        totalBytes: totalBytes,
        cloudProviderName: _providerRegistry.providerName(source.type),
      );
    } on CloudPlaybackCancelled {
      rethrow;
    } on Object catch (error) {
      requestToken?._throwIfCancelled();
      AppLogger().w('CloudPlayback: provider=${source.type.name} stage=$stage '
          'elapsedMs=${timer.elapsedMilliseconds} ${cloudPlaybackErrorDetails(error)}');
      rethrow;
    }
  }

  Future<CloudPlaybackResource> _fetchResource(
    CloudSource source,
    CloudPlaybackTarget target,
    CloudPlaybackRequestToken? requestToken,
  ) async {
    requestToken?._throwIfCancelled();
    final client = _providerRegistry.createClient(source, _credentialStore);
    Future<void>? closing;
    Future<void> close() => closing ??= client.close();
    requestToken?._pending.add(close);
    try {
      return await client.resolvePlayback(_remoteRef(target));
    } finally {
      requestToken?._pending.remove(close);
      await close();
    }
  }

  Future<CloudPlaybackResource> _refreshRangeResource(
    CloudSource original,
    CloudPlaybackTarget target,
    CloudPlaybackResource previous,
    CloudPlaybackRequestToken? requestToken,
  ) async {
    requestToken?._throwIfCancelled();
    final source = await _sourceRepository.getById(original.id);
    requestToken?._throwIfCancelled();
    if (source == null ||
        !source.enabled ||
        source.type != original.type ||
        source.connection != original.connection ||
        source.type == CloudSourceType.openList &&
            OpenListAddress.normalize(source.baseUrl) !=
                OpenListAddress.normalize(original.baseUrl)) {
      throw StateError('网盘来源不存在或已停用');
    }
    final resource = await _fetchResource(source, target, requestToken);
    requestToken?._throwIfCancelled();
    if (source.type == CloudSourceType.openList &&
        OpenListAddress.isProxyUrl(source.baseUrl, previous.uri) !=
            OpenListAddress.isProxyUrl(source.baseUrl, resource.uri)) {
      throw const CloudRangeRemoteProtocolException('播放线路发生变化，请重新选择');
    }
    if (resource.transport != CloudPlaybackTransport.rangeRelay) {
      throw const CloudRangeRemoteProtocolException('刷新后未返回云盘原文件地址');
    }
    return resource;
  }

  CloudRemoteRef _remoteRef(CloudPlaybackTarget target) => CloudRemoteRef(
        id: target.remoteId.isEmpty ? target.remotePath : target.remoteId,
        path: target.remotePath,
      );
}

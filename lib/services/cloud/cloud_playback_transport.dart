import 'package:kanyingyin/services/cloud/range/openlist_stream_policy.dart';

enum CloudPlaybackTransport { direct, rangeRelay }

const _trusted115DomainsWithSubdomains = ['115.com', '115cdn.com', 'anxia.com'];

// 官方直连与 OpenList 挂载共用同一套 115 下载地址限制。
bool isTrusted115Download(Uri uri) =>
    uri.scheme == 'https' &&
    uri.port == 443 &&
    uri.userInfo.isEmpty &&
    !uri.hasFragment &&
    // 只接纳已核对的 .net 节点，取链、重定向和续签共用此限制。
    (uri.host == '115cdn.net' ||
        uri.host == 'cdnfhnfile.115cdn.net' ||
        uri.host == 'cdnfhnfdfs.115cdn.net' ||
        uri.host == 'cdnfhn302.115cdn.net' ||
        _trusted115DomainsWithSubdomains.any(
            (domain) => uri.host == domain || uri.host.endsWith('.$domain')));

enum CloudRangeRelayPhase {
  connecting,
  prefetching,
  ready,
  reconnecting,
  degraded,
  failed,
}

class CloudRangeRelayStatus {
  const CloudRangeRelayStatus({
    required this.providerName,
    required this.phase,
    this.bytesPerSecond = 0,
    this.receivedBytes = 0,
    this.cachedBytes = 0,
    this.bufferedDuration,
    this.diagnostics,
    this.message,
  });

  final String providerName;
  final CloudRangeRelayPhase phase;
  final double bytesPerSecond;
  final int receivedBytes;
  final int cachedBytes;
  final Duration? bufferedDuration;
  final StreamDiagnostics? diagnostics;
  final String? message;
}

abstract interface class CloudPlaybackLease {
  CloudRangeRelayStatus get currentStatus;

  Stream<CloudRangeRelayStatus> get statuses;

  Future<void> close();
}

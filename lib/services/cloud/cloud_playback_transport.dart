enum CloudPlaybackTransport { direct, rangeRelay }

// 官方直连和本机挂载共用同一套 115 下载地址限制。
bool isTrusted115Download(Uri uri) =>
    uri.scheme == 'https' &&
    uri.port == 443 &&
    uri.userInfo.isEmpty &&
    !uri.hasFragment &&
    const ['115.com', '115cdn.com', 'anxia.com']
        .any((domain) => uri.host == domain || uri.host.endsWith('.$domain'));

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
    this.message,
  });

  final String providerName;
  final CloudRangeRelayPhase phase;
  final double bytesPerSecond;
  final int receivedBytes;
  final int cachedBytes;
  final Duration? bufferedDuration;
  final String? message;
}

abstract interface class CloudPlaybackLease {
  CloudRangeRelayStatus get currentStatus;

  Stream<CloudRangeRelayStatus> get statuses;

  Future<void> close();
}

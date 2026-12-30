abstract final class PlayerNetworkSpeedPresenter {
  static String? present(
    double? bytesPerSecond, {
    String? route,
    Duration buffered = Duration.zero,
    double speed = 1,
  }) {
    if (route != null) {
      final seconds = (buffered.inMilliseconds /
              1000 /
              (speed.isFinite && speed > 0 ? speed : 1))
          .floor();
      final rate = bytesPerSecond != null &&
              bytesPerSecond.isFinite &&
              bytesPerSecond > 0
          ? bytesPerSecond
          : 0;
      return '$route · 网速 ${(rate / (1024 * 1024)).toStringAsFixed(1)} MB/s · 缓存 ${seconds < 0 ? 0 : seconds} 秒';
    }
    if (bytesPerSecond == null ||
        !bytesPerSecond.isFinite ||
        bytesPerSecond <= 0) {
      return null;
    }
    return '网速 ${(bytesPerSecond / (1024 * 1024)).toStringAsFixed(1)} MB/s';
  }
}

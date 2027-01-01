import 'dart:async';

import 'package:kanyingyin/services/cloud/cloud_drive_client.dart';
import 'package:kanyingyin/services/cloud/cloud_playback_resolver.dart';
import 'package:kanyingyin/services/cloud/cloud_video_info.dart';
import 'package:media_kit/media_kit.dart';

typedef CloudInfoReader = Future<CloudVideoInfo> Function(
    CloudResolvedPlayback resolved, String? proxy);

/// 只接受一个文件。不会枚举目录、尝试下一集或写入播放历史。
class CloudVideoInfoProbe {
  CloudVideoInfoProbe(
      {CloudInfoReader? reader,
      this.resolveTimeout = const Duration(seconds: 45)})
      : _reader = reader ?? readStream;

  static final shared = CloudVideoInfoProbe();
  final CloudInfoReader _reader;
  final Duration resolveTimeout;
  bool _busy = false;
  DateTime? _nextRead;

  Future<CloudVideoInfo> read(
    CloudPlaybackTarget target, {
    required Future<CloudResolvedPlayback> Function(CloudPlaybackTarget)
        resolve,
    required bool Function() isCurrent,
    String? proxy,
  }) async {
    if (_busy || (_nextRead?.isAfter(DateTime.now()) ?? false)) {
      throw const CloudDriveException(CloudDriveErrorType.rateLimited);
    }
    _busy = true;
    var cooldown = const Duration(seconds: 2);
    try {
      if (!isCurrent()) throw const CloudPlaybackCancelled();
      final pending = resolve(target);
      final resolved = await pending.timeout(resolveTimeout, onTimeout: () {
        // 地址解析晚到时，仍须关闭该次申请的中转服务。
        unawaited(pending.then<void>((lateResult) async {
          await lateResult.lease?.close();
        }).catchError((Object _) {}));
        throw TimeoutException('网盘响应超时');
      });
      try {
        if (!isCurrent() ||
            cloudVideoInfoKey(resolved.target) != cloudVideoInfoKey(target)) {
          throw const CloudPlaybackCancelled();
        }
        return await _reader(
            resolved,
            resolved.networkRoute == PlaybackNetworkRoute.direct
                ? null
                : proxy);
      } finally {
        await resolved.lease?.close();
      }
    } on CloudDriveException catch (e) {
      if (e.type == CloudDriveErrorType.rateLimited) {
        cooldown = const Duration(minutes: 1);
      }
      rethrow;
    } finally {
      _nextRead = DateTime.now().add(cooldown);
      _busy = false;
    }
  }

  static Future<CloudVideoInfo> readStream(
      CloudResolvedPlayback resolved, String? proxy) async {
    final player = Player(
        configuration: const PlayerConfiguration(
      vo: 'null',
      osc: false,
      bufferSize: 2 * 1024 * 1024,
    ));
    final subscriptions = <StreamSubscription<Object?>>[];
    final ready = Completer<CloudVideoInfo>();
    Timer? settle;
    var closed = false;
    void inspect(Object? _) {
      if (closed || ready.isCompleted) return;
      final info = CloudVideoInfo.fromPlayer(player.state);
      if (info.isEmpty && player.state.videoParams.w == null) return;
      if (info.hasDimensions && info.codec != null && info.bitDepth != null) {
        ready.complete(info);
        return;
      }
      // 解封装的轨道通常先到，给首帧色彩参数留出到达时间。
      settle ??= Timer(const Duration(milliseconds: 1500), () {
        if (!ready.isCompleted) {
          ready.complete(CloudVideoInfo.fromPlayer(player.state));
        }
      });
    }

    Future<CloudVideoInfo> open() async {
      final native = player.platform as NativePlayer;
      for (final entry in {
        // 未挂载视频控件时 media_kit 默认禁用视频轨，需显式启用才能取得首帧参数。
        'vid': 'auto', 'aid': 'no', 'sid': 'no', 'cache': 'no',
        'demuxer-readahead-secs': '0',
        'network-timeout': '8', 'sub-auto': 'no', 'audio-file-auto': 'no',
        if (proxy != null) 'http-proxy': proxy,
      }.entries) {
        if (closed) throw const CloudPlaybackCancelled();
        await native.setProperty(entry.key, entry.value);
      }
      if (closed) throw const CloudPlaybackCancelled();
      subscriptions.addAll([
        player.stream.videoParams.listen(inspect),
        player.stream.tracks.listen(inspect),
        player.stream.track.listen(inspect),
        player.stream.error.listen((_) {
          if (!ready.isCompleted) ready.complete(const CloudVideoInfo());
        }),
      ]);
      await player.open(
          Media(resolved.videoUrl, httpHeaders: resolved.httpHeaders),
          play: false);
      inspect(null);
      final initial = await ready.future;
      if (closed || (initial.isEmpty && player.state.videoParams.w == null)) {
        return initial;
      }
      return CloudVideoInfo.capture(player);
    }

    try {
      return await open().timeout(const Duration(seconds: 12));
    } finally {
      closed = true;
      settle?.cancel();
      if (!ready.isCompleted) ready.complete(const CloudVideoInfo());
      for (final subscription in subscriptions) {
        await subscription.cancel();
      }
      await player.dispose().timeout(const Duration(seconds: 3));
    }
  }
}

import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:kanyingyin/features/player/application/playback_diagnostics.dart';
import 'package:kanyingyin/services/cloud/cloud_playback_transport.dart';

class PlaybackDiagnosticsTile extends StatelessWidget {
  const PlaybackDiagnosticsTile({super.key, required this.sample});
  final PlaybackDiagnostics sample;

  @override
  Widget build(BuildContext context) {
    final delta = sample.bufferDelta;
    final change = delta == null
        ? ''
        : '（${delta > 0 ? '+' : ''}${delta.toStringAsFixed(1)} 秒）';
    String count(int? total, int recent) =>
        total == null ? '暂不可用' : '$total 帧，近 5 秒 $recent 帧';
    return ListTile(
      leading: const Icon(Icons.monitor_heart_outlined),
      title: Text('播放诊断 · ${sample.status}'),
      subtitle: Text(
          [
            '连续缓存 ${sample.bufferSeconds.toStringAsFixed(1)} 秒$change',
            '解码掉帧 ${count(sample.decoderDrops, sample.recentDecoderDrops)}',
            '画面呈现掉帧 ${count(sample.presentationDrops, sample.recentPresentationDrops)}',
          ].join('\n'),
          style: const TextStyle(height: 1.6)),
    );
  }
}

class StreamDiagnosticsTile extends StatelessWidget {
  const StreamDiagnosticsTile({super.key, required this.status});
  final CloudRangeRelayStatus status;

  static String _speed(double? bytes) =>
      bytes == null ? '暂不可用' : '${(bytes / 1000000).toStringAsFixed(2)} MB/s';
  @override
  Widget build(BuildContext context) {
    final data = status.diagnostics;
    if (data == null) return const SizedBox.shrink();
    final rate = data.bitrate;
    final bitrate = rate == null
        ? '等待媒体信息'
        : '${(rate / 1000000).toStringAsFixed(1)} Mbps${data.estimated ? '（估算）' : ''}';
    return ListTile(
      leading: const Icon(Icons.network_check),
      title: Text('网络状态 · ${data.strategy}'),
      subtitle: Text(
          [
            '网卡下行 ${_speed(data.download)}　上行 ${_speed(data.upload)}',
            '视频下载 ${_speed(status.bytesPerSecond)}　码率 $bitrate',
            '请求响应 ${data.responseMs == null ? '等待采样' : '${data.responseMs!.round()} ms'}',
            '正在读取 ${data.active} 路　并发上限 ${data.reads} 路',
            '预计可播 ${data.buffer} 秒　目标 ${data.target} 秒',
            '分段缓存 ${(status.cachedBytes / (1 << 20)).toStringAsFixed(1)} MiB / 2 GiB',
            '直链刷新 ${data.refreshes} 次　播放器重连 ${data.reconnects} 次',
          ].join('\n'),
          style: const TextStyle(height: 1.6)),
    );
  }
}

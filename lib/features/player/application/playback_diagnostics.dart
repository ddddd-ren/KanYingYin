import 'dart:math';

/// 只跟踪当前媒体的计数差，避免把历史掉帧、跳转丢弃帧算成持续卡顿。
class PlaybackDiagnosticsMonitor {
  int? _decoded, _presented;
  final _recent = <(int, int)>[];
  double? _buffer;

  PlaybackDiagnostics sample({
    required int? decoderDrops,
    required int? presentationDrops,
    required double bufferSeconds,
    required bool buffering,
    required bool playing,
    required bool seeking,
    required bool supplyLimited,
  }) {
    int increase(int? now, int? previous) =>
        now == null || previous == null ? 0 : max(0, now - previous);
    final reset = (decoderDrops ?? 0) < (_decoded ?? 0) ||
        (presentationDrops ?? 0) < (_presented ?? 0);
    if (seeking || !playing || reset) {
      _recent.clear();
    } else {
      _recent.add((
        increase(decoderDrops, _decoded),
        increase(presentationDrops, _presented)
      ));
      if (_recent.length > 5) _recent.removeAt(0);
    }
    _decoded = decoderDrops;
    _presented = presentationDrops;
    final seconds = bufferSeconds.isFinite ? max(0.0, bufferSeconds) : 0.0;
    final delta = _buffer == null || seeking ? null : seconds - _buffer!;
    _buffer = seeking ? null : seconds;
    return PlaybackDiagnostics(
      decoderDrops: decoderDrops,
      presentationDrops: presentationDrops,
      recentDecoderDrops: _recent.fold(0, (total, s) => total + s.$1),
      recentPresentationDrops: _recent.fold(0, (total, s) => total + s.$2),
      bufferSeconds: seconds,
      bufferDelta: delta,
      buffering: buffering,
      playing: playing,
      seeking: seeking,
      supplyLimited: !seeking && (playing || buffering) && supplyLimited,
    );
  }
}

class PlaybackDiagnostics {
  const PlaybackDiagnostics({
    required this.decoderDrops,
    required this.presentationDrops,
    required this.recentDecoderDrops,
    required this.recentPresentationDrops,
    required this.bufferSeconds,
    required this.bufferDelta,
    required this.buffering,
    required this.playing,
    required this.seeking,
    required this.supplyLimited,
  });

  final int? decoderDrops, presentationDrops;
  final int recentDecoderDrops, recentPresentationDrops;
  final double bufferSeconds;
  final double? bufferDelta;
  final bool buffering, playing, seeking, supplyLimited;

  String get status => [
        if (buffering)
          '缓冲中'
        else if (seeking)
          '正在定位'
        else if (!playing)
          '已暂停'
        else
          '播放中',
        if (supplyLimited) '网盘供流不足',
        if (recentDecoderDrops > 0) '解码掉帧',
        if (recentPresentationDrops > 0) '画面呈现掉帧',
      ].join(' · ');
}

import 'dart:collection';
import 'dart:math';

import 'package:flutter/services.dart';

/// 仅在 Windows 的 115 会话内采集。地址只交给本机路由表，不写日志。
class InterfaceCounters {
  const InterfaceCounters(this.id, this.received, this.sent);
  final int id;
  final int received;
  final int sent;

  static Future<InterfaceCounters?> read(String address) async {
    try {
      const channel = MethodChannel('com.kanyingyin.player/intent');
      final values = await channel.invokeListMethod<int>(
          'playbackNetworkCounters', address);
      if (values == null || values.length != 3) return null;
      return InterfaceCounters(values[0], values[1], values[2]);
    } on Object {
      // 路由不可用时仍可基于有效吞吐和播放缓冲调节。
      return null;
    }
  }
}

class PlaybackDemand {
  const PlaybackDemand(
      {required this.bufferSeconds,
      required this.speed,
      required this.playing,
      required this.buffering,
      required this.durationSeconds,
      this.seeking = false,
      this.bitsPerSecond});
  final double bufferSeconds;
  final double speed;
  final bool playing;
  final bool buffering;
  final bool seeking;
  final double durationSeconds;
  final double? bitsPerSecond;
}

abstract interface class PlaybackDemandSink {
  void updateDemand(PlaybackDemand demand);
  void recordPlayerReconnect();
}

class StreamDiagnostics {
  const StreamDiagnostics(
      {required this.download,
      required this.upload,
      required this.bitrate,
      required this.estimated,
      required this.reads,
      required this.active,
      required this.buffer,
      required this.target,
      required this.strategy,
      this.responseMs,
      this.supplyLimited = false,
      required this.refreshes,
      required this.reconnects});
  final double? download, upload, bitrate;
  final bool estimated;
  final double? responseMs;
  final bool supplyLimited;
  final int reads, active, buffer, target, refreshes, reconnects;
  final String strategy;
}

typedef _Sample = ({
  double rate,
  double latency,
  double up,
  double down,
  bool busy
});

/// 以单次会话为界。网卡计数表示占用量，只有提速试验能证明还有带宽余量。
class OpenListStreamPolicy {
  final _samples = Queue<_Sample>();
  final _rejections = <int, int>{};
  InterfaceCounters? _previous;
  Duration? _lastCountersAt;
  Duration _holdUntil = Duration.zero;
  Duration _nextChange = const Duration(seconds: 5);
  double? _trialBaseline;
  double? _previousBuffer;
  int _slowSamples = 0;
  bool get supplyLimited => _slowSamples >= 2;
  double? latencyMs;
  Duration? _stableSince;
  int _ceiling = 5;
  int _timeouts = 0;
  bool _recovering = false;
  bool _filled = false;
  int reads = 2;
  int ahead = 2;
  int target = 60;
  int available = 0;
  String strategy = '启动缓冲';
  double? up, down, bitrate;
  bool estimated = true;
  int get ceiling => _ceiling;
  int get background => ahead == 0 ? 0 : min(ahead, reads - 1);
  bool get protecting => _recovering;

  void reject(Duration now, {bool denied = false, Duration? retryAfter}) {
    if (denied && reads > 1) {
      final times = (_rejections[reads] ?? 0) + 1;
      _rejections[reads] = times;
      if (times >= 2) _ceiling = min(_ceiling, reads - 1);
    }
    _recovering = true;
    _stableSince = null;
    _trialBaseline = null;
    final until = now + (retryAfter ?? Duration.zero);
    if (until > _holdUntil) _holdUntil = until;
    reads = 1;
    ahead = 0;
    strategy = now < _holdUntil ? '服务器限流' : '单路恢复';
  }

  void timeout(Duration now) {
    if (++_timeouts >= 2) reject(now);
  }

  void success() {
    _timeouts = 0;
  }

  void seek(Duration now) {
    // 定位会打断吞吐比较，先撤回尚未验证收益的并发，避免每次切轨都累加。
    if (_trialBaseline != null) reads = max(1, reads - 1);
    _samples.clear();
    _slowSamples = 0;
    latencyMs = null;
    _trialBaseline = null;
    _filled = false;
    _previousBuffer = null;
    _stableSince = null;
    _nextChange = now + const Duration(seconds: 5);
    available = 0;
    ahead = _recovering ? 0 : 2;
  }

  void _measure(InterfaceCounters? counters, Duration now) {
    final old = _previous;
    final elapsed = now - (_lastCountersAt ?? now);
    up = down = null;
    if (counters == null) return;
    _previous = counters;
    _lastCountersAt = now;
    if (old == null) return;
    if (counters.id != old.id ||
        counters.received < old.received ||
        counters.sent < old.sent) {
      _samples.clear();
      _rejections.clear();
      _ceiling = 5;
      seek(now);
      reads = _recovering ? 1 : 2;
      return;
    }
    if (elapsed.inMicroseconds <= 0) return;
    final seconds = elapsed.inMicroseconds / 1e6;
    down = (counters.received - old.received) / seconds;
    up = (counters.sent - old.sent) / seconds;
  }

  void tick(
      {required Duration now,
      required double transfer,
      required InterfaceCounters? counters,
      required double responseMs,
      required PlaybackDemand? demand,
      required int totalBytes,
      required int extraBytes,
      required int chunkSize,
      required int maxChunks,
      required bool busy}) {
    _measure(counters, now);
    _samples.add((
      rate: transfer,
      latency: responseMs,
      up: up ?? 0,
      down: down ?? 0,
      busy: busy
    ));
    if (_samples.length > 30) _samples.removeFirst();
    final recent = _samples.skip(max(0, _samples.length - 5));
    double mean(Iterable<double> values) =>
        values.isEmpty ? 0 : values.reduce((a, b) => a + b) / values.length;
    double rate(Iterable<_Sample> window) =>
        mean(window.where((s) => s.busy || s.rate > 0).map((s) => s.rate));
    final short = rate(recent);
    final long = rate(_samples);
    final baseMs = mean(_samples.map((s) => s.latency).where((ms) => ms > 0));
    final recentMs = mean(recent.map((s) => s.latency).where((ms) => ms > 0));
    latencyMs = recentMs > 0 ? recentMs : null;
    final upBusy = mean(recent.map((s) => s.up)) >
            max(128 * 1024, mean(_samples.map((s) => s.up)) * 1.3) ||
        (up ?? 0) > 1024 * 1024;
    final downBusy = mean(recent.map((s) => max(0.0, s.down - s.rate))) >
        max(512 * 1024, short * .35);
    final lag = recentMs > max(240.0, baseMs * 1.6) ||
        responseMs > max(450.0, baseMs * 2);
    final congested = (lag && (upBusy || downBusy)) || recentMs > 1800;
    final unstable =
        long > 0 && short < long * .7 && _samples.length >= 6 && busy;
    final measured = demand?.bitsPerSecond;
    estimated = measured == null || !measured.isFinite || measured <= 0;
    bitrate = estimated
        ? (demand != null && demand.durationSeconds > 0
            ? totalBytes * 8 / demand.durationSeconds
            : null)
        : measured;
    final speed = demand != null && demand.speed.isFinite && demand.speed > 0
        ? demand.speed
        : 1.0;
    final need = (bitrate ?? 0) * speed / 8;
    final buffered = demand?.bufferSeconds ?? 0;
    final playerBuffer = (buffered.isFinite ? max(0.0, buffered) : 0.0) / speed;
    final buffer = playerBuffer + (need > 0 ? extraBytes / need : 0.0);
    final falling = _previousBuffer != null && buffer < _previousBuffer! - .3;
    // 跳转、暂停或播放器停止向上游要数据时，零网速不能证明带宽不足。
    final lowSupply = demand != null &&
        !demand.seeking &&
        (demand.playing || demand.buffering) &&
        busy &&
        need > 0 &&
        buffer < 5 &&
        (falling || demand.buffering || buffer < 1) &&
        short < need;
    _slowSamples = lowSupply ? _slowSamples + 1 : 0;
    _previousBuffer = buffer;
    available = buffer.floor();
    final high = need >= 4000000;
    target = unstable || lag
        ? (high ? 120 : 150)
        : short > need * 2 && need > 0
            ? (high ? 60 : 45)
            : (high ? 90 : 75);
    if (_recovering) {
      if (now >= _holdUntil &&
          (demand?.playing ?? false) &&
          !(demand?.buffering ?? true) &&
          !congested &&
          (transfer > 0 || buffer > 0)) {
        _stableSince ??= now;
      } else {
        _stableSince = null;
      }
      if (_stableSince == null ||
          now - _stableSince! < const Duration(seconds: 30)) {
        strategy = now < _holdUntil ? '服务器限流' : '单路恢复';
        return;
      }
      _recovering = false;
      reads = min(_ceiling, 2);
      _nextChange = now + const Duration(seconds: 5);
    }
    if (demand != null && !demand.playing && !demand.buffering) {
      _trialBaseline = null;
      reads = 1;
      ahead = 0;
      strategy = '已暂停';
      return;
    }
    if (need <= 0 || demand == null) {
      if (reads == 1 && _ceiling > 1 && !congested) {
        reads = 2;
      }
      strategy = '启动缓冲';
      ahead = reads > 1 ? 2 : 0;
      return;
    }
    if (buffer >= target) _filled = true;
    if (buffer < target * .8) _filled = false;
    final urgent = buffer < 10 || demand.buffering;
    final slow = short < need * 1.15 && (urgent || falling);
    // 恢复一条相邻段流水线，避免一整段的等待吞掉剩余缓冲。
    final refillAt = (chunkSize / max(need, short) + recentMs / 1000 + 5)
        .clamp(10.0, target * .6);
    if (_filled || congested) {
      reads = 1;
      _trialBaseline = null;
      _nextChange = now + const Duration(seconds: 5);
    } else if (reads == 1 &&
        _ceiling > 1 &&
        !downBusy &&
        (falling || demand.buffering) &&
        buffer <= refillAt) {
      reads = 2;
      _nextChange = now + const Duration(seconds: 5);
    } else if (now >= _nextChange && _samples.length >= 5) {
      if (_trialBaseline != null) {
        if (short < _trialBaseline! * 1.15) {
          reads = max(1, reads - 1);
          _nextChange = now + const Duration(seconds: 15);
        }
        _trialBaseline = null;
      } else if (slow &&
          !demand.seeking &&
          busy &&
          short > 0 &&
          reads < _ceiling &&
          !(downBusy && lag)) {
        _trialBaseline = max(1.0, short);
        reads++;
      } else if (!urgent &&
          (short >= need * 1.6 || downBusy) &&
          reads > (downBusy ? 1 : 2)) {
        reads--;
      } else if (reads == 1 &&
          buffer < target * .6 &&
          !busy &&
          !downBusy &&
          _ceiling > 1) {
        reads = 2;
      }
      if (_nextChange <= now) _nextChange = now + const Duration(seconds: 5);
    }
    // 只投递填满缺口所需的段；排队的任务不得挤占整个磁盘缓存。
    final missing =
        ((target - buffer) * need / chunkSize).ceil().clamp(0, maxChunks - 1);
    ahead = _filled || reads == 1 ? 0 : min(missing, downBusy ? 1 : reads * 2);
    strategy = _filled
        ? '缓冲充足'
        : congested
            ? '拥塞保护'
            : urgent
                ? '优先播放'
                : _trialBaseline != null
                    ? '尝试提速'
                    : reads == 1
                        ? '单路播放'
                        : '自适应预读';
  }
}

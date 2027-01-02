import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/features/player/application/playback_diagnostics.dart';
import 'package:kanyingyin/pages/player/widgets/stream_diagnostics_tile.dart';
import 'package:kanyingyin/pages/video/cloud_relay_status_presenter.dart';
import 'package:kanyingyin/services/cloud/cloud_playback_transport.dart';
import 'package:kanyingyin/services/cloud/range/openlist_stream_policy.dart';

void main() {
  late PlaybackDiagnosticsMonitor monitor;
  setUp(() => monitor = PlaybackDiagnosticsMonitor());
  PlaybackDiagnostics tick(int? decoder, int? presentation,
          {bool buffering = false,
          bool limited = false,
          bool playing = true,
          bool seeking = false,
          double buffer = 20}) =>
      monitor.sample(
        decoderDrops: decoder,
        presentationDrops: presentation,
        bufferSeconds: buffer,
        playing: playing,
        buffering: buffering,
        seeking: seeking,
        supplyLimited: limited,
      );

  test('掉帧按增量分开统计，近五次采样内可以同时提示', () {
    expect(tick(3, 5).status, '播放中');
    final decode = tick(4, 5, buffer: 19);
    expect(decode.status, '播放中 · 解码掉帧');
    expect(decode.bufferDelta, -1);
    final both = tick(5, 7);
    expect(both.recentDecoderDrops, 2);
    expect(both.status, '播放中 · 解码掉帧 · 画面呈现掉帧');
    for (var i = 0; i < 5; i++) {
      tick(5, 7);
    }
    expect(tick(5, 8).status, '播放中 · 画面呈现掉帧');
    expect(tick(0, 0).status, '播放中');
  });

  test('暂停、切轨定位与计数不可用均不误报，供流不足恢复后清除提示', () {
    tick(0, 0);
    expect(tick(2, 0, seeking: true, limited: true).status, '正在定位');
    expect(tick(2, 0, playing: false, limited: true).status, '已暂停');
    expect(tick(null, null, buffering: true).status, '缓冲中');
    expect(tick(9, 6, buffer: 0, limited: true, buffering: true).status,
        '缓冲中 · 网盘供流不足');
    expect(tick(9, 6).status, '播放中');
  });

  testWidgets('状态页显示缓冲、连续缓存、掉帧计数与请求响应时间', (tester) async {
    tick(2, 3);
    final sample = tick(3, 5, buffer: 0, buffering: true, limited: true);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
      body: ListView(children: [
        PlaybackDiagnosticsTile(sample: sample),
        StreamDiagnosticsTile(status: _relay(limited: true)),
      ]),
    )));
    expect(find.textContaining('缓冲中 · 网盘供流不足 · 解码掉帧 · 画面呈现掉帧'),
        findsOneWidget);
    expect(find.textContaining('连续缓存 0.0 秒'), findsOneWidget);
    expect(find.textContaining('请求响应 134 ms'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('115 以连续缓存及有效供流采样告警，不以瞬时低速或总缓存作判断', () {
    for (final limited in [false, true]) {
      final result = CloudRelayStatusPresenter.present(
        _relay(limited: limited),
        continuousBuffer: Duration.zero,
        mediaDuration: const Duration(seconds: 100),
        totalBytes: 500000000,
      );
      expect(result.warning, limited);
    }
    expect(
        CloudRelayStatusPresenter.present(_relay(limited: true),
                continuousBuffer: const Duration(seconds: 20))
            .warning,
        isFalse);
  });
}

CloudRangeRelayStatus _relay({required bool limited}) => CloudRangeRelayStatus(
      providerName: '115',
      phase: CloudRangeRelayPhase.ready,
      bytesPerSecond: limited ? 0 : 1000,
      cachedBytes: 1 << 30,
      diagnostics: StreamDiagnostics(
          download: null,
          upload: null,
          bitrate: 40000000,
          estimated: false,
          reads: 2,
          active: 1,
          responseMs: 134,
          buffer: 0,
          target: 60,
          strategy: '优先播放',
          refreshes: 0,
          reconnects: 0,
          supplyLimited: limited),
    );

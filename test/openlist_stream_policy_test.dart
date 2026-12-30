import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/services/cloud/cloud_drive_client.dart';
import 'package:kanyingyin/services/cloud/range/cloud_range_relay_protocol.dart';
import 'package:kanyingyin/services/cloud/range/cloud_range_remote_reader.dart';
import 'package:kanyingyin/services/cloud/range/openlist_stream_policy.dart';
import 'package:kanyingyin/services/cloud/range/signed_url_range_reader.dart';

void main() {
  late OpenListStreamPolicy policy;
  setUp(() => policy = OpenListStreamPolicy());
  void sample(int second,
      {double rate = 1000000,
      double buffer = 4,
      int nic = 1,
      int upload = 2048,
      int download = 1000000,
      double latency = 50,
      bool playing = true,
      double? bitrate = 32000000,
      double speed = 1,
      int extra = 0,
      bool noNic = false}) {
    policy.tick(
        now: Duration(seconds: second),
        transfer: rate,
        counters: noNic
            ? null
            : InterfaceCounters(nic, second * download, second * upload),
        responseMs: latency,
        demand: PlaybackDemand(
            bufferSeconds: buffer,
            speed: speed,
            playing: playing,
            buffering: false,
            durationSeconds: 1000,
            bitsPerSecond: bitrate),
        totalBytes: 1000000000,
        extraBytes: extra,
        chunkSize: 16 << 20,
        maxChunks: 128,
        busy: true);
  }

  test('缓冲低时试探提速，无 15% 收益回退并留出前台通道', () {
    for (var t = 1; t <= 5; t++) {
      sample(t);
    }
    expect(policy.reads, 3);
    expect(policy.background, 2);
    expect(policy.ahead, greaterThan(2));
    for (var t = 6; t <= 10; t++) {
      sample(t);
    }
    expect(policy.reads, 2);
    sample(11, buffer: 200);
    expect(policy.ahead, 0);
    expect(policy.reads, 1);
  });
  test('有效吞吐改善后允许继续提速，网卡拥塞增大延迟时降档', () {
    for (var t = 1; t <= 15; t++) {
      sample(t, rate: t <= 5 ? 1000000 : 1600000);
    }
    expect(policy.reads, 4);
    sample(16, upload: 3000000, download: 10000000, latency: 1200);
    expect(policy.up, greaterThan(1000000));
    expect(policy.down, greaterThan(10000000));
    expect(policy.reads, 1);
    expect(policy.strategy, '拥塞保护');
  });
  test('暂停、拖动、换网和网卡暂时不可读时清除过期状态', () {
    sample(1, bitrate: null, speed: 2, buffer: 10, extra: 10000000);
    expect(policy.estimated, isTrue);
    expect(policy.available, 10);
    sample(2, playing: false, bitrate: null);
    expect(policy.background, 0);
    expect(policy.ahead, 0);
    policy.seek(const Duration(seconds: 3));
    expect(policy.available, 0);
    sample(4, noNic: true);
    expect(policy.up, isNull);
    sample(5, nic: 2);
    expect(policy.down, isNull);
    expect(policy.reads, 2);
    sample(6, nic: 2);
    expect(policy.down, 1000000);
    expect(policy.up, 2048);
  });
  test('遵守限流并连续稳定三十秒后恢复，重复拒绝限制本次会话', () {
    policy.reject(Duration.zero, retryAfter: const Duration(seconds: 8));
    for (var t = 1; t <= 37; t++) {
      sample(t);
    }
    expect(policy.reads, 1);
    sample(38);
    expect(policy.reads, 2);
    policy.reject(const Duration(seconds: 39), denied: true);
    for (var t = 40; t <= 70; t++) {
      sample(t);
    }
    expect(policy.reads, 2);
    policy.reject(const Duration(seconds: 71), denied: true);
    expect(policy.ceiling, 1);
    expect(policy.ahead, 0);
  });

  group('本地模拟直链', () {
    late HttpServer server;
    late Directory dir;
    late SignedUrlRangeRemoteReader reader;
    late bool foreground;
    late int refreshes;
    late Future<CloudRangeRemoteResource> Function() refresh;
    CloudRangeRemoteResource link(String path) => CloudRangeRemoteResource(
        uri: Uri.parse('http://127.0.0.1:${server.port}/$path'),
        totalLength: 32);
    File file(int n) => File('${dir.path}/$n.part');
    setUp(() async {
      foreground = true;
      refreshes = 0;
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      dir = await Directory.systemTemp.createTemp('kyy-adaptive-');
      refresh = () async => link('new');
      reader = SignedUrlRangeRemoteReader(
          resource: link('old'),
          uriValidator: (u) => u.origin == link('old').uri.origin,
          refreshResource: () async {
            refreshes++;
            return refresh();
          })
        ..isForeground = (_) => foreground;
      addTearDown(() async {
        await reader.close();
        await server.close(force: true);
        await dir.delete(recursive: true);
      });
    });
    test('后台拒绝不取链，两个前台分段共享一次刷新并保留各自文件', () async {
      final denied = <(int, bool)>[];
      reader.onRejected = (code, front, _) => denied.add((code, front));
      server.listen((request) async {
        if (request.uri.path == '/old') {
          request.response.statusCode = 403;
        } else {
          final n = int.parse(
              request.headers.value('range')!.split('=').last.split('-').first);
          request.response
            ..statusCode = 206
            ..headers.set('Content-Range', 'bytes $n-$n/32')
            ..add([n]);
        }
        await request.response.close();
      });
      foreground = false;
      await expectLater(reader.readTo(const ByteRange(1, 1), file(1)),
          throwsA(isA<CloudRangeRemoteTransportException>()));
      expect(refreshes, 0);
      expect(denied.single, (403, false));
      foreground = true;
      refresh = () async {
        await Future<void>.delayed(const Duration(milliseconds: 40));
        return link('new');
      };
      await Future.wait([
        for (final n in [2, 3]) reader.readTo(ByteRange(n, n), file(n))
      ]);
      expect(refreshes, 1);
      expect(reader.refreshCount, 1);
      for (final n in [2, 3]) {
        expect(await file(n).readAsBytes(), [n]);
      }
    });
    test('前台恢复只补齐已校验数据之后的缺口', () async {
      final ranges = <String>[];
      server.listen((request) async {
        ranges.add(request.headers.value('range')!);
        final start = ranges.length == 1 ? 0 : 2;
        request.response
          ..statusCode = 206
          ..headers.set('Content-Range', 'bytes $start-3/32')
          ..add([start, start + 1]);
        await request.response.close();
      });
      await reader.readTo(const ByteRange(0, 3), file(0));
      expect(await file(0).readAsBytes(), [0, 1, 2, 3]);
      expect(ranges, ['bytes=0-3', 'bytes=2-3']);
    });
    test('长时间 429 在恢复预算内退出，冷却期间不会重复访问服务器', () async {
      var calls = 0;
      server.listen((request) async {
        calls++;
        request.response
          ..statusCode = 429
          ..headers.set('Retry-After', '61');
        await request.response.close();
      });
      for (final i in [1, 2]) {
        await expectLater(
            reader.readTo(ByteRange(i, i), file(i)),
            throwsA(isA<CloudDriveException>().having(
                (e) => e.type, 'type', CloudDriveErrorType.rateLimited)));
      }
      expect(reader.remainingLimit, greaterThan(const Duration(seconds: 55)));
      expect(calls, 1);
      expect(refreshes, 0);
    });
    test('刷新挂起时预算到期停止等待，不留下不完整文件', () async {
      final pending = Completer<CloudRangeRemoteResource>();
      refresh = () => pending.future;
      reader.recoveryBudget = const Duration(milliseconds: 120);
      server.listen((request) async {
        request.response.statusCode = 401;
        await request.response.close();
      });
      await expectLater(
          reader.readTo(const ByteRange(0, 1), file(0)),
          throwsA(isA<CloudRangeRemoteTransportException>()
              .having((e) => e.timedOut, 'timedOut', isTrue)));
      expect(await file(0).exists(), isFalse);
      pending.complete(link('new'));
    });
    test('后台读取可取消，前台接管的同一分段继续读取', () async {
      final reached = Completer<void>(), release = Completer<void>();
      server.listen((request) async {
        reached.complete();
        await release.future;
        request.response
          ..statusCode = 206
          ..headers.set('Content-Range', 'bytes 1-1/32')
          ..add([1]);
        await request.response.close();
      });
      foreground = false;
      final task = reader.readTo(const ByteRange(1, 1), file(1));
      await reached.future;
      foreground = true;
      reader.cancelBackground();
      release.complete();
      await task;
      expect(await file(1).readAsBytes(), [1]);
    });
  });
}

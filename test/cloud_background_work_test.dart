import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/services/cloud/cloud_background_work.dart';
import 'package:kanyingyin/services/cloud/cloud_drive_client.dart';
import 'package:kanyingyin/services/cloud/cloud_media_indexer.dart';
import 'package:kanyingyin/services/cloud/cloud_playback_resolver.dart';
import 'package:kanyingyin/services/cloud/range/cloud_range_remote_reader.dart';

void main() {
  test('并行点播时扫描可随时取消，所有取链结束后恢复自动任务', () async {
    final queue = CloudBackgroundWork.shared;
    final first = Completer<void>();
    final second = Completer<void>();
    final play = queue.prioritizePlayback(() => first.future);
    final failed = queue.prioritizePlayback(() => second.future);
    var ran = false;
    final pending = queue.automatic(() async => ran = true);
    final token = CloudScanCancellationToken();
    final stopped = token.checkpoint();
    final resumed = CloudScanCancellationToken().checkpoint();
    token.cancel();
    expect(await stopped, isFalse);
    first.complete();
    await play;
    expect(ran, isFalse);
    final caught = expectLater(failed, throwsStateError);
    second.completeError(StateError('模拟取链失败'));
    await caught;
    expect(await resumed, isTrue);
    await pending;
    expect(ran, isTrue);
    expect(queue.playbackPending, isNull);
  });

  test('所有来源的自动任务合计最多两个并发，失败后释放名额', () async {
    final queue = CloudBackgroundWork();
    final done = Completer<void>();
    var active = 0;
    var peak = 0;
    var finished = 0;
    final tasks = List.generate(
        8,
        (index) => queue.automatic(() async {
              active++;
              if (active > peak) peak = active;
              await done.future;
              active--;
              finished++;
              if (index == 0) throw StateError('模拟请求失败');
            }));
    expect(active, 2);
    final caught = expectLater(Future.wait(tasks), throwsStateError);
    done.complete();
    await caught;
    expect((peak, finished), (2, 8));
  });

  test('错误提示按失败原因区分，日志不带链接、私有地址或上游错误文本', () {
    const upstream = 'https://private.example/film?sign=sensitive';
    for (final entry in {
      CloudDriveErrorType.authentication: '授权',
      CloudDriveErrorType.permission: '权限',
      CloudDriveErrorType.rateLimited: '频繁',
      CloudDriveErrorType.incompatible: '播放地址',
      CloudDriveErrorType.timeout: '超时',
    }.entries) {
      final error = CloudDriveException(entry.key,
          message: upstream, downloadHost: upstream);
      expect(cloudPlaybackErrorMessage(error), contains(entry.value));
      expect(cloudPlaybackErrorDetails(error), contains(entry.key.name));
      expect(cloudPlaybackErrorDetails(error), isNot(contains('private')));
      expect(cloudPlaybackErrorMessage(error), isNot(contains('sensitive')));
    }
    expect(
        cloudPlaybackErrorDetails(const CloudDriveException(
            CloudDriveErrorType.incompatible,
            downloadHost: 'cdnfhnfile.115cdn.net')),
        contains('host=cdnfhnfile.115cdn.net'));
    expect(
        cloudPlaybackErrorMessage(
            const CloudRangeRemoteProtocolException(upstream)),
        contains('分段读取'));
    expect(
        cloudPlaybackErrorMessage(const CloudRangeRemoteProtocolException(
            upstream,
            untrustedAddress: true)),
        contains('播放地址'));
    expect(
        cloudPlaybackErrorMessage(
            const CloudRangeRemoteTransportException(upstream, timedOut: true)),
        contains('超时'));
  });
}

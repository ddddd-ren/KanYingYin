import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/features/library/application/media_technical_badges.dart';
import 'package:kanyingyin/features/settings/application/typed_settings.dart';
import 'package:kanyingyin/repositories/cloud_video_info_repository.dart';
import 'package:kanyingyin/services/cloud/cloud_drive_client.dart';
import 'package:kanyingyin/services/cloud/cloud_media_library.dart';
import 'package:kanyingyin/services/cloud/cloud_playback_resolver.dart';
import 'package:kanyingyin/services/cloud/cloud_playback_transport.dart';
import 'package:kanyingyin/services/cloud/cloud_video_info.dart';
import 'package:kanyingyin/services/cloud/cloud_video_info_probe.dart';
import 'package:media_kit/media_kit.dart';

class _Settings extends Fake implements TypedSettings {
  Object? value;
  int writes = 0;
  @override
  Object? readRaw(String key, {Object? defaultValue}) => value;
  @override
  Future<void> write<T>(String key, T value) async {
    expect(key, SettingBoxKey.cloudVideoInfo);
    writes++;
    this.value = value;
  }
}

class _Lease extends Fake implements CloudPlaybackLease {
  int closed = 0;
  @override
  Future<void> close() async {
    closed++;
  }
}

MediaLibraryEpisode _episode(
        {String source = 'a',
        int size = 100,
        String path = '/test/01.mp4',
        int date = 2026}) =>
    MediaLibraryEpisode.cloud(
        sourceId: source,
        sourceName: source,
        stableId: 'stable',
        name: '01.mp4',
        remoteId: '1',
        remotePath: path,
        isAvailable: true,
        size: size,
        modifiedAt: DateTime.utc(date));

void main() {
  const measured = CloudVideoInfo(
      width: 1280,
      height: 720,
      bitDepth: 8,
      codec: 'H264',
      range: CloudVideoRange.sdr);
  final target = cloudVideoTarget(_episode());
  final lease = _Lease();
  CloudResolvedPlayback resolved(CloudPlaybackTarget item) =>
      CloudResolvedPlayback(
        target: item,
        videoUrl: 'http://127.0.0.1/test',
        httpHeaders: const {},
        networkRoute: PlaybackNetworkRoute.direct,
        lease: lease,
      );
  setUp(() => lease.closed = 0);

  test('从当前原始视频轨识别编码、硬件格式和动态范围，排除封面与显示尺寸', () {
    const state = PlayerState(
      videoParams: VideoParams(
          w: 3840,
          h: 2160,
          dw: 1280,
          dh: 720,
          hwPixelformat: 'p010le',
          pixelformat: 'd3d11',
          averageBpp: 24,
          gamma: 'pq'),
      tracks: Tracks(video: [
        VideoTrack('auto', null, null),
        VideoTrack('1', null, null, codec: 'mjpeg', albumart: true),
        VideoTrack('2', null, null, codec: 'hevc', w: 1920, h: 1080),
      ]),
    );
    final info = CloudVideoInfo.fromPlayer(state);
    expect(info.toJson(),
        {'w': 3840, 'h': 2160, 'codec': 'H265', 'depth': 10, 'range': 'hdr'});
    expect(
        CloudVideoInfo.fromPlayer(state, originalMatrix: 'dolbyvision').range,
        CloudVideoRange.dolbyVision);
    expect(
        CloudVideoInfo.fromPlayer(state, originalGamma: 'auto').range, isNull);
    expect(CloudVideoInfo.fromPlayer(state, trackId: 'no').isEmpty, isTrue);
    expect(CloudVideoInfo.fromPlayer(state, trackId: '1').isEmpty, isTrue);
  });

  test('多视频轨不盲选，轨道元数据缺失时不把平均像素位数当位深', () {
    const state = PlayerState(
      videoParams: VideoParams(averageBpp: 12),
      tracks: Tracks(video: [
        VideoTrack('1', null, null, codec: 'av1', w: 1920, h: 1080),
        VideoTrack('2', null, null, codec: 'vp9', w: 1280, h: 720),
      ]),
    );
    expect(CloudVideoInfo.fromPlayer(state).isEmpty, isTrue);
    expect(CloudVideoInfo.fromPlayer(state, trackId: '2').toJson(),
        {'w': 1280, 'h': 720, 'codec': 'VP9'});
    expect(CloudVideoInfo.fromPlayer(const PlayerState()).isEmpty, isTrue);
  });

  test('只认内嵌音轨的 AAC，未知音轨不误判，缓存可保留有无 AAC 的证据', () {
    CloudVideoInfo measure(List<AudioTrack> audio) =>
        CloudVideoInfo.fromPlayer(PlayerState(
            tracks: Tracks(
          video: const [VideoTrack('1', null, null, codec: 'hevc')],
          audio: audio,
        )));
    const external = AudioTrack('9', null, null, codec: 'aac', uri: true);
    const other = AudioTrack('1', null, null, codec: 'eac3');
    const unknown = AudioTrack('3', null, null);
    expect(
        measure([external, AudioTrack.auto(), AudioTrack.no()]).hasAac, isNull);
    expect(measure([other, unknown]).hasAac, isNull);
    final negative = measure([other, external]);
    expect(negative.hasAac, isFalse);
    expect(CloudVideoInfo.fromJson(negative.toJson()).hasAac, isFalse);
    for (final codec in ['aac', 'AAC', 'aac_latm']) {
      final info =
          measure([other, unknown, AudioTrack('2', null, null, codec: codec)]);
      expect(info.hasAac, isTrue);
      expect(CloudVideoInfo.fromJson(info.toJson()).hasAac, isTrue);
      expect(measure([]).fillMissing(info).hasAac, isTrue);
      expect(negative.fillMissing(info).hasAac, isFalse);
    }
  });

  test('AAC 文件名和实测标签去重，实测冲突时不删除其他音频标签', () {
    const resolver = MediaTechnicalBadgeResolver();
    final named = resolver.resolve(names: [
      '剧名.E60.WEB-DL.4k.H265.10bit.AAC-AIU.mp4',
      '剧名.E61.HE-aac.FLAC.mkv',
    ]);
    Iterable<String> audio(List<MediaTechnicalBadge> badges) => badges
        .where((item) => item.kind == MediaTechnicalBadgeKind.audio)
        .map((item) => item.label);
    expect(audio(named), unorderedEquals(['AAC', 'FLAC']));
    expect(audio(resolver.resolve(names: ['剧名.AAC2.0.mkv'])), ['AAC']);
    expect(audio(resolver.resolve(names: ['FAAC.mkv', 'AACC.mp4'])), isEmpty);
    const aac = CloudVideoInfo(hasAac: true);
    expect(audio(resolver.withMeasurement([], aac)), ['AAC']);
    expect(audio(resolver.withMeasurement(named, aac)),
        unorderedEquals(['AAC', 'FLAC']));
    expect(audio(resolver.withMeasurement(named, measured)),
        unorderedEquals(['AAC', 'FLAC']));
    expect(
        audio(resolver.withMeasurement(
            named, const CloudVideoInfo(hasAac: false))),
        ['FLAC']);
  });

  test('实测按字段覆盖文件名，保留发行来源，不从视频参数虚构来源', () {
    const resolver = MediaTechnicalBadgeResolver();
    final tags = resolver.resolve(names: ['A.4K.WEB-DL.DV.HDR.H265.10bit.mkv']);
    final labels = resolver.withMeasurement(tags, measured).map((b) => b.label);
    expect(labels, containsAll(['720P', 'H264', '8bit', 'Web-DL']));
    for (final stale in ['4K', 'H265', '10bit', '杜比视界', 'HDR']) {
      expect(labels, isNot(contains(stale)));
    }
    expect(resolver.withMeasurement([], measured).map((b) => b.label),
        ['720P', 'H264', '8bit']);
    expect(
        resolver
            .withMeasurement(tags, const CloudVideoInfo(codec: 'AV1'))
            .map((b) => b.label),
        containsAll(['4K', 'Web-DL', 'AV1', '10bit', '杜比视界']));
  });

  test('缓存分盘分文件隔离，持久化去重，文件变化后失效且无明文路径', () async {
    final settings = _Settings();
    final cache = CloudVideoInfoRepository(settings);
    var updates = 0;
    cache.addListener(() => updates++);
    await cache.save(target, measured);
    await cache.save(target, measured);
    await cache.save(target, const CloudVideoInfo());
    expect(settings.writes, 1);
    expect(updates, 1);
    expect(settings.value.toString(), isNot(contains('/test/')));
    expect(CloudVideoInfoRepository(settings), same(cache));
    final restored =
        CloudVideoInfoRepository(_Settings()..value = settings.value);
    expect(restored.lookup(_episode())?.toJson(), measured.toJson());
    for (final e in [
      _episode(source: 'b'),
      _episode(path: '/new/01.mp4'),
      _episode(date: 2027),
      _episode(size: 101)
    ]) {
      expect(restored.lookup(e), isNull);
    }
    await Future.wait([
      cache.save(target, const CloudVideoInfo(codec: 'AV1')),
      cache.save(cloudVideoTarget(_episode(source: 'b')), measured),
    ]);
    expect(cache.lookup(_episode())?.codec, 'AV1');
    expect(cache.lookup(_episode())?.bitDepth, 8);
    expect(cache.lookup(_episode(source: 'b'))?.codec, 'H264');
  });

  test('手动读取限流并关闭中转，直连时不使用应用代理', () async {
    final pending = Completer<CloudVideoInfo>();
    var requests = 0;
    final probe = CloudVideoInfoProbe(reader: (source, proxy) {
      expect(proxy, isNull);
      return pending.future;
    });
    Future<CloudVideoInfo> run() => probe.read(target,
        resolve: (item) async {
          requests++;
          return resolved(item);
        },
        isCurrent: () => true,
        proxy: 'http://127.0.0.1:8080');
    final active = run();
    await expectLater(run(), throwsA(isA<CloudDriveException>()));
    pending.complete(measured);
    expect(await active, same(measured));
    await expectLater(run(), throwsA(isA<CloudDriveException>()));
    expect(requests, 1);
    expect(lease.closed, 1);
  });

  test('读取出错、来源已改变和超时晚到都释放中转', () async {
    final failed =
        CloudVideoInfoProbe(reader: (_, __) async => throw StateError('测试'));
    await expectLater(
        failed.read(target,
            resolve: (item) async => resolved(item), isCurrent: () => true),
        throwsStateError);
    expect(lease.closed, 1);
    var current = true;
    await expectLater(
        CloudVideoInfoProbe().read(target,
            resolve: (item) async {
              current = false;
              return resolved(item);
            },
            isCurrent: () => current),
        throwsA(isA<CloudPlaybackCancelled>()));
    expect(lease.closed, 2);
    final pending = Completer<CloudResolvedPlayback>();
    final timeout = CloudVideoInfoProbe(resolveTimeout: Duration.zero);
    await expectLater(
        timeout.read(target,
            resolve: (_) => pending.future, isCurrent: () => true),
        throwsA(isA<TimeoutException>()));
    pending.complete(resolved(target));
    await Future<void>.delayed(Duration.zero);
    expect(lease.closed, 3);
  });
}

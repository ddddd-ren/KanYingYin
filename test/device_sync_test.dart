import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/features/device_sync/device_sync_store.dart';
import 'package:kanyingyin/features/device_sync/lan_sync.dart';
import 'package:kanyingyin/features/library/application/media_library_user_state.dart';
import 'package:kanyingyin/features/library/application/media_watch_state.dart';
import 'package:kanyingyin/features/settings/application/typed_settings.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/services/cloud/cloud_media_library.dart';

class _Settings extends Fake implements TypedSettings {
  final values = <String, Object?>{};
  @override
  Object? readRaw(String key, {Object? defaultValue}) =>
      values[key] ?? defaultValue;
  @override
  Future<void> write<T>(String key, T value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
}

class _RecordingProxy {
  _RecordingProxy(this.server) {
    server.listen(_forward);
  }

  final HttpServer server;
  int? targetPort;
  final requests = <Map<String, Object?>>[];
  final responses = <Map<String, Object?>>[];
  final statuses = <int>[];

  static Future<_RecordingProxy> start() async => _RecordingProxy(
        await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
      );

  int get port => server.port;

  Future<void> _forward(HttpRequest request) async {
    final bytes = await request.fold<List<int>>(
      <int>[],
      (result, chunk) => result..addAll(chunk),
    );
    final body = Map<String, Object?>.from(
      jsonDecode(utf8.decode(bytes)) as Map,
    );
    requests.add(body);
    final client = HttpClient();
    try {
      final target = targetPort;
      if (target == null) {
        request.response.statusCode = HttpStatus.serviceUnavailable;
        await request.response.close();
        return;
      }
      final upstream = await client.post(
        '127.0.0.1',
        target,
        request.uri.path,
      );
      upstream.headers.contentType = ContentType.json;
      upstream.add(bytes);
      final response = await upstream.close();
      final responseBytes = await response.fold<List<int>>(
        <int>[],
        (result, chunk) => result..addAll(chunk),
      );
      statuses.add(response.statusCode);
      if (responseBytes.isNotEmpty) {
        responses.add(Map<String, Object?>.from(
          jsonDecode(utf8.decode(responseBytes)) as Map,
        ));
      }
      request.response
        ..statusCode = response.statusCode
        ..headers.contentType = ContentType.json
        ..add(responseBytes);
      await request.response.close();
    } finally {
      client.close(force: true);
    }
  }

  Future<int> replay(int port, Map<String, Object?> body) async {
    final client = HttpClient();
    try {
      final request = await client.post('127.0.0.1', port, '/');
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode(body));
      final response = await request.close();
      await response.drain<void>();
      return response.statusCode;
    } finally {
      client.close(force: true);
    }
  }

  Future<void> close() => server.close(force: true);
}

MediaLibrarySeries _work(String device, {int id = 123}) => MediaLibrarySeries(
      key: '$device|private',
      seriesKey: 'private',
      title: '同名作品',
      sourceKind: MediaSourceKind.cloud,
      sourceId: device,
      sourceName: '私人网盘',
      isAvailable: true,
      tmdbMetadata: TmdbMetadata(
          id: id,
          mediaType: TmdbMediaType.tv,
          title: '同名作品',
          language: 'zh',
          matchedAt: DateTime(2025),
          matchConfidence: 1),
      episodes: [
        MediaLibraryEpisode.cloud(
            stableId: 'hidden-id',
            name: '私有文件',
            sourceId: device,
            sourceName: '私人网盘',
            isAvailable: true,
            remoteId: 'hidden-id',
            remotePath: '/private/file.mp4',
            seasonNumber: 2,
            episodeNumber: 3)
      ],
    );

void main() {
  test('跨来源仅同步白名单，分字段合并、取消收藏和进度回写均可重复执行', () async {
    final a = _Settings(), b = _Settings();
    final aStore = DeviceSyncStore(a, () async => [_work('a')]);
    final bStore =
        DeviceSyncStore(b, () async => [_work('b'), _work('other', id: 456)]);
    a.values[SettingBoxKey.mediaLibraryUserStates] = {
      'a|private': MediaLibraryUserState(
              favorite: true,
              collections: ['周末'],
              categoryOverride: ['动漫'],
              mediaIds: ['private'],
              updatedAt: DateTime(2025))
          .toJson()
    };
    b.values[SettingBoxKey.mediaLibraryUserStates] = {
      'b|private': MediaLibraryUserState(
              watchLater: true,
              categoryOverride: ['电视剧'],
              updatedAt: DateTime(2025, 2))
          .toJson()
    };
    a.values[SettingBoxKey.mediaWatchStates] = {
      'a|hidden-id': MediaWatchState(
              watched: false,
              position: const Duration(seconds: 88),
              duration: const Duration(seconds: 180),
              updatedAt: DateTime(2025))
          .toJson()
    };
    final before = await aStore.exchange();
    expect(jsonEncode(before),
        isNot(contains(RegExp('private|hidden-id|动漫|file.mp4|私人网盘'))));
    await aStore.exchange(await bStore.exchange(before));
    Map<Object?, Object?> marks(_Settings s, String id) =>
        (s.values[SettingBoxKey.mediaLibraryUserStates] as Map)['$id|private']
            as Map;
    expect(marks(b, 'b'), containsPair('favorite', true));
    expect(marks(b, 'b')['categoryOverride'], ['电视剧']);
    expect(marks(a, 'a')['watchLater'], true);
    expect(marks(b, 'b')['collections'], ['周末']);
    expect(
        (b.values[SettingBoxKey.playbackHistory] as List)
            .single['positionSeconds'],
        88);
    expect((b.values[SettingBoxKey.mediaLibraryUserStates] as Map).length, 1);
    a.values[SettingBoxKey.mediaLibraryUserStates] = {};
    final cancel = await aStore.exchange();
    await bStore.exchange(cancel);
    await bStore.exchange(before);
    expect(marks(b, 'b')['favorite'], isNull);
    expect(marks(b, 'b')['collections'], isNull);
    expect(marks(b, 'b')['categoryOverride'], ['电视剧']);
  });

  test('配对不泄露配对码或密钥，错误码不消耗邀请且配对和同步请求不可重放', () async {
    var receivedSyncs = 0;
    var approvedPairs = 0;
    final a = LanSync(
      name: 'Windows',
      exchange: ([incoming]) async {
        if (incoming != null) receivedSyncs++;
        return {'reply': 2};
      },
    );
    final b = LanSync(
        name: 'Android',
        exchange: ([incoming]) async {
          if (incoming != null) expect(incoming['reply'], 2);
          return {'send': 1};
        });
    addTearDown(a.close);
    addTearDown(b.close);
    final proxy = await _RecordingProxy.start();
    addTearDown(proxy.close);
    await a.listen(
      InternetAddress.loopbackIPv4,
      0,
      advertisedPort: proxy.port,
    );
    proxy.targetPort = a.port;
    await b.listen(InternetAddress.loopbackIPv4, 0);
    Future<void> pair(String value) => b.pair('127.0.0.1', proxy.port, value);

    await expectLater(
      pair(
        'unknown-invite.${base64UrlEncode(List<int>.filled(32, 7)).replaceAll('=', '')}',
      ),
      throwsA(anything),
    );
    expect(approvedPairs, 0);
    final rejectedInvite = a.invite((_) async => false);
    await expectLater(pair(rejectedInvite), throwsA(anything));
    expect(a.peers, isEmpty);
    await Future<void>.delayed(const Duration(seconds: 1));

    final code = a.invite((_) async {
      approvedPairs++;
      return true;
    });
    await pair(code);
    expect(a.peers.single.id, b.id);

    final capturedPairFinish = proxy.requests.lastWhere(
      (request) => request['op'] == 'pair_finish',
    );
    expect(await proxy.replay(a.port, capturedPairFinish), isNot(200));

    await b.sync(a.id);
    final capturedSync = proxy.requests.lastWhere(
      (request) => request['op'] == 'sync',
    );
    expect(await proxy.replay(a.port, capturedSync), isNot(200));
    expect(receivedSyncs, 1);

    final capturedTraffic = jsonEncode(<Object?>[
      proxy.requests,
      proxy.responses,
    ]);
    expect(capturedTraffic, isNot(contains(code)));
    expect(capturedTraffic, isNot(contains(code.split('.').last)));
    expect(capturedTraffic, isNot(contains('token')));
    expect(capturedTraffic, isNot(contains('send')));
    expect(proxy.requests.every((request) => !request.containsKey('code')),
        isTrue);
    expect(proxy.responses.every((response) => !response.containsKey('token')),
        isTrue);

    await a.unpair(b.id);
    await expectLater(b.sync(a.id), throwsA(anything));
    expect(LanSync.isLocal('8.8.8.8'), isFalse);
    expect(LanSync.isLocal('192.168.1.8'), isTrue);
  });

  test('停用同步时拒绝仍在等待确认的配对', () async {
    final approvalStarted = Completer<void>();
    final approval = Completer<bool>();
    final approvalFinished = Completer<void>();
    final a = LanSync(
      name: 'Windows',
      exchange: ([incoming]) async => null,
    );
    final b = LanSync(
      name: 'Android',
      exchange: ([incoming]) async => null,
    );
    addTearDown(a.close);
    addTearDown(b.close);
    await a.listen(InternetAddress.loopbackIPv4, 0);
    await b.listen(InternetAddress.loopbackIPv4, 0);

    final invitation = a.invite((_) async {
      approvalStarted.complete();
      try {
        return await approval.future;
      } finally {
        approvalFinished.complete();
      }
    });
    final pairing = b.pair('127.0.0.1', a.port, invitation);
    final pairingExpectation = expectLater(pairing, throwsA(anything));
    await approvalStarted.future.timeout(const Duration(seconds: 5));

    await a.close();
    approval.complete(true);
    await approvalFinished.future;
    await pairingExpectation;
    await Future<void>.delayed(const Duration(milliseconds: 10));

    expect(a.peers, isEmpty);
  });
}

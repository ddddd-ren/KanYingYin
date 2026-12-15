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

  test('真实回环双向交换，错误码、重用配对码和解除后的请求均失败', () async {
    final a =
        LanSync(name: 'Windows', exchange: ([incoming]) async => {'reply': 2});
    final b = LanSync(
        name: 'Android',
        exchange: ([incoming]) async {
          if (incoming != null) expect(incoming['reply'], 2);
          return {'send': 1};
        });
    addTearDown(a.close);
    addTearDown(b.close);
    await a.listen(InternetAddress.loopbackIPv4, 0);
    await b.listen(InternetAddress.loopbackIPv4, 0);
    final code = a.invite((_) async => true);
    Future<void> pair(String value) => b.pair('127.0.0.1', a.port, value);
    await expectLater(pair('0' * code.length), throwsA(anything));
    await pair(code);
    expect(a.peers.single.id, b.id);
    await expectLater(pair(code), throwsA(anything));
    await b.sync(a.id);
    await a.unpair(b.id);
    await expectLater(b.sync(a.id), throwsA(anything));
    expect(LanSync.isLocal('8.8.8.8'), isFalse);
    expect(LanSync.isLocal('192.168.1.8'), isTrue);
  });
}

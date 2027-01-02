import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/services/tmdb/tmdb_catalog_cache.dart';
import 'package:kanyingyin/services/tmdb/tmdb_client.dart';
import 'package:kanyingyin/services/tmdb/tmdb_client_capabilities.dart';
import 'package:kanyingyin/services/tmdb/tmdb_metadata_merge_policy.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_engine.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_options.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_subject.dart';

void main() {
  test('仅有的占位季度重试返回 404，合并旧资料后也不会重新出现', () async {
    final client = _CatalogClient()..failing.add(4);
    final engine = TmdbScrapeEngine(client: client);
    final old = await engine.hydrateSeasons(_show({}), seasonNumbers: [4]);
    expect(old.seasons.single.needsRetry, isTrue);
    client.failing.clear();
    client.missing.add(4);
    final refreshed = await engine.hydrateSeasons(old);
    expect(refreshed.seasons, isEmpty);
    final merged = const TmdbMetadataMergePolicy().merge(
      existing: old,
      fetched: refreshed,
      options: const TmdbScrapeOptions.defaults(),
      matchConfidence: 1,
    );
    expect(merged.seasons, isEmpty);
  });

  test('404 不产生占位季度，临时失败单独保留重试，已完成季度继续可用', () async {
    final client = _CatalogClient()
      ..missing.addAll([0, 4])
      ..failing.add(2);
    final engine = TmdbScrapeEngine(client: client);
    final partial = await engine.hydrateSeasons(
      _show({0: 0, 1: 1, 2: 1, 3: 1}),
      seasonNumbers: [4],
    );
    expect(partial.seasons.map((season) => season.seasonNumber), [1, 2, 3]);
    expect(partial.seasons.map((season) => season.needsRetry),
        [false, true, false]);
    expect(partial.seasons.first.episodes.single.id, 101);
    expect(partial.seasons.last.episodes.single.id, 301);
    client.failing.clear();
    final retried = await engine.hydrateSeasons(partial);
    expect(client.requests.skip(5).map((entry) => entry.$2), [2]);
    expect(retried.seasons.every((season) => !season.needsRetry), isTrue);
  });

  test('按完整目录抓取含特别篇的所有季，合并并发请求，失败和缺集只重试当季', () async {
    final client = _CatalogClient()
      ..failing.add(2)
      ..counts[3] = 0;
    final engine = TmdbScrapeEngine(client: client);
    final details = _show({for (var i = 0; i < 8; i++) i: 1});
    final results = await Future.wait([
      engine.hydrateSeasons(details, seasonNumbers: [1, 7]),
      engine.hydrateSeasons(details),
    ]);
    expect(client.requests.map((item) => item.$2),
        orderedEquals(List.generate(8, (i) => i)));
    expect(client.maxActive, 4);
    expect(results[0], results[1]);
    expect(results.first.seasons.map((item) => item.seasonNumber),
        List.generate(8, (i) => i));
    expect(
        results.first.seasons
            .where((item) => item.needsRetry)
            .map((item) => item.seasonNumber),
        [2, 3]);
    expect(results.first.seasons[2].name, '第 2 季摘要');
    expect(results.first.seasons[2].episodeCount, 1);
    client.failing.clear();
    client.counts.clear();
    final retried = await engine.hydrateSeasons(details);
    expect(client.requests.skip(8).map((item) => item.$2), [2, 3]);
    expect(retried.seasons.every((item) => !item.needsRetry), isTrue);
    expect(retried.seasons.first.episodes.single.episodeNumber, 1);
  });

  test('没有目录时才按调用方季号补抓，缺失季号和电影不触发请求', () async {
    final client = _CatalogClient()..failing.add(2);
    final engine = TmdbScrapeEngine(client: client);
    await engine.hydrateSeasons(_show({}), seasonNumbers: [-1]);
    await engine.hydrateSeasons(_show({1: 1}, type: TmdbMediaType.movie));
    expect(client.requests, isEmpty);
    final hydrated =
        await engine.hydrateSeasons(_show({}), seasonNumbers: [2, 0, 0, -1]);
    expect(client.requests.map((item) => item.$2), [0, 2]);
    expect(hydrated.seasons.first.seasonNumber, 0);
    expect(hydrated.seasons.last.needsRetry, isTrue);
  });

  test('目录摘要已有季度时仍补抓文件识别出的缺失季度', () async {
    final client = _CatalogClient();
    final engine = TmdbScrapeEngine(client: client);

    final hydrated = await engine.hydrateSeasons(
      _show({1: 1}),
      seasonNumbers: const <int>[2],
    );

    expect(client.requests.map((item) => item.$2), [1, 2]);
    expect(hydrated.seasons.map((season) => season.seasonNumber), [1, 2]);
    expect(hydrated.seasons.last.episodes, hasLength(1));
  });

  test('作品识别出的缺失季度详情失败后可单季重试', () async {
    final client = _CatalogClient()..failing.add(2);
    final engine = TmdbScrapeEngine(client: client);
    const subject = TmdbScrapeSubject(
      stableKey: 'cloud-work',
      titleCandidates: <String>['测试剧'],
      seasonNumbers: <int>{2},
    );

    final partial =
        await engine.hydrateSeasons(_show({1: 1}), subject: subject);
    expect(partial.seasons.map((season) => season.seasonNumber), [1, 2]);
    expect(partial.seasons.last.needsRetry, isTrue);

    client.failing.clear();
    final retried =
        await engine.hydrateSeasons(_show({1: 1}), subject: subject);
    expect(client.requests.map((item) => item.$2), [1, 2, 2]);
    expect(retried.seasons.last.needsRetry, isFalse);
    expect(retried.seasons.last.episodes, hasLength(1));
  });

  test('官方空季无需重试，集数变化只刷新变化的季，语言与作品相互隔离', () async {
    final client = _CatalogClient()..counts[0] = 0;
    final engine = TmdbScrapeEngine(client: client);
    final details = _show({0: 0, 1: 1, 2: 1});
    final first = await engine.hydrateSeasons(details);
    expect(first.seasons.first.needsRetry, isFalse);
    client.counts[2] = 2;
    final next = await engine.hydrateSeasons(_show({0: 0, 1: 1, 2: 2}));
    expect(next.seasons.last.episodes, hasLength(2));
    expect(client.requests.skip(3), [(42, 2, 'zh-CN')]);
    await engine.hydrateSeasons(_show({1: 1}, id: 41));
    await engine.hydrateSeasons(_show({1: 1}), language: 'ja-JP');
    expect(client.requests.skip(4), [(41, 1, 'zh-CN'), (42, 1, 'ja-JP')]);
  });

  test('部分分组不可用时保留标准季集和成功分组，再次请求只补失败分组', () async {
    final client = _CatalogClient()
      ..enableGroups = true
      ..failedGroup = 'dvd';
    final engine = TmdbScrapeEngine(client: client);
    final details = _show({1: 1});
    final partial = await engine.hydrateSeasons(details);
    expect(partial.episodeGroups.single.id, 'absolute');
    expect(partial.seasons.single.episodes.single.id, 101);
    client.failedGroup = null;
    final full = await engine.hydrateSeasons(details);
    expect(full.episodeGroups.map((group) => group.id), ['absolute', 'dvd']);
    expect(client.groupRequests, ['absolute', 'dvd', 'dvd']);
    expect(TmdbMetadata.fromJson(full.toJson()), full);
  });

  test('集数变化时刷新目录，仅重抓变更的季和分组', () async {
    final client = _CatalogClient()..enableGroups = true;
    final engine = TmdbScrapeEngine(client: client);
    await engine.hydrateSeasons(_show({1: 1, 2: 1}));
    client.counts[2] = 2;
    client.dvdTitle = '修订版';
    final updated = await engine.hydrateSeasons(_show({1: 1, 2: 2}));
    expect(client.requests.map((item) => item.$2), [1, 2, 2]);
    expect(client.groupLists, 2);
    expect(client.groupRequests, ['absolute', 'dvd', 'dvd']);
    expect(updated.episodeGroups.last.name, '修订版');
  });

  group('临时 Hive 目录', () {
    late Directory directory;
    setUp(() async {
      directory = await Directory.systemTemp.createTemp('tmdb_catalog_test_');
      await Hive.openBox<Object?>('setting', path: directory.path);
    });
    tearDown(() async {
      await Hive.close();
      await directory.delete(recursive: true);
    });

    test('不同入口共享请求，重启后复用季和分组，清理后按需重建', () async {
      final client = _CatalogClient()..enableGroups = true;
      final details = _show({1: 1});
      final hydrated = await Future.wait([
        TmdbScrapeEngine(client: client).hydrateSeasons(details),
        TmdbScrapeEngine(client: client).hydrateSeasons(details),
      ]);
      expect(client.requests, hasLength(1));
      expect(client.groupRequests, ['absolute', 'dvd']);
      await Hive.close();
      await Hive.openBox<Object?>('setting', path: directory.path);
      final engine = TmdbScrapeEngine(client: client);
      expect(await engine.hydrateSeasons(details), hydrated.first);
      expect(client.requests, hasLength(1));
      expect(client.groupRequests, hasLength(2));
      await TmdbCatalogCache.clearApplication();
      expect(Hive.lazyBox<String>(TmdbCatalogCache.boxName).isEmpty, isTrue);
      await engine.hydrateSeasons(details);
      expect(client.requests, hasLength(2));
      expect(client.groupRequests, hasLength(4));
    });

    test('季数超过内存条目上限时仍只补失败季，缓存按季独立保存', () async {
      final client = _CatalogClient()
        ..enableGroups = true
        ..failing.add(2);
      final engine = TmdbScrapeEngine(client: client);
      final show = _show({for (var i = 0; i < 260; i++) i: 1});
      await engine.hydrateSeasons(show);
      client.failing.clear();
      final full = await engine.hydrateSeasons(show);
      expect(full.seasons, hasLength(260));
      expect(client.maxActive, lessThanOrEqualTo(4));
      expect(client.requests.skip(260), [(42, 2, 'zh-CN')]);
      expect(client.groupLists, 1);
      expect(client.groupRequests, ['absolute', 'dvd']);
      expect(Hive.lazyBox<String>(TmdbCatalogCache.boxName).length, 263);
    });

    test('重启时从磁盘读回只剩一小时的资料，一小时后按原定时间更新', () async {
      var now = DateTime.utc(2026);
      final client = _CatalogClient()..enableGroups = true;
      TmdbScrapeEngine engine() => TmdbScrapeEngine(
            client: client,
            catalogCache:
                TmdbCatalogCache(directory: directory.path, now: () => now),
          );
      final details = _show({1: 1});
      await engine().hydrateSeasons(details);
      now = now.add(const Duration(hours: 23));
      final restarted = engine();
      await restarted.hydrateSeasons(details);
      expect(client.requests, hasLength(1));
      expect(client.groupRequests, hasLength(2));
      now = now.add(const Duration(hours: 1));
      await restarted.hydrateSeasons(details);
      expect(client.requests, hasLength(2));
      expect(client.groupRequests, hasLength(4));
    });

    test('旧缓存过期后季度返回 404，不能在后续断网时重新带出已撤销剧集', () async {
      var now = DateTime.utc(2026);
      final client = _CatalogClient();
      final engine = TmdbScrapeEngine(
          client: client,
          catalogCache:
              TmdbCatalogCache(directory: directory.path, now: () => now));
      final details = _show({1: 1, 2: 1});
      await engine.hydrateSeasons(details);
      now = now.add(const Duration(days: 2));
      client.missing.add(2);
      final removed = await engine.hydrateSeasons(details);
      expect(removed.seasons.single.seasonNumber, 1);
      client.missing.clear();
      client.failing.add(2);
      final offline = await engine.hydrateSeasons(details);
      expect(offline.seasons.last.episodes, isEmpty);
      expect(offline.seasons.last.needsRetry, isTrue);
    });

    test('过期资料在断网时可回退，连网后重试，换季 ID 不回退旧集', () async {
      var now = DateTime.utc(2026);
      final client = _CatalogClient();
      final engine = TmdbScrapeEngine(
        client: client,
        catalogCache:
            TmdbCatalogCache(directory: directory.path, now: () => now),
      );
      final details = _show({1: 1});
      await engine.hydrateSeasons(details);
      now = now.add(const Duration(days: 2));
      client.failing.add(1);
      final offline = await engine.hydrateSeasons(details);
      expect(offline.seasons.single.needsRetry, isTrue);
      expect(offline.seasons.single.episodes.single.id, 101);
      final changed = await engine.hydrateSeasons(
          details.copyWith(seasons: [details.seasons.single.copyWith(id: 99)]));
      expect(changed.seasons.single.episodes, isEmpty);
      client.failing.clear();
      final recovered = await engine.hydrateSeasons(details);
      expect(recovered.seasons.single.needsRetry, isFalse);
      expect(client.requests, hasLength(4));
    });

    test('清除执行时尚未完成的请求不能回填缓存', () async {
      final cache = TmdbCatalogCache.forRequests(
        TmdbScrapeEngine(client: _CatalogClient()).cache,
      );
      final started = Completer<void>();
      final response = Completer<TmdbSeasonMetadata>();
      Future<TmdbSeasonMetadata> load() {
        started.complete();
        return response.future;
      }

      final first = cache.getOrLoad<TmdbSeasonMetadata>(
        key: 'tv|42|zh-CN|season|1',
        revision: '1',
        load: load,
        decode: TmdbSeasonMetadata.fromJson,
        encode: (season) => season.toJson(),
      );
      await started.future;
      await TmdbCatalogCache.clearApplication();
      response.complete(_show({1: 1}).seasons.single);
      await first;
      expect(Hive.lazyBox<String>(TmdbCatalogCache.boxName).isEmpty, isTrue);
    });

    test('清理时旧批次仍在排队的季和分组也不会回填，新批次可重新缓存', () async {
      final started = Completer<void>();
      final gate = Completer<void>();
      final client = _CatalogClient()..enableGroups = true;
      client.beforeSeason = () {
        if (client.requests.length == 4) started.complete();
        return gate.future;
      };
      final engine = TmdbScrapeEngine(client: client);
      final show = _show({for (var i = 0; i < 6; i++) i: 1});
      final inProgress = engine.hydrateSeasons(show);
      await started.future;
      await TmdbCatalogCache.clearApplication();
      gate.complete();
      final old = await inProgress;
      expect(old.seasons.every((season) => !season.needsRetry), isTrue);
      expect(old.episodeGroups, hasLength(2));
      final box = Hive.lazyBox<String>(TmdbCatalogCache.boxName);
      expect(box.isEmpty, isTrue);
      await engine.hydrateSeasons(show);
      expect(box.length, 9);
      expect(client.requests, hasLength(12));
      expect(client.groupRequests, hasLength(4));
    });
  });
}

TmdbMetadata _show(Map<int, int> counts,
    {int id = 42, TmdbMediaType type = TmdbMediaType.tv}) {
  return TmdbMetadata(
    id: id,
    mediaType: type,
    title: '测试剧',
    language: 'zh-CN',
    matchedAt: DateTime.utc(2026),
    matchConfidence: 1,
    seasons: [
      for (final entry in counts.entries)
        TmdbSeasonMetadata(
          id: 10 + entry.key,
          seasonNumber: entry.key,
          name: '第 ${entry.key} 季摘要',
          episodeCount: entry.value,
        ),
    ],
  );
}

class _CatalogClient extends Fake
    implements
        ITmdbClient,
        ITmdbClientCapabilities,
        ITmdbEpisodeGroupCapabilities {
  final requests = <(int, int, String)>[];
  final groupRequests = <String>[];
  final failing = <int>{};
  final missing = <int>{};
  final counts = <int, int>{};
  var enableGroups = false;
  var groupLists = 0;
  var dvdTitle = 'DVD';
  String? failedGroup;
  Future<void> Function()? beforeSeason;
  int active = 0;
  int maxActive = 0;

  @override
  Future<TmdbSeasonMetadata> seasonDetails(
    int id,
    int seasonNumber, {
    String language = 'zh-CN',
  }) async {
    requests.add((id, seasonNumber, language));
    active++;
    if (active > maxActive) maxActive = active;
    await beforeSeason?.call();
    await Future<void>.delayed(Duration.zero);
    active--;
    if (missing.contains(seasonNumber)) {
      final options = RequestOptions(path: '/tv/$id/season/$seasonNumber');
      throw DioException.badResponse(
          statusCode: 404,
          requestOptions: options,
          response: Response<void>(requestOptions: options, statusCode: 404));
    }
    if (failing.contains(seasonNumber)) throw StateError('临时断网');
    final count = counts[seasonNumber] ?? 1;
    return TmdbSeasonMetadata(
      id: 10 + seasonNumber,
      seasonNumber: seasonNumber,
      name: '第 $seasonNumber 季',
      aliases: ['Season $seasonNumber'],
      episodeCount: count,
      episodes: [
        for (var i = 1; i <= count; i++)
          TmdbEpisodeMetadata(
            id: seasonNumber * 100 + i,
            episodeNumber: i,
            name: '集 $i',
            runtime: 42,
            aliases: ['Episode $i'],
          ),
      ],
    );
  }

  @override
  Future<List<TmdbEpisodeGroup>> episodeGroups(int seriesId) async {
    groupLists++;
    return enableGroups
        ? [
            const TmdbEpisodeGroup(id: 'absolute', name: '绝对集号', type: 2),
            TmdbEpisodeGroup(id: 'dvd', name: dvdTitle, type: 3),
          ]
        : const [];
  }

  @override
  Future<TmdbEpisodeGroup> episodeGroupDetails(
      int seriesId, TmdbEpisodeGroup group) async {
    groupRequests.add(group.id);
    if (group.id == failedGroup) throw StateError('分组暂不可用');
    return TmdbEpisodeGroup(
      id: group.id,
      name: group.name,
      type: group.type,
      entries: const [
        TmdbEpisodeGroupEntry(
          episodeId: 101,
          seasonNumber: 1,
          episodeNumber: 1,
          groupOrder: 1,
          order: 0,
          groupName: '第一部',
        ),
      ],
    );
  }
}

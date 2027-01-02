import 'dart:async';

import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/features/episode_matching/application/episode_repair_service.dart';
import 'package:kanyingyin/features/episode_matching/presentation/episode_repair_page.dart';
import 'package:kanyingyin/modules/cloud/cloud_episode_match_rule.dart';
import 'package:kanyingyin/modules/cloud/cloud_media_index_item.dart';
import 'package:kanyingyin/modules/cloud/cloud_resource_tmdb_record.dart';
import 'package:kanyingyin/modules/cloud/cloud_source.dart';
import 'package:kanyingyin/modules/cloud/cloud_work_tmdb_record.dart';
import 'package:kanyingyin/modules/local/local_media_index_item.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/repositories/cloud_episode_match_rule_repository.dart';
import 'package:kanyingyin/repositories/cloud_media_index_repository.dart';
import 'package:kanyingyin/repositories/cloud_resource_tmdb_repository.dart';
import 'package:kanyingyin/repositories/cloud_source_repository.dart';
import 'package:kanyingyin/repositories/cloud_work_tmdb_repository.dart';
import 'package:kanyingyin/repositories/local_media_index_repository.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_options.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_subject.dart';

final _date = DateTime.utc(2026, 2);
const _root = r'D:\动画';

TmdbMetadata _show({int id = 70878, bool complete = true}) => TmdbMetadata(
      id: id,
      mediaType: TmdbMediaType.tv,
      title: '埃罗芒阿老师',
      language: 'zh-CN',
      matchedAt: _date,
      matchConfidence: 1,
      seasons: [
        for (final season in [0, 1, 2])
          TmdbSeasonMetadata(
            id: 100 + season,
            seasonNumber: season,
            name: '第 $season 季',
            episodeCount: 2,
            episodes: [
              if (complete)
                for (final episode in [1, 2])
                  TmdbEpisodeMetadata(
                      id: 1 + season * 10 + episode,
                      episodeNumber: episode,
                      name: '故事 $season-$episode'),
            ],
          ),
      ],
    );

LocalMediaIndexItem _local(String name,
        {bool manual = false, int id = 70878}) =>
    LocalMediaIndexItem(
      path: '$_root\\老师\\$name',
      parentPath: '$_root\\老师',
      sourcePath: _root,
      name: name,
      size: 1000,
      modified: _date,
      indexedAt: _date,
      seriesName: '老师',
      seasonNumber: 1,
      episodeNumber: 1,
      tmdb: _show(id: id, complete: false).copyWith(title: '我的标题'),
      titleLocked: true,
      manualOverride: manual,
    );

CloudMediaIndexItem _cloud(String source, String name) => CloudMediaIndexItem(
      sourceId: source,
      remoteId: name,
      remotePath: '/剧集/$name',
      name: name,
      size: 1000,
      modifiedAt: _date,
      workKey: '$source|老师',
      seriesName: '老师',
      seasonNumber: 1,
      episodeNumber: 1,
      mediaType: CloudMediaType.episode,
      tmdbId: 70878,
    );

final class _LocalStorage implements LocalMediaIndexStorage {
  final _values = <String, Object?>{};
  @override
  Object? read(String key, {Object? defaultValue}) =>
      _values[key] ?? defaultValue;
  @override
  Future<void> write(String key, Object? value) async => _values[key] = value;
  @override
  Future<void> delete(String key) async => _values.remove(key);
}

final class _Fixture {
  final local = LocalMediaIndexRepository(storage: _LocalStorage());
  final cloud =
      CloudMediaIndexRepository(storage: MemoryCloudMediaIndexStorage());
  final works = CloudWorkTmdbRepository(storage: MemoryCloudWorkTmdbStorage());
  final resources =
      CloudResourceTmdbRepository(storage: MemoryCloudResourceTmdbStorage());
  final sources = CloudSourceRepository(storage: MemoryCloudSourceStorage());
  final rules = CloudEpisodeMatchRuleRepository(
      storage: MemoryCloudEpisodeMatchRuleStorage());
  final calls = <int>[];
  TmdbScrapeOptions settings = const TmdbScrapeOptions.defaults();
  EpisodeRepairCatalogLoader? loader;
  late final service = EpisodeRepairService(
    localIndex: local,
    cloudIndex: cloud,
    sources: sources,
    works: works,
    resources: resources,
    rules: rules,
    options: () => settings,
    loadCatalog: (id, seasons, language) async {
      calls.add(id);
      if (loader != null) return loader!(id, seasons, language);
      return _show(id: id);
    },
  );

  Future<void> addCloud(String source, List<String> names) async {
    await sources.save(CloudSource(
        id: source,
        type: CloudSourceType.quark,
        name: source,
        baseUrl: '',
        rootPaths: const ['/剧集']));
    await works.upsert(CloudWorkTmdbRecord.matched(
        sourceId: source,
        workKey: '$source|老师',
        workRootId: 'dir',
        workRootPath: '/剧集',
        remoteName: '老师',
        metadata: _show(complete: false),
        checkedAt: _date));
    await cloud.replaceSource(source,
        [for (final name in names) _cloud(source, name)], {}, {}, ['/剧集']);
  }

  Future<void> protect(String source, String name) =>
      rules.upsert(CloudEpisodeMatchRule.keepOriginal(
          sourceId: source,
          remoteId: name,
          remotePath: '/剧集/$name',
          tmdbId: 70878,
          updatedAt: _date));

  Future<EpisodeRepairPreview> preview() async =>
      (await service.preview(await service.inventory()))!;
}

void main() {
  test('同根目录的自动电影仅在特别篇标题唯一时改归剧集，人工电影保留', () async {
    final f = _Fixture();
    final show = _show(id: 86031).copyWith(
      title: '石纪元',
      aliases: ['Dr. Stone'],
      seasons: [
        const TmdbSeasonMetadata(
          id: 90,
          seasonNumber: 0,
          name: '特别篇',
          episodeCount: 1,
          episodes: [
            TmdbEpisodeMetadata(
                id: 903,
                episodeNumber: 3,
                name: '龙水',
                aliases: ['Ryusui'],
                runtime: 55),
          ],
        ),
        _show().seasons[1],
      ],
    );
    final movie = TmdbMetadata.fromJson({
      ..._show(id: 130).toJson(),
      'title': '旧电影',
      'mediaType': 'movie',
      'seasons': <Object>[],
    });
    const dir = '$_root\\石纪元';
    LocalMediaIndexItem file(String name, {bool manual = false}) =>
        LocalMediaIndexItem(
          name: name,
          path: '$dir\\$name',
          parentPath: dir,
          sourcePath: _root,
          size: 1000,
          modified: _date,
          indexedAt: _date,
          seriesName: name,
          tmdb: movie,
          scrapeStatus: TmdbScrapeStatus.matched,
          tmdbMatchOrigin:
              manual ? TmdbMatchOrigin.manual : TmdbMatchOrigin.automatic,
        );
    final special = file('[Dr. Stone Ryuusui][1080p].mkv');
    final other = file('其他电影.mkv');
    final manual = file('Dr. Stone Ryusui.mkv', manual: true);
    await f.local.saveForSource(_root, [
      LocalMediaIndexItem(
        name: '01.mkv',
        path: '$dir\\Season 1\\01.mkv',
        parentPath: '$dir\\Season 1',
        sourcePath: _root,
        size: 1000,
        modified: _date,
        indexedAt: _date,
        seriesName: '石纪元',
        seasonNumber: 1,
        episodeNumber: 1,
        tmdb: show,
        scrapeStatus: TmdbScrapeStatus.matched,
      ),
      special,
      other,
      manual,
    ]);
    f.loader = (_, __, ___) async => show.copyWith(matchConfidence: 0);
    final preview = await f.preview();
    final change = preview.rows
        .singleWhere((row) => row.status == EpisodeRepairStatus.change);
    expect(change.name, special.name);
    expect(change.title, contains('旧电影'));
    expect(change.title, contains('石纪元'));
    expect(f.local.getByPath(special.path)?.effectiveTmdbIdentity, 'movie:130');
    expect((await f.service.apply(preview)).local, 1);
    final repaired = f.local.getByPath(special.path)!;
    expect(repaired.effectiveTmdbIdentity, 'tv:86031');
    expect(repaired.tmdb?.matchConfidence, 1);
    expect((
      repaired.seasonNumber,
      repaired.episodeNumber,
      repaired.tmdbEpisodeName
    ), (
      0,
      3,
      '龙水'
    ));
    for (final item in [other, manual]) {
      expect(f.local.getByPath(item.path)?.effectiveTmdbIdentity, 'movie:130');
    }
    expect((await f.preview()).count(EpisodeRepairStatus.change), 0);
  });

  test('网盘同根无编号特别篇补齐作品键和季集，关闭集名后重复分析仍一致', () async {
    final f = _Fixture();
    f.settings = f.settings.copyWith(scrapeEpisodeNames: false);
    await f.addCloud('a', []);
    const name = '[老师][特别的约定].mkv';
    await f.cloud.replaceSource('a', [
      CloudMediaIndexItem(
          sourceId: 'a',
          remoteId: name,
          remotePath: '/剧集/$name',
          name: name,
          seriesName: '老师',
          size: 1000,
          modifiedAt: _date,
          mediaType: CloudMediaType.movie),
    ], {}, {}, [
      '/剧集'
    ]);
    final show = _show();
    f.loader = (_, __, ___) async => show.copyWith(seasons: [
          show.seasons.first.copyWith(episodes: [
            show.seasons.first.episodes.first.copyWith(name: '特别的约定'),
            show.seasons.first.episodes.last,
          ]),
          ...show.seasons.skip(1),
        ]);
    final preview = await f.preview();
    expect(preview.rows.single.status, EpisodeRepairStatus.change);
    expect((await f.service.apply(preview)).cloud, 1);
    final item = (await f.cloud.getBySource('a')).single;
    expect((item.workKey, item.workRootId, item.workRootPath),
        ('a|老师', 'dir', '/剧集'));
    expect((item.seasonNumber, item.episodeNumber, item.tmdbId), (0, 1, 70878));
    expect(item.displayName, '埃罗芒阿老师 S00E01.mkv');
    expect(
        (await f.preview()).rows.single.status, EpisodeRepairStatus.unchanged);
  });

  test('旧库借用本地和网盘的人工锚点，仅调整同目录的其他集', () async {
    final f = _Fixture();
    await f.local.saveForSource(_root, [
      _local('01.mkv', manual: true).copyWith(seasonNumber: 2),
      _local('02.mkv').copyWith(episodeNumber: 2),
    ]);
    await f.addCloud('a', ['01.mkv', '02.mkv']);
    await f.rules.upsert(CloudEpisodeMatchRule.mapped(
      sourceId: 'a',
      remoteId: '01.mkv',
      remotePath: '/剧集/01.mkv',
      tmdbId: 70878,
      seasonNumber: 2,
      episodeNumber: 1,
      updatedAt: _date,
    ));
    final preview = await f.preview();
    expect(preview.count(EpisodeRepairStatus.protected), 2);
    expect(preview.count(EpisodeRepairStatus.change), 2);
    final applied = await f.service.apply(preview);
    expect((applied.local, applied.cloud), (1, 1));
    expect(f.local.getAll().last.seasonNumber, 2);
    final cloud = await f.cloud.getBySource('a');
    expect(cloud.first.seasonNumber, 1);
    expect((cloud.last.seasonNumber, cloud.last.episodeNumber), (2, 2));
  });

  test('预览共用一份目录，确认后仅更新可核对的条目，重复分析没有调整', () async {
    final f = _Fixture();
    await f.local.saveForSource(_root, [
      _local('[OVA][01].mkv'),
      _local('S00E400.mkv'),
      _local('S02E02.mkv', manual: true),
    ]);
    await f.addCloud('a', ['[OVA][02].mkv', 'S02E01.mkv']);
    await f.protect('a', 'S02E01.mkv');
    final plan = await f.preview();
    expect(f.calls, [70878]);
    expect(plan.count(EpisodeRepairStatus.change), 2);
    expect(plan.count(EpisodeRepairStatus.protected), 2);
    expect(plan.count(EpisodeRepairStatus.pending), 1);
    expect(f.local.getAll().every((item) => item.seasonNumber == 1), isTrue);
    expect((await f.cloud.getBySource('a')).first.seasonNumber, 1);
    expect(
        (await f.works.get('a|老师'))!.metadata!.seasons.first.episodes, isEmpty);
    final result = await f.service.apply(plan);
    expect((result.local, result.cloud, result.failed, result.skipped),
        (1, 1, 0, 0));
    final local = f.local.getAll().firstWhere((i) => i.name.contains('OVA'));
    expect((local.seasonNumber, local.episodeNumber, local.tmdbEpisodeName),
        (0, 1, '故事 0-1'));
    expect(local.tmdb?.title, '我的标题');
    expect(local.titleLocked, isTrue);
    final cloud = await f.cloud.getBySource('a');
    expect((cloud.first.seasonNumber, cloud.first.episodeNumber), (0, 2));
    expect(cloud.last.seasonNumber, 1);
    expect((await f.works.get('a|老师'))!.metadata!.seasons.first.episodes,
        hasLength(2));
    expect((await f.preview()).count(EpisodeRepairStatus.change), 0);
  });

  test('目录包含来源身份，跨来源同路径与其他作品均不发请求', () async {
    final f = _Fixture();
    await f.local.saveForSource(_root, [_local('S02E01.mkv', id: 51)]);
    for (final source in ['a', 'b']) {
      await f.addCloud(source, ['S02E01.mkv']);
    }
    final inventory = await f.service.inventory();
    final selected =
        inventory.directories.keys.singleWhere((d) => d.$1 == 'cloud:b');
    final plan = (await f.service.preview(inventory, directory: selected))!;
    expect(plan.rows.single.directory, 'b · /剧集');
    expect(f.calls, [70878]);
    expect((await f.service.apply(plan)).cloud, 1);
    expect((await f.cloud.getBySource('a')).single.seasonNumber, 1);
    expect((await f.cloud.getBySource('b')).single.seasonNumber, 2);
    expect(
        (await f.service.preview(inventory, tmdbId: 51))!.rows, hasLength(1));
    expect(f.calls, [70878, 51]);
  });

  test('确认前已改为手动或切换作品的文件跳过，其他结果可单独提交', () async {
    final f = _Fixture();
    final original = _local('S02E01.mkv');
    await f.local.saveForSource(_root, [original, _local('S02E02.mkv')]);
    await f.addCloud('a', ['[OVA][01].mkv']);
    await f.addCloud('b', ['[OVA][02].mkv']);
    final plan = await f.preview();
    await f.local.updateItem(original.copyWith(manualOverride: true));
    await f.protect('a', '[OVA][01].mkv');
    final work = (await f.works.get('b|老师'))!;
    await f.works.upsert(work.withMetadata(_show(id: 333)));
    final result = await f.service.apply(plan);
    expect((result.local, result.cloud, result.skipped), (1, 0, 3));
    expect(f.local.getByPath(original.path)?.manualOverride, isTrue);
    expect((await f.works.get('b|老师'))!.metadata?.id, 333);
    expect((await f.cloud.getBySource('a')).single.seasonNumber, 1);
    expect((await f.cloud.getBySource('b')).single.seasonNumber, 1);
  });

  test('预览之后新增的单文件人工资料优先于原先的目录匹配', () async {
    final f = _Fixture();
    await f.addCloud('a', ['S02E01.mkv']);
    final plan = await f.preview();
    expect(plan.count(EpisodeRepairStatus.change), 1);
    final item = (await f.cloud.getBySource('a')).single;
    await f.resources.upsert(CloudResourceTmdbRecord.matched(
      sourceId: item.sourceId,
      remoteId: item.remoteId,
      remotePath: item.remotePath,
      displayName: item.name,
      resourceKind: CloudResourceKind.standaloneVideo,
      metadata: _show(id: 100),
      tmdbMatchOrigin: TmdbMatchOrigin.manual,
      checkedAt: _date,
    ));
    final result = await f.service.apply(plan);
    expect((result.cloud, result.skipped), (0, 1));
    expect((await f.cloud.getBySource('a')).single.seasonNumber, 1);
    expect(
        (await f.works.get('a|老师'))!.metadata!.seasons.first.episodes, isEmpty);
    expect((await f.resources.getAll()).single.tmdbId, 100);
  });

  test('旧库目录的总集数与作品冲突，开头几集和其他正片一起待核对', () async {
    final f = _Fixture();
    final names = [
      for (var i = 1; i <= 45; i++) '${i.toString().padLeft(2, '0')}.mkv'
    ];
    await f.local
        .saveForSource(_root, names.map((name) => _local(name)).toList());
    await f.addCloud('a', names);
    f.loader = (_, __, ___) async => _show().copyWith(seasons: [
          _show().seasons[1].copyWith(episodeCount: 3, episodes: [
            ..._show().seasons[1].episodes,
            const TmdbEpisodeMetadata(id: 14, episodeNumber: 3, name: '尾声'),
          ]),
        ]);
    final preview = await f.preview();
    expect(preview.count(EpisodeRepairStatus.pending), 90);
    expect(preview.rows.every((row) => row.reason.contains('超出整部剧')), isTrue);
    final result = await f.service.apply(preview);
    expect((result.local, result.cloud), (0, 0));
  });

  test('断网、资料不全、返回错误作品和取消均保留索引，可重新分析', () async {
    final f = _Fixture();
    await f.local.saveForSource(_root, [_local('[OVA][02].mkv')]);
    for (final loader in <EpisodeRepairCatalogLoader>[
      (id, seasons, language) async => throw TimeoutException('超时'),
      (id, seasons, language) async => _show(complete: false),
      (id, seasons, language) async => _show(id: 33),
    ]) {
      f.loader = loader;
      final preview = await f.preview();
      expect(preview.rows.single.status, EpisodeRepairStatus.failed);
      expect((await f.service.apply(preview)).local, 0);
    }
    f.loader = null;
    var cancelled = false;
    final result = await f.service.preview(await f.service.inventory(),
        cancelled: () => cancelled,
        progress: (done, total) => cancelled = done == total);
    expect(result, isNull);
    expect(f.local.getAll().single.seasonNumber, 1);
    expect((await f.preview()).count(EpisodeRepairStatus.change), 1);
  });

  test('独立视频用完整身份核对资料，电影重号不能借用同号电视剧', () async {
    final f = _Fixture();
    await f.addCloud('a', ['S02E01.mkv', 'S02E02.mkv']);
    await f.works.removeSource('a');
    for (final item in await f.cloud.getBySource('a')) {
      final show = _show(complete: false);
      await f.resources.upsert(CloudResourceTmdbRecord.matched(
        sourceId: item.sourceId,
        remoteId: item.remoteId,
        remotePath: item.remotePath,
        displayName: item.name,
        resourceKind: CloudResourceKind.standaloneVideo,
        metadata: item.name == 'S02E01.mkv'
            ? show
            : TmdbMetadata.fromJson({...show.toJson(), 'mediaType': 'movie'}),
        checkedAt: _date,
        customTitle: '自定义作品',
      ));
    }
    final plan = await f.preview();
    expect(plan.rows.single.name, 'S02E01.mkv');
    expect((await f.service.apply(plan)).cloud, 1);
    final records = await f.resources.getAll();
    expect(records.first.seasons.first.episodes, hasLength(2));
    expect(records.first.customTitle, '自定义作品');
    expect(records.last.seasons.first.episodes, isEmpty);
    expect((await f.cloud.getBySource('a')).last.seasonNumber, 1);
  });

  testWidgets('窄屏修复页查目录、预览、取消和再次确认', (tester) async {
    final f = _Fixture();
    await f.local.saveForSource(_root, [_local('[OVA][01].mkv')]);
    await tester.binding.setSurfaceSize(const Size(405, 680));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var refreshed = 0;
    await tester.pumpWidget(MaterialApp(
        home: EpisodeRepairPage(
            service: f.service,
            onApplied: (result) async => refreshed += result.local)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('单个目录'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('本地 ·'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('开始分析'));
    await tester.pumpAndSettle();
    expect(find.textContaining('S01E01 → S00E01'), findsOneWidget);
    await tester.tap(find.text('应用 1 项调整'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(f.local.getAll().single.seasonNumber, 1);
    await tester.tap(find.text('应用 1 项调整'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认应用'));
    await tester.pumpAndSettle();
    expect(f.local.getAll().single.seasonNumber, 0);
    expect(refreshed, 1);
    expect(find.textContaining('已更新 1 个文件'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

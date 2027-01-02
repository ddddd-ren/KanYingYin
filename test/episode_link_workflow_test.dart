import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/features/episode_matching/application/cloud_episode_match_service.dart';
import 'package:kanyingyin/features/episode_matching/application/local_episode_match_service.dart';
import 'package:kanyingyin/features/episode_matching/application/local_episode_recognition.dart';
import 'package:kanyingyin/features/episode_matching/application/manual_episode_match_controller.dart';
import 'package:kanyingyin/features/episode_matching/domain/episode_link_plan.dart';
import 'package:kanyingyin/features/episode_matching/domain/manual_episode_match.dart';
import 'package:kanyingyin/features/episode_matching/presentation/episode_match_result.dart';
import 'package:kanyingyin/modules/cloud/cloud_media_index_item.dart';
import 'package:kanyingyin/modules/cloud/cloud_source.dart';
import 'package:kanyingyin/modules/local/local_media_index_item.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/repositories/cloud_episode_match_rule_repository.dart';
import 'package:kanyingyin/repositories/cloud_media_index_repository.dart';
import 'package:kanyingyin/repositories/cloud_work_tmdb_repository.dart';
import 'package:kanyingyin/repositories/local_media_index_repository.dart';
import 'package:kanyingyin/services/cloud/cloud_episode_index_repair.dart';
import 'package:kanyingyin/services/cloud/cloud_media_library.dart';
import 'package:kanyingyin/services/local_media_indexer.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_subject.dart';
import 'package:path/path.dart' as p;

const _show = '假面骑士 BLACK RX';
const _folder = '假面骑士Black RX';
const _source = CloudSource(
  id: 'quark-1',
  type: CloudSourceType.quark,
  name: '夸克',
  baseUrl: '',
  rootPaths: ['/$_folder'],
);

String _name(int n) =>
    'Kamen Rider Black RX ${n.toString().padLeft(2, '0')} (BD).mkv';

TmdbMetadata _metadata({int season = 1, int count = 47}) => TmdbMetadata(
      id: 12345,
      title: _show,
      originalTitle: 'Kamen Rider Black RX',
      language: 'zh-CN',
      mediaType: TmdbMediaType.tv,
      matchedAt: DateTime.utc(2026),
      matchConfidence: 1,
      seasons: [
        TmdbSeasonMetadata(
          id: season,
          seasonNumber: season,
          name: '第 $season 季',
          episodeCount: count,
          episodes: [
            for (var i = 1; i <= count; i++)
              TmdbEpisodeMetadata(id: i, episodeNumber: i, name: '片名 $i'),
          ],
        ),
      ],
    );

CloudMediaIndexItem _cloud(int n) => CloudMediaIndexItem(
      sourceId: _source.id,
      remoteId: '$n',
      remotePath: '/$_folder/${_name(n)}',
      name: _name(n),
      size: 1234,
      modifiedAt: DateTime.utc(2026),
      seriesName: 'Kamen Rider Black RX $n ( )',
      mediaType: CloudMediaType.movie,
      subtitlePaths: ['/$_folder/$n.srt'],
    );

LocalMediaIndexItem _local(int n) => LocalMediaIndexItem(
      path: 'D:\\Library\\$_folder\\${_name(n)}',
      name: _name(n),
      sourcePath: r'D:\Library',
      parentPath: 'D:\\Library\\$_folder',
      size: 1234,
      modified: DateTime.utc(2026),
      indexedAt: DateTime.utc(2026),
      seriesName: 'Kamen Rider Black RX $n ( )',
      subtitlePath: '$n.srt',
      originalNames: ['原始名称 $n'],
    );

ManualEpisodeAssignment _anchor(String id, int n, {int season = 1}) =>
    ManualEpisodeAssignment.mapped(
        resourceId: id, seasonNumber: season, episodeNumber: n);

Future<ManualEpisodeMatchController> _preview(
    List<ManualEpisodeMatchItem> items, String id,
    {TmdbMetadata? catalog, int episode = 14}) async {
  final metadata = catalog ?? _metadata();
  final controller = ManualEpisodeMatchController(
    items: items,
    selectedSeries: metadata,
    requestedIds: {id},
    loadDetails: (_, __, ___) async => metadata,
    loadSeason: (_, __, ___) async => fail('已经有完整目录，不得重复请求'),
  );
  addTearDown(controller.dispose);
  await controller.initialize();
  controller.assignEpisode(id, episode);
  return controller;
}

void main() {
  for (final (start, season) in [(1, 1), (1, 2), (25, 2), (101, 1)]) {
    test('文件 $start 对应 S${season}E1，下一集及跳集按真实目录推导', () {
      final files = [
        for (final n in [start + 3, start, start + 1]) _cloud(n)
      ];
      final plan = const EpisodeLinkPlanner().plan(
        metadata: _metadata(season: season, count: 4),
        items: files.map(CloudEpisodeIndexRepair.matchItem).toList(),
        anchors: [_anchor('$start', 1, season: season)],
      );
      expect(
          plan.automatic
              .map((a) => (a.resourceId, a.seasonNumber, a.episodeNumber)),
          unorderedEquals(
              [('${start + 1}', season, 2), ('${start + 3}', season, 4)]),
          reason: '待确认 ${plan.pendingIds}，建议 ${plan.proposals.length}');
    });
  }

  test('集数超出、资料不全或同组人工编号冲突时不得整批自动保存', () {
    final items = [
      for (var i = 1; i <= 4; i++) CloudEpisodeIndexRepair.matchItem(_cloud(i))
    ];
    final plan = const EpisodeLinkPlanner().plan(
        metadata: _metadata(count: 3),
        items: items,
        anchors: [_anchor('1', 1)]);
    expect(plan.automatic, isEmpty);
    expect(plan.pendingIds, contains('4'));
    expect(plan.proposals.map((a) => a.resourceId), containsAll(['2', '3']));
    final conflict = const EpisodeLinkPlanner().plan(
        metadata: _metadata(),
        items: items,
        anchors: [_anchor('1', 1), _anchor('3', 4)]);
    expect(conflict.automatic, isEmpty);
    expect(conflict.pendingIds, containsAll(['2', '4']));
  });

  test('取消冲突的人工集号后按剩余确认重新推导，取消过的文件保持未选', () async {
    final preview = await _preview([
      for (var i = 1; i <= 4; i++) CloudEpisodeIndexRepair.matchItem(_cloud(i)),
    ], '1', episode: 1);
    preview.setIncluded('2', false);
    preview.assignEpisode('3', 4);
    expect(preview.automaticIds, isEmpty);
    expect(preview.isPending('4'), isTrue);
    preview.setIncluded('3', false);
    expect(preview.automaticIds, {'4'});
    expect(preview.assignmentFor('4')?.episodeNumber, 4);
    expect(preview.excludedIds, {'2', '3'});
    preview.setIncluded('3', true);
    expect(preview.automaticIds, isEmpty);
    preview.clearAssignment('3');
    expect(preview.automaticIds, {'4'});
    expect(preview.assignmentFor('3'), isNull);
    preview.setIncluded('1', false);
    expect(preview.assignments, isEmpty);
    preview.setIncluded('1', true);
    expect(preview.automaticIds, {'4'});
  });

  test('整组选中后调整一集，旧的预选不会变成人工结果或跨目录联动', () async {
    final items = [
      for (var i = 1; i <= 4; i++)
        ManualEpisodeMatchItem(
          resourceId: '$i',
          originalName: _name(i),
          originalPath: '/$_folder/${_name(i)}',
          seriesKey: _show,
          automaticSeasonNumber: 1,
          automaticEpisodeNumber: i,
        ),
      ManualEpisodeMatchItem(
          resourceId: 'elsewhere',
          originalName: _name(5),
          originalPath: '/其他/${_name(5)}',
          seriesKey: _show,
          automaticSeasonNumber: 1,
          automaticEpisodeNumber: 5),
    ];
    final metadata = _metadata();
    final preview = ManualEpisodeMatchController(
      items: items,
      selectedSeries: metadata,
      requestedIds: items.map((e) => e.resourceId).toSet(),
      loadDetails: (_, __, ___) async => metadata,
      loadSeason: (_, __, ___) async => fail('目录已完整'),
    );
    addTearDown(preview.dispose);
    await preview.initialize();
    expect(preview.automaticIds, {'2', '3', '4'});
    expect(preview.isSelected('elsewhere'), isFalse);
    preview.assignEpisode('3', 4);
    expect(preview.assignments.single.resourceId, '3');
    expect(preview.isProposal('1'), isTrue);
    expect(preview.automaticIds, isEmpty);
    preview.setIncluded('1', true);
    preview.setIncluded('1', false);
    preview.includeProposals();
    expect(preview.automaticIds, isEmpty);
    expect(preview.isConfirmedProposal('2'), isTrue);
    expect(preview.isSelected('elsewhere'), isFalse);
    expect(preview.assignmentFor('2')?.episodeNumber, 3);
    expect(preview.assignmentFor('4')?.episodeNumber, 5);
  });

  test('单季目录只有少量文件但编号越界，也要整组预览', () {
    final plan = const EpisodeLinkPlanner().plan(
      metadata: _metadata(count: 4),
      items: [
        for (final n in [1, 2, 9]) CloudEpisodeIndexRepair.matchItem(_cloud(n))
      ],
      anchors: [_anchor('1', 1)],
    );
    expect(plan.automatic, isEmpty);
    expect(plan.proposals.single.resourceId, '2');
    expect(plan.pendingIds, {'9'});
  });

  test('本地离线修复拆散的旧电影和空括号，再用人工结果补齐并保留字幕与原名', () async {
    final db = LocalMediaIndexRepository(storage: _LocalStorage());
    final wrongMovie = TmdbMetadata.fromJson({
      ..._metadata().toJson(),
      'mediaType': 'movie',
      'id': 99,
      'seasons': <Object?>[],
    });
    final items = [
      for (var n = 1; n <= 47; n++)
        if (n == 14)
          _local(n).withEpisodeMapping(
              seasonNumber: 1,
              episodeNumber: n,
              manualOverride: true,
              metadata: _metadata(),
              matchOrigin: TmdbMatchOrigin.manual)
        else if (n == 13)
          _local(n).copyWith(
              tmdb: wrongMovie,
              tmdbIdentity: 'movie:99',
              tmdbMatchOrigin: TmdbMatchOrigin.automatic,
              scrapeStatus: TmdbScrapeStatus.matched)
        else
          _local(n),
    ];
    await db.saveForSource(r'D:\Library', items);
    const recognition = LocalEpisodeRecognition();
    expect(await recognition.repair(db), greaterThan(0));
    final result = db.getAll();
    expect(result.where((f) => f.manualOverride).single.id, items[13].id);
    expect(result.map((f) => f.effectiveTmdbIdentity).toSet(), {'tv:12345'});
    expect(result.map((f) => f.episodeNumber),
        unorderedEquals(List.generate(47, (i) => i + 1)));
    for (final item in result) {
      expect(item.subtitlePath, '${item.episodeNumber}.srt');
      expect(item.originalNames, ['原始名称 ${item.episodeNumber}']);
      if (!item.manualOverride) expect(item.seriesName, 'Kamen Rider Black RX');
    }
    final library = const CloudMediaLibraryAggregator().build(
        localItems: result, cloudItems: const [], cloudSources: const []);
    expect(library.series.single.episodes, hasLength(47));
    expect(library.series.single.mediaType, TmdbMediaType.tv);
    expect(await recognition.repair(db), 0);
  });

  test('本地保存基于初始选择扩展，撤销后只保留手动集，刷新不重新继承', () async {
    final db = LocalMediaIndexRepository(storage: _LocalStorage());
    await db.saveForSource(
        r'D:\Library', [for (var n = 1; n <= 47; n++) _local(n)]);
    final items = db.getAll();
    final id = _local(14).id;
    final preview = await _preview(
        items.map(LocalEpisodeRecognition.matchItem).toList(), id);
    expect(preview.automaticIds, hasLength(46));
    final outcome = await LocalEpisodeMatchService(repository: db).save(
        resourceIds: [id],
        snapshot: {for (final item in items) item.id: item},
        assignments: preview.assignments,
        automaticIds: preview.automaticIds,
        metadata: preview.metadata,
        selectedSeasonNumber: 1);
    expect(db.getAll().where((f) => f.tmdb != null), hasLength(47));
    await outcome.undoAutomatic!();
    expect(db.getAll().where((f) => f.tmdb != null).single.id, id);
    expect(const LocalEpisodeRecognition().inherit(db.getAll()), isEmpty);
    expect(db.getAll().every((f) => f.episodeLinkDisabled), isTrue);
  });

  test('单文件仍可选择仅当前文件，后续新增集不会继承', () async {
    final db = LocalMediaIndexRepository(storage: _LocalStorage());
    final anchor = _local(14);
    await db.saveForSource(r'D:\Library', [anchor]);
    final preview =
        await _preview([LocalEpisodeRecognition.matchItem(anchor)], anchor.id);
    expect(preview.hasLinkPreview, isTrue);
    preview.setOnlyCurrent(true);
    await LocalEpisodeMatchService(repository: db).save(
        resourceIds: [anchor.id],
        assignments: preview.assignments,
        onlyCurrent: true,
        metadata: preview.metadata,
        selectedSeasonNumber: 1);
    expect(
        const LocalEpisodeRecognition().inherit([...db.getAll(), _local(15)]),
        isEmpty);
  });

  test('本地真实目录重扫继承人工偏移，新增集和另一作品分别处理', () async {
    final root = await Directory.systemTemp.createTemp('kyy_episode_inherit_');
    addTearDown(() => root.delete(recursive: true));
    final dir = await Directory(p.join(root.path, _folder)).create();
    final db = LocalMediaIndexRepository(storage: _LocalStorage());
    final indexer =
        LocalMediaIndexer(repository: db, minRecognizedVideoSizeBytes: 0);
    await File(p.join(dir.path, _name(25))).writeAsString('video');
    final initial = await indexer.indexSource(root.path);
    final anchor = initial.items.single;
    await LocalEpisodeMatchService(repository: db).save(
        resourceIds: [anchor.id],
        assignments: [_anchor(anchor.id, 1, season: 2)],
        metadata: _metadata(season: 2, count: 4),
        selectedSeasonNumber: 2);
    await File(p.join(dir.path, _name(26))).writeAsString('video 2');
    await File(p.join(dir.path, '另一部剧 26 (BD).mkv')).writeAsString('other');
    final refreshed = await indexer.indexSource(root.path);
    final next = refreshed.items.singleWhere((f) => f.name == _name(26));
    expect(
        (next.tmdb?.id, next.seasonNumber, next.episodeNumber), (12345, 2, 2));
    expect(refreshed.items.singleWhere((f) => f.name.startsWith('另一部剧')).tmdb,
        isNull);
    expect(db.getByPath(anchor.path)?.manualOverride, isTrue);
  });

  test('404 隐藏失效占位季，临时失败可重试并保留正常季选择', () async {
    final metadata = _metadata().copyWith(seasons: [
      const TmdbSeasonMetadata(
          id: 10, seasonNumber: 0, name: '特别篇', episodeCount: 1),
      _metadata().seasons.single,
      const TmdbSeasonMetadata(
          id: 2, seasonNumber: 2, name: '第二季', episodeCount: 1),
    ]);
    var retry = false;
    final controller = ManualEpisodeMatchController(
      items: [CloudEpisodeIndexRepair.matchItem(_cloud(14))],
      selectedSeries: metadata,
      requestedIds: const {'14'},
      loadDetails: (_, __, ___) async => metadata,
      loadSeason: (_, number, __) async {
        if (retry) return _metadata(season: 2, count: 1).seasons.single;
        final options = RequestOptions(path: '/secret');
        throw DioException(
            requestOptions: options,
            response: Response<void>(
                requestOptions: options, statusCode: number == 0 ? 404 : 503));
      },
    );
    addTearDown(controller.dispose);
    await controller.initialize();
    await controller.selectSeason(1);
    controller.assignEpisode('14', 14);
    await expectLater(controller.selectSeason(0), throwsA(isA<DioException>()));
    expect(controller.operationError, '未找到对应的作品或季度资料');
    expect(controller.canRetry, isFalse);
    expect(controller.availableSeasons.map((s) => s.seasonNumber), [1, 2]);
    await expectLater(controller.selectSeason(2), throwsA(isA<DioException>()));
    expect(controller.operationError, 'TMDB 服务暂时不可用');
    expect(controller.assignments.single.episodeNumber, 14);
    expect(controller.canRetry, isTrue);
    retry = true;
    await controller.retry();
    expect(controller.selectedSeasonNumber, 2);
    expect(controller.operationError, isNull);
  });

  testWidgets('查看 47 集匹配结果并撤销自动关联的 46 集', (tester) async {
    final controller = await _preview([
      for (var i = 1; i <= 47; i++)
        CloudEpisodeIndexRepair.matchItem(_cloud(i)),
    ], '14');
    var undoCount = 0;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Builder(
      builder: (context) => TextButton(
          onPressed: () {
            showEpisodeMatchResult(context, controller,
                undoAutomatic: () async {
              undoCount++;
            });
          },
          child: const Text('保存')),
    ))));
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.textContaining('自动关联另外 46 集，共 47 集'), findsOneWidget);
    await tester.tap(find.text('查看匹配结果'));
    await tester.pumpAndSettle();
    expect(find.text('《$_show》匹配结果'), findsOneWidget);
    await tester.tap(find.text('撤销自动匹配').last);
    await tester.pumpAndSettle();
    expect(undoCount, 1);
    expect(find.textContaining('保留本次人工确认的结果'), findsOneWidget);
  });

  group('网盘联动事务', () {
    late _CloudStorage storage;
    late CloudMediaIndexRepository db;
    late CloudEpisodeMatchRuleRepository rules;
    late CloudWorkTmdbRepository works;
    late CloudEpisodeMatchService service;
    late CloudEpisodeMatchSnapshot snapshot;
    late ManualEpisodeMatchController preview;

    setUp(() async {
      storage = _CloudStorage();
      db = CloudMediaIndexRepository(storage: storage);
      rules = CloudEpisodeMatchRuleRepository(
          storage: MemoryCloudEpisodeMatchRuleStorage());
      works = CloudWorkTmdbRepository(storage: MemoryCloudWorkTmdbStorage());
      service =
          CloudEpisodeMatchService(ruleRepository: rules, indexRepository: db);
      await db.replaceSource(
          _source.id,
          [
            for (var n = 1; n <= 47; n++) _cloud(n),
          ],
          {},
          {},
          _source.rootPaths);
      snapshot = await service.loadSnapshot(
          sourceId: _source.id,
          resourceIds: ['14'],
          expectedSeriesName: _show,
          includeSiblings: true);
      preview = await _preview(snapshot.items, '14');
    });

    Future<CloudEpisodeMatchSaveOutcome> save() => service.save(
        sourceId: _source.id,
        resourceIds: ['14'],
        snapshot: snapshot,
        assignments: preview.assignments,
        metadata: preview.metadata,
        selectedSeasonNumber: 1,
        automaticIds: preview.automaticIds,
        excludedIds: preview.excludedIds,
        onlyCurrent: preview.onlyCurrent,
        workRepository: works);

    test('手动第 14 集联动 46 集，聚为一个海报，撤销不会重扫复活', () async {
      expect(snapshot.items, hasLength(47));
      expect(preview.automaticIds, hasLength(46));
      final outcome = await save();
      final result = await db.getBySource(_source.id);
      expect(
          result.where((i) => i.manualEpisodeOverride).single.remoteId, '14');
      expect(
          result.every((f) =>
              f.tmdbId == 12345 && f.episodeNumber == int.parse(f.remoteId)),
          isTrue);
      expect(
          result.every(
              (f) => f.subtitlePaths.single.endsWith('/${f.remoteId}.srt')),
          isTrue);
      final records = await works.getAll();
      final library = const CloudMediaLibraryAggregator().build(
          localItems: const [],
          cloudItems: result,
          cloudSources: [_source],
          workRecordsByKey: {records.single.workKey: records.single});
      expect(library.series.single.episodes, hasLength(47));
      expect(library.series.single.mediaType, TmdbMediaType.tv);
      await outcome.undoAutomatic!();
      final restored = await db.getBySource(_source.id);
      expect(restored.where((f) => f.tmdbId != null).single.remoteId, '14');
      expect(restored.where((f) => f.episodeLinkExcluded), hasLength(46));
      final repair = await CloudEpisodeIndexRepair.load(
          sourceId: _source.id,
          items: restored,
          ruleRepository: rules,
          workRepository: works);
      expect(repair.repairs(restored), isEmpty);
    });

    test('取消勾选支持恢复，排除项不再继承，刷新可匹配新增同名文件', () async {
      preview.setIncluded('7', false);
      expect(preview.automaticIds, hasLength(45));
      preview.setIncluded('7', true);
      expect(preview.automaticIds, hasLength(46));
      preview.setIncluded('7', false);
      await save();
      final all = await db.getBySource(_source.id);
      final skipped = all.singleWhere((f) => f.remoteId == '7');
      expect(skipped.episodeLinkExcluded, isTrue);
      expect(skipped.tmdbId, isNull);
      final refreshed = [
        for (final f in all)
          if (f.remoteId != '8') f,
        _cloud(8)
      ];
      final repair = await CloudEpisodeIndexRepair.load(
          sourceId: _source.id,
          items: refreshed,
          ruleRepository: rules,
          workRepository: works);
      final changes = repair.repairs(refreshed);
      expect(changes[_cloud(8).remotePath]?.episodeNumber, 8);
      expect(changes.containsKey(skipped.remotePath), isFalse);
    });

    test('仅当前文件不改其他文件，规则禁止新集继承', () async {
      preview.setOnlyCurrent(true);
      expect(preview.assignments.single.resourceId, '14');
      await save();
      final result = await db.getBySource(_source.id);
      expect(result.where((i) => i.tmdbId != null).single.remoteId, '14');
      expect(
          (await rules.getBySource(_source.id)).single.linkSiblings, isFalse);
      expect(result.any((f) => f.episodeLinkExcluded), isFalse);
    });

    test('预览后文件变化，整批和规则都不写入', () async {
      await db.replaceSource(
          _source.id,
          [
            for (var n = 1; n <= 47; n++)
              if (n == 6)
                _cloud(n).copyWith(seriesName: '新人工名称')
              else
                _cloud(n),
          ],
          {},
          {},
          _source.rootPaths);
      await expectLater(save(), throwsStateError);
      expect(await works.getAll(), isEmpty);
      expect(await rules.getBySource(_source.id), isEmpty);
      expect((await db.getBySource(_source.id)).every((f) => f.tmdbId == null),
          isTrue);
    });

    test('索引写入后抛错，回滚作品、规则与索引', () async {
      storage.failAfterWrite = true;
      await expectLater(save(), throwsStateError);
      expect(await works.getAll(), isEmpty);
      expect(await rules.getBySource(_source.id), isEmpty);
      expect(storage.failAfterWrite, isFalse);
      expect((await db.getBySource(_source.id)).every((f) => f.tmdbId == null),
          isTrue);
    });
  });
}

final class _CloudStorage implements CloudMediaIndexStorage {
  Map<String, Object?> value = {};
  bool failAfterWrite = false;
  @override
  Object get synchronizationIdentity => this;
  @override
  Future<Map<String, Object?>> read() async => Map.of(value);
  @override
  Future<void> write(Map<String, Object?> next) async {
    value = Map.of(next);
    if (failAfterWrite) {
      failAfterWrite = false;
      throw StateError('索引落盘后故障');
    }
  }
}

final class _LocalStorage implements LocalMediaIndexStorage {
  final values = <String, Object?>{};
  @override
  Object? read(String key, {Object? defaultValue}) =>
      values[key] ?? defaultValue;
  @override
  Future<void> write(String key, Object? value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

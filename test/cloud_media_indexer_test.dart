import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/modules/cloud/cloud_file_entry.dart';
import 'package:kanyingyin/modules/cloud/cloud_episode_match_rule.dart';
import 'package:kanyingyin/modules/cloud/cloud_media_index_item.dart';
import 'package:kanyingyin/modules/cloud/cloud_series_match_rule.dart';
import 'package:kanyingyin/modules/cloud/cloud_source.dart';
import 'package:kanyingyin/modules/cloud/cloud_work_tmdb_record.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resource_collection.dart';
import 'package:kanyingyin/providers/cloud_library_controller.dart';
import 'package:kanyingyin/repositories/cloud_media_index_repository.dart';
import 'package:kanyingyin/repositories/cloud_episode_match_rule_repository.dart';
import 'package:kanyingyin/repositories/cloud_source_repository.dart';
import 'package:kanyingyin/repositories/cloud_series_match_rule_repository.dart';
import 'package:kanyingyin/services/cloud/cloud_credential_store.dart';
import 'package:kanyingyin/services/cloud/cloud_drive_client.dart';
import 'package:kanyingyin/services/cloud/cloud_episode_binding.dart';
import 'package:kanyingyin/services/cloud/cloud_remote_ref.dart';
import 'package:kanyingyin/services/cloud/cloud_media_indexer.dart';
import 'package:kanyingyin/services/cloud/cloud_work_tmdb_service.dart';
import 'package:kanyingyin/services/cloud/cloud_subtitle_cache.dart';
import 'package:kanyingyin/services/cloud/cloud_subtitle_session.dart';
import 'package:kanyingyin/services/cloud/cloud_playback_transport.dart';
import 'package:kanyingyin/services/tmdb/tmdb_episode_matcher.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_options.dart';
import 'package:path/path.dart' as p;

void main() {
  const source = CloudSource(
    id: 'openlist-a',
    type: CloudSourceType.openList,
    name: '家庭媒体库',
    baseUrl: 'https://drive.example.com',
    rootPaths: <String>['/动漫'],
  );

  test('合季目录按文件保留不同季度的同号剧集，不触发目录冲突', () async {
    final repository =
        CloudMediaIndexRepository(storage: MemoryCloudMediaIndexStorage());
    const dir = '/动漫/作品 S01-S02';
    await CloudMediaIndexer(repository: repository).scan(
      source: source,
      client: _FakeCloudClient({
        '/动漫': [_dir('show', dir)],
        dir: [
          for (final s in [1, 2])
            _file('s$s', '$dir/作品.S0${s}E01.mkv', size: _videoSize),
        ],
      }),
    );
    final files = await repository.getBySource(source.id);
    expect(files.map((i) => (i.seasonNumber, i.episodeNumber)),
        unorderedEquals([(1, 1), (2, 1)]));
    expect(files.any((i) => i.episodeMatchPending), isFalse);
    expect(files.map((i) => i.workKey).nonNulls.toSet(), hasLength(1));
  });

  test('含 TV全集+OVA 的两个目录保留 91 个正片及真正的 OVA', () async {
    final repository =
        CloudMediaIndexRepository(storage: MemoryCloudMediaIndexStorage());
    final entries = <String, List<CloudFileEntry>>{'/动漫': []};
    for (final (title, count) in [('魔神英雄传', 45), ('魔神英雄传2', 46)]) {
      final dir = '/动漫/[DBD-Raws][$title][01-${count}TV全集+OVA][1080P][BDRip]';
      entries['/动漫']!.add(_dir(title, dir));
      entries[dir] = [
        for (var n = 1; n <= count; n++)
          _file('$title-$n',
              '$dir/[DBD-Raws][$title][${n.toString().padLeft(2, '0')}][1080P][BDRip][HEVC-10bit][FLAC].mkv',
              size: _videoSize),
        _file('$title-ova', '$dir/[DBD-Raws][$title][OVA][01][1080P].mkv',
            size: _videoSize),
      ];
    }
    final indexer = CloudMediaIndexer(repository: repository);
    await indexer.scan(source: source, client: _FakeCloudClient(entries));
    final snapshot = await repository.snapshot(source.id);
    expect(snapshot.items.where((i) => i.mediaType == CloudMediaType.episode),
        hasLength(91));
    expect(snapshot.items.where((i) => i.mediaType == CloudMediaType.special),
        hasLength(2));
    final old = snapshot.items.map((item) {
      if (!item.remoteId.startsWith('魔神英雄传-')) return item;
      return item
          .withEpisodeMapping(
            seasonNumber: 0,
            episodeNumber: 1,
            keepOriginal: true,
            manualEpisodeOverride: item.remoteId == '魔神英雄传-2',
            tmdbId: 19612,
          )
          .copyWith(recognitionVersion: 16);
    }).toList();
    await repository.replaceSource(source.id, old, snapshot.fingerprints,
        snapshot.directoryEntries, snapshot.indexedRoots);
    await indexer.scan(source: source, client: _FakeCloudClient(entries));
    final results = await repository.getBySource(source.id);
    final auto = results.singleWhere((i) => i.remoteId == '魔神英雄传-20');
    // 新规则不能在重扫时重排已有匹配，包含旧版本自动识别的季集。
    expect((auto.mediaType, auto.episodeNumber), (CloudMediaType.special, 1));
    final manual = results.singleWhere((i) => i.remoteId == '魔神英雄传-2');
    expect((manual.seasonNumber, manual.episodeNumber), (0, 1));
    expect(manual.manualEpisodeOverride, isTrue);
  });

  test('独立演出与同目录正剧分开，重扫保留人工拆分且不继承给替换文件', () async {
    final repository =
        CloudMediaIndexRepository(storage: MemoryCloudMediaIndexStorage());
    const root = '/动漫/侍戦隊シンケンジャー';
    const dir = '$root/Season 1';
    const live = '$dir/[DAY][侍戦隊シンケンジャー　ファイナルライブツアー２０１０]'
        '[WEBrip][480P][X264 FLAC].mkv';
    const part = '$dir/[DAY][侍戦隊シンケンジャー][第四十幕 御大将出陣].mkv';
    final entries = {
      '/动漫': [_dir('show', root)],
      root: [_dir('s1', dir)],
      dir: [
        _file('live', live, size: _videoSize),
        _file('episode', part, size: _videoSize),
      ],
    };
    final rules = CloudEpisodeMatchRuleRepository(
        storage: MemoryCloudEpisodeMatchRuleStorage());
    final indexer = CloudMediaIndexer(
        repository: repository, episodeMatchRuleRepository: rules);
    await indexer.scan(source: source, client: _FakeCloudClient(entries));
    final snapshot = await repository.snapshot(source.id);
    final movie = snapshot.items.singleWhere((i) => i.remoteId == 'live');
    final episode = snapshot.items.singleWhere((i) => i.remoteId == 'episode');
    expect((movie.mediaType, movie.seasonNumber, movie.episodeNumber),
        (CloudMediaType.movie, null, null));
    expect(movie.workKey, isNot(episode.workKey));
    expect((episode.seasonNumber, episode.episodeNumber), (1, 40));
    final bound = movie.copyWith(
      workKey: '${source.id}|work|bound-movie-985946|example',
      workRootId: 'live',
      workRootPath: live,
      tmdbId: 985946,
      tmdbTitle: '独立演出',
      posterCachePath: 'film.jpg',
      displayName: '独立演出.mkv',
      recognitionVersion: 16,
    );
    await rules.upsert(CloudEpisodeMatchRule.mapped(
      sourceId: source.id,
      remoteId: 'live',
      remotePath: live,
      tmdbId: 985946,
      seasonNumber: 1,
      episodeNumber: 40,
      updatedAt: DateTime.utc(2026),
    ));
    await repository.replaceSource(
        source.id,
        [bound, episode],
        snapshot.fingerprints,
        snapshot.directoryEntries,
        snapshot.indexedRoots);
    entries[dir]![0] = _file('live', live, size: _videoSize + 1);
    await indexer.scan(source: source, client: _FakeCloudClient(entries));
    final rebound = (await repository.getBySource(source.id))
        .singleWhere((i) => i.remoteId == 'live');
    expect(rebound.workKey, bound.workKey);
    expect(rebound.workRootPath, live);
    expect(rebound.mediaType, CloudMediaType.movie);
    expect(rebound.episodeNumber, isNull);
    expect(rebound.displayName, '独立演出.mkv');
    expect(rebound.posterCachePath, 'film.jpg');
    expect(rebound.size, _videoSize + 1);
    expect(rebound.needsRecognitionRefresh, isFalse);

    // 未拆分的旧电影也不能因数字 ID 相同被剧集规则重新覆盖。
    final saved = await repository.snapshot(source.id);
    await repository.replaceSource(
        source.id,
        [movie.copyWith(tmdbId: 985946, recognitionVersion: 16), episode],
        saved.fingerprints,
        saved.directoryEntries,
        saved.indexedRoots);
    await indexer.scan(source: source, client: _FakeCloudClient(entries));
    final preserved = (await repository.getBySource(source.id))
        .singleWhere((i) => i.remoteId == 'live');
    expect(preserved.mediaType, CloudMediaType.movie);
    expect(preserved.episodeNumber, isNull);

    await repository.replaceSource(source.id, [rebound, episode],
        saved.fingerprints, saved.directoryEntries, saved.indexedRoots);
    entries[dir]![0] = _file('other', live, size: _videoSize);
    await indexer.scan(source: source, client: _FakeCloudClient(entries));
    final replaced = (await repository.getBySource(source.id))
        .singleWhere((i) => i.remoteId == 'other');
    expect(replaced.hasIndependentBinding, isFalse);
    expect(replaced.tmdbId, isNull);
  });

  test('扫描后按全季资料分开重新编号的篇章、特别篇和待确认文件，重扫保留真实路径', () async {
    final repository =
        CloudMediaIndexRepository(storage: MemoryCloudMediaIndexStorage());
    final indexer = CloudMediaIndexer(repository: repository);
    const root = '/动漫/魔神英雄传';
    const chapters = ['魔神英雄传', '魔神英雄传2', '超魔神英雄传'];
    final entries = {
      '/动漫': [_dir('show', root)],
      root: [
        for (final chapter in [...chapters, 'OVA', '不明篇章'])
          _dir(chapter, '$root/$chapter'),
      ],
      for (final (i, chapter) in chapters.indexed)
        '$root/$chapter': [
          for (var n = 1; n <= i + 2; n++)
            _file('$chapter-$n', '$root/$chapter/0$n.mkv', size: _videoSize),
        ],
      '$root/OVA': [
        _file('ova', '$root/OVA/OVA 01.mkv', size: _videoSize),
        _file('extra', '$root/OVA/OVA 99.mkv', size: _videoSize),
      ],
      '$root/不明篇章': [_file('unknown', '$root/不明篇章/01.mkv', size: _videoSize)],
    };
    await indexer.scan(source: source, client: _FakeCloudClient(entries));
    final scanned = await repository.getBySource(source.id);
    expect(scanned, hasLength(12));
    expect(scanned.map((item) => item.workKey).toSet(), hasLength(1));
    final workKey = scanned.first.workKey!;
    final metadata = TmdbMetadata(
      id: 73,
      mediaType: TmdbMediaType.tv,
      title: '魔神英雄传',
      language: 'zh-CN',
      matchedAt: DateTime.utc(2026),
      matchConfidence: 1,
      seasons: [
        for (var season = 0; season <= 3; season++)
          TmdbSeasonMetadata(
            id: 100 + season,
            seasonNumber: season,
            episodeCount: season + 1,
            name: season == 3 ? chapters.last : '第 $season 季',
            episodes: [
              for (var n = 1; n <= season + 1; n++)
                TmdbEpisodeMetadata(
                    id: season * 100 + n,
                    episodeNumber: n,
                    name: '标题 $season-$n'),
            ],
          ),
      ],
    );
    final record = CloudWorkTmdbRecord.matched(
      sourceId: source.id,
      workKey: workKey,
      workRootId: 'show',
      workRootPath: root,
      remoteName: '魔神英雄传',
      metadata: metadata,
      checkedAt: DateTime.utc(2026),
    );
    await CloudWorkTmdbService.syncMatchedRecordsToIndex(
        indexRepository: repository,
        sourceId: source.id,
        records: {workKey: record});
    entries['$root/OVA']!
        .add(_file('new', '$root/OVA/OVA 98.mkv', size: _videoSize));
    await indexer.scan(source: source, client: _FakeCloudClient(entries));
    final items = await repository.getBySource(source.id);
    final byId = {for (final item in items) item.remoteId: item};
    for (final (i, chapter) in chapters.indexed) {
      final file = byId['$chapter-1']!;
      expect((file.seasonNumber, file.episodeNumber), (i + 1, 1),
          reason: chapter);
      expect(file.displayName, contains('标题 ${i + 1}-1'));
      expect(file.remotePath, '$root/$chapter/01.mkv');
    }
    expect((byId['ova']!.seasonNumber, byId['ova']!.episodeNumber), (0, 1));
    for (final id in ['unknown', 'extra']) {
      expect(byId[id]!.episodeMatchPending, isTrue);
      expect(byId[id]!.displayName, byId[id]!.remoteName);
    }
    final groups = CloudResourceCollectionGrouper()
        .group(
          items: items,
          recordsByWorkKey: {workKey: record},
          query: '',
        )
        .groups;
    expect(groups.map((group) => group.seasonNumber),
        unorderedEquals([null, 0, 1, 2, 3]));
    expect(groups.every((group) => group.isSeries && group.versions.isEmpty),
        isTrue);
    expect(groups.expand((g) => g.videos).map((v) => v.id).toSet(),
        byId.keys.toSet());
  });

  test('无编号龙水、XY 特别篇第三章和 OVA 只按本作品的目录与单集资料匹配', () async {
    final repository =
        CloudMediaIndexRepository(storage: MemoryCloudMediaIndexStorage());
    final indexer = CloudMediaIndexer(repository: repository);
    const examples = [
      ('石纪元', '[Dr. Stone Ryuusui][1080p].mkv', 'Ryusui', 3),
      (
        '宝可梦',
        '[Pocket Monsters XY Special][Mega Evolution ~Act III~].mkv',
        'Mega Evolution Special III',
        42
      ),
      ('埃罗芒阿老师', '[OVA][02].mkv', '附篇', 2),
    ];
    await indexer.scan(
        source: source,
        client: _FakeCloudClient({
          '/动漫': [
            for (final (title, _, _, _) in examples) _dir(title, '/动漫/$title')
          ],
          for (final (title, file, _, _) in examples)
            '/动漫/$title': [
              _file(title, '/动漫/$title/$file', size: _videoSize),
              _dir('regular-$title', '/动漫/$title/Season 1'),
              if (title == '石纪元')
                _dir('new-world', '/动漫/$title/Dr. Stone New World'),
            ],
          for (final (title, _, _, _) in examples)
            '/动漫/$title/Season 1': [
              _file('episode-$title', '/动漫/$title/Season 1/01.mkv',
                  size: _videoSize)
            ],
          '/动漫/石纪元/Dr. Stone New World': [
            _file('new-world-1', '/动漫/石纪元/Dr. Stone New World/01.mkv',
                size: _videoSize),
            _file('new-world-2', '/动漫/石纪元/Dr. Stone New World/02.mkv',
                size: _videoSize),
          ],
        }));
    final scanned = await repository.getBySource(source.id);
    for (final (i, (title, file, alias, expected)) in examples.indexed) {
      final main =
          scanned.singleWhere((item) => item.remoteId == 'episode-$title');
      final extra = scanned.singleWhere((item) => item.remoteId == title);
      expect(extra.workKey, main.workKey, reason: file);
      final metadata = TmdbMetadata(
        id: 100 + i,
        mediaType: TmdbMediaType.tv,
        title: title,
        language: 'zh-CN',
        matchedAt: DateTime.utc(2026),
        matchConfidence: 1,
        seasons: [
          TmdbSeasonMetadata(
              id: 12,
              seasonNumber: 0,
              name: '特别篇',
              episodeCount: expected,
              episodes: [
                TmdbEpisodeMetadata(
                    id: 123,
                    episodeNumber: expected,
                    name: '附篇标题',
                    aliases: [alias])
              ]),
          const TmdbSeasonMetadata(
              id: 13, seasonNumber: 1, name: '第一季', episodeCount: 12),
          if (title == '石纪元')
            const TmdbSeasonMetadata(
                id: 15, seasonNumber: 3, name: 'New World', episodeCount: 22),
        ],
      );
      final record = CloudWorkTmdbRecord.matched(
        sourceId: source.id,
        workKey: main.workKey!,
        workRootId: title,
        workRootPath: '/动漫/$title',
        remoteName: title,
        metadata: metadata,
        checkedAt: DateTime.utc(2026),
      );
      await CloudWorkTmdbService.syncMatchedRecordsToIndex(
          indexRepository: repository,
          sourceId: source.id,
          records: {record.workKey: record});
      final updated = (await repository.getBySource(source.id))
          .singleWhere((item) => item.remoteId == title);
      expect((updated.seasonNumber, updated.episodeNumber), (0, expected),
          reason: file);
      expect(updated.displayName, contains('附篇标题'));
      expect(updated.remoteName, file);
    }
  });

  test('修复特别篇时关闭集名仍按原始标题匹配，写入作品身份后再次映射会保留', () {
    const item = CloudMediaIndexItem(
      sourceId: 'openlist-a',
      remoteId: 'ryusui',
      remotePath: '/动漫/石纪元/[Dr. Stone Ryuusui][1080p].mkv',
      name: '[Dr. Stone Ryuusui][1080p].mkv',
      size: _videoSize,
      modifiedAt: null,
      seriesName: '石纪元',
      mediaType: CloudMediaType.movie,
    );
    final catalog = TmdbMetadata(
      id: 100,
      mediaType: TmdbMediaType.tv,
      title: '石纪元',
      language: 'zh-CN',
      matchedAt: DateTime.utc(2026),
      matchConfidence: 1,
      seasons: const [
        TmdbSeasonMetadata(
          id: 12,
          seasonNumber: 0,
          name: '特别篇',
          episodeCount: 1,
          episodes: [
            TmdbEpisodeMetadata(id: 123, episodeNumber: 3, name: 'Ryusui'),
          ],
        ),
      ],
    );
    final decisions = <String, TmdbEpisodeDecision>{};
    final mapped = CloudEpisodeBinding.bind(
      [item],
      catalog,
      options: const TmdbScrapeOptions.defaults()
          .copyWith(scrapeEpisodeNames: false),
      decisions: decisions,
    ).single;
    expect(decisions[item.remotePath]!.matchedByTitle, isTrue);
    expect(decisions[item.remotePath]!.episode!.name, 'Ryusui');
    expect((mapped.seasonNumber, mapped.episodeNumber), (0, 3));
    expect(mapped.displayName, '石纪元 S00E03.mkv');
    expect(mapped.remoteName, item.remoteName);

    final assigned = mapped.withEpisodeMapping(
      seasonNumber: 0,
      episodeNumber: 3,
      workKey: 'openlist-a|work|石纪元',
      workRootId: 'show',
      workRootPath: '/动漫/石纪元',
      keepOriginal: false,
    );
    final rebound = CloudEpisodeBinding.bind([assigned], catalog).single;
    expect(rebound.workKey, 'openlist-a|work|石纪元');
    expect(rebound.workRootId, 'show');
    expect(rebound.workRootPath, '/动漫/石纪元');
    expect(rebound.displayName, '石纪元 S00E03 Ryusui.mkv');
  });

  test('新增连号剧集时重扫保留已分季的集号和原始编号', () async {
    final repository =
        CloudMediaIndexRepository(storage: MemoryCloudMediaIndexStorage());
    final indexer = CloudMediaIndexer(repository: repository);
    Future<void> scan(int end) async {
      await indexer.scan(
          source: source,
          client: _FakeCloudClient({
            '/动漫': [
              for (var i = 51; i <= end; i++)
                _file('ep-$i', '/动漫/《Naruto》 -0$i.mkv', size: _videoSize),
            ],
          }));
    }

    await scan(53);
    final first = await repository.getBySource(source.id);
    expect(first.map((item) => item.absoluteEpisodeNumber),
        unorderedEquals([51, 52, 53]));
    await repository.updateMatching(
        source.id,
        (i) => i.absoluteEpisodeNumber == 53,
        (i) => i
            .copyWith(seasonNumber: 2, episodeNumber: 1, tmdbId: 42)
            .withEffectiveWorkTitle('火影忍者'));
    await scan(54);
    final items = await repository.getBySource(source.id);
    final retained =
        items.singleWhere((item) => item.absoluteEpisodeNumber == 53);
    expect(items, hasLength(4));
    expect(items.map((i) => i.workKey).toSet(), {first.first.workKey});
    expect((retained.seasonNumber, retained.episodeNumber, retained.tmdbId),
        (2, 1, 42));
    expect(retained.displayName, '火影忍者 S02E01.mkv');
  });

  test('只更新转存目录和子目录，保留同名相邻目录、其它根目录及另一个来源', () async {
    final repository =
        CloudMediaIndexRepository(storage: MemoryCloudMediaIndexStorage());
    final indexer = CloudMediaIndexer(repository: repository);
    final target = source.copyWith(rootPaths: ['/动漫', '/电影']);
    const part = CloudRemoteRef(id: '/电影/新片', path: '/电影/新片');
    await indexer.scan(
        source: target,
        client: _FakeCloudClient({
          '/动漫': [_file('saved', '/动漫/花园.mkv', size: _videoSize)],
          '/电影': [_dir('d1', '/电影/新片'), _dir('d2', '/电影/新片2')],
          '/电影/新片': [_file('old', '/电影/新片/原片.mkv', size: _videoSize)],
          '/电影/新片2': [_file('other', '/电影/新片2/冬天.mkv', size: _videoSize)],
        }));
    const peer = CloudSource(
        id: 'peer',
        type: CloudSourceType.openList,
        name: '同名目录',
        baseUrl: 'https://peer.example.org',
        rootPaths: ['/电影/新片']);
    await indexer.scan(
        source: peer,
        client: _FakeCloudClient({
          '/电影/新片': [_file('peer-file', '/电影/新片/原片.mkv', size: _videoSize)],
        }));
    final before = await repository.snapshot(source.id);
    final client = _FakeCloudClient({
      '/电影/新片': [_dir('version', '/电影/新片/版本')],
      '/电影/新片/版本': [_file('new', '/电影/新片/版本/新片.mkv', size: _videoSize)],
    });
    final result =
        await indexer.scan(source: target, client: client, directory: part);
    final after = await repository.snapshot(source.id);
    expect(client.listedPaths, ['/电影/新片', '/电影/新片/版本']);
    expect(result.videoCount, 3);
    expect(after.items.map((item) => item.remoteId),
        unorderedEquals(['saved', 'other', 'new']));
    expect(after.indexedRoots, before.indexedRoots);
    expect(
        (await repository.getBySource(peer.id)).single.remoteId, 'peer-file');
    for (final path in ['/动漫', '/电影', '/电影/新片2']) {
      expect(after.fingerprints[path], before.fingerprints[path]);
      expect(after.directoryEntries[path]!.map((e) => e.id),
          before.directoryEntries[path]!.map((e) => e.id));
    }
    final failed = await indexer.scan(
        source: target,
        client: _FakeCloudClient({}, failedPaths: {part.path}),
        directory: part);
    expect(failed.failures, 1);
    expect((await repository.snapshot(source.id)).items.map((i) => i.remoteId),
        unorderedEquals(['saved', 'other', 'new']));
    await expectLater(
        indexer.scan(
            source: target,
            client: client,
            directory: const CloudRemoteRef(id: '/电影外', path: '/电影外')),
        throwsA(isA<CloudDriveException>()));
  });

  test('单盘刷新遇到目录读取失败时保留缺少目录缓存的旧索引和人工匹配', () async {
    final repository =
        CloudMediaIndexRepository(storage: MemoryCloudMediaIndexStorage());
    final indexer = CloudMediaIndexer(repository: repository);
    final target = source.copyWith(rootPaths: ['/动漫', '/电影']);
    await indexer.scan(
        source: target,
        client: _FakeCloudClient({
          '/动漫': [_file('saved', '/动漫/原片.mkv', size: _videoSize)],
        }));
    final before = await repository.snapshot(target.id);
    final saved = before.items.single.copyWith(tmdbId: 103, tmdbTitle: '人工资料');
    await repository.replaceSource(
        target.id, [saved], const {}, const {}, before.indexedRoots);
    final result = await indexer.scan(
        source: target,
        client: _FakeCloudClient({
          '/电影': [_file('new', '/电影/新片.mkv', size: _videoSize)],
        }, failedPaths: {
          '/动漫'
        }));
    expect(result.failedPaths, ['/动漫']);
    expect(
        result.changes.map((change) => change.kind),
        unorderedEquals([
          CloudMediaIndexChangeKind.added,
          CloudMediaIndexChangeKind.failed,
        ]));
    final items = await repository.getBySource(target.id);
    expect(items.singleWhere((item) => item.remoteId == 'saved').tmdbId, 103);
  });

  test('混合挂载按服务商刷新多个根目录，跳过嵌套的其他挂载并保留其资料', () async {
    final repository =
        CloudMediaIndexRepository(storage: MemoryCloudMediaIndexStorage());
    final indexer = CloudMediaIndexer(repository: repository);
    final mixed = source.copyWith(
      rootPaths: ['/动漫', '/动漫/其他', '/电影'],
      openList115Roots: ['/动漫', '/电影'],
    );
    final entries = {
      '/动漫': [
        _file('old', '/动漫/旧片.mkv', size: _videoSize),
        _dir('/动漫/其他', '/动漫/其他'),
      ],
      '/动漫/其他': [_file('saved', '/动漫/其他/保留.mkv', size: _videoSize)],
      '/电影': [_file('movie', '/电影/电影.mkv', size: _videoSize)],
    };
    await indexer.scan(source: mixed, client: _FakeCloudClient(entries));
    await repository.updateMatching(
        mixed.id,
        (item) => item.remoteId == 'saved',
        (item) => item.copyWith(tmdbId: 103, tmdbTitle: '保留人工资料'));
    final before = await repository.snapshot(mixed.id);
    final client = _FakeCloudClient({
      ...entries,
      '/动漫': [
        _file('new', '/动漫/新片.mkv', size: _videoSize),
        _dir('/动漫/其他', '/动漫/其他'),
      ],
      '/动漫/其他': [],
    });
    var verified = false;
    final result = await indexer.scan(
      source: mixed,
      client: client,
      openListProvider: '115',
      verifyRoots: () async => verified = true,
    );
    expect(verified, isFalse);
    expect(client.listedPaths, ['/动漫', '/电影']);
    expect(result.changes.map((change) => change.kind), [
      CloudMediaIndexChangeKind.added,
      CloudMediaIndexChangeKind.removed,
    ]);
    final after = await repository.snapshot(mixed.id);
    expect(after.indexedRoots, before.indexedRoots);
    expect(after.fingerprints['/动漫/其他'], before.fingerprints['/动漫/其他']);
    expect(after.items.singleWhere((i) => i.remoteId == 'saved').tmdbId, 103);
    final other = _FakeCloudClient({'/动漫/其他': []});
    await indexer.scan(
        source: mixed, client: other, openListProvider: 'OpenList');
    expect(other.listedPaths, ['/动漫/其他']);
    expect(
        (await repository.getBySource(mixed.id)).map((item) => item.remoteId),
        unorderedEquals(['new', 'movie']));
    await expectLater(
        indexer.scan(source: mixed, client: other, openListProvider: '夸克'),
        throwsA(isA<CloudDriveException>()));
    expect(other.listedPaths, ['/动漫/其他']);
  });

  test('本机和服务器挂载的 115 排队扫描，等待期间可以单独停止', () async {
    final repository =
        CloudMediaIndexRepository(storage: MemoryCloudMediaIndexStorage());
    final indexer = CloudMediaIndexer(repository: repository);
    final started = Completer<void>();
    final release = Completer<void>();
    final one = indexer.scan(
        source: source.copyWith(openList115Roots: ['/动漫']),
        client:
            _FakeCloudClient({}, listStarted: started, releaseList: release));
    await started.future;
    const local = CloudSource(
        id: 'local',
        type: CloudSourceType.openList,
        name: '本机',
        baseUrl: 'http://127.0.0.1:5244',
        rootPaths: ['/动漫']);
    final token = CloudScanCancellationToken();
    final queued = _FakeCloudClient({});
    final two = CloudMediaIndexer(repository: repository)
        .scan(source: local, client: queued, cancellationToken: token);
    await Future<void>.delayed(Duration.zero);
    expect(queued.listedPaths, isEmpty);
    token.cancel();
    expect((await two.timeout(const Duration(seconds: 2))).cancelled, isTrue);
    release.complete();
    expect((await one).cancelled, isFalse);
    expect(queued.listedPaths, isEmpty);
    await indexer.scan(source: local, client: queued);
    expect(queued.listedPaths, ['/动漫']);
  });

  test('115 和本机挂载串行读取，限流后停止队列且不覆盖先前片库', () async {
    for (final target in [
      source.copyWith(baseUrl: 'http://127.0.0.1:5244'),
      source.copyWith(openList115Roots: ['/动漫']),
      const CloudSource(
          id: '115',
          type: CloudSourceType.p115,
          name: '115',
          baseUrl: 'https://proapi.115.com',
          rootPaths: ['/动漫']),
    ]) {
      final repository =
          CloudMediaIndexRepository(storage: MemoryCloudMediaIndexStorage());
      final indexer = CloudMediaIndexer(
          repository: repository, minRecognizedVideoSizeBytesProvider: () => 0);
      await indexer.scan(
          source: target,
          client: _FakeCloudClient({
            '/动漫': [_file('old', '/动漫/old.mkv', size: 123)],
          }));
      final client = _FakeCloudClient({},
          failedPaths: {'/动漫'}, errorType: CloudDriveErrorType.rateLimited);
      await expectLater(
          indexer.scan(
              source: target.copyWith(rootPaths: ['/动漫', '/电影']),
              client: client),
          throwsA(isA<CloudDriveException>()
              .having((e) => e.type, '类型', CloudDriveErrorType.rateLimited)));
      expect(client.listedPaths, ['/动漫']);
      expect((await repository.getBySource(target.id)).single.remoteId, 'old');
    }
  });

  test('大小过滤独立于读取失败，授权和网络异常保留类型并可恢复', () async {
    final repository =
        CloudMediaIndexRepository(storage: MemoryCloudMediaIndexStorage());
    final indexer = CloudMediaIndexer(
        repository: repository, minRecognizedVideoSizeBytesProvider: () => 10);
    final client = _FakeCloudClient({
      '/动漫': [
        _file('small', '/动漫/small.mkv', size: 10),
        _file('valid', '/动漫/valid.mkv', size: 11),
      ]
    });
    final first = await indexer.scan(source: source, client: client);
    expect(first.videoCount, 1);
    expect(first.filteredBySizeCount, 1);
    expect(first.failures, 0);
    final before = (await repository.getBySource(source.id)).single;
    for (final type in [
      CloudDriveErrorType.network,
      CloudDriveErrorType.authentication,
      CloudDriveErrorType.notFound
    ]) {
      final failure = await indexer.scan(
          source: source,
          client: _FakeCloudClient({}, failedPaths: {'/动漫'}, errorType: type));
      expect(failure.failureTypes, {type});
      expect(failure.failures, 1);
      expect((await repository.getBySource(source.id)).single.remoteId,
          before.remoteId);
    }
    final recovered = await indexer.scan(source: source, client: client);
    expect(recovered.failureTypes, isEmpty);
    expect(recovered.failures, 0);
    expect(recovered.filteredBySizeCount, 1);
    expect((await repository.getBySource(source.id)).single.remoteId,
        before.remoteId);
  });

  test('阈值往返不丢已有TMDB资料，删除远程文件仍移除索引', () async {
    final repository =
        CloudMediaIndexRepository(storage: MemoryCloudMediaIndexStorage());
    var threshold = 0;
    final indexer = CloudMediaIndexer(
        repository: repository,
        minRecognizedVideoSizeBytesProvider: () => threshold);
    final client = _FakeCloudClient({
      '/动漫': [_file('video', '/动漫/Show S01E01.mkv', size: 5)]
    });
    await indexer.scan(source: source, client: client);
    final snapshot = await repository.snapshot(source.id);
    await repository.replaceSource(
        source.id,
        [
          snapshot.items.single.copyWith(
              tmdbId: 42, tmdbTitle: '人工作品', posterCachePath: 'manual.jpg')
        ],
        snapshot.fingerprints,
        snapshot.directoryEntries,
        snapshot.indexedRoots);
    threshold = 10;
    final filtered = await indexer.scan(source: source, client: client);
    expect(filtered.videoCount, 0);
    expect(filtered.filteredBySizeCount, 1);
    expect((await repository.getBySource(source.id)).single.tmdbId, 42);
    threshold = 0;
    final restored = await indexer.scan(source: source, client: client);
    expect(restored.videoCount, 1);
    expect((await repository.getBySource(source.id)).single.tmdbTitle, '人工作品');
    expect((await repository.getBySource(source.id)).single.posterCachePath,
        'manual.jpg');
    await indexer.scan(source: source, client: _FakeCloudClient({'/动漫': []}));
    expect(await repository.getBySource(source.id), isEmpty);
  });

  group('CloudMediaIndexer', () {
    test('目录指纹保持旧编码并且不受返回顺序影响', () async {
      final repository = CloudMediaIndexRepository(
        storage: MemoryCloudMediaIndexStorage(),
      );
      final entries = <CloudFileEntry>[
        _file('z', '/动漫/Z.mkv', size: _videoSize),
        _file('a', '/动漫/A.mkv', size: _videoSize),
      ];
      final children = entries
          .map((entry) => <String, Object?>{
                'id': entry.id,
                'name': entry.name,
                'remotePath': entry.remotePath,
                'isDirectory': entry.isDirectory,
                'size': entry.size,
                'modifiedAt': entry.modifiedAt!.toUtc().toIso8601String(),
              })
          .toList()
        ..sort((a, b) => jsonEncode(a).compareTo(jsonEncode(b)));
      final expected = sha256
          .convert(utf8.encode(jsonEncode(<String, Object?>{
            'path': '/动漫',
            'minSizeBytes': 1024 * 1024,
            'children': children,
          })))
          .toString();
      final indexer = CloudMediaIndexer(repository: repository);
      await indexer.scan(
          source: source, client: _FakeCloudClient({'/动漫': entries}));
      expect(
          (await repository.snapshot(source.id)).fingerprints['/动漫'], expected);
      final second = await indexer.scan(
        source: source,
        client: _FakeCloudClient({'/动漫': entries.reversed.toList()}),
      );
      expect(second.skipped, 1);
      expect(
          (await repository.snapshot(source.id)).fingerprints['/动漫'], expected);
    });

    test('跨压制组的 Decade 正片和特别篇分别关联，单电影识别不同名 SUP', () async {
      final repository = CloudMediaIndexRepository(
        storage: MemoryCloudMediaIndexStorage(),
      );
      await CloudMediaIndexer(repository: repository).scan(
        source: source,
        client: _FakeCloudClient({
          '/动漫': [_dir('show', '/动漫/Decade'), _dir('film', '/动漫/奇异博士')],
          '/动漫/Decade': [
            for (final n in ['30', '31', '30·特别篇', '31·特别篇'])
              _file(n,
                  '/动漫/Decade/[DBD-Raws][假面骑士Decade][$n][1080P][BDRip][HEVC-10bit][FLAC].mkv',
                  size: _videoSize),
            for (final n in ['30', '31', '30SP', '31SP'])
              _file('s$n',
                  '/动漫/Decade/[FatCatRAW][KAMEN RIDER Decade][$n][BDRIP][1080P][HEVC-YUV420P10 FLAC].chs.ass',
                  size: 1234),
          ],
          '/动漫/奇异博士': [
            _file('film1', '/动漫/奇异博士/Doctor.Strange.2016.mkv',
                size: _videoSize),
            _file('sup', '/动漫/奇异博士/国语特效简字.sup', size: 40 << 20),
          ],
        }),
      );
      final items = await repository.getBySource(source.id);
      expect(items, hasLength(5));
      for (final item in items) {
        final n = RegExp(r'\[(3[01](?:·特别篇)?)\]')
            .firstMatch(item.remotePath)
            ?.group(1);
        expect(item.subtitleRefs.map((ref) => ref.id),
            [n == null ? 'sup' : 's${n.replaceAll('·特别篇', 'SP')}'],
            reason: item.remotePath);
      }
    });

    test('蓝光索引与播放刷新共用目录范围，保留手选并排除无关字幕', () async {
      final repository = CloudMediaIndexRepository(
        storage: MemoryCloudMediaIndexStorage(),
      );
      const work = '/动漫/太阳之歌.2006.BluRay';
      const stream = '$work/BDMV/STREAM';
      final video = _file('v', '$stream/00001.m2ts', size: _videoSize);
      final remote = _FakeCloudClient({
        '/动漫': [
          _dir('work', work),
          _file('above', '/动漫/00001.srt', size: 12),
        ],
        work: [_dir('bd', '$work/BDMV'), _dir('subs', '$work/Subs')],
        '$work/Subs': [
          _file('named', '$work/Subs/太阳之歌.zh-Hans.sup', size: 12),
          _file('other', '$work/Subs/其他影片.chs.srt', size: 12),
        ],
        '$work/BDMV': [
          _dir('stream', stream),
          _file('clip', '$work/BDMV/00001.cht.ass', size: 12),
        ],
        stream: [video, _file('wrong', '$stream/00002.srt', size: 12)],
      });
      await CloudMediaIndexer(repository: repository).scan(
        source: source,
        client: remote,
      );
      final item = (await repository.getBySource(source.id)).single;
      expect(item.subtitleRefs.map((ref) => ref.id), ['clip', 'named']);
      final session = CloudSubtitleSession(
        source: source,
        video: CloudSubtitleSession.ref(video),
        cache: CloudSubtitleCache(),
        createClient: () async => remote,
        route: '115 直连',
        repository: repository,
      );
      remote.listedPaths.clear();
      final automatic = await session.discover();
      expect(automatic.map((ref) => ref.id), ['clip', 'named']);
      expect(remote.listedPaths, isEmpty);
      final manual = await session.discover(
        preferred: const CloudRemoteRef(id: 'user', path: '$work/手选.srt'),
        refresh: true,
      );
      expect(manual.map((ref) => ref.id), ['user', 'clip', 'named']);
      expect(
          remote.listedPaths,
          unorderedEquals([
            stream,
            '$work/BDMV',
            work,
            '$work/Subs',
          ]));
      await repository.updateMatching(
        source.id,
        (_) => true,
        (item) => item.copyWith(subtitleRefs: [
          const CloudRemoteRef(id: 'wrong', path: '$stream/00002.srt'),
        ], tmdbId: 123),
      );
      final repaired = await CloudMediaIndexer(repository: repository).scan(
        source: source,
        client: remote,
      );
      expect(repaired.matchedSubtitleCount, 2);
      final updated = (await repository.getBySource(source.id)).single;
      expect(updated.tmdbId, 123);
      expect(updated.subtitleRefs.map((ref) => ref.id), ['clip', 'named']);
    });

    test('蓝光播放不读取更上层挂载，局部失败不覆盖旧关联', () async {
      const work = '/动漫/向日葵';
      const stream = '$work/BDMV/STREAM';
      final nested = source.copyWith(rootPaths: ['/动漫', '$work/BDMV']);
      final video = _file('v', '$stream/00001.m2ts', size: _videoSize);
      final repository = CloudMediaIndexRepository(
        storage: MemoryCloudMediaIndexStorage(),
      );
      final remote = _FakeCloudClient({
        work: [_file('outside', '$work/向日葵.srt', size: 12)],
        '$work/BDMV': [_dir('stream', stream)],
        stream: [video, _file('exact', '$stream/00001.srt', size: 12)],
        '/动漫/指定': [_file('manual', '/动漫/指定/00001.srt', size: 12)],
      }, failedPaths: {
        '$work/BDMV'
      });
      final session = CloudSubtitleSession(
        source: nested,
        video: CloudSubtitleSession.ref(video),
        initial: const CloudRemoteRef(id: 'old', path: '$stream/00001.cht.ass'),
        cache: CloudSubtitleCache(),
        createClient: () async => remote,
        route: '115 直连',
        repository: repository,
      );
      final result = await session.discover(
        linked: session.folder('/动漫/指定'),
        refresh: true,
      );
      expect(result.map((ref) => ref.id), ['manual', 'exact', 'old']);
      expect(remote.listedPaths, [stream, '$work/BDMV', '/动漫/指定']);
    });

    test('字幕分桶保留同目录和直属字幕目录且排除深层和相邻目录', () async {
      final repository = CloudMediaIndexRepository(
        storage: MemoryCloudMediaIndexStorage(),
      );
      final directories = <String, List<CloudFileEntry>>{
        '/动漫': <CloudFileEntry>[
          _file('video', '/动漫/Show S01E01.mkv', size: _videoSize),
          _file('same', '/动漫/Show S01E01.ass', size: 100),
          _dir('subs', '/动漫/SuBs'),
          _dir('other', '/动漫/Other'),
        ],
        '/动漫/SuBs': <CloudFileEntry>[
          _file('direct', '/动漫/SuBs/Show S01E01.srt', size: 100),
          _dir('deep', '/动漫/SuBs/deep'),
        ],
        '/动漫/SuBs/deep': <CloudFileEntry>[
          _file('deep-sub', '/动漫/SuBs/deep/Show S01E01.ass', size: 100),
        ],
        '/动漫/Other': <CloudFileEntry>[
          _file('other-sub', '/动漫/Other/Show S01E01.ass', size: 100),
        ],
      };
      await CloudMediaIndexer(repository: repository).scan(
        source: source,
        client: _FakeCloudClient(directories),
      );
      final item = (await repository.getBySource(source.id)).single;
      expect(
          item.subtitleRefs.map((ref) => ref.id), <String>['same', 'direct']);
    });

    test('局部刷新可使用配置来源根内缓存的父目录字幕', () async {
      const root = '/动漫';
      const movieDirectory = '$root/Solaris';
      const subtitlePath = '$root/Solaris.chs.srt';
      const videoPath = '$movieDirectory/Solaris.1972.1080p.BluRay.mkv';
      final repository = CloudMediaIndexRepository(
        storage: MemoryCloudMediaIndexStorage(),
      );
      final indexer = CloudMediaIndexer(repository: repository);
      final entries = <String, List<CloudFileEntry>>{
        root: <CloudFileEntry>[
          _dir('movie', movieDirectory),
          _file('subtitle', subtitlePath, size: 20),
        ],
        movieDirectory: <CloudFileEntry>[
          _file('video', videoPath, size: _videoSize),
        ],
      };
      await indexer.scan(source: source, client: _FakeCloudClient(entries));
      expect(
        (await repository.getBySource(source.id)).single.subtitlePaths,
        <String>[subtitlePath],
      );

      final refreshed = await indexer.scan(
        source: source,
        client: _FakeCloudClient({
          movieDirectory: entries[movieDirectory]!,
        }),
        directory: const CloudRemoteRef(
          id: movieDirectory,
          path: movieDirectory,
        ),
      );

      expect(refreshed.scanned, 1);
      expect(
        (await repository.getBySource(source.id)).single.subtitlePaths,
        <String>[subtitlePath],
      );
    });

    test('重新扫描后应用逐视频映射和保留原名规则', () async {
      final repository =
          CloudMediaIndexRepository(storage: MemoryCloudMediaIndexStorage());
      final ruleRepository = CloudEpisodeMatchRuleRepository(
        storage: MemoryCloudEpisodeMatchRuleStorage(),
      );
      const mappedPath = '/动漫/Show/Season 1/Show.S01E01.mkv';
      const keptPath = '/动漫/Show/Season 1/Show.S01E02.mkv';
      await ruleRepository.upsert(
        CloudEpisodeMatchRule.mapped(
          sourceId: source.id,
          remoteId: 'mapped',
          remotePath: mappedPath,
          tmdbId: 196285,
          seasonNumber: 1,
          episodeNumber: 3,
          updatedAt: DateTime.utc(2026, 8, 6),
        ),
      );
      await ruleRepository.upsert(
        CloudEpisodeMatchRule.keepOriginal(
          sourceId: source.id,
          remoteId: 'kept',
          remotePath: keptPath,
          tmdbId: 196285,
          updatedAt: DateTime.utc(2026, 8, 6),
        ),
      );
      final client = _FakeCloudClient(<String, List<CloudFileEntry>>{
        '/动漫': <CloudFileEntry>[_dir('show', '/动漫/Show')],
        '/动漫/Show': <CloudFileEntry>[
          _dir('season', '/动漫/Show/Season 1'),
        ],
        '/动漫/Show/Season 1': <CloudFileEntry>[
          _file('mapped', mappedPath, size: _videoSize),
          _file('kept', keptPath, size: _videoSize),
        ],
      });
      final indexer = CloudMediaIndexer(
        repository: repository,
        episodeMatchRuleRepository: ruleRepository,
      );

      await indexer.scan(source: source, client: client);
      await indexer.scan(source: source, client: client);

      final items = <String, CloudMediaIndexItem>{
        for (final item in await repository.getBySource(source.id))
          item.remoteId: item,
      };
      expect(items['mapped']!.seasonNumber, 1);
      expect(items['mapped']!.episodeNumber, 3);
      expect(items['mapped']!.tmdbId, 196285);
      expect(items['mapped']!.mediaType, CloudMediaType.episode);
      expect(items['kept']!.seasonNumber, isNull);
      expect(items['kept']!.episodeNumber, isNull);
      expect(items['kept']!.displayName, items['kept']!.remoteName);
      expect(items['kept']!.mediaType, CloudMediaType.episode);
    });

    test('扫描多季度目录写入统一作品键和虚拟分集名', () async {
      final repository =
          CloudMediaIndexRepository(storage: MemoryCloudMediaIndexStorage());
      const workPath = '/动漫/规范剧名3';
      const season1Path = '$workPath/第一季';
      const season2Path = '$workPath/第二季';
      const season3FirstPath =
          '$workPath/第 3 季 - 2160p WEB-DL H265 DDP 5.1 Atmos';
      const season3SecondPath = '$workPath/第三季（2025）4K DV&HDR';
      final client = _FakeCloudClient(<String, List<CloudFileEntry>>{
        '/动漫': <CloudFileEntry>[_dir('work', workPath)],
        workPath: <CloudFileEntry>[
          _dir('season-1', season1Path),
          _dir('season-2', season2Path),
          _dir('season-3-a', season3FirstPath),
          _dir('season-3-b', season3SecondPath),
        ],
        season1Path: <CloudFileEntry>[
          _file('s1e1', '$season1Path/01.mkv', size: 200),
        ],
        season2Path: <CloudFileEntry>[
          _file('s2e1', '$season2Path/01.mkv', size: 200),
        ],
        season3FirstPath: <CloudFileEntry>[
          _file('s3e1', '$season3FirstPath/01.mkv', size: 200),
        ],
        season3SecondPath: <CloudFileEntry>[
          _file('s3e2', '$season3SecondPath/02.mkv', size: 200),
        ],
      });

      final result = await CloudMediaIndexer(
        repository: repository,
        minRecognizedVideoSizeBytesProvider: () => 100,
      ).scan(source: source, client: client);
      final items = await repository.getBySource(source.id);

      expect(result.videoCount, 4);
      expect(items.map((item) => item.workKey).toSet(), hasLength(1));
      expect(items.map((item) => item.seasonNumber).toSet(), <int>{1, 2, 3});
      expect(
        items.where((item) => item.seasonNumber == 3).map(
              (item) => item.displayName,
            ),
        containsAll(<String>[
          '规范剧名 S03E01.mkv',
          '规范剧名 S03E02.mkv',
        ]),
      );
      expect(items.every((item) => item.remoteName == item.name), isTrue);
      expect(
        items
            .where((item) => item.seasonNumber == 3)
            .every((item) => item.releaseTags.resolution != null),
        isTrue,
      );
    });

    test('季度目录递归识别集号开头并带集名的视频', () async {
      final repository =
          CloudMediaIndexRepository(storage: MemoryCloudMediaIndexStorage());
      const sampleSource = CloudSource(
        id: 'quark-a',
        type: CloudSourceType.quark,
        name: '夸克网盘',
        baseUrl: '',
        rootPaths: <String>['/视频'],
      );
      const workPath = '/视频/舌尖上的中国 1-4季';
      const seasonName = '第一季（2012）全7集 国粤英三语 内封简繁英特效字幕 1080P';
      const seasonPath = '$workPath/$seasonName';
      const contentPath = '$seasonPath/$seasonName';
      const season2Path = '$workPath/第二季';
      final client = _FakeCloudClient(<String, List<CloudFileEntry>>{
        '/视频': <CloudFileEntry>[_dir('work', workPath)],
        workPath: <CloudFileEntry>[
          _dir('season-1', seasonPath),
          _dir('season-2', season2Path),
        ],
        seasonPath: <CloudFileEntry>[_dir('season-1-content', contentPath)],
        contentPath: <CloudFileEntry>[
          _file('s1e1', '$contentPath/01 自然的馈赠.mkv', size: 200),
          _file('s1e2', '$contentPath/02 主食的故事.mkv', size: 200),
        ],
        season2Path: <CloudFileEntry>[
          _file('s2e1', '$season2Path/舌尖上的中国.S02E01.mkv', size: 200),
        ],
      });

      final result = await CloudMediaIndexer(
        repository: repository,
        minRecognizedVideoSizeBytesProvider: () => 100,
      ).scan(source: sampleSource, client: client);
      final items = await repository.getBySource(sampleSource.id);

      expect(result.videoCount, 3);
      expect(items, hasLength(3));
      expect(items.map((item) => item.seasonNumber).toSet(), <int>{1, 2});
      expect(
        items
            .where((item) => item.seasonNumber == 1)
            .map((item) => item.episodeNumber),
        orderedEquals(<int>[1, 2]),
      );
      expect(
        items.map((item) => item.seriesName).toSet(),
        <String>{'舌尖上的中国'},
      );

      final snapshot = await repository.snapshot(sampleSource.id);
      await repository.replaceSource(
        sampleSource.id,
        <CloudMediaIndexItem>[
          const CloudMediaIndexItem(
            sourceId: 'quark-a',
            remoteId: 's2e1',
            remotePath: '$season2Path/舌尖上的中国.S02E01.mkv',
            name: '舌尖上的中国.S02E01.mkv',
            displayName: '舌尖上的中国 S02E01.mkv',
            workKey: 'quark-a|work|work',
            workRootId: 'work',
            workRootPath: workPath,
            size: 200,
            modifiedAt: null,
            seriesName: '舌尖上的中国',
            seasonNumber: 2,
            episodeNumber: 1,
            mediaType: CloudMediaType.episode,
            recognitionVersion: 12,
          ),
        ],
        snapshot.fingerprints,
        snapshot.directoryEntries,
        snapshot.indexedRoots,
      );

      final cachedResult = await CloudMediaIndexer(
        repository: repository,
        minRecognizedVideoSizeBytesProvider: () => 100,
      ).scan(source: sampleSource, client: client);
      final refreshedItems = await repository.getBySource(sampleSource.id);

      expect(cachedResult.skipped, 5);
      expect(refreshedItems, hasLength(3));
      expect(
        refreshedItems.map((item) => item.seasonNumber).toSet(),
        <int>{1, 2},
      );
    });

    test('透明中字目录只统计实际视频并保留上级作品名和未知季', () async {
      final repository =
          CloudMediaIndexRepository(storage: MemoryCloudMediaIndexStorage());
      const workPath = '/动漫/正确剧名';
      const contentPath = '$workPath/内嵌中字';
      final client = _FakeCloudClient(<String, List<CloudFileEntry>>{
        '/动漫': <CloudFileEntry>[_dir('work', workPath)],
        workPath: <CloudFileEntry>[_dir('content', contentPath)],
        contentPath: <CloudFileEntry>[
          for (var episode = 1; episode <= 3; episode++)
            _file(
              'episode-$episode',
              '$contentPath/${episode.toString().padLeft(2, '0')}.mp4',
              size: 200,
            ),
          _file('promotion', '$contentPath/更多【神秘入口】.png', size: 200),
        ],
      });

      final result = await CloudMediaIndexer(
        repository: repository,
        minRecognizedVideoSizeBytesProvider: () => 100,
      ).scan(source: source, client: client);
      final items = await repository.getBySource(source.id);

      expect(result.videoCount, 3);
      expect(items, hasLength(3));
      expect(items.map((item) => item.workKey).toSet(), hasLength(1));
      expect(items.map((item) => item.seriesName).toSet(), <String>{'正确剧名'});
      expect(items.map((item) => item.seasonNumber).toSet(), <int?>{null});
      expect(
        items.map((item) => item.displayName),
        <String>[
          '01.mp4',
          '02.mp4',
          '03.mp4',
        ],
      );
    });

    test('目录指纹未变化时仍重算版本四的错误派生字段', () async {
      final repository =
          CloudMediaIndexRepository(storage: MemoryCloudMediaIndexStorage());
      final directories = <String, List<CloudFileEntry>>{
        '/动漫': <CloudFileEntry>[_dir('work', '/动漫/规范剧名')],
        '/动漫/规范剧名': <CloudFileEntry>[
          _dir('season-3', '/动漫/规范剧名/第三季'),
        ],
        '/动漫/规范剧名/第三季': <CloudFileEntry>[
          _file(
            'episode-1',
            '/动漫/规范剧名/第三季/01.mkv',
            size: 200,
          ),
        ],
      };
      final indexer = CloudMediaIndexer(
        repository: repository,
        minRecognizedVideoSizeBytesProvider: () => 100,
      );
      await indexer.scan(
        source: source,
        client: _FakeCloudClient(directories),
      );
      final snapshot = await repository.snapshot(source.id);
      await repository.replaceSource(
        source.id,
        <CloudMediaIndexItem>[
          const CloudMediaIndexItem(
            sourceId: 'openlist-a',
            remoteId: 'episode-1',
            remotePath: '/动漫/规范剧名/第三季/01.mkv',
            name: '01.mkv',
            displayName: '内嵌中字 S03E01.mkv',
            workKey: 'openlist-a|work|content',
            workRootId: 'content',
            workRootPath: '/动漫/规范剧名/第三季/内嵌中字',
            size: 200,
            modifiedAt: null,
            seriesName: '旧错误标题',
            seasonNumber: 3,
            episodeNumber: 1,
            mediaType: CloudMediaType.episode,
            recognitionVersion: 4,
          ),
        ],
        snapshot.fingerprints,
        snapshot.directoryEntries,
        snapshot.indexedRoots,
      );

      final result = await indexer.scan(
        source: source,
        client: _FakeCloudClient(directories),
      );
      final refreshed = (await repository.getBySource(source.id)).single;

      expect(result.skipped, 3);
      expect(
        refreshed.recognitionVersion,
        CloudMediaIndexItem.currentRecognitionVersion,
      );
      expect(refreshed.workKey, 'openlist-a|work|work');
      expect(refreshed.seriesName, '规范剧名');
      expect(refreshed.displayName, '规范剧名 S03E01.mkv');
    });

    test('目录指纹未变化时把最强阴阳师旧电影索引重算为同一季度剧集', () async {
      final repository =
          CloudMediaIndexRepository(storage: MemoryCloudMediaIndexStorage());
      final videos = <CloudFileEntry>[
        for (var episode = 1; episode <= 13; episode++)
          _file(
            'episode-$episode',
            '/动漫/【熊猫】最强阴阳师的异世界转生记 BD 4K $episode.mkv',
            size: 200,
          ),
      ];
      final directories = <String, List<CloudFileEntry>>{
        '/动漫': videos,
      };
      final indexer = CloudMediaIndexer(
        repository: repository,
        minRecognizedVideoSizeBytesProvider: () => 100,
      );
      await indexer.scan(
        source: source,
        client: _FakeCloudClient(directories),
      );
      final snapshot = await repository.snapshot(source.id);
      await repository.replaceSource(
        source.id,
        <CloudMediaIndexItem>[
          for (var episode = 1; episode <= 13; episode++)
            CloudMediaIndexItem(
              sourceId: source.id,
              remoteId: 'episode-$episode',
              remotePath: '/动漫/【熊猫】最强阴阳师的异世界转生记 BD 4K $episode.mkv',
              name: '【熊猫】最强阴阳师的异世界转生记 BD 4K $episode.mkv',
              size: 200,
              modifiedAt: null,
              seriesName: '最强阴阳师的异世界转生记 BD 4K $episode',
              mediaType: CloudMediaType.movie,
              recognitionVersion:
                  CloudMediaIndexItem.currentRecognitionVersion - 1,
            ),
        ],
        snapshot.fingerprints,
        snapshot.directoryEntries,
        snapshot.indexedRoots,
      );

      final result = await indexer.scan(
        source: source,
        client: _FakeCloudClient(directories),
      );
      final refreshed = await repository.getBySource(source.id);

      expect(result.skipped, 1);
      expect(refreshed, hasLength(13));
      expect(refreshed.map((item) => item.workKey).toSet(), hasLength(1));
      expect(
        refreshed.map((item) => item.mediaType).toSet(),
        <CloudMediaType>{CloudMediaType.episode},
      );
      expect(refreshed.map((item) => item.seasonNumber).toSet(), <int?>{null});
      expect(
        refreshed.map((item) => item.episodeNumber).toList()..sort(),
        <int?>[for (var episode = 1; episode <= 13; episode++) episode],
      );
      expect(
        refreshed.map((item) => item.seriesName).toSet(),
        <String>{'最强阴阳师的异世界转生记'},
      );
      expect(
        refreshed.every((item) => item.workRootPath == '/动漫'),
        isTrue,
      );
    });

    test('从剧名和季度文件夹索引纯集数视频', () async {
      final repository =
          CloudMediaIndexRepository(storage: MemoryCloudMediaIndexStorage());
      final client = _FakeCloudClient(<String, List<CloudFileEntry>>{
        '/动漫': <CloudFileEntry>[_dir('show', '/动漫/三体')],
        '/动漫/三体': <CloudFileEntry>[_dir('season', '/动漫/三体/第二季')],
        '/动漫/三体/第二季': <CloudFileEntry>[
          _file('episode', '/动漫/三体/第二季/01.mkv', size: _videoSize),
        ],
      });

      await CloudMediaIndexer(repository: repository).scan(
        source: source,
        client: client,
      );

      final item = (await repository.getBySource(source.id)).single;
      expect(item.seriesName, '三体');
      expect(item.seasonNumber, 2);
      expect(item.episodeNumber, 1);
      expect(item.mediaType, CloudMediaType.episode);
    });

    test('小于本地阈值的网盘视频仍进入索引并作为独立影片显示', () async {
      final repository =
          CloudMediaIndexRepository(storage: MemoryCloudMediaIndexStorage());
      final client = _FakeCloudClient(<String, List<CloudFileEntry>>{
        '/动漫': <CloudFileEntry>[
          _file('small', '/动漫/短片.mkv', size: 200 * 1024 * 1024),
        ],
      });

      final result = await CloudMediaIndexer(repository: repository).scan(
        source: source,
        client: client,
      );

      expect(result.cancelled, isFalse);
      expect((await repository.getBySource(source.id)).single.name, '短片.mkv');
    });

    test('每次扫描只读取一次网盘视频阈值且阈值变化使缓存失效', () async {
      final repository =
          CloudMediaIndexRepository(storage: MemoryCloudMediaIndexStorage());
      final directories = <String, List<CloudFileEntry>>{
        '/动漫': <CloudFileEntry>[
          _file('medium', '/动漫/短片.mkv', size: 50 * 1024 * 1024),
        ],
      };
      var minSizeBytes = 100 * 1024 * 1024;
      var providerCalls = 0;
      final indexer = CloudMediaIndexer(
        repository: repository,
        minRecognizedVideoSizeBytesProvider: () {
          providerCalls++;
          return minSizeBytes;
        },
      );

      final first = await indexer.scan(
        source: source,
        client: _FakeCloudClient(directories),
      );

      expect(first.videoCount, 0);
      expect(await repository.getBySource(source.id), isEmpty);
      expect(providerCalls, 1);

      minSizeBytes = 10 * 1024 * 1024;
      final second = await indexer.scan(
        source: source,
        client: _FakeCloudClient(directories),
      );

      expect(second.videoCount, 1);
      expect((await repository.getBySource(source.id)).single.name, '短片.mkv');
      expect(providerCalls, 2);
    });

    test('扫描新分集时离线继承已确认的同目录系列规则', () async {
      final repository =
          CloudMediaIndexRepository(storage: MemoryCloudMediaIndexStorage());
      final ruleRepository = CloudSeriesMatchRuleRepository(
        storage: MemoryCloudSeriesMatchRuleStorage(),
      );
      await ruleRepository.upsert(
        CloudSeriesMatchRule(
          sourceId: source.id,
          parentPath: '/动漫',
          normalizedSeriesName: 'the resurrected',
          metadata: TmdbMetadata(
            id: 42,
            mediaType: TmdbMediaType.tv,
            title: '回魂计',
            genres: const <String>['悬疑'],
            language: 'zh-CN',
            matchedAt: DateTime.utc(2026, 7, 20),
            matchConfidence: 1,
          ),
          updatedAt: DateTime.utc(2026, 7, 20),
        ),
      );
      final indexer = CloudMediaIndexer(
        repository: repository,
        seriesMatchRuleRepository: ruleRepository,
        minRecognizedVideoSizeBytesProvider: () => 100,
      );

      await indexer.scan(
        source: source,
        client: _FakeCloudClient(<String, List<CloudFileEntry>>{
          '/动漫': <CloudFileEntry>[
            _file(
              'episode-5',
              '/动漫/The.Resurrected.S01E05.2160p.WEB-DL.mkv',
              size: 1000,
            ),
          ],
        }),
      );

      final item = (await repository.getBySource(source.id)).single;
      expect(item.tmdbId, 42);
      expect(item.tmdbTitle, '回魂计');
      expect(item.tmdbGenres, <String>['悬疑']);
    });

    test('没有季集资料的 OVA 和 Special 归入特别篇并保留原名待确认', () async {
      final repository =
          CloudMediaIndexRepository(storage: MemoryCloudMediaIndexStorage());
      final client = _FakeCloudClient({
        '/动漫': [
          _file('ova', '/动漫/Show OVA 01.mkv', size: _videoSize),
          _file('special', '/动漫/Show Special.mkv', size: _videoSize),
        ],
      });
      await CloudMediaIndexer(repository: repository)
          .scan(source: source, client: client);
      final items = await repository.getBySource(source.id);
      expect(items, hasLength(2));
      expect(items.every((item) => item.mediaType == CloudMediaType.special),
          isTrue);
      expect(
          items.every((item) =>
              item.seasonNumber == 0 &&
              item.episodeNumber == null &&
              item.episodeMatchPending &&
              item.displayName == item.remoteName),
          isTrue);
      expect(items.map((item) => item.seriesName).toSet(), {'Show'});
      expect(items.map((item) => item.workKey).toSet(), hasLength(1));
    });

    test('剧场版版本写入同一电影键并保留发布标签', () async {
      final repository =
          CloudMediaIndexRepository(storage: MemoryCloudMediaIndexStorage());
      const workPath = '/动漫/示例作品';
      const moviesPath = '$workPath/剧场版';
      final client = _FakeCloudClient(<String, List<CloudFileEntry>>{
        '/动漫': <CloudFileEntry>[_dir('work', workPath)],
        workPath: <CloudFileEntry>[_dir('movies', moviesPath)],
        moviesPath: <CloudFileEntry>[
          _file(
            'a4k',
            '$moviesPath/示例作品 剧场版 A 2160p.mkv',
            size: _videoSize,
          ),
          _file(
            'a1080',
            '$moviesPath/示例作品 剧场版 A 1080p.mkv',
            size: _videoSize,
          ),
          _file(
            'b',
            '$moviesPath/示例作品 剧场版 B.mkv',
            size: _videoSize,
          ),
        ],
      });

      await CloudMediaIndexer(
        repository: repository,
        minRecognizedVideoSizeBytesProvider: () => 100,
      ).scan(source: source, client: client);
      final items = await repository.getBySource(source.id);
      final movieA =
          items.where((item) => item.seriesName == '示例作品 剧场版 A').toList();
      final movieB =
          items.where((item) => item.seriesName == '示例作品 剧场版 B').toList();

      expect(movieA, hasLength(2));
      expect(movieA.map((item) => item.workKey).toSet(), hasLength(1));
      expect(
        movieA.every((item) => item.mediaType == CloudMediaType.movie),
        isTrue,
      );
      expect(
        movieA.map((item) => item.releaseTags.resolution).toSet(),
        <String?>{'2160p', '1080p'},
      );
      expect(movieB, hasLength(1));
      expect(movieB.single.workKey, isNot(movieA.first.workKey));
    });

    test('假面骑士 OOO 混合目录中的正剧剧场版和字幕都写入作品键', () async {
      final repository =
          CloudMediaIndexRepository(storage: MemoryCloudMediaIndexStorage());
      const oooRoot = '/动漫/[2010] 假面骑士OOO';
      const tvPath = '$oooRoot/OOO TV';
      const moviesPath = '$oooRoot/OOO 剧场版';
      const cutDirectory =
          '$moviesPath/[KRSUB][假面骑士×假面骑士 OOO & W feat.Skull Movie大战 Core导剪版][BDRIP][1080P][官方中文][外挂字幕]';
      const cutBase =
          "[KRSUB][Kamen Rider × Kamen Rider OOO & W feat. Skull Movie War Core Director's Cut][BDrip][1080p][HEVC-10bit][FLAC][CHS]";
      final client = _FakeCloudClient(<String, List<CloudFileEntry>>{
        '/动漫': <CloudFileEntry>[_dir('ooo-root', oooRoot)],
        oooRoot: <CloudFileEntry>[
          _dir('ooo-tv', tvPath),
          _dir('ooo-movies', moviesPath),
        ],
        tvPath: <CloudFileEntry>[
          for (var episode = 1; episode <= 3; episode++)
            _file(
              'ooo-$episode',
              '$tvPath/[KRL][Kamen Rider OOO][0$episode][BDRip][1080P][x265_AC3][Main10][9F632FD$episode].mkv',
              size: _videoSize,
            ),
          _file(
            'final-cut',
            '$tvPath/[PKM][假面骑士OOO最终话][DC][正式特效][x264].mkv',
            size: _videoSize,
          ),
        ],
        moviesPath: <CloudFileEntry>[
          _dir('core-cut', cutDirectory),
          _file(
            'ooo-10th',
            '$moviesPath/[双语字幕][假面骑士OOO][10th 复活的核心硬币][BDrip][1080P][×265_FLAC×2][MKV].mkv',
            size: _videoSize,
          ),
        ],
        cutDirectory: <CloudFileEntry>[
          _file('core-video', '$cutDirectory/$cutBase.mkv', size: _videoSize),
          _file('core-subtitle', '$cutDirectory/$cutBase.ass', size: 77 * 1024),
          _file('font-package', '$cutDirectory/font.zip',
              size: 30 * 1024 * 1024),
        ],
      });

      final result = await CloudMediaIndexer(
        repository: repository,
        minRecognizedVideoSizeBytesProvider: () => 100,
      ).scan(source: source, client: client);
      final items = await repository.getBySource(source.id);

      expect(result.videoCount, 6);
      expect(items, hasLength(6));
      expect(items.every((item) => item.workKey?.isNotEmpty == true), isTrue);
      final episodes = items
          .where((item) =>
              item.remoteId.startsWith('ooo-') && item.remoteId != 'ooo-10th')
          .toList();
      expect(episodes, hasLength(3));
      expect(episodes.map((item) => item.workKey).toSet(), hasLength(1));
      expect(episodes.every((item) => item.mediaType == CloudMediaType.episode),
          isTrue);
      final anniversary =
          items.singleWhere((item) => item.remoteId == 'ooo-10th');
      expect(anniversary.mediaType, CloudMediaType.movie);
      final coreMovie =
          items.singleWhere((item) => item.remoteId == 'core-video');
      expect(coreMovie.mediaType, CloudMediaType.movie);
      expect(coreMovie.subtitlePaths, <String>['$cutDirectory/$cutBase.ass']);
    });

    test('使用队列递归扫描、去重、筛选视频并关联同名和集数字幕', () async {
      final repository = CloudMediaIndexRepository(
        storage: MemoryCloudMediaIndexStorage(),
      );
      final client = _FakeCloudClient(<String, List<CloudFileEntry>>{
        '/动漫': <CloudFileEntry>[
          _dir('season', '/动漫/Season 1'),
          _file('movie', '/动漫/Movie.mkv', size: _videoSize),
          _file('movie-copy', '/动漫/./Movie.mkv', size: _videoSize),
          _file('movie-sub', '/动漫/Movie.ass', size: 1200),
          _file('tiny', '/动漫/Tiny.mp4', size: 1024),
        ],
        '/动漫/Season 1': <CloudFileEntry>[
          _dir('subs', '/动漫/Season 1/Subs'),
          _file('episode', '/动漫/Season 1/Show S01E02.mkv', size: _videoSize),
        ],
        '/动漫/Season 1/Subs': <CloudFileEntry>[
          _file('episode-sub', '/动漫/Season 1/Subs/Show - 02.zh.srt', size: 900),
        ],
      });

      final result = await CloudMediaIndexer(repository: repository).scan(
        source: source,
        client: client,
      );

      expect(result.cancelled, isFalse);
      expect(result.failures, 0);
      expect(result.scanned, 3);
      final items = await repository.getBySource(source.id);
      expect(items, hasLength(2));
      expect(items.firstWhere((item) => item.name == 'Movie.mkv').subtitlePaths,
          <String>['/动漫/Movie.ass']);
      expect(
        items.firstWhere((item) => item.name.contains('S01E02')).subtitlePaths,
        <String>['/动漫/Season 1/Subs/Show - 02.zh.srt'],
      );
      expect(client.maxConcurrentLists, lessThanOrEqualTo(3));
    });

    test('索引按来源隔离，未变化目录复用旧索引', () async {
      final repository = CloudMediaIndexRepository(
        storage: MemoryCloudMediaIndexStorage(),
      );
      final entries = <String, List<CloudFileEntry>>{
        '/动漫': <CloudFileEntry>[
          _file('same-id', '/动漫/Same.mkv', size: _videoSize),
        ],
      };
      final indexer = CloudMediaIndexer(repository: repository);
      await indexer.scan(source: source, client: _FakeCloudClient(entries));
      final second = await indexer.scan(
        source: const CloudSource(
          id: 'openlist-b',
          type: CloudSourceType.openList,
          name: '另一个来源',
          baseUrl: 'https://other.example.com',
          rootPaths: <String>['/动漫'],
        ),
        client: _FakeCloudClient(entries),
      );
      final unchanged = await indexer.scan(
        source: source,
        client: _FakeCloudClient(entries),
      );

      expect(second.scanned, 1);
      expect(unchanged.skipped, 1);
      expect(await repository.getBySource('openlist-a'), hasLength(1));
      expect(await repository.getBySource('openlist-b'), hasLength(1));
    });

    test('配置根目录缩减时移除旧根媒体，即使保留根未变化', () async {
      final repository =
          CloudMediaIndexRepository(storage: MemoryCloudMediaIndexStorage());
      final indexer = CloudMediaIndexer(repository: repository);
      await indexer.scan(
        source: const CloudSource(
          id: 'roots',
          type: CloudSourceType.openList,
          name: '多根目录',
          baseUrl: 'https://drive.example.com',
          rootPaths: <String>['/A', '/B'],
        ),
        client: _FakeCloudClient(<String, List<CloudFileEntry>>{
          '/A': <CloudFileEntry>[_file('a', '/A/A.mkv', size: _videoSize)],
          '/B': <CloudFileEntry>[_file('b', '/B/B.mkv', size: _videoSize)],
        }),
      );

      await indexer.scan(
        source: const CloudSource(
          id: 'roots',
          type: CloudSourceType.openList,
          name: '单根目录',
          baseUrl: 'https://drive.example.com',
          rootPaths: <String>['/A'],
        ),
        client: _FakeCloudClient(<String, List<CloudFileEntry>>{
          '/A': <CloudFileEntry>[_file('a', '/A/A.mkv', size: _videoSize)],
        }),
      );

      expect((await repository.getBySource('roots')).map((item) => item.name),
          <String>['A.mkv']);
    });

    test('配置根目录扩展时写入新增根媒体', () async {
      final repository =
          CloudMediaIndexRepository(storage: MemoryCloudMediaIndexStorage());
      final indexer = CloudMediaIndexer(repository: repository);
      const oneRoot = CloudSource(
        id: 'roots',
        type: CloudSourceType.openList,
        name: '根目录',
        baseUrl: 'https://drive.example.com',
        rootPaths: <String>['/A'],
      );
      await indexer.scan(
        source: oneRoot,
        client: _FakeCloudClient(<String, List<CloudFileEntry>>{
          '/A': <CloudFileEntry>[_file('a', '/A/A.mkv', size: _videoSize)],
        }),
      );
      await indexer.scan(
        source: const CloudSource(
          id: 'roots',
          type: CloudSourceType.openList,
          name: '根目录',
          baseUrl: 'https://drive.example.com',
          rootPaths: <String>['/A', '/B'],
        ),
        client: _FakeCloudClient(<String, List<CloudFileEntry>>{
          '/A': <CloudFileEntry>[_file('a', '/A/A.mkv', size: _videoSize)],
          '/B': <CloudFileEntry>[_file('b', '/B/B.mkv', size: _videoSize)],
        }),
      );

      expect(await repository.getBySource('roots'), hasLength(2));
    });

    test('百度重叠根目录按 fs_id 去重并匹配外部字幕', () async {
      final repository =
          CloudMediaIndexRepository(storage: MemoryCloudMediaIndexStorage());
      const baiduSource = CloudSource(
        id: 'baidu-a',
        type: CloudSourceType.baidu,
        name: '百度媒体库',
        baseUrl: 'https://pan.baidu.com',
        rootPaths: <String>['/剧集/回魂计', '/剧集/回魂计/第二季'],
      );
      const workPath = '/剧集/回魂计';
      const seasonPath = '$workPath/第二季';
      final client = _FakeCloudClient(<String, List<CloudFileEntry>>{
        workPath: <CloudFileEntry>[
          _dir('season-2', seasonPath),
        ],
        seasonPath: <CloudFileEntry>[
          _file(
            '1001',
            '$seasonPath/回魂计.S02E01.2160p.mkv',
            size: 200,
          ),
          _file(
            '1002',
            '$seasonPath/回魂计.S02E01.1080p.mkv',
            size: 200,
          ),
          _file('1003', '$seasonPath/回魂计.S02E02.mkv', size: 200),
          _file('2001', '$seasonPath/回魂计.S02E01.ass', size: 20),
        ],
      });

      final result = await CloudMediaIndexer(
        repository: repository,
        minRecognizedVideoSizeBytesProvider: () => 100,
      ).scan(source: baiduSource, client: client);
      final items = await repository.getBySource(baiduSource.id);

      expect(result.videoCount, 3);
      expect(items, hasLength(3));
      expect(items.map((item) => item.remoteId).toSet(),
          <String>{'1001', '1002', '1003'});
      expect(
        items
            .where((item) => item.episodeNumber == 1)
            .every((item) => item.subtitleRefs.single.id == '2001'),
        isTrue,
      );
    });

    test('视频目录变化时仍可匹配未变化字幕目录', () async {
      final repository =
          CloudMediaIndexRepository(storage: MemoryCloudMediaIndexStorage());
      final indexer = CloudMediaIndexer(repository: repository);
      await indexer.scan(
          source: source,
          client: _FakeCloudClient(<String, List<CloudFileEntry>>{
            '/动漫': <CloudFileEntry>[_dir('season-new', '/动漫/Season 1')],
            '/动漫/Season 1': <CloudFileEntry>[
              _dir('subs', '/动漫/Season 1/Subs'),
              _file('video', '/动漫/Season 1/Show S01E02.mkv', size: _videoSize),
            ],
            '/动漫/Season 1/Subs': <CloudFileEntry>[
              _file('sub', '/动漫/Season 1/Subs/Show S01E02.srt', size: 100),
            ],
          }));

      await indexer.scan(
          source: source,
          client: _FakeCloudClient(<String, List<CloudFileEntry>>{
            '/动漫': <CloudFileEntry>[_dir('season', '/动漫/Season 1')],
            '/动漫/Season 1': <CloudFileEntry>[
              _dir('subs', '/动漫/Season 1/Subs'),
              _file('video-new', '/动漫/Season 1/Show S01E02.mkv',
                  size: _videoSize),
            ],
            '/动漫/Season 1/Subs': <CloudFileEntry>[
              _file('sub', '/动漫/Season 1/Subs/Show S01E02.srt', size: 100),
            ],
          }));

      expect((await repository.getBySource(source.id)).single.subtitlePaths,
          <String>['/动漫/Season 1/Subs/Show S01E02.srt']);
    });

    test('外挂字幕子目录按同名分集关联远程 ASS', () async {
      final repository =
          CloudMediaIndexRepository(storage: MemoryCloudMediaIndexStorage());
      const seasonPath = '/动漫/异世界悠闲农家S01';
      const subtitlePath = '$seasonPath/外挂字幕';
      const videoName =
          '[VCB-Studio] Isekai Nonbiri Nouka [01][Ma10p_1080p][x265_flac].mkv';
      const subtitleName =
          '[VCB-Studio] Isekai Nonbiri Nouka [01][Ma10p_1080p][x265_flac].ass';
      final client = _FakeCloudClient(<String, List<CloudFileEntry>>{
        '/动漫': <CloudFileEntry>[_dir('season', seasonPath)],
        seasonPath: <CloudFileEntry>[
          _dir('subtitles', subtitlePath),
          _file('video', '$seasonPath/$videoName', size: 200),
        ],
        subtitlePath: <CloudFileEntry>[
          _file('subtitle', '$subtitlePath/$subtitleName', size: 20),
        ],
      });

      final result = await CloudMediaIndexer(
        repository: repository,
        minRecognizedVideoSizeBytesProvider: () => 100,
      ).scan(source: source, client: client);
      final item = (await repository.getBySource(source.id)).single;

      expect(result.matchedSubtitleCount, 1);
      expect(
        item.subtitleRefs,
        const <CloudRemoteRef>[
          CloudRemoteRef(
            id: 'subtitle',
            path: '$subtitlePath/$subtitleName',
          ),
        ],
      );
    });

    test('字幕目录变化或删除时重新匹配复用视频', () async {
      final repository =
          CloudMediaIndexRepository(storage: MemoryCloudMediaIndexStorage());
      final indexer = CloudMediaIndexer(repository: repository);
      Map<String, List<CloudFileEntry>> tree(
              List<CloudFileEntry> subtitles, int revision) =>
          <String, List<CloudFileEntry>>{
            '/动漫': <CloudFileEntry>[_dir('season-$revision', '/动漫/Season 1')],
            '/动漫/Season 1': <CloudFileEntry>[
              _dir('subs-$revision', '/动漫/Season 1/Subs'),
              _file('video', '/动漫/Season 1/Show S01E02.mkv', size: _videoSize),
            ],
            '/动漫/Season 1/Subs': subtitles,
          };
      await indexer.scan(
          source: source,
          client: _FakeCloudClient(tree(const <CloudFileEntry>[], 1)));
      await indexer.scan(
          source: source,
          client: _FakeCloudClient(tree(<CloudFileEntry>[
            _file('sub', '/动漫/Season 1/Subs/Show S01E02.srt', size: 100),
          ], 2)));
      expect((await repository.getBySource(source.id)).single.subtitlePaths,
          isNotEmpty);

      await indexer.scan(
          source: source,
          client: _FakeCloudClient(tree(const <CloudFileEntry>[], 3)));
      expect((await repository.getBySource(source.id)).single.subtitlePaths,
          isEmpty);
    });

    test('目录指纹可检测名称、路径和类型变化', () async {
      final repository =
          CloudMediaIndexRepository(storage: MemoryCloudMediaIndexStorage());
      final indexer = CloudMediaIndexer(repository: repository);
      await indexer.scan(
          source: source,
          client: _FakeCloudClient(<String, List<CloudFileEntry>>{
            '/动漫': <CloudFileEntry>[
              _file('same', '/动漫/Old.mkv', size: _videoSize)
            ],
          }));
      final changed = await indexer.scan(
          source: source,
          client: _FakeCloudClient(<String, List<CloudFileEntry>>{
            '/动漫': <CloudFileEntry>[
              CloudFileEntry(
                  id: 'same',
                  remotePath: '/动漫/New.mkv',
                  name: 'New.mkv',
                  size: _videoSize,
                  modifiedAt: DateTime.utc(2026, 7, 15),
                  isDirectory: false),
            ],
          }));
      expect(changed.skipped, 0);
      expect((await repository.getBySource(source.id)).single.name, 'New.mkv');
    });

    test('未变化父目录仍遍历子目录并发现孙级变化', () async {
      final repository =
          CloudMediaIndexRepository(storage: MemoryCloudMediaIndexStorage());
      final indexer = CloudMediaIndexer(repository: repository);
      final tree = <String, List<CloudFileEntry>>{
        '/动漫': <CloudFileEntry>[_dir('season', '/动漫/Season 1')],
        '/动漫/Season 1': <CloudFileEntry>[
          _file('video', '/动漫/Season 1/Show.mkv', size: _videoSize),
        ],
      };
      await indexer.scan(source: source, client: _FakeCloudClient(tree));
      final changedTree = <String, List<CloudFileEntry>>{
        '/动漫': tree['/动漫']!,
        '/动漫/Season 1': <CloudFileEntry>[
          _file('video-new', '/动漫/Season 1/Changed.mkv', size: _videoSize),
        ],
      };
      final secondClient = _FakeCloudClient(changedTree);

      final result = await indexer.scan(source: source, client: secondClient);

      expect(result.skipped, 1);
      expect(secondClient.listedPaths,
          containsAll(<String>['/动漫', '/动漫/Season 1']));
      expect(await repository.getBySource(source.id), hasLength(1));
      expect(
          (await repository.getBySource(source.id)).single.name, 'Changed.mkv');
    });

    test('根目录读取失败时保留全部缓存后代', () async {
      final repository =
          CloudMediaIndexRepository(storage: MemoryCloudMediaIndexStorage());
      final indexer = CloudMediaIndexer(repository: repository);
      await indexer.scan(
        source: const CloudSource(
          id: 'root-source',
          type: CloudSourceType.openList,
          name: '根目录',
          baseUrl: 'https://drive.example.com',
          rootPaths: <String>['/'],
        ),
        client: _FakeCloudClient(<String, List<CloudFileEntry>>{
          '/': <CloudFileEntry>[_dir('series', '/Series')],
          '/Series': <CloudFileEntry>[
            _dir('deep', '/Series/Deep'),
            _file('one', '/Series/One.mkv', size: _videoSize),
          ],
          '/Series/Deep': <CloudFileEntry>[
            _file('two', '/Series/Deep/Two.mkv', size: _videoSize),
          ],
        }),
      );
      final result = await indexer.scan(
        source: const CloudSource(
          id: 'root-source',
          type: CloudSourceType.openList,
          name: '根目录',
          baseUrl: 'https://drive.example.com',
          rootPaths: <String>['/'],
        ),
        client: _FakeCloudClient(const <String, List<CloudFileEntry>>{},
            failedPaths: <String>{'/'}),
      );

      expect(result.failedPaths, <String>['/']);
      expect(await repository.getBySource('root-source'), hasLength(2));
    });

    test('忽略并报告越过配置根目录的服务端条目', () async {
      final repository =
          CloudMediaIndexRepository(storage: MemoryCloudMediaIndexStorage());
      final result = await CloudMediaIndexer(repository: repository).scan(
        source: source,
        client: _FakeCloudClient(<String, List<CloudFileEntry>>{
          '/动漫': <CloudFileEntry>[
            _file('escape', '/动漫/../秘密/Escape.mkv', size: _videoSize),
            _file('outside', '/其他/Outside.mkv', size: _videoSize),
            _file('relative', 'Relative.mkv', size: _videoSize),
            _file('valid', '/动漫/Valid.mkv', size: _videoSize),
          ],
        }),
      );

      expect(result.failures, 3);
      expect(
          (await repository.getBySource(source.id)).single.name, 'Valid.mkv');
    });

    test('深层目录失败保留该路径及缓存后代媒体', () async {
      final repository =
          CloudMediaIndexRepository(storage: MemoryCloudMediaIndexStorage());
      final indexer = CloudMediaIndexer(repository: repository);
      await indexer.scan(
          source: source,
          client: _FakeCloudClient(<String, List<CloudFileEntry>>{
            '/动漫': <CloudFileEntry>[_dir('season-1', '/动漫/Season 1')],
            '/动漫/Season 1': <CloudFileEntry>[
              _dir('deep-1', '/动漫/Season 1/Deep')
            ],
            '/动漫/Season 1/Deep': <CloudFileEntry>[
              _dir('deeper', '/动漫/Season 1/Deep/Deeper'),
              _file('video', '/动漫/Season 1/Deep/Old.mkv', size: _videoSize),
            ],
            '/动漫/Season 1/Deep/Deeper': <CloudFileEntry>[
              _file('video-2', '/动漫/Season 1/Deep/Deeper/Old2.mkv',
                  size: _videoSize),
            ],
          }));
      final result = await indexer.scan(
          source: source,
          client: _FakeCloudClient(<String, List<CloudFileEntry>>{
            '/动漫': <CloudFileEntry>[_dir('season-2', '/动漫/Season 1')],
            '/动漫/Season 1': <CloudFileEntry>[
              _dir('deep-2', '/动漫/Season 1/Deep')
            ],
          }, failedPaths: <String>{
            '/动漫/Season 1/Deep'
          }));

      expect(result.failedPaths, <String>['/动漫/Season 1/Deep']);
      expect(await repository.getBySource(source.id), hasLength(2));
    });

    test('相同季集号字幕不会跨同级剧集目录串配', () async {
      final repository =
          CloudMediaIndexRepository(storage: MemoryCloudMediaIndexStorage());
      await CloudMediaIndexer(repository: repository).scan(
        source: source,
        client: _FakeCloudClient(<String, List<CloudFileEntry>>{
          '/动漫': <CloudFileEntry>[
            _dir('a', '/动漫/SeriesA'),
            _dir('b', '/动漫/SeriesB'),
          ],
          '/动漫/SeriesA': <CloudFileEntry>[
            _file('video-a', '/动漫/SeriesA/SeriesA S01E01.mkv',
                size: _videoSize),
          ],
          '/动漫/SeriesB': <CloudFileEntry>[
            _dir('subs-b', '/动漫/SeriesB/Subs'),
          ],
          '/动漫/SeriesB/Subs': <CloudFileEntry>[
            _file('sub-b', '/动漫/SeriesB/Subs/SeriesB S01E01.srt', size: 100),
          ],
        }),
      );

      expect((await repository.getBySource(source.id)).single.subtitlePaths,
          isEmpty);
    });

    test('同目录相同季集号但系列名不同的字幕不会串配', () async {
      final repository =
          CloudMediaIndexRepository(storage: MemoryCloudMediaIndexStorage());
      await CloudMediaIndexer(repository: repository).scan(
        source: source,
        client: _FakeCloudClient(<String, List<CloudFileEntry>>{
          '/动漫': <CloudFileEntry>[
            _file('video', '/动漫/SeriesA S01E01.mkv', size: _videoSize),
            _file('sub', '/动漫/SeriesB S01E01.srt', size: 100),
          ],
        }),
      );
      expect((await repository.getBySource(source.id)).single.subtitlePaths,
          isEmpty);
    });

    test('单目录失败继续并报告路径', () async {
      final repository = CloudMediaIndexRepository(
        storage: MemoryCloudMediaIndexStorage(),
      );
      final client = _FakeCloudClient(<String, List<CloudFileEntry>>{
        '/动漫': <CloudFileEntry>[
          _dir('ok', '/动漫/OK'),
          _dir('bad', '/动漫/Bad'),
        ],
        '/动漫/OK': <CloudFileEntry>[
          _file('video', '/动漫/OK/Good.mkv', size: _videoSize),
        ],
      }, failedPaths: <String>{
        '/动漫/Bad'
      });

      const xunleiSource = CloudSource(
        id: 'xunlei-partial-failure',
        type: CloudSourceType.xunlei,
        name: '迅雷归档',
        baseUrl: 'https://pan.xunlei.com',
        rootPaths: <String>['/动漫'],
      );
      final result = await CloudMediaIndexer(repository: repository).scan(
        source: xunleiSource,
        client: client,
      );

      expect(result.failures, 1);
      expect(result.failedPaths, <String>['/动漫/Bad']);
      expect(await repository.getBySource(xunleiSource.id), hasLength(1));
    });

    test('取消保留旧完整索引且同来源并发扫描被拒绝', () async {
      final repository = CloudMediaIndexRepository(
        storage: MemoryCloudMediaIndexStorage(),
      );
      final indexer = CloudMediaIndexer(repository: repository);
      await indexer.scan(
        source: source,
        client: _FakeCloudClient(<String, List<CloudFileEntry>>{
          '/动漫': <CloudFileEntry>[
            _file('old', '/动漫/Old.mkv', size: _videoSize),
          ],
        }),
      );
      final blocker = Completer<void>();
      final started = Completer<void>();
      final token = CloudScanCancellationToken();
      final operation = indexer.scan(
        source: source,
        client: _FakeCloudClient(
          <String, List<CloudFileEntry>>{
            '/动漫': <CloudFileEntry>[
              _file('new', '/动漫/New.mkv', size: _videoSize),
            ],
          },
          listStarted: started,
          releaseList: blocker,
        ),
        cancellationToken: token,
      );
      await started.future;
      await expectLater(
        indexer.scan(source: source, client: _FakeCloudClient(const {})),
        throwsA(isA<CloudScanInProgressException>()),
      );
      token.cancel();
      blocker.complete();

      expect((await operation).cancelled, isTrue);
      expect((await repository.getBySource(source.id)).single.name, 'Old.mkv');
    });

    test('跨索引器实例拒绝同来源并发但允许不同来源', () async {
      final storage = MemoryCloudMediaIndexStorage();
      final first = CloudMediaIndexer(
          repository: CloudMediaIndexRepository(storage: storage));
      final second = CloudMediaIndexer(
          repository: CloudMediaIndexRepository(storage: storage));
      final started = Completer<void>();
      final release = Completer<void>();
      final running = first.scan(
          source: source,
          client: _FakeCloudClient(const <String, List<CloudFileEntry>>{},
              listStarted: started, releaseList: release));
      await started.future;
      await expectLater(
          second.scan(source: source, client: _FakeCloudClient(const {})),
          throwsA(isA<CloudScanInProgressException>()));
      final other = second.scan(
          source: const CloudSource(
              id: 'other',
              type: CloudSourceType.openList,
              name: 'other',
              baseUrl: 'https://other',
              rootPaths: <String>['/']),
          client: _FakeCloudClient(
              const <String, List<CloudFileEntry>>{'/': <CloudFileEntry>[]}));
      release.complete();
      await Future.wait(<Future<Object?>>[running, other]);
    });

    test('损坏持久化记录被隔离', () async {
      final storage = MemoryCloudMediaIndexStorage();
      await storage.write(<String, Object?>{
        'items': <Object?>[
          <String, Object?>{'sourceId': 7},
          <String, Object?>{
            'sourceId': 'a',
            'remoteId': 'id',
            'remotePath': '/A.mkv',
            'name': 'A.mkv',
            'size': _videoSize,
            'seriesName': 'A',
          },
        ],
        'fingerprints': <String, Object?>{},
      });
      final repository = CloudMediaIndexRepository(storage: storage);

      expect(await repository.getBySource('a'), hasLength(1));
    });
  });

  test('115 旧目录在播放时补配字幕，保留手动刮削和其他来源的同名文件', () async {
    final repository =
        CloudMediaIndexRepository(storage: MemoryCloudMediaIndexStorage());
    final indexer = CloudMediaIndexer(repository: repository);
    final videos = [
      _file('1', '/动漫/Show S01E01.mkv', size: _videoSize),
      _file('2', '/动漫/Show S01E02.mkv', size: _videoSize),
    ];
    final other = CloudSource(
        id: 'other',
        type: CloudSourceType.openList,
        baseUrl: 'https://other.example.org',
        name: '另一来源',
        rootPaths: source.rootPaths);
    for (final src in [source, other]) {
      await indexer.scan(
          source: src, client: _FakeCloudClient({'/动漫': videos}));
    }
    await repository.updateMatching(source.id, (_) => true,
        (item) => item.copyWith(tmdbId: 123).withEffectiveWorkTitle('人工匹配'));
    final remote = _FakeCloudClient({
      '/动漫': [...videos, _dir('subs', '/动漫/字幕')],
      '/动漫/字幕': [
        _file('a', '/动漫/字幕/Show S01E01.chs.ass', size: 30),
        _file('b', '/动漫/字幕/Show S01E02.chs.ass', size: 30),
        _file('other', '/越界/Show S01E02.chs.ass', size: 30),
      ],
      '/动漫/独立': [
        _file('c', '/动漫/独立/Another S01E01.ass', size: 40),
        _file('d', '/动漫/独立/Another S01E02.ass', size: 40),
        _file('e', '/动漫/独立/Another S02E02.ass', size: 40),
      ],
    });
    final session = CloudSubtitleSession(
        source: source,
        video: CloudSubtitleSession.ref(videos.last),
        cache: CloudSubtitleCache(),
        createClient: () async => remote,
        route: '115 直连',
        repository: repository);
    expect((await session.discover()).single.id, 'b');
    expect(remote.listedPaths, ['/动漫', '/动漫/字幕']);
    expect((await session.discover()).single.id, 'b');
    expect(remote.listedPaths, hasLength(2));
    final updated = await repository.getBySource(source.id);
    expect(updated.map((item) => item.subtitleRefs.single.id),
        unorderedEquals(['a', 'b']));
    expect(updated.every((item) => item.tmdbId == 123), isTrue);
    expect(
        (await repository.getBySource(other.id))
            .every((item) => item.subtitleRefs.isEmpty),
        isTrue);
    final linked =
        await session.discover(linked: session.folder('/动漫/独立'), refresh: true);
    expect(linked.map((ref) => ref.id), ['d', 'b']);
    expect(session.restore({'id': 'x', 'path': '/动漫/../其他/sub.srt'}), isNull);
    expect(session.folder('/动漫2'), isNull);
    expect(remote.closeCalls, remote.listedPaths.length);
  });

  group('CloudSubtitleCache', () {
    test('SUP 使用 200 MiB 上限并原样保留二进制内容，文本上限仍为 20 MiB', () async {
      final root = await Directory.systemTemp.createTemp('kyy-sup-limit-');
      addTearDown(() => root.delete(recursive: true));
      final bytes = [239, 187, 191, 239, 187, 191, 80, 71, 0, 255];
      var downloads = 0;
      final cache = CloudSubtitleCache(
          cacheRoot: root,
          downloader: (_) async {
            downloads++;
            return bytes;
          });
      Future<String?> load(String name, int size) => cache.cacheBeforePlayback(
          sourceId: 'a',
          subtitle: _file('1', '/字幕/$name', size: size),
          client: _FakeCloudClient({}));
      expect(await load('过大.sup', (200 << 20) + 1), isNull);
      expect(await load('过大.ass', (20 << 20) + 1), isNull);
      final path = await load('特效.SUP', 200 << 20);
      expect(await File(path!).readAsBytes(), bytes);
      expect(await load('特效.SUP', 200 << 20), path);
      expect(await File(path).readAsBytes(), bytes);
      expect(downloads, 1);
    });

    test('115 同源代理流式下载 SUP，拒绝跨站重定向和短文件，清理临时文件', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final root = await Directory.systemTemp.createTemp('kyy-sup-stream-');
      addTearDown(() => root.delete(recursive: true));
      final base = 'http://127.0.0.1:${server.port}';
      final requests = <String>[];
      server.listen((request) async {
        requests.add(request.uri.path);
        expect(request.headers.value('Authorization'), isNull);
        if (request.uri.path == '/p/redirect') {
          request.response
            ..statusCode = 302
            ..headers.set('Location', '$base/bad');
        } else {
          request.response.add([80, 71]);
          await request.response.flush();
          request.response.add([1, 2]);
        }
        await request.response.close();
      });
      final cache = CloudSubtitleCache(cacheRoot: root);
      Future<String?> load(String name, int size) => cache.cacheBeforePlayback(
          sourceId: 'src',
          subtitle: _file(name, '/字幕/$name.sup', size: size),
          client: _SubtitleProxyClient(Uri.parse('$base/p/$name')),
          openListBaseUrl: base,
          sourceType: CloudSourceType.openList);
      final path = await load('good', 4);
      expect(await File(path!).readAsBytes(), [80, 71, 1, 2]);
      expect(await load('short', 5), isNull);
      expect(await load('redirect', 4), isNull);
      expect(requests, ['/p/good', '/p/short', '/p/redirect']);
      expect(
          root.listSync(recursive: true).whereType<File>().map((f) => f.path),
          [path]);
    });

    test('缓存 ASS 字幕时把重复 UTF-8 BOM 归一为一个', () async {
      final directory = await Directory.systemTemp.createTemp('cloud_sub_bom_');
      addTearDown(() => directory.delete(recursive: true));
      final bytes = <int>[
        0xEF,
        0xBB,
        0xBF,
        0xEF,
        0xBB,
        0xBF,
        ...utf8.encode('[Script Info]\r\n[Events]\r\n'),
      ];
      final cache = CloudSubtitleCache(
        cacheRoot: directory,
        downloader: (_) async => bytes,
      );

      final path = await cache.cacheBeforePlayback(
        sourceId: 'source',
        subtitle: _file('double-bom', '/Subs/Episode.ass', size: bytes.length),
        client: _FakeCloudClient(const <String, List<CloudFileEntry>>{}),
      );

      expect(path, isNotNull);
      expect(
        File(path!).readAsBytesSync(),
        <int>[
          0xEF,
          0xBB,
          0xBF,
          ...utf8.encode('[Script Info]\r\n[Events]\r\n'),
        ],
      );
    });

    test('复用已有 ASS 缓存时修复重复 UTF-8 BOM', () async {
      final directory =
          await Directory.systemTemp.createTemp('cloud_sub_existing_bom_');
      addTearDown(() => directory.delete(recursive: true));
      final body = utf8.encode('[Script Info]\r\n[Events]\r\n');
      final cache = CloudSubtitleCache(
        cacheRoot: directory,
        downloader: (_) async => <int>[0xEF, 0xBB, 0xBF, ...body],
      );
      final subtitle = _file(
        'existing-double-bom',
        '/Subs/Episode.ass',
        size: body.length + 3,
      );
      final client = _FakeCloudClient(const <String, List<CloudFileEntry>>{});
      final path = await cache.cacheBeforePlayback(
        sourceId: 'source',
        subtitle: subtitle,
        client: client,
      );
      await File(path!).writeAsBytes(
        <int>[0xEF, 0xBB, 0xBF, 0xEF, 0xBB, 0xBF, ...body],
        flush: true,
      );

      final reusedPath = await cache.cacheBeforePlayback(
        sourceId: 'source',
        subtitle: subtitle,
        client: client,
      );

      expect(reusedPath, path);
      expect(
        File(path).readAsBytesSync(),
        <int>[0xEF, 0xBB, 0xBF, ...body],
      );
    });

    test('只缓存支持的小字幕并使用稳定安全文件名', () async {
      final directory = await Directory.systemTemp.createTemp('cloud_sub_');
      addTearDown(() => directory.delete(recursive: true));
      final client = _FakeCloudClient(const <String, List<CloudFileEntry>>{});
      final cache = CloudSubtitleCache(
        cacheRoot: directory,
        downloader: (_) async => <int>[1, 2, 3],
      );
      final subtitle = _file('id:/unsafe', '/Subs/Episode 01.ass', size: 3);

      final path = await cache.cacheBeforePlayback(
        sourceId: 'source:/one',
        subtitle: subtitle,
        client: client,
      );

      expect(path, isNotNull);
      expect(File(path!).readAsBytesSync(), <int>[1, 2, 3]);
      expect(path, endsWith('.ass'));
      expect(p.basename(path), matches(RegExp(r'^[a-f0-9]{64}\.ass$')));
      expect(
        await cache.cacheBeforePlayback(
          sourceId: source.id,
          subtitle: _file('video', '/Movie.mkv', size: _videoSize),
          client: client,
        ),
        isNull,
      );
    });

    test('不同稳定 ID 清理后不会产生文件名碰撞', () async {
      final directory =
          await Directory.systemTemp.createTemp('cloud_sub_collision_');
      addTearDown(() => directory.delete(recursive: true));
      final cache = CloudSubtitleCache(
          cacheRoot: directory, downloader: (_) async => <int>[1]);
      final client = _FakeCloudClient(const <String, List<CloudFileEntry>>{});
      final first = await cache.cacheBeforePlayback(
          sourceId: 'source',
          subtitle: _file('a/b', '/A.srt', size: 1),
          client: client);
      final second = await cache.cacheBeforePlayback(
          sourceId: 'source',
          subtitle: _file('a:b', '/B.srt', size: 1),
          client: client);
      expect(first, isNot(second));
    });

    test('远端字幕内容版本变化生成新的缓存文件', () async {
      final directory =
          await Directory.systemTemp.createTemp('cloud_sub_version_');
      addTearDown(() => directory.delete(recursive: true));
      final cache = CloudSubtitleCache(
          cacheRoot: directory, downloader: (_) async => <int>[1]);
      final client = _FakeCloudClient(const <String, List<CloudFileEntry>>{});
      CloudFileEntry subtitle(DateTime modifiedAt, int size) => CloudFileEntry(
            id: 'same-id',
            remotePath: '/Subs/A.srt',
            name: 'A.srt',
            size: size,
            modifiedAt: modifiedAt,
            isDirectory: false,
          );

      final first = await cache.cacheBeforePlayback(
          sourceId: 'source',
          subtitle: subtitle(DateTime.utc(2026, 1, 1), 1),
          client: client);
      final updated = await cache.cacheBeforePlayback(
          sourceId: 'source',
          subtitle: subtitle(DateTime.utc(2026, 1, 2), 2),
          client: client);

      expect(first, isNot(updated));
    });

    test('并发缓存同一字幕只下载一次且不暴露部分文件', () async {
      final directory =
          await Directory.systemTemp.createTemp('cloud_sub_single_');
      addTearDown(() => directory.delete(recursive: true));
      final release = Completer<List<int>>();
      final downloadStarted = Completer<void>();
      var downloads = 0;
      CloudSubtitleCache cache() => CloudSubtitleCache(
            cacheRoot: directory,
            downloader: (_) {
              downloads++;
              if (!downloadStarted.isCompleted) downloadStarted.complete();
              return release.future;
            },
          );
      final subtitle = _file('same', '/Subs/A.srt', size: 3);
      final client = _FakeCloudClient(const <String, List<CloudFileEntry>>{});
      final first = cache().cacheBeforePlayback(
          sourceId: 'source', subtitle: subtitle, client: client);
      final second = cache().cacheBeforePlayback(
          sourceId: 'source', subtitle: subtitle, client: client);
      await downloadStarted.future;

      expect(downloads, 1);
      expect(directory.listSync(recursive: true).whereType<File>(), isEmpty);
      release.complete(<int>[1, 2, 3]);
      final paths = await Future.wait(<Future<String?>>[first, second]);
      expect(paths.toSet(), hasLength(1));
      expect(File(paths.first!).readAsBytesSync(), <int>[1, 2, 3]);
      expect(
          directory.listSync(recursive: true).whereType<File>(), hasLength(1));
    });

    test('下载失败返回 null，清理超过三十天缓存', () async {
      final directory = await Directory.systemTemp.createTemp('cloud_sub_');
      addTearDown(() => directory.delete(recursive: true));
      final sourceDirectory = Directory(
        '${directory.path}${Platform.pathSeparator}cloud_subtitles${Platform.pathSeparator}source',
      );
      await sourceDirectory.create(recursive: true);
      final oldFile =
          File('${sourceDirectory.path}${Platform.pathSeparator}old.srt');
      final freshFile =
          File('${sourceDirectory.path}${Platform.pathSeparator}fresh.srt');
      await oldFile.writeAsString('old');
      await freshFile.writeAsString('fresh');
      await oldFile
          .setLastModified(DateTime.now().subtract(const Duration(days: 31)));
      final cache = CloudSubtitleCache(
        cacheRoot: directory,
        downloader: (_) => throw StateError('下载失败'),
      );

      final failed = await cache.cacheBeforePlayback(
        sourceId: source.id,
        subtitle: _file('sub', '/A.srt', size: 3),
        client: _FakeCloudClient(const <String, List<CloudFileEntry>>{}),
      );
      final removed = await cache.cleanExpired(now: DateTime.now());

      expect(failed, isNull);
      expect(
        directory
            .listSync(recursive: true)
            .whereType<File>()
            .where((file) => file.path.endsWith('.download')),
        isEmpty,
      );
      expect(removed, 1);
      expect(oldFile.existsSync(), isFalse);
      expect(freshFile.existsSync(), isTrue);
    });
  });

  test('CloudLibraryController 暴露扫描失败并可重试', () async {
    final sourceRepository = CloudSourceRepository(
      storage: MemoryCloudSourceStorage(),
      credentialStore: MemoryCloudCredentialStore(),
    );
    await sourceRepository.save(source);
    var attempt = 0;
    final scannedSourceIds = <String>[];
    final clients = <_FakeCloudClient>[];
    final controller = CloudLibraryController(
      repository: sourceRepository,
      credentialStore: MemoryCloudCredentialStore(),
      mediaIndexer: CloudMediaIndexer(
        repository: CloudMediaIndexRepository(
          storage: MemoryCloudMediaIndexStorage(),
        ),
      ),
      clientFactory: (source, __, ___) {
        scannedSourceIds.add(source.id);
        attempt++;
        final client = _FakeCloudClient(
          attempt == 1
              ? const <String, List<CloudFileEntry>>{}
              : <String, List<CloudFileEntry>>{
                  '/动漫': <CloudFileEntry>[
                    _file('video', '/动漫/Good.mkv', size: _videoSize),
                  ],
                },
          failedPaths: attempt == 1 ? <String>{'/动漫'} : const <String>{},
        );
        clients.add(client);
        return client;
      },
    );

    final first = await controller.scanSource(source.id);
    expect(first.failedPaths, <String>['/动漫']);
    expect(controller.scanFailedPaths, <String>['/动漫']);

    final retried = await controller.retryFailedScan();
    expect(retried.failures, 0);
    expect(scannedSourceIds, <String>[source.id, source.id]);
    expect(clients.every((client) => client.authenticateCalls == 0), isTrue);
    expect(controller.scanningSourceId, isNull);
    controller.dispose();
  });

  test('CloudLibraryController 持久化扫描状态和媒体统计', () async {
    final sourceRepository = CloudSourceRepository(
      storage: MemoryCloudSourceStorage(),
      credentialStore: MemoryCloudCredentialStore(),
    );
    await sourceRepository.save(source);
    final indexRepository = CloudMediaIndexRepository(
      storage: MemoryCloudMediaIndexStorage(),
    );
    final controller = CloudLibraryController(
      repository: sourceRepository,
      credentialStore: MemoryCloudCredentialStore(),
      mediaIndexRepository: indexRepository,
      mediaIndexer: CloudMediaIndexer(repository: indexRepository),
      clientFactory: (_, __, ___) => _FakeCloudClient({
        '/动漫': [
          _file('video-1', '/动漫/Show S01E01.mkv', size: 100 * 1024 * 1024),
          _file('video-2', '/动漫/Show S01E02.mkv', size: 100 * 1024 * 1024),
          _file('subtitle', '/动漫/Show S01E01.srt', size: 10),
        ],
      }),
    );

    await controller.scanSource(source.id);

    final updated = await sourceRepository.getById(source.id);
    expect(updated?.scanStatus, CloudScanStatus.completed);
    expect(updated?.indexedVideoCount, 2);
    expect(updated?.matchedSubtitleCount, 1);
    expect(updated?.lastScanFailureCount, 0);
    expect(updated?.lastScannedAt, isNotNull);
    controller.dispose();
  });

  test('CloudLibraryController 浏览目录时只返回文件夹并关闭客户端', () async {
    final sourceRepository = CloudSourceRepository(
      storage: MemoryCloudSourceStorage(),
      credentialStore: MemoryCloudCredentialStore(),
    );
    await sourceRepository.save(source);
    final client = _FakeCloudClient(<String, List<CloudFileEntry>>{
      '/': <CloudFileEntry>[
        _file('video', '/Show.mkv', size: _videoSize),
        _dir('anime', '/动漫'),
        _dir('movies', '/电影'),
      ],
    });
    final controller = CloudLibraryController(
      repository: sourceRepository,
      credentialStore: MemoryCloudCredentialStore(),
      clientFactory: (_, __, ___) => client,
    );

    final directories = await controller.browseDirectories(source, '/');

    expect(
        directories.map((entry) => entry.remotePath), <String>['/动漫', '/电影']);
    expect(client.listedPaths, <String>['/']);
    expect(client.closeCalls, 1);
    controller.dispose();
  });

  test('CloudLibraryController 释放时取消扫描且不再改写状态', () async {
    final sourceRepository = CloudSourceRepository(
      storage: MemoryCloudSourceStorage(),
      credentialStore: MemoryCloudCredentialStore(),
    );
    await sourceRepository.save(source);
    final started = Completer<void>();
    final release = Completer<void>();
    final controller = CloudLibraryController(
      repository: sourceRepository,
      credentialStore: MemoryCloudCredentialStore(),
      mediaIndexer: CloudMediaIndexer(
          repository: CloudMediaIndexRepository(
        storage: MemoryCloudMediaIndexStorage(),
      )),
      clientFactory: (_, __, ___) => _FakeCloudClient(
        const <String, List<CloudFileEntry>>{},
        listStarted: started,
        releaseList: release,
      ),
    );
    final operation = controller.scanSource(source.id);
    await started.future;
    controller.dispose();
    release.complete();

    expect((await operation).cancelled, isTrue);
    expect(controller.scanningSourceId, source.id);
    expect(controller.lastScanResult, isNull);
    expect((await sourceRepository.getById(source.id))?.scanStatus,
        CloudScanStatus.never);
  });

  test('CloudLibraryController 关闭客户端失败仍清理活动扫描', () async {
    final sourceRepository = CloudSourceRepository(
      storage: MemoryCloudSourceStorage(),
      credentialStore: MemoryCloudCredentialStore(),
    );
    await sourceRepository.save(source);
    var attempts = 0;
    final controller = CloudLibraryController(
      repository: sourceRepository,
      credentialStore: MemoryCloudCredentialStore(),
      mediaIndexer: CloudMediaIndexer(
          repository: CloudMediaIndexRepository(
        storage: MemoryCloudMediaIndexStorage(),
      )),
      clientFactory: (_, __, ___) => _FakeCloudClient(
        const <String, List<CloudFileEntry>>{'/动漫': <CloudFileEntry>[]},
        closeThrows: attempts++ == 0,
      ),
    );

    await expectLater(controller.scanSource(source.id), throwsStateError);
    await expectLater(controller.scanSource(source.id), completes);
    controller.dispose();
  });

  test('CloudLibraryController 来源加载期间释放不会创建客户端', () async {
    final repository = _BlockingGetSourceRepository(source);
    var clientsCreated = 0;
    final controller = CloudLibraryController(
      repository: repository,
      credentialStore: MemoryCloudCredentialStore(),
      mediaIndexer: CloudMediaIndexer(
          repository: CloudMediaIndexRepository(
        storage: MemoryCloudMediaIndexStorage(),
      )),
      clientFactory: (_, __, ___) {
        clientsCreated++;
        return _FakeCloudClient(const <String, List<CloudFileEntry>>{});
      },
    );
    final operation = controller.scanSource(source.id);
    await repository.started.future;
    controller.dispose();
    repository.release.complete();

    expect((await operation).cancelled, isTrue);
    expect(clientsCreated, 0);
  });

  test('CloudLibraryController 分别管理来源，停止第二个扫描不影响第一个', () async {
    final repository = CloudSourceRepository(
      storage: MemoryCloudSourceStorage(),
      credentialStore: MemoryCloudCredentialStore(),
    );
    await repository.save(source);
    await repository.save(const CloudSource(
      id: 'source-2',
      type: CloudSourceType.openList,
      name: '来源二',
      baseUrl: 'https://two.example.com',
      rootPaths: <String>['/'],
    ));
    final started = Completer<void>();
    final release = Completer<void>();
    final controller = CloudLibraryController(
      repository: repository,
      credentialStore: MemoryCloudCredentialStore(),
      mediaIndexer: CloudMediaIndexer(
          repository: CloudMediaIndexRepository(
        storage: MemoryCloudMediaIndexStorage(),
      )),
      clientFactory: (_, __, ___) => _FakeCloudClient(
        const <String, List<CloudFileEntry>>{},
        listStarted: started,
        releaseList: release,
      ),
    );
    final running = controller.scanSource(source.id);
    await started.future;

    final peer = controller.scanSource('source-2');
    expect(controller.isScanningSource('source-2'), isTrue);
    expect(controller.isScanningSource(source.id), isTrue);
    await expectLater(controller.scanSource(source.id),
        throwsA(isA<CloudScanInProgressException>()));
    controller.cancelScan('source-2');
    release.complete();
    expect((await peer).cancelled, isTrue);
    expect((await running).cancelled, isFalse);
    expect(controller.scanningSourceId, isNull);
    controller.dispose();
  });

  test('删除来源等待目标扫描退出且不会残留索引', () async {
    final sourceRepository = CloudSourceRepository(
      storage: MemoryCloudSourceStorage(),
      credentialStore: MemoryCloudCredentialStore(),
    );
    await sourceRepository.save(source);
    final indexRepository = CloudMediaIndexRepository(
      storage: MemoryCloudMediaIndexStorage(),
    );
    final started = Completer<void>();
    final release = Completer<void>();
    final controller = CloudLibraryController(
      repository: sourceRepository,
      credentialStore: MemoryCloudCredentialStore(),
      mediaIndexRepository: indexRepository,
      mediaIndexer: CloudMediaIndexer(repository: indexRepository),
      posterCacheCleaner: (_) async {},
      subtitleCacheCleaner: (_) async {},
      clientFactory: (_, __, ___) => _FakeCloudClient(
        <String, List<CloudFileEntry>>{
          '/动漫': <CloudFileEntry>[
            _file('episode', '/动漫/Show S01E01.mkv', size: _videoSize),
          ],
        },
        listStarted: started,
        releaseList: release,
      ),
    );
    final scan = controller.scanSource(source.id);
    await started.future;
    var deletionCompleted = false;
    final deletion = controller.delete(source.id).whenComplete(() {
      deletionCompleted = true;
    });

    await Future<void>.delayed(Duration.zero);
    expect(deletionCompleted, isFalse);
    release.complete();
    expect((await scan).cancelled, isTrue);
    await deletion;

    expect(await sourceRepository.getById(source.id), isNull);
    expect(await indexRepository.getBySource(source.id), isEmpty);
    controller.dispose();
  });
}

const int _videoSize = 900 * 1024 * 1024;

CloudFileEntry _dir(String id, String path) => CloudFileEntry(
      id: id,
      remotePath: path,
      name: path.split('/').last,
      size: 0,
      modifiedAt: DateTime.utc(2026, 7, 15),
      isDirectory: true,
    );

CloudFileEntry _file(String id, String path, {required int size}) =>
    CloudFileEntry(
      id: id,
      remotePath: path,
      name: path.split('/').last,
      size: size,
      modifiedAt: DateTime.utc(2026, 7, 15),
      isDirectory: false,
    );

class _FakeCloudClient implements CloudDriveClient {
  _FakeCloudClient(
    this.directories, {
    this.failedPaths = const <String>{},
    this.listStarted,
    this.releaseList,
    this.closeThrows = false,
    this.errorType,
  });

  final Map<String, List<CloudFileEntry>> directories;
  final Set<String> failedPaths;
  final Completer<void>? listStarted;
  final Completer<void>? releaseList;
  final bool closeThrows;
  final CloudDriveErrorType? errorType;
  int concurrentLists = 0;
  int maxConcurrentLists = 0;
  int authenticateCalls = 0;
  int closeCalls = 0;
  final List<String> listedPaths = <String>[];

  @override
  Future<List<CloudFileEntry>> listDirectory(CloudRemoteRef directory) async {
    final remotePath = directory.path;
    listedPaths.add(remotePath);
    concurrentLists++;
    if (concurrentLists > maxConcurrentLists) {
      maxConcurrentLists = concurrentLists;
    }
    try {
      if (listStarted?.isCompleted == false) listStarted!.complete();
      await releaseList?.future;
      if (failedPaths.contains(remotePath)) {
        if (errorType != null) throw CloudDriveException(errorType!);
        throw StateError('目录失败');
      }
      return directories[remotePath] ?? <CloudFileEntry>[];
    } finally {
      concurrentLists--;
    }
  }

  @override
  Future<CloudPlaybackResource> resolvePlayback(CloudRemoteRef file) async =>
      CloudPlaybackResource(
          uri: Uri.parse('https://download.example.com$fileSafePath'));

  String get fileSafePath => '/subtitle';

  @override
  Future<void> authenticate(
      CloudSource source, CloudCredential credential) async {
    authenticateCalls++;
  }

  @override
  Future<void> close() async {
    closeCalls++;
    if (closeThrows) throw StateError('关闭失败');
  }

  @override
  Future<CloudFileEntry> getFile(CloudRemoteRef file) async =>
      throw UnimplementedError();
}

class _SubtitleProxyClient extends _FakeCloudClient {
  _SubtitleProxyClient(this.uri) : super({});
  final Uri uri;

  @override
  Future<CloudPlaybackResource> resolvePlayback(CloudRemoteRef file) async =>
      CloudPlaybackResource(
          uri: uri,
          transport: CloudPlaybackTransport.rangeRelay,
          headers: const {'Authorization': 'omit'},
          networkRoute: PlaybackNetworkRoute.direct);
}

class _BlockingGetSourceRepository extends CloudSourceRepository {
  _BlockingGetSourceRepository(this.source)
      : super(
          storage: MemoryCloudSourceStorage(),
          credentialStore: MemoryCloudCredentialStore(),
        );

  final CloudSource source;
  final Completer<void> started = Completer<void>();
  final Completer<void> release = Completer<void>();

  @override
  Future<CloudSource?> getById(String sourceId) async {
    started.complete();
    await release.future;
    return source;
  }
}

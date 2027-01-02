import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/modules/cloud/cloud_file_entry.dart';
import 'package:kanyingyin/modules/cloud/cloud_media_index_item.dart';
import 'package:kanyingyin/modules/cloud/cloud_media_tree.dart';
import 'package:kanyingyin/modules/cloud/cloud_resource_tmdb_record.dart';
import 'package:kanyingyin/modules/cloud/cloud_work_tmdb_record.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/modules/local/tmdb_image_metadata.dart';
import 'package:kanyingyin/modules/media/media_name_analysis.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resource_collection.dart';
import 'package:kanyingyin/repositories/cloud_media_index_repository.dart';
import 'package:kanyingyin/repositories/cloud_resource_tmdb_repository.dart';
import 'package:kanyingyin/repositories/cloud_work_tmdb_repository.dart';
import 'package:kanyingyin/services/cloud/cloud_work_selection.dart';
import 'package:kanyingyin/services/cloud/cloud_work_tmdb_coordinator.dart';
import 'package:kanyingyin/services/cloud/cloud_work_tmdb_service.dart';
import 'package:kanyingyin/services/tmdb/tmdb_client.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_subject.dart';

void main() {
  test('新目录树改了分组时保留已匹配文件的旧作品归属，未匹配文件仍按新规则分组', () {
    final work = _work('new-key');
    final episode = work.seasons.first.episodes.single.entry;
    final old = CloudMediaIndexItem(
      sourceId: work.sourceId,
      remoteId: episode.id,
      remotePath: episode.remotePath,
      name: episode.name,
      size: episode.size,
      modifiedAt: episode.modifiedAt,
      seriesName: '原作品',
      seasonNumber: 3,
      episodeNumber: 4,
      mediaType: CloudMediaType.episode,
      workKey: 'quark-a|work|old-key',
      tmdbId: 37,
    );
    final tree = CloudWorkSelection.applyToTree(_tree([work]), [old], 0);
    expect(tree.works, hasLength(2));
    final preserved = tree.works.singleWhere((w) => w.workKey == old.workKey);
    expect(preserved.seasons.single.seasonNumber, 3);
    expect(preserved.seasons.single.episodes.single.entry.id, episode.id);
    final rest = tree.works.singleWhere((w) => w.workKey == work.workKey);
    expect(rest.seasons.single.seasonNumber, 2);
  });

  test('恢复作品只补新文件，保留旧集资料并支持主动换图', () async {
    final fixture = _Fixture();
    final work = _work('preserved');
    final record =
        _workRecord(work, origin: TmdbMatchOrigin.automatic, ruleVersion: 0);
    await fixture.repository.upsert(record);
    final old = _indexItem(work).copyWith(
      tmdbId: 42,
      tmdbTitle: '已保存片名',
      tmdbOverview: '已保存简介',
      tmdbBackdropUrl: '/old.jpg',
      tmdbPosterUrl: '/my-poster.jpg',
      posterCachePath: 'my-poster.jpg',
      tmdbGenres: ['剧情'],
      displayName: '原虚拟名.mkv',
    );
    final added = _indexItem(_work('added')).copyWith(workKey: work.workKey);
    await fixture.indexRepository
        .replaceSource(work.sourceId, [old, added], {}, {}, ['/影视']);
    await fixture.coordinator.loadAndSchedule(_tree([work]));
    final saved = await fixture.indexRepository.getBySource(work.sourceId);
    expect(saved.first.tmdbBackdropUrl, '/old.jpg');
    expect(saved.first.tmdbTitle, old.tmdbTitle);
    expect(saved.first.tmdbOverview, old.tmdbOverview);
    expect(saved.first.displayName, old.displayName);
    expect(saved.last.tmdbTitle, work.displayTitle);
    expect((await fixture.coordinator.scrape(work)).skipped, isTrue);
    expect(fixture.client.searchCalls, 0);

    await fixture.coordinator.saveImageOverride(work,
        kind: TmdbImageKind.backdrop, filePath: '/new.jpg');
    final edited =
        (await fixture.indexRepository.getBySource(work.sourceId)).first;
    expect(edited.tmdbBackdropUrl, '/new.jpg');
    expect(edited.tmdbPosterUrl, old.tmdbPosterUrl);
    expect(edited.posterCachePath, old.posterCachePath);
    expect(edited.tmdbTitle, old.tmdbTitle);
    expect(edited.tmdbOverview, old.tmdbOverview);
    expect(edited.tmdbGenres, old.tmdbGenres);
    expect(edited.displayName, old.displayName);
  });

  test('只有索引匹配、人工名称或冲突标记的作品也不重新入队', () async {
    final fixture = _Fixture();
    final indexed = _work('indexed');
    final named = _work('named');
    final conflict = _work('conflict');
    await fixture.indexRepository.replaceSource(
      indexed.sourceId,
      [_indexItem(indexed).copyWith(tmdbId: 123)],
      {},
      {},
      ['/影视'],
    );
    final now = DateTime.utc(2026);
    await fixture.repository.upsertAll([
      CloudWorkTmdbRecord.uncheckedFromWork(named, checkedAt: now)
          .copyWithScrapeTitle('人工名称'),
      CloudWorkTmdbRecord.conflict(
        sourceId: conflict.sourceId,
        workKey: conflict.workKey,
        workRootId: conflict.root.id,
        workRootPath: conflict.root.remotePath,
        remoteName: conflict.remoteName,
        checkedAt: now,
      ),
    ]);
    await fixture.coordinator
        .loadAndSchedule(_tree([indexed, named, conflict]));
    expect(fixture.coordinator.totalCount, 0);
    expect(fixture.client.searchCalls, 0);
    expect(await fixture.repository.get(indexed.workKey), isNull);
    expect((await fixture.repository.get(named.workKey))?.scrapeTitleOverride,
        '人工名称');
    expect((await fixture.repository.get(conflict.workKey))?.status,
        CloudWorkTmdbStatus.conflict);
  });

  test('同一目录的两部连号剧只继承各自标题匹配的人工结果', () async {
    final fixture = _Fixture(apiKey: '');
    final old = _work('old', rootPath: '/动漫', displayTitle: '火影忍者');
    final original =
        _work('numbered-original', rootPath: '/动漫', displayTitle: '火影忍者');
    final sequel =
        _work('numbered-sequel', rootPath: '/动漫', displayTitle: '火影忍者疾风传');
    await fixture.repository.upsert(
        _workRecord(old, origin: TmdbMatchOrigin.manual, ruleVersion: 1));
    await fixture.coordinator.loadAndSchedule(_tree([original, sequel]));
    expect((await fixture.repository.get(original.workKey))?.tmdbMatchOrigin,
        TmdbMatchOrigin.manual);
    expect(await fixture.repository.get(sequel.workKey), isNull);
    await fixture.coordinator.loadAndSchedule(_tree([original, sequel]));
    expect(await fixture.repository.get(sequel.workKey), isNull);
  });

  test('恢复 84 部作品按来源只读写一次，再次恢复不重复保存', () async {
    final storage = _CountingStorage();
    final index = CloudMediaIndexRepository(storage: storage);
    final fixture = _Fixture(indexRepository: index, apiKey: '');
    final works = List.generate(84, (i) => _work('work-$i'));
    await index.replaceSource('quark-a', works.map(_indexItem).toList(),
        const {}, const {}, const ['/影视']);
    await fixture.repository.upsertAll(works.map((work) => _workRecord(work,
        origin: TmdbMatchOrigin.manual, ruleVersion: currentTmdbRuleVersion)));
    storage.reads = storage.writes = 0;
    await fixture.coordinator.loadAndSchedule(_tree(works));
    expect((storage.reads, storage.writes), (1, 1));
    await fixture.coordinator.loadAndSchedule(_tree(works));
    expect((storage.reads, storage.writes), (2, 1));
    final items = await index.getBySource('quark-a');
    expect(items, hasLength(84));
    expect(items.every((item) => item.tmdbId == 42), isTrue);
    expect(fixture.client.searchCalls, 0);
  });

  test('重新识别时服务异常保留旧匹配资料', () async {
    final fixture = _Fixture(searchThrows: true);
    final work = _work('previous');
    final previous =
        _workRecord(work, origin: TmdbMatchOrigin.automatic, ruleVersion: 0);
    await fixture.repository.upsert(previous);
    await fixture.coordinator.loadAndSchedule(_tree([work]));
    expect((await fixture.repository.get(work.workKey))?.toJson(),
        previous.toJson());
  });

  test('自动请求失败不覆盖等待期间保存的人工匹配', () async {
    final fixture = _Fixture();
    final work = _work('concurrent');
    fixture.client.beforeSearch = () async {
      await fixture.repository.upsert(_workRecord(work,
          origin: TmdbMatchOrigin.manual, ruleVersion: currentTmdbRuleVersion));
      throw StateError('模拟等待后服务失败');
    };
    await fixture.coordinator.loadAndSchedule(_tree([work]));
    final saved = await fixture.repository.get(work.workKey);
    expect(saved?.status, CloudWorkTmdbStatus.matched);
    expect(saved?.tmdbMatchOrigin, TmdbMatchOrigin.manual);
  });

  test('第三部作品在等待空闲名额时已手动匹配，跳过旧任务并完成进度', () async {
    final fixture = _Fixture();
    final works = [_work('first'), _work('second'), _work('last')];
    final manual = _workRecord(works.last,
        origin: TmdbMatchOrigin.manual, ruleVersion: currentTmdbRuleVersion);
    Future<CloudWorkTmdbSelectionOutcome>? selection;
    fixture.client.beforeSearch = () async {
      await (selection ??=
          fixture.coordinator.selectCandidate(works.last, manual.metadata!));
    };
    await fixture.coordinator.loadAndSchedule(_tree(works));
    final saved = await fixture.repository.get(works.last.workKey);
    expect(saved?.tmdbMatchOrigin, TmdbMatchOrigin.manual);
    expect(fixture.coordinator.completedCount, 3);
  });

  test('同作品旧文件记录一致时迁移一次且不重复请求 TMDB', () async {
    final legacyRepository = CloudResourceTmdbRepository(
      storage: MemoryCloudResourceTmdbStorage(),
    );
    await legacyRepository.upsertAll(<CloudResourceTmdbRecord>[
      _legacyEpisode('s1e1', seasonNumber: 1, tmdbId: 42),
      _legacyEpisode('s2e1', seasonNumber: 2, tmdbId: 42),
    ]);
    final fixture = _Fixture(legacyRepository: legacyRepository);
    final tree = _tree(<CloudWorkIdentity>[_work('work-id')]);

    await fixture.coordinator.loadAndSchedule(tree);

    final records = await fixture.repository.getBySource('quark-a');
    expect(records, hasLength(1));
    expect(records.single.metadata?.id, 42);
    expect(records.single.scrapeTitleOverride, '手动刮削名');
    expect(fixture.client.searchCalls, 0);
    expect(fixture.client.detailCalls, 0);
  });

  test('错误电影键上的手动电视剧记录迁移到重新识别的季度作品', () async {
    final fixture = _Fixture(apiKey: '');
    final work = _work('reclassified', displayTitle: 'Isekai Nonbiri Nouka 2');
    await fixture.repository.upsert(
      CloudWorkTmdbRecord.matched(
        sourceId: work.sourceId,
        workKey: 'quark-a|movie|old-episode-07',
        workRootId: work.root.id,
        workRootPath: work.root.remotePath,
        remoteName: '[LoliHouse] Isekai Nonbiri Nouka 2 - 07 [1080p SRTx2].mkv',
        metadata: TmdbMetadata(
          id: 157004,
          mediaType: TmdbMediaType.tv,
          title: '异世界悠闲农家',
          language: 'zh-CN',
          matchedAt: DateTime.utc(2026, 8, 5),
          matchConfidence: 1,
          seasons: <TmdbSeasonMetadata>[
            TmdbSeasonMetadata(
              id: 2,
              seasonNumber: 2,
              name: '第 2 季',
              episodeCount: 12,
              posterUrl: '/season-2.jpg',
            ),
          ],
        ),
        checkedAt: DateTime.utc(2026, 8, 5),
        posterCachePath: 'work-poster.jpg',
        tmdbMatchOrigin: TmdbMatchOrigin.manual,
        tmdbRuleVersion: currentTmdbRuleVersion,
      ),
    );

    await fixture.coordinator.loadAndSchedule(_tree(<CloudWorkIdentity>[work]));

    final rebound = fixture.coordinator.recordsByWorkKey[work.workKey];
    expect(rebound, isNotNull);
    expect(rebound!.metadata?.id, 157004);
    expect(rebound.tmdbMatchOrigin, TmdbMatchOrigin.manual);
    expect(rebound.seasons.single.posterUrl, '/season-2.jpg');
    expect(rebound.posterCachePath, 'work-poster.jpg');
  });

  test('当前作品存在旧未匹配记录时仍从英文文件名错误电影键恢复手动刮削', () async {
    final fixture = _Fixture(apiKey: '');
    final work = _work('farm-s01', displayTitle: 'Isekai Nonbiri Nouka');
    await fixture.repository.upsert(
      CloudWorkTmdbRecord.unmatched(
        sourceId: work.sourceId,
        workKey: work.workKey,
        workRootId: 'stale-root',
        workRootPath: '/影视/[VCB-Studio] 异世界悠闲农家 10-bit 1080p HEVC BDRip [Fin]',
        remoteName: '[VCB-Studio] 异世界悠闲农家 10-bit 1080p HEVC BDRip [Fin]',
        checkedAt: DateTime.utc(2026, 8, 4),
        tmdbRuleVersion: currentTmdbRuleVersion,
      ),
    );
    await fixture.repository.upsert(
      CloudWorkTmdbRecord.matched(
        sourceId: work.sourceId,
        workKey: 'quark-a|movie|old-farm-s01e01',
        workRootId: 'old-farm-s01e01',
        workRootPath:
            '${work.root.remotePath}/[VCB-Studio] Isekai Nonbiri Nouka '
            '[01][Ma10p_1080p][x265_flac].mkv',
        remoteName: '[VCB-Studio] Isekai Nonbiri Nouka '
            '[01][Ma10p_1080p][x265_flac].mkv',
        metadata: TmdbMetadata(
          id: 196285,
          mediaType: TmdbMediaType.tv,
          title: '异世界悠闲农家',
          originalTitle: '異世界のんびり農家',
          language: 'zh-CN',
          matchedAt: DateTime.utc(2026, 8, 4),
          matchConfidence: 1,
          seasons: const <TmdbSeasonMetadata>[
            TmdbSeasonMetadata(
              id: 1,
              seasonNumber: 1,
              name: '第 1 季',
              episodeCount: 12,
              posterUrl: '/season-1.jpg',
              posterCachePath: 'season-1.jpg',
            ),
          ],
        ),
        checkedAt: DateTime.utc(2026, 8, 5),
        posterCachePath: 'work-poster.jpg',
        tmdbMatchOrigin: TmdbMatchOrigin.manual,
        tmdbRuleVersion: currentTmdbRuleVersion,
      ),
    );

    await fixture.coordinator.loadAndSchedule(_tree(<CloudWorkIdentity>[work]));

    final rebound = fixture.coordinator.recordsByWorkKey[work.workKey];
    expect(rebound, isNotNull);
    expect(rebound!.status, CloudWorkTmdbStatus.matched);
    expect(rebound.metadata?.id, 196285);
    expect(rebound.tmdbMatchOrigin, TmdbMatchOrigin.manual);
    expect(rebound.workRootPath, work.root.remotePath);
    expect(rebound.seasons.single.posterCachePath, 'season-1.jpg');
  });

  test('作品目录改名后按旧未匹配根路径恢复同路径手动刮削', () async {
    final fixture = _Fixture(apiKey: '');
    final work =
        _work('renamed-farm-s01', displayTitle: 'Isekai Nonbiri Nouka');
    const staleRootPath =
        '/影视/[VCB-Studio] 异世界悠闲农家 10-bit 1080p HEVC BDRip [Fin]';
    await fixture.repository.upsert(
      CloudWorkTmdbRecord.unmatched(
        sourceId: work.sourceId,
        workKey: work.workKey,
        workRootId: 'stale-root',
        workRootPath: staleRootPath,
        remoteName: '[VCB-Studio] 异世界悠闲农家 10-bit 1080p HEVC BDRip [Fin]',
        checkedAt: DateTime.utc(2026, 8, 4),
        tmdbRuleVersion: currentTmdbRuleVersion,
      ),
    );
    await fixture.repository.upsert(
      CloudWorkTmdbRecord.matched(
        sourceId: work.sourceId,
        workKey: 'quark-a|movie|old-renamed-farm-s01',
        workRootId: 'old-renamed-farm-s01',
        workRootPath: staleRootPath,
        remoteName: '[VCB-Studio] 异世界悠闲农家 10-bit 1080p HEVC BDRip [Fin]',
        metadata: TmdbMetadata(
          id: 196285,
          mediaType: TmdbMediaType.tv,
          title: '异世界悠闲农家',
          originalTitle: '異世界のんびり農家',
          language: 'zh-CN',
          matchedAt: DateTime.utc(2026, 8, 4),
          matchConfidence: 1,
          seasons: const <TmdbSeasonMetadata>[
            TmdbSeasonMetadata(
              id: 1,
              seasonNumber: 1,
              name: '第 1 季',
              episodeCount: 12,
              posterUrl: '/season-1.jpg',
              posterCachePath: 'season-1.jpg',
            ),
          ],
        ),
        checkedAt: DateTime.utc(2026, 8, 5),
        posterCachePath: 'work-poster.jpg',
        tmdbMatchOrigin: TmdbMatchOrigin.manual,
        tmdbRuleVersion: currentTmdbRuleVersion,
      ),
    );

    await fixture.coordinator.loadAndSchedule(_tree(<CloudWorkIdentity>[work]));

    final rebound = fixture.coordinator.recordsByWorkKey[work.workKey];
    expect(rebound, isNotNull);
    expect(rebound!.status, CloudWorkTmdbStatus.matched);
    expect(rebound.metadata?.id, 196285);
    expect(rebound.tmdbMatchOrigin, TmdbMatchOrigin.manual);
    expect(rebound.workRootPath, work.root.remotePath);
    expect(rebound.seasons.single.posterCachePath, 'season-1.jpg');
  });

  test('同作品旧记录 TMDB 冲突时不自动选择', () async {
    final legacyRepository = CloudResourceTmdbRepository(
      storage: MemoryCloudResourceTmdbStorage(),
    );
    await legacyRepository.upsertAll(<CloudResourceTmdbRecord>[
      _legacyEpisode('s1e1', seasonNumber: 1, tmdbId: 42),
      _legacyEpisode('s2e1', seasonNumber: 2, tmdbId: 99),
    ]);
    final fixture = _Fixture(legacyRepository: legacyRepository);

    await fixture.coordinator.loadAndSchedule(
      _tree(<CloudWorkIdentity>[_work('work-id')]),
    );

    expect(
      (await fixture.repository.getBySource('quark-a')).single.status,
      CloudWorkTmdbStatus.conflict,
    );
    expect(fixture.client.searchCalls, 0);
    expect(fixture.coordinator.totalCount, 0);
  });

  test('重复作品键只调度一次并保存匹配结果', () async {
    final fixture = _Fixture();
    final work = _work('work-id');

    await fixture.coordinator.loadAndSchedule(
      _tree(<CloudWorkIdentity>[work, work]),
    );

    expect(fixture.coordinator.totalCount, 1);
    expect(fixture.coordinator.completedCount, 1);
    expect(fixture.client.searchCalls, 1);
    expect(fixture.client.detailCalls, 1);
    expect(
      fixture.coordinator.recordsByWorkKey[work.workKey]?.status,
      CloudWorkTmdbStatus.matched,
    );
  });

  test('新旧规则的已有自动匹配均不重复请求或改写', () async {
    final oldFixture = _Fixture();
    final oldWork = _work('old-version');
    await oldFixture.repository.upsert(
      _workRecord(
        oldWork,
        origin: TmdbMatchOrigin.automatic,
        ruleVersion: 0,
      ),
    );

    await oldFixture.coordinator.loadAndSchedule(
      _tree(<CloudWorkIdentity>[oldWork]),
    );

    expect(oldFixture.client.searchCalls, 0);
    expect(
      (await oldFixture.repository.get(oldWork.workKey))?.tmdbRuleVersion,
      0,
    );

    final currentFixture = _Fixture();
    final currentWork = _work('current-version');
    await currentFixture.repository.upsert(
      _workRecord(
        currentWork,
        origin: TmdbMatchOrigin.automatic,
        ruleVersion: currentTmdbRuleVersion,
      ),
    );

    await currentFixture.coordinator.loadAndSchedule(
      _tree(<CloudWorkIdentity>[currentWork]),
    );

    expect(currentFixture.client.searchCalls, 0);
  });

  test('旧规则未匹配立即重试而当前规则继续遵守七天间隔', () async {
    final oldFixture = _Fixture();
    final oldWork = _work('old-unmatched');
    await oldFixture.repository.upsert(
      CloudWorkTmdbRecord.unmatched(
        sourceId: oldWork.sourceId,
        workKey: oldWork.workKey,
        workRootId: oldWork.root.id,
        workRootPath: oldWork.root.remotePath,
        remoteName: oldWork.remoteName,
        checkedAt: DateTime.utc(2026, 7, 26),
        tmdbRuleVersion: currentTmdbRuleVersion - 1,
      ),
    );

    await oldFixture.coordinator.loadAndSchedule(
      _tree(<CloudWorkIdentity>[oldWork]),
    );

    expect(oldFixture.client.searchCalls, 1);

    final currentFixture = _Fixture();
    final currentWork = _work('current-unmatched');
    await currentFixture.repository.upsert(
      CloudWorkTmdbRecord.unmatched(
        sourceId: currentWork.sourceId,
        workKey: currentWork.workKey,
        workRootId: currentWork.root.id,
        workRootPath: currentWork.root.remotePath,
        remoteName: currentWork.remoteName,
        checkedAt: DateTime.utc(2026, 7, 26),
        tmdbRuleVersion: currentTmdbRuleVersion,
      ),
    );

    await currentFixture.coordinator.loadAndSchedule(
      _tree(<CloudWorkIdentity>[currentWork]),
    );

    expect(currentFixture.client.searchCalls, 0);
  });

  test('旧手动作品不参与自动规则迁移', () async {
    final fixture = _Fixture();
    final work = _work('manual-version');
    await fixture.repository.upsert(
      _workRecord(work, origin: TmdbMatchOrigin.manual, ruleVersion: 0),
    );

    await fixture.coordinator.loadAndSchedule(
      _tree(<CloudWorkIdentity>[work]),
    );

    expect(fixture.client.searchCalls, 0);
  });

  test('修改刮削名称只同步目标作品根', () async {
    final indexRepository = CloudMediaIndexRepository(
      storage: MemoryCloudMediaIndexStorage(),
    );
    final first = _work('first', displayTitle: '同名作品');
    final second = _work('second', displayTitle: '同名作品');
    await indexRepository.replaceSource(
      'quark-a',
      <CloudMediaIndexItem>[
        _indexItem(first),
        _indexItem(second),
      ],
      const <String, String>{},
      const <String, List<CloudFileEntry>>{},
      const <String>['/影视'],
    );
    final fixture = _Fixture(
      apiKey: '',
      indexRepository: indexRepository,
    );
    await fixture.coordinator.loadAndSchedule(
      _tree(<CloudWorkIdentity>[first, second]),
    );
    final loadedRevision = fixture.coordinator.recordsRevision;

    await fixture.coordinator.saveScrapeTitle(first, '修正标题');

    final indexed = await indexRepository.getBySource('quark-a');
    expect(
      indexed.singleWhere((item) => item.workKey == first.workKey).seriesName,
      '修正标题',
    );
    expect(
      fixture.coordinator.recordsRevision,
      greaterThan(loadedRevision),
    );
    expect(
      indexed.singleWhere((item) => item.workKey == second.workKey).seriesName,
      '同名作品',
    );
    expect(
      fixture.coordinator.recordsByWorkKey[first.workKey]?.scrapeTitleOverride,
      '修正标题',
    );
  });

  test('替换作品级网盘海报时失效旧的总海报和季度缓存', () async {
    final fixture = _Fixture(apiKey: '');
    final work = _work('image-override');
    await fixture.repository.upsert(
      CloudWorkTmdbRecord.matched(
        sourceId: work.sourceId,
        workKey: work.workKey,
        workRootId: work.root.id,
        workRootPath: work.root.remotePath,
        remoteName: work.remoteName,
        metadata: TmdbMetadata(
          id: 42,
          mediaType: TmdbMediaType.tv,
          title: work.displayTitle,
          language: 'zh-CN',
          matchedAt: DateTime.utc(2026, 7, 20),
          matchConfidence: 1,
          seasons: <TmdbSeasonMetadata>[
            TmdbSeasonMetadata(
              id: 1,
              seasonNumber: 1,
              name: '第一季',
              episodeCount: 1,
              posterUrl: '/season-old.jpg',
              posterCachePath: 'season-cache.jpg',
            ),
          ],
        ),
        checkedAt: DateTime.utc(2026, 7, 20),
        posterCachePath: 'poster-cache.jpg',
      ),
    );

    final overall = await fixture.coordinator.saveImageOverride(
      work,
      kind: TmdbImageKind.poster,
      filePath: '/new.jpg',
    );
    expect(overall.posterCachePath, isNull);
    expect(overall.metadata?.imageOverride.poster, '/new.jpg');
    expect(
        overall.metadata?.seasons.single.posterCachePath, 'season-cache.jpg');

    final season = await fixture.coordinator.saveImageOverride(
      work,
      kind: TmdbImageKind.poster,
      seasonNumber: 1,
      filePath: '/season-new.jpg',
    );
    expect(season.posterCachePath, isNull);
    expect(season.metadata?.seasons.single.posterCachePath, isNull);
    expect(season.metadata?.imageOverride.seasonPosters[1], '/season-new.jpg');
  });

  test('无 API Key 时仍生成季度卡且保留真实播放引用', () async {
    final work = _work('offline-work');
    final indexRepository = CloudMediaIndexRepository(
      storage: MemoryCloudMediaIndexStorage(),
    );
    await indexRepository.replaceSource(
      work.sourceId,
      <CloudMediaIndexItem>[_indexItem(work)],
      const <String, String>{},
      const <String, List<CloudFileEntry>>{},
      const <String>['/影视'],
    );
    final fixture = _Fixture(
      apiKey: '',
      indexRepository: indexRepository,
    );

    await fixture.coordinator.loadAndSchedule(
      _tree(<CloudWorkIdentity>[work]),
    );
    final collection = CloudResourceCollectionGrouper().group(
      items: await indexRepository.getBySource(work.sourceId),
      works: <CloudWorkIdentity>[work],
      recordsByWorkKey: fixture.coordinator.recordsByWorkKey,
      query: '',
    );

    expect(fixture.client.searchCalls, 0);
    expect(fixture.coordinator.totalCount, 0);
    expect(collection.groups, hasLength(1));
    expect(collection.groups.single.displayName, '规范剧名 第 1 季');
    expect(collection.groups.single.anchor.id, 'offline-work-episode');
    expect(
      collection.groups.single.anchor.remotePath,
      '/影视/offline-work/第一季/01.mkv',
    );
  });

  test('TMDB 搜索失败只记录作品失败状态且不移除索引视频', () async {
    final work = _work('failed-work');
    final indexRepository = CloudMediaIndexRepository(
      storage: MemoryCloudMediaIndexStorage(),
    );
    await indexRepository.replaceSource(
      work.sourceId,
      <CloudMediaIndexItem>[_indexItem(work)],
      const <String, String>{},
      const <String, List<CloudFileEntry>>{},
      const <String>['/影视'],
    );
    final fixture = _Fixture(
      indexRepository: indexRepository,
      searchThrows: true,
    );

    await fixture.coordinator.loadAndSchedule(
      _tree(<CloudWorkIdentity>[work]),
    );

    expect(fixture.client.searchCalls, 1);
    expect(
      fixture.coordinator.recordsByWorkKey[work.workKey]?.status,
      CloudWorkTmdbStatus.failed,
    );
    expect(await indexRepository.getBySource(work.sourceId), hasLength(1));
  });

  test('规模场景按五十个唯一作品键各调度一次并合并相同 TMDB 请求', () async {
    final fixture = _Fixture();
    final works = <CloudWorkIdentity>[
      for (var index = 0; index < 50; index++) _work('scale-$index'),
    ];

    await fixture.coordinator.loadAndSchedule(_tree(works));

    expect(fixture.coordinator.totalCount, 50);
    expect(fixture.coordinator.completedCount, 50);
    expect(fixture.coordinator.recordsByWorkKey, hasLength(50));
    // 作品调度仍按稳定 workKey 完整执行，但相同 API Key 下的查询和详情
    // 通过共享缓存合并为一次网络请求。
    expect(fixture.client.searchCalls, 1);
    expect(fixture.client.detailCalls, 1);
  });

  test('无 API Key 时已有作品记录仍回写新增索引剧集', () async {
    final fixture = _Fixture(apiKey: '');
    final work = _work('work-id');
    await fixture.repository.upsert(_workRecord(
      work,
      origin: TmdbMatchOrigin.manual,
      ruleVersion: currentTmdbRuleVersion,
    ));
    await fixture.indexRepository.replaceSource(
      work.sourceId,
      <CloudMediaIndexItem>[_indexItem(work)],
      const <String, String>{},
      const <String, List<CloudFileEntry>>{},
      <String>[work.root.id],
    );

    await fixture.coordinator.loadAndSchedule(_tree(<CloudWorkIdentity>[work]));

    final updated =
        (await fixture.indexRepository.getBySource(work.sourceId)).single;
    expect(updated.tmdbId, 42);
    expect(updated.tmdbTitle, work.displayTitle);
    expect(fixture.client.searchCalls, 0);
    expect(fixture.client.detailCalls, 0);
  });

  test('作品键和路径变化但根 ID 唯一时迁移匹配记录', () async {
    final fixture = _Fixture(apiKey: '');
    final work = _work(
      'stable-root-id',
      rootPath: '/影视/新目录',
    );
    await fixture.repository.upsert(
      CloudWorkTmdbRecord.matched(
        sourceId: work.sourceId,
        workKey: 'quark-a|work|old-key',
        workRootId: work.root.id,
        workRootPath: '/影视/旧目录',
        remoteName: '旧目录',
        metadata: TmdbMetadata(
          id: 42,
          mediaType: TmdbMediaType.tv,
          title: '规范剧名',
          language: 'zh-CN',
          matchedAt: DateTime.utc(2026, 8, 27),
          matchConfidence: 1,
        ),
        checkedAt: DateTime.utc(2026, 8, 27),
        tmdbMatchOrigin: TmdbMatchOrigin.manual,
      ),
    );

    await fixture.coordinator.loadAndSchedule(_tree(<CloudWorkIdentity>[work]));

    final migrated = fixture.coordinator.recordsByWorkKey[work.workKey]!;
    expect(migrated.status, CloudWorkTmdbStatus.matched);
    expect(migrated.metadata?.id, 42);
    expect(migrated.workRootId, work.root.id);
    expect(migrated.workRootPath, work.root.remotePath);
    expect(migrated.tmdbMatchOrigin, TmdbMatchOrigin.manual);
  });

  test('相同根候选包含不同 TMDB 身份时生成冲突记录', () async {
    final fixture = _Fixture(apiKey: '');
    final work = _work('stable-root-id', rootPath: '/影视/新目录');
    for (final id in <int>[42, 99]) {
      await fixture.repository.upsert(
        CloudWorkTmdbRecord.matched(
          sourceId: work.sourceId,
          workKey: 'quark-a|work|old-$id',
          workRootId: work.root.id,
          workRootPath: '/影视/旧目录-$id',
          remoteName: '旧目录-$id',
          metadata: TmdbMetadata(
            id: id,
            mediaType: TmdbMediaType.tv,
            title: '规范剧名',
            language: 'zh-CN',
            matchedAt: DateTime.utc(2026, 8, 27),
            matchConfidence: 1,
          ),
          checkedAt: DateTime.utc(2026, 8, 27),
        ),
      );
    }

    await fixture.coordinator.loadAndSchedule(_tree(<CloudWorkIdentity>[work]));

    expect(
      fixture.coordinator.recordsByWorkKey[work.workKey]!.status,
      CloudWorkTmdbStatus.conflict,
    );
    expect(fixture.client.searchCalls, 0);
  });
}

class _CountingStorage extends MemoryCloudMediaIndexStorage {
  int reads = 0;
  int writes = 0;

  @override
  Future<Map<String, Object?>> read() {
    reads++;
    return super.read();
  }

  @override
  Future<void> write(Map<String, Object?> value) {
    writes++;
    return super.write(value);
  }
}

class _Fixture {
  _Fixture({
    this.apiKey = 'key',
    CloudResourceTmdbRepository? legacyRepository,
    CloudMediaIndexRepository? indexRepository,
    bool searchThrows = false,
  })  : repository = CloudWorkTmdbRepository(
          storage: MemoryCloudWorkTmdbStorage(),
        ),
        legacyRepository = legacyRepository ??
            CloudResourceTmdbRepository(
              storage: MemoryCloudResourceTmdbStorage(),
            ),
        indexRepository = indexRepository ??
            CloudMediaIndexRepository(
              storage: MemoryCloudMediaIndexStorage(),
            ),
        client = _FakeTmdbClient(searchThrows: searchThrows) {
    final service = CloudWorkTmdbService(
      repository: repository,
      indexRepository: this.indexRepository,
      client: client,
      now: () => DateTime.utc(2026, 7, 20),
    );
    coordinator = CloudWorkTmdbCoordinator(
      repository: repository,
      legacyRepository: this.legacyRepository,
      indexRepository: this.indexRepository,
      serviceFactory: (_) => service,
      apiKeyProvider: () => apiKey,
      now: () => DateTime.utc(2026, 7, 20),
    );
  }

  final String apiKey;
  final CloudWorkTmdbRepository repository;
  final CloudResourceTmdbRepository legacyRepository;
  final CloudMediaIndexRepository indexRepository;
  final _FakeTmdbClient client;
  late final CloudWorkTmdbCoordinator coordinator;
}

CloudMediaTree _tree(List<CloudWorkIdentity> works) => CloudMediaTree(
      sourceId: 'quark-a',
      works: works,
      ignored: const <CloudFileEntry>[],
      conflicts: const <CloudMediaTreeConflict>[],
    );

CloudWorkIdentity _work(
  String rootId, {
  String displayTitle = '规范剧名',
  String? rootPath,
}) {
  final root = CloudFileEntry(
    id: rootId,
    remotePath: rootPath ?? '/影视/$rootId',
    name: displayTitle,
    size: 0,
    modifiedAt: null,
    isDirectory: true,
  );
  final workKey = 'quark-a|work|$rootId';
  return CloudWorkIdentity(
    sourceId: 'quark-a',
    workKey: workKey,
    root: root,
    remoteName: root.name,
    displayTitle: displayTitle,
    titleCandidates: <String>[displayTitle],
    seasons: <CloudSeasonIdentity>[
      for (var season = 1; season <= 2; season++)
        CloudSeasonIdentity(
          workKey: workKey,
          seasonNumber: season,
          displayName: '$displayTitle 第 $season 季',
          remoteDirectories: const <CloudFileEntry>[],
          episodes: <CloudEpisodeIdentity>[
            CloudEpisodeIdentity(
              entry: CloudFileEntry(
                id: 's${season}e1',
                remotePath: '${root.remotePath}/第$season季/s${season}e1.mkv',
                name: 's${season}e1.mkv',
                size: 200,
                modifiedAt: null,
                isDirectory: false,
              ),
              remoteName: 's${season}e1.mkv',
              displayName: '$displayTitle S0${season}E01.mkv',
              seasonNumber: season,
              episodeNumber: 1,
              releaseTags: const MediaReleaseTags(),
            ),
          ],
        ),
    ],
  );
}

CloudResourceTmdbRecord _legacyEpisode(
  String id, {
  required int seasonNumber,
  required int tmdbId,
}) {
  return CloudResourceTmdbRecord.matched(
    sourceId: 'quark-a',
    remoteId: id,
    remotePath: '/影视/work-id/第$seasonNumber季/$id.mkv',
    displayName: '$id.mkv',
    resourceKind: CloudResourceKind.standaloneVideo,
    metadata: TmdbMetadata(
      id: tmdbId,
      mediaType: TmdbMediaType.tv,
      title: '规范剧名',
      language: 'zh-CN',
      matchedAt: DateTime.utc(2026, 7, 20),
      matchConfidence: 1,
    ),
    checkedAt: DateTime.utc(2026, 7, 20),
    customTitle: '手动刮削名',
  );
}

CloudWorkTmdbRecord _workRecord(
  CloudWorkIdentity work, {
  required TmdbMatchOrigin origin,
  required int ruleVersion,
}) {
  return CloudWorkTmdbRecord.matched(
    sourceId: work.sourceId,
    workKey: work.workKey,
    workRootId: work.root.id,
    workRootPath: work.root.remotePath,
    remoteName: work.remoteName,
    metadata: TmdbMetadata(
      id: 42,
      mediaType: TmdbMediaType.tv,
      title: work.displayTitle,
      language: 'zh-CN',
      matchedAt: DateTime.utc(2026, 7, 19),
      matchConfidence: 1,
    ),
    checkedAt: DateTime.utc(2026, 7, 19),
    tmdbMatchOrigin: origin,
    tmdbRuleVersion: ruleVersion,
  );
}

CloudMediaIndexItem _indexItem(CloudWorkIdentity work) {
  return CloudMediaIndexItem(
    sourceId: work.sourceId,
    remoteId: '${work.root.id}-episode',
    remotePath: '${work.root.remotePath}/第一季/01.mkv',
    name: '01.mkv',
    displayName: '${work.displayTitle} S01E01.mkv',
    workKey: work.workKey,
    workRootId: work.root.id,
    workRootPath: work.root.remotePath,
    size: 200,
    modifiedAt: null,
    seriesName: work.displayTitle,
    seasonNumber: 1,
    episodeNumber: 1,
    mediaType: CloudMediaType.episode,
  );
}

class _FakeTmdbClient implements ITmdbClient {
  _FakeTmdbClient({this.searchThrows = false});

  final bool searchThrows;
  Future<void> Function()? beforeSearch;
  int searchCalls = 0;
  int detailCalls = 0;

  @override
  Future<List<TmdbMetadata>> search(
    String query,
    TmdbMediaType mediaType, {
    String language = 'zh-CN',
  }) async {
    searchCalls++;
    await beforeSearch?.call();
    if (searchThrows) throw StateError('TMDB 不可用');
    return <TmdbMetadata>[
      TmdbMetadata(
        id: 42,
        mediaType: mediaType,
        title: query,
        language: language,
        matchedAt: DateTime.utc(2026, 7, 20),
        matchConfidence: 1,
      ),
    ];
  }

  @override
  Future<TmdbMetadata> details(
    int id,
    TmdbMediaType mediaType, {
    String language = 'zh-CN',
  }) async {
    detailCalls++;
    return TmdbMetadata(
      id: id,
      mediaType: mediaType,
      title: 'TMDB 中文标题',
      language: language,
      matchedAt: DateTime.utc(2026, 7, 20),
      matchConfidence: 1,
      seasons: const <TmdbSeasonMetadata>[
        TmdbSeasonMetadata(
          id: 100,
          seasonNumber: 1,
          name: '第 1 季',
          episodeCount: 8,
        ),
        TmdbSeasonMetadata(
          id: 200,
          seasonNumber: 2,
          name: '第 2 季',
          episodeCount: 8,
        ),
      ],
    );
  }
}

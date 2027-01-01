import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/modules/cloud/cloud_file_entry.dart';
import 'package:kanyingyin/modules/cloud/cloud_media_index_item.dart';
import 'package:kanyingyin/modules/cloud/cloud_resource_tmdb_record.dart';
import 'package:kanyingyin/modules/cloud/cloud_series_match_rule.dart';
import 'package:kanyingyin/modules/cloud/cloud_source.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/modules/local/tmdb_image_metadata.dart';
import 'package:kanyingyin/repositories/cloud_media_index_repository.dart';
import 'package:kanyingyin/repositories/cloud_resource_tmdb_repository.dart';
import 'package:kanyingyin/repositories/cloud_series_match_rule_repository.dart';
import 'package:kanyingyin/services/cloud/cloud_remote_ref.dart';
import 'package:kanyingyin/services/cloud/cloud_resource_tmdb_search.dart';
import 'package:kanyingyin/services/cloud/cloud_resource_tmdb_coordinator.dart';
import 'package:kanyingyin/services/cloud/cloud_resource_tmdb_service.dart';
import 'package:kanyingyin/services/cloud/cloud_series_match_service.dart';
import 'package:kanyingyin/services/tmdb/tmdb_client.dart';
import 'package:kanyingyin/services/tmdb/tmdb_matcher.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_options.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_subject.dart';

void main() {
  test('重新识别时服务异常保留旧匹配资料', () async {
    final fixture =
        _Fixture(apiKey: 'key', client: _FakeTmdbClient(throwOnSearch: true));
    final entry = _directory('previous', '/影视/作品', '作品');
    final previous = _matchedResource(entry, TmdbMatchOrigin.automatic, 0);
    await fixture.repository.upsert(previous);
    await fixture.coordinator.loadAndSchedule(_context([entry]));
    expect((await fixture.repository.get(previous.stableKey))?.toJson(),
        previous.toJson());
  });

  test('旧规则未匹配升级后立即重试', () async {
    final fixture = _Fixture(apiKey: 'key');
    final entry = _directory('old', '/影视/旧记录', '旧记录');
    await fixture.repository.upsert(CloudResourceTmdbRecord.unmatched(
      sourceId: 'source-a',
      remoteId: entry.id,
      remotePath: entry.remotePath,
      displayName: entry.name,
      resourceKind: CloudResourceKind.directory,
      checkedAt: DateTime.utc(2026, 7, 19),
    ));
    await fixture.coordinator.loadAndSchedule(_context([entry]));
    expect(fixture.client.searchCalls, greaterThan(0));
  });

  test('自动请求失败不覆盖等待期间保存的人工匹配', () async {
    final fixture = _Fixture(apiKey: 'key');
    final entry = _directory('concurrent', '/影视/作品', '作品');
    final manual =
        _matchedResource(entry, TmdbMatchOrigin.manual, currentTmdbRuleVersion);
    fixture.client.beforeSearch = () async {
      await fixture.repository.upsert(manual);
      throw StateError('模拟等待后服务失败');
    };
    await fixture.coordinator.loadAndSchedule(_context([entry]));
    final saved = await fixture.repository.get(manual.stableKey);
    expect(saved?.status, CloudResourceTmdbStatus.matched);
    expect(saved?.tmdbMatchOrigin, TmdbMatchOrigin.manual);
  });

  test('排队的文件夹已人工更名，跳过之前的自动请求并完成进度', () async {
    final fixture = _Fixture(apiKey: 'key');
    final entries = [
      _directory('first', '/影视/第一部', '第一部'),
      _directory('second', '/影视/第二部', '第二部'),
      _directory('folder-a', '/影视/A', 'A'),
    ];
    Future<CloudResourceTmdbRecord>? edit;
    fixture.client.beforeSearch = () async {
      await (edit ??= fixture.coordinator.saveCustomTitle(_target(), '手动名称'));
    };
    await fixture.coordinator.loadAndSchedule(_context(entries));
    final saved = await fixture.repository.get(_target().stableKey);
    expect(saved?.toJson(), (await edit!).toJson());
    expect(fixture.coordinator.completedCount, 3);
  });

  test('TMDB Key 缺失时只读缓存不发请求', () async {
    final fixture = _Fixture(apiKey: '');
    final matched = CloudResourceTmdbRecord.unmatched(
      sourceId: 'source-a',
      remoteId: 'folder-a',
      remotePath: '/影视/A',
      displayName: 'A',
      resourceKind: CloudResourceKind.directory,
      checkedAt: DateTime.utc(2026, 7, 18),
    );
    await fixture.repository.upsert(matched);

    await fixture.coordinator.loadAndSchedule(
      _context(<CloudFileEntry>[_directory('folder-a', '/影视/A', 'A')]),
    );

    expect(fixture.client.searchCalls, 0);
    expect(fixture.coordinator.records[matched.stableKey], matched);
  });

  test('未匹配七天内不重试且失败可立即重试', () async {
    final fixture = _Fixture(apiKey: 'key');
    final recent = CloudResourceTmdbRecord.unmatched(
      sourceId: 'source-a',
      remoteId: 'recent',
      remotePath: '/影视/Recent',
      displayName: 'Recent',
      resourceKind: CloudResourceKind.directory,
      checkedAt: DateTime.utc(2026, 7, 18),
      tmdbRuleVersion: currentTmdbRuleVersion,
    );
    final failed = CloudResourceTmdbRecord.failed(
      sourceId: 'source-a',
      remoteId: 'failed',
      remotePath: '/影视/Failed',
      displayName: 'Failed',
      resourceKind: CloudResourceKind.directory,
      checkedAt: DateTime.utc(2026, 7, 19),
    );
    await fixture.repository.upsert(recent);
    await fixture.repository.upsert(failed);

    await fixture.coordinator.loadAndSchedule(
      _context(<CloudFileEntry>[
        _directory('recent', '/影视/Recent', 'Recent'),
        _directory('failed', '/影视/Failed', 'Failed'),
      ]),
    );

    expect(fixture.client.queries, contains('Failed'));
    expect(fixture.client.queries, isNot(contains('Recent')));
  });

  test('升级或显示名变化也保留已有的自动和手动匹配', () async {
    final fixture = _Fixture(apiKey: 'key');
    final entries = <CloudFileEntry>[
      _directory('old', '/影视/Old', 'Old'),
      _directory('current', '/影视/Current', 'Current'),
      _directory('manual', '/影视/Manual', 'Manual'),
    ];
    await fixture.repository.upsertAll(<CloudResourceTmdbRecord>[
      _matchedResource(entries[0], TmdbMatchOrigin.automatic, 0),
      _matchedResource(
        entries[1],
        TmdbMatchOrigin.automatic,
        currentTmdbRuleVersion,
      ),
      _matchedResource(entries[2], TmdbMatchOrigin.manual, 0),
    ]);

    await fixture.coordinator.loadAndSchedule(_context([
      _directory('old', '/影视/Old', '新显示名'),
      ...entries.skip(1),
    ]));

    expect(fixture.client.queries, isEmpty);
    expect(fixture.coordinator.totalCount, 0);
  });

  test('自动请求并发不超过二且媒体根目录包含独立视频', () async {
    final fixture = _Fixture(
      apiKey: 'key',
      client: _FakeTmdbClient(delay: const Duration(milliseconds: 20)),
    );

    await fixture.coordinator.loadAndSchedule(
      _context(<CloudFileEntry>[
        _directory('a', '/影视/A', 'A'),
        _directory('b', '/影视/B', 'B'),
        _directory('c', '/影视/C', 'C'),
        _video('d', '/影视/D.mkv', 'D.mkv'),
      ]),
    );

    expect(fixture.client.maximumConcurrentCalls, 2);
    expect(fixture.client.queries, containsAll(<String>['A', 'B', 'C', 'D']));
    expect(fixture.coordinator.scrapingKeys, isEmpty);
  });

  test('自动调度使用索引剧名搜索纯集数视频', () async {
    final fixture = _Fixture(apiKey: 'key');
    final video = _video(
      'episode',
      '/影视/三体/第二季/01.mkv',
      '01.mkv',
    );
    final key = cloudResourceTmdbKey(
      sourceId: 'source-a',
      remoteId: video.id,
      remotePath: video.remotePath,
    );

    await fixture.coordinator.loadAndSchedule(
      _context(
        <CloudFileEntry>[video],
        indexedItemsByKey: <String, CloudMediaIndexItem>{
          key: CloudMediaIndexItem(
            sourceId: 'source-a',
            remoteId: video.id,
            remotePath: video.remotePath,
            name: video.name,
            size: video.size,
            modifiedAt: null,
            seriesName: '三体',
            seasonNumber: 2,
            episodeNumber: 1,
            mediaType: CloudMediaType.episode,
          ),
        },
      ),
    );

    expect(fixture.client.queries, isNotEmpty);
    expect(fixture.client.queries, <String>['三体', '01']);
  });

  test('子目录只调度文件夹而不重复刮削单集', () async {
    final fixture = _Fixture(apiKey: 'key');

    await fixture.coordinator.loadAndSchedule(
      _context(
        <CloudFileEntry>[
          _directory('season', '/影视/剧集/Season 1', 'Season 1'),
          _video('episode', '/影视/剧集/E01.mkv', 'E01.mkv'),
        ],
        isConfiguredRoot: false,
      ),
    );

    expect(fixture.client.queries, isNot(contains('Season 1')));
    expect(fixture.client.queries, isNot(contains('E01')));
  });

  test('没有 TMDB Key 也能保存和恢复自定义剧名', () async {
    final fixture = _Fixture(apiKey: '');
    final target = _target();
    final initialRevision = fixture.coordinator.recordsRevision;

    await fixture.coordinator.saveCustomTitle(target, '  新剧名  ');
    final savedRevision = fixture.coordinator.recordsRevision;
    expect(
      fixture.coordinator.records[target.stableKey]?.effectiveTitle,
      '新剧名',
    );
    expect(savedRevision, greaterThan(initialRevision));
    expect(fixture.client.searchCalls, 0);

    await fixture.coordinator.clearCustomTitle(target);
    expect(
      fixture.coordinator.records[target.stableKey]?.customTitle,
      isNull,
    );
    expect(fixture.coordinator.recordsRevision, greaterThan(savedRevision));
    expect(fixture.client.searchCalls, 0);
  });

  test('替换网盘海报时失效旧的总海报和季度缓存', () async {
    final fixture = _Fixture(apiKey: '');
    final target = _target();
    await fixture.repository.upsert(
      CloudResourceTmdbRecord.matched(
        sourceId: target.sourceId,
        remoteId: target.remote.id,
        remotePath: target.remote.path,
        displayName: target.displayName,
        resourceKind: target.resourceKind,
        metadata: TmdbMetadata(
          id: 42,
          mediaType: TmdbMediaType.tv,
          title: 'A',
          posterUrl: '/old.jpg',
          language: 'zh-CN',
          matchedAt: DateTime.utc(2026, 7, 18),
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
        checkedAt: DateTime.utc(2026, 7, 18),
        posterCachePath: 'poster-cache.jpg',
      ),
    );

    final overall = await fixture.coordinator.saveImageOverride(
      target,
      kind: TmdbImageKind.poster,
      filePath: '/new.jpg',
    );
    expect(overall.posterCachePath, isNull);
    expect(overall.imageOverride.poster, '/new.jpg');
    expect(overall.seasons.single.posterCachePath, 'season-cache.jpg');

    final season = await fixture.coordinator.saveImageOverride(
      target,
      kind: TmdbImageKind.poster,
      seasonNumber: 1,
      filePath: '/season-new.jpg',
    );
    expect(season.posterCachePath, isNull);
    expect(season.seasons.single.posterCachePath, isNull);
    expect(season.imageOverride.seasonPosters[1], '/season-new.jpg');
  });

  test('人工保存的剧名跳过后台调度并维持原状态', () async {
    final fixture = _Fixture(
      apiKey: 'key',
      client: _FakeTmdbClient(throwOnSearch: true),
    );
    final target = _target();
    await fixture.coordinator.saveCustomTitle(target, '新剧名');

    await fixture.coordinator.loadAndSchedule(
      _context(<CloudFileEntry>[
        _directory('folder-a', '/影视/A', 'A'),
      ]),
    );

    final stored = await fixture.repository.get(target.stableKey);
    expect(fixture.client.searchCalls, 0);
    expect(stored?.status, CloudResourceTmdbStatus.unchecked);
    expect(stored?.customTitle, '新剧名');
  });

  test('选择后索引未同步会在再次加载资源目录时重试', () async {
    final repository = CloudResourceTmdbRepository(
      storage: MemoryCloudResourceTmdbStorage(),
    );
    final service = _RetryTmdbService(repository);
    final coordinator = CloudResourceTmdbCoordinator(
      repository: repository,
      serviceFactory: (_) => service,
      apiKeyProvider: () => 'key',
      now: () => DateTime.utc(2026, 7, 19),
    );
    final target = _target();
    final candidate = TmdbRankedCandidate(
      metadata: TmdbMetadata(
        id: 42,
        mediaType: TmdbMediaType.tv,
        title: '标题',
        language: 'zh-CN',
        matchedAt: DateTime.utc(2026, 7, 19),
        matchConfidence: 1,
      ),
      score: 1,
      titleMatched: true,
      yearMatched: false,
      typeMatched: true,
    );

    final outcome = await coordinator.selectPrepared(
      target,
      candidate,
      options: const TmdbScrapeOptions.defaults(),
    );
    expect(outcome.indexSynced, isFalse);

    final restartedService = _RetryTmdbService(repository);
    final restartedCoordinator = CloudResourceTmdbCoordinator(
      repository: repository,
      serviceFactory: (_) => restartedService,
      apiKeyProvider: () => 'key',
      now: () => DateTime.utc(2026, 7, 19),
    );
    await restartedCoordinator.loadAndSchedule(
      _context(<CloudFileEntry>[
        _directory('folder-a', '/影视/A', 'A'),
      ]),
    );
    expect(restartedService.syncCalls, 1);
  });

  test('再次加载时只重试索引元数据不一致的匹配', () async {
    final repository = CloudResourceTmdbRepository(
      storage: MemoryCloudResourceTmdbStorage(),
    );
    final syncedDirectory = _directory('synced', '/影视/已同步', '已同步');
    final pendingDirectory = _directory('pending', '/影视/待同步', '待同步');
    await repository.upsert(
      _matchedResource(
        syncedDirectory,
        TmdbMatchOrigin.automatic,
        currentTmdbRuleVersion,
      ),
    );
    await repository.upsert(
      _matchedResource(
        pendingDirectory,
        TmdbMatchOrigin.automatic,
        currentTmdbRuleVersion,
      ),
    );
    final syncedItem = CloudMediaIndexItem(
      sourceId: 'source-a',
      remoteId: 'synced-episode',
      remotePath: '/影视/已同步/Show.S01E01.mkv',
      name: 'Show.S01E01.mkv',
      size: 1000,
      modifiedAt: null,
      seriesName: '已同步',
      seasonNumber: 1,
      episodeNumber: 1,
      mediaType: CloudMediaType.episode,
      tmdbId: 42,
      tmdbTitle: '已同步',
    );
    final pendingItem = CloudMediaIndexItem(
      sourceId: 'source-a',
      remoteId: 'pending-episode',
      remotePath: '/影视/待同步/Show.S01E01.mkv',
      name: 'Show.S01E01.mkv',
      size: 1000,
      modifiedAt: null,
      seriesName: '待同步',
      seasonNumber: 1,
      episodeNumber: 1,
      mediaType: CloudMediaType.episode,
    );
    final service = _RetryTmdbService(repository);
    final coordinator = CloudResourceTmdbCoordinator(
      repository: repository,
      serviceFactory: (_) => service,
      apiKeyProvider: () => 'key',
    );

    await coordinator.loadAndSchedule(
      _context(
        <CloudFileEntry>[syncedDirectory, pendingDirectory],
        indexedItemsByKey: <String, CloudMediaIndexItem>{
          cloudResourceTmdbKey(
            sourceId: syncedItem.sourceId,
            remoteId: syncedItem.remoteId,
            remotePath: syncedItem.remotePath,
          ): syncedItem,
          cloudResourceTmdbKey(
            sourceId: pendingItem.sourceId,
            remoteId: pendingItem.remoteId,
            remotePath: pendingItem.remotePath,
          ): pendingItem,
        },
      ),
    );

    expect(service.syncCalls, 1);
  });

  test('手动选择电视剧后学习规则并传播到同目录分集', () async {
    final repository = CloudResourceTmdbRepository(
      storage: MemoryCloudResourceTmdbStorage(),
    );
    final indexRepository = CloudMediaIndexRepository(
      storage: MemoryCloudMediaIndexStorage(),
    );
    final seriesService = CloudSeriesMatchService(
      ruleRepository: CloudSeriesMatchRuleRepository(
        storage: MemoryCloudSeriesMatchRuleStorage(),
      ),
      recordRepository: repository,
      indexRepository: indexRepository,
      minRecognizedVideoSizeBytesProvider: () => 100,
      now: () => DateTime.utc(2026, 7, 19),
    );
    final coordinator = CloudResourceTmdbCoordinator(
      repository: repository,
      serviceFactory: (_) => _RetryTmdbService(repository),
      apiKeyProvider: () => 'key',
      seriesMatchService: seriesService,
      now: () => DateTime.utc(2026, 7, 19),
    );
    const first = CloudResourceTmdbTarget(
      sourceId: 'source-a',
      remote: CloudRemoteRef(
        id: 'episode-1',
        path: '/影视/Show.S01E01.mkv',
      ),
      displayName: 'Show.S01E01.mkv',
      resourceKind: CloudResourceKind.standaloneVideo,
      size: 1000,
    );
    const second = CloudResourceTmdbTarget(
      sourceId: 'source-a',
      remote: CloudRemoteRef(
        id: 'episode-2',
        path: '/影视/Show.S01E02.mkv',
      ),
      displayName: 'Show.S01E02.mkv',
      resourceKind: CloudResourceKind.standaloneVideo,
      size: 1000,
    );
    final candidate = TmdbRankedCandidate(
      metadata: TmdbMetadata(
        id: 42,
        mediaType: TmdbMediaType.tv,
        title: '回魂计',
        language: 'zh-CN',
        matchedAt: DateTime.utc(2026, 7, 19),
        matchConfidence: 1,
      ),
      score: 1,
      titleMatched: true,
      yearMatched: false,
      typeMatched: true,
    );

    final outcome = await coordinator.selectPrepared(
      first,
      candidate,
      options: const TmdbScrapeOptions.defaults(),
      propagationCandidates: const <CloudResourceTmdbTarget>[first, second],
    );

    expect(outcome.seriesPropagation.eligible, isTrue);
    expect(outcome.seriesPropagation.propagatedCount, 1);
    expect(coordinator.records[second.stableKey]?.title, '回魂计');
  });

  test('后台自动刮削后传播到两个待匹配同目录分集', () async {
    final fixture = await _AutoPropagationFixture.create();
    final first = _video(
      'episode-1',
      '/影视/Show.S01E01.mkv',
      'Show.S01E01.mkv',
      size: 1000,
    );
    final second = _video(
      'episode-2',
      '/影视/Show.S01E02.mkv',
      'Show.S01E02.mkv',
      size: 1000,
    );
    final third = _video(
      'episode-3',
      '/影视/Show.S01E03.mkv',
      'Show.S01E03.mkv',
      size: 1000,
    );
    for (final entry in <CloudFileEntry>[second, third]) {
      await fixture.repository.upsert(
        CloudResourceTmdbRecord.unmatched(
          sourceId: 'source-a',
          remoteId: entry.id,
          remotePath: entry.remotePath,
          displayName: entry.name,
          resourceKind: CloudResourceKind.standaloneVideo,
          checkedAt: DateTime.utc(2026, 7, 19),
          tmdbRuleVersion: currentTmdbRuleVersion,
        ),
      );
    }

    await fixture.coordinator.loadAndSchedule(
      _context(<CloudFileEntry>[first, second, third]),
    );

    expect(
      fixture.coordinator.records.values
          .where((record) => record.status == CloudResourceTmdbStatus.matched)
          .map((record) => record.remoteId)
          .toSet(),
      <String>{'episode-1', 'episode-2', 'episode-3'},
    );
  });

  test('单资源自动刮削从索引补齐候选并传播到两个同目录分集', () async {
    final fixture = await _AutoPropagationFixture.create();
    final first = _video(
      'episode-1',
      '/影视/Show.S01E01.mkv',
      'Show.S01E01.mkv',
      size: 1000,
    );
    final firstTarget = CloudResourceTmdbTarget(
      sourceId: 'source-a',
      remote: CloudRemoteRef(id: first.id, path: first.remotePath),
      displayName: first.name,
      resourceKind: CloudResourceKind.standaloneVideo,
      size: first.size,
    );

    final outcome = await fixture.coordinator.scrapeWithPropagation(
      firstTarget,
    );

    expect(outcome.selected?.status, CloudResourceTmdbStatus.matched);
    expect(
      fixture.coordinator.records.values
          .where((record) => record.status == CloudResourceTmdbStatus.matched)
          .map((record) => record.remoteId)
          .toSet(),
      <String>{'episode-1', 'episode-2', 'episode-3'},
    );
  });

  test('目录加载先应用系列规则并覆盖近期无结果缓存', () async {
    final repository = CloudResourceTmdbRepository(
      storage: MemoryCloudResourceTmdbStorage(),
    );
    final ruleRepository = CloudSeriesMatchRuleRepository(
      storage: MemoryCloudSeriesMatchRuleStorage(),
    );
    final indexRepository = CloudMediaIndexRepository(
      storage: MemoryCloudMediaIndexStorage(),
    );
    final service = CloudSeriesMatchService(
      ruleRepository: ruleRepository,
      recordRepository: repository,
      indexRepository: indexRepository,
      minRecognizedVideoSizeBytesProvider: () => 100,
      now: () => DateTime.utc(2026, 7, 19),
    );
    await ruleRepository.upsert(
      CloudSeriesMatchRule(
        sourceId: 'source-a',
        parentPath: '/影视',
        normalizedSeriesName: 'show',
        metadata: TmdbMetadata(
          id: 42,
          mediaType: TmdbMediaType.tv,
          title: '回魂计',
          language: 'zh-CN',
          matchedAt: DateTime.utc(2026, 7, 19),
          matchConfidence: 1,
        ),
        updatedAt: DateTime.utc(2026, 7, 19),
      ),
    );
    final target = const CloudResourceTmdbTarget(
      sourceId: 'source-a',
      remote: CloudRemoteRef(
        id: 'episode-3',
        path: '/影视/Show.S01E03.mkv',
      ),
      displayName: 'Show.S01E03.mkv',
      resourceKind: CloudResourceKind.standaloneVideo,
      size: 1000,
    );
    await repository.upsert(
      CloudResourceTmdbRecord.unmatched(
        sourceId: target.sourceId,
        remoteId: target.remote.id,
        remotePath: target.remote.path,
        displayName: target.displayName,
        resourceKind: target.resourceKind,
        checkedAt: DateTime.utc(2026, 7, 19),
      ),
    );
    final client = _FakeTmdbClient();
    final coordinator = CloudResourceTmdbCoordinator(
      repository: repository,
      serviceFactory: (_) => CloudResourceTmdbService(
        repository: repository,
        indexRepository: indexRepository,
        client: client,
      ),
      apiKeyProvider: () => '',
      seriesMatchService: service,
      now: () => DateTime.utc(2026, 7, 19),
    );

    await coordinator.loadAndSchedule(
      _context(<CloudFileEntry>[
        _video(
          'episode-3',
          '/影视/Show.S01E03.mkv',
          'Show.S01E03.mkv',
          size: 1000,
        ),
      ]),
    );

    expect(
      coordinator.records[target.stableKey]?.status,
      CloudResourceTmdbStatus.matched,
    );
    expect(coordinator.records[target.stableKey]?.title, '回魂计');
    expect(client.searchCalls, 0);
  });
}

CloudResourceTmdbTarget _target() => const CloudResourceTmdbTarget(
      sourceId: 'source-a',
      remote: CloudRemoteRef(id: 'folder-a', path: '/影视/A'),
      displayName: 'A',
      resourceKind: CloudResourceKind.directory,
    );

CloudResourceDirectoryContext _context(
  List<CloudFileEntry> entries, {
  bool isConfiguredRoot = true,
  Map<String, CloudMediaIndexItem> indexedItemsByKey =
      const <String, CloudMediaIndexItem>{},
}) {
  return CloudResourceDirectoryContext(
    source: const CloudSource(
      id: 'source-a',
      type: CloudSourceType.quark,
      name: '夸克',
      baseUrl: 'https://pan.quark.cn',
      rootPaths: <String>['/影视'],
      rootRefs: <CloudRemoteRef>[
        CloudRemoteRef(id: 'root', path: '/影视'),
      ],
    ),
    directory: const CloudRemoteRef(id: 'root', path: '/影视'),
    entries: entries,
    isConfiguredRoot: isConfiguredRoot,
    indexedItemsByKey: indexedItemsByKey,
  );
}

CloudFileEntry _directory(String id, String path, String name) {
  return CloudFileEntry(
    id: id,
    remotePath: path,
    name: name,
    size: 0,
    modifiedAt: null,
    isDirectory: true,
  );
}

CloudFileEntry _video(
  String id,
  String path,
  String name, {
  int size = 100,
}) {
  return CloudFileEntry(
    id: id,
    remotePath: path,
    name: name,
    size: size,
    modifiedAt: null,
    isDirectory: false,
  );
}

CloudResourceTmdbRecord _matchedResource(
  CloudFileEntry entry,
  TmdbMatchOrigin origin,
  int ruleVersion,
) {
  return CloudResourceTmdbRecord.matched(
    sourceId: 'source-a',
    remoteId: entry.id,
    remotePath: entry.remotePath,
    displayName: entry.name,
    resourceKind: CloudResourceKind.directory,
    metadata: TmdbMetadata(
      id: 42,
      mediaType: TmdbMediaType.tv,
      title: entry.name,
      language: 'zh-CN',
      matchedAt: DateTime.utc(2026, 7, 18),
      matchConfidence: 1,
    ),
    checkedAt: DateTime.utc(2026, 7, 18),
    tmdbMatchOrigin: origin,
    tmdbRuleVersion: ruleVersion,
  );
}

class _Fixture {
  _Fixture({required String apiKey, _FakeTmdbClient? client})
      : client = client ?? _FakeTmdbClient(),
        repository = CloudResourceTmdbRepository(
          storage: MemoryCloudResourceTmdbStorage(),
        ) {
    coordinator = CloudResourceTmdbCoordinator(
      repository: repository,
      serviceFactory: (_) => CloudResourceTmdbService(
        repository: repository,
        indexRepository: CloudMediaIndexRepository(
          storage: MemoryCloudMediaIndexStorage(),
        ),
        client: this.client,
        now: () => DateTime.utc(2026, 7, 19),
      ),
      apiKeyProvider: () => apiKey,
      now: () => DateTime.utc(2026, 7, 19),
    );
  }

  final _FakeTmdbClient client;
  final CloudResourceTmdbRepository repository;
  late final CloudResourceTmdbCoordinator coordinator;
}

class _FakeTmdbClient implements ITmdbClient {
  _FakeTmdbClient({
    this.delay = Duration.zero,
    this.throwOnSearch = false,
  });

  final Duration delay;
  final bool throwOnSearch;
  Future<void> Function()? beforeSearch;
  final List<String> queries = <String>[];
  var searchCalls = 0;
  var concurrentCalls = 0;
  var maximumConcurrentCalls = 0;

  @override
  Future<TmdbMetadata> details(
    int id,
    TmdbMediaType mediaType, {
    String language = 'zh-CN',
  }) async {
    throw UnimplementedError();
  }

  @override
  Future<List<TmdbMetadata>> search(
    String query,
    TmdbMediaType mediaType, {
    String language = 'zh-CN',
  }) async {
    searchCalls++;
    await beforeSearch?.call();
    queries.add(query);
    concurrentCalls++;
    maximumConcurrentCalls = maximumConcurrentCalls < concurrentCalls
        ? concurrentCalls
        : maximumConcurrentCalls;
    try {
      if (delay > Duration.zero) await Future<void>.delayed(delay);
      if (throwOnSearch) throw StateError('模拟 TMDB 失败');
      return const <TmdbMetadata>[];
    } finally {
      concurrentCalls--;
    }
  }
}

class _RetryTmdbService extends CloudResourceTmdbService {
  _RetryTmdbService(this.repository)
      : super(
          repository: repository,
          indexRepository: CloudMediaIndexRepository(
            storage: MemoryCloudMediaIndexStorage(),
          ),
          client: _FakeTmdbClient(),
          now: (() => DateTime.utc(2026, 7, 19)),
        );

  final CloudResourceTmdbRepository repository;
  var syncCalls = 0;

  @override
  Future<CloudResourceTmdbSelectionOutcome> selectWithOutcome(
    CloudResourceTmdbTarget target,
    TmdbMetadata candidate, {
    TmdbScrapeOptions options = const TmdbScrapeOptions.defaults(),
  }) async {
    final record = CloudResourceTmdbRecord.matched(
      sourceId: target.sourceId,
      remoteId: target.remote.id,
      remotePath: target.remote.path,
      displayName: target.displayName,
      resourceKind: target.resourceKind,
      metadata: candidate,
      checkedAt: DateTime.utc(2026, 7, 19),
    );
    await repository.upsert(record);
    return CloudResourceTmdbSelectionOutcome(
      record: record,
      posterCached: true,
      indexSynced: false,
    );
  }

  @override
  Future<bool> syncRecordToIndex(
    CloudResourceTmdbTarget target,
    CloudResourceTmdbRecord record,
  ) async {
    syncCalls++;
    return true;
  }
}

class _AutoPropagationFixture {
  _AutoPropagationFixture({
    required this.repository,
    required this.coordinator,
  });

  final CloudResourceTmdbRepository repository;
  final CloudResourceTmdbCoordinator coordinator;

  static Future<_AutoPropagationFixture> create() async {
    final repository = CloudResourceTmdbRepository(
      storage: MemoryCloudResourceTmdbStorage(),
    );
    final indexRepository = CloudMediaIndexRepository(
      storage: MemoryCloudMediaIndexStorage(),
    );
    final entries = <CloudFileEntry>[
      _video(
        'episode-1',
        '/影视/Show.S01E01.mkv',
        'Show.S01E01.mkv',
        size: 1000,
      ),
      _video(
        'episode-2',
        '/影视/Show.S01E02.mkv',
        'Show.S01E02.mkv',
        size: 1000,
      ),
      _video(
        'episode-3',
        '/影视/Show.S01E03.mkv',
        'Show.S01E03.mkv',
        size: 1000,
      ),
    ];
    await indexRepository.replaceSource(
      'source-a',
      <CloudMediaIndexItem>[
        for (var index = 0; index < entries.length; index++)
          CloudMediaIndexItem(
            sourceId: 'source-a',
            remoteId: entries[index].id,
            remotePath: entries[index].remotePath,
            name: entries[index].name,
            size: entries[index].size,
            modifiedAt: null,
            seriesName: 'Show',
            seasonNumber: 1,
            episodeNumber: index + 1,
            mediaType: CloudMediaType.episode,
          ),
      ],
      const <String, String>{},
      const <String, List<CloudFileEntry>>{},
      const <String>['/影视'],
    );
    final seriesMatchService = CloudSeriesMatchService(
      ruleRepository: CloudSeriesMatchRuleRepository(
        storage: MemoryCloudSeriesMatchRuleStorage(),
      ),
      recordRepository: repository,
      indexRepository: indexRepository,
      minRecognizedVideoSizeBytesProvider: () => 100,
      now: () => DateTime.utc(2026, 7, 19),
    );
    final service = _AutoSelectingTmdbService(repository, indexRepository);
    final coordinator = CloudResourceTmdbCoordinator(
      repository: repository,
      serviceFactory: (_) => service,
      apiKeyProvider: () => 'key',
      seriesMatchService: seriesMatchService,
      now: () => DateTime.utc(2026, 7, 19),
    );
    return _AutoPropagationFixture(
      repository: repository,
      coordinator: coordinator,
    );
  }
}

class _AutoSelectingTmdbService extends CloudResourceTmdbService {
  _AutoSelectingTmdbService(
    this.repository,
    CloudMediaIndexRepository indexRepository,
  ) : super(
          repository: repository,
          indexRepository: indexRepository,
          client: _FakeTmdbClient(),
          now: () => DateTime.utc(2026, 7, 19),
        );

  final CloudResourceTmdbRepository repository;

  @override
  Future<CloudResourceTmdbOutcome> match(
    CloudResourceTmdbTarget target, {
    bool Function()? isCurrent,
    TmdbScrapeOptions options = const TmdbScrapeOptions.defaults(),
  }) async {
    final record = CloudResourceTmdbRecord.matched(
      sourceId: target.sourceId,
      remoteId: target.remote.id,
      remotePath: target.remote.path,
      displayName: target.displayName,
      resourceKind: target.resourceKind,
      metadata: _autoSeriesMetadata,
      checkedAt: DateTime.utc(2026, 7, 19),
      tmdbMatchOrigin: TmdbMatchOrigin.automatic,
      tmdbRuleVersion: currentTmdbRuleVersion,
    );
    await repository.upsert(record);
    return CloudResourceTmdbOutcome(
      candidates: <TmdbMetadata>[_autoSeriesMetadata],
      selected: record,
    );
  }
}

final _autoSeriesMetadata = TmdbMetadata(
  id: 42,
  mediaType: TmdbMediaType.tv,
  title: '自动识别剧集',
  language: 'zh-CN',
  matchedAt: DateTime.utc(2026, 7, 19),
  matchConfidence: 1,
);

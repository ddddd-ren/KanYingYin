import 'dart:async';

import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/features/library/presentation/immersive_media_card.dart';
import 'package:kanyingyin/modules/cloud/cloud_file_entry.dart';
import 'package:kanyingyin/modules/cloud/cloud_media_index_item.dart';
import 'package:kanyingyin/modules/cloud/cloud_resource_tmdb_record.dart';
import 'package:kanyingyin/modules/cloud/cloud_source.dart';
import 'package:kanyingyin/modules/cloud/cloud_work_tmdb_record.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resource_collection.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resource_poster_wall.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resources_controller.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_unified_collection.dart';
import 'package:kanyingyin/repositories/cloud_hidden_video_repository.dart';
import 'package:kanyingyin/repositories/cloud_media_index_repository.dart';
import 'package:kanyingyin/repositories/cloud_media_tag_repository.dart';
import 'package:kanyingyin/repositories/cloud_resource_tmdb_repository.dart';
import 'package:kanyingyin/repositories/cloud_source_repository.dart';
import 'package:kanyingyin/repositories/cloud_work_tmdb_repository.dart';
import 'package:kanyingyin/services/cloud/cloud_credential_store.dart';
import 'package:kanyingyin/services/cloud/cloud_media_tree_resolver.dart';
import 'package:kanyingyin/services/cloud/cloud_remote_ref.dart';
import 'package:kanyingyin/services/cloud/cloud_resource_tmdb_coordinator.dart';
import 'package:kanyingyin/services/cloud/cloud_resource_tmdb_service.dart';
import 'package:kanyingyin/services/cloud/cloud_work_tmdb_coordinator.dart';
import 'package:kanyingyin/services/tmdb/tmdb_client.dart';
import 'package:kanyingyin/services/tmdb/tmdb_matcher.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_options.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_subject.dart';
import 'package:kanyingyin/widgets/cloud_poster_image.dart';

const _source = CloudSource(
  id: 'quark',
  name: '我的网盘',
  type: CloudSourceType.quark,
  baseUrl: '',
  rootPaths: ['/影视'],
);
const _episode = CloudMediaIndexItem(
  sourceId: 'quark',
  remoteId: 'episode',
  remotePath: '/影视/Teach.You.a.Lesson.S01E03.mkv',
  name: 'Teach.You.a.Lesson.S01E03.mkv',
  size: 9 << 30,
  modifiedAt: null,
  seriesName: 'Teach You a Lesson',
  mediaType: CloudMediaType.episode,
  seasonNumber: 1,
  episodeNumber: 3,
);
final _metadata = TmdbMetadata(
  id: 276161,
  mediaType: TmdbMediaType.tv,
  title: '铁拳教育',
  genres: const ['剧情'],
  posterUrl: '/selected.jpg',
  rating: 9.332,
  language: 'zh-CN',
  matchedAt: DateTime.utc(2026),
  matchConfidence: 1,
);

class _Client extends Fake implements ITmdbClient {
  @override
  Future<TmdbMetadata> details(int id, TmdbMediaType mediaType,
          {String language = 'zh-CN'}) async =>
      _metadata;
}

class _DelayedFiles extends CloudResourceTmdbRepository {
  _DelayedFiles() : super(storage: MemoryCloudResourceTmdbStorage());

  final pending = Completer<List<CloudResourceTmdbRecord>>();

  @override
  Future<List<CloudResourceTmdbRecord>> getAll() => pending.future;
}

class _Library {
  final files =
      CloudResourceTmdbRepository(storage: MemoryCloudResourceTmdbStorage());
  final index =
      CloudMediaIndexRepository(storage: MemoryCloudMediaIndexStorage());
  final works = CloudWorkTmdbRepository(storage: MemoryCloudWorkTmdbStorage());

  Future<void> seed({bool mixed = true}) async {
    const movie = CloudFileEntry(
      id: 'movie',
      remotePath: '/影视/电影.2025.mkv',
      name: '电影.2025.mkv',
      size: 3 << 30,
      modifiedAt: null,
      isDirectory: false,
    );
    final directories = <String, List<CloudFileEntry>>{
      if (mixed) '/影视': [movie],
    };
    final tree = const CloudMediaTreeResolver().resolve(
        sourceId: _source.id,
        configuredRoots: _source.rootPaths,
        directoryEntries: directories,
        minSizeBytes: 0);
    await index.replaceSource(
        _source.id,
        [
          _episode,
          if (mixed)
            CloudMediaIndexItem(
              sourceId: _source.id,
              remoteId: movie.id,
              remotePath: movie.remotePath,
              name: movie.name,
              seriesName: '电影',
              size: movie.size,
              modifiedAt: null,
              workKey: tree.works.single.workKey,
            ),
        ],
        const {},
        directories,
        _source.rootPaths);
  }

  Future<CloudResourcesController> open({bool offline = true}) async {
    final credentials = MemoryCloudCredentialStore();
    final sources = CloudSourceRepository(
        storage: MemoryCloudSourceStorage(), credentialStore: credentials);
    await sources.save(_source);
    final controller = CloudResourcesController(
      repository: sources,
      credentialStore: credentials,
      mediaIndexRepository: index,
      workTmdbRepository: works,
      hiddenVideoRepository:
          CloudHiddenVideoRepository(storage: MemoryCloudHiddenVideoStorage()),
      mediaTagRepository:
          CloudMediaTagRepository(storage: MemoryCloudMediaTagStorage()),
      minRecognizedVideoSizeBytesProvider: () => 0,
      tmdbCoordinator: CloudResourceTmdbCoordinator(
        repository: files,
        apiKeyProvider: () => offline ? '' : 'test',
        serviceFactory: (_) => CloudResourceTmdbService(
            repository: files, indexRepository: index, client: _Client()),
      ),
      workTmdbCoordinator: CloudWorkTmdbCoordinator(
        repository: works,
        legacyRepository: files,
        indexRepository: index,
        apiKeyProvider: () => '',
        serviceFactory: (_) => throw StateError('不应重新刮削'),
      ),
    )..enableUnifiedSources();
    addTearDown(controller.dispose);
    await controller.load(startScan: false);
    await controller.reloadMediaLibrarySnapshot(force: true);
    return controller;
  }
}

void main() {
  test('离线读取晚于手动保存结束时，保留新匹配', () async {
    final files = _DelayedFiles();
    final coordinator = CloudResourceTmdbCoordinator(
      repository: files,
      apiKeyProvider: () => 'test',
      serviceFactory: (_) => CloudResourceTmdbService(
        repository: files,
        indexRepository:
            CloudMediaIndexRepository(storage: MemoryCloudMediaIndexStorage()),
        client: _Client(),
      ),
    );
    addTearDown(coordinator.dispose);
    final target = CloudResourceTmdbTarget(
      sourceId: _source.id,
      remote: CloudRemoteRef(id: _episode.remoteId, path: _episode.remotePath),
      displayName: _episode.name,
      resourceKind: CloudResourceKind.standaloneVideo,
    );
    final pending = coordinator.restoreFiles({target.stableKey});
    final saved = await coordinator.saveCustomTitle(target, '手动保存的标题');
    files.pending.complete([]);
    await pending;
    expect(coordinator.records[target.stableKey], saved);
  });

  test('同盘作品和另存的文件匹配到同一部电影时，海报与筛选仍能区分两个文件', () {
    final movie = TmdbMetadata(
      id: 42,
      mediaType: TmdbMediaType.movie,
      title: '同一部电影',
      language: 'zh-CN',
      matchedAt: DateTime.utc(2026),
      matchConfidence: 1,
    );
    const workKey = 'quark|work|movie';
    final work = CloudWorkTmdbRecord.matched(
      sourceId: _source.id,
      workKey: workKey,
      workRootId: 'folder',
      workRootPath: '/影视/电影',
      remoteName: '电影',
      metadata: movie,
      checkedAt: movie.matchedAt,
    );
    final file = CloudResourceTmdbRecord.matched(
      sourceId: _source.id,
      remoteId: 'loose',
      remotePath: '/影视/另存.mkv',
      displayName: '另存.mkv',
      resourceKind: CloudResourceKind.standaloneVideo,
      metadata: movie,
      checkedAt: movie.matchedAt,
      tmdbMatchOrigin: TmdbMatchOrigin.manual,
    );
    CloudResourceCollection group({bool filtered = false}) =>
        CloudResourceCollectionGrouper().group(
          items: [
            for (final loose in [if (!filtered) false, true])
              CloudMediaIndexItem(
                sourceId: _source.id,
                remoteId: loose ? file.remoteId : 'original',
                remotePath: loose ? file.remotePath : '/影视/电影/原版.mkv',
                name: loose ? file.displayName : '原版.mkv',
                size: 3 << 30,
                modifiedAt: null,
                seriesName: movie.title,
                workKey: loose ? null : workKey,
                mediaType: CloudMediaType.movie,
              ),
          ],
          records: {file.stableKey: file},
          recordsByWorkKey: {workKey: work},
          query: '',
        );
    final groups = group().groups;
    expect(groups, hasLength(2));
    expect(groups.map((g) => g.stableKey).toSet(), hasLength(2));
    final loose = groups.singleWhere((g) => !g.isWorkScoped);
    expect(group(filtered: true).groups.single.stableKey, loose.stableKey);
    expect(loose.anchor.id, file.remoteId);
  });

  test('同盘有作品和零散单集时，手动匹配立即刷新海报、片名、搜索及分类快照', () async {
    final library = _Library();
    await library.seed();
    final controller = await library.open(offline: false);
    final before = CloudUnifiedCollection(controller.sourceControllers);
    final loose = before.collection.groups.singleWhere((g) => !g.isWorkScoped);
    expect(loose.record, isNull);
    final result = await controller.applyTmdbCandidate(
      loose.anchor,
      TmdbRankedCandidate(
        metadata: _metadata,
        score: 1,
        titleMatched: true,
        yearMatched: true,
        typeMatched: true,
      ),
      options: const TmdbScrapeOptions.defaults(),
    );
    expect(result.record.tmdbMatchOrigin, TmdbMatchOrigin.manual);
    expect(
        before.reusable(controller.sourceControllers, null, null, false,
            CloudWallSort.title),
        isFalse);
    final updated =
        controller.collection.groups.singleWhere((g) => !g.isWorkScoped);
    expect(updated.record?.posterUrl, '/selected.jpg');
    expect(updated.displayName, '铁拳教育');
    expect(updated.anchor.remotePath, _episode.remotePath);
    expect(controller.visibleSeriesForGroup(updated)?.title, '铁拳教育');
    controller.setQuery('铁拳教育');
    expect(controller.collection.groups.single.anchor.id, 'episode');
    await controller.reloadMediaLibrarySnapshot(force: true);
    final series = controller.mediaLibrarySnapshot.series
        .singleWhere((s) => s.episodes.single.remoteId == 'episode');
    expect(series.title, '铁拳教育');
    expect(series.tmdbMetadata?.id, 276161);
    expect(series.tmdbMetadata?.genres, ['剧情']);
    expect(controller.classificationGroupForSeries(series)?.record?.tmdbId,
        276161);
  });

  for (final mixed in [true, false]) {
    testWidgets('离线重开${mixed ? "混合" : "纯零散"}媒体库时复用本盘手动匹配和缓存，只显示一个刮削状态',
        (tester) async {
      final library = _Library();
      await library.seed(mixed: mixed);
      for (final source in ['quark', 'other']) {
        await library.files.upsert(CloudResourceTmdbRecord.matched(
          sourceId: source,
          remoteId: _episode.remoteId,
          remotePath: _episode.remotePath,
          displayName: _episode.name,
          resourceKind: CloudResourceKind.standaloneVideo,
          metadata: _metadata,
          checkedAt: _metadata.matchedAt,
          posterCachePath: source == 'quark'
              ? 'assets/images/logo/logo_rounded.png'
              : 'other.jpg',
          tmdbMatchOrigin: TmdbMatchOrigin.manual,
        ));
      }
      final controller = await library.open();
      final wall = CloudUnifiedCollection(controller.sourceControllers);
      final group = wall.collection.groups.singleWhere((g) => !g.isWorkScoped);
      expect(group.record?.tmdbMatchOrigin, TmdbMatchOrigin.manual);
      expect(controller.tmdbDraftFor(group.anchor).searchTitle, '铁拳教育');
      await tester.pumpWidget(MaterialApp(
          home: Scaffold(
        body: CloudResourcePosterWall(
          sourceId: _source.id,
          collection: wall.collection,
          cards: wall.cards,
          classificationSeriesForGroup: (g) => wall.cards[g]?.first.series,
          scrapingKeys: controller.tmdbScrapingKeys,
          onOpenGroup: (_) {},
          onEditTitle: (_) {},
          onScrape: (_) {},
          onRematch: (_) {},
        ),
      )));
      final card = tester
          .widget<ImmersiveMediaCard>(find.byKey(ValueKey(group.stableKey)));
      expect(card.title, '铁拳教育');
      expect((card.cover as CloudPosterImage).cachePath,
          'assets/images/logo/logo_rounded.png');
      expect((card.cover as CloudPosterImage).url, endsWith('/selected.jpg'));
      expect(
          find.descendant(
              of: find.byKey(ValueKey(group.stableKey)),
              matching: find.byType(Image)),
          findsOneWidget);
      expect(
          card.badges
              .where((b) => b.icon == Icons.image_search_outlined)
              .map((b) => b.label),
          ['集名待补全']);
      expect(card.badges.map((b) => b.label), contains('夸克'));
      expect(card.badges.map((b) => b.label), contains('电视剧'));
    });
  }
}

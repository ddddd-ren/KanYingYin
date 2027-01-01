import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/features/cloud/application/cloud_directory_scope_tree.dart';
import 'package:kanyingyin/modules/cloud/cloud_file_entry.dart';
import 'package:kanyingyin/modules/cloud/cloud_media_index_item.dart';
import 'package:kanyingyin/modules/cloud/cloud_media_tree.dart';
import 'package:kanyingyin/modules/cloud/cloud_resource_tmdb_record.dart';
import 'package:kanyingyin/modules/cloud/cloud_source.dart';
import 'package:kanyingyin/modules/cloud/cloud_work_tmdb_record.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resource_collection.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resources_controller.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_unified_collection.dart';
import 'package:kanyingyin/repositories/cloud_media_index_repository.dart';
import 'package:kanyingyin/repositories/cloud_resource_tmdb_repository.dart';
import 'package:kanyingyin/repositories/cloud_source_repository.dart';
import 'package:kanyingyin/services/cloud/cloud_credential_store.dart';
import 'package:kanyingyin/services/cloud/cloud_resource_tmdb_coordinator.dart';

void main() {
  test('几百个资源只构建一次目录树并复用海报集合', () async {
    var treeBuildCount = 0;
    final grouper = _CountingCollectionGrouper();
    final fixture = await _createCacheFixture(
      itemCount: 500,
      collectionGrouper: grouper,
      directoryScopeTreeBuilder: ({
        required rootPaths,
        required mediaPaths,
      }) {
        treeBuildCount++;
        return CloudDirectoryScopeTree.build(
          rootPaths: rootPaths,
          mediaPaths: mediaPaths,
        );
      },
    );

    final first = fixture.controller.collection;
    final second = fixture.controller.collection;

    expect(first.groups, hasLength(500));
    expect(identical(first, second), isTrue);
    expect(treeBuildCount, 1);
    expect(grouper.calls, 1);
    fixture.controller.dispose();
  });

  test('两千条索引反复输入只筛选现有作品，清空恢复原分组和目录树', () async {
    var treeBuildCount = 0;
    final grouper = _CountingCollectionGrouper();
    final fixture = await _createCacheFixture(
      itemCount: 2000,
      collectionGrouper: grouper,
      directoryScopeTreeBuilder: ({
        required rootPaths,
        required mediaPaths,
      }) {
        treeBuildCount++;
        return CloudDirectoryScopeTree.build(
          rootPaths: rootPaths,
          mediaPaths: mediaPaths,
        );
      },
    );
    final controller = fixture.controller;
    addTearDown(controller.dispose);
    final initial = controller.collection;
    final last = initial.groups.singleWhere((g) => g.anchor.id == 'movie-1999');
    expect(initial.groups, hasLength(2000));
    for (final query in ['电', '电影 1', '电影 19', '电影 199', ' 电影 1999 ']) {
      controller.setQuery(query);
      final filtered = controller.collection;
      expect(filtered.base, same(initial));
      expect(filtered.groups, contains(same(last)));
      expect(controller.collection, same(filtered));
    }
    expect(controller.collection.groups, hasLength(1));
    controller.setQuery('不存在的作品');
    expect(controller.collection.groups, isEmpty);
    controller.setQuery('');
    expect(controller.collection, same(initial));
    expect(treeBuildCount, 1);
    expect(grouper.calls, 1);
  });

  test('多来源输入复用已排序资源和分类，切换目录与大小阈值重新分组', () async {
    var threshold = 0;
    final grouper = _CountingCollectionGrouper();
    final fixture = await _createCacheFixture(
      itemCount: 15,
      collectionGrouper: grouper,
      directoryScopeTreeBuilder: CloudDirectoryScopeTree.build,
      minSizeBytes: () => threshold,
      secondSource: true,
    );
    final controller = fixture.controller;
    addTearDown(controller.dispose);
    final owners = controller.sourceControllers;
    expect(owners, hasLength(2));
    final wall = CloudUnifiedCollection(owners);
    final original = wall.cards.values
        .where((card) => card.first.group.anchor.id == 'movie-14')
        .map((card) => card.first)
        .toList();
    expect(original, hasLength(2));
    final subtitleKeys = wall.subtitleKeys;
    final calls = grouper.calls;
    controller.setQuery('电影 14');
    final filtered = CloudUnifiedCollection(owners, previous: wall);
    expect(filtered.cards.values.map((card) => card.first), original);
    expect(filtered.subtitleKeys, same(subtitleKeys));
    expect(grouper.calls, calls);
    controller.setQuery('电影 13');
    final next = CloudUnifiedCollection(owners, previous: filtered);
    expect(next.cards, hasLength(2));
    expect(grouper.calls, calls);
    controller.selectDirectoryScope('/影视/电影 14');
    expect(controller.collection.groups, isEmpty);
    expect(owners.last.collection.groups.single.anchor.id, 'movie-13');
    expect(grouper.calls, calls + 1);
    controller.setQuery('');
    expect(controller.collection.groups.single.anchor.id, 'movie-14');
    expect(grouper.calls, calls + 1);
    threshold = 201;
    expect(controller.collection.groups, isEmpty);
    expect(grouper.calls, calls + 2);
    threshold = 0;
    expect(controller.collection.groups.single.anchor.id, 'movie-14');
    expect(grouper.calls, calls + 3);
  });

  test('TMDB 加载状态通知复用集合且资料修订后重算', () async {
    final coordinator = _CacheTmdbCoordinator();
    final grouper = _CountingCollectionGrouper();
    final fixture = await _createCacheFixture(
      itemCount: 500,
      collectionGrouper: grouper,
      tmdbCoordinator: coordinator,
      directoryScopeTreeBuilder: ({
        required rootPaths,
        required mediaPaths,
      }) =>
          CloudDirectoryScopeTree.build(
        rootPaths: rootPaths,
        mediaPaths: mediaPaths,
      ),
    );
    final first = fixture.controller.collection;

    coordinator.emitStatusChange();
    final statusOnly = fixture.controller.collection;

    expect(identical(first, statusOnly), isTrue);
    expect(grouper.calls, 1);

    coordinator.emitRecordChange();
    final recordsChanged = fixture.controller.collection;

    expect(identical(first, recordsChanged), isFalse);
    expect(grouper.calls, 2);
    fixture.controller.dispose();
  });
}

Future<_CacheFixture> _createCacheFixture({
  required int itemCount,
  required CloudResourceCollectionGrouper collectionGrouper,
  required CloudDirectoryScopeTreeBuilder directoryScopeTreeBuilder,
  CloudResourceTmdbCoordinator? tmdbCoordinator,
  int Function()? minSizeBytes,
  bool secondSource = false,
}) async {
  final credentials = MemoryCloudCredentialStore();
  final sourceRepository = CloudSourceRepository(
    storage: MemoryCloudSourceStorage(),
    credentialStore: credentials,
  );
  const source = CloudSource(
    id: 'cache-source',
    type: CloudSourceType.openList,
    name: '缓存测试来源',
    baseUrl: 'https://drive.example.com',
    rootPaths: <String>['/影视'],
  );
  final indexRepository = CloudMediaIndexRepository(
    storage: MemoryCloudMediaIndexStorage(),
  );
  for (final current in [
    source,
    if (secondSource)
      const CloudSource(
        id: 'cache-source-2',
        type: CloudSourceType.openList,
        name: '第二来源',
        baseUrl: 'https://second.example.com',
        rootPaths: <String>['/影视'],
      ),
  ]) {
    await sourceRepository.save(current);
    await indexRepository.replaceSource(
      current.id,
      List<CloudMediaIndexItem>.generate(
        itemCount,
        (index) => CloudMediaIndexItem(
          sourceId: current.id,
          remoteId: 'movie-$index',
          remotePath: '/影视/电影 $index/电影 $index.mkv',
          name: '电影 $index.mkv',
          size: 200,
          modifiedAt: null,
          seriesName: '电影 $index',
          mediaType: CloudMediaType.movie,
        ),
        growable: false,
      ),
      const <String, String>{},
      const <String, List<CloudFileEntry>>{},
      const <String>['/影视'],
    );
  }
  final controller = CloudResourcesController(
    repository: sourceRepository,
    credentialStore: credentials,
    mediaIndexRepository: indexRepository,
    minRecognizedVideoSizeBytesProvider: minSizeBytes ?? () => 0,
    collectionGrouper: collectionGrouper,
    directoryScopeTreeBuilder: directoryScopeTreeBuilder,
    tmdbCoordinator: tmdbCoordinator,
  );
  if (secondSource) controller.enableUnifiedSources();
  await controller.reloadSourcesAndSnapshot();
  if (secondSource) {
    for (var i = 0;
        i < 100 && controller.sourceControllers.any((c) => c.loading);
        i++) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(controller.sourceControllers.every((c) => !c.loading), isTrue);
  }
  return _CacheFixture(controller);
}

class _CacheFixture {
  const _CacheFixture(this.controller);

  final CloudResourcesController controller;
}

class _CountingCollectionGrouper extends CloudResourceCollectionGrouper {
  int calls = 0;

  @override
  CloudResourceCollection group({
    String? sourceId,
    List<CloudFileEntry> entries = const <CloudFileEntry>[],
    Map<String, CloudResourceTmdbRecord> records =
        const <String, CloudResourceTmdbRecord>{},
    int minSizeBytes = 0,
    List<CloudMediaIndexItem> items = const <CloudMediaIndexItem>[],
    List<CloudWorkIdentity> works = const <CloudWorkIdentity>[],
    Map<String, CloudWorkTmdbRecord> recordsByWorkKey =
        const <String, CloudWorkTmdbRecord>{},
    required String query,
  }) {
    calls++;
    return super.group(
      sourceId: sourceId,
      entries: entries,
      records: records,
      minSizeBytes: minSizeBytes,
      items: items,
      works: works,
      recordsByWorkKey: recordsByWorkKey,
      query: query,
    );
  }
}

class _CacheTmdbCoordinator extends CloudResourceTmdbCoordinator {
  _CacheTmdbCoordinator()
      : super(
          repository: CloudResourceTmdbRepository(
            storage: MemoryCloudResourceTmdbStorage(),
          ),
          serviceFactory: (_) => throw UnimplementedError(),
          apiKeyProvider: () => '',
        );

  int _testRevision = 0;

  @override
  int get recordsRevision => _testRevision;

  void emitStatusChange() => notifyListeners();

  void emitRecordChange() {
    _testRevision++;
    notifyListeners();
  }

  @override
  Future<void> loadAndSchedule(CloudResourceDirectoryContext context) async {}
}

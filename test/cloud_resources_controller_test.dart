import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/features/library/application/media_library_classification.dart';
import 'package:kanyingyin/features/library/application/media_library_user_state.dart';
import 'package:kanyingyin/modules/cloud/cloud_file_entry.dart';
import 'package:kanyingyin/modules/cloud/cloud_hidden_video.dart';
import 'package:kanyingyin/modules/cloud/cloud_media_index_item.dart';
import 'package:kanyingyin/modules/cloud/cloud_resource_tmdb_record.dart';
import 'package:kanyingyin/modules/cloud/cloud_source.dart';
import 'package:kanyingyin/modules/cloud/cloud_media_tree.dart';
import 'package:kanyingyin/modules/cloud/cloud_work_tmdb_record.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resources_controller.dart';
import 'package:kanyingyin/repositories/cloud_hidden_video_repository.dart';
import 'package:kanyingyin/repositories/cloud_media_index_repository.dart';
import 'package:kanyingyin/repositories/cloud_media_tag_repository.dart';
import 'package:kanyingyin/repositories/cloud_resource_tmdb_repository.dart';
import 'package:kanyingyin/repositories/cloud_source_repository.dart';
import 'package:kanyingyin/repositories/cloud_work_tmdb_repository.dart';
import 'package:kanyingyin/services/cloud/cloud_credential_store.dart';
import 'package:kanyingyin/services/cloud/cloud_drive_client.dart';
import 'package:kanyingyin/services/cloud/cloud_media_indexer.dart';
import 'package:kanyingyin/services/cloud/cloud_media_tree_resolver.dart';
import 'package:kanyingyin/services/cloud/cloud_provider_registry.dart';
import 'package:kanyingyin/services/cloud/cloud_remote_ref.dart';
import 'package:kanyingyin/services/cloud/cloud_resource_auto_organizer.dart';
import 'package:kanyingyin/services/cloud/cloud_resource_tmdb_search.dart';
import 'package:kanyingyin/services/cloud/cloud_resource_tmdb_coordinator.dart';
import 'package:kanyingyin/services/cloud/cloud_resource_tmdb_service.dart';
import 'package:kanyingyin/services/cloud/cloud_work_tmdb_coordinator.dart';
import 'package:kanyingyin/services/cloud/cloud_series_match_service.dart';
import 'package:kanyingyin/services/tmdb/tmdb_matcher.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_options.dart';

void main() {
  group('CloudResourcesController', () {
    test('分类隐藏后复用网盘页仍同步隐藏集合并保留后续隐藏与恢复', () async {
      final fixture = await _HiddenVideoFixture.create();
      final controller = fixture.controller;
      addTearDown(controller.dispose);
      await controller.ensureLoaded(startScan: false);
      final videos = controller.collection.groups.single.videos;
      final episodeA = controller.mediaLibrarySnapshot.series.single.episodes
          .singleWhere((episode) => episode.remoteId == 'video-a');

      await controller.hideMediaLibraryEpisodes([episodeA]);
      await controller.ensureLoaded(startScan: false);

      expect(controller.hiddenVideos.map((record) => record.remoteId),
          ['video-a']);
      expect(
          controller.collection.groups.single.videos.map((entry) => entry.id),
          ['video-b']);
      expect(controller.visibleIndexedItems.map((item) => item.remoteId),
          ['video-b']);
      await controller
          .hideVideos(videos.where((video) => video.id == 'video-b'));
      expect(
        (await fixture.hiddenVideoRepository.getBySource(fixture.source.id))
            .map((record) => record.remoteId),
        unorderedEquals(['video-a', 'video-b']),
      );
      expect(controller.collection.groups, isEmpty);
      expect(controller.mediaLibrarySnapshot.series, isEmpty);
      await controller.restoreHiddenVideo(
        controller.hiddenVideos
            .singleWhere((record) => record.remoteId == 'video-a'),
      );
      expect(controller.collection.groups.single.videos.single.id, 'video-a');
      expect(
          controller
              .mediaLibrarySnapshot.series.single.episodes.single.remoteId,
          'video-a');
      await controller.restoreAllHiddenVideos();
      expect(controller.collection.groups.single.videos, hasLength(2));
      expect(
          controller.mediaLibrarySnapshot.series.single.episodes, hasLength(2));
    });

    test('隐藏和恢复读取最新持久化记录，不用旧内存覆盖其他隐藏项', () async {
      final fixture = await _HiddenVideoFixture.create();
      final controller = fixture.controller;
      addTearDown(controller.dispose);
      await controller.ensureLoaded(startScan: false);
      final videos = controller.collection.groups.single.videos;
      final recordA = CloudHiddenVideo.fromEntry(
        sourceId: fixture.source.id,
        entry: videos.singleWhere((video) => video.id == 'video-a'),
      );
      await fixture.hiddenVideoRepository
          .replaceSource(fixture.source.id, [recordA]);

      await controller
          .hideVideos(videos.where((video) => video.id == 'video-b'));

      expect(
        (await fixture.hiddenVideoRepository.getBySource(fixture.source.id))
            .map((record) => record.remoteId),
        unorderedEquals(['video-a', 'video-b']),
      );
      await controller.restoreHiddenVideo(recordA);
      expect(controller.hiddenVideos.single.remoteId, 'video-b');
    });

    test('同时从分类和网盘隐藏不会互相覆盖', () async {
      final fixture = await _HiddenVideoFixture.create();
      final controller = fixture.controller;
      addTearDown(controller.dispose);
      await controller.ensureLoaded(startScan: false);
      final episodeA = controller.mediaLibrarySnapshot.series.single.episodes
          .singleWhere((episode) => episode.remoteId == 'video-a');
      final videoB = controller.collection.groups.single.videos
          .singleWhere((video) => video.id == 'video-b');

      await Future.wait([
        controller.hideMediaLibraryEpisodes([episodeA]),
        controller.hideVideos([videoB]),
      ]);

      expect(controller.hiddenVideos, hasLength(2));
      expect(await fixture.hiddenVideoRepository.getBySource(fixture.source.id),
          hasLength(2));
      expect(controller.collection.groups, isEmpty);
      expect(controller.mediaLibrarySnapshot.series, isEmpty);
    });

    test('分类隐藏写入失败保留网盘和分类原状态', () async {
      final storage = _FailingCloudHiddenVideoStorage();
      final fixture = await _HiddenVideoFixture.create(
        hiddenVideoRepository: CloudHiddenVideoRepository(storage: storage),
      );
      final controller = fixture.controller;
      addTearDown(controller.dispose);
      await controller.ensureLoaded(startScan: false);
      final collection = controller.collection;
      storage.failNextWrite = true;

      await expectLater(
          controller.hideMediaLibraryEpisodes(
            controller.mediaLibrarySnapshot.series.single.episodes,
          ),
          throwsStateError);

      expect(controller.hiddenVideos, isEmpty);
      expect(controller.collection, same(collection));
      expect(
          controller.mediaLibrarySnapshot.series.single.episodes, hasLength(2));
    });

    test('隐藏提交后不会复用尚未完成的旧分类快照', () async {
      final repository = _DelayedHiddenVideoRepository();
      final fixture =
          await _HiddenVideoFixture.create(hiddenVideoRepository: repository);
      final controller = fixture.controller;
      addTearDown(controller.dispose);
      await controller.ensureLoaded(startScan: false);
      final episode =
          controller.mediaLibrarySnapshot.series.single.episodes.first;
      repository.delayNextRead = true;
      final oldReload = controller.reloadMediaLibrarySnapshot();
      await repository.readStarted.future;

      final hide = controller.hideMediaLibraryEpisodes([episode]);
      await repository.writeFinished.future;
      repository.releaseRead.complete();
      await Future.wait([oldReload, hide]);

      expect(
          controller.mediaLibrarySnapshot.series.single.episodes, hasLength(1));
      expect(controller.hiddenVideos.single.remoteId, episode.remoteId);
    });

    test('来源切换后旧隐藏写入结果不回写当前来源', () async {
      final repository = _DelayedHiddenVideoRepository()..delayWrite = true;
      final fixture =
          await _HiddenVideoFixture.create(hiddenVideoRepository: repository);
      final controller = fixture.controller;
      addTearDown(controller.dispose);
      await controller.ensureLoaded(startScan: false);
      final hide =
          controller.hideVideos(controller.collection.groups.single.videos);
      await repository.writeStarted.future;
      const other = CloudSource(
        id: 'other-source',
        type: CloudSourceType.openList,
        name: '其他来源',
        baseUrl: 'https://example.com',
        rootPaths: ['/影视'],
      );
      await fixture.sourceRepository.save(other);
      await controller.reloadSourcesAndSnapshot(preferredSourceId: other.id);
      repository.releaseWrite.complete();
      await hide;

      expect(controller.selectedSource?.id, other.id);
      expect(controller.hiddenVideos, isEmpty);
      expect(controller.collection.groups, isEmpty);
      expect(await repository.getBySource(fixture.source.id), hasLength(2));
    });

    test('同来源刷新期间隐藏写入完成后两页仍保持一致', () async {
      final repository = _DelayedHiddenVideoRepository()..delayWrite = true;
      final fixture =
          await _HiddenVideoFixture.create(hiddenVideoRepository: repository);
      final controller = fixture.controller;
      addTearDown(controller.dispose);
      await controller.ensureLoaded(startScan: false);
      final hide =
          controller.hideVideos(controller.collection.groups.single.videos);
      await repository.writeStarted.future;

      await controller.refresh();
      repository.releaseWrite.complete();
      await hide;

      expect(controller.hiddenVideos, hasLength(2));
      expect(controller.collection.groups, isEmpty);
      expect(controller.mediaLibrarySnapshot.series, isEmpty);
    });

    test('来源加载中迟到的隐藏记录读取不能覆盖已成功隐藏的状态', () async {
      final repository = _DelayedHiddenVideoRepository();
      final fixture =
          await _HiddenVideoFixture.create(hiddenVideoRepository: repository);
      final controller = fixture.controller;
      addTearDown(controller.dispose);
      await controller.ensureLoaded(startScan: false);
      final episodes = controller.mediaLibrarySnapshot.series.single.episodes;
      repository.delayNextRead = true;
      final load = controller.load(startScan: false);
      await repository.readStarted.future;
      await controller.hideMediaLibraryEpisodes(episodes);
      repository.releaseRead.complete();
      await load;

      expect(controller.hiddenVideos, hasLength(2));
      expect(controller.collection.groups, isEmpty);
      expect(controller.mediaLibrarySnapshot.series, isEmpty);
    });

    test('来源重载失败不回滚读取期间已经成功的隐藏状态', () async {
      final storage = _SwitchableCloudSourceStorage();
      final fixture = await _HiddenVideoFixture.create(sourceStorage: storage);
      final controller = fixture.controller;
      addTearDown(controller.dispose);
      await controller.ensureLoaded(startScan: false);
      storage.delayNextFailure = true;
      final reload = controller.reloadSourcesAndSnapshot();
      await storage.readStarted.future;

      await controller.hideVideos(controller.collection.groups.single.videos);
      storage.releaseFailure.complete();
      await reload;

      expect(controller.selectedSource?.id, fixture.source.id);
      expect(controller.errorMessage, '网盘来源加载失败，请重试');
      expect(controller.hiddenVideos, hasLength(2));
      expect(controller.collection.groups, isEmpty);
      expect(controller.mediaLibrarySnapshot.series, isEmpty);
    });

    for (final restoreAll in [false, true]) {
      test('恢复写入失败保留两页隐藏状态：全部=$restoreAll', () async {
        final storage = _FailingCloudHiddenVideoStorage();
        final fixture = await _HiddenVideoFixture.create(
          hiddenVideoRepository: CloudHiddenVideoRepository(storage: storage),
        );
        final controller = fixture.controller;
        addTearDown(controller.dispose);
        await controller.ensureLoaded(startScan: false);
        await controller.hideVideos(controller.collection.groups.single.videos);
        storage.failNextWrite = true;

        await expectLater(
          restoreAll
              ? controller.restoreAllHiddenVideos()
              : controller.restoreHiddenVideo(controller.hiddenVideos.first),
          throwsStateError,
        );

        expect(controller.hiddenVideos, hasLength(2));
        expect(controller.collection.groups, isEmpty);
        expect(controller.mediaLibrarySnapshot.series, isEmpty);
        expect(
            await fixture.hiddenVideoRepository.getBySource(fixture.source.id),
            hasLength(2));
      });
    }

    test('旧分类快照读取完成后不能复活已经移除的来源', () async {
      final repository = _DelayedHiddenVideoRepository();
      final fixture =
          await _HiddenVideoFixture.create(hiddenVideoRepository: repository);
      final controller = fixture.controller;
      addTearDown(controller.dispose);
      await controller.ensureLoaded(startScan: false);
      repository.delayNextRead = true;
      final reload = controller.reloadMediaLibrarySnapshot();
      await repository.readStarted.future;
      await fixture.sourceRepository.delete(fixture.source.id);
      await controller.load();
      expect(controller.cachedMediaLibrarySnapshot.series, isEmpty);
      repository.releaseRead.complete();
      await reload;

      expect(controller.cachedMediaLibrarySnapshot.series, isEmpty);
      expect(controller.mediaLibrarySnapshot.series, isEmpty);
      expect(controller.mediaLibrarySnapshot.filters.map((filter) => filter.id),
          ['all']);
    });

    test('真实移除后 load 清空最后来源分类快照并通知', () async {
      final fixture = await _HiddenVideoFixture.create();
      final controller = fixture.controller;
      addTearDown(controller.dispose);
      await controller.ensureLoaded(startScan: false);
      expect(controller.mediaLibrarySnapshot.series, isNotEmpty);
      var notifications = 0;
      controller.mediaLibrarySnapshotListenable
          .addListener(() => notifications++);

      await fixture.sourceRepository.delete(fixture.source.id);
      await controller.load();

      expect(controller.sources, isEmpty);
      expect(controller.mediaLibrarySnapshot.series, isEmpty);
      expect(controller.mediaLibrarySnapshot.filters.map((filter) => filter.id),
          ['all']);
      expect(notifications, greaterThan(0));
    });

    test('隐藏 B 版本后海报集合保留 A 且底层索引完整', () async {
      final fixture = await _HiddenVideoFixture.create();
      await fixture.controller.reloadSourcesAndSnapshot();
      final originalGroup = fixture.controller.collection.groups.single;
      final versionB = originalGroup.videos.singleWhere(
        (entry) => entry.id == 'video-b',
      );

      await fixture.controller.hideVideos(<CloudFileEntry>[versionB]);

      final visibleGroup = fixture.controller.collection.groups.single;
      expect(visibleGroup.videos, hasLength(1));
      expect(visibleGroup.videos.single.id, 'video-a');
      expect(
        await fixture.indexRepository.getBySource(fixture.source.id),
        hasLength(2),
      );
      fixture.controller.dispose();
    });

    test('隐藏最后一个可见版本后卡片消失且恢复后立即出现', () async {
      final fixture = await _HiddenVideoFixture.create();
      await fixture.controller.reloadSourcesAndSnapshot();

      await fixture.controller.hideVideos(
        fixture.controller.collection.groups.single.videos,
      );

      expect(fixture.controller.collection.groups, isEmpty);
      expect(fixture.controller.hiddenVideos, hasLength(2));
      await fixture.controller.restoreHiddenVideo(
        fixture.controller.hiddenVideos.first,
      );
      expect(fixture.controller.collection.groups, hasLength(1));
      expect(fixture.controller.collection.groups.single.videos, hasLength(1));
      fixture.controller.dispose();
    });

    test('重新加载控制器后仍按持久化记录隐藏版本', () async {
      final fixture = await _HiddenVideoFixture.create();
      await fixture.controller.reloadSourcesAndSnapshot();
      final versionB = fixture.controller.collection.groups.single.videos
          .singleWhere((entry) => entry.id == 'video-b');
      await fixture.controller.hideVideos(<CloudFileEntry>[versionB]);
      fixture.controller.dispose();

      final reloaded = fixture.createController();
      await reloaded.reloadSourcesAndSnapshot();

      expect(reloaded.hiddenVideos.single.remoteId, 'video-b');
      expect(reloaded.collection.groups.single.videos.single.id, 'video-a');
      reloaded.dispose();
    });

    test('隐藏记录写入失败时不改变控制器和海报集合', () async {
      final storage = _FailingCloudHiddenVideoStorage();
      final fixture = await _HiddenVideoFixture.create(
        hiddenVideoRepository: CloudHiddenVideoRepository(storage: storage),
      );
      await fixture.controller.reloadSourcesAndSnapshot();
      final versionB = fixture.controller.collection.groups.single.videos
          .singleWhere((entry) => entry.id == 'video-b');
      storage.failNextWrite = true;

      await expectLater(
        fixture.controller.hideVideos(<CloudFileEntry>[versionB]),
        throwsStateError,
      );

      expect(fixture.controller.hiddenVideos, isEmpty);
      expect(fixture.controller.collection.groups.single.videos, hasLength(2));
      fixture.controller.dispose();
    });

    test('选择网盘目录后仅聚合该目录子树并可返回全部根目录', () async {
      final credentials = MemoryCloudCredentialStore();
      final sourceRepository = CloudSourceRepository(
        storage: MemoryCloudSourceStorage(),
        credentialStore: credentials,
      );
      const source = CloudSource(
        id: 'directory-scope-source',
        type: CloudSourceType.openList,
        name: '目录范围来源',
        baseUrl: 'https://drive.example.com',
        rootPaths: <String>['/影视', '/其他'],
      );
      await sourceRepository.save(source);
      final indexRepository = CloudMediaIndexRepository(
        storage: MemoryCloudMediaIndexStorage(),
      );
      await indexRepository.replaceSource(
        source.id,
        <CloudMediaIndexItem>[
          _scopedCloudEpisode(
            source.id,
            'movie-a',
            '/影视/电影/A.mkv',
            '影片 A',
          ),
          _scopedCloudEpisode(
            source.id,
            'show-b',
            '/影视/剧集/B.mkv',
            '剧集 B',
          ),
          _scopedCloudEpisode(
            source.id,
            'other-c',
            '/其他/C.mkv',
            '其他 C',
          ),
        ],
        const <String, String>{},
        const <String, List<CloudFileEntry>>{},
        const <String>['/影视', '/其他'],
      );
      final controller = CloudResourcesController(
        repository: sourceRepository,
        credentialStore: credentials,
        mediaIndexRepository: indexRepository,
        minRecognizedVideoSizeBytesProvider: () => 0,
      );
      await controller.reloadSourcesAndSnapshot();

      expect(
        controller.directoryScopeChildren.map((item) => item.path),
        <String>['/其他', '/影视'],
      );
      expect(controller.visibleIndexedItems, hasLength(3));

      controller.selectDirectoryScope('/影视/电影');
      expect(controller.currentDirectoryScope, '/影视/电影');
      expect(
        controller.visibleIndexedItems.map((item) => item.remotePath),
        <String>['/影视/电影/A.mkv'],
      );
      expect(
        controller.collection.groups
            .expand((group) => group.videos)
            .map((entry) => entry.id),
        <String>['movie-a'],
      );

      controller.navigateDirectoryScopeUp();
      expect(controller.currentDirectoryScope, '/影视');
      expect(controller.visibleIndexedItems, hasLength(2));

      expect(
        controller.submitDirectoryScope('/不存在'),
        '目录不存在或无法访问',
      );
      expect(controller.currentDirectoryScope, '/影视');

      controller.clearDirectoryScope();
      expect(controller.currentDirectoryScope, isNull);
      expect(controller.visibleIndexedItems, hasLength(3));
      controller.dispose();
    });

    test('人工题材只筛选当前来源并与搜索和目录范围组合', () async {
      final credentials = MemoryCloudCredentialStore();
      final sourceRepository = CloudSourceRepository(
        storage: MemoryCloudSourceStorage(),
        credentialStore: credentials,
      );
      const sourceA = CloudSource(
        id: 'source-a',
        type: CloudSourceType.openList,
        name: '来源 A',
        baseUrl: 'https://a.example.com',
        rootPaths: <String>['/影视'],
      );
      const sourceB = CloudSource(
        id: 'source-b',
        type: CloudSourceType.openList,
        name: '来源 B',
        baseUrl: 'https://b.example.com',
        rootPaths: <String>['/影视'],
      );
      await sourceRepository.save(sourceA);
      await sourceRepository.save(sourceB);
      final indexRepository = CloudMediaIndexRepository(
        storage: MemoryCloudMediaIndexStorage(),
      );
      await indexRepository.replaceSource(
        sourceA.id,
        <CloudMediaIndexItem>[
          _scopedCloudEpisode(
            sourceA.id,
            'science-fiction',
            '/影视/电影/科幻.mkv',
            '科幻作品',
            genres: const <String>['科幻'],
          ),
          _scopedCloudEpisode(
            sourceA.id,
            'documentary',
            '/影视/纪录片/纪录片.mkv',
            '纪录片作品',
            genres: const <String>['纪录片'],
          ),
        ],
        const <String, String>{},
        const <String, List<CloudFileEntry>>{},
        const <String>['/影视'],
      );
      await indexRepository.replaceSource(
        sourceB.id,
        <CloudMediaIndexItem>[
          _scopedCloudEpisode(
            sourceB.id,
            'animation',
            '/影视/动画/动画.mkv',
            '动画作品',
            genres: const <String>['动画'],
          ),
        ],
        const <String, String>{},
        const <String, List<CloudFileEntry>>{},
        const <String>['/影视'],
      );
      final controller = CloudResourcesController(
        repository: sourceRepository,
        credentialStore: credentials,
        mediaIndexRepository: indexRepository,
        minRecognizedVideoSizeBytesProvider: () => 0,
      );

      await controller.reloadSourcesAndSnapshot(
        preferredSourceId: sourceA.id,
      );

      expect(controller.availableGenres, <String>['科幻', '纪录片']);
      const confirmedGenres = <String, List<String>>{
        'science-fiction': ['科幻'],
        'documentary': ['纪录片'],
      };
      controller.updateClassifications({
        for (final group in controller.collection.groups)
          group.stableKey: MediaLibraryUserState(
            genreOverride: confirmedGenres[group.videos.single.id],
          ),
      }, controller.classificationMode);
      expect(controller.availableGenres, <String>['科幻', '纪录片']);
      controller.toggleGenre('科幻');
      expect(controller.selectedGenres, const <String>{'科幻'});
      expect(
        controller.visibleIndexedItems.map((item) => item.remoteId),
        <String>['science-fiction'],
      );

      controller.toggleGenre('纪录片');
      expect(
        controller.visibleIndexedItems.map((item) => item.remoteId).toSet(),
        <String>{'science-fiction', 'documentary'},
      );
      controller.selectDirectoryScope('/影视/电影');
      expect(
        controller.visibleIndexedItems.map((item) => item.remoteId),
        <String>['science-fiction'],
      );
      controller.setQuery('不存在');
      expect(controller.collection.groups, isEmpty);

      await controller.reloadSourcesAndSnapshot(
        preferredSourceId: sourceB.id,
      );
      expect(controller.selectedGenres, isEmpty);
      controller.updateClassifications({
        controller.collection.groups.single.stableKey:
            const MediaLibraryUserState(genreOverride: ['动画']),
      }, controller.classificationMode);
      expect(controller.availableGenres, <String>['动画']);
      controller.dispose();
    });

    test('旧资源记录通知后直接采用 TMDB 题材且待确认只由主分类决定', () async {
      final credentials = MemoryCloudCredentialStore();
      final sourceRepository = CloudSourceRepository(
        storage: MemoryCloudSourceStorage(),
        credentialStore: credentials,
      );
      const source = CloudSource(
        id: 'tmdb-label-refresh',
        type: CloudSourceType.openList,
        name: '标签刷新来源',
        baseUrl: 'https://labels.example.com',
        rootPaths: <String>['/影视'],
      );
      await sourceRepository.save(source);
      final indexRepository = CloudMediaIndexRepository(
        storage: MemoryCloudMediaIndexStorage(),
      );
      await indexRepository.replaceSource(
        source.id,
        <CloudMediaIndexItem>[
          CloudMediaIndexItem(
            sourceId: source.id,
            remoteId: 'label-video',
            remotePath: '/影视/待刮削.mkv',
            name: '待刮削.mkv',
            size: 1024,
            modifiedAt: null,
            seriesName: '待刮削',
            mediaType: CloudMediaType.movie,
          ),
        ],
        const <String, String>{},
        const <String, List<CloudFileEntry>>{},
        const <String>['/影视'],
      );
      final coordinator = _NotifyingResourceTmdbCoordinator();
      final controller = CloudResourcesController(
        repository: sourceRepository,
        credentialStore: credentials,
        mediaIndexRepository: indexRepository,
        tmdbCoordinator: coordinator,
        minRecognizedVideoSizeBytesProvider: () => 0,
      );

      await controller.reloadSourcesAndSnapshot(
        preferredSourceId: source.id,
      );
      expect(controller.availableGenres, isEmpty);
      final classified = Completer<void>();
      var classificationChanges = 0;
      controller.classificationInputsChanged.addListener(() {
        classificationChanges++;
        if (!classified.isCompleted) classified.complete();
      });

      coordinator.publish(
        CloudResourceTmdbRecord.matched(
          sourceId: source.id,
          remoteId: 'label-video',
          remotePath: '/影视/待刮削.mkv',
          displayName: '待刮削.mkv',
          resourceKind: CloudResourceKind.standaloneVideo,
          metadata: TmdbMetadata(
            id: 42,
            mediaType: TmdbMediaType.movie,
            title: '中文标题',
            language: 'zh-CN',
            matchedAt: _matchedAt,
            matchConfidence: 1,
            genres: const <String>['科幻'],
          ),
          checkedAt: _matchedAt,
        ),
      );

      MediaClassificationResult currentClassification() =>
          const MediaClassificationResolver().resolve(
            controller.classificationSeriesForGroup(
              controller.collection.groups.single,
            )!,
          );
      expect(controller.availableGenres, <String>['科幻']);
      expect(controller.visibleIndexedItems.single.tmdbGenres, <String>['科幻']);
      expect(currentClassification().genreSuggestions.map((item) => item.label),
          ['科幻']);
      expect(currentClassification().genres, ['科幻']);
      expect(currentClassification().needsConfirmation, isTrue);
      controller.toggleGenre('科幻');
      expect(controller.selectedGenres, const <String>{'科幻'});

      coordinator.publish(
        CloudResourceTmdbRecord.matched(
          sourceId: source.id,
          remoteId: 'label-video',
          remotePath: '/影视/待刮削.mkv',
          displayName: '待刮削.mkv',
          resourceKind: CloudResourceKind.standaloneVideo,
          metadata: TmdbMetadata(
            id: 43,
            mediaType: TmdbMediaType.movie,
            title: '另一个中文标题',
            language: 'zh-CN',
            matchedAt: _matchedAt,
            matchConfidence: 1,
            genres: const <String>['纪录片'],
          ),
          checkedAt: _matchedAt,
        ),
      );

      expect(controller.selectedGenres, isEmpty);
      expect(controller.availableGenres, <String>['纪录片']);
      expect(controller.visibleIndexedItems.single.tmdbGenres, <String>['纪录片']);
      expect(currentClassification().genreSuggestions.map((item) => item.label),
          ['纪录片']);
      expect(currentClassification().genres, ['纪录片']);
      expect(currentClassification().needsConfirmation, isTrue);
      await classified.future;
      expect(classificationChanges, 1);
      controller.dispose();
    });

    test('标签读取期间切换来源不会提交旧来源快照', () async {
      final credentials = MemoryCloudCredentialStore();
      final sourceRepository = CloudSourceRepository(
        storage: MemoryCloudSourceStorage(),
        credentialStore: credentials,
      );
      const sourceA = CloudSource(
        id: 'tag-race-a',
        type: CloudSourceType.openList,
        name: '标签来源 A',
        baseUrl: 'https://tag-a.example.com',
        rootPaths: <String>['/'],
      );
      const sourceB = CloudSource(
        id: 'tag-race-b',
        type: CloudSourceType.openList,
        name: '标签来源 B',
        baseUrl: 'https://tag-b.example.com',
        rootPaths: <String>['/'],
      );
      await sourceRepository.save(sourceA);
      await sourceRepository.save(sourceB);
      final indexRepository = CloudMediaIndexRepository(
        storage: MemoryCloudMediaIndexStorage(),
      );
      await indexRepository.replaceSource(
        sourceA.id,
        <CloudMediaIndexItem>[
          _scopedCloudEpisode(sourceA.id, 'old', '/旧.mkv', '旧来源'),
        ],
        const <String, String>{},
        const <String, List<CloudFileEntry>>{},
        const <String>['/'],
      );
      await indexRepository.replaceSource(
        sourceB.id,
        <CloudMediaIndexItem>[
          _scopedCloudEpisode(sourceB.id, 'new', '/新.mkv', '新来源'),
        ],
        const <String, String>{},
        const <String, List<CloudFileEntry>>{},
        const <String>['/'],
      );
      final tagRepository = _DelayedCloudMediaTagRepository();
      final controller = CloudResourcesController(
        repository: sourceRepository,
        credentialStore: credentials,
        mediaIndexRepository: indexRepository,
        mediaTagRepository: tagRepository,
        minRecognizedVideoSizeBytesProvider: () => 0,
      );

      final firstLoad = controller.reloadSourcesAndSnapshot(
        preferredSourceId: sourceA.id,
      );
      await tagRepository.sourceAReadStarted.future;

      await controller.reloadSourcesAndSnapshot(
        preferredSourceId: sourceB.id,
      );
      expect(controller.selectedSource?.id, sourceB.id);
      expect(controller.entries.single.name, 'S01E01.mkv');

      tagRepository.releaseSourceA();
      await firstLoad;
      expect(controller.selectedSource?.id, sourceB.id);
      expect(controller.entries.single.name, 'S01E01.mkv');
      controller.dispose();
    });

    test('无扫描重载优先选择刚创建的可用来源', () async {
      final credentials = MemoryCloudCredentialStore();
      final repository = CloudSourceRepository(
        storage: MemoryCloudSourceStorage(),
        credentialStore: credentials,
      );
      const quark = CloudSource(
        id: 'quark-existing',
        type: CloudSourceType.quark,
        name: '夸克网盘',
        baseUrl: 'https://pan.quark.cn',
        rootPaths: <String>[],
      );
      const baidu = CloudSource(
        id: 'baidu-new',
        type: CloudSourceType.baidu,
        name: '百度网盘',
        baseUrl: 'https://pan.baidu.com',
        rootPaths: <String>[],
      );
      await repository.save(quark);
      await repository.save(baidu);
      final controller = CloudResourcesController(
        repository: repository,
        credentialStore: credentials,
      );

      await controller.reloadSourcesAndSnapshot();
      expect(controller.selectedSource?.id, quark.id);

      await controller.reloadSourcesAndSnapshot(preferredSourceId: baidu.id);

      expect(controller.selectedSource?.id, baidu.id);
      controller.dispose();
    });

    test('来源重载失败时保留当前来源和已有媒体快照', () async {
      final credentials = MemoryCloudCredentialStore();
      final storage = _SwitchableCloudSourceStorage();
      final repository = CloudSourceRepository(
        storage: storage,
        credentialStore: credentials,
      );
      const source = CloudSource(
        id: 'stable-source',
        type: CloudSourceType.quark,
        name: '稳定来源',
        baseUrl: 'https://pan.quark.cn',
        rootPaths: <String>['/影视'],
      );
      await repository.save(source);
      final indexRepository = CloudMediaIndexRepository(
        storage: MemoryCloudMediaIndexStorage(),
      );
      await indexRepository.replaceSource(
        source.id,
        <CloudMediaIndexItem>[
          _scopedCloudEpisode(
            source.id,
            'video-id',
            '/影视/剧集/S01E01.mkv',
            '剧集',
          ),
        ],
        const <String, String>{},
        const {},
        const <String>['/影视'],
      );
      final controller = CloudResourcesController(
        repository: repository,
        credentialStore: credentials,
        mediaIndexRepository: indexRepository,
      );
      await controller.reloadSourcesAndSnapshot();
      expect(controller.entries.single.id, 'video-id');
      final previousSeries = controller.mediaLibrarySnapshot.series;
      final previousFilters = controller.mediaLibrarySnapshot.filters
          .map((filter) => filter.id)
          .toList();
      storage.failReads = true;

      await controller.reloadSourcesAndSnapshot(
        preferredSourceId: 'missing-source',
      );

      expect(controller.selectedSource?.id, source.id);
      expect(controller.entries.single.id, 'video-id');
      expect(controller.errorMessage, '网盘来源加载失败，请重试');
      expect(controller.mediaLibrarySnapshot.series, previousSeries);
      expect(controller.mediaLibrarySnapshot.filters.map((filter) => filter.id),
          previousFilters);
      await controller.load();
      expect(controller.mediaLibrarySnapshot.series, previousSeries);
      expect(controller.mediaLibrarySnapshot.filters.map((filter) => filter.id),
          previousFilters);
      controller.dispose();
    });

    test('无扫描重载按最新根目录过滤旧快照且不回退旧资源', () async {
      final credentials = MemoryCloudCredentialStore();
      final sourceRepository = CloudSourceRepository(
        storage: MemoryCloudSourceStorage(),
        credentialStore: credentials,
      );
      const source = CloudSource(
        id: 'scope-source',
        type: CloudSourceType.openList,
        name: '家庭网盘',
        baseUrl: 'https://drive.example.com',
        rootPaths: <String>['/B'],
      );
      await sourceRepository.save(source);
      final indexRepository = CloudMediaIndexRepository(
        storage: MemoryCloudMediaIndexStorage(),
      );
      await indexRepository.replaceSource(
        source.id,
        <CloudMediaIndexItem>[
          _scopedCloudEpisode(
            source.id,
            'old-id',
            '/A/旧剧/S01E01.mkv',
            '旧剧',
          ),
          _scopedCloudEpisode(
            source.id,
            'new-id',
            '/B/新剧/S01E01.mkv',
            '新剧',
          ),
        ],
        const <String, String>{},
        const {},
        const <String>['/A'],
      );
      final controller = CloudResourcesController(
        repository: sourceRepository,
        credentialStore: credentials,
        mediaIndexRepository: indexRepository,
      );

      await controller.reloadSourcesAndSnapshot();

      expect(controller.entries.map((entry) => entry.id), <String>['new-id']);
      expect(
        controller.collection.groups
            .expand((group) => group.videos)
            .map((entry) => entry.id),
        isNot(contains('old-id')),
      );
      expect(controller.scanning, isFalse);
      expect(await indexRepository.getBySource(source.id), hasLength(2));
      controller.dispose();
    });

    test('空根来源重载后不显示旧缓存且不自动扫描', () async {
      final credentials = MemoryCloudCredentialStore();
      final sourceRepository = CloudSourceRepository(
        storage: MemoryCloudSourceStorage(),
        credentialStore: credentials,
      );
      const source = CloudSource(
        id: 'empty-scope-source',
        type: CloudSourceType.quark,
        name: '夸克网盘',
        baseUrl: 'https://pan.quark.cn',
        rootPaths: <String>[],
      );
      await sourceRepository.save(source);
      final indexRepository = CloudMediaIndexRepository(
        storage: MemoryCloudMediaIndexStorage(),
      );
      await indexRepository.replaceSource(
        source.id,
        <CloudMediaIndexItem>[
          _scopedCloudEpisode(
            source.id,
            'old-id',
            '/A/旧剧/S01E01.mkv',
            '旧剧',
          ),
        ],
        const <String, String>{},
        const {},
        const <String>['/A'],
      );
      final controller = CloudResourcesController(
        repository: sourceRepository,
        credentialStore: credentials,
        mediaIndexRepository: indexRepository,
      );

      await controller.reloadSourcesAndSnapshot();

      expect(controller.entries, isEmpty);
      expect(controller.works, isEmpty);
      expect(controller.collection.groups, isEmpty);
      expect(controller.scanning, isFalse);
      controller.dispose();
    });

    test('作品级索引生成季度卡且修改刮削名称同步同作品季度', () async {
      final workCoordinator = _RecordingWorkTmdbCoordinator();
      final fixture = await _Fixture.create(
        sources: const <CloudSource>[
          CloudSource(
            id: 'source-work',
            type: CloudSourceType.quark,
            name: '作品媒体库',
            baseUrl: 'https://pan.quark.cn',
            rootPaths: <String>['/影视'],
            rootRefs: <CloudRemoteRef>[
              CloudRemoteRef(id: 'root-fid', path: '/影视'),
            ],
          ),
        ],
        clients: <String, _FakeCloudClient>{
          'source-work': _FakeCloudClient(
            entriesById: <String, List<CloudFileEntry>>{
              'root-fid': const <CloudFileEntry>[
                CloudFileEntry(
                  id: 'work-fid',
                  remotePath: '/影视/规范剧名',
                  name: '规范剧名',
                  size: 0,
                  modifiedAt: null,
                  isDirectory: true,
                ),
              ],
              'work-fid': <CloudFileEntry>[
                for (var season = 1; season <= 3; season++)
                  CloudFileEntry(
                    id: 'season-$season',
                    remotePath: '/影视/规范剧名/第$season季',
                    name: '第$season季',
                    size: 0,
                    modifiedAt: null,
                    isDirectory: true,
                  ),
              ],
              for (var season = 1; season <= 3; season++)
                'season-$season': <CloudFileEntry>[
                  CloudFileEntry(
                    id: 's${season}e1',
                    remotePath: '/影视/规范剧名/第$season季/01.mkv',
                    name: '01.mkv',
                    size: 200,
                    modifiedAt: null,
                    isDirectory: false,
                  ),
                ],
            },
          ),
        },
        workTmdbCoordinator: workCoordinator,
        minRecognizedVideoSizeBytesProvider: () => 100,
      );

      await fixture.load();
      await Future<void>.delayed(Duration.zero);

      expect(
        fixture.controller.collection.groups.map((group) => group.displayName),
        <String>[
          '规范剧名 第 1 季',
          '规范剧名 第 2 季',
          '规范剧名 第 3 季',
        ],
      );
      final thirdSeason = fixture.controller.collection.groups.last;
      await fixture.controller.saveScrapeTitle(thirdSeason, '修正剧名');
      expect(
        fixture.controller.collection.groups.every(
          (group) => group.displayName.startsWith('修正剧名'),
        ),
        isTrue,
      );
      expect(
        fixture.controller.detailsFor(thirdSeason.videos.single).remoteName,
        '01.mkv',
      );
      expect(
        fixture.controller.detailsFor(thirdSeason.videos.single).remotePath,
        '/影视/规范剧名/第3季/01.mkv',
      );
      fixture.controller.dispose();
    });

    test('OpenList 缺少媒体根目录时直接引导编辑来源，不发扫描或刮削请求', () async {
      final fixture = await _Fixture.create(
        sources: const [
          CloudSource(
            id: 'empty-openlist',
            type: CloudSourceType.openList,
            name: '家庭网盘',
            baseUrl: 'https://drive.example.invalid',
            rootPaths: [],
          ),
        ],
        clients: {},
      );
      addTearDown(fixture.controller.dispose);
      await fixture.load();
      expect(fixture.controller.scanning, isFalse);
      expect(fixture.controller.scanRecoveryLabel, '编辑来源');
      expect(fixture.controller.errorMessage, contains('选择视频所在目录并保存'));
      expect(fixture.controller.errorMessage, isNot(contains('TMDB')));
    });

    test('只显示已启用来源且递归扫描配置根目录', () async {
      final fixture = await _Fixture.create(
        sources: const <CloudSource>[
          CloudSource(
            id: 'quark-enabled',
            type: CloudSourceType.quark,
            name: '夸克媒体库',
            baseUrl: 'https://pan.quark.cn',
            rootPaths: <String>['/影视'],
            rootRefs: <CloudRemoteRef>[
              CloudRemoteRef(id: 'root-fid', path: '/影视'),
            ],
          ),
          CloudSource(
            id: 'openlist-disabled',
            type: CloudSourceType.openList,
            name: '已停用',
            baseUrl: 'https://drive.example.invalid',
            rootPaths: <String>['/'],
            enabled: false,
          ),
        ],
        clients: <String, _FakeCloudClient>{
          'quark-enabled': _FakeCloudClient(
            entriesById: <String, List<CloudFileEntry>>{
              'root-fid': const <CloudFileEntry>[
                CloudFileEntry(
                  id: 'child-fid',
                  remotePath: '/影视/动漫',
                  name: '动漫',
                  size: 0,
                  modifiedAt: null,
                  isDirectory: true,
                ),
              ],
            },
          ),
        },
      );

      await fixture.load();

      expect(
        fixture.controller.sources.map((source) => source.id),
        <String>['quark-enabled'],
      );
      expect(
        fixture.clients['quark-enabled']!.listed.map((item) => item.id),
        <String>['root-fid', 'child-fid'],
      );
      expect(fixture.controller.entries, isEmpty);
      fixture.controller.dispose();
    });

    for (final useWorks in [true, false]) {
      test('混合挂载只为本次刷新的网盘安排自动刮削，作品级=$useWorks', () async {
        const source = CloudSource(
          id: 'mixed',
          type: CloudSourceType.openList,
          name: '家庭媒体库',
          baseUrl: 'https://drive.example.com',
          rootPaths: ['/电影', '/其他'],
          openList115Roots: ['/电影'],
        );
        CloudFileEntry video(String path) => CloudFileEntry(
              id: path,
              remotePath: path,
              name: path.split('/').last,
              size: 2048,
              modifiedAt: null,
              isDirectory: false,
            );
        final client = _FakeCloudClient(entriesById: {
          '/电影': [video('/电影/春天.mkv')],
          '/其他': [video('/其他/夏天.mkv')],
        });
        final works = useWorks ? _RecordingWorkTmdbCoordinator() : null;
        final files = _RecordingTmdbCoordinator();
        final fixture = await _Fixture.create(
          sources: [source],
          clients: {source.id: client},
          workTmdbCoordinator: works,
          tmdbCoordinator: files,
        );
        final controller = fixture.controller;
        addTearDown(controller.dispose);
        await fixture.load();
        client.entriesById['/电影']!.add(video('/电影/秋天.mkv'));
        await controller.refreshWithResult(provider: '115');
        expect(controller.entries, hasLength(3));
        final paths = works != null
            ? works.lastTree!.works.map((work) => work.root.remotePath)
            : files.contexts.last.entries.map((entry) => entry.remotePath);
        expect(paths, unorderedEquals(['/电影/春天.mkv', '/电影/秋天.mkv']));
      });
    }

    test('关闭自动扫描时先显示快照且手动刷新仍扫描', () async {
      const source = CloudSource(
        id: 'quark-snapshot',
        type: CloudSourceType.quark,
        name: '夸克缓存媒体库',
        baseUrl: 'https://pan.quark.cn',
        rootPaths: <String>['/影视'],
        rootRefs: <CloudRemoteRef>[
          CloudRemoteRef(id: 'root-fid', path: '/影视'),
        ],
      );
      final client = _FakeCloudClient();
      final fixture = await _Fixture.create(
        sources: const <CloudSource>[source],
        clients: <String, _FakeCloudClient>{source.id: client},
        indexedItems: const <CloudMediaIndexItem>[
          CloudMediaIndexItem(
            sourceId: 'quark-snapshot',
            remoteId: 'cached-video',
            remotePath: '/影视/缓存电影.mkv',
            name: '缓存电影.mkv',
            size: 1024,
            modifiedAt: null,
            seriesName: '缓存电影',
            mediaType: CloudMediaType.movie,
          ),
        ],
      );

      var classificationChanges = 0;
      fixture.controller.classificationInputsChanged.addListener(() {
        classificationChanges++;
      });
      await fixture.controller.load(startScan: false);

      expect(classificationChanges, 0);
      expect(fixture.controller.entries.single.id, 'cached-video');
      expect(client.listed, isEmpty);

      await fixture.controller.refresh();

      expect(client.listed, isNotEmpty);
      expect(classificationChanges, 1);
      await fixture.controller.refresh();
      expect(classificationChanges, 1);
      fixture.controller.dispose();
    });

    group('手动刷新结果', () {
      const source = CloudSource(
        id: 'manual-refresh',
        type: CloudSourceType.openList,
        name: '测试网盘',
        baseUrl: 'https://drive.example.invalid',
        rootPaths: ['/影视'],
      );
      late _Fixture fixture;
      late CloudResourcesController controller;
      late _FailingCloudMediaIndexStorage storage;

      setUp(() async {
        storage = _FailingCloudMediaIndexStorage();
        fixture = await _Fixture.create(
          sources: const [source],
          clients: {source.id: _FakeCloudClient()},
          indexStorage: storage,
        );
        controller = fixture.controller;
        addTearDown(controller.dispose);
        await fixture.load();
        expect(controller.lastScanResult?.scanned, 1);
      });

      test('只返回本轮变更，重复点击不会加入已有扫描或重启扫描', () async {
        final client = _DelayedCloudClient();
        fixture.clients[source.id] = client;
        final active = controller.refreshWithResult();
        final duplicate = controller.refreshWithResult();
        client.complete(const [
          CloudFileEntry(
            id: 'new-video',
            remotePath: '/影视/新电影.mkv',
            name: '新电影.mkv',
            size: 1024,
            modifiedAt: null,
            isDirectory: false,
          ),
        ]);

        final result = await active;
        expect(result?.changes.single.kind, CloudMediaIndexChangeKind.added);
        expect(await duplicate, isNull);
        expect(client.listed, hasLength(1));
        expect((await controller.refreshWithResult())?.changes, isEmpty);
      });

      test('索引读取异常时保留错误提示，不返回上次成功结果', () async {
        storage.failReads = true;
        expect(await controller.refreshWithResult(), isNull);
        expect(controller.errorMessage, '网盘媒体扫描失败，已保留上次索引');
      });

      test('取消后不返回上次成功结果', () async {
        final active = controller.refreshWithResult();
        controller.stopScan();
        expect(await active, isNull);
        expect(controller.scanning, isFalse);
      });

      test('扫描收尾时切换来源不会返回旧来源结果', () async {
        final client = _DelayedCloseCloudClient();
        fixture.clients[source.id] = client;
        final active = controller.refreshWithResult();
        await client.closing.future;
        await controller.selectSource(null);
        client.release.complete();
        expect(await active, isNull);
        expect(controller.selectedSource, isNull);
      });
    });

    test('多根目录全部递归扫描且不显示虚拟根页', () async {
      final client = _FakeCloudClient();
      final fixture = await _Fixture.create(
        sources: const <CloudSource>[
          CloudSource(
            id: 'openlist-multiple',
            type: CloudSourceType.openList,
            name: '家庭网盘',
            baseUrl: 'https://drive.example.invalid',
            rootPaths: <String>['/动漫', '/电影'],
            rootRefs: <CloudRemoteRef>[
              CloudRemoteRef(id: '/动漫', path: '/动漫'),
              CloudRemoteRef(id: '/电影', path: '/电影'),
            ],
          ),
        ],
        clients: <String, _FakeCloudClient>{'openlist-multiple': client},
      );

      await fixture.load();

      expect(fixture.controller.entries, isEmpty);
      expect(
        client.listed.map((item) => item.id),
        <String>['/动漫', '/电影'],
      );
      fixture.controller.dispose();
    });

    test('递归结果只显示视频且搜索覆盖全部目录', () async {
      final client = _FakeCloudClient(
        entriesById: <String, List<CloudFileEntry>>{
          'root-fid': <CloudFileEntry>[
            const CloudFileEntry(
              id: 'child-fid',
              remotePath: '/影视/动漫',
              name: '动漫',
              size: 0,
              modifiedAt: null,
              isDirectory: true,
            ),
            CloudFileEntry(
              id: 'movie-fid',
              remotePath: '/影视/剧场版.mkv',
              name: '剧场版.mkv',
              size: 1024,
              modifiedAt: DateTime(2026, 7, 19),
              isDirectory: false,
            ),
            const CloudFileEntry(
              id: 'subtitle-fid',
              remotePath: '/影视/剧场版.ass',
              name: '剧场版.ass',
              size: 100,
              modifiedAt: null,
              isDirectory: false,
            ),
          ],
          'child-fid': const <CloudFileEntry>[
            CloudFileEntry(
              id: 'episode-fid',
              remotePath: '/影视/动漫/第01集.mkv',
              name: '第01集.mkv',
              size: 2048,
              modifiedAt: null,
              isDirectory: false,
            ),
          ],
        },
      );
      final fixture = await _Fixture.create(
        sources: const <CloudSource>[
          CloudSource(
            id: 'quark-navigation',
            type: CloudSourceType.quark,
            name: '夸克媒体库',
            baseUrl: 'https://pan.quark.cn',
            rootPaths: <String>['/影视'],
            rootRefs: <CloudRemoteRef>[
              CloudRemoteRef(id: 'root-fid', path: '/影视'),
            ],
          ),
        ],
        clients: <String, _FakeCloudClient>{'quark-navigation': client},
      );
      await fixture.load();

      expect(
        fixture.controller.visibleEntries.map((entry) => entry.name),
        containsAll(<String>['剧场版.mkv', '第01集.mkv']),
      );
      fixture.controller.setQuery('剧场版');
      expect(fixture.controller.visibleEntries.single.name, '剧场版.mkv');
      fixture.controller.setQuery('');
      final movie = fixture.controller.entries.singleWhere(
        (entry) => entry.id == 'movie-fid',
      );
      expect(fixture.controller.subtitleFor(movie)?.id, 'subtitle-fid');
      fixture.controller.dispose();
    });

    test('慢响应不会覆盖新来源', () async {
      final slowClient = _DelayedCloudClient();
      final fastClient = _FakeCloudClient(
        entriesById: <String, List<CloudFileEntry>>{
          'fast-root': const <CloudFileEntry>[
            CloudFileEntry(
              id: 'new-video',
              remotePath: '/新电影.mkv',
              name: '新电影.mkv',
              size: 100,
              modifiedAt: null,
              isDirectory: false,
            ),
          ],
        },
      );
      final fixture = await _Fixture.create(
        sources: const <CloudSource>[
          CloudSource(
            id: 'fast',
            type: CloudSourceType.openList,
            name: '快来源',
            baseUrl: 'https://fast.example.invalid',
            rootPaths: <String>['/'],
            rootRefs: <CloudRemoteRef>[
              CloudRemoteRef(id: 'fast-root', path: '/'),
            ],
          ),
          CloudSource(
            id: 'slow',
            type: CloudSourceType.quark,
            name: '慢来源',
            baseUrl: 'https://pan.quark.cn',
            rootPaths: <String>['/慢'],
            rootRefs: <CloudRemoteRef>[
              CloudRemoteRef(id: 'slow-root', path: '/慢'),
            ],
          ),
        ],
        clients: <String, _FakeCloudClient>{
          'fast': fastClient,
          'slow': slowClient,
        },
      );
      await fixture.load();

      final oldRequest = fixture.controller.selectSource('slow');
      await fixture.controller.selectSource('fast');
      slowClient.complete(const <CloudFileEntry>[
        CloudFileEntry(
          id: 'old-video',
          remotePath: '/慢/旧电影.mkv',
          name: '旧电影.mkv',
          size: 100,
          modifiedAt: null,
          isDirectory: false,
        ),
      ]);
      await oldRequest;
      await fixture.controller.scanCompletion;

      expect(fixture.controller.selectedSource?.id, 'fast');
      expect(fixture.controller.entries.single.name, '新电影.mkv');
      fixture.controller.dispose();
    });

    test('TMDB 调度使用来源级完整视频上下文', () async {
      final coordinator = _RecordingTmdbCoordinator();
      final client = _FakeCloudClient(
        entriesById: <String, List<CloudFileEntry>>{
          'root-fid': const <CloudFileEntry>[
            CloudFileEntry(
              id: 'folder-fid',
              remotePath: '/影视/剧集',
              name: '剧集',
              size: 0,
              modifiedAt: null,
              isDirectory: true,
            ),
            CloudFileEntry(
              id: 'movie-fid',
              remotePath: '/影视/电影.mkv',
              name: '电影.mkv',
              size: 100,
              modifiedAt: null,
              isDirectory: false,
            ),
          ],
          'folder-fid': const <CloudFileEntry>[
            CloudFileEntry(
              id: 'season-fid',
              remotePath: '/影视/剧集/第一季',
              name: '第一季',
              size: 0,
              modifiedAt: null,
              isDirectory: true,
            ),
          ],
        },
      );
      final fixture = await _Fixture.create(
        sources: const <CloudSource>[
          CloudSource(
            id: 'source-a',
            type: CloudSourceType.quark,
            name: '夸克媒体库',
            baseUrl: 'https://pan.quark.cn',
            rootPaths: <String>['/影视'],
            rootRefs: <CloudRemoteRef>[
              CloudRemoteRef(id: 'root-fid', path: '/影视'),
            ],
          ),
        ],
        clients: <String, _FakeCloudClient>{'source-a': client},
        tmdbCoordinator: coordinator,
      );

      await fixture.load();
      expect(coordinator.contexts.last.isConfiguredRoot, isTrue);
      expect(
        coordinator.contexts.last.directory,
        const CloudRemoteRef(id: 'library:source-a', path: '/'),
      );
      expect(
        coordinator.contexts.last.entries.map((entry) => entry.id),
        <String>['movie-fid'],
      );
      fixture.controller.dispose();
    });

    test('TMDB 失败不改写目录错误且视频仍可播放', () async {
      final fixture = await _Fixture.create(
        sources: const <CloudSource>[
          CloudSource(
            id: 'source-a',
            type: CloudSourceType.quark,
            name: '夸克媒体库',
            baseUrl: 'https://pan.quark.cn',
            rootPaths: <String>['/影视'],
            rootRefs: <CloudRemoteRef>[
              CloudRemoteRef(id: 'root-fid', path: '/影视'),
            ],
          ),
        ],
        clients: <String, _FakeCloudClient>{
          'source-a': _FakeCloudClient(
            entriesById: <String, List<CloudFileEntry>>{
              'root-fid': const <CloudFileEntry>[
                CloudFileEntry(
                  id: 'video-fid',
                  remotePath: '/影视/电影.mkv',
                  name: '电影.mkv',
                  size: 100,
                  modifiedAt: null,
                  isDirectory: false,
                ),
              ],
            },
          ),
        },
        tmdbCoordinator: _FailingTmdbCoordinator(),
      );

      await fixture.load();
      await Future<void>.delayed(Duration.zero);

      expect(fixture.controller.errorMessage, isNull);
      expect(fixture.controller.visibleEntries.single.name, '电影.mkv');
      fixture.controller.dispose();
    });

    test('修改显示剧名不改变视频远程引用', () async {
      final coordinator = _RecordingTmdbCoordinator();
      final client = _FakeCloudClient(
        entriesById: <String, List<CloudFileEntry>>{
          'root-fid': const <CloudFileEntry>[
            CloudFileEntry(
              id: 'video-fid',
              remotePath: '/影视/原剧名.S01E01.mkv',
              name: '原剧名.S01E01.mkv',
              size: 100,
              modifiedAt: null,
              isDirectory: false,
            ),
          ],
        },
      );
      final fixture = await _Fixture.create(
        sources: const <CloudSource>[
          CloudSource(
            id: 'source-a',
            type: CloudSourceType.quark,
            name: '夸克媒体库',
            baseUrl: 'https://pan.quark.cn',
            rootPaths: <String>['/影视'],
            rootRefs: <CloudRemoteRef>[
              CloudRemoteRef(id: 'root-fid', path: '/影视'),
            ],
          ),
        ],
        clients: <String, _FakeCloudClient>{'source-a': client},
        tmdbCoordinator: coordinator,
      );
      await fixture.load();
      final video = fixture.controller.entries.single;

      await fixture.controller.saveCustomTitle(video, '新剧名');

      expect(fixture.controller.tmdbTargetFor(video).remote.id, 'video-fid');
      expect(
        fixture.controller.tmdbTargetFor(video).remote.path,
        '/影视/原剧名.S01E01.mkv',
      );
      expect(
        client.listed,
        <CloudRemoteRef>[
          const CloudRemoteRef(id: 'root-fid', path: '/影视'),
        ],
      );
      fixture.controller.dispose();
    });

    test('生成结构化草稿并透传显式搜索和候选选择', () async {
      final coordinator = _RecordingTmdbCoordinator();
      final client = _FakeCloudClient(
        entriesById: <String, List<CloudFileEntry>>{
          'root-fid': const <CloudFileEntry>[
            CloudFileEntry(
              id: 'episode-fid',
              remotePath: '/影视/Alice in Borderland S01E01.mkv',
              name: 'Alice in Borderland S01E01.mkv',
              size: 100,
              modifiedAt: null,
              isDirectory: false,
            ),
          ],
        },
      );
      final fixture = await _Fixture.create(
        sources: const <CloudSource>[
          CloudSource(
            id: 'source-a',
            type: CloudSourceType.quark,
            name: '夸克媒体库',
            baseUrl: 'https://pan.quark.cn',
            rootPaths: <String>['/影视'],
            rootRefs: <CloudRemoteRef>[
              CloudRemoteRef(id: 'root-fid', path: '/影视'),
            ],
          ),
        ],
        clients: <String, _FakeCloudClient>{'source-a': client},
        tmdbCoordinator: coordinator,
      );
      await fixture.load();
      final episode = fixture.controller.entries.single;
      await fixture.controller.saveCustomTitle(episode, '弥留之国的爱丽丝');

      final draft = fixture.controller.tmdbDraftFor(episode);
      expect(draft.searchTitle, '弥留之国的爱丽丝');
      expect(draft.seasonNumber, 1);
      expect(draft.episodeNumber, 1);

      const request = CloudResourceTmdbSearchRequest(
        queryTitle: 'Alice in Borderland',
        queryYear: 2020,
        mediaTypeMode: TmdbMediaTypeMode.tv,
        options: TmdbScrapeOptions.defaults(),
      );
      await fixture.controller.searchTmdb(episode, request);
      expect(coordinator.searchRequest, same(request));

      final candidate = TmdbRankedCandidate(
        metadata: TmdbMetadata(
          id: 42,
          mediaType: TmdbMediaType.tv,
          title: '弥留之国的爱丽丝',
          language: 'zh-CN',
          matchedAt: _matchedAt,
          matchConfidence: 1,
        ),
        score: 1,
        titleMatched: true,
        yearMatched: true,
        typeMatched: true,
      );
      await fixture.controller.applyTmdbCandidate(
        episode,
        candidate,
        options: const TmdbScrapeOptions.defaults(),
      );
      expect(coordinator.appliedCandidate, same(candidate));
      fixture.controller.dispose();
    });

    test('纯集数视频使用索引剧名和季度生成 TMDB 草稿', () async {
      final fixture = await _Fixture.create(
        sources: const <CloudSource>[
          CloudSource(
            id: 'source-folder-season',
            type: CloudSourceType.quark,
            name: '夸克媒体库',
            baseUrl: 'https://pan.quark.cn',
            rootPaths: <String>['/影视'],
            rootRefs: <CloudRemoteRef>[
              CloudRemoteRef(id: 'root-fid', path: '/影视'),
            ],
          ),
        ],
        clients: <String, _FakeCloudClient>{
          'source-folder-season': _FakeCloudClient(
            entriesById: <String, List<CloudFileEntry>>{
              'root-fid': const <CloudFileEntry>[
                CloudFileEntry(
                  id: 'show-fid',
                  remotePath: '/影视/三体',
                  name: '三体',
                  size: 0,
                  modifiedAt: null,
                  isDirectory: true,
                ),
              ],
              'show-fid': const <CloudFileEntry>[
                CloudFileEntry(
                  id: 'season-fid',
                  remotePath: '/影视/三体/第二季',
                  name: '第二季',
                  size: 0,
                  modifiedAt: null,
                  isDirectory: true,
                ),
              ],
              'season-fid': const <CloudFileEntry>[
                CloudFileEntry(
                  id: 'episode-fid',
                  remotePath: '/影视/三体/第二季/01.mkv',
                  name: '01.mkv',
                  size: 100,
                  modifiedAt: null,
                  isDirectory: false,
                ),
              ],
            },
          ),
        },
      );
      await fixture.load();
      final episode = fixture.controller.entries.single;

      final draft = fixture.controller.tmdbDraftFor(episode);
      final target = fixture.controller.tmdbTargetFor(episode);

      expect(draft.searchTitle, '三体');
      expect(draft.seasonNumber, 2);
      expect(draft.episodeNumber, 1);
      expect(draft.mediaTypeMode, TmdbMediaTypeMode.tv);
      expect(target.matchingTitle, '三体');
      expect(target.matchingSeasonNumber, 2);
      expect(target.matchingEpisodeNumber, 1);
      expect(target.displayName, '01.mkv');
      fixture.controller.dispose();
    });

    test('手动匹配会传入当前完整目录并保留每集文件大小', () async {
      final coordinator = _RecordingTmdbCoordinator();
      final fixture = await _Fixture.create(
        sources: const <CloudSource>[
          CloudSource(
            id: 'source-a',
            type: CloudSourceType.quark,
            name: '夸克媒体库',
            baseUrl: 'https://pan.quark.cn',
            rootPaths: <String>['/影视'],
            rootRefs: <CloudRemoteRef>[
              CloudRemoteRef(id: 'root-fid', path: '/影视'),
            ],
          ),
        ],
        clients: <String, _FakeCloudClient>{
          'source-a': _FakeCloudClient(
            entriesById: <String, List<CloudFileEntry>>{
              'root-fid': <CloudFileEntry>[
                for (var episode = 1; episode <= 4; episode++)
                  CloudFileEntry(
                    id: 'episode-$episode',
                    remotePath:
                        '/影视/Show.S01E${episode.toString().padLeft(2, '0')}.mkv',
                    name: 'Show.S01E${episode.toString().padLeft(2, '0')}.mkv',
                    size: 1000 + episode,
                    modifiedAt: null,
                    isDirectory: false,
                  ),
              ],
            },
          ),
        },
        tmdbCoordinator: coordinator,
      );
      await fixture.load();
      fixture.controller.setQuery('S01E01');
      final first = fixture.controller.entries.first;
      final candidate = TmdbRankedCandidate(
        metadata: TmdbMetadata(
          id: 42,
          mediaType: TmdbMediaType.tv,
          title: '回魂计',
          language: 'zh-CN',
          matchedAt: _matchedAt,
          matchConfidence: 1,
        ),
        score: 1,
        titleMatched: true,
        yearMatched: false,
        typeMatched: true,
      );

      final outcome = await fixture.controller.applyTmdbCandidate(
        first,
        candidate,
        options: const TmdbScrapeOptions.defaults(),
      );

      expect(outcome.seriesPropagation.eligible, isTrue);
      expect(outcome.seriesPropagation.propagatedCount, 3);
      expect(
        coordinator.propagationCandidates.map((target) => target.remote.id),
        <String>['episode-1', 'episode-2', 'episode-3', 'episode-4'],
      );
      expect(
        coordinator.propagationCandidates
            .every((target) => target.size != null),
        isTrue,
      );
      fixture.controller.dispose();
    });

    test('作品集合和来源刮削候选动态遵守网盘识别大小', () async {
      var minSizeBytes = 100;
      final fixture = await _Fixture.create(
        sources: const <CloudSource>[
          CloudSource(
            id: 'source-a',
            type: CloudSourceType.quark,
            name: '夸克媒体库',
            baseUrl: 'https://pan.quark.cn',
            rootPaths: <String>['/影视'],
            rootRefs: <CloudRemoteRef>[
              CloudRemoteRef(id: 'root-fid', path: '/影视'),
            ],
          ),
        ],
        clients: <String, _FakeCloudClient>{
          'source-a': _FakeCloudClient(
            entriesById: const <String, List<CloudFileEntry>>{
              'root-fid': <CloudFileEntry>[
                CloudFileEntry(
                  id: 'folder',
                  remotePath: '/影视/子目录',
                  name: '子目录',
                  size: 0,
                  modifiedAt: null,
                  isDirectory: true,
                ),
                CloudFileEntry(
                  id: 'boundary',
                  remotePath: '/影视/边界.mkv',
                  name: '边界.mkv',
                  size: 100,
                  modifiedAt: null,
                  isDirectory: false,
                ),
                CloudFileEntry(
                  id: 'large',
                  remotePath: '/影视/正片.mkv',
                  name: '正片.mkv',
                  size: 101,
                  modifiedAt: null,
                  isDirectory: false,
                ),
                CloudFileEntry(
                  id: 'subtitle',
                  remotePath: '/影视/正片.ass',
                  name: '正片.ass',
                  size: 10,
                  modifiedAt: null,
                  isDirectory: false,
                ),
              ],
            },
          ),
        },
        minRecognizedVideoSizeBytesProvider: () => minSizeBytes,
      );
      await fixture.load();

      expect(fixture.controller.collection.folders, isEmpty);
      expect(
        fixture.controller.collection.groups.single.anchor.id,
        'large',
      );
      expect(
        fixture.controller.tmdbEntriesForSelectedSource
            .map((entry) => entry.id),
        <String>['large'],
      );

      minSizeBytes = 101;
      expect(fixture.controller.collection.groups, isEmpty);
      expect(
        fixture.controller.tmdbEntriesForSelectedSource
            .map((entry) => entry.id),
        isEmpty,
      );
      fixture.controller.dispose();
    });

    test('自动批量整理继续处理单项失败并汇总全部结果', () async {
      final coordinator = _AutoOrganizeTmdbCoordinator();
      final client = _FakeCloudClient(
        entriesById: <String, List<CloudFileEntry>>{
          'root-fid': const <CloudFileEntry>[
            CloudFileEntry(
              id: 'matched',
              remotePath: '/影视/匹配.mkv',
              name: '匹配.mkv',
              size: 100,
              modifiedAt: null,
              isDirectory: false,
            ),
            CloudFileEntry(
              id: 'pending',
              remotePath: '/影视/待确认.mkv',
              name: '待确认.mkv',
              size: 100,
              modifiedAt: null,
              isDirectory: false,
            ),
            CloudFileEntry(
              id: 'empty',
              remotePath: '/影视/无结果.mkv',
              name: '无结果.mkv',
              size: 100,
              modifiedAt: null,
              isDirectory: false,
            ),
            CloudFileEntry(
              id: 'failed',
              remotePath: '/影视/失败.mkv',
              name: '失败.mkv',
              size: 100,
              modifiedAt: null,
              isDirectory: false,
            ),
          ],
        },
      );
      final fixture = await _Fixture.create(
        sources: const <CloudSource>[
          CloudSource(
            id: 'source-a',
            type: CloudSourceType.quark,
            name: '夸克媒体库',
            baseUrl: 'https://pan.quark.cn',
            rootPaths: <String>['/影视'],
            rootRefs: <CloudRemoteRef>[
              CloudRemoteRef(id: 'root-fid', path: '/影视'),
            ],
          ),
        ],
        clients: <String, _FakeCloudClient>{'source-a': client},
        tmdbCoordinator: coordinator,
      );
      await fixture.load();
      final progress = <CloudResourceAutoOrganizeProgress>[];

      final summary = await fixture.controller.autoOrganizeSelectedSource(
        onProgress: progress.add,
      );

      expect(summary.matched, 1);
      expect(summary.pending, 1);
      expect(summary.noResult, 1);
      expect(summary.failed, 1);
      expect(summary.skipped, 0);
      expect(progress.last.phase, CloudResourceAutoOrganizePhase.scraping);
      expect(progress.last.completedTargets, 4);
      expect(progress.last.totalTargets, 4);
      expect(client.closeCount, 2);
      fixture.controller.dispose();
    });

    test('自动整理在套用规则前跳过冲突、人工标题及含已匹配文件的目录', () async {
      const source = CloudSource(
        id: 'source-a',
        type: CloudSourceType.quark,
        name: '网盘',
        baseUrl: 'https://pan.quark.cn',
        rootPaths: ['/影视'],
        rootRefs: [CloudRemoteRef(id: 'root', path: '/影视')],
      );
      CloudFileEntry file(String id, String path, {bool directory = false}) =>
          CloudFileEntry(
            id: id,
            remotePath: path,
            name: path.split('/').last,
            size: 1000,
            modifiedAt: null,
            isDirectory: directory,
          );
      final coordinator = _RuleApplyingAutoOrganizeTmdbCoordinator();
      final named = CloudResourceTmdbRecord.unchecked(
        sourceId: source.id,
        remoteId: 'named',
        remotePath: '/影视/人工.mkv',
        displayName: '旧名.mkv',
        resourceKind: CloudResourceKind.standaloneVideo,
        checkedAt: _matchedAt,
        customTitle: '手动命名',
      );
      final conflict = CloudResourceTmdbRecord.matched(
        sourceId: source.id,
        remoteId: 'conflict',
        remotePath: '/影视/冲突.mkv',
        displayName: '冲突.mkv',
        resourceKind: CloudResourceKind.standaloneVideo,
        metadata: _autoCandidate,
        checkedAt: _matchedAt,
      ).asConflict(_matchedAt);
      coordinator.protectedRecords.addAll([named, conflict]);
      const episode = '/影视/系列/S01E01.mkv';
      final fixture = await _Fixture.create(
        sources: [source],
        clients: {
          source.id: _FakeCloudClient(entriesById: {
            'root': [
              file('named', '/影视/人工.mkv'),
              file('conflict', '/影视/冲突.mkv'),
              file('folder', '/影视/系列', directory: true),
              file('inherited', '/影视/新剧.S01E01.mkv'),
            ],
            'folder': [file('episode', episode)],
          }),
        },
        indexedItems: [
          _scopedCloudEpisode(source.id, 'episode', episode, '系列')
              .copyWith(tmdbId: 100),
        ],
        tmdbCoordinator: coordinator,
      );
      addTearDown(fixture.controller.dispose);
      await fixture.load();
      final summary = await fixture.controller.autoOrganizeSelectedSource();
      expect(summary.skipped, 3);
      expect(summary.matched, 1);
      expect(summary.failed, 0);
      expect(coordinator.appliedRuleIds, ['inherited']);
      expect(coordinator.scrapedIds, isEmpty);
    });

    test('自动批量整理优先应用系列规则且命中项不再请求 TMDB', () async {
      final coordinator = _RuleApplyingAutoOrganizeTmdbCoordinator();
      final fixture = await _Fixture.create(
        sources: const <CloudSource>[
          CloudSource(
            id: 'source-a',
            type: CloudSourceType.quark,
            name: '夸克媒体库',
            baseUrl: 'https://pan.quark.cn',
            rootPaths: <String>['/影视'],
            rootRefs: <CloudRemoteRef>[
              CloudRemoteRef(id: 'root-fid', path: '/影视'),
            ],
          ),
        ],
        clients: <String, _FakeCloudClient>{
          'source-a': _FakeCloudClient(
            entriesById: const <String, List<CloudFileEntry>>{
              'root-fid': <CloudFileEntry>[
                CloudFileEntry(
                  id: 'inherited',
                  remotePath: '/影视/Show.S01E06.mkv',
                  name: 'Show.S01E06.mkv',
                  size: 101,
                  modifiedAt: null,
                  isDirectory: false,
                ),
              ],
            },
          ),
        },
        tmdbCoordinator: coordinator,
        autoOrganizer: CloudResourceAutoOrganizer(
          minRecognizedVideoSizeBytesProvider: () => 100,
        ),
      );
      await fixture.load();

      final summary = await fixture.controller.autoOrganizeSelectedSource();

      expect(summary.matched, 1);
      expect(summary.failed, 0);
      expect(coordinator.appliedRuleIds, <String>['inherited']);
      expect(coordinator.scrapedIds, isEmpty);
      fixture.controller.dispose();
    });

    test('自动批量整理跳过已匹配和七天内无结果并重试过期记录', () async {
      final now = DateTime.now();
      final records = <CloudResourceTmdbRecord>[
        CloudResourceTmdbRecord.matched(
          sourceId: 'source-a',
          remoteId: 'cached-matched',
          remotePath: '/影视/已匹配.mkv',
          displayName: '已匹配.mkv',
          resourceKind: CloudResourceKind.standaloneVideo,
          metadata: _autoCandidate,
          checkedAt: now,
        ),
        CloudResourceTmdbRecord.unmatched(
          sourceId: 'source-a',
          remoteId: 'recent-unmatched',
          remotePath: '/影视/近期无结果.mkv',
          displayName: '近期无结果.mkv',
          resourceKind: CloudResourceKind.standaloneVideo,
          checkedAt: now,
        ),
        CloudResourceTmdbRecord.unmatched(
          sourceId: 'source-a',
          remoteId: 'stale-unmatched',
          remotePath: '/影视/过期无结果.mkv',
          displayName: '过期无结果.mkv',
          resourceKind: CloudResourceKind.standaloneVideo,
          checkedAt: now.subtract(const Duration(days: 8)),
        ),
      ];
      final coordinator = _SkippingAutoOrganizeTmdbCoordinator(records);
      final client = _FakeCloudClient(
        entriesById: <String, List<CloudFileEntry>>{
          'root-fid': const <CloudFileEntry>[
            CloudFileEntry(
              id: 'cached-matched',
              remotePath: '/影视/已匹配.mkv',
              name: '已匹配.mkv',
              size: 100,
              modifiedAt: null,
              isDirectory: false,
            ),
            CloudFileEntry(
              id: 'recent-unmatched',
              remotePath: '/影视/近期无结果.mkv',
              name: '近期无结果.mkv',
              size: 100,
              modifiedAt: null,
              isDirectory: false,
            ),
            CloudFileEntry(
              id: 'stale-unmatched',
              remotePath: '/影视/过期无结果.mkv',
              name: '过期无结果.mkv',
              size: 100,
              modifiedAt: null,
              isDirectory: false,
            ),
          ],
        },
      );
      final fixture = await _Fixture.create(
        sources: const <CloudSource>[
          CloudSource(
            id: 'source-a',
            type: CloudSourceType.quark,
            name: '夸克媒体库',
            baseUrl: 'https://pan.quark.cn',
            rootPaths: <String>['/影视'],
            rootRefs: <CloudRemoteRef>[
              CloudRemoteRef(id: 'root-fid', path: '/影视'),
            ],
          ),
        ],
        clients: <String, _FakeCloudClient>{'source-a': client},
        tmdbCoordinator: coordinator,
      );
      await fixture.load();

      final summary = await fixture.controller.autoOrganizeSelectedSource();

      expect(summary.skipped, 2);
      expect(summary.noResult, 1);
      expect(summary.matched, 0);
      expect(summary.pending, 0);
      expect(summary.failed, 0);
      expect(coordinator.scrapedIds, <String>['stale-unmatched']);
      expect(client.closeCount, 2);
      fixture.controller.dispose();
    });

    test('没有 TMDB API Key 时不为自动整理再次读取网盘', () async {
      final coordinator = _RecordingTmdbCoordinator();
      final client = _FakeCloudClient();
      final fixture = await _Fixture.create(
        sources: const <CloudSource>[
          CloudSource(
            id: 'source-a',
            type: CloudSourceType.quark,
            name: '夸克媒体库',
            baseUrl: 'https://pan.quark.cn',
            rootPaths: <String>['/影视'],
            rootRefs: <CloudRemoteRef>[
              CloudRemoteRef(id: 'root-fid', path: '/影视'),
            ],
          ),
        ],
        clients: <String, _FakeCloudClient>{'source-a': client},
        tmdbCoordinator: coordinator,
      );
      await fixture.load();
      final listedBefore = client.listed.length;

      await expectLater(
        fixture.controller.autoOrganizeSelectedSource(),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            contains('请先在设置中填写 TMDB API Key'),
          ),
        ),
      );

      expect(client.listed, hasLength(listedBefore));
      expect(client.closeCount, 1);
      fixture.controller.dispose();
    });

    test('当前目录正在后台刮削时不启动自动整理扫描', () async {
      final coordinator = _BusyAutoOrganizeTmdbCoordinator();
      final client = _FakeCloudClient();
      final fixture = await _Fixture.create(
        sources: const <CloudSource>[
          CloudSource(
            id: 'source-a',
            type: CloudSourceType.quark,
            name: '夸克媒体库',
            baseUrl: 'https://pan.quark.cn',
            rootPaths: <String>['/影视'],
            rootRefs: <CloudRemoteRef>[
              CloudRemoteRef(id: 'root-fid', path: '/影视'),
            ],
          ),
        ],
        clients: <String, _FakeCloudClient>{'source-a': client},
        tmdbCoordinator: coordinator,
      );
      await fixture.load();
      final listedBefore = client.listed.length;

      await expectLater(
        fixture.controller.autoOrganizeSelectedSource(),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            contains('当前目录正在刮削'),
          ),
        ),
      );

      expect(client.listed, hasLength(listedBefore));
      fixture.controller.dispose();
    });

    test('分类快照读取全部启用来源且不访问网盘客户端', () async {
      const sourceA = CloudSource(
        id: 'source-a',
        type: CloudSourceType.quark,
        name: '夸克网盘',
        baseUrl: 'https://pan.quark.cn',
        rootPaths: <String>['/影视'],
      );
      const sourceB = CloudSource(
        id: 'source-b',
        type: CloudSourceType.openList,
        name: 'OpenList',
        baseUrl: 'https://example.com',
        rootPaths: <String>['/影视'],
      );
      final clientA = _FakeCloudClient();
      final clientB = _FakeCloudClient();
      final fixture = await _Fixture.create(
        sources: const <CloudSource>[sourceA, sourceB],
        clients: <String, _FakeCloudClient>{
          sourceA.id: clientA,
          sourceB.id: clientB,
        },
        indexedItems: <CloudMediaIndexItem>[
          _scopedCloudEpisode(
            sourceA.id,
            'a1',
            '/影视/A/S01E01.mkv',
            '作品 A',
          ),
          _scopedCloudEpisode(
            sourceB.id,
            'b1',
            '/影视/B/S01E01.mkv',
            '作品 B',
          ),
        ],
      );

      await fixture.controller.reloadMediaLibrarySnapshot();

      expect(
        fixture.controller.mediaLibrarySnapshot.series
            .map((series) => series.sourceId)
            .toSet(),
        <String>{sourceA.id, sourceB.id},
      );
      expect(clientA.listed, isEmpty);
      expect(clientB.listed, isEmpty);
      fixture.controller.dispose();
    });

    test('分类快照在分组前排除隐藏视频', () async {
      const source = CloudSource(
        id: 'source-hidden',
        type: CloudSourceType.openList,
        name: '隐藏测试',
        baseUrl: 'https://example.com',
        rootPaths: <String>['/影视'],
      );
      final fixture = await _Fixture.create(
        sources: const <CloudSource>[source],
        clients: <String, _FakeCloudClient>{
          source.id: _FakeCloudClient(),
        },
        indexedItems: <CloudMediaIndexItem>[
          _scopedCloudEpisode(
            source.id,
            'e1',
            '/影视/作品/S01E01.mkv',
            '作品',
          ),
          _scopedCloudEpisode(
            source.id,
            'e2',
            '/影视/作品/S01E02.mkv',
            '作品',
          ),
        ],
      );
      await fixture.hiddenVideoRepository.replaceSource(
        source.id,
        const <CloudHiddenVideo>[
          CloudHiddenVideo(
            sourceId: 'source-hidden',
            remoteId: 'e2',
            remotePath: '/影视/作品/S01E02.mkv',
            fileName: 'S01E02.mkv',
          ),
        ],
      );

      await fixture.controller.reloadMediaLibrarySnapshot();

      expect(
        fixture.controller.mediaLibrarySnapshot.series.single.episodes
            .map((episode) => episode.remoteId),
        <String>['e1'],
      );
      fixture.controller.dispose();
    });

    test('分类快照清除已停用或删除来源', () async {
      const sourceA = CloudSource(
        id: 'source-a',
        type: CloudSourceType.quark,
        name: '夸克网盘',
        baseUrl: 'https://pan.quark.cn',
        rootPaths: <String>['/影视'],
      );
      const sourceB = CloudSource(
        id: 'source-b',
        type: CloudSourceType.openList,
        name: 'OpenList',
        baseUrl: 'https://example.com',
        rootPaths: <String>['/影视'],
      );
      final fixture = await _Fixture.create(
        sources: const <CloudSource>[sourceA, sourceB],
        clients: <String, _FakeCloudClient>{
          sourceA.id: _FakeCloudClient(),
          sourceB.id: _FakeCloudClient(),
        },
        indexedItems: <CloudMediaIndexItem>[
          _scopedCloudEpisode(
            sourceA.id,
            'a1',
            '/影视/A/S01E01.mkv',
            '作品 A',
          ),
          _scopedCloudEpisode(
            sourceB.id,
            'b1',
            '/影视/B/S01E01.mkv',
            '作品 B',
          ),
        ],
      );
      await fixture.controller.reloadMediaLibrarySnapshot();

      await fixture.sourceRepository.updateSource(
        sourceA.id,
        (source) => source.copyWith(enabled: false),
      );
      await fixture.controller.load(startScan: false);
      expect(
        fixture.controller.mediaLibrarySnapshot.series
            .map((series) => series.sourceId),
        <String>[sourceB.id],
      );
      expect(
        fixture.controller.mediaLibrarySnapshot.filters
            .map((filter) => filter.id),
        <String>['all', sourceB.id],
      );

      await fixture.sourceRepository.delete(sourceB.id);
      await fixture.controller.reloadMediaLibrarySnapshot();
      expect(fixture.controller.mediaLibrarySnapshot.series, isEmpty);
      expect(
        fixture.controller.mediaLibrarySnapshot.filters
            .map((filter) => filter.id),
        <String>['all'],
      );
      fixture.controller.dispose();
    });

    test('分类快照读取失败时保留该来源上次结果', () async {
      final storage = _FailingCloudMediaIndexStorage();
      const source = CloudSource(
        id: 'source-failing',
        type: CloudSourceType.openList,
        name: '读取失败测试',
        baseUrl: 'https://example.com',
        rootPaths: <String>['/影视'],
      );
      final fixture = await _Fixture.create(
        sources: const <CloudSource>[source],
        clients: <String, _FakeCloudClient>{
          source.id: _FakeCloudClient(),
        },
        indexedItems: <CloudMediaIndexItem>[
          _scopedCloudEpisode(
            source.id,
            'e1',
            '/影视/作品/S01E01.mkv',
            '作品',
          ),
        ],
        indexStorage: storage,
      );
      await fixture.controller.reloadMediaLibrarySnapshot();
      final previous = fixture.controller.mediaLibrarySnapshot.series.single;
      storage.failReads = true;

      await fixture.controller.reloadMediaLibrarySnapshot();

      expect(fixture.controller.mediaLibrarySnapshot.series.single.key,
          previous.key);
      fixture.controller.dispose();
    });

    test('来源改名不会复用正在读取旧标题的分类快照', () async {
      final hidden = _DelayedHiddenVideoRepository();
      final coordinator = _RecordingWorkTmdbCoordinator();
      final fixture = await _HiddenVideoFixture.create(
        hiddenVideoRepository: hidden,
        workTmdbCoordinator: coordinator,
      );
      addTearDown(fixture.controller.dispose);
      await fixture.controller.load(startScan: false);
      await fixture.controller.reloadMediaLibrarySnapshot();
      final previous = fixture.controller.mediaLibrarySnapshot.series.single;
      hidden.delayNextRead = true;
      final oldReload = fixture.controller.reloadMediaLibrarySnapshot();
      await hidden.readStarted.future;

      await fixture.controller.saveScrapeTitle(
        fixture.controller.collection.groups.single,
        '光阴之外',
      );
      hidden.releaseRead.complete();
      await fixture.controller.reloadMediaLibrarySnapshot();
      await oldReload;

      final current = fixture.controller.mediaLibrarySnapshot.series.single;
      expect(current.title, '光阴之外');
      expect(current.title,
          fixture.controller.collection.groups.single.displayName);
      expect(current.key, previous.key);
      expect(current.episodes.map((episode) => episode.stableId),
          previous.episodes.map((episode) => episode.stableId));
    });

    test('当前网盘页与分类快照复用相同成品组', () async {
      final fixture = await _HiddenVideoFixture.create();
      await fixture.controller.load(startScan: false);
      await fixture.controller.reloadMediaLibrarySnapshot();

      final series = fixture.controller.mediaLibrarySnapshot.series.single;
      final group = fixture.controller.collection.groups.single;
      expect(series.key, group.stableKey);
      expect(series.title, group.displayName);
      expect(
        series.episodes.map((episode) => episode.remoteId).whereType<String>(),
        group.videos.map((video) => video.id),
      );
      fixture.controller.dispose();
    });

    test('分类页隐藏网盘剧集后刷新成品快照', () async {
      final fixture = await _HiddenVideoFixture.create();
      await fixture.controller.reloadMediaLibrarySnapshot();
      final episode =
          fixture.controller.mediaLibrarySnapshot.series.single.episodes.last;

      await fixture.controller.hideMediaLibraryEpisodes([episode]);

      expect(
        fixture.controller.mediaLibrarySnapshot.series.single.episodes
            .map((item) => item.remoteId),
        <String>['video-b'],
      );
      expect(
        await fixture.hiddenVideoRepository.getBySource(fixture.source.id),
        hasLength(1),
      );
      fixture.controller.dispose();
    });

    test('分类快照可复用且不响应普通网盘状态通知', () async {
      final fixture = await _HiddenVideoFixture.create();
      var snapshotNotifications = 0;
      fixture.controller.mediaLibrarySnapshotListenable.addListener(() {
        snapshotNotifications++;
      });

      await fixture.controller.ensureMediaLibrarySnapshot();
      await fixture.controller.ensureMediaLibrarySnapshot();
      expect(snapshotNotifications, 1);

      fixture.controller.setQuery('不会触发分类快照更新');
      expect(snapshotNotifications, 1);

      await fixture.controller.reloadMediaLibrarySnapshot();
      expect(snapshotNotifications, 2);
      fixture.controller.dispose();
    });
  });
}

class _SwitchableCloudSourceStorage extends MemoryCloudSourceStorage {
  bool failReads = false;
  bool delayNextFailure = false;
  final readStarted = Completer<void>();
  final releaseFailure = Completer<void>();

  @override
  Future<List<Map<String, dynamic>>> read() async {
    if (delayNextFailure) {
      delayNextFailure = false;
      readStarted.complete();
      await releaseFailure.future;
      throw StateError('延迟来源读取失败');
    }
    if (failReads) throw StateError('read failed');
    return super.read();
  }
}

class _DelayedHiddenVideoRepository extends CloudHiddenVideoRepository {
  _DelayedHiddenVideoRepository()
      : super(storage: MemoryCloudHiddenVideoStorage());

  bool delayNextRead = false;
  bool delayWrite = false;
  final readStarted = Completer<void>();
  final releaseRead = Completer<void>();
  final writeStarted = Completer<void>();
  final releaseWrite = Completer<void>();
  final writeFinished = Completer<void>();

  @override
  Future<List<CloudHiddenVideo>> getBySource(String sourceId) async {
    final records = await super.getBySource(sourceId);
    if (delayNextRead) {
      delayNextRead = false;
      readStarted.complete();
      await releaseRead.future;
    }
    return records;
  }

  @override
  Future<void> replaceSource(
      String sourceId, List<CloudHiddenVideo> records) async {
    if (!writeStarted.isCompleted) writeStarted.complete();
    if (delayWrite) await releaseWrite.future;
    await super.replaceSource(sourceId, records);
    if (!writeFinished.isCompleted) writeFinished.complete();
  }
}

class _FailingCloudMediaIndexStorage extends MemoryCloudMediaIndexStorage {
  bool failReads = false;

  @override
  Future<Map<String, Object?>> read() {
    if (failReads) throw StateError('read failed');
    return super.read();
  }
}

final _matchedAt = DateTime.utc(2026, 7, 19);

CloudMediaIndexItem _scopedCloudEpisode(
  String sourceId,
  String remoteId,
  String remotePath,
  String seriesName, {
  List<String> genres = const <String>[],
}) =>
    CloudMediaIndexItem(
      sourceId: sourceId,
      remoteId: remoteId,
      remotePath: remotePath,
      name: 'S01E01.mkv',
      workKey: '$sourceId|$seriesName',
      workRootId: seriesName,
      workRootPath: remotePath.substring(0, remotePath.lastIndexOf('/')),
      size: 1024,
      modifiedAt: DateTime(2026, 7, 20),
      seriesName: seriesName,
      seasonNumber: 1,
      episodeNumber: 1,
      mediaType: CloudMediaType.episode,
      tmdbGenres: genres,
    );

class _HiddenVideoFixture {
  const _HiddenVideoFixture({
    required this.source,
    required this.sourceRepository,
    required this.credentials,
    required this.indexRepository,
    required this.hiddenVideoRepository,
    required this.controller,
  });

  final CloudSource source;
  final CloudSourceRepository sourceRepository;
  final MemoryCloudCredentialStore credentials;
  final CloudMediaIndexRepository indexRepository;
  final ICloudHiddenVideoRepository hiddenVideoRepository;
  final CloudResourcesController controller;

  static Future<_HiddenVideoFixture> create({
    ICloudHiddenVideoRepository? hiddenVideoRepository,
    CloudSourceStorage? sourceStorage,
    CloudWorkTmdbCoordinator? workTmdbCoordinator,
  }) async {
    final credentials = MemoryCloudCredentialStore();
    final sourceRepository = CloudSourceRepository(
      storage: sourceStorage ?? MemoryCloudSourceStorage(),
      credentialStore: credentials,
    );
    const source = CloudSource(
      id: 'hidden-video-source',
      type: CloudSourceType.openList,
      name: '版本媒体库',
      baseUrl: 'https://drive.example.com',
      rootPaths: <String>['/影视'],
    );
    await sourceRepository.save(source);
    const versionA = CloudFileEntry(
      id: 'video-a',
      remotePath: '/影视/示例电影/示例电影.2160p.mkv',
      name: '示例电影.2160p.mkv',
      size: 2048,
      modifiedAt: null,
      isDirectory: false,
    );
    const versionB = CloudFileEntry(
      id: 'video-b',
      remotePath: '/影视/示例电影/示例电影.1080p.mkv',
      name: '示例电影.1080p.mkv',
      size: 1024,
      modifiedAt: null,
      isDirectory: false,
    );
    const directoryEntries = <String, List<CloudFileEntry>>{
      '/影视': <CloudFileEntry>[
        CloudFileEntry(
          id: 'movie-root',
          remotePath: '/影视/示例电影',
          name: '示例电影',
          size: 0,
          modifiedAt: null,
          isDirectory: true,
        ),
      ],
      '/影视/示例电影': <CloudFileEntry>[versionA, versionB],
    };
    final work = const CloudMediaTreeResolver()
        .resolve(
          sourceId: source.id,
          configuredRoots: const <String>['/影视'],
          directoryEntries: directoryEntries,
          minSizeBytes: 0,
        )
        .works
        .single;
    final indexRepository = CloudMediaIndexRepository(
      storage: MemoryCloudMediaIndexStorage(),
    );
    await indexRepository.replaceSource(
      source.id,
      <CloudMediaIndexItem>[
        for (final entry in const <CloudFileEntry>[versionA, versionB])
          CloudMediaIndexItem(
            sourceId: source.id,
            remoteId: entry.id,
            remotePath: entry.remotePath,
            name: entry.name,
            remoteName: entry.name,
            displayName: entry.name,
            workKey: work.workKey,
            workRootId: work.root.id,
            workRootPath: work.root.remotePath,
            size: entry.size,
            modifiedAt: entry.modifiedAt,
            seriesName: work.displayTitle,
            mediaType: CloudMediaType.movie,
          ),
      ],
      const <String, String>{},
      directoryEntries,
      const <String>['/影视'],
    );
    final effectiveHiddenRepository = hiddenVideoRepository ??
        CloudHiddenVideoRepository(
          storage: MemoryCloudHiddenVideoStorage(),
        );
    late final _HiddenVideoFixture fixture;
    final controller = CloudResourcesController(
      repository: sourceRepository,
      credentialStore: credentials,
      mediaIndexRepository: indexRepository,
      hiddenVideoRepository: effectiveHiddenRepository,
      providerRegistry: CloudProviderRegistry(clientFactories: {
        CloudSourceType.openList: (_, __, ___) =>
            _FakeCloudClient(entriesById: directoryEntries),
      }),
      workTmdbCoordinator:
          workTmdbCoordinator ?? _RecordingWorkTmdbCoordinator(),
      minRecognizedVideoSizeBytesProvider: () => 0,
    );
    fixture = _HiddenVideoFixture(
      source: source,
      sourceRepository: sourceRepository,
      credentials: credentials,
      indexRepository: indexRepository,
      hiddenVideoRepository: effectiveHiddenRepository,
      controller: controller,
    );
    return fixture;
  }

  CloudResourcesController createController() => CloudResourcesController(
        repository: sourceRepository,
        credentialStore: credentials,
        mediaIndexRepository: indexRepository,
        hiddenVideoRepository: hiddenVideoRepository,
        workTmdbCoordinator: _RecordingWorkTmdbCoordinator(),
        minRecognizedVideoSizeBytesProvider: () => 0,
      );
}

class _FailingCloudHiddenVideoStorage extends MemoryCloudHiddenVideoStorage {
  bool failNextWrite = false;

  @override
  Future<void> write(List<Object?> records) {
    if (failNextWrite) {
      failNextWrite = false;
      throw StateError('模拟隐藏记录写入失败');
    }
    return super.write(records);
  }
}

class _NotifyingResourceTmdbCoordinator extends CloudResourceTmdbCoordinator {
  _NotifyingResourceTmdbCoordinator()
      : super(
          repository: CloudResourceTmdbRepository(
            storage: MemoryCloudResourceTmdbStorage(),
          ),
          serviceFactory: (_) => throw UnimplementedError(),
          apiKeyProvider: () => '',
        );

  final Map<String, CloudResourceTmdbRecord> publishedRecords =
      <String, CloudResourceTmdbRecord>{};
  int _publishedRevision = 0;

  @override
  Map<String, CloudResourceTmdbRecord> get records => publishedRecords;

  @override
  int get recordsRevision => _publishedRevision;

  @override
  Future<void> loadAndSchedule(CloudResourceDirectoryContext context) async {}

  void publish(CloudResourceTmdbRecord record) {
    publishedRecords[record.stableKey] = record;
    _publishedRevision++;
    notifyListeners();
  }
}

class _Fixture {
  const _Fixture({
    required this.controller,
    required this.clients,
    required this.sourceRepository,
    required this.hiddenVideoRepository,
  });

  final CloudResourcesController controller;
  final Map<String, _FakeCloudClient> clients;
  final CloudSourceRepository sourceRepository;
  final ICloudHiddenVideoRepository hiddenVideoRepository;

  Future<void> load() async {
    await controller.load();
    await controller.scanCompletion;
  }

  static Future<_Fixture> create({
    required List<CloudSource> sources,
    required Map<String, _FakeCloudClient> clients,
    List<CloudMediaIndexItem> indexedItems = const <CloudMediaIndexItem>[],
    CloudResourceTmdbCoordinator? tmdbCoordinator,
    CloudWorkTmdbCoordinator? workTmdbCoordinator,
    CloudResourceAutoOrganizer? autoOrganizer,
    int Function()? minRecognizedVideoSizeBytesProvider,
    CloudMediaIndexStorage? indexStorage,
  }) async {
    final credentials = MemoryCloudCredentialStore();
    final repository = CloudSourceRepository(
      storage: MemoryCloudSourceStorage(),
      credentialStore: credentials,
    );
    for (final source in sources) {
      await repository.save(source);
    }
    final registry = CloudProviderRegistry(
      clientFactories: <CloudSourceType, CloudProviderClientFactory>{
        CloudSourceType.openList: (source, _, __) => clients[source.id]!,
        CloudSourceType.quark: (source, _, __) => clients[source.id]!,
      },
    );
    final minSizeProvider = minRecognizedVideoSizeBytesProvider ?? (() => 0);
    final indexRepository = CloudMediaIndexRepository(
      storage: indexStorage ?? MemoryCloudMediaIndexStorage(),
    );
    final hiddenVideoRepository = CloudHiddenVideoRepository(
      storage: MemoryCloudHiddenVideoStorage(),
    );
    for (final source in sources) {
      final sourceItems = indexedItems
          .where((item) => item.sourceId == source.id)
          .toList(growable: false);
      if (sourceItems.isEmpty) continue;
      await indexRepository.replaceSource(
        source.id,
        sourceItems,
        const <String, String>{},
        const <String, List<CloudFileEntry>>{},
        source.remoteRoots.map((root) => root.path).toList(growable: false),
      );
    }
    return _Fixture(
      controller: CloudResourcesController(
        repository: repository,
        credentialStore: credentials,
        providerRegistry: registry,
        mediaIndexRepository: indexRepository,
        hiddenVideoRepository: hiddenVideoRepository,
        mediaIndexer: CloudMediaIndexer(
          repository: indexRepository,
          minRecognizedVideoSizeBytesProvider: minSizeProvider,
        ),
        tmdbCoordinator: tmdbCoordinator,
        workTmdbCoordinator: workTmdbCoordinator,
        autoOrganizer: autoOrganizer ??
            CloudResourceAutoOrganizer(
              minRecognizedVideoSizeBytesProvider: () => 0,
            ),
        minRecognizedVideoSizeBytesProvider: minSizeProvider,
      ),
      clients: clients,
      sourceRepository: repository,
      hiddenVideoRepository: hiddenVideoRepository,
    );
  }
}

class _RecordingWorkTmdbCoordinator extends CloudWorkTmdbCoordinator {
  _RecordingWorkTmdbCoordinator()
      : super(
          repository: CloudWorkTmdbRepository(
            storage: MemoryCloudWorkTmdbStorage(),
          ),
          legacyRepository: CloudResourceTmdbRepository(
            storage: MemoryCloudResourceTmdbStorage(),
          ),
          indexRepository: CloudMediaIndexRepository(
            storage: MemoryCloudMediaIndexStorage(),
          ),
          serviceFactory: (_) => throw UnimplementedError(),
          apiKeyProvider: () => '',
        );

  final Map<String, CloudWorkTmdbRecord> testRecords =
      <String, CloudWorkTmdbRecord>{};
  CloudMediaTree? lastTree;
  int _testRecordsRevision = 0;

  @override
  Map<String, CloudWorkTmdbRecord> get recordsByWorkKey => testRecords;

  @override
  int get recordsRevision => _testRecordsRevision;

  @override
  Future<void> loadAndSchedule(CloudMediaTree tree) async {
    lastTree = tree;
    for (final work in tree.works) {
      testRecords.putIfAbsent(
        work.workKey,
        () => CloudWorkTmdbRecord.uncheckedFromWork(
          work,
          checkedAt: _matchedAt,
        ),
      );
    }
    _testRecordsRevision++;
    notifyListeners();
  }

  @override
  Future<CloudWorkTmdbRecord> saveScrapeTitle(
    CloudWorkIdentity work,
    String title,
  ) async {
    final updated = testRecords[work.workKey]!.copyWithScrapeTitle(title);
    testRecords[work.workKey] = updated;
    _testRecordsRevision++;
    notifyListeners();
    return updated;
  }
}

class _RecordingTmdbCoordinator extends CloudResourceTmdbCoordinator {
  _RecordingTmdbCoordinator()
      : super(
          repository: CloudResourceTmdbRepository(
            storage: MemoryCloudResourceTmdbStorage(),
          ),
          serviceFactory: (_) => throw UnimplementedError(),
          apiKeyProvider: () => '',
        );

  final List<CloudResourceDirectoryContext> contexts =
      <CloudResourceDirectoryContext>[];
  CloudResourceTmdbSearchRequest? searchRequest;
  TmdbRankedCandidate? appliedCandidate;
  List<CloudResourceTmdbTarget> propagationCandidates =
      const <CloudResourceTmdbTarget>[];

  @override
  Future<void> loadAndSchedule(CloudResourceDirectoryContext context) async {
    contexts.add(context);
  }

  @override
  Future<CloudResourceTmdbSearchOutcome> searchPrepared(
    CloudResourceTmdbTarget target,
    CloudResourceTmdbSearchRequest request,
  ) async {
    searchRequest = request;
    return const CloudResourceTmdbSearchOutcome(
      ranked: TmdbRankedResult(
        candidates: <TmdbRankedCandidate>[],
        shouldAutoMatch: false,
      ),
    );
  }

  @override
  Future<CloudResourceTmdbSelectionOutcome> selectPrepared(
    CloudResourceTmdbTarget target,
    TmdbRankedCandidate candidate, {
    required TmdbScrapeOptions options,
    List<CloudResourceTmdbTarget> propagationCandidates =
        const <CloudResourceTmdbTarget>[],
  }) async {
    appliedCandidate = candidate;
    this.propagationCandidates = propagationCandidates;
    return CloudResourceTmdbSelectionOutcome(
      record: CloudResourceTmdbRecord.matched(
        sourceId: target.sourceId,
        remoteId: target.remote.id,
        remotePath: target.remote.path,
        displayName: target.displayName,
        resourceKind: target.resourceKind,
        metadata: candidate.metadata,
        checkedAt: _matchedAt,
      ),
      posterCached: true,
      indexSynced: true,
      seriesPropagation: const CloudSeriesPropagationSummary(
        eligible: true,
        ruleSaved: true,
        propagatedCount: 3,
        indexSyncFailures: 0,
      ),
    );
  }
}

class _FailingTmdbCoordinator extends _RecordingTmdbCoordinator {
  @override
  Future<void> loadAndSchedule(CloudResourceDirectoryContext context) async {
    throw StateError('模拟 TMDB 失败');
  }
}

class _AutoOrganizeTmdbCoordinator extends _RecordingTmdbCoordinator {
  @override
  bool get hasApiKey => true;

  @override
  Future<CloudResourceTmdbOutcome> scrape(
    CloudResourceTmdbTarget target, {
    TmdbScrapeOptions? options,
  }) async {
    switch (target.remote.id) {
      case 'matched':
        return CloudResourceTmdbOutcome(
          candidates: <TmdbMetadata>[_autoCandidate],
          selected: CloudResourceTmdbRecord.matched(
            sourceId: target.sourceId,
            remoteId: target.remote.id,
            remotePath: target.remote.path,
            displayName: target.displayName,
            resourceKind: target.resourceKind,
            metadata: _autoCandidate,
            checkedAt: _matchedAt,
          ),
        );
      case 'pending':
        return CloudResourceTmdbOutcome(
          candidates: <TmdbMetadata>[_autoCandidate],
        );
      case 'empty':
        return const CloudResourceTmdbOutcome(
          candidates: <TmdbMetadata>[],
        );
      case 'failed':
        throw StateError('模拟单项失败');
    }
    throw StateError('未知测试资源');
  }
}

class _SkippingAutoOrganizeTmdbCoordinator extends _RecordingTmdbCoordinator {
  _SkippingAutoOrganizeTmdbCoordinator(List<CloudResourceTmdbRecord> records)
      : cachedRecords = <String, CloudResourceTmdbRecord>{
          for (final record in records) record.stableKey: record,
        };

  final Map<String, CloudResourceTmdbRecord> cachedRecords;
  final List<String> scrapedIds = <String>[];

  @override
  bool get hasApiKey => true;

  @override
  Map<String, CloudResourceTmdbRecord> get records => cachedRecords;

  @override
  Future<CloudResourceTmdbOutcome> scrape(
    CloudResourceTmdbTarget target, {
    TmdbScrapeOptions? options,
  }) async {
    scrapedIds.add(target.remote.id);
    return const CloudResourceTmdbOutcome(candidates: <TmdbMetadata>[]);
  }
}

class _RuleApplyingAutoOrganizeTmdbCoordinator
    extends _AutoOrganizeTmdbCoordinator {
  final List<String> appliedRuleIds = <String>[];
  final List<String> scrapedIds = <String>[];
  final protectedRecords = <CloudResourceTmdbRecord>[];

  @override
  Future<List<CloudResourceTmdbRecord>> storedForSource(
          String sourceId) async =>
      protectedRecords;

  @override
  Future<CloudSeriesRuleApplication?> applySeriesRule(
    CloudResourceTmdbTarget target,
  ) async {
    appliedRuleIds.add(target.remote.id);
    if (target.remote.id != 'inherited') return null;
    final metadata = TmdbMetadata(
      id: 42,
      mediaType: TmdbMediaType.tv,
      title: '回魂计',
      language: 'zh-CN',
      matchedAt: _matchedAt,
      matchConfidence: 1,
    );
    return CloudSeriesRuleApplication(
      record: CloudResourceTmdbRecord.matched(
        sourceId: target.sourceId,
        remoteId: target.remote.id,
        remotePath: target.remote.path,
        displayName: target.displayName,
        resourceKind: target.resourceKind,
        metadata: metadata,
        checkedAt: _matchedAt,
      ),
      metadata: metadata,
      indexSynced: true,
    );
  }

  @override
  Future<CloudResourceTmdbOutcome> scrape(
    CloudResourceTmdbTarget target, {
    TmdbScrapeOptions? options,
  }) async {
    scrapedIds.add(target.remote.id);
    return super.scrape(target, options: options);
  }
}

class _BusyAutoOrganizeTmdbCoordinator extends _RecordingTmdbCoordinator {
  @override
  bool get hasApiKey => true;

  @override
  bool get isScraping => true;
}

final _autoCandidate = TmdbMetadata(
  id: 42,
  mediaType: TmdbMediaType.movie,
  title: '中文片名',
  language: 'zh-CN',
  matchedAt: _matchedAt,
  matchConfidence: 1,
);

class _FakeCloudClient implements CloudDriveClient {
  _FakeCloudClient({
    this.entriesById = const <String, List<CloudFileEntry>>{},
  });

  final Map<String, List<CloudFileEntry>> entriesById;
  final List<CloudRemoteRef> listed = <CloudRemoteRef>[];
  int closeCount = 0;

  @override
  Future<void> authenticate(CloudSource source, CloudCredential credential) =>
      throw UnimplementedError();

  @override
  Future<void> close() async => closeCount++;

  @override
  Future<CloudFileEntry> getFile(CloudRemoteRef file) =>
      throw UnimplementedError();

  @override
  Future<List<CloudFileEntry>> listDirectory(
    CloudRemoteRef directory,
  ) async {
    listed.add(directory);
    return entriesById[directory.id] ?? const <CloudFileEntry>[];
  }

  @override
  Future<CloudPlaybackResource> resolvePlayback(CloudRemoteRef file) =>
      throw UnimplementedError();
}

class _DelayedCloudClient extends _FakeCloudClient {
  final Completer<List<CloudFileEntry>> _completer =
      Completer<List<CloudFileEntry>>();

  void complete(List<CloudFileEntry> entries) => _completer.complete(entries);

  @override
  Future<List<CloudFileEntry>> listDirectory(CloudRemoteRef directory) {
    listed.add(directory);
    return _completer.future;
  }
}

class _DelayedCloseCloudClient extends _FakeCloudClient {
  final closing = Completer<void>();
  final release = Completer<void>();

  @override
  Future<void> close() {
    closing.complete();
    return release.future;
  }
}

class _DelayedCloudMediaTagRepository implements ICloudMediaTagRepository {
  final Completer<void> sourceAReadStarted = Completer<void>();
  final Completer<void> _sourceARelease = Completer<void>();

  void releaseSourceA() {
    if (!_sourceARelease.isCompleted) _sourceARelease.complete();
  }

  @override
  Future<Map<String, List<String>>> getBySource(String sourceId) async {
    if (sourceId == 'tag-race-a') {
      if (!sourceAReadStarted.isCompleted) sourceAReadStarted.complete();
      await _sourceARelease.future;
    }
    return <String, List<String>>{};
  }

  @override
  Future<void> removeSource(String sourceId) async {}

  @override
  Future<void> saveForResource(
    String sourceId,
    String resourceKey,
    Iterable<String> tags,
  ) async {}
}

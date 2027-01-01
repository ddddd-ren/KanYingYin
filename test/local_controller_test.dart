import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/features/library/application/local_library_metadata_coordinator.dart';
import 'package:kanyingyin/features/library/application/local_library_preferences.dart';
import 'package:kanyingyin/features/library/application/library_genre_backfill_service.dart';
import 'package:kanyingyin/modules/cloud/cloud_media_index_item.dart';
import 'package:kanyingyin/modules/cloud/cloud_source.dart';
import 'package:kanyingyin/modules/local/local_file_item.dart';
import 'package:kanyingyin/modules/local/local_media_index_item.dart';
import 'package:kanyingyin/modules/local/local_media_source.dart';
import 'package:kanyingyin/modules/local/media_location.dart';
import 'package:kanyingyin/modules/local/poster_scrape.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/pages/local/local_controller.dart';
import 'package:kanyingyin/repositories/cloud_media_index_repository.dart';
import 'package:kanyingyin/repositories/cloud_source_repository.dart';
import 'package:kanyingyin/repositories/cloud_work_tmdb_repository.dart';
import 'package:kanyingyin/repositories/local_media_index_repository.dart';
import 'package:kanyingyin/repositories/local_media_source_repository.dart';
import 'package:kanyingyin/repositories/tmdb_metadata_repository.dart';
import 'package:kanyingyin/services/cloud/cloud_credential_store.dart';
import 'package:kanyingyin/services/local_media_indexer.dart';
import 'package:kanyingyin/services/local_media_scanner.dart';
import 'package:kanyingyin/services/local_media_probe.dart';
import 'package:kanyingyin/services/local_poster_scraper.dart';
import 'package:kanyingyin/services/local_thumbnail_cache.dart';
import 'package:kanyingyin/services/tmdb/local_tmdb_scrape_service.dart';
import 'package:kanyingyin/services/tmdb/tmdb_api_key_provider.dart';
import 'package:kanyingyin/services/tmdb/tmdb_client.dart';
import 'package:kanyingyin/services/tmdb/tmdb_prepared_search.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_options.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scraper.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_subject.dart';

void main() {
  test('本地媒体库重载忽略已删除文件且无变化不替换列表', () async {
    final dir = await Directory.systemTemp.createTemp('local_index_stale_');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final existing = File('${dir.path}${Platform.pathSeparator}exists.mkv');
    await existing.writeAsString('video');
    final existingStat = await existing.stat();
    final repository = _MemoryMediaIndexRepository();
    final existingItem = LocalMediaIndexItem.fromFile(
      file: existing,
      stat: existingStat,
      sourcePath: dir.path,
      indexedAt: DateTime(2026),
    );
    final missingItem = LocalMediaIndexItem(
      path: '${dir.path}${Platform.pathSeparator}missing.mkv',
      name: 'missing.mkv',
      parentPath: dir.path,
      sourcePath: dir.path,
      size: 10,
      modified: DateTime(2026),
      seriesName: '已删除电影',
      indexedAt: DateTime(2026),
    );
    await repository.saveForSource(dir.path, [existingItem, missingItem]);
    final firstDirectoryProbe = Completer<bool>();
    var directoryProbes = 0;
    final controller = LocalController(
      directoryExists: (_) async {
        directoryProbes++;
        if (directoryProbes == 1) return firstDirectoryProbe.future;
        return true;
      },
      mediaIndexRepository: repository,
      mediaSourceRepository: _MemoryMediaSourceRepository(),
      preferences: _preferences(),
    );

    final cold = controller.reloadAvailableLocalLibraryIndex();
    expect(directoryProbes, 1);
    expect(controller.cachedIndexVersion, 0);
    expect(
        identical(cold, controller.reloadAvailableLocalLibraryIndex()), isTrue);
    firstDirectoryProbe.complete(false);
    await cold;
    expect(directoryProbes, 2);

    expect(
        controller.localLibraryItems.map((item) => item.name), ['exists.mkv']);
    final firstList = controller.localLibraryItems;
    final snapshot = controller.localMediaLibrary;
    await controller.ensureCategoryIndex();
    expect(identical(controller.localLibraryItems, firstList), isTrue);
    expect(identical(controller.localMediaLibrary, snapshot), isTrue);

    await File(missingItem.path).create();
    final pending = controller.reloadAvailableLocalLibraryIndex();
    expect(identical(pending, controller.ensureCategoryIndex()), isTrue);
    await pending;
    expect(controller.localLibraryItems, hasLength(2));
    expect(identical(controller.localMediaLibrary, snapshot), isFalse);
  });

  test('本地媒体库入口计数不包含网盘资源', () {
    final controller = LocalController();
    controller.cloudLibraryItems.add(
      CloudMediaIndexItem(
        sourceId: 'cloud-source',
        remoteId: 'cloud-video',
        remotePath: '/cloud-video.mkv',
        name: 'cloud-video.mkv',
        size: 10,
        modifiedAt: DateTime.utc(2026, 8, 4),
        seriesName: '网盘作品',
        mediaType: CloudMediaType.movie,
      ),
    );

    expect(controller.mediaLibraryVideoCount, 0);

    controller.localLibraryItems.add(
      LocalMediaIndexItem(
        path: r'C:\Media\local-video.mkv',
        name: 'local-video.mkv',
        parentPath: r'C:\Media',
        sourcePath: r'C:\Media',
        size: 10,
        modified: DateTime.utc(2026, 8, 4),
        seriesName: '本地作品',
        indexedAt: DateTime.utc(2026, 8, 4),
      ),
    );
    expect(controller.mediaLibraryVideoCount, 1);
  });

  test('LocalController 使用偏好组件和元数据协调器', () async {
    final dir = await Directory.systemTemp.createTemp('local_components_');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final videoPath = '${dir.path}${Platform.pathSeparator}video.mkv';
    final preferences = _FakeLocalLibraryPreferences();
    final coordinator = LocalLibraryMetadataCoordinator(
      mediaProbe: _FakeMediaProbe(<String, LocalMediaInfo>{
        videoPath: const LocalMediaInfo(width: 1920, height: 1080),
      }),
    );
    final controller = LocalController(
      scanner: _ImmediateScanner(<LocalFileItem>[_item(path: videoPath)]),
      mediaSourceRepository: _MemoryMediaSourceRepository(),
      mediaIndexRepository: _MemoryMediaIndexRepository(),
      preferences: preferences,
      metadataCoordinator: coordinator,
    );

    await controller.navigateTo(dir.path);
    final updated = await controller.fetchMediaInfo();

    expect(preferences.lastLocalDirectory, dir.path);
    expect(updated, 1);
    expect(controller.items.single.formattedResolution, '1920x1080');
  });

  test('目录卡片复用本地媒体库索引中的技术信息', () async {
    final dir = await Directory.systemTemp.createTemp('local_index_tags_');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final videoPath = '${dir.path}${Platform.pathSeparator}movie.mkv';
    final controller = LocalController(
      scanner: _ImmediateScanner(<LocalFileItem>[_item(path: videoPath)]),
      mediaSourceRepository: _MemoryMediaSourceRepository(),
      preferences: _preferences(),
    );
    controller.localLibraryItems.add(
      LocalMediaIndexItem(
        path: videoPath,
        name: 'movie.mkv',
        parentPath: dir.path,
        sourcePath: dir.path,
        size: 1024,
        modified: DateTime(2026),
        seriesName: 'movie',
        resolution: '3840x2160',
        source: 'Web-DL',
        codec: 'HEVC',
        videoWidth: 3840,
        videoHeight: 2160,
        indexedAt: DateTime(2026),
      ),
    );

    await controller.navigateTo(dir.path);

    final item = controller.items.single;
    expect(item.resolution, '3840x2160');
    expect(item.source, 'Web-DL');
    expect(item.codec, 'HEVC');
    expect(item.videoWidth, 3840);
    expect(item.videoHeight, 2160);
  });

  test('延迟返回的离线目录不能覆盖新的导航结果', () async {
    final oldProbe = Completer<bool>();
    final controller = LocalController(
      directoryExists: (path) async {
        if (path == 'old') return oldProbe.future;
        return true;
      },
      scanner: _ImmediateScanner(const []),
      mediaSourceRepository: _MemoryMediaSourceRepository(),
      preferences: _preferences(),
    );
    final older = controller.navigateTo('old');
    await controller.navigateTo('new');
    oldProbe.complete(false);
    await older;
    expect(controller.currentPath, 'new');
    expect(controller.errorMessage, isNull);
  });

  test('手输地址验证较慢时始终以最后一次跳转为准，浏览只写最近访问', () async {
    final oldProbe = Completer<bool>();
    final scanner = _PathScanner({});
    final preferences = _preferences();
    final repository = _MemoryMediaSourceRepository();
    final controller = LocalController(
      directoryExists: (path) async {
        if (path == 'slow') return oldProbe.future;
        return true;
      },
      scanner: scanner,
      mediaSourceRepository: repository,
      preferences: preferences,
    );
    final older = controller.submitDirectoryAddress('slow');
    await controller.navigateTo('new');
    oldProbe.complete(true);
    await older;
    expect(controller.currentPath, 'new');
    expect(scanner.scannedPaths, ['new']);
    expect(preferences.lastLocalDirectory, 'new');
    expect(preferences.defaultPath, isEmpty);
    expect(controller.pathHistory, ['new']);
    expect(repository.getAll(), isEmpty);
    expect(repository.scanSummaries, isEmpty);
  });

  test('在慢盘验证期间改写或撤销地址，不再自动跳转', () async {
    final probe = Completer<bool>();
    final scanner = _PathScanner({});
    final controller = LocalController(
      directoryExists: (_) => probe.future,
      scanner: scanner,
      mediaSourceRepository: _MemoryMediaSourceRepository(),
      preferences: _preferences(),
    );
    var draft = 'slow';
    final pending = controller.submitDirectoryAddress(
      draft,
      isCancelled: () => draft != 'slow',
    );
    draft = 'new';
    probe.complete(true);
    await pending;
    expect(scanner.scannedPaths, isEmpty);
    expect(controller.pathHistory, isEmpty);
    expect(controller.currentPath, isEmpty);
  });

  test('保存媒体源失败时提示用户，不更改默认目录', () async {
    final preferences = _preferences();
    final controller = LocalController(
      directoryExists: (_) async => true,
      scanner: _ImmediateScanner(const []),
      mediaSourceRepository: _FailingMediaSourceRepository(),
      preferences: preferences,
    );
    await preferences.saveDefaultPath('old');
    expect(await controller.setRootDirectory('new'), isFalse);
    expect(preferences.defaultPath, 'old');
    expect(controller.errorMessage, contains('未能将文件夹保存为媒体源'));
    expect(controller.isLoading, isFalse);
  });

  test('扫描时可提交新地址，无效地址不打断扫描，晚到结果不得写回', () async {
    final scanner = _DelayedScanner();
    final controller = LocalController(
      directoryExists: (path) async => path != 'missing',
      scanner: scanner,
      mediaSourceRepository: _MemoryMediaSourceRepository(),
      preferences: _preferences(),
    );
    final first = controller.navigateTo('old');
    await scanner.waitFor('old');
    expect(await controller.submitDirectoryAddress('missing'), '目录不存在或无法访问');
    expect(controller.isLoading, isTrue);
    expect(scanner.cancelled('old'), isFalse);
    expect(await controller.submitDirectoryAddress('new'), isNull);
    await scanner.waitFor('new');
    expect(scanner.cancelled('old'), isTrue);
    expect(controller.currentPath, 'new');
    expect(controller.isLoading, isTrue);
    scanner.complete('old', [_item(path: 'old.mkv')]);
    await first;
    expect(controller.items, isEmpty);
    expect(controller.isLoading, isTrue);
    controller.cancelDirectoryScan();
    expect(scanner.cancelled('new'), isTrue);
    expect(controller.directoryScanStopped, isTrue);
    expect(controller.isLoading, isFalse);
    scanner.complete('new', [_item(path: 'new.mkv')]);
    await Future<void>.delayed(Duration.zero);
    expect(controller.items, isEmpty);
    expect(controller.lastDirectoryScan, isNull);
  });

  test('正在扫描其他目录时可以添加文件夹，切换后不再显示上一个目录的影片', () async {
    final scanner = _DelayedScanner();
    final repository = _MemoryMediaSourceRepository();
    final preferences = _preferences();
    final controller = LocalController(
      directoryExists: (_) async => true,
      scanner: scanner,
      mediaSourceRepository: repository,
      preferences: preferences,
    );
    final first = controller.navigateTo('old');
    await scanner.waitFor('old');
    scanner.complete('old', [_item(path: 'old.mkv')]);
    await first;
    expect(controller.items, hasLength(1));
    final second = controller.navigateTo('slow');
    await scanner.waitFor('slow');
    expect(controller.items, isEmpty);
    expect(controller.lastDirectoryScan, isNull);
    final adding = controller.setRootDirectory('added');
    await scanner.waitFor('added');
    expect(scanner.cancelled('slow'), isTrue);
    expect(controller.currentPath, 'added');
    scanner.complete('added', [_item(path: 'added.mkv')]);
    expect(await adding, isTrue);
    scanner.complete('slow', [_item(path: 'slow.mkv')]);
    await second;
    expect(controller.items.single.name, 'added.mkv');
    expect(repository.upsertedPaths, ['added']);
    expect(repository.scanSummaries.single.path, 'added');
    expect(preferences.defaultPath, 'added');
    expect(controller.isLoading, isFalse);
  });

  test('全库索引期间可以添加目录，停止当前目录扫描不会取消全库索引', () async {
    final scanner = _DelayedScanner();
    final repository = _MemoryMediaSourceRepository();
    await repository.upsertPath(r'D:\电影');
    final indexer = _DelayedMediaIndexer(LocalMediaIndexItem(
      path: r'D:\电影\电影.mkv',
      name: '电影.mkv',
      parentPath: r'D:\电影',
      sourcePath: r'D:\电影',
      size: 100,
      modified: DateTime(2026),
      seriesName: '电影',
      indexedAt: DateTime(2026),
    ));
    final controller = LocalController(
      directoryExists: (_) async => true,
      scanner: scanner,
      mediaSourceRepository: repository,
      mediaIndexRepository: _MemoryMediaIndexRepository(),
      mediaIndexer: indexer,
      preferences: _preferences(),
      tmdbAutoScrapeProvider: () => false,
    );
    controller.reloadMediaSources();
    final indexing = controller.refreshLocalLibraryIndex();
    await indexer.started.future;
    final opening = controller.setRootDirectory(r'E:\动漫');
    await scanner.waitFor(r'E:\动漫');
    controller.cancelDirectoryScan();
    expect(controller.isLoading, isFalse);
    expect(controller.isIndexingLibrary, isTrue);
    expect(controller.cancelLibraryIndexRequested, isFalse);
    scanner.complete(r'E:\动漫', const []);
    await opening;
    indexer.complete();
    final result = await indexing;
    expect(result['total'], 1);
    expect(controller.isIndexingLibrary, isFalse);
    expect(controller.currentPath, r'E:\动漫');
    expect(repository.getAll(), hasLength(2));
    expect(repository.scanSummaries.single.path, r'D:\电影');
  });

  test('LocalController ignores stale navigation results', () async {
    final firstDir = await Directory.systemTemp.createTemp('kanyingyin_first_');
    final secondDir =
        await Directory.systemTemp.createTemp('kanyingyin_second_');
    addTearDown(() async {
      if (await firstDir.exists()) {
        await firstDir.delete(recursive: true);
      }
      if (await secondDir.exists()) {
        await secondDir.delete(recursive: true);
      }
    });

    final scanner = _DelayedScanner();
    final controller = LocalController(
      scanner: scanner,
      mediaSourceRepository: _MemoryMediaSourceRepository(),
      preferences: _preferences(),
    );

    final firstNavigation = controller.navigateTo(firstDir.path);
    await scanner.waitFor(firstDir.path);
    final secondNavigation = controller.navigateTo(secondDir.path);
    await scanner.waitFor(secondDir.path);

    scanner.complete(
      secondDir.path,
      [_item(path: '${secondDir.path}${Platform.pathSeparator}second.mkv')],
    );
    await secondNavigation;

    expect(controller.currentPath, secondDir.path);
    expect(controller.items.single.name, 'second.mkv');
    expect(controller.isLoading, isFalse);

    scanner.complete(
      firstDir.path,
      [_item(path: '${firstDir.path}${Platform.pathSeparator}first.mkv')],
    );
    await firstNavigation;

    expect(controller.currentPath, secondDir.path);
    expect(controller.items.single.name, 'second.mkv');
    expect(controller.isLoading, isFalse);
  });

  test('LocalController still scans when saving last directory fails',
      () async {
    final dir = await Directory.systemTemp.createTemp('kanyingyin_save_fail_');
    addTearDown(() async {
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    });

    final scanner = _ImmediateScanner([
      _item(path: '${dir.path}${Platform.pathSeparator}video.mkv'),
    ]);
    final controller = LocalController(
      scanner: scanner,
      mediaSourceRepository: _MemoryMediaSourceRepository(),
      preferences: _FakeLocalLibraryPreferences(throwOnLastDirectory: true),
    );

    await controller.navigateTo(dir.path);

    expect(controller.currentPath, dir.path);
    expect(controller.items.single.name, 'video.mkv');
    expect(controller.errorMessage, isNull);
    expect(controller.isLoading, isFalse);
  });

  test('LocalController sets root directory when saving default path fails',
      () async {
    final dir =
        await Directory.systemTemp.createTemp('kanyingyin_default_fail_');
    addTearDown(() async {
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    });

    final scanner = _ImmediateScanner([
      _item(path: '${dir.path}${Platform.pathSeparator}root.mkv'),
    ]);
    final controller = LocalController(
      scanner: scanner,
      mediaSourceRepository: _MemoryMediaSourceRepository(),
      preferences: _FakeLocalLibraryPreferences(throwOnDefaultPath: true),
    );

    final selected = await controller.setRootDirectory(dir.path);

    expect(selected, isTrue);
    expect(controller.currentPath, dir.path);
    expect(controller.items.single.name, 'root.mkv');
    expect(controller.errorMessage, isNull);
  });

  test('LocalController records selected root directory as media source',
      () async {
    final dir = await Directory.systemTemp.createTemp('kanyingyin_source_');
    addTearDown(() async {
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    });

    final sourceRepository = _MemoryMediaSourceRepository();
    final controller = LocalController(
      scanner: _ImmediateScanner(const []),
      mediaSourceRepository: sourceRepository,
      preferences: _preferences(),
    );

    final selected = await controller.setRootDirectory(dir.path);

    expect(selected, isTrue);
    expect(sourceRepository.upsertedPaths, [dir.path]);
    expect(controller.mediaSources.single.path, dir.path);
  });

  test('LocalController 更新已添加目录的扫描统计', () async {
    final dir =
        await Directory.systemTemp.createTemp('kanyingyin_scan_summary_');
    addTearDown(() async {
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    });

    final sourceRepository = _MemoryMediaSourceRepository();
    final controller = LocalController(
      scanner: _ImmediateResultScanner(LocalScanResult(
        currentPath: dir.path,
        items: [
          _dirItem(path: '${dir.path}${Platform.pathSeparator}Season 1'),
          _item(path: '${dir.path}${Platform.pathSeparator}video.mkv'),
        ],
        skippedCount: 3,
      )),
      mediaSourceRepository: sourceRepository,
      preferences: _preferences(),
    );

    await sourceRepository.upsertPath(dir.path);
    await controller.navigateTo(dir.path);

    expect(sourceRepository.scanSummaries.single.path, dir.path);
    expect(sourceRepository.scanSummaries.single.fileCount, 2);
    expect(sourceRepository.scanSummaries.single.videoCount, 1);
    expect(sourceRepository.scanSummaries.single.directoryCount, 1);
    expect(sourceRepository.scanSummaries.single.skippedCount, 3);
    expect(controller.mediaSources.single.path, dir.path);
    expect(controller.mediaSources.single.fileCount, 2);
    expect(controller.mediaSources.single.videoCount, 1);
    expect(controller.mediaSources.single.directoryCount, 1);
    expect(controller.mediaSources.single.skippedCount, 3);
    expect(controller.mediaSources.single.lastScannedAt, isNotNull);
  });

  test('LocalController removes media source from list', () async {
    final dir =
        await Directory.systemTemp.createTemp('kanyingyin_source_remove_');
    addTearDown(() async {
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    });

    final controller = LocalController(
      scanner: _ImmediateScanner(const []),
      mediaSourceRepository: _MemoryMediaSourceRepository(),
      preferences: _preferences(),
    );

    await controller.setRootDirectory(dir.path);
    final removed = await controller.removeMediaSource(dir.path);

    expect(removed, isTrue);
    expect(controller.mediaSources, isEmpty);
  });

  test('来源菜单只读最近观测，晚归的离线探测不能覆盖重新连接', () async {
    final repository = _MemoryMediaSourceRepository();
    final source = await repository.upsertPath('media');
    final older = Completer<bool>();
    final menuProbe = Completer<bool>();
    final index = _MemoryMediaIndexRepository();
    await index.saveForSource(source.path, [
      LocalMediaIndexItem(
        path: '${source.path}/a.mkv',
        name: 'a.mkv',
        parentPath: source.path,
        sourcePath: source.path,
        size: 1,
        seriesName: 'a',
        modified: DateTime(2026),
        indexedAt: DateTime(2026),
      ),
    ]);
    var probes = 0;
    final controller = LocalController(
      mediaSourceRepository: repository,
      mediaIndexRepository: index,
      directoryExists: (_) async {
        probes++;
        if (probes == 1) return older.future;
        if (probes == 4) return menuProbe.future;
        return probes != 2;
      },
    );
    controller.reloadMediaSources();
    await controller.refreshSourceAvailability();
    expect(controller.unavailableMediaSourceCount(), 1);
    expect(controller.isMediaSourceAvailable(source), isFalse);
    expect(probes, 2);
    await controller.refreshSourceAvailability();
    older.complete(false);
    await Future<void>.delayed(Duration.zero);
    expect(controller.isMediaSourceAvailable(source), isTrue);
    expect(controller.unavailableMediaSourceCount(), 0);
    expect(probes, 3);

    final menuRefresh = controller.refreshSourceAvailability();
    await controller.ensureCategoryIndex(refresh: true);
    menuProbe.complete(false);
    await menuRefresh;
    expect(probes, 5);
    expect(controller.isMediaSourceAvailable(source), isTrue);
  });

  test('LocalController removes unavailable media sources', () async {
    final dir =
        await Directory.systemTemp.createTemp('kanyingyin_source_stale_');

    final controller = LocalController(
      scanner: _ImmediateScanner(const []),
      mediaSourceRepository: _MemoryMediaSourceRepository(),
      preferences: _preferences(),
    );

    await controller.setRootDirectory(dir.path);
    await dir.delete(recursive: true);

    await controller.refreshSourceAvailability();
    expect(controller.unavailableMediaSourceCount(), 1);

    final removedCount = await controller.removeUnavailableMediaSources();

    expect(removedCount, 1);
    expect(controller.mediaSources, isEmpty);
  });

  test('媒体库扫描期间拒绝删除媒体源和失效源并保留索引', () async {
    final dir = await Directory.systemTemp.createTemp('index_remove_race_');
    final video = File('${dir.path}${Platform.pathSeparator}Show S01E01.mkv');
    await video.writeAsString('video');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });

    final sourceRepository = _MemoryMediaSourceRepository();
    final indexRepository = _MemoryMediaIndexRepository();
    final stat = await video.stat();
    final item = LocalMediaIndexItem.fromFile(
      file: video,
      stat: stat,
      sourcePath: dir.path,
      indexedAt: DateTime(2026),
    );
    await indexRepository.saveForSource(dir.path, [item]);
    final indexer = _DelayedMediaIndexer(item);
    final controller = LocalController(
      scanner: _ImmediateScanner(const []),
      mediaIndexer: indexer,
      mediaIndexRepository: indexRepository,
      mediaSourceRepository: sourceRepository,
      preferences: _preferences(),
    );
    await controller.setRootDirectory(dir.path);

    final scan = controller.refreshLocalLibraryIndex();
    await indexer.started.future;
    await dir.delete(recursive: true);

    expect(await controller.removeMediaSource(dir.path), isFalse);
    expect(await controller.removeUnavailableMediaSources(), 0);
    expect(sourceRepository.getAll(), hasLength(1));
    expect(indexRepository.getBySourcePath(dir.path), [item]);

    indexer.complete();
    await scan;
  });

  test('LocalController does not duplicate path history on refresh', () async {
    final dir = await Directory.systemTemp.createTemp('kanyingyin_history_');
    addTearDown(() async {
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    });

    final controller = LocalController(
      scanner: _ImmediateScanner([
        _item(path: '${dir.path}${Platform.pathSeparator}video.mkv'),
      ]),
      mediaSourceRepository: _MemoryMediaSourceRepository(),
      preferences: _preferences(),
    );

    await controller.navigateTo(dir.path);
    await controller.refresh();

    expect(controller.pathHistory, [dir.path]);
  });

  test('LocalController persists recent directories in latest-first order',
      () async {
    final firstDir =
        await Directory.systemTemp.createTemp('kanyingyin_recent_a_');
    final secondDir =
        await Directory.systemTemp.createTemp('kanyingyin_recent_b_');
    addTearDown(() async {
      if (await firstDir.exists()) {
        await firstDir.delete(recursive: true);
      }
      if (await secondDir.exists()) {
        await secondDir.delete(recursive: true);
      }
    });

    final preferences = _FakeLocalLibraryPreferences();
    final controller = LocalController(
      scanner: _ImmediateScanner(const []),
      mediaSourceRepository: _MemoryMediaSourceRepository(),
      preferences: preferences,
    );

    await controller.navigateTo(firstDir.path);
    await controller.navigateTo(secondDir.path);
    await controller.navigateTo(firstDir.path);
    await Future<void>.delayed(Duration.zero);

    expect(controller.pathHistory, [firstDir.path, secondDir.path]);
    expect(preferences.savedRecentDirectories.last,
        [firstDir.path, secondDir.path]);
  });

  test('LocalController waits for refresh when toggling sort', () async {
    final dir = await Directory.systemTemp.createTemp('kanyingyin_sort_');
    addTearDown(() async {
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    });

    final scanner = _SortingScanner(dir.path);
    final controller = LocalController(
      scanner: scanner,
      mediaSourceRepository: _MemoryMediaSourceRepository(),
      preferences: _preferences(),
    );

    await controller.navigateTo(dir.path);
    await controller.toggleSort(LocalSortMode.size.value);

    expect(controller.sortBy, LocalSortMode.size.value);
    expect(controller.sortAscending, isTrue);
    expect(scanner.calls.last.sortMode, LocalSortMode.size);
    expect(scanner.calls.last.ascending, isTrue);
    expect(controller.items.single.name, 'size-sort.mkv');

    await controller.toggleSort(LocalSortMode.size.value);

    expect(controller.sortAscending, isFalse);
    expect(scanner.calls.last.sortMode, LocalSortMode.size);
    expect(scanner.calls.last.ascending, isFalse);
    expect(controller.items.single.name, 'size-sort-desc.mkv');
  });

  test('LocalController ignores stale poster refresh after navigation',
      () async {
    final firstDir =
        await Directory.systemTemp.createTemp('kanyingyin_poster_a_');
    final secondDir =
        await Directory.systemTemp.createTemp('kanyingyin_poster_b_');
    addTearDown(() async {
      if (await firstDir.exists()) {
        await firstDir.delete(recursive: true);
      }
      if (await secondDir.exists()) {
        await secondDir.delete(recursive: true);
      }
    });

    final scanner = _PathScanner({
      firstDir.path: [
        _item(path: '${firstDir.path}${Platform.pathSeparator}a.mkv'),
      ],
      secondDir.path: [
        _item(path: '${secondDir.path}${Platform.pathSeparator}b.mkv'),
      ],
    });
    final posterScraper = _DelayedPosterScraper();
    final controller = LocalController(
      scanner: scanner,
      metadataCoordinator: LocalLibraryMetadataCoordinator(
        posterScraper: posterScraper,
      ),
      mediaSourceRepository: _MemoryMediaSourceRepository(),
      preferences: _preferences(),
    );

    await controller.navigateTo(firstDir.path);
    final posterFetch = controller.fetchPosters();
    await posterScraper.started.future;

    await controller.navigateTo(secondDir.path);
    posterScraper.complete(const PosterScrapeResult(
      success: 1,
      failed: 0,
      skipped: 0,
      total: 1,
    ));
    await posterFetch;

    expect(controller.currentPath, secondDir.path);
    expect(controller.items.single.name, 'b.mkv');
    expect(controller.isFetchingPosters, isFalse);
    expect(scanner.scannedPaths, [
      firstDir.path,
      secondDir.path,
    ]);
  });

  test('LocalController 刷新挂起期间导航后不提交旧海报封面', () async {
    final firstDir = await Directory.systemTemp.createTemp('poster_race_a_');
    final secondDir = await Directory.systemTemp.createTemp('poster_race_b_');
    addTearDown(() async {
      if (await firstDir.exists()) await firstDir.delete(recursive: true);
      if (await secondDir.exists()) await secondDir.delete(recursive: true);
    });
    final firstVideo = '${firstDir.path}${Platform.pathSeparator}a.mkv';
    final secondVideo = '${secondDir.path}${Platform.pathSeparator}b.mkv';
    await File('${firstDir.path}${Platform.pathSeparator}cover.jpg')
        .writeAsBytes(<int>[1]);
    final repository = _MemoryMediaIndexRepository();
    await repository.saveForSource(firstDir.path, <LocalMediaIndexItem>[
      LocalMediaIndexItem(
        path: firstVideo,
        name: 'a.mkv',
        parentPath: firstDir.path,
        sourcePath: firstDir.path,
        size: 1,
        modified: DateTime(2026),
        seriesName: 'A',
        indexedAt: DateTime(2026),
      ),
    ]);
    final scanner = _PosterRefreshRaceScanner(
      firstPath: firstDir.path,
      secondPath: secondDir.path,
      firstItem: _item(path: firstVideo),
      secondItem: _item(path: secondVideo),
    );
    final scraper = _DelayedPosterScraper();
    final controller = LocalController(
      scanner: scanner,
      mediaIndexRepository: repository,
      mediaSourceRepository: _MemoryMediaSourceRepository(),
      metadataCoordinator: LocalLibraryMetadataCoordinator(
        posterScraper: scraper,
        mediaIndexRepository: repository,
      ),
      preferences: _preferences(),
    );

    await controller.navigateTo(firstDir.path);
    final pending = controller.fetchPosters();
    await scraper.started.future;
    scraper.complete(const PosterScrapeResult(
      success: 1,
      failed: 0,
      skipped: 0,
      total: 1,
    ));
    await scanner.refreshStarted.future;
    await controller.navigateTo(secondDir.path);
    scanner.completeRefresh();
    await pending;

    expect(controller.currentPath, secondDir.path);
    expect(repository.getByPath(firstVideo)?.cover, isNull);
  });

  test('LocalController 封面更新挂起期间导航后停止后续提交', () async {
    final firstDir = await Directory.systemTemp.createTemp('cover_update_a_');
    final secondDir = await Directory.systemTemp.createTemp('cover_update_b_');
    addTearDown(() async {
      if (await firstDir.exists()) await firstDir.delete(recursive: true);
      if (await secondDir.exists()) await secondDir.delete(recursive: true);
    });
    final firstVideo = '${firstDir.path}${Platform.pathSeparator}a.mkv';
    final secondVideo = '${firstDir.path}${Platform.pathSeparator}b.mkv';
    final otherVideo = '${secondDir.path}${Platform.pathSeparator}c.mkv';
    await File('${firstDir.path}${Platform.pathSeparator}cover.jpg')
        .writeAsBytes(<int>[1]);
    final repository = _DelayedUpdateMediaIndexRepository();
    await repository.saveForSource(firstDir.path, <LocalMediaIndexItem>[
      for (final path in <String>[firstVideo, secondVideo])
        LocalMediaIndexItem(
          path: path,
          name: path.split(Platform.pathSeparator).last,
          parentPath: firstDir.path,
          sourcePath: firstDir.path,
          size: 1,
          modified: DateTime(2026),
          seriesName: 'A',
          indexedAt: DateTime(2026),
        ),
    ]);
    final scraper = _DelayedPosterScraper();
    final controller = LocalController(
      scanner: _PathScanner(<String, List<LocalFileItem>>{
        firstDir.path: <LocalFileItem>[
          _item(path: firstVideo),
          _item(path: secondVideo),
        ],
        secondDir.path: <LocalFileItem>[_item(path: otherVideo)],
      }),
      mediaIndexRepository: repository,
      mediaSourceRepository: _MemoryMediaSourceRepository(),
      metadataCoordinator: LocalLibraryMetadataCoordinator(
        posterScraper: scraper,
        mediaIndexRepository: repository,
      ),
      preferences: _preferences(),
    );
    controller.reloadLocalLibraryIndex();

    await controller.navigateTo(firstDir.path);
    final pending = controller.fetchPosters();
    await scraper.started.future;
    scraper.complete(const PosterScrapeResult(
      success: 1,
      failed: 0,
      skipped: 0,
      total: 1,
    ));
    await repository.updateStarted.future;
    await controller.navigateTo(secondDir.path);
    repository.completeUpdate();
    await pending;

    expect(repository.updatedPaths, <String>[firstVideo]);
    expect(controller.localLibraryItems, hasLength(2));
    expect(controller.localLibraryItems.every((item) => item.cover == null),
        isTrue);
  });

  test('LocalController updates media info for current directory videos',
      () async {
    final dir = await Directory.systemTemp.createTemp('kanyingyin_media_info_');
    addTearDown(() async {
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    });

    final videoPath = '${dir.path}${Platform.pathSeparator}video.mkv';
    final repository = _MemoryMediaIndexRepository();
    await repository.saveForSource(
      dir.path,
      [
        LocalMediaIndexItem(
          path: videoPath,
          name: 'video.mkv',
          parentPath: dir.path,
          sourcePath: dir.path,
          size: 1024,
          modified: DateTime(2026),
          seriesName: 'video',
          indexedAt: DateTime(2026),
        ),
      ],
    );
    final controller = LocalController(
      scanner: _ImmediateScanner([
        _item(path: videoPath),
      ]),
      mediaIndexRepository: repository,
      metadataCoordinator: LocalLibraryMetadataCoordinator(
        mediaProbe: _FakeMediaProbe({
          videoPath: const LocalMediaInfo(
            duration: Duration(minutes: 24, seconds: 12),
            width: 1920,
            height: 1080,
          ),
        }),
      ),
      mediaSourceRepository: _MemoryMediaSourceRepository(),
      preferences: _preferences(),
    );

    await controller.navigateTo(dir.path);
    final updated = await controller.fetchMediaInfo();

    expect(updated, 1);
    expect(controller.items.single.formattedDuration, '24:12');
    expect(controller.items.single.formattedResolution, '1920x1080');
    expect(repository.getByPath(videoPath)?.videoWidth, 1920);
    expect(repository.getByPath(videoPath)?.videoHeight, 1080);
    expect(controller.isFetchingMediaInfo, isFalse);
  });

  test('LocalController captures thumbnails for videos without cover',
      () async {
    final dir = await Directory.systemTemp.createTemp('kanyingyin_thumbnail_');
    addTearDown(() async {
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    });

    final videoPath = '${dir.path}${Platform.pathSeparator}video.mkv';
    final controller = LocalController(
      scanner: _ImmediateScanner([
        _item(path: videoPath),
      ]),
      metadataCoordinator: LocalLibraryMetadataCoordinator(
        mediaProbe: _FakeMediaProbe(const {}),
      ),
      mediaSourceRepository: _MemoryMediaSourceRepository(),
      preferences: _preferences(),
    );

    await controller.navigateTo(dir.path);
    final updated = await controller.fetchThumbnails();
    final thumbnailPath = LocalThumbnailCache.pathForVideo(videoPath);

    expect(updated, 1);
    expect(controller.items.single.cover, thumbnailPath);
    expect(File(thumbnailPath).existsSync(), isTrue);
    expect(controller.isFetchingThumbnails, isFalse);
  });

  test('LocalController refreshes local library index for media sources',
      () async {
    final dir =
        await Directory.systemTemp.createTemp('kanyingyin_library_index_');
    addTearDown(() async {
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    });

    final video = File('${dir.path}${Platform.pathSeparator}Show S01E01.mkv');
    await video.writeAsString('video');
    final indexRepository = _MemoryMediaIndexRepository();
    final sourceRepository = _MemoryMediaSourceRepository();
    final controller = LocalController(
      scanner: _ImmediateScanner(const []),
      mediaIndexer: _FakeMediaIndexer(indexRepository),
      mediaIndexRepository: indexRepository,
      mediaSourceRepository: sourceRepository,
      preferences: _preferences(),
    );

    await controller.setRootDirectory(dir.path);
    final result = await controller.refreshLocalLibraryIndex();

    expect(result['sources'], 1);
    expect(result['total'], 1);
    expect(result['added'], 1);
    expect(controller.localLibraryVideoCount, 1);
    expect(controller.localLibrarySeriesCount, 1);
    expect(controller.libraryIndexSummary, contains('1 个视频'));
    expect(controller.isIndexingLibrary, isFalse);
    expect(sourceRepository.scanSummaries.last.videoCount, 1);
  });

  test('本地扫描完成后即使无 API Key 也执行离线 TMDB 继承', () async {
    final dir =
        await Directory.systemTemp.createTemp('kanyingyin_offline_tmdb_');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    await File('${dir.path}${Platform.pathSeparator}Show S01E02.mkv')
        .writeAsString('video');
    final indexRepository = _MemoryMediaIndexRepository();
    final service = _RecordingLocalTmdbScrapeService(indexRepository);
    final controller = LocalController(
      scanner: _ImmediateScanner(const <LocalFileItem>[]),
      mediaIndexer: _FakeMediaIndexer(indexRepository),
      mediaIndexRepository: indexRepository,
      mediaSourceRepository: _MemoryMediaSourceRepository(),
      tmdbScrapeService: service,
      tmdbApiKeyProvider: TmdbApiKeyProvider(userKeyReader: () => ''),
      tmdbAutoScrapeProvider: () => false,
      preferences: _preferences(),
    );

    await controller.setRootDirectory(dir.path);
    await controller.refreshLocalLibraryIndex();

    expect(service.offlineInheritanceCalls, 1);
    expect(service.seriesNames, isEmpty);
  });

  test('离线 TMDB 继承失败不覆盖已成功的本地索引结果', () async {
    final dir = await Directory.systemTemp
        .createTemp('kanyingyin_offline_tmdb_failure_');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    await File('${dir.path}${Platform.pathSeparator}Show S01E02.mkv')
        .writeAsString('video');
    final indexRepository = _MemoryMediaIndexRepository();
    final service = _RecordingLocalTmdbScrapeService(
      indexRepository,
      throwOnOfflineInheritance: true,
    );
    final controller = LocalController(
      scanner: _ImmediateScanner(const <LocalFileItem>[]),
      mediaIndexer: _FakeMediaIndexer(indexRepository),
      mediaIndexRepository: indexRepository,
      mediaSourceRepository: _MemoryMediaSourceRepository(),
      tmdbScrapeService: service,
      tmdbAutoScrapeProvider: () => false,
      preferences: _preferences(),
    );

    await controller.setRootDirectory(dir.path);
    final result = await controller.refreshLocalLibraryIndex();

    expect(service.offlineInheritanceCalls, 1);
    expect(result['total'], 1);
    expect(controller.localLibraryVideoCount, 1);
    expect(controller.libraryIndexSummary, contains('媒体库已更新'));
  });

  test('LocalController 使用强类型位置刷新 Android 文档来源', () async {
    final sourceRepository = _MemoryMediaSourceRepository();
    final location = MediaLocation.document(
      uri: 'content://media/document/root',
      treeUri: 'content://media/tree/root',
    );
    await sourceRepository.upsertLocation(location, displayName: '视频');
    final indexer = _RecordingLocationMediaIndexer();
    final controller = LocalController(
      scanner: _ImmediateScanner(const []),
      mediaIndexer: indexer,
      mediaIndexRepository: _MemoryMediaIndexRepository(),
      mediaSourceRepository: sourceRepository,
      preferences: _preferences(),
    );
    controller.reloadMediaSources();

    final result = await controller.refreshLocalLibraryIndex();

    expect(result['sources'], 1);
    expect(indexer.locations, <MediaLocation>[location]);
    expect(controller.mediaSources, hasLength(1));
  });

  test('LocalController 在 Android 授权失效后保留来源并标记不可用', () async {
    final sourceRepository = _MemoryMediaSourceRepository();
    final location = MediaLocation.document(
      uri: 'content://media/document/offline',
      treeUri: 'content://media/tree/offline',
    );
    await sourceRepository.upsertLocation(location, displayName: '离线视频');
    final indexedItem = LocalMediaIndexItem(
      location: MediaLocation.document(
        uri: 'content://media/document/offline/video',
        treeUri: 'content://media/tree/offline',
      ),
      parentLocation: location,
      sourceLocation: location,
      name: '离线作品.mkv',
      size: 100,
      modified: DateTime(2026),
      seriesName: '离线作品',
      indexedAt: DateTime(2026),
    );
    final indexRepository = _MemoryMediaIndexRepository();
    await indexRepository.saveForSource(location.value, [indexedItem]);
    final indexer = _RecordingLocationMediaIndexer(sourceAccessible: false);
    final controller = LocalController(
      scanner: _ImmediateScanner(const []),
      mediaIndexer: indexer,
      mediaIndexRepository: indexRepository,
      mediaSourceRepository: sourceRepository,
      preferences: _preferences(),
    );
    controller.reloadMediaSources();

    await controller.refreshLocalLibraryIndex();

    expect(controller.mediaSources, hasLength(1));
    expect(controller.isMediaSourceAvailable(controller.mediaSources.single),
        isFalse);
    expect(sourceRepository.scanSummaries, isEmpty);
    expect(
        controller.cachedLocalMediaLibrary.series.single.isAvailable, isFalse);
    expect(
        controller
            .cachedLocalMediaLibrary.series.single.episodes.single.isAvailable,
        isFalse);
  });

  test('严格刷新本地媒体库时拒绝复用正在进行的扫描', () async {
    final controller = LocalController(
      scanner: _ImmediateScanner(const []),
      mediaSourceRepository: _MemoryMediaSourceRepository(),
      preferences: _preferences(),
    );
    controller.isIndexingLibrary = true;

    await expectLater(
      controller.refreshLocalLibraryIndex(throwOnFailure: true),
      throwsA(isA<LocalLibraryScanInProgressException>()),
    );
  });

  test('严格刷新本地媒体库时向上传递索引异常', () async {
    final dir = await Directory.systemTemp.createTemp('strict_local_index_');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final sourceRepository = _MemoryMediaSourceRepository();
    final controller = LocalController(
      scanner: _ImmediateScanner(const []),
      mediaIndexer: _ThrowingMediaIndexer(),
      mediaSourceRepository: sourceRepository,
      preferences: _preferences(),
    );
    await controller.setRootDirectory(dir.path);
    await expectLater(
      controller.refreshLocalLibraryIndex(throwOnFailure: true),
      throwsA(isA<StateError>()),
    );
    expect(controller.libraryIndexSummary, '媒体库索引失败，已保留原有资料，请重试');
    expect(controller.libraryIndexFailures, hasLength(1));
    expect(controller.isIndexingLibrary, isFalse);
  });

  test('严格刷新本地媒体库时向上传递索引取消状态', () async {
    final dir = await Directory.systemTemp.createTemp('cancelled_local_index_');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final sourceRepository = _MemoryMediaSourceRepository();
    final controller = LocalController(
      scanner: _ImmediateScanner(const []),
      mediaIndexer: _CancelledMediaIndexer(),
      mediaIndexRepository: _MemoryMediaIndexRepository(),
      mediaSourceRepository: sourceRepository,
      preferences: _preferences(),
    );
    await controller.setRootDirectory(dir.path);
    final summaryCountBeforeScan = sourceRepository.scanSummaries.length;

    await expectLater(
      controller.refreshLocalLibraryIndex(throwOnFailure: true),
      throwsA(isA<LocalLibraryScanCancelledException>()),
    );
    expect(controller.libraryIndexSummary, contains('媒体库扫描已取消'));
    expect(controller.isIndexingLibrary, isFalse);
    expect(sourceRepository.scanSummaries, hasLength(summaryCountBeforeScan));
  });

  test('严格重载网盘媒体库时向上传递仓储异常', () async {
    final controller = LocalController(
      scanner: _ImmediateScanner(const []),
      mediaSourceRepository: _MemoryMediaSourceRepository(),
      cloudSourceRepository: CloudSourceRepository(
        storage: _ThrowingCloudSourceStorage(),
        credentialStore: MemoryCloudCredentialStore(),
      ),
      preferences: _preferences(),
    );

    await expectLater(
      controller.reloadCloudLibraryIndex(throwOnFailure: true),
      throwsA(isA<StateError>()),
    );
  });

  test('网盘根目录变化后本地媒体库立即过滤旧缓存和播放目标', () async {
    const source = CloudSource(
      id: 'cloud-scope',
      type: CloudSourceType.openList,
      name: '家庭网盘',
      baseUrl: 'https://drive.example.com',
      rootPaths: <String>['/B'],
    );
    final sourceRepository = CloudSourceRepository(
      storage: MemoryCloudSourceStorage(),
      credentialStore: MemoryCloudCredentialStore(),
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
    final controller = LocalController(
      cloudSourceRepository: sourceRepository,
      cloudMediaIndexRepository: indexRepository,
    );

    await controller.reloadCloudLibraryIndex(throwOnFailure: true);

    expect(
      controller.cloudLibraryItems.map((item) => item.remoteId),
      <String>['new-id'],
    );
    expect(
      controller.combinedMediaLibrary.series
          .expand((series) => series.episodes)
          .map((episode) => episode.remoteId),
      isNot(contains('old-id')),
    );
    expect(await indexRepository.getBySource(source.id), hasLength(2));
  });

  test('LocalController repairs stale local library metadata', () async {
    final dir =
        await Directory.systemTemp.createTemp('kanyingyin_init_repair_');
    addTearDown(() async {
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    });

    final video = File('${dir.path}${Platform.pathSeparator}Movie 2024 4K.mkv');
    final subtitle =
        File('${dir.path}${Platform.pathSeparator}Movie 2024 4K.ass');
    await video.writeAsString('video');
    await subtitle.writeAsString('subtitle');
    final stat = await video.stat();
    final indexRepository = _MemoryMediaIndexRepository();
    await indexRepository.saveForSource(dir.path, [
      LocalMediaIndexItem(
        path: video.path,
        name: video.path.split(Platform.pathSeparator).last,
        parentPath: dir.path,
        sourcePath: dir.path,
        size: stat.size,
        modified: stat.modified,
        seriesName: 'Movie 2024',
        episodeNumber: 4,
        pathFingerprint:
            LocalMediaIndexItem.buildPathFingerprint(video.path, stat),
        derivedMetadataVersion: 0,
        indexedAt: DateTime(2026),
      ),
    ]);
    final controller = LocalController(
      scanner: _ImmediateScanner(const []),
      mediaIndexRepository: indexRepository,
      mediaSourceRepository: _MemoryMediaSourceRepository(),
      preferences: _preferences(),
    );

    final refreshed = await controller.refreshLocalLibraryDerivedMetadata();

    expect(refreshed, 1);
    final item = controller.localLibraryItems.single;
    expect(item.hasCurrentDerivedMetadata, isTrue);
    expect(item.episodeNumber, isNull);
    expect(item.subtitlePath, subtitle.path);
  });

  test('LocalController resolves indexed series name from video paths',
      () async {
    final repository = _MemoryMediaIndexRepository();
    final item = LocalMediaIndexItem(
      path: r'D:\Video\Movie.mkv',
      name: 'Movie.mkv',
      parentPath: r'D:\Video',
      sourcePath: r'D:\Video',
      size: 100,
      modified: DateTime(2026),
      seriesName: '电影名称',
      indexedAt: DateTime(2026),
    );
    await repository.saveForSource(item.sourcePath, [item]);
    final controller = LocalController(
      scanner: _ImmediateScanner(const []),
      mediaIndexRepository: repository,
      mediaSourceRepository: _MemoryMediaSourceRepository(),
      preferences: _preferences(),
    );
    await controller.refreshLocalLibraryDerivedMetadata();

    expect(
      controller.indexedSeriesNameForPaths([r'd:\video\movie.mkv']),
      '电影名称',
    );
    expect(controller.indexedSeriesNameForPaths([r'D:\Other.mkv']), isNull);
  });

  test('LocalController 为单季媒体生成电视剧草稿和季度提示', () async {
    final repository = _MemoryMediaIndexRepository();
    final item = LocalMediaIndexItem(
      path: r'D:\Video\Show.S02E03.mkv',
      name: 'Show.S02E03.mkv',
      parentPath: r'D:\Video',
      sourcePath: r'D:\Video',
      size: 100,
      modified: DateTime(2026),
      seriesName: '神探夏洛克',
      seasonNumber: 2,
      episodeNumber: 3,
      tmdb: TmdbMetadata(
        id: 42,
        mediaType: TmdbMediaType.tv,
        title: '神探夏洛克',
        releaseDate: '2012-01-01',
        language: 'zh-CN',
        matchedAt: DateTime(2026),
        matchConfidence: 1,
      ),
      indexedAt: DateTime(2026),
    );
    await repository
        .saveForSource(item.sourcePath, <LocalMediaIndexItem>[item]);
    final controller = LocalController(
      scanner: _ImmediateScanner(const []),
      mediaIndexRepository: repository,
      mediaSourceRepository: _MemoryMediaSourceRepository(),
      preferences: _preferences(),
    );
    await controller.init();

    final draft = controller.localTmdbDraftForPaths(
      originalName: '神探夏洛克 S02',
      paths: <String>[item.path],
    );

    expect(draft.searchTitle, '神探夏洛克');
    expect(draft.mediaTypeMode, TmdbMediaTypeMode.tv);
    expect(draft.year, 2012);
    expect(draft.seasonNumber, 2);
    expect(draft.episodeNumber, 3);
  });

  test('LocalController 启动时保留旧索引缺少集名的匹配，混合批次只发出未匹配文件', () async {
    final repository = _MemoryMediaIndexRepository();
    final item = LocalMediaIndexItem(
      path: r'D:\Video\Show.S01E01.mkv',
      name: 'Show.S01E01.mkv',
      parentPath: r'D:\Video',
      sourcePath: r'D:\Video',
      size: 100,
      modified: DateTime(2026),
      seriesName: '异世界悠闲农家',
      seasonNumber: 1,
      episodeNumber: 1,
      tmdb: TmdbMetadata(
        id: 196285,
        mediaType: TmdbMediaType.tv,
        title: '异世界悠闲农家',
        language: 'zh-CN',
        matchedAt: DateTime(2026),
        matchConfidence: 1,
        seasons: const <TmdbSeasonMetadata>[
          TmdbSeasonMetadata(
            id: 19628501,
            seasonNumber: 1,
            name: '第 1 季',
            episodeCount: 12,
          ),
        ],
      ),
      scrapeStatus: TmdbScrapeStatus.matched,
      tmdbRuleVersion: currentTmdbRuleVersion,
      indexedAt: DateTime(2026),
    );
    await repository
        .saveForSource(item.sourcePath, <LocalMediaIndexItem>[item]);
    final scrapeService = _RecordingLocalTmdbScrapeService(repository);
    final controller = LocalController(
      scanner: _ImmediateScanner(const <LocalFileItem>[]),
      mediaIndexRepository: repository,
      mediaSourceRepository: _MemoryMediaSourceRepository(),
      preferences: _preferences(),
      tmdbApiKeyProvider: TmdbApiKeyProvider(userKeyReader: () => 'key'),
      tmdbScrapeService: scrapeService,
    );

    await controller.init();
    await Future<void>.delayed(Duration.zero);

    expect(controller.localLibraryItems.single, same(item));
    expect(scrapeService.seriesNames, isEmpty);
    expect(scrapeService.classified, isEmpty);
    final added = item.copyWith(
      path: r'D:\Video\Show.S01E02.mkv',
      name: 'Show.S01E02.mkv',
      episodeNumber: 2,
      clearTmdb: true,
      scrapeStatus: TmdbScrapeStatus.none,
    );
    await repository.saveForSource(item.sourcePath, [item, added]);
    await controller.init();
    await scrapeService.started.future.timeout(const Duration(seconds: 2));
    await Future<void>.delayed(Duration.zero);
    expect(scrapeService.seriesNames, <String>['异世界悠闲农家']);
    expect(scrapeService.requestedIds.single, {added.id});
    expect(scrapeService.classified, isEmpty);
  });

  test('LocalController 为跨季媒体隐藏单一季度和集数提示', () async {
    final repository = _MemoryMediaIndexRepository();
    final items = <LocalMediaIndexItem>[
      LocalMediaIndexItem(
        path: r'D:\Video\Show.S01E01.mkv',
        name: 'Show.S01E01.mkv',
        parentPath: r'D:\Video',
        sourcePath: r'D:\Video',
        size: 100,
        modified: DateTime(2026),
        seriesName: '连续剧',
        seasonNumber: 1,
        episodeNumber: 1,
        indexedAt: DateTime(2026),
      ),
      LocalMediaIndexItem(
        path: r'D:\Video\Show.S02E01.mkv',
        name: 'Show.S02E01.mkv',
        parentPath: r'D:\Video',
        sourcePath: r'D:\Video',
        size: 100,
        modified: DateTime(2026),
        seriesName: '连续剧',
        seasonNumber: 2,
        episodeNumber: 1,
        indexedAt: DateTime(2026),
      ),
    ];
    await repository.saveForSource(r'D:\Video', items);
    final controller = LocalController(
      scanner: _ImmediateScanner(const []),
      mediaIndexRepository: repository,
      mediaSourceRepository: _MemoryMediaSourceRepository(),
      preferences: _preferences(),
    );
    await controller.init();

    final draft = controller.localTmdbDraftForPaths(
      originalName: '连续剧',
      paths: items.map((item) => item.path),
    );

    expect(draft.mediaTypeMode, TmdbMediaTypeMode.tv);
    expect(draft.seasonNumber, isNull);
    expect(draft.episodeNumber, 1);
  });

  test('LocalController 为电影草稿使用自动类型且不显示季集提示', () async {
    final repository = _MemoryMediaIndexRepository();
    final item = LocalMediaIndexItem(
      path: r'D:\Video\Movie.mkv',
      name: 'Movie.mkv',
      parentPath: r'D:\Video',
      sourcePath: r'D:\Video',
      size: 100,
      modified: DateTime(2026),
      seriesName: '流浪地球',
      tmdb: TmdbMetadata(
        id: 1,
        mediaType: TmdbMediaType.movie,
        title: '流浪地球',
        releaseDate: '2019-02-05',
        language: 'zh-CN',
        matchedAt: DateTime(2026),
        matchConfidence: 1,
      ),
      indexedAt: DateTime(2026),
    );
    await repository
        .saveForSource(item.sourcePath, <LocalMediaIndexItem>[item]);
    final controller = LocalController(
      scanner: _ImmediateScanner(const []),
      mediaIndexRepository: repository,
      mediaSourceRepository: _MemoryMediaSourceRepository(),
      preferences: _preferences(),
    );
    await controller.init();

    final draft = controller.localTmdbDraftForPaths(
      originalName: '流浪地球',
      paths: <String>[item.path],
    );

    expect(draft.mediaTypeMode, TmdbMediaTypeMode.auto);
    expect(draft.year, 2019);
    expect(draft.seasonNumber, isNull);
    expect(draft.episodeNumber, isNull);
  });

  test('LocalController 将本地准备搜索转发给只读 TMDB 服务', () async {
    final repository = _MemoryMediaIndexRepository();
    final item = LocalMediaIndexItem(
      path: r'D:\Video\Movie.mkv',
      name: 'Movie.mkv',
      parentPath: r'D:\Video',
      sourcePath: r'D:\Video',
      size: 100,
      modified: DateTime(2026),
      seriesName: '流浪地球',
      indexedAt: DateTime(2026),
    );
    await repository
        .saveForSource(item.sourcePath, <LocalMediaIndexItem>[item]);
    final client = _RecordingTmdbClient();
    final controller = LocalController(
      scanner: _ImmediateScanner(const []),
      mediaIndexRepository: repository,
      mediaSourceRepository: _MemoryMediaSourceRepository(),
      preferences: _preferences(),
      tmdbApiKeyProvider: TmdbApiKeyProvider(
        userKeyReader: () => 'configured-key',
      ),
      tmdbScrapeService: LocalTmdbScrapeService(
        indexRepository: repository,
        metadataRepository: _MemoryTmdbMetadataRepository(),
        clientFactory: (_) => client,
      ),
    );

    final outcome = await controller.searchLocalTmdb(
      '流浪地球',
      const TmdbPreparedSearchRequest(
        queryTitle: 'The Wandering Earth',
        queryYear: 2019,
        mediaTypeMode: TmdbMediaTypeMode.movie,
        options: TmdbScrapeOptions.defaults(),
      ),
    );

    expect(outcome.ranked.candidates, hasLength(1));
    expect(client.lastQuery, 'The Wandering Earth');
    expect(client.lastMediaType, TmdbMediaType.movie);
  });

  test('LocalController 为不同季度选择对应季度海报并回退作品总海报', () {
    final metadata = TmdbMetadata(
      id: 42,
      mediaType: TmdbMediaType.tv,
      title: '测试剧集',
      posterUrl: '/show.jpg',
      language: 'zh-CN',
      matchedAt: DateTime(2026),
      matchConfidence: 1,
      seasons: const <TmdbSeasonMetadata>[
        TmdbSeasonMetadata(
          id: 101,
          seasonNumber: 1,
          name: '第 1 季',
          episodeCount: 10,
          posterUrl: '/season-1.jpg',
        ),
        TmdbSeasonMetadata(
          id: 102,
          seasonNumber: 2,
          name: '第 2 季',
          episodeCount: 10,
          posterUrl: '/season-2.jpg',
        ),
      ],
    );
    LocalMediaIndexItem seasonItem(String path, int seasonNumber) {
      return LocalMediaIndexItem(
        path: path,
        name: path.split(r'\').last,
        parentPath: r'D:\Video',
        sourcePath: r'D:\Video',
        size: 100,
        modified: DateTime(2026),
        seriesName: '测试剧集',
        seasonNumber: seasonNumber,
        tmdb: metadata,
        indexedAt: DateTime(2026),
      );
    }

    final season1 = seasonItem(r'D:\Video\S01E01.mkv', 1);
    final season2 = seasonItem(r'D:\Video\S02E01.mkv', 2);
    final season3 = seasonItem(r'D:\Video\S03E01.mkv', 3);
    final controller = LocalController(
      scanner: _ImmediateScanner(const []),
      mediaIndexRepository: _MemoryMediaIndexRepository(),
      mediaSourceRepository: _MemoryMediaSourceRepository(),
      preferences: _preferences(),
    );
    controller.localLibraryItems.addAll(<LocalMediaIndexItem>[
      season1,
      season2,
      season3,
    ]);

    expect(
      controller.tmdbPosterUrlForPaths(<String>[season1.path]),
      'https://image.tmdb.org/t/p/w780/season-1.jpg',
    );
    expect(
      controller.tmdbPosterUrlForPaths(<String>[season2.path]),
      'https://image.tmdb.org/t/p/w780/season-2.jpg',
    );
    expect(
      controller.tmdbPosterUrlForPaths(<String>[season3.path]),
      'https://image.tmdb.org/t/p/w780/show.jpg',
    );
  });

  test('类型补齐期间暴露进度且部分失败保留重试提示', () async {
    final service = _ControlledGenreBackfillService();
    final controller = LocalController(
      scanner: _ImmediateScanner(const <LocalFileItem>[]),
      mediaIndexRepository: _MemoryMediaIndexRepository(),
      mediaSourceRepository: _MemoryMediaSourceRepository(),
      preferences: _preferences(),
      tmdbApiKeyProvider: TmdbApiKeyProvider(userKeyReader: () => 'key'),
      genreBackfillService: service,
    );

    final refresh = controller.refreshLibraryGenres();
    await Future<void>.delayed(Duration.zero);
    expect(controller.isRefreshingLibraryGenres, isTrue);
    expect(controller.libraryGenreRefreshProgress, '正在补齐类型 1/1');

    service.complete(
      const LibraryGenreBackfillResult(updatedWorks: 1, failedWorks: 1),
    );
    final result = await refresh;

    expect(result.updatedWorks, 1);
    expect(controller.isRefreshingLibraryGenres, isFalse);
    expect(controller.libraryGenreRefreshProgress, '已更新 1 个作品类型');
    expect(controller.libraryGenreRefreshError, '1 个作品暂时无法更新');
  });
}

class _ControlledGenreBackfillService extends LibraryGenreBackfillService {
  _ControlledGenreBackfillService()
      : super(
          localRepository: _MemoryMediaIndexRepository(),
          cloudRepository: CloudMediaIndexRepository(
            storage: MemoryCloudMediaIndexStorage(),
          ),
          workRepository: CloudWorkTmdbRepository(
            storage: MemoryCloudWorkTmdbStorage(),
          ),
          clientFactory: (_) => _NeverTmdbClient(),
        );

  final Completer<LibraryGenreBackfillResult> _completer =
      Completer<LibraryGenreBackfillResult>();

  @override
  Future<LibraryGenreBackfillResult> backfill({
    required String apiKey,
    required List<LocalMediaIndexItem> localItems,
    required List<CloudMediaIndexItem> cloudItems,
    void Function(int current, int total)? onProgress,
  }) {
    onProgress?.call(1, 1);
    return _completer.future;
  }

  void complete(LibraryGenreBackfillResult result) {
    _completer.complete(result);
  }
}

class _RecordingLocalTmdbScrapeService extends LocalTmdbScrapeService {
  _RecordingLocalTmdbScrapeService(
    _MemoryMediaIndexRepository repository, {
    this.throwOnOfflineInheritance = false,
  }) : super(
          indexRepository: repository,
          metadataRepository: _MemoryTmdbMetadataRepository(),
          clientFactory: (_) => _NeverTmdbClient(),
        );

  final Completer<void> started = Completer<void>();
  final List<String> seriesNames = <String>[];
  final List<Set<String>?> requestedIds = [];
  final List<String> classified = [];
  final bool throwOnOfflineInheritance;
  int offlineInheritanceCalls = 0;

  @override
  Future<void> classifyExistingSeries({
    required String seriesName,
    Set<String>? itemIds,
  }) async {
    classified.add(seriesName);
  }

  @override
  Future<int> inheritMatchedSeriesMetadata() async {
    offlineInheritanceCalls++;
    if (throwOnOfflineInheritance) {
      throw StateError('离线继承写入失败');
    }
    return 0;
  }

  @override
  Future<TmdbScrapeResult> scrapeSeries({
    required String apiKey,
    required String seriesName,
    TmdbMediaType? mediaType,
    Set<String>? itemIds,
    bool force = false,
    TmdbScrapeOptions options = const TmdbScrapeOptions.defaults(),
  }) async {
    seriesNames.add(seriesName);
    requestedIds.add(itemIds);
    if (!started.isCompleted) started.complete();
    return const TmdbScrapeResult(status: TmdbScrapeStatus.matched);
  }
}

class _NeverTmdbClient implements ITmdbClient {
  @override
  Future<TmdbMetadata> details(
    int id,
    TmdbMediaType mediaType, {
    String language = 'zh-CN',
  }) {
    throw UnimplementedError();
  }

  @override
  Future<List<TmdbMetadata>> search(
    String query,
    TmdbMediaType mediaType, {
    String language = 'zh-CN',
  }) {
    throw UnimplementedError();
  }
}

LocalFileItem _item({required String path}) {
  return LocalFileItem(
    path: path,
    name: path.split(Platform.pathSeparator).last,
    size: 1024,
    modified: DateTime(2026),
    isDirectory: false,
    isVideo: true,
  );
}

LocalFileItem _dirItem({required String path}) {
  return LocalFileItem(
    path: path,
    name: path.split(Platform.pathSeparator).last,
    size: 0,
    modified: DateTime(2026),
    isDirectory: true,
    isVideo: false,
  );
}

_FakeLocalLibraryPreferences _preferences() {
  return _FakeLocalLibraryPreferences();
}

class _FakeLocalLibraryPreferences implements ILocalLibraryPreferences {
  _FakeLocalLibraryPreferences({
    this.throwOnLastDirectory = false,
    this.throwOnDefaultPath = false,
  });

  final bool throwOnLastDirectory;
  final bool throwOnDefaultPath;
  String _lastLocalDirectory = '';
  String _defaultPath = '';
  List<String> _recentDirectories = <String>[];
  final savedRecentDirectories = <List<String>>[];

  @override
  String get lastLocalDirectory => _lastLocalDirectory;

  @override
  String get defaultPath => _defaultPath;

  @override
  List<String> get recentDirectories => List<String>.of(_recentDirectories);

  @override
  Future<void> saveLastLocalDirectory(String path) async {
    if (throwOnLastDirectory) throw Exception('storage unavailable');
    _lastLocalDirectory = path;
  }

  @override
  Future<void> saveDefaultPath(String path) async {
    if (throwOnDefaultPath) throw Exception('settings unavailable');
    _defaultPath = path;
  }

  @override
  Future<void> saveRecentDirectories(List<String> paths) async {
    _recentDirectories = List<String>.of(paths);
    savedRecentDirectories.add(List<String>.of(paths));
  }
}

class _DelayedScanner implements ILocalMediaScanner {
  final _pending = <String, Completer<LocalScanResult>>{};
  final _started = <String, Completer<void>>{};
  final _cancellations = <String, bool Function()>{};

  bool cancelled(String path) => _cancellations[path]!();

  @override
  Future<LocalScanResult> scan(
    String path, {
    required LocalSortMode sortMode,
    required bool ascending,
    bool Function()? isCancelled,
  }) {
    _cancellations[path] = isCancelled ?? () => false;
    final completer = Completer<LocalScanResult>();
    _pending[path] = completer;
    _started.putIfAbsent(path, Completer<void>.new).complete();
    return completer.future;
  }

  Future<void> waitFor(String path) {
    return _started.putIfAbsent(path, Completer<void>.new).future;
  }

  void complete(String path, List<LocalFileItem> items) {
    _pending.remove(path)!.complete(LocalScanResult(
          currentPath: path,
          items: items,
          skippedCount: 0,
        ));
  }
}

class _ImmediateScanner implements ILocalMediaScanner {
  _ImmediateScanner(this.items);

  final List<LocalFileItem> items;

  @override
  Future<LocalScanResult> scan(
    String path, {
    required LocalSortMode sortMode,
    required bool ascending,
    bool Function()? isCancelled,
  }) async {
    return LocalScanResult(
      currentPath: path,
      items: items,
      skippedCount: 0,
    );
  }
}

class _ImmediateResultScanner implements ILocalMediaScanner {
  _ImmediateResultScanner(this.result);

  final LocalScanResult result;

  @override
  Future<LocalScanResult> scan(
    String path, {
    required LocalSortMode sortMode,
    required bool ascending,
    bool Function()? isCancelled,
  }) async {
    return result;
  }
}

class _SortingScanner implements ILocalMediaScanner {
  _SortingScanner(this.rootPath);

  final String rootPath;
  final List<_ScanCall> calls = [];

  @override
  Future<LocalScanResult> scan(
    String path, {
    required LocalSortMode sortMode,
    required bool ascending,
    bool Function()? isCancelled,
  }) async {
    calls.add(_ScanCall(sortMode, ascending));
    final suffix = sortMode == LocalSortMode.size
        ? ascending
            ? 'size-sort.mkv'
            : 'size-sort-desc.mkv'
        : 'name-sort.mkv';
    return LocalScanResult(
      currentPath: path,
      items: [_item(path: '$rootPath${Platform.pathSeparator}$suffix')],
      skippedCount: 0,
    );
  }
}

class _PathScanner implements ILocalMediaScanner {
  _PathScanner(this.itemsByPath);

  final Map<String, List<LocalFileItem>> itemsByPath;
  final List<String> scannedPaths = [];

  @override
  Future<LocalScanResult> scan(
    String path, {
    required LocalSortMode sortMode,
    required bool ascending,
    bool Function()? isCancelled,
  }) async {
    scannedPaths.add(path);
    return LocalScanResult(
      currentPath: path,
      items: itemsByPath[path] ?? const [],
      skippedCount: 0,
    );
  }
}

class _PosterRefreshRaceScanner implements ILocalMediaScanner {
  _PosterRefreshRaceScanner({
    required this.firstPath,
    required this.secondPath,
    required this.firstItem,
    required this.secondItem,
  });

  final String firstPath;
  final String secondPath;
  final LocalFileItem firstItem;
  final LocalFileItem secondItem;
  final refreshStarted = Completer<void>();
  final _refreshResult = Completer<LocalScanResult>();
  var _firstScanCount = 0;

  @override
  Future<LocalScanResult> scan(
    String path, {
    required LocalSortMode sortMode,
    required bool ascending,
    bool Function()? isCancelled,
  }) {
    if (path == secondPath) {
      return Future<LocalScanResult>.value(LocalScanResult(
        currentPath: path,
        items: <LocalFileItem>[secondItem],
        skippedCount: 0,
      ));
    }
    _firstScanCount++;
    if (_firstScanCount == 1) {
      return Future<LocalScanResult>.value(LocalScanResult(
        currentPath: path,
        items: <LocalFileItem>[firstItem],
        skippedCount: 0,
      ));
    }
    refreshStarted.complete();
    return _refreshResult.future;
  }

  void completeRefresh() {
    _refreshResult.complete(LocalScanResult(
      currentPath: firstPath,
      items: <LocalFileItem>[firstItem],
      skippedCount: 0,
    ));
  }
}

class _DelayedPosterScraper implements ILocalPosterScraper {
  final started = Completer<void>();
  final _result = Completer<PosterScrapeResult>();

  @override
  Future<PosterScrapeResult> scrapeMissingPosters(
    List<LocalFileItem> items, {
    PosterScrapeProgressCallback? onProgress,
    FallbackCoverProvider? fallbackCover,
  }) {
    if (!started.isCompleted) {
      started.complete();
    }
    onProgress?.call(PosterScrapeProgress(
      phase: PosterScrapePhase.searching,
      current: 1,
      total: items.length,
      fileName: items.isEmpty ? '' : items.first.name,
      progress: 0.5,
    ));
    return _result.future;
  }

  void complete(PosterScrapeResult result) {
    _result.complete(result);
  }
}

class _FakeMediaProbe implements ILocalMediaProbe {
  const _FakeMediaProbe(this.infoByPath);

  final Map<String, LocalMediaInfo> infoByPath;

  @override
  Future<LocalMediaInfo> probe(String filePath) async {
    return infoByPath[filePath] ?? const LocalMediaInfo();
  }

  @override
  Future<String?> captureThumbnail(String filePath, String outputPath) async {
    final outputFile = File(outputPath);
    await outputFile.parent.create(recursive: true);
    await outputFile.writeAsBytes([1, 2, 3]);
    return outputFile.path;
  }
}

class _ScanCall {
  const _ScanCall(this.sortMode, this.ascending);

  final LocalSortMode sortMode;
  final bool ascending;
}

class _FailingMediaSourceRepository extends _MemoryMediaSourceRepository {
  @override
  Future<LocalMediaSource> upsertPath(String path) async =>
      throw StateError('保存失败');
}

class _MemoryMediaSourceRepository extends ILocalMediaSourceRepository {
  final List<String> upsertedPaths = [];
  final List<_ScanSummaryCall> scanSummaries = [];
  final List<LocalMediaSource> _sources = [];

  @override
  List<LocalMediaSource> getAll() {
    final sources = List<LocalMediaSource>.of(_sources);
    sources.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return sources;
  }

  @override
  LocalMediaSource? getByPath(String path) {
    final id = LocalMediaSource.idForPath(path);
    for (final source in _sources) {
      if (source.id == id) return source;
    }
    return null;
  }

  @override
  LocalMediaSource? getByLocation(MediaLocation location) {
    for (final source in _sources) {
      if (source.location == location) return source;
    }
    return null;
  }

  @override
  Future<LocalMediaSource> upsertPath(String path) async {
    upsertedPaths.add(path);
    final source = LocalMediaSource.fromPath(path);
    final index = _sources.indexWhere((item) => item.id == source.id);
    if (index >= 0) {
      _sources[index] = _sources[index].copyWith(
        updatedAt: source.updatedAt,
        enabled: true,
      );
      return _sources[index];
    }
    _sources.insert(0, source);
    return source;
  }

  @override
  Future<LocalMediaSource> upsertLocation(
    MediaLocation location, {
    required String displayName,
  }) async {
    if (location.isFile) return upsertPath(location.value);
    final source = LocalMediaSource.fromLocation(
      location,
      displayName: displayName,
    );
    final index = _sources.indexWhere((item) => item.id == source.id);
    if (index >= 0) {
      _sources[index] = _sources[index].copyWith(
        updatedAt: source.updatedAt,
        enabled: true,
      );
      return _sources[index];
    }
    _sources.insert(0, source);
    return source;
  }

  @override
  Future<bool> removePath(String path) async {
    final id = LocalMediaSource.idForPath(path);
    final before = _sources.length;
    _sources.removeWhere((source) => source.id == id);
    return _sources.length != before;
  }

  @override
  Future<bool> removeLocation(MediaLocation location) async {
    if (location.isFile) return removePath(location.value);
    final before = _sources.length;
    _sources.removeWhere((source) => source.location == location);
    return before != _sources.length;
  }

  @override
  Future<void> updateScanSummary({
    required String path,
    required int fileCount,
    required int videoCount,
    required int directoryCount,
    required int skippedCount,
  }) async {
    scanSummaries.add(_ScanSummaryCall(
      path: path,
      fileCount: fileCount,
      videoCount: videoCount,
      directoryCount: directoryCount,
      skippedCount: skippedCount,
    ));
    final now = DateTime.now();
    final id = LocalMediaSource.idForPath(path);
    final index = _sources.indexWhere((source) => source.id == id);
    final source = index >= 0
        ? _sources[index].copyWith(
            updatedAt: now,
            lastScannedAt: now,
            fileCount: fileCount,
            videoCount: videoCount,
            directoryCount: directoryCount,
            skippedCount: skippedCount,
          )
        : LocalMediaSource.fromPath(path).copyWith(
            updatedAt: now,
            lastScannedAt: now,
            fileCount: fileCount,
            videoCount: videoCount,
            directoryCount: directoryCount,
            skippedCount: skippedCount,
          );
    if (index >= 0) {
      _sources[index] = source;
    } else {
      _sources.insert(0, source);
    }
  }

  @override
  Future<void> updateScanSummaryForLocation({
    required MediaLocation location,
    required int fileCount,
    required int videoCount,
    required int directoryCount,
    required int skippedCount,
  }) async {
    if (location.isFile) {
      return updateScanSummary(
        path: location.value,
        fileCount: fileCount,
        videoCount: videoCount,
        directoryCount: directoryCount,
        skippedCount: skippedCount,
      );
    }
    scanSummaries.add(_ScanSummaryCall(
      path: location.value,
      fileCount: fileCount,
      videoCount: videoCount,
      directoryCount: directoryCount,
      skippedCount: skippedCount,
    ));
    final index = _sources.indexWhere(
      (source) => source.location == location,
    );
    if (index >= 0) {
      final now = DateTime.now();
      _sources[index] = _sources[index].copyWith(
        updatedAt: now,
        lastScannedAt: now,
        fileCount: fileCount,
        videoCount: videoCount,
        directoryCount: directoryCount,
        skippedCount: skippedCount,
      );
    }
  }
}

class _ScanSummaryCall {
  const _ScanSummaryCall({
    required this.path,
    required this.fileCount,
    required this.videoCount,
    required this.directoryCount,
    required this.skippedCount,
  });

  final String path;
  final int fileCount;
  final int videoCount;
  final int directoryCount;
  final int skippedCount;
}

class _FakeMediaIndexer implements ILocalMediaIndexer {
  _FakeMediaIndexer(this.repository);

  final _MemoryMediaIndexRepository repository;

  @override
  Future<LocalMediaIndexResult> indexSource(
    String sourcePath, {
    LocalMediaIndexProgressCallback? onProgress,
    bool enrichMediaInfo = false,
    bool generateThumbnails = false,
    LocalMediaIndexCancelChecker? isCancelled,
    LocalMediaIndexCheckpoint? checkpoint,
  }) async {
    final file = Directory(sourcePath)
        .listSync()
        .whereType<File>()
        .firstWhere((file) => file.path.endsWith('.mkv'));
    final stat = await file.stat();
    onProgress?.call(LocalMediaIndexProgress(
      sourcePath: sourcePath,
      currentPath: file.path,
      current: 1,
      total: 1,
      phase: LocalMediaIndexPhase.indexing,
    ));
    final item = LocalMediaIndexItem.fromFile(
      file: file,
      stat: stat,
      sourcePath: sourcePath,
      indexedAt: DateTime(2026),
    );
    await repository.saveForSource(sourcePath, [item]);
    return LocalMediaIndexResult(
      sourcePath: sourcePath,
      items: [item],
      addedCount: 1,
      updatedCount: 0,
      reusedCount: 0,
      removedCount: 0,
      skippedCount: 0,
    );
  }
}

class _RecordingLocationMediaIndexer
    implements ILocalMediaIndexer, ILocalMediaLocationIndexer {
  _RecordingLocationMediaIndexer({this.sourceAccessible = true});

  final bool sourceAccessible;
  final List<MediaLocation> locations = <MediaLocation>[];

  @override
  Future<LocalMediaIndexResult> indexSource(
    String sourcePath, {
    LocalMediaIndexProgressCallback? onProgress,
    bool enrichMediaInfo = false,
    bool generateThumbnails = false,
    LocalMediaIndexCancelChecker? isCancelled,
    LocalMediaIndexCheckpoint? checkpoint,
  }) {
    throw StateError('Android 文档来源不应降级为文件路径');
  }

  @override
  Future<LocalMediaIndexResult> indexSourceLocation(
    MediaLocation sourceLocation, {
    LocalMediaIndexProgressCallback? onProgress,
    bool enrichMediaInfo = false,
    bool generateThumbnails = false,
    LocalMediaIndexCancelChecker? isCancelled,
    LocalMediaIndexCheckpoint? checkpoint,
  }) async {
    locations.add(sourceLocation);
    return LocalMediaIndexResult(
      sourcePath: sourceLocation.value,
      items: const <LocalMediaIndexItem>[],
      addedCount: 0,
      updatedCount: 0,
      reusedCount: 0,
      removedCount: 0,
      skippedCount: 0,
      sourceAccessible: sourceAccessible,
    );
  }
}

class _DelayedMediaIndexer implements ILocalMediaIndexer {
  _DelayedMediaIndexer(this.item);

  final LocalMediaIndexItem item;
  final started = Completer<void>();
  final _completion = Completer<void>();

  void complete() => _completion.complete();

  @override
  Future<LocalMediaIndexResult> indexSource(
    String sourcePath, {
    LocalMediaIndexProgressCallback? onProgress,
    bool enrichMediaInfo = false,
    bool generateThumbnails = false,
    LocalMediaIndexCancelChecker? isCancelled,
    LocalMediaIndexCheckpoint? checkpoint,
  }) async {
    started.complete();
    await _completion.future;
    return LocalMediaIndexResult(
      sourcePath: sourcePath,
      items: [item],
      addedCount: 0,
      updatedCount: 0,
      reusedCount: 1,
      removedCount: 0,
      skippedCount: 0,
    );
  }
}

class _ThrowingMediaIndexer implements ILocalMediaIndexer {
  @override
  Future<LocalMediaIndexResult> indexSource(
    String sourcePath, {
    LocalMediaIndexProgressCallback? onProgress,
    bool enrichMediaInfo = false,
    bool generateThumbnails = false,
    LocalMediaIndexCancelChecker? isCancelled,
    LocalMediaIndexCheckpoint? checkpoint,
  }) async {
    throw StateError('模拟索引失败');
  }
}

class _CancelledMediaIndexer implements ILocalMediaIndexer {
  @override
  Future<LocalMediaIndexResult> indexSource(
    String sourcePath, {
    LocalMediaIndexProgressCallback? onProgress,
    bool enrichMediaInfo = false,
    bool generateThumbnails = false,
    LocalMediaIndexCancelChecker? isCancelled,
    LocalMediaIndexCheckpoint? checkpoint,
  }) async {
    return LocalMediaIndexResult(
      sourcePath: sourcePath,
      items: const <LocalMediaIndexItem>[],
      addedCount: 0,
      updatedCount: 0,
      reusedCount: 0,
      removedCount: 0,
      skippedCount: 0,
      cancelled: true,
    );
  }
}

CloudMediaIndexItem _scopedCloudEpisode(
  String sourceId,
  String remoteId,
  String remotePath,
  String seriesName,
) =>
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
    );

class _ThrowingCloudSourceStorage implements CloudSourceStorage {
  @override
  Object get synchronizationIdentity => this;

  @override
  Future<List<Map<String, dynamic>>> read() async {
    throw StateError('模拟网盘索引重载失败');
  }

  @override
  Future<void> write(List<Map<String, dynamic>> sources) async {}
}

class _MemoryMediaIndexRepository extends ILocalMediaIndexRepository {
  final _items = <String, LocalMediaIndexItem>{};
  final _fingerprints = <String, Map<String, String>>{};

  @override
  List<LocalMediaIndexItem> getAll() {
    return _items.values.toList();
  }

  @override
  List<LocalMediaIndexItem> getBySourcePath(String sourcePath) {
    final sourceId = LocalMediaIndexItem.normalizePath(sourcePath);
    return _items.values
        .where((item) =>
            LocalMediaIndexItem.normalizePath(item.sourcePath) == sourceId)
        .toList(growable: false);
  }

  @override
  LocalMediaIndexItem? getByPath(String path) {
    return _items[LocalMediaIndexItem.normalizePath(path)];
  }

  @override
  Map<String, String> getDirectoryFingerprints(String sourcePath) {
    return Map<String, String>.from(
      _fingerprints[LocalMediaIndexItem.normalizePath(sourcePath)] ??
          const <String, String>{},
    );
  }

  @override
  Future<void> saveForSource(
    String sourcePath,
    List<LocalMediaIndexItem> items,
  ) async {
    final sourceId = LocalMediaIndexItem.normalizePath(sourcePath);
    _items.removeWhere(
      (_, item) =>
          LocalMediaIndexItem.normalizePath(item.sourcePath) == sourceId,
    );
    for (final item in items) {
      _items[item.id] = item;
    }
  }

  @override
  Future<void> updateItem(LocalMediaIndexItem item) async {
    _items[item.id] = item;
  }

  @override
  Future<void> saveDirectoryFingerprints(
    String sourcePath,
    Map<String, String> fingerprints,
  ) async {
    _fingerprints[LocalMediaIndexItem.normalizePath(sourcePath)] =
        Map<String, String>.from(fingerprints);
  }

  @override
  Future<void> removeSource(String sourcePath) async {
    final sourceId = LocalMediaIndexItem.normalizePath(sourcePath);
    _items.removeWhere(
      (_, item) =>
          LocalMediaIndexItem.normalizePath(item.sourcePath) == sourceId,
    );
    _fingerprints.remove(sourceId);
  }

  @override
  Future<void> clear() async {
    _items.clear();
    _fingerprints.clear();
  }
}

class _DelayedUpdateMediaIndexRepository extends _MemoryMediaIndexRepository {
  final updateStarted = Completer<void>();
  final _allowUpdate = Completer<void>();
  final updatedPaths = <String>[];

  @override
  Future<void> updateItem(LocalMediaIndexItem item) async {
    updatedPaths.add(item.path);
    if (updatedPaths.length == 1) {
      updateStarted.complete();
      await _allowUpdate.future;
    }
    await super.updateItem(item);
  }

  void completeUpdate() => _allowUpdate.complete();
}

class _RecordingTmdbClient implements ITmdbClient {
  String? lastQuery;
  TmdbMediaType? lastMediaType;

  @override
  Future<List<TmdbMetadata>> search(
    String query,
    TmdbMediaType mediaType, {
    String language = 'zh-CN',
  }) async {
    lastQuery = query;
    lastMediaType = mediaType;
    return <TmdbMetadata>[
      TmdbMetadata(
        id: 1,
        mediaType: mediaType,
        title: '流浪地球',
        releaseDate: '2019-02-05',
        language: language,
        matchedAt: DateTime(2026),
        matchConfidence: 1,
      ),
    ];
  }

  @override
  Future<TmdbMetadata> details(
    int id,
    TmdbMediaType mediaType, {
    String language = 'zh-CN',
  }) {
    throw UnimplementedError();
  }
}

class _MemoryTmdbMetadataRepository implements ITmdbMetadataRepository {
  @override
  TmdbMetadata? get(String mediaKey) => null;

  @override
  Future<void> remove(String mediaKey) async {}

  @override
  Future<void> save(String mediaKey, TmdbMetadata metadata) async {}
}

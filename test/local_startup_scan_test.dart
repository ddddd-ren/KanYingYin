import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/features/library/application/local_library_metadata_coordinator.dart';
import 'package:kanyingyin/features/library/application/local_library_preferences.dart';
import 'package:kanyingyin/features/library/presentation/library_media_grid.dart';
import 'package:kanyingyin/modules/local/local_media_index_item.dart';
import 'package:kanyingyin/modules/local/local_media_source.dart';
import 'package:kanyingyin/modules/local/media_location.dart';
import 'package:kanyingyin/pages/local/local_controller.dart';
import 'package:kanyingyin/repositories/cloud_source_repository.dart';
import 'package:kanyingyin/repositories/local_media_index_repository.dart';
import 'package:kanyingyin/repositories/local_media_source_repository.dart';
import 'package:kanyingyin/services/file_system_media_entry_provider.dart';
import 'package:kanyingyin/services/local_media_entry_provider.dart';
import 'package:kanyingyin/services/local_media_index_metadata_refresher.dart';
import 'package:kanyingyin/services/local_media_scanner.dart';
import 'package:kanyingyin/services/local_subtitle_matcher.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory root;
  late LocalMediaIndexRepository repository;
  late _Sources sources;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('startup_scan_');
    repository = LocalMediaIndexRepository(storage: _IndexStorage());
    sources = _Sources(root.path);
  });
  tearDown(() async => root.delete(recursive: true));

  LocalController controller({
    FileSystemMediaEntryProvider? provider,
    Future<bool> Function(String)? exists,
    LocalMediaIndexMetadataRefresher? refresher,
    String? defaultPath,
  }) =>
      LocalController(
        scanner: LocalMediaScanner(
          entryProviders: [provider ?? const FileSystemMediaEntryProvider()],
          minRecognizedVideoSizeBytes: 0,
        ),
        localMinSizeBytesProvider: () => 0,
        preferences: _Preferences(
            defaultPath: defaultPath ?? root.path,
            lastLocalDirectory: root.path),
        directoryExists: exists,
        mediaSourceRepository: sources,
        mediaIndexRepository: repository,
        metadataCoordinator: LocalLibraryMetadataCoordinator(
          mediaIndexRepository: repository,
          metadataRefresher: refresher,
        ),
        tmdbAutoScrapeProvider: () => false,
        cloudSourceRepository:
            CloudSourceRepository(storage: MemoryCloudSourceStorage()),
      );

  test('启动先显示同路径缓存，仅读取当前层，主动刷新才递归并更新来源统计', () async {
    final nested = await Directory(p.join(root.path, '剧集')).create();
    final cached = await _video(nested, '旧剧.mkv');
    await _video(nested, '新剧.mkv');
    await _video(root, '电影.mkv');
    final indexed = await _indexed(cached, root);
    await repository.saveForSource(root.path, [indexed]);
    final probe = Completer<bool>();
    final provider = _TrackingProvider();
    final local = controller(provider: provider, exists: (_) => probe.future);
    final init = local.init();
    expect(local.items.single.path, cached.path);
    expect(local.isLoading, isTrue);
    expect(provider.opened, isEmpty);

    probe.complete(true);
    await init;
    expect(provider.opened, [root.path]);
    expect(local.items.map((item) => item.name),
        unorderedEquals(['旧剧.mkv', '电影.mkv']));
    expect(local.lastDirectoryScan?.hasUnscannedDirectories, isTrue);
    expect(sources.summaries, isEmpty);
    expect(local.libraryGenreRefreshProgress, isEmpty);
    await local.toggleSort('size');
    expect(provider.opened, [root.path]);

    await local.refresh();
    expect(provider.opened, [root.path, root.path, nested.path]);
    expect(local.items, hasLength(3));
    expect(local.lastDirectoryScan?.hasUnscannedDirectories, isFalse);
    expect(sources.summaries, [3]);
  });

  test('未缓存时首条先显示，停止扫描保留已展示条目且不回写部分统计', () async {
    await _video(root, 'A.mkv');
    await _video(root, 'B.mkv');
    final provider = _PausedProvider();
    final local = controller(provider: provider);
    final init = local.init();
    await provider.paused.future;
    expect(local.items, hasLength(1));
    expect(local.directoryScanProgress?.videoCount, 1);
    expect(local.isLoading, isTrue);
    final first = local.items.single;
    local.cancelDirectoryScan();
    provider.resume.complete();
    await init;
    expect(local.items.single, same(first));
    expect(local.directoryScanProgress, isNull);
    expect(local.directoryScanStopped, isTrue);
    expect(local.lastDirectoryScan, isNull);
    expect(sources.summaries, isEmpty);
  });

  test('完整刷新目录保留索引中的匹配与手动季集，文件替换后不再套用旧资料', () async {
    final video = await _video(root, 'Show S01E01.mkv');
    final indexed = (await _indexed(video, root)).copyWith(
      seriesName: '已核实剧名',
      seasonNumber: 3,
      episodeNumber: 5,
      manualOverride: true,
      tmdbIdentity: 'tv:42',
      posterLocked: true,
      cover: 'manual.jpg',
      videoWidth: 1920,
    );
    await repository.saveForSource(root.path, [indexed]);
    final local = controller();
    await local.init();
    await local.refresh();
    final original = local.items.single;
    expect(original.tmdbIdentity, 'tv:42');
    expect(original.episodeInfo?.seriesName, indexed.seriesName);
    expect(original.episodeInfo?.seasonNumber, 3);
    expect(original.episodeInfo?.episodeNumber, 5);
    expect(original.cover, 'manual.jpg');
    expect(original.videoWidth, 1920);
    await video.writeAsString('different video');
    await local.refresh();
    final replacement = local.items.single;
    expect(replacement.tmdbIdentity, isNull);
    expect(replacement.episodeInfo?.seasonNumber, 1);
    expect(replacement.episodeInfo?.episodeNumber, 1);
    expect(replacement.cover, isNull);
    expect(replacement.videoWidth, isNull);
  });

  test('切换目录后旧批次不能补回首屏，新的目录统计不受影响', () async {
    await _video(root, 'A.mkv');
    await _video(root, 'B.mkv');
    final provider = _PausedProvider();
    final local = controller(provider: provider);
    final init = local.init();
    await provider.paused.future;
    final nested = await Directory(p.join(root.path, '新目录')).create();
    final target = await _video(nested, '新电影.mkv');
    await local.navigateTo(nested.path);
    provider.resume.complete();
    await init;
    expect(local.currentPath, nested.path);
    expect(local.items.single.path, target.path);
    expect(local.isLoading, isFalse);
    expect(local.lastDirectoryScan?.currentPath, nested.path);
    expect(sources.summaries, isEmpty);
  });

  test('离线默认目录回退最近目录，两个目录的缓存不会混入彼此', () async {
    final missing =
        p.join(root.parent.path, '${p.basename(root.path)}_offline');
    await _video(root, '可播放.mkv');
    final local = controller(defaultPath: missing);
    await local.init();
    expect(local.currentPath, root.path);
    expect(local.items.single.name, '可播放.mkv');
    expect(local.errorMessage, isNull);
  });

  test('来源不可访问时保留缓存和重试状态', () async {
    final cached = await _video(root, '缓存.mkv');
    await repository.saveForSource(root.path, [await _indexed(cached, root)]);
    final local = controller(exists: (_) async => false);
    await local.init();
    expect(local.items.single.name, '缓存.mkv');
    expect(local.lastDirectoryScan?.sourceAccessible, isFalse);
    expect(local.errorMessage, contains('暂不可用'));
    expect(sources.summaries, isEmpty);
  });

  test('过期资料独立显示进度，启动不等待刷新，取消后保留旧索引', () async {
    final first = await _video(root, 'A.mkv');
    final second = await _video(root, 'B.mkv');
    await repository.saveForSource(root.path, [
      for (final file in [first, second])
        (await _indexed(file, root)).copyWith(derivedMetadataVersion: 0),
    ]);
    final matcher = _PausedMatcher();
    final local = controller(
      refresher: LocalMediaIndexMetadataRefresher(subtitleMatcher: matcher),
    );
    final init = local.init();
    await matcher.paused.future;
    await init;
    expect(local.items, hasLength(2));
    expect(local.derivedMetadataProgress?.current, 1);
    expect(local.derivedMetadataProgress?.total, 2);
    local.cancelDerivedMetadataRefresh();
    expect(local.derivedMetadataProgress, isNull);
    matcher.resume.complete();
    await Future<void>.delayed(Duration.zero);
    expect(matcher.calls, 1);
    expect(repository.getAll().every((item) => !item.hasCurrentDerivedMetadata),
        isTrue);
    expect(local.derivedMetadataProgress, isNull);
  });

  testWidgets('尚未递归的空目录提供扫描子文件夹入口', (tester) async {
    var refreshed = false;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: LibraryMediaGrid(
          data: LibraryMediaGridViewData(
            currentPath: root.path,
            hasUnscannedDirectories: true,
          ),
          onRetry: () => refreshed = true,
        ),
      ),
    ));
    expect(find.text('没有发现视频文件'), findsNothing);
    await tester.tap(find.text('扫描子文件夹'));
    expect(refreshed, isTrue);
  });
}

Future<File> _video(Directory dir, String name) =>
    File(p.join(dir.path, name)).writeAsString('video');

Future<LocalMediaIndexItem> _indexed(File file, Directory root) async =>
    LocalMediaIndexItem.fromFile(
      file: file,
      stat: await file.stat(),
      sourcePath: root.path,
    );

class _TrackingProvider extends FileSystemMediaEntryProvider {
  final opened = <String>[];

  @override
  Stream<LocalMediaEntry> streamChildren(MediaLocation directory,
      {bool Function()? isCancelled}) {
    opened.add(directory.value);
    return super.streamChildren(directory, isCancelled: isCancelled);
  }
}

class _PausedProvider extends FileSystemMediaEntryProvider {
  final paused = Completer<void>();
  final resume = Completer<void>();

  @override
  Stream<LocalMediaEntry> streamChildren(MediaLocation directory,
      {bool Function()? isCancelled}) async* {
    await for (final entry in super.streamChildren(directory)) {
      yield entry;
      if (!paused.isCompleted) {
        paused.complete();
        await resume.future;
      }
    }
  }
}

class _PausedMatcher extends LocalSubtitleMatcher {
  final paused = Completer<void>();
  final resume = Completer<void>();
  int calls = 0;

  @override
  Future<String?> findForVideo(String videoPath,
      {LocalSubtitleScanSession? scanSession}) async {
    calls++;
    if (!paused.isCompleted) paused.complete();
    await resume.future;
    return null;
  }
}

class _Preferences implements ILocalLibraryPreferences {
  _Preferences({required this.defaultPath, required this.lastLocalDirectory});
  @override
  String defaultPath;
  @override
  String lastLocalDirectory;
  @override
  List<String> recentDirectories = [];
  @override
  Future<void> saveDefaultPath(String path) async => defaultPath = path;
  @override
  Future<void> saveLastLocalDirectory(String path) async =>
      lastLocalDirectory = path;
  @override
  Future<void> saveRecentDirectories(List<String> paths) async =>
      recentDirectories = paths;
}

class _Sources extends ILocalMediaSourceRepository {
  _Sources(String path) : source = LocalMediaSource.fromPath(path);
  final LocalMediaSource source;
  final summaries = <int>[];
  @override
  List<LocalMediaSource> getAll() => [source];
  @override
  LocalMediaSource? getByPath(String path) =>
      path == source.path ? source : null;
  @override
  Future<LocalMediaSource> upsertPath(String path) async => source;
  @override
  Future<bool> removePath(String path) async => false;
  @override
  Future<void> updateScanSummary({
    required String path,
    required int fileCount,
    required int videoCount,
    required int directoryCount,
    required int skippedCount,
  }) async =>
      summaries.add(videoCount);
}

class _IndexStorage implements LocalMediaIndexStorage {
  final values = <String, Object?>{};
  @override
  Object? read(String key, {Object? defaultValue}) =>
      values[key] ?? defaultValue;
  @override
  Future<void> write(String key, Object? value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
}

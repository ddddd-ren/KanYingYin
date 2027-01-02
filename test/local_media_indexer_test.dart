import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/modules/local/local_media_index_item.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/modules/local/media_location.dart';
import 'package:kanyingyin/repositories/local_media_index_repository.dart';
import 'package:kanyingyin/repositories/local_series_title_override_repository.dart';
import 'package:kanyingyin/services/local_media_indexer.dart';
import 'package:kanyingyin/services/local_media_entry_provider.dart';
import 'package:kanyingyin/services/file_system_media_entry_provider.dart';
import 'package:kanyingyin/services/local_media_library_builder.dart';
import 'package:kanyingyin/services/local_media_probe.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_subject.dart';
import 'package:path/path.dart' as p;

void main() {
  test('根目录暂时失效时保留旧索引并报告不可用', () async {
    final dir = await Directory.systemTemp.createTemp('kyy_scan_offline_');
    addTearDown(() => dir.delete(recursive: true));
    final video = File(p.join(dir.path, 'Show S01E01.mkv'));
    await video.writeAsString('video');
    final repository = _MemoryMediaIndexRepository();
    final provider = _FailingDirectoryProvider();
    final indexer = LocalMediaIndexer(
        repository: repository,
        entryProviders: [provider],
        minRecognizedVideoSizeBytes: 0);
    await indexer.indexSource(dir.path);
    provider.accessible = false;
    final result = await indexer.indexSource(dir.path);
    expect(result.sourceAccessible, isFalse);
    expect(result.removedCount, 0);
    expect(repository.getAll().single.path, video.path);
    expect(result.changes.map((value) => value.kind),
        isNot(contains(LocalMediaIndexChangeKind.removed)));
  });

  test('读取失败的子树保留旧记录且恢复后能重新扫描', () async {
    final dir = await Directory.systemTemp.createTemp('kyy_scan_partial_');
    addTearDown(() => dir.delete(recursive: true));
    final child = await Directory(p.join(dir.path, 'Show')).create();
    final deep = await Directory(p.join(child.path, 'Season 1')).create();
    final video = File(p.join(deep.path, 'Show S01E01.mkv'));
    await video.writeAsString('video');
    final repository = _MemoryMediaIndexRepository();
    final provider = _FailingDirectoryProvider();
    final indexer = LocalMediaIndexer(
        repository: repository,
        entryProviders: [provider],
        minRecognizedVideoSizeBytes: 0);
    await indexer.indexSource(dir.path);
    await File(p.join(dir.path, 'New.mkv')).writeAsString('new');
    provider.failedPath = child.path;
    final failed = await indexer.indexSource(dir.path);
    expect(failed.failures, isNotEmpty);
    expect(failed.removedCount, 0);
    expect(repository.getAll().map((item) => item.path), contains(video.path));
    provider.failedPath = null;
    await video.delete();
    final recovered = await indexer.indexSource(dir.path);
    expect(recovered.removedCount, 1);
    expect(repository.getAll().map((item) => item.path),
        isNot(contains(video.path)));
  });

  test('蓝光上级字幕增删时刷新复用视频，来源选到 STREAM 时不越界', () async {
    final root = await Directory.systemTemp.createTemp('kyy_disc_');
    addTearDown(() => root.delete(recursive: true));
    final work = p.join(root.path, '太阳之歌');
    final stream = p.join(work, 'Disc 1', 'BDMV', 'STREAM');
    final video =
        await File(p.join(stream, '00001.m2ts')).create(recursive: true);
    await video.writeAsString('video');
    final repository = _MemoryMediaIndexRepository();
    final indexer = _testIndexer(
      repository: repository,
      mediaProbe: const _FakeMediaProbe({}),
    );
    expect((await indexer.indexSource(work)).items.single.subtitlePath, isNull);
    final path = p.join(work, 'Subtitles', '太阳之歌.chs.srt');
    await File(path).create(recursive: true);
    expect((await indexer.indexSource(work)).items.single.subtitlePath, path);
    final scoped = _testIndexer(
      repository: _MemoryMediaIndexRepository(),
      mediaProbe: const _FakeMediaProbe({}),
    );
    expect(
        (await scoped.indexSource(stream)).items.single.subtitlePath, isNull);
    await File(path).rename('$path.bak');
    expect((await indexer.indexSource(work)).items.single.subtitlePath, isNull);
  });

  test('LocalMediaIndexer recursively indexes videos with metadata', () async {
    final tempDir = await Directory.systemTemp.createTemp('kanyingyin_index_');
    addTearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    final seasonDir = Directory('${tempDir.path}${Platform.pathSeparator}Show');
    await seasonDir.create();
    const videoName = '[SubGroup] Show S01E02 [1080p][Web-DL][HEVC]';
    final video =
        File('${seasonDir.path}${Platform.pathSeparator}$videoName.mkv');
    final subtitle =
        File('${seasonDir.path}${Platform.pathSeparator}$videoName.ass');
    final poster =
        File('${seasonDir.path}${Platform.pathSeparator}$videoName.jpg');
    await video.writeAsString('video');
    await subtitle.writeAsString('subtitle');
    await poster.writeAsString('poster');
    await File('${seasonDir.path}${Platform.pathSeparator}note.txt')
        .writeAsString('note');

    final repository = _MemoryMediaIndexRepository();
    final indexer = _testIndexer(
      repository: repository,
      mediaProbe: const _FakeMediaProbe({}),
    );

    final result = await indexer.indexSource(tempDir.path);

    expect(result.totalCount, 1);
    expect(result.addedCount, 1);
    expect(result.skippedCount, 0);
    expect(repository.getAll(), hasLength(1));
    final item = repository.getAll().single;
    expect(item.path, video.path);
    expect(item.cover, poster.path);
    expect(item.subtitlePath, subtitle.path);
    expect(item.episodeInfo, isNotNull);
    expect(item.episodeInfo!.seriesName, 'Show');
    expect(item.episodeInfo!.seasonNumber, 1);
    expect(item.episodeInfo!.episodeNumber, 2);
    expect(item.releaseGroup, 'SubGroup');
    expect(item.resolution, '1080p');
    expect(item.source, 'Web-DL');
    expect(item.codec, 'HEVC');
  });

  test('LocalMediaIndexer 从媒体根目录平铺电影文件名建立作品名', () async {
    final tempDir = await Directory.systemTemp.createTemp(
      'kanyingyin_index_flat_movie_',
    );
    addTearDown(() async {
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });

    final video = File(p.join(
      tempDir.path,
      'Annihilation.2018.BluRay.2160p.x265.10bit.HDR.3Audio.-SSDSSE.mkv',
    ));
    await video.writeAsString('video');

    final repository = _MemoryMediaIndexRepository();
    final indexer = _testIndexer(
      repository: repository,
      mediaProbe: const _FakeMediaProbe({}),
    );

    await indexer.indexSource(tempDir.path);

    final item = repository.getAll().single;
    expect(item.seriesName, 'Annihilation');
    expect(item.episodeNumber, isNull);
  });

  test('LocalMediaIndexer reuses unchanged index items', () async {
    final tempDir =
        await Directory.systemTemp.createTemp('kanyingyin_index_reuse_');
    addTearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    final video =
        File('${tempDir.path}${Platform.pathSeparator}Show S01E01.mkv');
    await video.writeAsString('video');

    final repository = _MemoryMediaIndexRepository();
    final indexer = _testIndexer(
      repository: repository,
      mediaProbe: const _FakeMediaProbe({}),
    );

    final first = await indexer.indexSource(tempDir.path);
    final oldIndexedAt = repository.getAll().single.indexedAt;
    await Future<void>.delayed(const Duration(milliseconds: 2));
    final second = await indexer.indexSource(tempDir.path);

    expect(first.addedCount, 1);
    expect(second.reusedCount, 1);
    expect(second.addedCount, 0);
    expect(second.updatedCount, 0);
    expect(repository.getAll().single.indexedAt.isAfter(oldIndexedAt), isTrue);
  });

  test('LocalMediaIndexer 只从目录剧名覆盖继承新视频的系列名', () async {
    final tempDir =
        await Directory.systemTemp.createTemp('kanyingyin_index_title_lock_');
    addTearDown(() async {
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });
    final seriesDir = Directory(p.join(tempDir.path, 'Show'));
    await seriesDir.create();
    final first = File(p.join(seriesDir.path, 'Show S01E01.mkv'));
    await first.writeAsString('first');

    final repository = _MemoryMediaIndexRepository();
    final titleOverrides = _FixedTitleOverrideRepository(
      <String, String>{seriesDir.path.toLowerCase(): '锁定剧名'},
    );
    final indexer = LocalMediaIndexer(
      repository: repository,
      mediaProbe: const _FakeMediaProbe({}),
      minRecognizedVideoSizeBytes: 0,
      seriesTitleOverrideRepository: titleOverrides,
    );

    await indexer.indexSource(tempDir.path);
    final second = File(p.join(seriesDir.path, 'Show Final Part S01E02.mkv'));
    await second.writeAsString('second');
    await indexer.indexSource(tempDir.path);

    expect(repository.getAll(), hasLength(2));
    expect(repository.getAll().map((item) => item.seriesName),
        everyElement('锁定剧名'));
    expect(repository.getByPath(second.path)!.episodeNumber, 2);
  });

  test('LocalMediaIndexer reuses unchanged directory index items', () async {
    final tempDir =
        await Directory.systemTemp.createTemp('kanyingyin_index_dir_reuse_');
    addTearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    final seasonDir = Directory('${tempDir.path}${Platform.pathSeparator}Show');
    await seasonDir.create();
    final video =
        File('${seasonDir.path}${Platform.pathSeparator}Show S01E01.mkv');
    await video.writeAsString('video');

    final repository = _MemoryMediaIndexRepository();
    final indexer = _testIndexer(
      repository: repository,
      mediaProbe: const _FakeMediaProbe({}),
    );

    await indexer.indexSource(tempDir.path);
    final second = await indexer.indexSource(tempDir.path);

    expect(second.reusedCount, 1);
    expect(second.addedCount, 0);
    expect(second.updatedCount, 0);
    expect(repository.getDirectoryFingerprints(tempDir.path), isNotEmpty);
  });

  test('LocalMediaIndexer refreshes stale derived metadata on unchanged files',
      () async {
    final tempDir =
        await Directory.systemTemp.createTemp('kanyingyin_index_refresh_');
    addTearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    final video =
        File('${tempDir.path}${Platform.pathSeparator}Movie 2024 4K-kc.mkv');
    final subtitle =
        File('${tempDir.path}${Platform.pathSeparator}Movie 2024 4K-kc.ass');
    await video.writeAsString('video');
    await subtitle.writeAsString('subtitle');
    final stat = await video.stat();
    final stale = LocalMediaIndexItem(
      path: video.path,
      name: p.basename(video.path),
      parentPath: tempDir.path,
      sourcePath: tempDir.path,
      size: stat.size,
      modified: stat.modified,
      seriesName: 'Movie 2024',
      episodeNumber: 4,
      episodeTitle: 'kc',
      pathFingerprint: LocalMediaIndexItem.buildPathFingerprint(
        video.path,
        stat,
      ),
      derivedMetadataVersion: 0,
      indexedAt: DateTime(2026),
    );

    final repository = _MemoryMediaIndexRepository();
    await repository.saveForSource(tempDir.path, [stale]);
    final indexer = _testIndexer(
      repository: repository,
      mediaProbe: const _FakeMediaProbe({}),
    );

    final result = await indexer.indexSource(tempDir.path);

    expect(result.updatedCount, 1);
    expect(result.reusedCount, 0);
    final item = repository.getAll().single;
    expect(item.hasCurrentDerivedMetadata, isTrue);
    expect(item.seriesName, p.basename(tempDir.path));
    expect(item.episodeNumber, isNull);
    expect(item.episodeTitle, isNull);
    expect(item.subtitlePath, subtitle.path);
  });

  test('LocalMediaIndexer can cancel before saving partial results', () async {
    final tempDir =
        await Directory.systemTemp.createTemp('kanyingyin_index_cancel_');
    addTearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    await File('${tempDir.path}${Platform.pathSeparator}Show S01E01.mkv')
        .writeAsString('video');
    final repository = _MemoryMediaIndexRepository();
    final indexer = _testIndexer(
      repository: repository,
      mediaProbe: const _FakeMediaProbe({}),
    );

    final result = await indexer.indexSource(
      tempDir.path,
      isCancelled: () => true,
    );

    expect(result.cancelled, isTrue);
    expect(repository.getAll(), isEmpty);
  });

  test('LocalMediaIndexer 在保存阶段取消时不提交索引和目录指纹', () async {
    final tempDir = await Directory.systemTemp.createTemp('index_save_cancel_');
    addTearDown(() async {
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });
    final video =
        File('${tempDir.path}${Platform.pathSeparator}Show S01E01.mkv');
    await video.writeAsString('video');
    final repository = _TrackingMediaIndexRepository();
    final indexer = _testIndexer(
      repository: repository,
      mediaProbe: const _FakeMediaProbe({}),
    );
    var cancelled = false;

    final result = await indexer.indexSource(
      tempDir.path,
      isCancelled: () => cancelled,
      onProgress: (progress) {
        if (progress.phase == LocalMediaIndexPhase.saving) cancelled = true;
      },
    );

    expect(result.cancelled, isTrue);
    expect(repository.saveItemsCount, 0);
    expect(repository.saveFingerprintsCount, 0);
    expect(repository.getAll(), isEmpty);
  });

  test('LocalMediaIndexer removes deleted videos from index', () async {
    final tempDir =
        await Directory.systemTemp.createTemp('kanyingyin_index_delete_');
    addTearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    final first =
        File('${tempDir.path}${Platform.pathSeparator}Show S01E01.mkv');
    final second =
        File('${tempDir.path}${Platform.pathSeparator}Show S01E02.mkv');
    await first.writeAsString('first');
    await second.writeAsString('second');

    final repository = _MemoryMediaIndexRepository();
    final indexer = _testIndexer(
      repository: repository,
      mediaProbe: const _FakeMediaProbe({}),
    );

    await indexer.indexSource(tempDir.path);
    await second.delete();
    final result = await indexer.indexSource(tempDir.path);

    expect(result.removedCount, 1);
    expect(repository.getAll(), hasLength(1));
    expect(repository.getAll().single.path, first.path);
  });

  test('LocalMediaIndexer enriches media info when requested', () async {
    final tempDir =
        await Directory.systemTemp.createTemp('kanyingyin_index_probe_');
    addTearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    final video =
        File('${tempDir.path}${Platform.pathSeparator}Show S01E03.mkv');
    await video.writeAsString('video');
    final repository = _MemoryMediaIndexRepository();
    final indexer = _testIndexer(
      repository: repository,
      mediaProbe: _FakeMediaProbe({
        video.path: const LocalMediaInfo(
          duration: Duration(minutes: 24),
          width: 1920,
          height: 1080,
        ),
      }),
    );

    await indexer.indexSource(tempDir.path, enrichMediaInfo: true);

    final item = repository.getAll().single;
    expect(item.durationMillis, const Duration(minutes: 24).inMilliseconds);
    expect(item.videoWidth, 1920);
    expect(item.videoHeight, 1080);
  });

  test('LocalMediaSeries groups indexed episodes', () {
    final now = DateTime(2026);
    final items = [
      LocalMediaIndexItem(
        path: 'Show S01E02.mkv',
        name: 'Show S01E02.mkv',
        parentPath: '.',
        sourcePath: '.',
        size: 1,
        modified: now,
        seriesName: 'Show',
        seasonNumber: 1,
        episodeNumber: 2,
        indexedAt: now,
      ),
      LocalMediaIndexItem(
        path: 'Show S01E01.mkv',
        name: 'Show S01E01.mkv',
        parentPath: '.',
        sourcePath: '.',
        size: 1,
        modified: now,
        seriesName: 'Show',
        seasonNumber: 1,
        episodeNumber: 1,
        indexedAt: now,
      ),
    ];

    final series = const LocalMediaLibraryBuilder().buildSeries(items);

    expect(series, hasLength(1));
    expect(series.single.title, 'Show S01');
    expect(series.single.episodeCount, 2);
    expect(series.single.episodes.map((item) => item.episodeNumber), [1, 2]);
  });

  test('LocalMediaSeries separates seasons, OVA and movie folders', () {
    final now = DateTime(2026);
    final items = [
      LocalMediaIndexItem(
        path: r'D:\a TV\中二病也要谈恋爱\第1季\01.mkv',
        name: '01.mkv',
        parentPath: r'D:\a TV\中二病也要谈恋爱\第1季',
        sourcePath: r'D:\a TV',
        size: 1,
        modified: now,
        seriesName: '中二病也要谈恋爱',
        seasonNumber: 1,
        episodeNumber: 1,
        indexedAt: now,
      ),
      LocalMediaIndexItem(
        path: r'D:\a TV\中二病也要谈恋爱\第2季\01.mkv',
        name: '01.mkv',
        parentPath: r'D:\a TV\中二病也要谈恋爱\第2季',
        sourcePath: r'D:\a TV',
        size: 1,
        modified: now,
        seriesName: '中二病也要谈恋爱',
        seasonNumber: 2,
        episodeNumber: 1,
        indexedAt: now,
      ),
      LocalMediaIndexItem(
        path: r'D:\a TV\中二病也要谈恋爱\剧场版\movie.mkv',
        name: 'movie.mkv',
        parentPath: r'D:\a TV\中二病也要谈恋爱\剧场版',
        sourcePath: r'D:\a TV',
        size: 1,
        modified: now,
        seriesName: '剧场版 中二病也要谈恋爱 Take On Me',
        episodeNumber: 1,
        indexedAt: now,
      ),
      LocalMediaIndexItem(
        path: r'D:\a TV\中二病也要谈恋爱\第1季\OVA.mkv',
        name: 'OVA.mkv',
        parentPath: r'D:\a TV\中二病也要谈恋爱\第1季',
        sourcePath: r'D:\a TV',
        size: 1,
        modified: now,
        seriesName: '第1季',
        indexedAt: now,
      ),
    ];

    final series = const LocalMediaLibraryBuilder().buildSeries(items);

    expect(series, hasLength(4));
    expect(series.map((item) => item.title), [
      '中二病也要谈恋爱 S01',
      '中二病也要谈恋爱 S01 OVA',
      '中二病也要谈恋爱 S02',
      '中二病也要谈恋爱 剧场版',
    ]);
    expect(series.map((item) => item.episodeCount), [1, 1, 1, 1]);
  });

  test('LocalMediaIndexer skips videos below the recognized size', () async {
    final tempDir =
        await Directory.systemTemp.createTemp('kanyingyin_index_small_');
    addTearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    final small =
        File('${tempDir.path}${Platform.pathSeparator}Small S01E01.mkv');
    final large =
        File('${tempDir.path}${Platform.pathSeparator}Large S01E01.mkv');
    await small.writeAsBytes(List<int>.filled(16, 0));
    await large.writeAsBytes(List<int>.filled(32, 0));

    final repository = _MemoryMediaIndexRepository();
    final indexer = LocalMediaIndexer(
      repository: repository,
      mediaProbe: const _FakeMediaProbe({}),
      minRecognizedVideoSizeBytes: 16,
    );

    final result = await indexer.indexSource(tempDir.path);

    expect(result.totalCount, 1);
    expect(result.skippedCount, 1);
    expect(repository.getAll().single.path, large.path);
  });

  test('LocalMediaIndexer 降低动态限制后重新索引未变化目录', () async {
    final tempDir =
        await Directory.systemTemp.createTemp('kanyingyin_dynamic_index_');
    addTearDown(() async {
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });
    final small = File(p.join(tempDir.path, 'Small S01E01.mkv'));
    final large = File(p.join(tempDir.path, 'Large S01E01.mkv'));
    await small.writeAsBytes(List<int>.filled(24, 0));
    await large.writeAsBytes(List<int>.filled(48, 0));
    final repository = _MemoryMediaIndexRepository();
    var minSizeBytes = 32;
    var providerCalls = 0;
    final indexer = LocalMediaIndexer(
      repository: repository,
      mediaProbe: const _FakeMediaProbe({}),
      minRecognizedVideoSizeBytesProvider: () {
        providerCalls++;
        return minSizeBytes;
      },
    );

    final first = await indexer.indexSource(tempDir.path);
    minSizeBytes = 16;
    final second = await indexer.indexSource(tempDir.path);

    expect(first.items.map((item) => item.path), <String>[large.path]);
    expect(second.items.map((item) => item.path),
        unorderedEquals(<String>[small.path, large.path]));
    expect(second.addedCount, 1);
    expect(providerCalls, 2);
  });

  test('LocalMediaIndexer 主动跳过 Windows 系统目录', () async {
    final tempDir =
        await Directory.systemTemp.createTemp('kanyingyin_system_dirs_');
    addTearDown(() async {
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });
    final valid = File(p.join(tempDir.path, 'Show S01E01.mkv'));
    await valid.writeAsString('video');
    for (final name in const <String>[
      'System Volume Information',
      r'$RECYCLE.BIN'
    ]) {
      final directory = Directory(p.join(tempDir.path, name));
      await directory.create();
      await File(p.join(directory.path, 'Hidden S01E01.mkv'))
          .writeAsString('video');
    }
    final repository = _MemoryMediaIndexRepository();

    final result = await _testIndexer(
      repository: repository,
      mediaProbe: const _FakeMediaProbe({}),
    ).indexSource(tempDir.path);

    expect(result.items.map((item) => item.path), <String>[valid.path]);
    expect(result.failures, isEmpty);
    expect(result.skippedCount, 2);
  });

  test('LocalMediaIndexer 对大量文件节流索引进度通知', () async {
    final tempDir =
        await Directory.systemTemp.createTemp('kanyingyin_progress_');
    addTearDown(() async {
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });
    for (var index = 0; index < 120; index++) {
      await File(p.join(tempDir.path, 'Show S01E${index + 1}.mkv'))
          .writeAsString('video');
    }
    final progress = <LocalMediaIndexProgress>[];

    await _testIndexer(
      repository: _MemoryMediaIndexRepository(),
      mediaProbe: const _FakeMediaProbe({}),
    ).indexSource(tempDir.path, onProgress: progress.add);

    final indexing = progress
        .where((item) => item.phase == LocalMediaIndexPhase.indexing)
        .toList();
    expect(indexing.length, lessThan(20));
    expect(indexing.last.current, 120);
  });

  test('同路径文件更新且逻辑身份不变时保留可信 TMDB 状态', () async {
    final tempDir =
        await Directory.systemTemp.createTemp('kanyingyin_same_path_');
    addTearDown(() async {
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });
    final video = File(p.join(tempDir.path, 'Show S01E01.mkv'));
    await video.writeAsString('first');
    final repository = _MemoryMediaIndexRepository();
    final indexer = _testIndexer(
      repository: repository,
      mediaProbe: const _FakeMediaProbe({}),
    );
    await indexer.indexSource(tempDir.path);
    final metadata = TmdbMetadata(
      id: 42,
      mediaType: TmdbMediaType.tv,
      title: '剧名',
      language: 'zh-CN',
      matchedAt: DateTime.utc(2026, 8, 28),
      matchConfidence: 1,
    );
    await repository.updateItem(repository.getAll().single.copyWith(
          tmdb: metadata,
          tmdbIdentity: 'tv:42',
          cover: 'cached-poster.jpg',
          originalNames: const ['Show.S01E01.2160p.HDR.mkv'],
          scrapeStatus: TmdbScrapeStatus.matched,
          tmdbMatchOrigin: TmdbMatchOrigin.manual,
          tmdbRuleVersion: currentTmdbRuleVersion,
          titleLocked: true,
          posterLocked: true,
          overviewLocked: true,
        ));

    await video.writeAsString('second-version');
    final result = await indexer.indexSource(tempDir.path);

    final updated = repository.getAll().single;
    expect(result.updatedCount, 1);
    expect(updated.tmdb, same(metadata));
    expect(updated.effectiveTmdbIdentity, 'tv:42');
    expect(updated.tmdbMatchOrigin, TmdbMatchOrigin.manual);
    expect(updated.titleLocked, isTrue);
    expect(updated.posterLocked, isTrue);
    expect(updated.overviewLocked, isTrue);
    expect(updated.cover, 'cached-poster.jpg');
    expect(updated.originalNames, const ['Show.S01E01.2160p.HDR.mkv']);
  });

  test('同路径重新解析为其他作品时不继承旧 TMDB', () async {
    final tempDir =
        await Directory.systemTemp.createTemp('kanyingyin_identity_');
    addTearDown(() async {
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });
    final showDir = Directory(p.join(tempDir.path, 'Show'));
    await showDir.create();
    final video = File(p.join(showDir.path, 'Show S01E01.mkv'));
    await video.writeAsString('first');
    final repository = _MemoryMediaIndexRepository();
    final overrides = <String, String>{showDir.path.toLowerCase(): '旧作品'};
    final indexer = LocalMediaIndexer(
      repository: repository,
      mediaProbe: const _FakeMediaProbe({}),
      minRecognizedVideoSizeBytes: 0,
      seriesTitleOverrideRepository: _FixedTitleOverrideRepository(overrides),
    );
    await indexer.indexSource(tempDir.path);
    await repository.updateItem(repository.getAll().single.copyWith(
          tmdb: TmdbMetadata(
            id: 42,
            mediaType: TmdbMediaType.tv,
            title: '旧作品',
            language: 'zh-CN',
            matchedAt: DateTime.utc(2026, 8, 28),
            matchConfidence: 1,
          ),
          tmdbIdentity: 'tv:42',
          scrapeStatus: TmdbScrapeStatus.matched,
        ));
    overrides[showDir.path.toLowerCase()] = '新作品';
    await video.writeAsString('second-version');

    await indexer.indexSource(tempDir.path);

    final updated = repository.getAll().single;
    expect(updated.seriesName, '新作品');
    expect(updated.tmdb, isNull);
    expect(updated.effectiveTmdbIdentity, isNull);
    expect(updated.scrapeStatus, TmdbScrapeStatus.none);
  });

  test('同路径替换后时长或分辨率冲突，不继承旧作品、手动季集、锁定和技术信息', () async {
    final root = await Directory.systemTemp.createTemp('kyy_replace_');
    addTearDown(() => root.delete(recursive: true));
    final video = File(p.join(root.path, 'Show S01E01.mkv'));
    final repository = _MemoryMediaIndexRepository();
    final probes = <String, LocalMediaInfo>{};
    final indexer = _testIndexer(
      repository: repository,
      mediaProbe: _FakeMediaProbe(probes),
    );
    const originalInfo = LocalMediaInfo(
      duration: Duration(minutes: 20),
      width: 1920,
      height: 1080,
    );
    for (final replacement in const [
      LocalMediaInfo(duration: Duration(minutes: 45)),
      LocalMediaInfo(width: 1280, height: 720),
    ]) {
      await video.writeAsString('original');
      probes[video.path] = originalInfo;
      await indexer.indexSource(root.path, enrichMediaInfo: true);
      await repository.updateItem(repository.getAll().single.copyWith(
            tmdbIdentity: 'tv:42',
            tmdbMatchOrigin: TmdbMatchOrigin.manual,
            scrapeStatus: TmdbScrapeStatus.matched,
            manualOverride: true,
            overviewLocked: true,
            posterLocked: true,
            cover: 'old.jpg',
            codec: '旧编码',
          ));
      await video.writeAsString('new video content');
      probes[video.path] = replacement;
      await indexer.indexSource(root.path, enrichMediaInfo: true);
      final updated = repository.getAll().single;
      expect(updated.effectiveTmdbIdentity, isNull);
      expect(updated.scrapeStatus, TmdbScrapeStatus.none);
      expect(updated.hasManualTmdbEdits, isFalse);
      expect(updated.cover, isNull);
      expect(updated.codec, isNot('旧编码'));
      expect(updated.durationMillis, replacement.duration?.inMilliseconds);
      expect(updated.videoWidth, replacement.width);
    }
  });

  test('旧版路径指纹升级时保留已匹配的作品标题、待确认状态和季集', () async {
    final root = await Directory.systemTemp.createTemp('kyy_legacy_index_');
    addTearDown(() => root.delete(recursive: true));
    final file =
        await File(p.join(root.path, 'Show S01E01.mkv')).writeAsString('video');
    final previous = LocalMediaIndexItem.fromFile(
      file: file,
      stat: await file.stat(),
      sourcePath: root.path,
    ).copyWith(
      seriesName: '已确认剧名',
      episodeNumber: 7,
      seasonNumber: 3,
      episodeTitle: '已确认标题',
      episodeMatchPending: true,
      tmdbIdentity: 'tv:42',
      scrapeStatus: TmdbScrapeStatus.matched,
      pathFingerprint: 'legacy',
    );
    final repository = _MemoryMediaIndexRepository();
    await repository.saveForSource(root.path, [previous]);
    await _testIndexer(
      repository: repository,
      mediaProbe: const _FakeMediaProbe({}),
    ).indexSource(root.path);
    final updated = repository.getAll().single;
    expect(updated.seriesName, previous.seriesName);
    expect(updated.episodeNumber, 7);
    expect(updated.seasonNumber, 3);
    expect(updated.episodeTitle, previous.episodeTitle);
    expect(updated.effectiveTmdbIdentity, 'tv:42');
    expect(updated.episodeMatchPending, isTrue);
    expect(updated.pathFingerprint, isNot('legacy'));
  });

  test('同路径文件更新探测失败时保留旧索引', () async {
    final tempDir =
        await Directory.systemTemp.createTemp('kanyingyin_probe_failure_');
    addTearDown(() async {
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });
    final video = File(p.join(tempDir.path, 'Show S01E01.mkv'));
    await video.writeAsString('first');
    final repository = _MemoryMediaIndexRepository();
    await _testIndexer(
      repository: repository,
      mediaProbe: const _FakeMediaProbe({}),
    ).indexSource(tempDir.path);
    final previous = repository.getAll().single.copyWith(
          tmdb: TmdbMetadata(
            id: 42,
            mediaType: TmdbMediaType.tv,
            title: '剧名',
            language: 'zh-CN',
            matchedAt: DateTime.utc(2026, 8, 28),
            matchConfidence: 1,
          ),
          tmdbIdentity: 'tv:42',
          scrapeStatus: TmdbScrapeStatus.matched,
        );
    await repository.updateItem(previous);
    await video.writeAsString('second-version');

    final result = await _testIndexer(
      repository: repository,
      mediaProbe: const _ThrowingMediaProbe(),
    ).indexSource(tempDir.path, enrichMediaInfo: true);

    expect(result.skippedCount, 1);
    expect(repository.getAll(), hasLength(1));
    expect(repository.getAll().single.size, previous.size);
    expect(repository.getAll().single.effectiveTmdbIdentity, 'tv:42');
  });

  test('唯一大小和修改时间候选在改名后继承 TMDB 状态', () async {
    final tempDir = await Directory.systemTemp.createTemp('kanyingyin_move_');
    addTearDown(() async {
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });
    final oldFile = File(p.join(tempDir.path, 'Show S01E01.mkv'));
    await oldFile.writeAsString('same-bytes');
    final repository = _MemoryMediaIndexRepository();
    final indexer = _testIndexer(
      repository: repository,
      mediaProbe: const _FakeMediaProbe({}),
    );
    await indexer.indexSource(tempDir.path);
    final original = repository.getAll().single;
    await repository.updateItem(original.copyWith(
      tmdb: TmdbMetadata(
        id: 42,
        mediaType: TmdbMediaType.tv,
        title: '剧名',
        language: 'zh-CN',
        matchedAt: DateTime.utc(2026, 8, 28),
        matchConfidence: 1,
      ),
      tmdbIdentity: 'tv:42',
      scrapeStatus: TmdbScrapeStatus.matched,
    ));
    final renamed =
        await oldFile.rename(p.join(tempDir.path, 'Renamed S01E01.mkv'));
    await renamed.setLastModified(original.modified);

    final result = await indexer.indexSource(tempDir.path);

    expect(result.addedCount, 0);
    expect(result.removedCount, 0);
    expect(repository.getAll().single.path, renamed.path);
    expect(result.mediaIdAliases, {original.id: repository.getAll().single.id});
    expect(repository.getAll().single.effectiveTmdbIdentity, 'tv:42');
  });

  test('唯一文件签名但媒体时长冲突时不迁移 TMDB', () async {
    final tempDir =
        await Directory.systemTemp.createTemp('kanyingyin_media_conflict_');
    addTearDown(() async {
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });
    final oldFile = File(p.join(tempDir.path, 'Show S01E01.mkv'));
    final newPath = p.join(tempDir.path, 'Renamed S01E01.mkv');
    await oldFile.writeAsString('same-bytes');
    final repository = _MemoryMediaIndexRepository();
    final indexer = _testIndexer(
      repository: repository,
      mediaProbe: _FakeMediaProbe(<String, LocalMediaInfo>{
        oldFile.path: const LocalMediaInfo(duration: Duration(minutes: 20)),
        newPath: const LocalMediaInfo(duration: Duration(minutes: 40)),
      }),
    );
    await indexer.indexSource(tempDir.path, enrichMediaInfo: true);
    final original = repository.getAll().single;
    await repository.updateItem(original.copyWith(
      tmdb: TmdbMetadata(
        id: 42,
        mediaType: TmdbMediaType.tv,
        title: '剧名',
        language: 'zh-CN',
        matchedAt: DateTime.utc(2026, 8, 28),
        matchConfidence: 1,
      ),
      tmdbIdentity: 'tv:42',
      scrapeStatus: TmdbScrapeStatus.matched,
    ));
    final renamed = await oldFile.rename(newPath);
    await renamed.setLastModified(original.modified);

    final result = await indexer.indexSource(
      tempDir.path,
      enrichMediaInfo: true,
    );

    expect(result.addedCount, 1);
    expect(result.removedCount, 1);
    expect(result.mediaIdAliases, isEmpty);
    expect(repository.getAll().single.tmdb, isNull);
    expect(
      repository.getAll().single.durationMillis,
      const Duration(minutes: 40).inMilliseconds,
    );
  });

  test('重复大小和修改时间候选存在歧义时不迁移 TMDB', () async {
    final tempDir =
        await Directory.systemTemp.createTemp('kanyingyin_ambiguous_');
    addTearDown(() async {
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });
    final modified = DateTime.utc(2026, 8, 28, 8);
    final first = File(p.join(tempDir.path, 'Show S01E01.mkv'));
    final second = File(p.join(tempDir.path, 'Show S01E02.mkv'));
    await first.writeAsString('same-size');
    await second.writeAsString('same-size');
    await first.setLastModified(modified);
    await second.setLastModified(modified);
    final repository = _MemoryMediaIndexRepository();
    final indexer = _testIndexer(
      repository: repository,
      mediaProbe: const _FakeMediaProbe({}),
    );
    await indexer.indexSource(tempDir.path);
    for (final item in repository.getAll()) {
      await repository.updateItem(item.copyWith(
        tmdb: TmdbMetadata(
          id: item.episodeNumber!,
          mediaType: TmdbMediaType.tv,
          title: '剧名',
          language: 'zh-CN',
          matchedAt: modified,
          matchConfidence: 1,
        ),
        tmdbIdentity: 'tv:${item.episodeNumber}',
        scrapeStatus: TmdbScrapeStatus.matched,
      ));
    }
    final renamedFirst =
        await first.rename(p.join(tempDir.path, 'A S01E03.mkv'));
    final renamedSecond =
        await second.rename(p.join(tempDir.path, 'B S01E04.mkv'));
    await renamedFirst.setLastModified(modified);
    await renamedSecond.setLastModified(modified);

    final result = await indexer.indexSource(tempDir.path);

    expect(result.addedCount, 2);
    expect(result.removedCount, 2);
    expect(repository.getAll().map((item) => item.tmdb), everyElement(isNull));
  });
}

class _FailingDirectoryProvider implements LocalMediaEntryProvider {
  bool accessible = true;
  String? failedPath;
  final _delegate = const FileSystemMediaEntryProvider();
  @override
  bool supports(MediaLocation location) => location.isFile;
  @override
  Future<bool> canAccess(MediaLocation location) async => accessible;
  @override
  Future<List<LocalMediaEntry>> listChildren(MediaLocation directory) {
    if (directory.value == failedPath) {
      throw const FileSystemException('目录读取失败');
    }
    return _delegate.listChildren(directory);
  }
}

LocalMediaIndexer _testIndexer({
  required ILocalMediaIndexRepository repository,
  required ILocalMediaProbe mediaProbe,
}) {
  return LocalMediaIndexer(
    repository: repository,
    mediaProbe: mediaProbe,
    minRecognizedVideoSizeBytes: 0,
  );
}

class _FixedTitleOverrideRepository
    implements ILocalSeriesTitleOverrideRepository {
  _FixedTitleOverrideRepository(this.values);

  final Map<String, String> values;

  @override
  String? getForDirectory(String directoryPath) =>
      values[directoryPath.toLowerCase()];

  @override
  Future<void> saveForDirectories(
      Iterable<String> directoryPaths, String title) async {}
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
    return null;
  }
}

class _ThrowingMediaProbe implements ILocalMediaProbe {
  const _ThrowingMediaProbe();

  @override
  Future<LocalMediaInfo> probe(String filePath) => throw StateError('媒体探测失败');

  @override
  Future<String?> captureThumbnail(String filePath, String outputPath) async =>
      null;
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

class _TrackingMediaIndexRepository extends _MemoryMediaIndexRepository {
  int saveItemsCount = 0;
  int saveFingerprintsCount = 0;

  @override
  Future<void> saveForSource(
    String sourcePath,
    List<LocalMediaIndexItem> items,
  ) async {
    saveItemsCount++;
    await super.saveForSource(sourcePath, items);
  }

  @override
  Future<void> saveDirectoryFingerprints(
    String sourcePath,
    Map<String, String> fingerprints,
  ) async {
    saveFingerprintsCount++;
    await super.saveDirectoryFingerprints(sourcePath, fingerprints);
  }
}

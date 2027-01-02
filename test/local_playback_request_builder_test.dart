import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/modules/local/local_media_index_item.dart';
import 'package:kanyingyin/modules/local/media_location.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/services/local_playback_request_builder.dart';
import 'package:path/path.dart' as p;

void main() {
  test('蓝光播放沿用来源边界，显式关联优先于自动选择', () async {
    final root = await Directory.systemTemp.createTemp('subtitle_bound_');
    addTearDown(() => root.delete(recursive: true));
    final work = p.join(root.path, '千年女优');
    final stream = p.join(work, 'BDMV', 'STREAM');
    final video = p.join(stream, '00003.m2ts');
    final auto = p.join(work, '字幕', '千年女优.chs.ass');
    final manual = p.join(work, '译制版.srt');
    for (final path in [video, auto, manual]) {
      await File(path).create(recursive: true);
    }

    final builder = LocalPlaybackRequestBuilder();
    Future<void> check(String source, String? expected,
        {String? selected}) async {
      final session = await builder.buildSession(
        filePath: video,
        fileName: '千年女优',
        playbackEntries: [
          LocalPlaybackEntry(
            name: p.basename(video),
            location: MediaLocation.file(video),
            parentLocation: MediaLocation.file(stream),
            sourcePath: source,
            subtitlePath: selected,
          ),
        ],
      );
      expect(session.currentEpisode.subtitleSearchRoot, source);
      expect(session.currentEpisode.subtitlePath, expected);
    }

    await check(work, auto);
    await check(stream, null);
    await check(work, manual, selected: manual);
  });

  test('来源剧名和 TMDB 集名进入本地播放列表且保留媒体路径', () async {
    final item = LocalMediaIndexItem(
      path: r'D:\Anime\Show\Show.S01E01.mkv',
      name: 'Show.S01E01.mkv',
      parentPath: r'D:\Anime\Show',
      sourcePath: r'D:\Anime',
      size: 100,
      modified: DateTime.utc(2026, 8, 6),
      seriesName: 'Show',
      seasonNumber: 1,
      episodeNumber: 1,
      indexedAt: DateTime.utc(2026, 8, 6),
      tmdb: TmdbMetadata(
        id: 196285,
        mediaType: TmdbMediaType.tv,
        title: '异世界悠闲农家',
        language: 'zh-CN',
        matchedAt: DateTime.utc(2026, 8, 6),
        matchConfidence: 1,
        seasons: const <TmdbSeasonMetadata>[
          TmdbSeasonMetadata(
            id: 1,
            seasonNumber: 1,
            name: '第 1 季',
            episodeCount: 1,
            episodes: <TmdbEpisodeMetadata>[
              TmdbEpisodeMetadata(id: 11, episodeNumber: 1, name: '万能农具'),
            ],
          ),
        ],
      ),
    );

    final request = await LocalPlaybackRequestBuilder().build(
      filePath: item.path,
      fileName: '来源剧名 S01',
      playbackEntries: <LocalPlaybackEntry>[
        LocalPlaybackEntry(
          location: item.location,
          parentLocation: item.parentLocation,
          name: item.name,
          title: item.playbackTitleFor('来源剧名 S01'),
          subtitlePath: item.subtitlePath,
        ),
      ],
      playlistAlreadyIsolated: true,
      autoLoadSubtitle: false,
    );

    expect(request.road.identifier, <String>[
      '来源剧名 S01E01 万能农具',
    ]);
    expect(request.title, '来源剧名 S01');
    expect(request.videoPath, item.path);
  });

  test('LocalPlaybackRequestBuilder builds playlist request', () async {
    final request = await LocalPlaybackRequestBuilder().build(
      filePath: r'D:\Anime\Show\02.mkv',
      fileName: '02.mkv',
      directoryFiles: [
        {'path': r'D:\Anime\Show\01.mkv', 'name': '01.mkv'},
        {'path': r'D:\Anime\Show\02.mkv', 'name': '02.mkv'},
      ],
    );

    expect(request.title, '02.mkv');
    expect(request.videoPath, r'D:\Anime\Show\02.mkv');
    expect(request.sourceLabel, '本地文件');
    expect(request.mediaItem.effectiveTitle, '02.mkv');
    expect(request.currentRoad, 0);
    expect(request.currentEpisode, 2);
    expect(request.road.name, '当前剧集');
    expect(request.road.data, [
      r'D:\Anime\Show\01.mkv',
      r'D:\Anime\Show\02.mkv',
    ]);
    expect(request.road.identifier, ['01.mkv', '02.mkv']);
  });

  test('LocalPlaybackRequestBuilder falls back to single file playlist',
      () async {
    final request = await LocalPlaybackRequestBuilder().build(
      filePath: r'D:\Anime\Show\01.mkv',
      fileName: '01.mkv',
      sourceLabel: '本地测试',
    );

    expect(request.sourceLabel, '本地测试');
    expect(request.currentEpisode, 1);
    expect(request.road.name, '播放列表1');
    expect(request.road.data, [r'D:\Anime\Show\01.mkv']);
    expect(request.road.identifier, ['01.mkv']);
  });

  test('LocalPlaybackRequestBuilder ignores invalid playlist entries',
      () async {
    final request = await LocalPlaybackRequestBuilder().build(
      filePath: r'D:\Anime\Show\02.mkv',
      fileName: '02.mkv',
      directoryFiles: [
        {'path': '', 'name': 'broken.mkv'},
        {'path': r'D:\Anime\Show\01.mkv', 'name': ''},
        {'path': r'D:\Anime\Show\02.mkv', 'name': '02.mkv'},
      ],
    );

    expect(request.currentEpisode, 1);
    expect(request.road.data, [r'D:\Anime\Show\02.mkv']);
    expect(request.road.identifier, ['02.mkv']);
  });

  test(
      'LocalPlaybackRequestBuilder inserts selected file when playlist misses it',
      () async {
    final request = await LocalPlaybackRequestBuilder().build(
      filePath: r'D:\Anime\Show\02.mkv',
      fileName: '02.mkv',
      directoryFiles: [
        {'path': r'D:\Anime\Show\01.mkv', 'name': '01.mkv'},
      ],
    );

    expect(request.currentEpisode, 1);
    expect(request.road.data, [
      r'D:\Anime\Show\02.mkv',
      r'D:\Anime\Show\01.mkv',
    ]);
    expect(request.road.identifier, ['02.mkv', '01.mkv']);
  });

  test('LocalPlaybackRequestBuilder removes duplicate playlist paths',
      () async {
    final request = await LocalPlaybackRequestBuilder().build(
      filePath: r'D:\Anime\Show\02.mkv',
      fileName: '02.mkv',
      directoryFiles: [
        {'path': r'D:\Anime\Show\01.mkv', 'name': '01.mkv'},
        {'path': r'D:\Anime\Show\02.mkv', 'name': '02.mkv'},
        {'path': r'D:\Anime\Show\02.mkv', 'name': '02 duplicate.mkv'},
        {'path': r'D:\Anime\Show\01.mkv', 'name': '01 duplicate.mkv'},
      ],
    );

    expect(request.currentEpisode, 2);
    expect(request.road.data, [
      r'D:\Anime\Show\01.mkv',
      r'D:\Anime\Show\02.mkv',
    ]);
    expect(request.road.identifier, ['01.mkv', '02.mkv']);
  });

  test('LocalPlaybackRequestBuilder uses full playlist titles when provided',
      () async {
    final request = await LocalPlaybackRequestBuilder().build(
      filePath: r'D:\Anime\Show\02.mkv',
      fileName: '02.mkv',
      directoryFiles: [
        {
          'path': r'D:\Anime\Show\01.mkv',
          'name': '01.mkv',
          'title': 'Show  第 01 集  开始',
        },
        {
          'path': r'D:\Anime\Show\02.mkv',
          'name': '02.mkv',
          'title': 'Show  第 02 集  继续',
        },
      ],
    );

    expect(request.currentEpisode, 2);
    expect(request.road.identifier, [
      'Show  第 01 集  开始',
      'Show  第 02 集  继续',
    ]);
  });

  test('LocalPlaybackRequestBuilder isolates playlist by recognized series',
      () async {
    final request = await LocalPlaybackRequestBuilder().build(
      filePath: r'D:\Anime\Root\ShowA\ShowA S01E02.mkv',
      fileName: 'ShowA S01E02.mkv',
      directoryFiles: [
        {
          'path': r'D:\Anime\Root\ShowA\ShowA S01E01.mkv',
          'name': 'ShowA S01E01.mkv'
        },
        {
          'path': r'D:\Anime\Root\ShowA\ShowA S01E02.mkv',
          'name': 'ShowA S01E02.mkv'
        },
        {
          'path': r'D:\Anime\Root\ShowB\ShowB S01E01.mkv',
          'name': 'ShowB S01E01.mkv'
        },
      ],
    );

    expect(request.currentEpisode, 2);
    expect(request.road.name, '当前剧集');
    expect(request.road.data, [
      r'D:\Anime\Root\ShowA\ShowA S01E01.mkv',
      r'D:\Anime\Root\ShowA\ShowA S01E02.mkv',
    ]);
  });

  test(
      'LocalPlaybackRequestBuilder preserves isolated sequel and movie playlist',
      () async {
    final request = await LocalPlaybackRequestBuilder().build(
      filePath: r'D:\Anime\中二病也要谈恋爱\第2季\中二病也要谈恋爱 S02E01.mkv',
      fileName: '中二病也要谈恋爱',
      directoryFiles: [
        {
          'path': r'D:\Anime\中二病也要谈恋爱\第1季\中二病也要谈恋爱 S01E01.mkv',
          'name': '第1季 第01集'
        },
        {
          'path': r'D:\Anime\中二病也要谈恋爱\第2季\中二病也要谈恋爱 S02E01.mkv',
          'name': '第2季 第01集'
        },
        {'path': r'D:\Anime\中二病也要谈恋爱\剧场版\中二病也要谈恋爱 剧场版.mkv', 'name': '剧场版'},
      ],
      playlistAlreadyIsolated: true,
    );

    expect(request.currentEpisode, 2);
    expect(request.road.data, [
      r'D:\Anime\中二病也要谈恋爱\第1季\中二病也要谈恋爱 S01E01.mkv',
      r'D:\Anime\中二病也要谈恋爱\第2季\中二病也要谈恋爱 S02E01.mkv',
      r'D:\Anime\中二病也要谈恋爱\剧场版\中二病也要谈恋爱 剧场版.mkv',
    ]);
    expect(request.road.identifier, ['第1季 第01集', '第2季 第01集', '剧场版']);
  });

  test('LocalPlaybackRequestBuilder falls back to parent directory grouping',
      () async {
    final request = await LocalPlaybackRequestBuilder().build(
      filePath: r'D:\Anime\Root\ShowA\02.mkv',
      fileName: '02.mkv',
      directoryFiles: [
        {'path': r'D:\Anime\Root\ShowA\01.mkv', 'name': '01.mkv'},
        {'path': r'D:\Anime\Root\ShowA\02.mkv', 'name': '02.mkv'},
        {'path': r'D:\Anime\Root\ShowB\01.mkv', 'name': '01.mkv'},
      ],
    );

    expect(request.currentEpisode, 2);
    expect(request.road.data, [
      r'D:\Anime\Root\ShowA\01.mkv',
      r'D:\Anime\Root\ShowA\02.mkv',
    ]);
  });

  test('LocalPlaybackRequestBuilder matches same-name subtitle', () async {
    final dir = await Directory.systemTemp.createTemp('kanyingyin_subtitle_');
    addTearDown(() async {
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    });

    final video = File('${dir.path}${Platform.pathSeparator}Episode 01.mkv');
    final subtitle = File('${dir.path}${Platform.pathSeparator}Episode 01.ass');
    await video.writeAsBytes([0]);
    await subtitle.writeAsString('[Script Info]');

    final request = await LocalPlaybackRequestBuilder().build(
      filePath: video.path,
      fileName: 'Episode 01.mkv',
    );

    expect(request.subtitlePath, subtitle.path);
  });

  test('LocalPlaybackRequestBuilder matches subtitle by episode number',
      () async {
    final dir = await Directory.systemTemp.createTemp('kanyingyin_subtitle_');
    addTearDown(() async {
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    });

    final video = File('${dir.path}${Platform.pathSeparator}Show S01E05.mkv');
    final subsDir = Directory('${dir.path}${Platform.pathSeparator}字幕');
    await subsDir.create();
    final subtitle = File(
      '${subsDir.path}${Platform.pathSeparator}Show - 05.chs.srt',
    );
    await video.writeAsBytes([0]);
    await subtitle.writeAsString('1\n00:00:00,000 --> 00:00:01,000\nHi');

    final request = await LocalPlaybackRequestBuilder().build(
      filePath: video.path,
      fileName: 'Show S01E05.mkv',
    );

    expect(request.subtitlePath, subtitle.path);
  });

  test('LocalPlaybackRequestBuilder prefers same-name subtitle', () async {
    final dir = await Directory.systemTemp.createTemp('kanyingyin_subtitle_');
    addTearDown(() async {
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    });

    final video = File('${dir.path}${Platform.pathSeparator}Show S01E06.mkv');
    final sameName =
        File('${dir.path}${Platform.pathSeparator}Show S01E06.ass');
    final subsDir = Directory('${dir.path}${Platform.pathSeparator}Subs');
    await subsDir.create();
    final episodeMatch = File(
      '${subsDir.path}${Platform.pathSeparator}Show - 06.zh.srt',
    );
    await video.writeAsBytes([0]);
    await sameName.writeAsString('[Script Info]');
    await episodeMatch.writeAsString('1\n00:00:00,000 --> 00:00:01,000\nHi');

    final request = await LocalPlaybackRequestBuilder().build(
      filePath: video.path,
      fileName: 'Show S01E06.mkv',
    );

    expect(request.subtitlePath, sameName.path);
  });

  test('LocalPlaybackRequestBuilder respects disabled auto subtitle', () async {
    final dir =
        await Directory.systemTemp.createTemp('kanyingyin_subtitle_disabled_');
    addTearDown(() async {
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    });

    final video = File('${dir.path}${Platform.pathSeparator}Episode 02.mkv');
    final subtitle = File('${dir.path}${Platform.pathSeparator}Episode 02.srt');
    await video.writeAsBytes([0]);
    await subtitle.writeAsString('1\n00:00:00,000 --> 00:00:01,000\nHi');

    final request = await LocalPlaybackRequestBuilder().build(
      filePath: video.path,
      fileName: 'Episode 02.mkv',
      autoLoadSubtitle: false,
    );

    expect(request.subtitlePath, isNull);
  });
}

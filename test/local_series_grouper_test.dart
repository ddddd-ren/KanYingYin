import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/modules/local/local_episode_info.dart';
import 'package:kanyingyin/modules/local/local_file_item.dart';
import 'package:kanyingyin/modules/local/local_media_index_item.dart';
import 'package:kanyingyin/services/local_media_library_builder.dart';
import 'package:kanyingyin/services/local_series_grouper.dart';

void main() {
  test('混合目录按原始剧名分海报，保留缺集、版本、季号及独立附加内容', () {
    final names = [
      '迷宫饭.S01E09.1080p.mkv',
      '迷宫饭.S01E02.4K.mkv',
      '迷宫饭.S01E02.1080p.mkv',
      '迷宫饭.S02E01.mkv',
      '迷宫饭 SP01.mkv',
      '迷宫饭 幕后花絮.mkv',
      '迷宫饭 剧场版.mkv',
      '迷宫饭续章.S01E01.mkv',
      '鬼灭之刃.S01E03.mkv',
    ];
    final videos = [
      for (final name in names) _video(path: 'D:/视频/混合目录/$name', name: name),
    ];
    for (final source in [videos, videos.reversed]) {
      final groups = const LocalSeriesGrouper().group(source);
      expect(groups, hasLength(7));
      expect(groups.map((g) => g.title).toSet(), {
        '迷宫饭 S01',
        '迷宫饭 S02',
        '迷宫饭 特别篇',
        '迷宫饭 花絮',
        '迷宫饭 剧场版',
        '迷宫饭续章 S01',
        '鬼灭之刃 S01',
      });
      final main = groups.singleWhere((g) => g.title == '迷宫饭 S01');
      expect(main.episodes.map((e) => e.name), [names[1], names[2], names[0]]);
      expect(groups.expand((g) => g.episodes).toSet(), videos.toSet());
    }
  });

  test('独立电影续集和四位数字标题保留原名，不与相同尾号的其他影片合并', () {
    const titles = [
      '速度与激情1',
      '速度与激情2',
      '速度与激情3',
      '流浪地球2',
      '银翼杀手2049',
      '银翼杀手',
      'The 100',
      '1923',
    ];
    final groups = const LocalSeriesGrouper().group([
      for (final title in titles)
        _video(path: 'D:/电影/$title.1080p.mkv', name: '$title.1080p.mkv'),
    ]);
    expect(groups.map((g) => g.title), titles);
    expect(groups.map((g) => g.searchTitle), titles);
  });

  test('本地索引墙按剧名、年份与来源隔离，显示名相同也保留不同作品键', () {
    LocalMediaIndexItem item(String name, {String source = 'D:/视频'}) =>
        LocalMediaIndexItem(
          path: 'D:/视频/混合目录/$name',
          name: name,
          parentPath: 'D:/视频/混合目录',
          sourcePath: source,
          size: 100,
          modified: DateTime(2026),
          seriesName: '旧目录标题',
          indexedAt: DateTime(2026),
        );
    final entries = [
      item('同名剧 (2019) S01E01.mkv'),
      item('同名剧 (2019) S01E02.mkv'),
      item('同名剧 (2024) S01E01.mkv'),
      item('同名剧 (2024) S01E01.mkv', source: 'D:/视频/混合目录'),
      item('另一部剧 S01E01.mkv'),
      item('同名电影 (1999) [1080p].mkv'),
      item('同名电影 (1999) [4K].mkv'),
      item('同名电影 (2024).mkv'),
    ];
    for (final input in [entries, entries.reversed]) {
      final groups = const LocalMediaLibraryBuilder().buildSeries(
        input,
        sourceTitlesByMediaId: {
          for (final e in input.where((e) => e.name.startsWith('同名剧')))
            e.id: '同名剧 S01',
        },
      );
      expect(groups, hasLength(6));
      expect(groups.map((g) => g.key).toSet(), hasLength(6));
      expect(groups.map((g) => g.episodeCount),
          unorderedEquals([2, 1, 1, 1, 2, 1]));
      expect(groups.expand((g) => g.episodes).toSet(), entries.toSet());
      expect(groups.where((g) => g.title == '同名剧 S01'), hasLength(3));
      expect(
          groups.singleWhere((g) => g.episodes.contains(entries[0])).episodes,
          unorderedEquals(entries.take(2)));
    }
  });

  test('旧索引误用了同一目录名时，明确的原片剧名仍各自归组', () {
    final videos = [
      for (final title in ['甲剧', '乙剧'])
        for (final n in [1, 2])
          _video(
            path: 'D:/视频/混合目录/$title.S01E0$n.mkv',
            name: '$title.S01E0$n.mkv',
            seriesName: '混合目录',
            seasonNumber: 1,
            episodeNumber: n,
          ),
    ];
    final groups = const LocalSeriesGrouper().group(videos);
    expect(groups.map((g) => g.title), ['甲剧 S01', '乙剧 S01']);
    expect(groups.map((g) => g.episodeCount), [2, 2]);
  });

  test('合集目录名中的 OVA 不改变正剧类型，实际的 OVA 单独显示', () {
    const root = 'D:/动漫/[DBD-Raws][魔神英雄传][01-45TV全集+OVA][1080P]';
    final groups = const LocalSeriesGrouper().group([
      for (final name in [
        '[DBD-Raws][魔神英雄传][20][1080P].mkv',
        '[DBD-Raws][魔神英雄传][OVA][02].mkv',
      ])
        _video(path: '$root/$name', name: name),
    ]);
    expect(groups.map((g) => g.title), ['魔神英雄传', '魔神英雄传 OVA']);
  });

  test('不同季度也不能用较短剧名替换另一部作品的完整剧名', () {
    final videos = [
      for (final name in ['光阴之外.S01E01.mkv', '光阴之外续章.S02E01.mkv'])
        _video(path: 'D:/动漫/混合目录/$name', name: name),
    ];
    for (final input in [videos, videos.reversed]) {
      final groups = const LocalSeriesGrouper().group(input);
      expect(groups.map((g) => g.title),
          unorderedEquals(['光阴之外 S01', '光阴之外续章 S02']));
    }
  });

  test('已确认的作品与其他目录同名未匹配文件分开，海报不会串到另一目录', () {
    final matched = _video(
        path: 'D:/甲/同名剧.S01E01.mkv',
        name: '同名剧.S01E01.mkv',
        seriesName: '同名剧',
        seasonNumber: 1,
        episodeNumber: 1,
        cover: 'D:/甲/海报.jpg',
        tmdbIdentity: 'tv:42');
    final unknown = _video(
        path: 'D:/乙/同名剧.S01E01.mkv',
        name: '同名剧.S01E01.mkv',
        seriesName: '同名剧',
        seasonNumber: 1,
        episodeNumber: 1);
    for (final items in [
      [matched, unknown],
      [unknown, matched]
    ]) {
      final groups = const LocalSeriesGrouper().group(items);
      expect(groups, hasLength(2));
      expect(groups.singleWhere((g) => g.episodes.contains(unknown)).cover,
          isNull);
      expect(groups.singleWhere((g) => g.episodes.contains(matched)).cover,
          'D:/甲/海报.jpg');
    }
  });

  test('补上身份后仍按最初顺序决定跨季影片的归属', () {
    LocalFileItem item(String folder, int part, int? season, String? id) =>
        _video(
          path: 'D:/$folder/Movie $part.mkv',
          name: 'Movie $part.mkv',
          seriesName: folder,
          episodeNumber: season == null ? null : part,
          seasonNumber: season,
          tmdbIdentity: id,
        );
    final first = item('甲作品', 1, 1, null);
    final second = item('乙作品', 2, 2, 'tv:7');
    final identified = item('甲作品', 3, 1, 'tv:7');
    final noSeason = item('另一个目录', 4, null, 'tv:7');
    final groups =
        const LocalSeriesGrouper().group([first, second, identified, noSeason]);
    expect(groups.map((group) => group.episodes.toSet()), [
      {first, identified, noSeason},
      {second},
    ]);
  });

  test('LocalSeriesGrouper uses the manual series title override', () {
    final groups = const LocalSeriesGrouper().group([
      LocalFileItem(
        path: r'D:\Anime\Show\Show S01E01.mkv',
        name: 'Show S01E01.mkv',
        size: 1,
        modified: DateTime(2026),
        isDirectory: false,
        isVideo: true,
        seriesTitleOverride: '我喜欢的剧名',
        episodeInfo: const LocalEpisodeInfo(
          seriesName: 'Show',
          episodeNumber: 1,
        ),
      ),
    ]);

    expect(groups.single.title, '我喜欢的剧名');
  });

  test('LocalSeriesGrouper 保留同系列剧场版的完整剧名覆盖', () {
    const fullTitle = '剧场版 假面骑士OOO：精彩绝伦 将军与21枚核心硬币';
    final groups = const LocalSeriesGrouper().group([
      _video(
        path: r'D:\a TV\假面骑士OOO\假面骑士OOO 第01集.mkv',
        name: '假面骑士OOO 第01集.mkv',
        seriesName: '假面骑士OOO',
        episodeNumber: 1,
      ),
      _video(
        path:
            r'D:\a TV\剧场版 假面骑士OOO：精彩绝伦 将军与21枚核心硬币\剧场版 假面骑士OOO：精彩绝伦 将军与21枚核心硬币.mkv',
        name: '剧场版 假面骑士OOO：精彩绝伦 将军与21枚核心硬币.mkv',
        seriesTitleOverride: fullTitle,
      ),
    ]);

    expect(groups, hasLength(2));
    expect(groups.last.title, fullTitle);
  });

  test('LocalSeriesGrouper separates seasons and movies', () {
    final groups = const LocalSeriesGrouper().group([
      _video(
        path: r'D:\Anime\Root\ShowA\ShowA S01E02.mkv',
        name: 'ShowA S01E02.mkv',
        seriesName: 'ShowA',
        seasonNumber: 1,
        episodeNumber: 2,
      ),
      _video(
        path: r'D:\Anime\Root\ShowA\ShowA S01E01.mkv',
        name: 'ShowA S01E01.mkv',
        seriesName: 'ShowA',
        seasonNumber: 1,
        episodeNumber: 1,
      ),
      _video(
        path: r'D:\Anime\Root\ShowA S02\ShowA S02E01.mkv',
        name: 'ShowA S02E01.mkv',
        seriesName: 'ShowA S02',
        seasonNumber: 2,
        episodeNumber: 1,
      ),
      _video(
        path: r'D:\Anime\Root\ShowA Movie\ShowA Movie.mkv',
        name: 'ShowA Movie.mkv',
        seriesName: 'ShowA Movie',
        episodeNumber: 1,
      ),
      _video(
        path: r'D:\Anime\Root\ShowB\ShowB S01E01.mkv',
        name: 'ShowB S01E01.mkv',
        seriesName: 'ShowB',
        seasonNumber: 1,
        episodeNumber: 1,
      ),
    ]);

    expect(groups.length, 4);
    expect(groups.first.title, 'ShowA S01');
    expect(groups.first.episodeCount, 2);
    expect(groups.first.episodes.map((item) => item.name), [
      'ShowA S01E01.mkv',
      'ShowA S01E02.mkv',
    ]);
    expect(groups[1].title, 'ShowA S02');
    expect(groups[2].title, 'ShowA 剧场版');
    expect(groups[3].title, 'ShowB S01');
  });

  test('LocalSeriesGrouper separates sequels and movie titles', () {
    final groups = const LocalSeriesGrouper().group([
      _video(
        path: r'D:\Anime\Root\危笑\危笑.mkv',
        name: '危笑.mkv',
        seriesName: '危笑',
        episodeNumber: 1,
      ),
      _video(
        path: r'D:\Anime\Root\危笑2\危笑2.mkv',
        name: '危笑2.mkv',
        seriesName: '危笑2',
        episodeNumber: 1,
      ),
      _video(
        path: r'D:\Anime\Root\命运石之门\命运石之门.mkv',
        name: '命运石之门.mkv',
        seriesName: '命运石之门',
        episodeNumber: 1,
      ),
      _video(
        path: r'D:\Anime\Root\命运石之门 剧场版\movie.mkv',
        name: 'movie.mkv',
        seriesName: '剧场版 命运石之门 负荷领域的既视感',
        episodeNumber: 1,
      ),
    ]);

    expect(groups.length, 4);
    expect(groups.map((group) => group.title), [
      '危笑',
      '危笑 2',
      '命运石之门',
      '命运石之门 剧场版',
    ]);
    expect(groups.map((group) => group.episodeCount), [1, 1, 1, 1]);
  });

  test('LocalSeriesGrouper separates release variants by season and type', () {
    final groups = const LocalSeriesGrouper().group([
      _video(
        path: r'D:\Anime\Root\中二病也要谈恋爱\NW 中二病也要谈恋爱！ 第一季 第01集.mkv',
        name: 'NW 中二病也要谈恋爱！ 第一季 第01集.mkv',
        seriesName: 'NW 中二病也要谈恋爱',
        seasonNumber: 1,
        episodeNumber: 1,
      ),
      _video(
        path: r'D:\Anime\Root\中二病也要谈恋爱 恋\NW 中二病也要谈恋爱！恋 第01集.mkv',
        name: 'NW 中二病也要谈恋爱！恋 第01集.mkv',
        seriesName: 'NW 中二病也要谈恋爱 恋',
        seasonNumber: 2,
        episodeNumber: 1,
      ),
      _video(
        path: r'D:\Anime\Root\小鸟游六花・改\movie.mkv',
        name: 'movie.mkv',
        seriesName: '剧场版 中二病也要谈恋爱 小鸟游六花・改',
        episodeNumber: 1,
      ),
      _video(
        path: r'D:\Anime\Root\中二病也要谈恋爱\第1季\[4K_NW] 中二病也要谈恋爱 第1季 OVA.mkv',
        name: '[4K_NW] 中二病也要谈恋爱 第1季 OVA.mkv',
      ),
    ]);

    expect(groups.length, 4);
    expect(groups.map((group) => group.title), [
      '中二病也要谈恋爱 S01',
      '中二病也要谈恋爱 S02',
      '中二病也要谈恋爱 剧场版',
      '中二病也要谈恋爱 S01 OVA',
    ]);
  });

  test('LocalSeriesGrouper separates real nested seasons and specials', () {
    final groups = const LocalSeriesGrouper().group([
      _video(
        path: r'D:\a TV\中二病也要谈恋爱\剧场版\[4K_NW] 中二病也要谈恋爱 剧场版 01.mkv',
        name: '[4K_NW] 中二病也要谈恋爱 剧场版 01.mkv',
      ),
      _video(
        path: r'D:\a TV\中二病也要谈恋爱\剧场版\[4K_NW] 中二病也要谈恋爱 剧场版 02 Take On Me.mkv',
        name: '[4K_NW] 中二病也要谈恋爱 剧场版 02 Take On Me.mkv',
      ),
      _video(
        path: r'D:\a TV\中二病也要谈恋爱\第1季\[4K_NW] 中二病也要谈恋爱 第1季 01.mkv',
        name: '[4K_NW] 中二病也要谈恋爱 第1季 01.mkv',
      ),
      _video(
        path: r'D:\a TV\中二病也要谈恋爱\第1季\[4K_NW] 中二病也要谈恋爱 第1季 OVA.mkv',
        name: '[4K_NW] 中二病也要谈恋爱 第1季 OVA.mkv',
      ),
      _video(
        path: r'D:\a TV\中二病也要谈恋爱\第2季\[4K_NW] 中二病也要谈恋爱 第2季 01.mkv',
        name: '[4K_NW] 中二病也要谈恋爱 第2季 01.mkv',
      ),
      _video(
        path: r'D:\a TV\中二病也要谈恋爱\第2季\[4K_NW] 中二病也要谈恋爱 第2季 OVA.mkv',
        name: '[4K_NW] 中二病也要谈恋爱 第2季 OVA.mkv',
      ),
    ]);

    expect(groups.length, 5);
    expect(groups.map((group) => group.title), [
      '中二病也要谈恋爱 剧场版',
      '中二病也要谈恋爱 S01',
      '中二病也要谈恋爱 S01 OVA',
      '中二病也要谈恋爱 S02',
      '中二病也要谈恋爱 S02 OVA',
    ]);
    expect(groups.map((group) => group.episodeCount), [2, 1, 1, 1, 1]);
  });

  test('LocalSeriesGrouper keeps unrelated similar titles separated', () {
    final groups = const LocalSeriesGrouper().group([
      _video(
        path: r'D:\Anime\Root\黑天鹅\Black Swan.mkv',
        name: 'Black Swan.mkv',
        seriesName: '黑天鹅',
        episodeNumber: 1,
      ),
      _video(
        path: r'D:\Anime\Root\黑镜\Black Mirror.mkv',
        name: 'Black Mirror.mkv',
        seriesName: '黑镜',
        episodeNumber: 1,
      ),
    ]);

    expect(groups.length, 2);
    expect(groups.map((group) => group.title), ['黑天鹅', '黑镜']);
  });

  test('LocalSeriesGrouper 按 TMDB 身份合并同季度不同发布组并保留季度边界', () {
    final groups = const LocalSeriesGrouper().group([
      _video(
        path: r'D:\Anime\Isekai S02\Isekai Nonbiri Nouka 2 - 01.mkv',
        name: 'Isekai Nonbiri Nouka 2 - 01.mkv',
        seriesName: 'Isekai Nonbiri Nouka 2',
        seasonNumber: 2,
        episodeNumber: 1,
        tmdbIdentity: 'tv:123',
      ),
      _video(
        path: r'D:\Anime\Isekai S02\Isekai Nonbiri Nouka - 01.mkv',
        name: 'Isekai Nonbiri Nouka - 01.mkv',
        seriesName: 'Isekai Nonbiri Nouka',
        seasonNumber: 2,
        episodeNumber: 1,
        tmdbIdentity: 'tv:123',
      ),
      _video(
        path: r'D:\Anime\Isekai S01\Isekai Nonbiri Nouka - 01.mkv',
        name: 'Isekai Nonbiri Nouka - 01.mkv',
        seriesName: 'Isekai Nonbiri Nouka',
        seasonNumber: 1,
        episodeNumber: 1,
        tmdbIdentity: 'tv:123',
      ),
    ]);

    expect(groups, hasLength(2));
    expect(groups.map((group) => group.title), [
      'Isekai Nonbiri Nouka S02',
      'Isekai Nonbiri Nouka S01',
    ]);
    expect(groups.first.episodeCount, 2);
    expect(groups.last.episodeCount, 1);
  });

  test('LocalSeriesGrouper 不合并名称前缀相同的独立 TMDB 影片', () {
    final groups = const LocalSeriesGrouper().group([
      _video(
        path: r'D:\电影\假面骑士OOO\假面骑士OOO.mkv',
        name: '假面骑士OOO.mkv',
        seriesName: '假面骑士OOO',
        episodeNumber: 1,
      ),
      _video(
        path: r'D:\电影\假面骑士OOO 10周年 复活的核心硬币\假面骑士OOO 10周年 复活的核心硬币.mkv',
        name: '假面骑士OOO 10周年 复活的核心硬币.mkv',
        seriesName: '假面骑士OOO 10周年 复活的核心硬币',
        episodeNumber: 10,
      ),
    ]);

    expect(groups, hasLength(2));
    expect(groups.map((group) => group.episodeCount), [1, 1]);
  });

  test('LocalSeriesGrouper 不合并同目录内 TMDB 身份冲突的剧集', () {
    final groups = const LocalSeriesGrouper().group([
      _video(
        path: r'D:\Anime\Show\Show S01E01.mkv',
        name: 'Show S01E01.mkv',
        seriesName: 'Show',
        seasonNumber: 1,
        episodeNumber: 1,
        tmdbIdentity: 'tv:101',
      ),
      _video(
        path: r'D:\Anime\Show\Show S01E02.mkv',
        name: 'Show S01E02.mkv',
        seriesName: 'Show',
        seasonNumber: 1,
        episodeNumber: 2,
        tmdbIdentity: 'tv:202',
      ),
    ]);

    expect(groups, hasLength(2));
    expect(groups.map((group) => group.episodeCount), <int>[1, 1]);
  });

  test('LocalSeriesGrouper 使用目录剧名覆盖合并解析漂移的同季度剧集', () {
    final groups = const LocalSeriesGrouper().group([
      _video(
        path: r'D:\Anime\Show\Show S01E01.mkv',
        name: 'Show S01E01.mkv',
        seriesName: 'Show',
        seasonNumber: 1,
        episodeNumber: 1,
        seriesTitleOverride: '锁定剧名',
      ),
      _video(
        path: r'D:\Anime\Show\Show Final Part S01E02.mkv',
        name: 'Show Final Part S01E02.mkv',
        seriesName: 'Show Final Part',
        seasonNumber: 1,
        episodeNumber: 2,
        seriesTitleOverride: '锁定剧名',
      ),
    ]);

    expect(groups, hasLength(1));
    expect(groups.single.title, '锁定剧名');
    expect(groups.single.episodeCount, 2);
  });

  test('LocalSeriesGrouper 将同一文件夹内的最终章归入主剧集', () {
    final groups = const LocalSeriesGrouper().group([
      _video(
        path: r'D:\a TV\假面骑士OOO\假面骑士OOO 第46集.mkv',
        name: '假面骑士OOO 第46集.mkv',
        seriesName: '假面骑士OOO',
        episodeNumber: 46,
      ),
      _video(
        path: r'D:\a TV\假面骑士OOO\假面骑士OOO 最终章 47-48（导演剪辑版）.mkv',
        name: '假面骑士OOO 最终章 47-48（导演剪辑版）.mkv',
        seriesName: '假面骑士OOO 最终章',
        episodeNumber: 47,
      ),
    ]);

    expect(groups, hasLength(1));
    expect(groups.single.title, '假面骑士OOO');
    expect(groups.single.episodeCount, 2);
  });

  test('LocalSeriesGrouper groups unrecognized files by parent directory', () {
    final groups = const LocalSeriesGrouper().group([
      _video(path: r'D:\Anime\Root\ShowA\02.mkv', name: '02.mkv'),
      _video(path: r'D:\Anime\Root\ShowA\01.mkv', name: '01.mkv'),
      _video(path: r'D:\Anime\Root\ShowB\01.mkv', name: '01.mkv'),
    ]);

    expect(groups.length, 2);
    expect(groups.first.title, 'ShowA');
    expect(groups.first.episodeCount, 2);
    expect(groups.first.episodes.map((item) => item.name), [
      '01.mkv',
      '02.mkv',
    ]);
    expect(groups.last.title, 'ShowB');
  });

  test('LocalSeriesGrouper uses recognized episode titles for playback', () {
    final groups = const LocalSeriesGrouper().group([
      _video(
        path: r'D:\Anime\Root\ShowA\ShowA S01E01.mkv',
        name: 'ShowA S01E01.mkv',
        seriesName: 'ShowA',
        seasonNumber: 1,
        episodeNumber: 1,
        episodeTitle: '起点',
      ),
      _video(
        path: r'D:\Anime\Root\ShowA\ShowA S01E02.mkv',
        name: 'ShowA S01E02.mkv',
        seriesName: 'ShowA',
        seasonNumber: 1,
        episodeNumber: 2,
        episodeTitle: '继续',
      ),
    ]);

    expect(groups.first.playlistFilesForPlayback, [
      {
        'path': r'D:\Anime\Root\ShowA\ShowA S01E01.mkv',
        'name': 'ShowA S01E01.mkv',
        'title': 'ShowA S01E01 起点',
      },
      {
        'path': r'D:\Anime\Root\ShowA\ShowA S01E02.mkv',
        'name': 'ShowA S01E02.mkv',
        'title': 'ShowA S01E02 继续',
      },
    ]);
  });

  test('LocalSeriesGrouper keeps raw movie playback titles compact', () {
    final groups = const LocalSeriesGrouper().group([
      _video(
        path:
            r'D:\Movie\因果报应 Maharaja 2024 HQ WEB DL DT\因果报应 Maharaja 2024 HQ WEB DL DT 01.mkv',
        name: '因果报应 Maharaja 2024 HQ WEB DL DT 01.mkv',
      ),
    ]);

    expect(groups.single.title, '因果报应 Maharaja');
    expect(groups.single.playlistFilesForPlayback.single['title'],
        '因果报应 Maharaja 2024 HQ WEB DL DT 01');
  });
}

LocalFileItem _video({
  required String path,
  required String name,
  String? seriesName,
  int? seasonNumber,
  int? episodeNumber,
  String? episodeTitle,
  String? seriesTitleOverride,
  String? tmdbIdentity,
  String? cover,
}) {
  return LocalFileItem(
    path: path,
    name: name,
    size: 1024,
    modified: DateTime(2026),
    isDirectory: false,
    isVideo: true,
    seriesTitleOverride: seriesTitleOverride,
    tmdbIdentity: tmdbIdentity,
    cover: cover,
    episodeInfo: episodeNumber == null || seriesName == null
        ? null
        : LocalEpisodeInfo(
            seriesName: seriesName,
            seasonNumber: seasonNumber,
            episodeNumber: episodeNumber,
            episodeTitle: episodeTitle,
          ),
  );
}

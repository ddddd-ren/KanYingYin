import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/modules/local/tmdb_image_override.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/services/tmdb/tmdb_metadata_merge_policy.dart';
import 'package:kanyingyin/services/tmdb/tmdb_episode_title_resolver.dart';
import 'package:kanyingyin/services/tmdb/tmdb_poster_policy.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_options.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_subject.dart';

void main() {
  const mergePolicy = TmdbMetadataMergePolicy();
  const posterPolicy = TmdbPosterPolicy();

  test('字段锁定和覆盖选项统一保留已有内容', () {
    final existing = _metadata(
      title: '用户标题',
      overview: '用户简介',
      posterUrl: '/old.jpg',
      backdropUrl: '/old-backdrop.jpg',
    );
    final fetched = _metadata(
      title: 'TMDB 标题',
      overview: 'TMDB 简介',
      posterUrl: '/new.jpg',
      backdropUrl: '/new-backdrop.jpg',
    );

    final merged = mergePolicy.merge(
      existing: existing,
      fetched: fetched,
      options: const TmdbScrapeOptions.defaults(),
      locks: const TmdbFieldLocks(title: true),
      matchConfidence: 0.92,
    );

    expect(merged.title, '用户标题');
    expect(merged.overview, 'TMDB 简介');
    expect(merged.posterUrl, '/new.jpg');
    expect(merged.backdropUrl, '/new-backdrop.jpg');
    expect(merged.matchConfidence, 0.92);
  });

  test('关闭图片抓取时保留已有海报和背景图', () {
    final existing = _metadata(
      title: '旧标题',
      posterUrl: '/old.jpg',
      backdropUrl: '/old-backdrop.jpg',
    );
    final fetched = _metadata(
      title: '新标题',
      posterUrl: '/new.jpg',
      backdropUrl: '/new-backdrop.jpg',
    );

    final merged = mergePolicy.merge(
      existing: existing,
      fetched: fetched,
      options: const TmdbScrapeOptions.defaults().copyWith(
        fetchPoster: false,
        fetchBackdrop: false,
      ),
      matchConfidence: 0.8,
    );

    expect(merged.posterUrl, '/old.jpg');
    expect(merged.backdropUrl, '/old-backdrop.jpg');
  });

  test('本地目录只有部分季度时仍保留特别篇和全季参考资料', () {
    final fetched = _metadata(
      title: '三体',
      type: TmdbMediaType.tv,
      seasons: <TmdbSeasonMetadata>[
        _season(3, '/s3.jpg'),
        _season(0, '/s0.jpg'),
        _season(1, '/s1.jpg'),
        _season(2, '/s2.jpg'),
      ],
    );

    final merged = mergePolicy.merge(
      fetched: fetched,
      options: const TmdbScrapeOptions.defaults(),
      matchConfidence: 0.9,
      existingSeasons: const <int>{1, 3},
    );

    expect(
      merged.seasons.map((season) => season.seasonNumber),
      <int>[0, 1, 2, 3],
    );
  });

  test('切换作品或媒体类型时隔离旧别名、图片、季集和人员资料', () {
    final old = _metadata(
      title: '旧作',
      type: TmdbMediaType.tv,
      seasons: [
        _season(1, '/old.jpg', episodes: [_episode(1, '旧集')])
      ],
    ).copyWith(
      aliases: ['旧别名'],
      imageOverride: const TmdbImageOverride(poster: '/old.jpg'),
      cast: const [TmdbPersonMetadata(id: 1, name: '旧演员')],
    );
    for (final type in TmdbMediaType.values) {
      final fetched = TmdbMetadata(
        id: type == TmdbMediaType.tv ? 2 : 1,
        mediaType: type,
        title: '新作',
        language: 'zh-CN',
        matchedAt: DateTime.utc(2026),
        matchConfidence: 1,
      );
      final merged = mergePolicy.merge(
        existing: old,
        fetched: fetched,
        options: const TmdbScrapeOptions.defaults(),
        matchConfidence: 1,
      );
      expect(merged, fetched);
    }
  });

  test('同一季缺集时保留旧资料，TMDB 更换单集 ID 后不继承旧集信息', () {
    final old = _season(1, null, episodes: [
      _episode(1, '旧集').copyWith(aliases: ['old'], runtime: 33),
      _episode(2, '已保存的集'),
    ]);
    final fresh = _season(1, null, episodes: [
      const TmdbEpisodeMetadata(id: 99, episodeNumber: 1, name: '新集'),
    ]).copyWith(needsRetry: true);
    final merged = mergePolicy.mergeSeason(fresh, old);
    expect(merged.episodes.first.aliases, isEmpty);
    expect(merged.episodes.first.runtime, isNull);
    expect(merged.episodes.last.name, '已保存的集');
    expect(merged.needsRetry, isTrue);
  });

  test('电视剧优先季度海报且缺失时回退作品海报', () {
    final metadata = _metadata(
      title: '三体',
      type: TmdbMediaType.tv,
      posterUrl: '/work.jpg',
      seasons: <TmdbSeasonMetadata>[
        _season(1, '/s1.jpg'),
        _season(2, null),
      ],
    );

    expect(
      posterPolicy.select(
        metadata,
        seasonNumber: 1,
        options: const TmdbScrapeOptions.defaults(),
      ),
      '/s1.jpg',
    );
    expect(
      posterPolicy.select(
        metadata,
        seasonNumber: 2,
        options: const TmdbScrapeOptions.defaults(),
      ),
      '/work.jpg',
    );
  });

  test('手动图片覆盖优先于默认海报且不受重新刮削选项影响', () {
    final metadata = _metadata(
      title: '三体',
      type: TmdbMediaType.tv,
      posterUrl: '/work.jpg',
      seasons: <TmdbSeasonMetadata>[
        _season(1, '/season-default.jpg'),
      ],
    ).copyWith(
      imageOverride: const TmdbImageOverride(
        poster: '/work-picked.jpg',
        seasonPosters: <int, String>{1: '/season-picked.jpg'},
      ),
    );

    expect(
      posterPolicy.select(
        metadata,
        seasonNumber: 1,
        options: const TmdbScrapeOptions.defaults().copyWith(
          fetchPoster: false,
        ),
        existingPoster: '/existing.jpg',
      ),
      '/season-picked.jpg',
    );
    expect(
      posterPolicy.select(
        metadata,
        seasonNumber: null,
        options: const TmdbScrapeOptions.defaults().copyWith(
          overwritePoster: false,
        ),
        existingPoster: '/existing.jpg',
      ),
      '/work-picked.jpg',
    );
  });

  test('海报锁定或关闭抓取时返回已有图片', () {
    final metadata = _metadata(
      title: '三体',
      type: TmdbMediaType.tv,
      posterUrl: '/work.jpg',
      seasons: <TmdbSeasonMetadata>[_season(1, '/s1.jpg')],
    );

    expect(
      posterPolicy.select(
        metadata,
        seasonNumber: 1,
        options: const TmdbScrapeOptions.defaults(),
        locks: const TmdbFieldLocks(poster: true),
        existingPoster: '/locked.jpg',
      ),
      '/locked.jpg',
    );
    expect(
      posterPolicy.select(
        metadata,
        seasonNumber: 1,
        options: const TmdbScrapeOptions.defaults().copyWith(
          fetchPoster: false,
        ),
        existingPoster: '/existing.jpg',
      ),
      '/existing.jpg',
    );
  });

  test('合并元数据时始终采用详情返回的类型', () {
    final existing = _metadata(
      title: '旧标题',
      genres: const <String>['剧情'],
    );
    final fetched = _metadata(
      title: '新标题',
      genres: const <String>['动画', '科幻'],
    );

    final merged = mergePolicy.merge(
      existing: existing,
      fetched: fetched,
      options: const TmdbScrapeOptions.defaults(),
      locks: const TmdbFieldLocks(title: true, overview: true, poster: true),
      matchConfidence: 0.9,
    );

    expect(merged.genres, const <String>['动画', '科幻']);
  });

  test('逐集资料按季度和集号采用本次 TMDB 集名', () {
    final existing = _metadata(
      title: '三体',
      type: TmdbMediaType.tv,
      seasons: <TmdbSeasonMetadata>[
        _season(
          1,
          '/cached.jpg',
          episodes: <TmdbEpisodeMetadata>[
            _episode(1, '用户集名'),
          ],
        ),
      ],
    );
    final fetched = _metadata(
      title: '三体',
      type: TmdbMediaType.tv,
      seasons: <TmdbSeasonMetadata>[
        _season(
          1,
          '/new.jpg',
          episodes: <TmdbEpisodeMetadata>[
            _episode(1, '第一集'),
            _episode(2, '第二集'),
          ],
        ),
      ],
    );

    final merged = mergePolicy.merge(
      existing: existing,
      fetched: fetched,
      options: const TmdbScrapeOptions.defaults().copyWith(fetchPoster: false),
      matchConfidence: 0.9,
    );

    expect(merged.seasons.single.posterUrl, '/cached.jpg');
    expect(merged.seasons.single.episodes, hasLength(2));
    expect(merged.seasons.single.episodes.first.name, '第一集');
  });

  test('关闭逐集名称时清空旧集名但保留季集资料', () {
    final existing = _metadata(
      title: '回魂计',
      type: TmdbMediaType.tv,
      seasons: <TmdbSeasonMetadata>[
        _season(
          1,
          null,
          episodes: <TmdbEpisodeMetadata>[_episode(1, '错误旧集名')],
        ),
      ],
    );
    final fetched = _metadata(
      title: '回魂计',
      type: TmdbMediaType.tv,
      seasons: <TmdbSeasonMetadata>[
        _season(
          1,
          null,
          episodes: <TmdbEpisodeMetadata>[_episode(1, '死而复生')],
        ),
      ],
    );

    final merged = mergePolicy.merge(
      existing: existing,
      fetched: fetched,
      options: const TmdbScrapeOptions.defaults().copyWith(
        scrapeEpisodeNames: false,
      ),
      matchConfidence: 1,
    );

    expect(merged.seasons.single.episodes.single.name, isEmpty);
    expect(merged.seasons.single.episodes.single.aliases, ['死而复生']);
  });

  test('首次刮削关闭逐集名称时不写入 TMDB 集名', () {
    final fetched = _metadata(
      title: '回魂计',
      type: TmdbMediaType.tv,
      seasons: <TmdbSeasonMetadata>[
        _season(
          1,
          null,
          episodes: <TmdbEpisodeMetadata>[_episode(1, '死而复生')],
        ),
      ],
    );

    final merged = mergePolicy.merge(
      existing: null,
      fetched: fetched,
      options: const TmdbScrapeOptions.defaults().copyWith(
        scrapeEpisodeNames: false,
      ),
      matchConfidence: 1,
    );

    expect(merged.seasons.single.episodes.single.name, isEmpty);
  });

  test('逐集标题解析器按证据提供稳定回退', () {
    const resolver = TmdbEpisodeTitleResolver();
    expect(
      resolver.resolve(
        seriesTitle: '三体',
        seasonNumber: 1,
        episodeNumber: 1,
        episodeName: '第一集',
        originalFileName: '01.mkv',
      ),
      '三体 S01E01 第一集',
    );
    expect(
      resolver.resolve(
        seriesTitle: '三体',
        seasonNumber: 1,
        episodeNumber: 2,
        episodeName: null,
        originalFileName: '02.mkv',
      ),
      '三体 S01E02',
    );
    expect(
      resolver.resolve(
        seriesTitle: '三体',
        seasonNumber: null,
        episodeNumber: 2,
        episodeName: null,
        originalFileName: '02.mkv',
      ),
      '三体 E02',
    );
    expect(
      resolver.resolve(
        seriesTitle: '',
        seasonNumber: null,
        episodeNumber: null,
        episodeName: null,
        originalFileName: '原始文件.mkv',
      ),
      '原始文件.mkv',
    );
  });
}

TmdbMetadata _metadata({
  required String title,
  TmdbMediaType type = TmdbMediaType.movie,
  String? overview,
  String? posterUrl,
  String? backdropUrl,
  List<String> genres = const <String>[],
  List<TmdbSeasonMetadata> seasons = const <TmdbSeasonMetadata>[],
}) {
  return TmdbMetadata(
    id: 1,
    mediaType: type,
    title: title,
    originalTitle: '$title Original',
    overview: overview,
    releaseDate: '2023-01-01',
    rating: 8.5,
    posterUrl: posterUrl,
    backdropUrl: backdropUrl,
    language: 'zh-CN',
    matchedAt: DateTime(2026),
    matchConfidence: 0,
    genres: genres,
    seasons: seasons,
  );
}

TmdbSeasonMetadata _season(
  int number,
  String? posterUrl, {
  List<TmdbEpisodeMetadata> episodes = const <TmdbEpisodeMetadata>[],
}) {
  return TmdbSeasonMetadata(
    id: number,
    seasonNumber: number,
    name: '第 $number 季',
    episodeCount: 8,
    posterUrl: posterUrl,
    episodes: episodes,
  );
}

TmdbEpisodeMetadata _episode(int number, String name) {
  return TmdbEpisodeMetadata(
    id: number,
    episodeNumber: number,
    name: name,
  );
}

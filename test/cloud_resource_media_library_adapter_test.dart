import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/modules/cloud/cloud_file_entry.dart';
import 'package:kanyingyin/modules/cloud/cloud_media_index_item.dart';
import 'package:kanyingyin/modules/cloud/cloud_source.dart';
import 'package:kanyingyin/modules/cloud/cloud_work_tmdb_record.dart';
import 'package:kanyingyin/modules/local/tmdb_image_override.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resource_collection.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resource_media_library_adapter.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resource_playback_request.dart';
import 'package:kanyingyin/services/cloud/cloud_episode_binding.dart';
import 'package:kanyingyin/services/cloud/cloud_remote_ref.dart';

void main() {
  const quark = CloudSource(
    id: 'quark',
    type: CloudSourceType.quark,
    name: '夸克网盘',
    baseUrl: 'https://pan.quark.cn',
    rootPaths: <String>['/剧'],
  );

  test('未绑定编号的电影和正剧均不继承异类作品资料', () {
    final episode = _episode('e1', '/剧/S01E01.mkv', 1);
    final movie = _episode('ova', '/剧/独立演出.mkv', 1).asMovie();
    for (final (video, rootType) in [
      (episode, TmdbMediaType.movie),
      (movie, TmdbMediaType.tv),
    ]) {
      final root = _workRecord(TmdbMetadata(
        id: 985946,
        mediaType: rootType,
        title: '另一作品',
        language: 'zh-CN',
        matchedAt: DateTime.utc(2026),
        matchConfidence: 1,
        posterUrl: '/other.jpg',
      ));
      expect(video.tmdbId, isNull);
      final synced =
          CloudEpisodeBinding.syncWorks([video], {root.workKey: root});
      expect(synced.single, same(video));
      final group = CloudResourceCollectionGrouper()
          .group(
            items: synced,
            recordsByWorkKey: {root.workKey: root},
            query: '',
          )
          .groups
          .single;
      expect(group.hasConflictingWork, isTrue);
      expect(group.workRecord, isNull);
      expect(group.record, isNull);
      expect(group.isSeries, video == episode);
    }
  });

  test('相同编号的电影与旧剧集冲突时，分类页只沿用文件、季集和字幕', () {
    final video = _episode('e1', '/剧/S01E01.mkv', 1).replaceTmdb(
      tmdbId: 985946,
      tmdbTitle: '独立演出',
      tmdbOriginalTitle: 'Live',
      tmdbOverview: '演出简介',
      tmdbRating: 7.5,
      tmdbPosterUrl: '/live.jpg',
      tmdbBackdropUrl: '/stage.jpg',
      tmdbGenres: ['音乐'],
      posterCachePath: 'live.jpg',
    );
    final root = _workRecord(TmdbMetadata(
      id: 985946,
      mediaType: TmdbMediaType.movie,
      title: '独立演出',
      language: 'zh-CN',
      matchedAt: DateTime.utc(2026),
      matchConfidence: 1,
      posterUrl: '/live.jpg',
    ));
    final collection = CloudResourceCollectionGrouper().group(
      items: [video],
      recordsByWorkKey: {root.workKey: root},
      query: '',
    );
    expect(collection.groups.single.hasConflictingWork, isTrue);
    final series = const CloudResourceMediaLibraryAdapter().convert(
      source: quark,
      collection: collection,
      indexedItems: [video],
    ).single;
    expect(series.mediaType, TmdbMediaType.tv);
    expect(series.title, isNot(contains('独立演出')));
    expect(series.tmdbTitle, isNull);
    expect(series.tmdbRating, isNull);
    expect(series.tmdbOverview, isNull);
    expect(series.genres, isEmpty);
    expect(series.tmdbPosterUrl, isNull);
    expect(series.posterCachePath, isNull);
    final episode = series.episodes.single;
    expect(episode.tmdbTitle, isNull);
    expect(episode.tmdbOriginalTitle, isNull);
    expect(episode.tmdbOverview, isNull);
    expect(episode.tmdbRating, isNull);
    expect(episode.tmdbBackdropUrl, isNull);
    expect(episode.tmdbPosterUrl, isNull);
    expect(episode.posterCachePath, isNull);
    expect(episode.remoteId, video.remoteId);
    expect(episode.remotePath, video.remotePath);
    expect(episode.seasonNumber, 1);
    expect(episode.episodeNumber, 1);
    expect(episode.subtitleRemoteRefs, video.subtitleRefs);
    expect(episode.subtitleRemotePaths, video.subtitlePaths);
  });

  test('分类和播放只选本季海报缓存，旧多季组也保留无季资料的人工季图', () {
    final item = _episode('e1', '/剧/S01E01.mkv', 1);
    final first = _entry(item, item.name);
    const second = CloudFileEntry(
      id: 'e1',
      remotePath: '/剧/S02E01.mkv',
      name: 'S02E01.mkv',
      size: 1024,
      modifiedAt: null,
      isDirectory: false,
      seasonNumber: 2,
      episodeNumber: 1,
    );
    for (final cache in [null, 'season.jpg']) {
      final season = TmdbSeasonMetadata(
        id: 1,
        seasonNumber: 1,
        name: '第 1 季',
        episodeCount: 1,
        posterUrl: '/s1.jpg',
        posterCachePath: cache,
      );
      final root = _workRecord(TmdbMetadata(
        id: 42,
        mediaType: TmdbMediaType.tv,
        title: '剧集',
        language: 'zh-CN',
        matchedAt: DateTime.utc(2026),
        matchConfidence: 1,
        posterUrl: '/root.jpg',
        seasons: [season],
        imageOverride: const TmdbImageOverride(
          seasonPosters: {2: '/picked.jpg'},
          backdrop: '/picked-back.jpg',
        ),
      ));
      final collection = CloudResourceCollectionGrouper().group(
        items: [item],
        recordsByWorkKey: {root.workKey: root},
        query: '',
      );
      final series = const CloudResourceMediaLibraryAdapter().convert(
        source: quark,
        collection: collection,
        indexedItems: [item],
      ).single;
      expect(series.tmdbPosterUrl, '/s1.jpg');
      expect(series.posterCachePath, cache);
      expect(series.episodes.single.tmdbBackdropUrl, '/picked-back.jpg');
      final oldGroup = CloudResourceMediaGroup(
        stableKey: root.workKey,
        seriesName: '剧集',
        isSeries: true,
        videos: [first, second],
        seasons: [
          CloudResourceSeasonGroup(
              seasonNumber: 1, videos: [first], metadata: season),
          CloudResourceSeasonGroup(seasonNumber: 2, videos: [second]),
        ],
        record: null,
        workRecord: root,
      );
      final oldEpisodes = const CloudResourceMediaLibraryAdapter()
          .convert(
            source: quark,
            collection: CloudResourceCollection(groups: [oldGroup]),
            indexedItems: [item],
          )
          .single
          .episodes;
      expect(oldEpisodes.first.tmdbPosterUrl, '/s1.jpg');
      expect(oldEpisodes.first.posterCachePath, cache);
      expect(oldEpisodes.last.tmdbPosterUrl, '/picked.jpg');
      expect(oldEpisodes.last.posterCachePath, isNull);
      expect(oldEpisodes.first.subtitleRemoteRefs, item.subtitleRefs);
      expect(oldEpisodes.last.subtitleRemoteRefs, isEmpty);
      for (final group in [collection.groups.single, oldGroup]) {
        final target = buildCloudResourcePlaybackRequest(
          sourceId: quark.id,
          group: group,
          selected: first,
          subtitleFor: (_) => null,
        ).targets.single;
        expect(target.posterUrl, '/s1.jpg');
        expect(target.posterCachePath, cache);
      }
      final picked = buildCloudResourcePlaybackRequest(
        sourceId: quark.id,
        group: oldGroup,
        selected: second,
        subtitleFor: (_) => null,
      ).targets.single;
      expect(picked.posterUrl, '/picked.jpg');
      expect(picked.posterCachePath, isNull);
    }
  });

  test('同来源不同作品共用旧剧名时不自动转移选轨偏好', () {
    const source = CloudSource(
      id: 'quark',
      type: CloudSourceType.quark,
      name: '夸克网盘',
      baseUrl: 'https://pan.quark.cn',
      rootPaths: <String>['/剧'],
    );
    final metadata = TmdbMetadata(
      id: 42,
      mediaType: TmdbMediaType.tv,
      title: '旧同名剧',
      language: 'zh-CN',
      matchedAt: DateTime.utc(2026, 10, 11),
      matchConfidence: 1,
    );
    final groups = [
      for (final key in ['a', 'b'])
        CloudResourceMediaGroup(
          stableKey: key,
          workKey: key,
          displayName: '来源剧名$key',
          seriesName: '来源剧名$key',
          isSeries: true,
          seasonNumber: 1,
          videos: const [],
          seasons: const [],
          record: null,
          workRecord: CloudWorkTmdbRecord.matched(
            sourceId: source.id,
            workKey: key,
            workRootId: key,
            workRootPath: '/剧/$key',
            remoteName: key,
            metadata: metadata,
            checkedAt: DateTime.utc(2026, 10, 11),
          ),
        ),
    ];
    final result = const CloudResourceMediaLibraryAdapter().convert(
      source: source,
      collection: CloudResourceCollection(groups: groups),
      indexedItems: const [],
    );
    for (final series in result) {
      expect(series.legacySeriesTitles, isNot(contains('旧同名剧')));
      expect(series.legacySeriesTitles, isNot(contains('旧同名剧 S01')));
      expect(series.legacySeriesTitles, contains(series.title));
    }
  });

  test('网盘成品组转换后保留作品和剧集身份', () {
    const source = CloudSource(
      id: 'quark',
      type: CloudSourceType.quark,
      name: '夸克网盘',
      baseUrl: 'https://pan.quark.cn',
      rootPaths: <String>['/剧'],
    );
    final items = <CloudMediaIndexItem>[
      _episode('e1', '/剧/S01E01.mkv', 1),
      _episode('e2', '/剧/S01E02.mkv', 2),
    ];
    final record = CloudWorkTmdbRecord.matched(
      sourceId: source.id,
      workKey: 'quark|work|series',
      workRootId: 'series',
      workRootPath: '/剧',
      remoteName: '原始剧名',
      metadata: TmdbMetadata(
        id: 42,
        mediaType: TmdbMediaType.tv,
        title: '统一剧名',
        language: 'zh-CN',
        matchedAt: DateTime.utc(2026, 8, 28),
        matchConfidence: 1,
        genres: const <String>['动画'],
        posterUrl: '/series.jpg',
        imageOverride: const TmdbImageOverride(
          seasonPosters: <int, String>{1: '/picked-season.jpg'},
        ),
        seasons: const <TmdbSeasonMetadata>[
          TmdbSeasonMetadata(
            id: 4201,
            seasonNumber: 1,
            name: '第 1 季',
            episodeCount: 2,
            posterUrl: '/season-1.jpg',
            posterCachePath: r'C:\cache\season-1.jpg',
          ),
        ],
      ),
      checkedAt: DateTime.utc(2026, 8, 28),
    );
    final group = CloudResourceMediaGroup(
      stableKey: 'quark|tmdb|tv|42|season:1',
      workKey: record.workKey,
      displayName: '统一剧名',
      seriesName: '统一剧名',
      isSeries: true,
      seasonNumber: 1,
      videos: <CloudFileEntry>[
        _entry(items[0], '统一剧名 S01E01 第一集.mkv'),
        _entry(items[1], '统一剧名 S01E02 第二集.mkv'),
      ],
      seasons: const <CloudResourceSeasonGroup>[],
      record: null,
      workRecord: record,
      seasonMetadata: record.metadata!.seasons.single,
      isWorkScoped: true,
    );

    final series = const CloudResourceMediaLibraryAdapter().convert(
      source: source,
      collection: CloudResourceCollection(
        groups: <CloudResourceMediaGroup>[group],
      ),
      indexedItems: items,
    );

    expect(series, hasLength(1));
    expect(series.single.key, group.stableKey);
    expect(series.single.title, group.displayName);
    expect(series.single.mediaType, TmdbMediaType.tv);
    expect(series.single.genres, <String>['动画']);
    expect(series.single.tmdbMetadata, same(record.metadata));
    expect(series.single.tmdbMetadata?.matchConfidence, 1);
    expect(series.single.tmdbPosterUrl, '/picked-season.jpg');
    expect(series.single.posterCachePath, isNull);
    expect(series.single.episodes.map((item) => item.remoteId), <String>[
      'e1',
      'e2',
    ]);
    expect(series.single.episodes.first.subtitleRemoteRefs, isNotEmpty);
    expect(series.single.episodes.first.name, group.videos.first.name);
  });

  test('电影多版本保持网盘成品组的名称与顺序', () {
    const source = CloudSource(
      id: 'openlist',
      type: CloudSourceType.openList,
      name: 'OpenList',
      baseUrl: 'https://example.com',
      rootPaths: <String>['/电影'],
    );
    final first = _movie('version-2', '/电影/版本二.mkv');
    final second = _movie('version-1', '/电影/版本一.mkv');
    final group = CloudResourceMediaGroup(
      stableKey: 'openlist|movie|42',
      seriesName: '测试电影',
      displayName: '测试电影',
      isSeries: false,
      videos: <CloudFileEntry>[
        _entry(first, '测试电影 [4K].mkv'),
        _entry(second, '测试电影 [1080P].mkv'),
      ],
      seasons: const <CloudResourceSeasonGroup>[],
      record: null,
    );

    final result = const CloudResourceMediaLibraryAdapter().convert(
      source: source,
      collection: CloudResourceCollection(
        groups: <CloudResourceMediaGroup>[group],
      ),
      indexedItems: <CloudMediaIndexItem>[first, second],
    );

    expect(result.single.mediaType, TmdbMediaType.movie);
    expect(result.single.episodes.map((item) => item.name), <String>[
      '测试电影 [4K].mkv',
      '测试电影 [1080P].mkv',
    ]);
    expect(result.single.episodes.map((item) => item.remoteId), <String>[
      'version-2',
      'version-1',
    ]);
  });
}

CloudWorkTmdbRecord _workRecord(TmdbMetadata metadata) =>
    CloudWorkTmdbRecord.matched(
      sourceId: 'quark',
      workKey: 'quark|work|series',
      workRootId: 'series',
      workRootPath: '/剧',
      remoteName: '原始剧名',
      metadata: metadata,
      posterCachePath: 'root.jpg',
      checkedAt: DateTime.utc(2026),
    );

CloudMediaIndexItem _episode(String id, String path, int episode) {
  return CloudMediaIndexItem(
    sourceId: 'quark',
    remoteId: id,
    remotePath: path,
    name: path.split('/').last,
    workKey: 'quark|work|series',
    workRootId: 'series',
    workRootPath: '/剧',
    size: 1024,
    modifiedAt: DateTime.utc(2026, 8, 28),
    seriesName: '原始剧名',
    seasonNumber: 1,
    episodeNumber: episode,
    mediaType: CloudMediaType.episode,
    subtitlePaths: <String>['/剧/S01E01.zh.srt'],
    subtitleRefs: <CloudRemoteRef>[
      const CloudRemoteRef(id: 'subtitle', path: '/剧/S01E01.zh.srt'),
    ],
  );
}

CloudMediaIndexItem _movie(String id, String path) {
  return CloudMediaIndexItem(
    sourceId: 'openlist',
    remoteId: id,
    remotePath: path,
    name: path.split('/').last,
    size: 2048,
    modifiedAt: DateTime.utc(2026, 8, 28),
    seriesName: '测试电影',
    mediaType: CloudMediaType.movie,
  );
}

CloudFileEntry _entry(CloudMediaIndexItem item, String displayName) {
  return CloudFileEntry(
    id: item.remoteId,
    remotePath: item.remotePath,
    name: displayName,
    size: item.size,
    modifiedAt: item.modifiedAt,
    isDirectory: false,
    seasonNumber: item.seasonNumber,
    episodeNumber: item.episodeNumber,
    releaseTags: item.releaseTags,
  );
}

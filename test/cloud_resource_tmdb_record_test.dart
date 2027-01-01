import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/modules/cloud/cloud_resource_tmdb_record.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/modules/local/tmdb_image_override.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_subject.dart';

void main() {
  test('资源 TMDB 记录稳定键和 JSON 往返保留公开元数据', () {
    final record = CloudResourceTmdbRecord.matched(
      sourceId: 'quark-source',
      remoteId: 'folder-fid',
      remotePath: r'\影视\\流浪地球',
      displayName: '流浪地球',
      resourceKind: CloudResourceKind.directory,
      metadata: TmdbMetadata(
        id: 42,
        mediaType: TmdbMediaType.movie,
        title: '流浪地球',
        aliases: const <String>['The Wandering Earth'],
        popularity: 42.5,
        voteCount: 1200,
        genres: const <String>['科幻', '冒险'],
        originalTitle: 'The Wandering Earth',
        overview: '公开简介',
        rating: 8.1,
        releaseDate: '2019-02-05',
        posterUrl: '/poster.jpg',
        backdropUrl: '/backdrop.jpg',
        imageOverride: const TmdbImageOverride(
          poster: '/poster-picked.jpg',
          seasonPosters: <int, String>{1: '/season-picked.jpg'},
        ),
        language: 'zh-CN',
        matchedAt: DateTime.utc(2026, 7, 19),
        matchConfidence: 1,
      ),
      posterCachePath: r'C:\cache\poster.jpg',
      checkedAt: DateTime.utc(2026, 7, 19),
    );

    expect(
      record.stableKey,
      'quark-source|folder-fid|/影视/流浪地球',
    );
    expect(record.releaseDate, '2019-02-05');
    expect(record.genres, <String>['科幻', '冒险']);
    expect(record.aliases, <String>['The Wandering Earth']);
    expect(record.popularity, 42.5);
    expect(record.voteCount, 1200);
    expect(record.imageOverride.poster, '/poster-picked.jpg');
    expect(record.imageOverride.seasonPosters[1], '/season-picked.jpg');
    expect(record.toJson()['releaseDate'], '2019-02-05');
    expect(record.toJson()['genres'], <String>['科幻', '冒险']);
    expect(CloudResourceTmdbRecord.fromJson(record.toJson()), record);
    final serialized = record.toJson().toString().toLowerCase();
    for (final secret in <String>[
      'cookie',
      'authorization',
      'playback',
      'stoken',
    ]) {
      expect(serialized, isNot(contains(secret)));
    }
  });

  test('未匹配和失败记录不伪造 TMDB 字段', () {
    final unmatched = CloudResourceTmdbRecord.unmatched(
      sourceId: 'openlist-source',
      remoteId: '/影视/未知',
      remotePath: '/影视/未知',
      displayName: '未知',
      resourceKind: CloudResourceKind.directory,
      checkedAt: DateTime.utc(2026, 7, 19),
    );
    final failed = unmatched.asFailed(DateTime.utc(2026, 7, 20));

    expect(unmatched.status, CloudResourceTmdbStatus.unmatched);
    expect(unmatched.tmdbId, isNull);
    expect(failed.status, CloudResourceTmdbStatus.failed);
    expect(failed.checkedAt, DateTime.utc(2026, 7, 20));
  });

  test('自定义剧名优先显示且清除后恢复 TMDB 标题', () {
    final matched = CloudResourceTmdbRecord.matched(
      sourceId: 'source-a',
      remoteId: 'folder-a',
      remotePath: '/影视/A',
      displayName: '原文件夹',
      resourceKind: CloudResourceKind.directory,
      metadata: TmdbMetadata(
        id: 42,
        mediaType: TmdbMediaType.tv,
        title: 'TMDB 标题',
        releaseDate: '2025-01-01',
        language: 'zh-CN',
        matchedAt: DateTime.utc(2026, 7, 19),
        matchConfidence: 1,
      ),
      checkedAt: DateTime.utc(2026, 7, 19),
    );

    final customized = matched.withCustomTitle('  我的剧名  ');
    expect(customized.customTitle, '我的剧名');
    expect(customized.effectiveTitle, '我的剧名');
    expect(customized.releaseDate, '2025-01-01');
    expect(CloudResourceTmdbRecord.fromJson(customized.toJson()), customized);

    final restored = customized.clearCustomTitle();
    expect(restored.customTitle, isNull);
    expect(restored.effectiveTitle, matched.title);
    expect(restored.releaseDate, '2025-01-01');
  });

  test('旧版 JSON 缺少上映日期时保持兼容', () {
    final record = CloudResourceTmdbRecord.fromJson(<String, Object?>{
      'sourceId': 'source-a',
      'remoteId': 'folder-a',
      'remotePath': '/影视/A',
      'displayName': 'A',
      'resourceKind': 'directory',
      'status': 'matched',
      'checkedAtMillis': DateTime.utc(2026, 7, 19).millisecondsSinceEpoch,
    });

    expect(record.releaseDate, isNull);
    expect(record.genres, isEmpty);
    expect(record.aliases, isEmpty);
    expect(record.popularity, isNull);
    expect(record.voteCount, isNull);
    expect(record.toJson(), isNot(contains('releaseDate')));
  });

  test('电视剧记录 JSON 往返保留季度海报和缓存路径', () {
    final record = CloudResourceTmdbRecord.matched(
      sourceId: 'quark-source',
      remoteId: 'episode-1',
      remotePath: '/影视/Show.S01E01.mkv',
      displayName: 'Show.S01E01.mkv',
      resourceKind: CloudResourceKind.standaloneVideo,
      metadata: TmdbMetadata(
        id: 42,
        mediaType: TmdbMediaType.tv,
        title: '弥留之国的爱丽丝',
        language: 'zh-CN',
        matchedAt: DateTime.utc(2026, 7, 20),
        matchConfidence: 1,
        seasons: const <TmdbSeasonMetadata>[
          TmdbSeasonMetadata(
            id: 100,
            seasonNumber: 1,
            name: '第 1 季',
            episodeCount: 8,
            posterUrl: '/season-1.jpg',
            posterCachePath: r'D:\cache\season-1.jpg',
          ),
        ],
      ),
      checkedAt: DateTime.utc(2026, 7, 20),
      tmdbMatchOrigin: TmdbMatchOrigin.automatic,
      tmdbRuleVersion: 8,
    );

    final restored = CloudResourceTmdbRecord.fromJson(record.toJson());

    expect(restored.seasons.single.seasonNumber, 1);
    expect(restored.seasons.single.posterUrl, '/season-1.jpg');
    expect(restored.seasons.single.posterCachePath, r'D:\cache\season-1.jpg');
    expect(restored, record);

    const groups = [
      TmdbEpisodeGroup(
        id: 'group',
        name: '播出顺序',
        type: 1,
        entries: [
          TmdbEpisodeGroupEntry(
            episodeId: 123,
            seasonNumber: 1,
            episodeNumber: 1,
            groupOrder: 1,
            order: 0,
          ),
        ],
      ),
    ];
    final repaired = restored.withImageOverride(
      restored.imageOverride,
      episodeGroups: groups,
    );
    final refreshed = repaired.withImageOverride(
      const TmdbImageOverride(poster: '/picked.jpg'),
    );
    final saved = CloudResourceTmdbRecord.fromJson(refreshed.toJson());
    expect(saved.episodeGroups, groups);
    expect(saved.seasons, record.seasons);
    expect(saved.tmdbMatchOrigin, TmdbMatchOrigin.automatic);
    expect(saved.tmdbRuleVersion, 8);
    expect(saved.verifiedConfidence, 1);
    expect(saved.checkedAt, record.checkedAt);
  });

  test('未检查资源也能保存自定义剧名', () {
    final record = CloudResourceTmdbRecord.unchecked(
      sourceId: 'source-a',
      remoteId: 'folder-a',
      remotePath: '/影视/A',
      displayName: 'A',
      resourceKind: CloudResourceKind.directory,
      checkedAt: DateTime.utc(2026, 7, 19),
    ).withCustomTitle('自定义 A');

    expect(record.status, CloudResourceTmdbStatus.unchecked);
    expect(record.effectiveTitle, '自定义 A');
  });
}

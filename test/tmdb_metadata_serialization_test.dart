import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/modules/local/tmdb_image_override.dart';

void main() {
  test('旧版 TMDB JSON 缺少新增字段时保持兼容', () {
    final metadata = TmdbMetadata.fromJson(<String, dynamic>{
      'id': 42,
      'mediaType': 'tv',
      'title': '三体',
      'language': 'zh-CN',
      'matchedAtMillis': DateTime.utc(2026, 8, 5).millisecondsSinceEpoch,
      'matchConfidence': 1,
      'seasons': <Map<String, Object?>>[
        <String, Object?>{
          'id': 100,
          'seasonNumber': 1,
          'name': '第 1 季',
          'episodeCount': 30,
        },
      ],
    });

    expect(metadata.aliases, isEmpty);
    expect(metadata.popularity, isNull);
    expect(metadata.voteCount, isNull);
    expect(metadata.seasons.single.episodes, isEmpty);
    expect(metadata.seasons.single.needsRetry, isFalse);
    expect(metadata.episodeGroups, isEmpty);
  });

  test('反序列化保留明确第 0 季，未知和非法季号不会伪造特别篇', () {
    final metadata = TmdbMetadata.fromJson({
      'id': 42,
      'mediaType': 'tv',
      'seasons': [
        {'seasonNumber': '0', 'id': 10, 'needsRetry': true},
        {'id': 11},
        {'seasonNumber': '未知'},
        {'seasonNumber': -1},
        {'seasonNumber': 0.7},
      ],
    });
    expect(metadata.seasons.single.id, 10);
    expect(metadata.seasons.single.seasonNumber, 0);
    expect(metadata.seasons.single.needsRetry, isTrue);
  });

  test('TMDB 元数据 JSON 往返保留别名、热度和逐集资料', () {
    final metadata = TmdbMetadata(
      id: 42,
      mediaType: TmdbMediaType.tv,
      title: '三体',
      aliases: const <String>['The Three-Body Problem'],
      originalLanguage: 'zh',
      popularity: 12.5,
      voteCount: 321,
      language: 'zh-CN',
      matchedAt: DateTime.utc(2026, 8, 5),
      matchConfidence: 0.98,
      seasons: const <TmdbSeasonMetadata>[
        TmdbSeasonMetadata(
          id: 100,
          seasonNumber: 1,
          name: '第 1 季',
          aliases: ['Season 1'],
          episodeCount: 1,
          needsRetry: true,
          episodes: <TmdbEpisodeMetadata>[
            TmdbEpisodeMetadata(
              id: 101,
              episodeNumber: 1,
              name: '第一个故事',
              aliases: ['The First Story'],
              runtime: 45,
              overview: '集简介',
              airDate: '2023-01-15',
              stillUrl: '/episode-1.jpg',
              rating: 8.5,
            ),
          ],
        ),
      ],
    );

    final restored = TmdbMetadata.fromJson(metadata.toJson());

    expect(restored, metadata);
    expect(restored.toJson(), metadata.toJson());
  });

  test('图片覆盖值 JSON 往返并兼容季度和单集', () {
    final metadata = TmdbMetadata(
      id: 42,
      mediaType: TmdbMediaType.tv,
      title: '三体',
      language: 'zh-CN',
      matchedAt: DateTime.utc(2026, 8, 5),
      matchConfidence: 1,
      imageOverride: const TmdbImageOverride(
        poster: '/poster-2.jpg',
        backdrop: '/backdrop-2.jpg',
        seasonPosters: <int, String>{1: '/season-1.jpg'},
        episodeStills: <String, String>{'1:2': '/still-2.jpg'},
      ),
    );

    expect(TmdbMetadata.fromJson(metadata.toJson()), metadata);
  });
}

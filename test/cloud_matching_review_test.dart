import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/modules/cloud/cloud_media_index_item.dart';
import 'package:kanyingyin/modules/cloud/cloud_work_tmdb_record.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/services/cloud/cloud_matching_review.dart';

const _key = 'source|work|show';

CloudMediaIndexItem _file(
  String name, {
  String source = 'source',
  String folder = '/剧集',
  String key = _key,
  int? id = 19612,
  int? season = 2,
  int? episode,
  bool manual = false,
  CloudMediaType type = CloudMediaType.episode,
  String? poster,
  String? cache,
}) =>
    CloudMediaIndexItem(
      sourceId: source,
      remoteId: '$folder/$name',
      remotePath: '$folder/$name',
      name: name,
      displayName: '已刮削的虚拟名称.mkv',
      workKey: key,
      size: 120000000,
      modifiedAt: null,
      seriesName: '剧集',
      seasonNumber: season,
      episodeNumber: episode,
      tmdbId: id,
      manualEpisodeOverride: manual,
      mediaType: type,
      tmdbPosterUrl: poster,
      posterCachePath: cache,
    );

CloudWorkTmdbRecord _record({
  int id = 19612,
  TmdbMediaType type = TmdbMediaType.tv,
  List<TmdbSeasonMetadata> seasons = const [],
}) =>
    CloudWorkTmdbRecord.matched(
      sourceId: 'source',
      workKey: _key,
      workRootId: 'show',
      workRootPath: '/剧集',
      remoteName: '剧集',
      metadata: TmdbMetadata(
        id: id,
        mediaType: type,
        title: '剧集',
        language: 'zh-CN',
        matchedAt: DateTime.utc(2026),
        matchConfidence: 1,
        posterUrl: '/main.jpg',
        seasons: seasons,
      ),
      posterCachePath: 'main.jpg',
      checkedAt: DateTime.utc(2026),
    );

void main() {
  test('电影误绑多集，合并不同 ID、类型、画质和人工保护提示，每个文件只列一次', () {
    final live = _file(
      '[DAY][侍戦隊シンケンジャー　ファイナルライブツアー２０１０][WEBrip][480P][X264 FLAC].mkv',
      id: 16347,
      episode: 480,
      manual: true,
    );
    final first = _file('[DAY][侍戦隊シンケンジャー][第一幕].mkv', id: 985946, episode: 1);
    final second = _file('[DAY][侍戦隊シンケンジャー][第二幕].mkv', id: 985946, episode: 2);
    final records = {_key: _record(id: 985946, type: TmdbMediaType.movie)};
    final issues =
        CloudMatchingReview.inspect([live, first, second, live], records);
    expect(issues.map((i) => i.file), [live, first, second]);
    expect(issues.first.reason, contains('480P'));
    expect(issues.first.reason, contains('16347'));
    expect(issues.first.reason, contains('985946'));
    expect(issues.first.suggestion, contains('人工匹配'));
    expect(issues.last.reason, contains('2 个不同集号'));
    expect(CloudMatchingReview.inspect([first], records).single.reason,
        contains('电影'));
    expect(live.episodeNumber, 480);
    expect(live.tmdbId, 16347);
    expect(live.manualEpisodeOverride, isTrue);
  });

  test('只标记原名与重复位置不符的文件，正常多版本、不同目录和不同来源互不影响', () {
    final files = [
      for (final (raw, mapped) in [
        (2, 2),
        (3, 3),
        (6, 2),
        (7, 3),
        (16, 18),
        (18, 18)
      ])
        _file(
            '[DBD-Raws][魔神英雄传2][${raw.toString().padLeft(2, '0')}][1080P].mkv',
            episode: mapped,
            manual: true),
      _file('[压制组乙][魔神英雄传2][02][720P].mkv', episode: 2),
      _file('作品.S02E09.mkv', folder: '/其他版本', episode: 2, manual: true),
      _file('作品.S02E10.mkv', source: 'other', episode: 2, manual: true),
      _file('作品.S01E10.mkv', season: 1, episode: 2, manual: true),
      _file('作品.S02E01.mkv', id: 333, episode: 2, manual: true, key: 'other'),
    ];
    final issues = CloudMatchingReview.inspect(files, {_key: _record()});
    expect(issues.map((issue) => issue.file), [files[2], files[3], files[4]]);
    expect(issues.first.reason, contains('第 2 季第 2 集重复'));
    expect(issues.first.suggestion, contains('第 2 季第 6 集'));
    expect(issues.last.suggestion, contains('第 16 集'));
    expect(issues.every((i) => i.suggestion.contains('人工匹配')), isTrue);
  });

  test('混合目录只提示无特别篇标记的假第 0 季，明确的第 480 集不受画质影响', () {
    const dir = '/剧集/[DBD-Raws][魔神英雄传][01-45TV全集+OVA]';
    final regular = _file('[DBD-Raws][魔神英雄传][20][1080P].mkv',
        season: 0, folder: dir, type: CloudMediaType.special);
    final issues = CloudMatchingReview.inspect([
      regular,
      _file('作品.S00E02.mkv', season: 0, folder: dir, episode: 2),
      _file('[OVA][02].mkv', season: 0, folder: dir, episode: 2),
      _file('作品.S02E480.[480P].mkv', folder: dir, episode: 480),
    ], {});
    expect(issues.single.file, same(regular));
    expect(issues.single.reason, contains('第 0 季'));
    expect(issues.single.suggestion, contains('第 20 集'));
  });

  test('独立 OVA 引用正剧缓存，缺失文件和无效地址均只给出预览', () {
    final ova = _file('作品 OVA 01.mkv',
        id: 295182,
        episode: 1,
        manual: true,
        cache: 'main.jpg',
        poster: '/ova.jpg');
    final missing = _file('作品.S02E02.mkv',
        episode: 2,
        cache: 'lost.jpg',
        poster: 'https://image.tmdb.org/t/p/w500/main.jpg');
    final broken = _file('作品.S02E03.mkv',
        episode: 3,
        poster: 'https://',
        cache: 'https://example.invalid/wrong.jpg');
    final healthy = _file('作品.S02E04.mkv',
        episode: 4, poster: '/main.jpg', cache: 'main.jpg');
    final issues = CloudMatchingReview.inspect(
        [ova, missing, broken, healthy], {_key: _record()},
        missingPosterPaths: {'lost.jpg'});
    expect(issues.map((issue) => issue.file), [ova, missing, broken]);
    expect(issues.first.reason, contains('295182'));
    expect(issues.first.reason, contains('19612'));
    expect(issues.first.reason, contains('海报缓存'));
    expect(issues[1].reason, contains('缓存文件已不存在'));
    expect(issues.last.reason, contains('海报地址无效'));
    expect(issues.last.reason, contains('缓存路径无效'));
    expect(ova.posterCachePath, 'main.jpg');
  });

  test('旧整剧海报可正常回退，只有地址与缓存指向不同图片才提示', () {
    final record = _record(seasons: const [
      TmdbSeasonMetadata(
        id: 202,
        seasonNumber: 2,
        name: '第二季',
        episodeCount: 3,
        posterUrl: '/season.jpg',
        posterCachePath: 'season.jpg',
      ),
    ]);
    final stale = _file('作品.S02E03.mkv',
        episode: 3, poster: '/season.jpg', cache: 'main.jpg');
    final files = [
      _file('作品.S02E01.mkv',
          episode: 1,
          poster: 'https://image.tmdb.org/t/p/w500/main.jpg',
          cache: 'main.jpg'),
      _file('作品.S02E02.mkv',
          episode: 2, poster: '/season.jpg', cache: 'season.jpg'),
      stale,
    ];
    final issues = CloudMatchingReview.inspect(files, {_key: record});
    expect(issues.single.file, same(stale));
    expect(issues.single.reason, contains('缓存不一致'));
  });

  test('不同来源不借用作品资料，独立电影、多版本和多集文件不按物理目录误报', () {
    final files = [
      _file('电影[01].mkv',
          id: 985946,
          type: CloudMediaType.movie,
          season: null,
          key: 'source|work|bound-movie-985946|one'),
      _file('电影[02].mkv',
          id: 985946,
          type: CloudMediaType.movie,
          season: null,
          key: 'source|work|bound-movie-985946|two'),
      _file('作品.S02E01.mkv', source: 'other', episode: 1),
      _file('作品.S02E01.[720P].mkv', source: 'other', episode: 1),
    ];
    expect(
        CloudMatchingReview.inspect(
            files, {_key: _record(id: 985946, type: TmdbMediaType.movie)}),
        isEmpty);
  });
}

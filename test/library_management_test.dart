import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/features/library/application/library_management.dart';
import 'package:kanyingyin/features/library/application/library_versions.dart';
import 'package:kanyingyin/features/library/application/library_episode_audit.dart';
import 'package:kanyingyin/features/library/application/media_library_user_state.dart';
import 'package:kanyingyin/features/library/application/media_watch_state.dart';
import 'package:kanyingyin/features/settings/application/typed_settings.dart';
import 'package:kanyingyin/modules/local/local_media_index_item.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/services/cloud/cloud_media_library.dart';

void main() {
  test('智能合集取完整索引，组合规则使用覆盖题材、评分、年份和实际观看进度', () {
    const rule = SmartCollection(
      id: 'r',
      name: '周末',
      fromYear: 2021,
      toYear: 2023,
      minRating: 8.5,
      genre: '推理',
      watch: SmartWatch.inProgress,
    );
    final item = work();
    final key = mediaWatchKeyForEpisode(item.episodes.first);
    bool matches(MediaLibrarySeries series, int minutes, {String? genre}) =>
        rule.matches(
          series,
          userState: MediaLibraryUserState(
              genreOverride: genre == null ? null : [genre]),
          watchStates: {
            key: MediaWatchState(
                watched: minutes == 30,
                position: Duration(minutes: minutes),
                duration: const Duration(minutes: 30),
                updatedAt: DateTime(2026))
          },
        );
    expect(matches(item, 5), isTrue);
    expect(matches(item, 5, genre: '喜剧'), isFalse);
    expect(matches(item, 0), isFalse);
    expect(matches(item, 30), isFalse);
    expect(matches(work(year: null), 5), isFalse);
    expect(matches(work(year: '2020'), 5), isFalse);
    expect(matches(work(rating: null), 5), isFalse);
    expect(matches(work(rating: 8.49), 5), isFalse);
    expect(SmartCollection.fromJson(rule.toJson()).toJson(), rule.toJson());
  });

  test('智能合集和首选版本跨实例持久化，修改与删除保留其他规则和版本', () async {
    final settings = TestSettings();
    final first = LibraryManagementStore(settings);
    final second = LibraryManagementStore(settings);
    const a = SmartCollection(id: 'a', name: '新片', fromYear: 2025);
    const b = SmartCollection(id: 'b', name: '高分', minRating: 9);
    await Future.wait([first.save(a), second.save(b), first.prefer('tv', 'a')]);
    expect(second.rules, hasLength(2));
    expect(second.preferred('tv'), 'a');
    await second
        .save(const SmartCollection(id: 'a', name: '近年', fromYear: 2020));
    expect(first.rules.first.fromYear, 2020);
    await expectLater(
        first.save(const SmartCollection(id: 'c', name: '高分', genre: '科幻')),
        throwsFormatException);
    await expectLater(
        first.save(const SmartCollection(
            id: 'd', name: '无效', fromYear: 2022, toYear: 2020)),
        throwsFormatException);
    await first.remove('a');
    expect(second.rules.single.id, 'b');
    expect(second.preferred('tv'), 'a');
    await second.prefer('tv', null);
    expect(first.preferred('tv'), isNull);
  });

  test('版本只按可靠的 TMDB 类型与编号关联，来源失联时保留偏好并可切换', () {
    final local = work(local: true, available: false);
    final cloud = work();
    final other = work(source: 'other', id: 8);
    final index = LibraryVersionIndex([
      local,
      cloud,
      other,
      work(source: '弱', confidence: 0.1),
      work(source: '未知', id: 0),
      work(source: '电影', movie: true),
    ]);
    final options = index.optionsFor(local);
    expect(options.map((e) => e.series), [local, cloud]);
    expect(options.first.available, isFalse);
    expect(options.last.available, isTrue);
    expect(index.optionsFor(other), hasLength(1));
    expect(index.scopeFor(local), index.scopeFor(cloud));
    expect(options.last.technicalSummary, contains('4K'));
    expect(options.last.technicalSummary, contains('HDR'));
    expect(options.last.technicalSummary, contains('265'));
    expect(options.last.technicalSummary, contains('MB'));
    expect(options.last.key, index.optionsFor(cloud).first.key);
  });

  test('按季区分已播缺集、未播、资料不足、重复和异常，特别篇不参与正片推断', () {
    final item = work(
      episodes: [
        episode(1),
        episode(1, id: 'copy'),
        episode(3),
        episode(1, season: 2),
        episode(3, season: 2),
        episode(8, season: 0),
        episode(null),
        episode(-1),
      ],
      seasons: const [
        TmdbSeasonMetadata(
            id: 1,
            name: '第一季',
            seasonNumber: 1,
            episodeCount: 5,
            episodes: [
              TmdbEpisodeMetadata(
                  id: 2, episodeNumber: 2, name: '中', airDate: '2026-01-02'),
              TmdbEpisodeMetadata(
                  id: 4, episodeNumber: 4, name: '后', airDate: '2026-12-25'),
            ]),
      ],
    );
    final audit = LibraryEpisodeAudit.inspect(item, today: DateTime(2026, 6));
    final s1 = audit.seasons.firstWhere((s) => s.number == 1);
    final s2 = audit.seasons.firstWhere((s) => s.number == 2);
    expect(audit.seasons, hasLength(2));
    expect(s1.missing, [2]);
    expect(s1.unaired, [4]);
    expect(s1.uncertain, [5]);
    expect(s1.duplicates, [1]);
    expect(s2.missing, isEmpty);
    expect(s2.uncertain, [2]);
    expect(audit.specialCount, 1);
    expect(audit.invalidCount, 2);
    expect(LibraryEpisodeAudit.inspect(work(movie: true)).isSeries, isFalse);
  });

  test('完整季表只检查已收录的季，旧首选版本仅沿用到对应季度', () async {
    final first = work(episodes: [
      episode(1)
    ], seasons: const [
      TmdbSeasonMetadata(id: 0, name: '特别篇', seasonNumber: 0, episodeCount: 3),
      TmdbSeasonMetadata(id: 1, name: '第一季', seasonNumber: 1, episodeCount: 1),
      TmdbSeasonMetadata(id: 2, name: '第二季', seasonNumber: 2, episodeCount: 12),
    ]);
    final other = work(source: 'other', episodes: [episode(1, season: 2)]);
    final special = work(source: 'special', episodes: [episode(1, season: 0)]);
    final sameSeason = work(local: true);
    final versions = LibraryVersionIndex([first, other, special, sameSeason]);
    expect(versions.optionsFor(first).map((version) => version.series),
        [first, sameSeason]);
    expect(versions.optionsFor(other), hasLength(1));
    expect(versions.optionsFor(special), hasLength(1));
    final audit = LibraryEpisodeAudit.inspect(first);
    expect(audit.seasons.single.number, 1);
    expect(audit.hasProblems, isFalse);
    final store = LibraryManagementStore(TestSettings());
    final oldKey = versions.optionsFor(sameSeason).first.key;
    await store.prefer('tmdb:tv:7', oldKey);
    expect(versions.preferredFor(first, store.preferred), oldKey);
    expect(versions.preferredFor(other, store.preferred), isNull);
    final current = versions.optionsFor(first).first.key;
    await store.prefer(versions.scopeFor(first), current);
    expect(versions.preferredFor(first, store.preferred), current);
  });

  test('候选版本必须有同季同集的实际文件，互补、未知和共享集号不算重叠', () {
    final first = work(episodes: [episode(1), episode(2)]);
    final overlap = work(source: 'overlap', episodes: [episode(2), episode(3)]);
    final extra = work(source: 'extra', episodes: [episode(3)]);
    final pending = work(source: 'pending', episodes: [episode(null)]);
    final borrowed = work(source: 'borrowed', episodes: [
      episode(3),
      episode(1, sharedFrom: '原版'),
    ]);
    final index =
        LibraryVersionIndex([first, extra, pending, borrowed, overlap]);
    expect(index.optionsFor(first).map((v) => v.series), [first, overlap]);
    expect(index.optionsFor(pending).map((v) => v.series), [pending]);
    expect(index.optionsFor(borrowed).map((v) => v.series),
        isNot(contains(first)));
  });

  test('本地目录版本逐份核对身份和真实重复集号，待确认或独立补集不冒充新版本', () {
    final base = work(local: true).episodes.single.localItem!;
    MediaLibraryEpisode file(String folder, int number,
        {bool pending = false, bool unmatched = false}) {
      final item = base.copyWith(
        path: 'D:/test/$folder/$number.mkv',
        parentPath: 'D:/test/$folder',
        episodeNumber: number,
        episodeMatchPending: pending,
        clearTmdb: unmatched,
      );
      return MediaLibraryEpisode.local(
          stableId: item.id, name: item.name, localItem: item);
    }

    final first = file('A', 1);
    final other = file('B', 1);
    final verified = work(local: true, episodes: [first, other]);
    expect(LibraryVersionIndex.versionsOf(verified), hasLength(2));
    for (final episodes in [
      [first, file('B', 1, pending: true)],
      [first, file('B', 1, unmatched: true)],
      [first, file('B', 2)],
      [first, other, file('补集', 2)],
    ]) {
      final series = work(local: true, episodes: episodes);
      expect(LibraryVersionIndex.versionsOf(series).single.episodes, episodes);
    }
  });

  test('同集不同版本不会误报重复，共享补集不冒充当前版本的文件', () {
    final a = episode(1);
    final b = episode(1, id: 'b');
    final c = episode(2, sharedFrom: 'B');
    final item = work(episodes: [
      a,
      b,
      c
    ], versions: [
      MediaLibraryVersionGroup(key: 'a', label: 'A', episodes: [a, c]),
      MediaLibraryVersionGroup(key: 'b', label: 'B', episodes: [b, episode(2)]),
    ]);
    final result = LibraryEpisodeAudit.inspect(item);
    expect(result.seasons, hasLength(1));
    expect(result.seasons.every((s) => s.duplicates.isEmpty), isTrue);
    expect(result.seasons.first.shared, [2]);
  });
}

class TestSettings implements TypedSettings {
  final data = <String, Object?>{};
  @override
  Object? readRaw(String key, {Object? defaultValue}) =>
      data[key] ?? defaultValue;
  @override
  Future<void> write<T>(String key, T value) async {
    await Future<void>.delayed(Duration.zero);
    data[key] = value;
  }

  @override
  Never noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

MediaLibraryEpisode episode(int? n,
    {int? season = 1,
    String? id,
    String source = 'cloud',
    bool available = true,
    String? sharedFrom}) {
  final key = id ?? '$season-$n';
  return MediaLibraryEpisode.cloud(
      stableId: key,
      name: '剧集 $key',
      sourceId: source,
      sourceName: '网盘',
      isAvailable: available,
      remoteId: key,
      remotePath: '/$key.2160p.H265.HDR.mkv',
      size: 10485760,
      seasonNumber: season,
      episodeNumber: n,
      sharedFromVersionLabel: sharedFrom);
}

MediaLibrarySeries work(
    {String source = 'cloud',
    int id = 7,
    bool movie = false,
    double confidence = 1,
    String? year = '2021',
    double? rating = 8.5,
    bool local = false,
    bool available = true,
    List<MediaLibraryEpisode>? episodes,
    List<TmdbSeasonMetadata> seasons = const [],
    List<MediaLibraryVersionGroup> versions = const []}) {
  if (local) source = 'local';
  final type = movie ? TmdbMediaType.movie : TmdbMediaType.tv;
  final metadata = TmdbMetadata(
      id: id,
      mediaType: type,
      title: '片名',
      language: 'zh-CN',
      matchedAt: DateTime(2026),
      matchConfidence: confidence,
      seasons: seasons,
      genres: const ['推理'],
      releaseDate: year,
      rating: rating);
  final item = local
      ? LocalMediaIndexItem(
          path: 'D:/test/show.mkv',
          name: '本地剧集.mkv',
          parentPath: 'D:/test',
          sourcePath: 'D:/test',
          size: 512,
          modified: DateTime(2026),
          indexedAt: DateTime(2026),
          seriesName: '片名',
          seasonNumber: 1,
          episodeNumber: 1,
          tmdb: metadata,
        )
      : null;
  return MediaLibrarySeries(
    key: '$source|$id',
    seriesKey: '$id',
    title: '片名',
    sourceKind: local ? MediaSourceKind.local : MediaSourceKind.cloud,
    sourceId: source,
    sourceName: local ? '本地' : '网盘',
    isAvailable: available,
    mediaType: type,
    tmdbMetadata: metadata,
    tmdbReleaseDate: year,
    tmdbRating: rating,
    genres: metadata.genres,
    versions: versions,
    episodes: episodes ??
        [
          if (item != null)
            MediaLibraryEpisode.local(
                stableId: item.id,
                name: item.name,
                localItem: item,
                isAvailable: available)
          else
            episode(1, source: source, available: available)
        ],
  );
}

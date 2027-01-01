import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/modules/cloud/cloud_file_entry.dart';
import 'package:kanyingyin/modules/cloud/cloud_media_index_item.dart';
import 'package:kanyingyin/modules/cloud/cloud_media_tree.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resource_collection.dart';
import 'package:kanyingyin/services/cloud/cloud_media_tree_resolver.dart';
import 'package:kanyingyin/services/cloud/cloud_numbered_episodes.dart';
import 'package:kanyingyin/services/local_episode_parser.dart';
import 'package:kanyingyin/services/numbered_episode_name.dart';

CloudFileEntry _file(String name, [String root = '/动漫']) => CloudFileEntry(
      id: name,
      remotePath: '$root/$name',
      name: name,
      size: 1024 * 1024 * 600,
      modifiedAt: null,
      isDirectory: false,
    );

List<CloudWorkIdentity> _works(List<String> names, [String root = '/动漫']) =>
    const CloudMediaTreeResolver()
        .resolve(
          sourceId: 'source',
          configuredRoots: [root],
          directoryEntries: {
            root: [for (final name in names) _file(name, root)]
          },
          minSizeBytes: 0,
        )
        .works;

CloudMediaIndexItem _legacy(CloudFileEntry file, {int? episode, String? id}) =>
    CloudMediaIndexItem(
      sourceId: 'source',
      remotePath: file.remotePath,
      remoteId: id ?? file.id,
      name: file.name,
      seriesName: '原目录',
      workKey: episode == null ? 'source|movie|${file.id}' : 'source|work|old',
      size: file.size,
      modifiedAt: file.modifiedAt,
      mediaType:
          episode == null ? CloudMediaType.movie : CloudMediaType.episode,
      seasonNumber: episode == null ? null : 1,
      episodeNumber: episode,
      subtitlePaths: ['${file.remotePath}.ass'],
    );

CloudNumberedEpisodes _plan(Map<int, int> counts) =>
    CloudNumberedEpisodes(TmdbMetadata(
      id: 1,
      title: '示例剧',
      mediaType: TmdbMediaType.tv,
      language: 'zh-CN',
      matchedAt: DateTime.utc(2026),
      matchConfidence: 1,
      seasons: [
        for (final entry in counts.entries)
          TmdbSeasonMetadata(
              id: entry.key,
              seasonNumber: entry.key,
              name: '季度',
              episodeCount: entry.value),
      ],
    ));

void main() {
  test('书名号与短横线之间的空格不影响剧名和集号', () {
    for (final name in [
      '《Naruto》 -633.mkv',
      '《Naruto》- 633.mp4',
      '《Naruto》633.mkv',
      'Naruto -633.mkv'
    ]) {
      final parsed = LocalEpisodeParser().parse(name);
      expect(parsed?.seriesName, 'Naruto', reason: name);
      expect(parsed?.episodeNumber, 633, reason: name);
    }
    expect(
        _works(['《Naruto》 -633.mkv'])
            .single
            .seasons
            .single
            .episodes
            .single
            .episodeNumber,
        413);
  });

  test('720 集按两部正剧归组，首尾和分界集不变成电影版本', () {
    final files = [
      for (var i = 720; i > 0; i--)
        '《Naruto》 -${i.toString().padLeft(3, '0')}.mkv',
    ];
    final works = _works(files);
    expect(works, hasLength(2));
    final original = works.singleWhere((w) => w.displayTitle == '火影忍者');
    final sequel = works.singleWhere((w) => w.displayTitle == '火影忍者疾风传');
    expect(original.seasons.single.episodes, hasLength(220));
    expect(sequel.seasons.single.episodes, hasLength(500));
    final old = [for (final name in files) _legacy(_file(name))];
    final repaired = CloudNumberedEpisodes.repairs(old, works);
    expect(repaired, hasLength(720));
    for (final entry
        in {'001': 1, '220': 220, '221': 1, '633': 413, '720': 500}.entries) {
      final item = repaired['/动漫/《Naruto》 -${entry.key}.mkv']!;
      expect(item.absoluteEpisodeNumber, entry.value);
      expect(item.subtitlePaths, ['${item.remotePath}.ass']);
    }
    expect(CloudNumberedEpisodes.repairs(repaired.values.toList(), works),
        isEmpty);
    final groups = CloudResourceCollectionGrouper()
        .group(
          items: old,
          works: works,
          query: '',
        )
        .groups;
    expect(
        groups.map((g) => g.uniqueEpisodeCount), unorderedEquals([220, 500]));
    expect(groups.every((g) => g.isSeries && g.versions.isEmpty), isTrue);
    expect(groups.expand((g) => g.videos).map((e) => e.remotePath).toSet(),
        hasLength(720));
  });

  test('同目录按剧名分开，支持单数、千集和明确的第几集', () {
    final works = _works([
      '甲剧-1.mkv',
      '甲剧-2.mkv',
      '乙剧1000.mkv',
      '乙剧1001.mkv',
      '丙剧 第12集.mkv',
      '丁剧 第1003话.mp4',
      '戊剧 01.mp4',
      '戊剧 02.mp4',
    ]);
    final grouped = {
      for (final work in works.where((w) => w.usesAbsoluteNumbers))
        work.displayTitle:
            work.seasons.single.episodes.map((e) => e.episodeNumber).toList()
    };
    expect(grouped, {
      '甲剧': [1, 2],
      '乙剧': [1000, 1001],
      '丙剧': [12],
      '丁剧': [1003],
      '戊剧': [1, 2],
    });
  });

  test('缺集不递补，同集的两个真实文件都保留，增补文件不改变作品标识', () {
    final names = ['长篇-01.mp4', '长篇-02.mkv', '长篇-04.mkv', '长篇-04.mp4'];
    final work = _works(names).single;
    expect(
        work.seasons.single.episodes.map((e) => e.episodeNumber), [1, 2, 4, 4]);
    expect(_works([...names, '长篇-03.mkv']).single.workKey, work.workKey);
    final groups = CloudResourceCollectionGrouper().group(
        items: [for (final name in names) _legacy(_file(name))],
        works: [work],
        query: '').groups;
    expect(groups.single.uniqueEpisodeCount, 3);
    expect(groups.single.videos, hasLength(4));
  });

  test('普通电影、年份、编码、剧场版和明确季集格式不进入连号规则', () {
    for (final name in [
      '电影1',
      '电影2',
      '电影 2025',
      '电影 1080p',
      '电影 x264',
      '电影 H265',
      '电影 H.264',
      '火影忍者剧场版-01',
      '剧名 S02E001',
      '剧名S02E002',
      '剧名 EP001',
      'Show.E001',
      '示例第2季 第12集',
      '示例 S02 -01',
    ]) {
      expect(NumberedEpisodeName.parse('$name.mkv'), isNull, reason: name);
    }
    expect(_works(['电影 01.mkv']).single.usesAbsoluteNumbers, isFalse);
    final season =
        _works(['《Naruto》 -001.mkv', '《Naruto》 -002.mkv'], '/动漫/火影忍者/Season 2')
            .single;
    expect(season.usesAbsoluteNumbers, isFalse);
    expect(season.seasons.single.seasonNumber, 2);
    expect(season.seasons.single.episodes.map((e) => e.episodeNumber), [1, 2]);
  });

  test('旧剧集按原路径和集号迁移，文件替换和人工改集不被重算', () {
    final work = _works(['示例剧第9集.mkv', '示例剧第10集.mkv']).single;
    final file = work.seasons.single.episodes.first.entry;
    final old = _legacy(file, episode: 9);
    final result = CloudNumberedEpisodes.repairs([old], [work]);
    expect(result[file.remotePath]?.workKey, work.workKey);
    expect(CloudNumberedEpisodes.repairs([_legacy(file, id: 'new')], [work]),
        isEmpty);
    expect(CloudNumberedEpisodes.repairs([_legacy(file, episode: 4)], [work]),
        isEmpty);
    final plan = _plan({0: 5, 1: 8, 2: 10});
    final mapped = plan.map(result[file.remotePath]!);
    expect((mapped.seasonNumber, mapped.episodeNumber), (2, 1));
    final manual = mapped.withEpisodeMapping(
        seasonNumber: 3, episodeNumber: 2, keepOriginal: false);
    expect(manual.absoluteEpisodeNumber, isNull);
    expect(plan.map(manual), same(manual));
    expect(CloudNumberedEpisodes.repairs([manual], [work]), isEmpty);
  });

  test('只按连续的正季集数换算，特别篇、资料缺口和越界编号不参与推算', () {
    final plan = _plan({4: 62, 0: 11, 2: 52, 1: 52, 3: 54});
    expect(plan.position(1), (1, 1));
    expect(plan.position(52), (1, 52));
    expect(plan.position(53), (2, 1));
    expect(plan.position(220), (4, 62));
    expect(plan.position(221), isNull);
    expect(_plan({1: 9, 3: 5}).position(10), isNull);
    expect(_plan({1: 9, 2: 0, 3: 8}).position(10), isNull);
  });
}

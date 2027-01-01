import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/services/tmdb/tmdb_episode_matcher.dart';

TmdbSeasonMetadata _season(int s, int count,
    {String? name, List<String> aliases = const [], bool needsRetry = false}) {
  return TmdbSeasonMetadata(
    id: 100 + s,
    seasonNumber: s,
    name: name ?? '第 $s 季',
    aliases: aliases,
    episodeCount: count,
    needsRetry: needsRetry,
    episodes: List.generate(
        count,
        (i) => TmdbEpisodeMetadata(
              id: s * 1000 + i + 1,
              episodeNumber: i + 1,
              name: '第 ${i + 1} 集',
            )),
  );
}

TmdbMetadata _show(String title, List<TmdbSeasonMetadata> seasons) =>
    TmdbMetadata(
      id: 73,
      mediaType: TmdbMediaType.tv,
      title: title,
      language: 'zh-CN',
      matchedAt: DateTime.utc(2026),
      matchConfidence: 1,
      seasons: seasons,
    );

TmdbEpisodeSource _file(String path,
        {int? number, int? absolute, int? season, bool manual = false}) =>
    TmdbEpisodeSource(
      id: path,
      path: path,
      episodeNumber: number,
      seasonNumber: season,
      absoluteEpisodeNumber: absolute,
      manual: manual,
    );

void main() {
  const matcher = TmdbEpisodeMatcher();

  test('合季目录按各文件明确季集匹配，单季冲突和无集号特别篇仍待确认', () {
    final show = _show('作品', [_season(0, 2), _season(1, 3), _season(2, 3)]);
    final mapped = matcher.match(show, [
      _file('/作品 S01-S02/作品.S01E01.mkv'),
      _file('/作品 S01-S02/作品.S02E01.mkv'),
      _file('/作品 S01-S02/02.mkv'),
      _file('/作品 S01-S02/OVA 01.mkv'),
      _file('/作品 S01-S02/OVA [852 × 480].mkv'),
      _file('/作品 S01-S02/高清/作品.S02E02.mkv'),
      _file('/作品 S02/作品.S01E01.mkv'),
    ]);
    expect(
        mapped.values.map((d) => (d.matched, d.seasonNumber, d.episodeNumber)),
        [
          (true, 1, 1),
          (true, 2, 1),
          (false, null, 2),
          (true, 0, 1),
          (false, 0, null),
          (true, 2, 2),
          (false, 1, 1),
        ]);
  });

  test('混合合集按真实标题分季，集号 20 至 29 不会拼成续季名', () {
    final show = _show('魔神英雄传', [
      _season(0, 5),
      _season(1, 45),
      _season(2, 46, name: '魔神英雄传2'),
      _season(3, 51, name: '超魔神英雄传'),
    ]);
    for (final together in [false, true]) {
      final files = <TmdbEpisodeSource>[];
      final expected = <(bool, int, int)>[];
      for (final (season, title, count) in [
        (1, '魔神英雄传', 45),
        (2, '魔神英雄传2', 46),
      ]) {
        final dir = together
            ? '合辑'
            : '[DBD-Raws][$title][01-${count}TV全集+OVA][1080P][BDRip]';
        for (var i = 1; i <= count; i++) {
          final number = i.toString().padLeft(2, '0');
          files.add(_file(
              '/动漫/$dir/[DBD-Raws][$title][$number][1080P][BDRip][HEVC-10bit][FLAC].mkv',
              season: together ? null : 0));
          expected.add((true, season, i));
        }
      }
      final mapped = matcher.match(show, files);
      expect(
          mapped.values
              .map((d) => (d.matched, d.seasonNumber, d.episodeNumber)),
          expected,
          reason: '同目录=$together');
    }
  });

  test('真实 OVA、显式季号与人工映射优先于混合目录，远层特别篇目录不串入', () {
    final show = _show('作品', [_season(0, 3), _season(1, 24), _season(2, 24)]);
    const dir = '/动画/[作品][01-24TV全集+OVA]';
    final mapped = matcher.match(show, [
      _file('$dir/作品.S02E03.mkv', season: 0),
      _file('$dir/[作品][OVA][02].mkv'),
      _file('$dir/作品.S01E04.mkv', season: 0, number: 3, manual: true),
      _file('/Specials/剧集/作品 第二季/02.mkv'),
      _file('$dir/OVA/01.mkv'),
    ]);
    expect(
        mapped.values.map((d) => (d.matched, d.seasonNumber, d.episodeNumber)),
        [
          (true, 2, 3),
          (true, 0, 2),
          (true, 0, 3),
          (true, 2, 2),
          (true, 0, 1),
        ]);
  });

  test('正季全目录连续编号与显式总集号可换算，缺集时保留歧义', () {
    final show = _show('作品', [_season(0, 2), _season(1, 3), _season(2, 2)]);
    final batch = [for (var n = 1; n <= 5; n++) _file('/全集/0$n.mkv')];
    final results = matcher.match(show, batch);
    expect(results.values.map((d) => (d.seasonNumber, d.episodeNumber)),
        [(1, 1), (1, 2), (1, 3), (2, 1), (2, 2)]);
    expect(matcher.match(show, batch.take(4)).values.any((d) => d.matched),
        isFalse);
    expect(
        matcher.match(show, [_file('/合集/总第4集.mkv')]).values.single.seasonNumber,
        2);
    final wrong = matcher.match(_show('独立作品', [_season(1, 3)]), batch);
    expect(wrong.values.any((d) => d.matched), isFalse);
    final extrasOnly = matcher.match(_show('特别篇合集', [_season(0, 3)]), batch);
    expect(extrasOnly.values.every((d) => d.catalogConflict), isTrue);
  });

  test('标题与标注季号冲突时保留原名，作品名的一部分不能充当单集标题', () {
    final show = _show('天空的约定', [
      _season(1, 2),
      _season(2, 2).copyWith(episodes: const [
        TmdbEpisodeMetadata(id: 201, episodeNumber: 1, name: '天空的'),
        TmdbEpisodeMetadata(id: 202, episodeNumber: 2, name: '落日'),
      ]),
    ]);
    final results = matcher.match(show, [
      _file('/剧集/天空的约定.S01E01.落日.mkv'),
      _file('/剧集/天空的约定.S01E02.mkv'),
    ]);
    expect(results.values.first.matched, isFalse);
    expect(results.values.last.seasonNumber, 1);
    expect(TmdbEpisodeMatcher.isSpecial('Spring.S01E02.mkv'), isFalse);
  });

  test('分开三个季度，旧索引的默认第一季不覆盖目录证据', () {
    final show = _show('魔神英雄传', [
      _season(1, 45),
      _season(2, 46),
      _season(3, 51, name: '超魔神英雄传'),
    ]);
    for (final (dir, season, count) in [
      ('魔神英雄传', 1, 45),
      ('魔神英雄传2', 2, 46),
      ('超魔神英雄传', 3, 51)
    ]) {
      final results = matcher.match(show, [
        for (var n = 1; n <= count; n++)
          _file('/动画/$dir/[$dir][${n.toString().padLeft(2, '0')}].mkv',
              number: n, season: 1),
      ]);
      expect(results.length, count);
      expect(
          results.values
              .map((d) => (d.matched, d.seasonNumber, d.episodeNumber)),
          [for (var n = 1; n <= count; n++) (true, season, n)]);
    }
  });

  test('无编号的罗马音特别篇及两个篇章用同一份全季资料判断', () {
    final show = _show('石纪元', [
      _season(0, 3).copyWith(episodes: [
        ..._season(0, 2).episodes,
        const TmdbEpisodeMetadata(
            id: 3,
            episodeNumber: 3,
            name: '龙水',
            aliases: ['Ryusui'],
            runtime: 55),
      ]),
      _season(1, 24),
      _season(2, 11),
      _season(3, 22, aliases: ['New World']),
      _season(4, 24, aliases: ['Science Future']),
    ]);
    final results = matcher.match(show, [
      _file(r'D:\石纪元\[Dr. Stone Ryuusui][1080p].mkv'),
      _file(r'D:\石纪元\石纪元 龙水.mkv'),
      for (var i = 1; i <= 22; i++)
        _file('/石纪元/Dr. Stone New World/[$i].mkv', season: 1, number: i),
      for (var i = 13; i <= 24; i++)
        _file('/石纪元/SCIENCE FUTURE/[$i].mkv', season: 1, number: i),
    ]);
    expect(
        results.values.map((d) => (d.matched, d.seasonNumber, d.episodeNumber)),
        [
          (true, 0, 3),
          (true, 0, 3),
          for (var i = 1; i <= 22; i++) (true, 3, i),
          for (var i = 13; i <= 24; i++) (true, 4, i),
        ]);
  });

  test('OVA 编号归入特别篇，Act III 不等于第 3 集', () {
    final ova =
        matcher.match(_show('埃罗芒阿老师', [_season(0, 2), _season(1, 12)]), [
      _file('/埃罗芒阿老师/[OVA][01].mkv', season: 1),
      _file('/埃罗芒阿老师/[OVA][02].mkv', season: 1),
    ]);
    expect(ova.values.map((d) => (d.seasonNumber, d.episodeNumber)),
        [(0, 1), (0, 2)]);
    final specials = _season(0, 56);
    final episodes = [...specials.episodes];
    const chapters = [
      (38, '一', 'I'),
      (41, '二', 'II'),
      (42, '三', 'III'),
      (50, '四', 'IV'),
    ];
    for (final (n, chinese, roman) in chapters) {
      episodes[n - 1] = episodes[n - 1].copyWith(
          name: '最强超进化～第$chinese章～',
          aliases: ['Pokémon: Mega Evolution Special $roman']);
    }
    final show =
        _show('宝可梦', [specials.copyWith(episodes: episodes), _season(1, 52)])
            .copyWith(aliases: ['Pokémon']);
    final results = matcher.match(show, [
      for (final (_, _, roman) in chapters)
        _file(
            '/宝可梦/第0季/[Pocket Monsters XY Special][Mega Evolution ~Act $roman~].mkv'),
      _file('/宝可梦/第0季/[Mega Evolution ~Act 3~].mkv', number: 3),
      _file('/宝可梦/第0季/最强超进化 第三章.mkv', number: 3),
    ]);
    expect(
        results.values.map((d) => d.episodeNumber), [38, 41, 42, 50, 42, 42]);
    expect(results.values.every((d) => d.seasonNumber == 0 && d.matchedByTitle),
        isTrue);
    final unrelated = matcher.match(show, [
      _file('/宝可梦/S00/其他篇章 Act III.mkv', number: 3),
      _file('/宝可梦/S00/其它第三章.mkv', number: 3),
      _file('/宝可梦/S00/S00E03 未知篇章 Act III.mkv'),
    ]);
    expect(unrelated.values.map((d) => d.matched), [false, false, true]);
  });

  test('第零季的站外编号无法核实，保留原始的 17 个编号', () {
    final show = _show('瑞克和莫蒂', [_season(0, 37), _season(1, 11)]);
    final results = matcher.match(show, [
      for (var n = 400; n <= 416; n++) _file('/瑞克和莫蒂/Season 0/S00E$n.mkv'),
    ]);
    expect(
        results.values.every((d) => !d.matched && d.seasonNumber == 0), isTrue);
    expect(results.values.map((d) => d.episodeNumber),
        [for (var n = 400; n <= 416; n++) n]);
  });

  test('跨目录、错号、资料不足和标题冲突均须待确认，人工锚点限原始编号', () {
    final show = _show('作品', [
      _season(0, 37),
      _season(1, 12),
      _season(2, 12),
    ]);
    final decisions = matcher.match(show, [
      _file('/甲/01.mkv', manual: true, season: 2, number: 1),
      _file('/甲/02.mkv'),
      _file('/乙/02.mkv', season: 1),
      _file('/Season 2/S01E02.mkv'),
      _file('/甲/OVA 099.mkv'),
      _file('/甲/S00E400.mkv'),
      _file('/乙/S01E03-E04.mkv'),
    ]);
    expect(decisions['/甲/02.mkv']!.seasonNumber, 2);
    expect(decisions.values.where((d) => d.matched), hasLength(2));
    expect(decisions['/甲/S00E400.mkv']!.seasonNumber, 0);
    expect(decisions['/甲/S00E400.mkv']!.episodeNumber, 400);
    final incomplete =
        _show('作品', [_season(1, 12, needsRetry: true), _season(2, 12)]);
    expect(
        matcher
            .match(incomplete, [_file('/乙/13.mkv', absolute: 13)])
            .values
            .single
            .matched,
        isFalse);
  });

  test('正季连续编号跳过特别篇，其他排序以TMDB单集身份回查', () {
    final show = _show('动画', [_season(0, 4), _season(1, 12), _season(2, 12)]);
    final absolute =
        matcher.match(show, [_file('/动画/13.mkv', absolute: 13)]).values.single;
    expect((absolute.seasonNumber, absolute.episodeNumber), (2, 1));
    final grouped = show.copyWith(episodeGroups: const [
      TmdbEpisodeGroup(id: 'dvd', name: 'DVD', type: 3, entries: [
        TmdbEpisodeGroupEntry(
            episodeId: 2007,
            seasonNumber: 2,
            episodeNumber: 7,
            groupOrder: 1,
            order: 0,
            groupName: '新世界篇'),
      ]),
    ]);
    final mapped =
        matcher.match(grouped, [_file('/动画/新世界篇/01.mkv')]).values.single;
    expect((mapped.seasonNumber, mapped.episodeNumber), (2, 7));
    expect(matcher.match(grouped, [_file('/动画/01.mkv')]).values.single.matched,
        isFalse);
  });
}

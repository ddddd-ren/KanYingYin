import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/modules/media/media_name_analysis.dart';
import 'package:kanyingyin/services/cloud/cloud_media_name_parser.dart';
import 'package:kanyingyin/services/cloud/cloud_media_path_parser.dart';
import 'package:kanyingyin/services/local_episode_parser.dart';
import 'package:kanyingyin/services/media_directory_analyzer.dart';
import 'package:kanyingyin/services/numbered_episode_name.dart';

void main() {
  const analyzer = MediaDirectoryAnalyzer();
  final local = LocalEpisodeParser();
  final cloud = CloudMediaPathParser();

  test('同一个中文目录下的 47 个原始英文文件提取相同身份并保留 BD', () {
    final paths = [
      for (var i = 47; i > 0; i--)
        'D:\\特摄\\假面骑士Black RX\\Kamen Rider Black RX ${i.toString().padLeft(2, '0')} (BD).mkv',
    ];
    final files = analyzer.analyze(paths).values;
    expect(files, hasLength(47));
    expect(files.map((e) => e.identity).toSet(), hasLength(1));
    expect(files.map((e) => e.episodeNumber).toSet(),
        {for (var i = 1; i <= 47; i++) i});
    for (final entry in files) {
      expect(entry.title, 'Kamen Rider Black RX');
      expect(entry.aliases, contains('假面骑士Black RX'));
      expect(entry.releaseTags.source, 'BD');
      expect(entry.isEpisode, isTrue, reason: entry.path);
      expect(entry.seasonNumber, isNull);
      expect(local.fromEntry(entry)?.seriesName, entry.title);
    }
  });

  test('本地、网盘路径和搜索草稿共享中英日分集结构及技术规格', () {
    for (final (name, title, season, number, resolution, source, group) in [
      ('假面骑士空我 01 [1080P].mkv', '假面骑士空我', null, 1, '1080p', null, null),
      ('海贼王 - 1123 [BDRip].mkv', '海贼王', null, 1123, null, 'BDRip', null),
      ('[字幕组]进击的巨人[03][1080P].mkv', '进击的巨人', null, 3, '1080p', null, '字幕组'),
      (
        'Breaking.Bad.S02E05.1080p.mkv',
        'Breaking Bad',
        2,
        5,
        '1080p',
        null,
        null
      ),
      ('庆余年 第二季 第08集.mkv', '庆余年', 2, 8, null, null, null),
      ('鬼灭之刃 EP.12 WEB-DL.mkv', '鬼灭之刃', null, 12, null, 'Web-DL', null),
      (
        '【字幕组】仮面ライダーBLACK RX 第１２話 闘いの時 (BD).mkv',
        '仮面ライダーBLACK RX',
        null,
        12,
        null,
        'BD',
        '字幕组'
      ),
    ]) {
      final path = '/剧集/$name';
      final info = local.parse(path);
      final remote = cloud.parse(path);
      final draft = const CloudMediaNameParser().parse(
        originalName: name,
        isDirectory: false,
      );
      final expected = (title, season, number);
      expect(
          (info?.seriesName, info?.seasonNumber, info?.episodeNumber), expected,
          reason: name);
      expect((
        remote.seriesName,
        remote.seasonNumber,
        remote.episodeNumber
      ), expected, reason: name);
      expect((
        draft.searchTitle,
        draft.seasonNumber,
        draft.episodeNumber
      ), expected, reason: name);
      expect((
        info?.resolution,
        info?.source,
        info?.releaseGroup
      ), (
        resolution,
        source,
        group
      ), reason: name);
      expect(draft.originalName, name);
    }
  });

  test('弱尾号只采信同一原始目录、同作品同年份的不同集号', () {
    const path = '/动漫/龙珠Z003.mkv';
    final lone = analyzer.analyze([path])[path]!;
    expect((lone.title, lone.episodeNumber), ('龙珠Z', 3));
    expect(lone.isCandidate, isTrue);
    expect(lone.isEpisode, isFalse);
    expect(local.parse(path), isNull);
    expect(NumberedEpisodeName.parse(path)?.explicit, isFalse);
    final ambiguous = analyzer.analyze([
      path,
      '/动漫/龙珠Z003 [1080P].mp4',
      '/动漫/龙珠Z (1990) 05.mkv',
      '/动漫/龙珠超005.mkv',
      '/其他/龙珠Z005.mkv',
    ]);
    expect(ambiguous.values.any((e) => e.isEpisode), isFalse);
    final corroborated =
        analyzer.analyze([...ambiguous.keys, '/动漫/龙珠Z010.mkv']);
    expect(corroborated[path]?.isEpisode, isTrue);
    expect(corroborated[path]?.evidence, contains('sibling-episodes'));
    expect(corroborated.values.where((e) => e.isEpisode), hasLength(3));
  });

  test('带规格的三位空格编号可由目录佐证，孤立三位数字片名保持待定', () {
    final entries = analyzer.analyze([
      for (final n in [103, 101]) '/特摄/假面骑士/Kamen Rider Black RX $n (BD).mkv',
      '/特摄/假面骑士/The 100 [1080p].mkv',
    ]).values;
    expect(entries.where((e) => e.isEpisode).map((e) => e.episodeNumber),
        [103, 101]);
    expect(entries.last.isEpisode, isFalse);
    expect(entries.last.isCandidate, isTrue);
  });

  test('裸集号只继承可用的父目录，目录不明确时保持候选', () {
    for (final (name, number) in [('01.mkv', 1), ('第十二话.mkv', 12)]) {
      final path = '/动漫/迷宫饭/第二季/1080p BD H265/$name';
      final item = analyzer.analyze([path])[path]!;
      expect((item.title, item.seasonNumber, item.episodeNumber),
          ('迷宫饭', 2, number));
      expect(item.isEpisode, isTrue);
      expect(item.releaseTags.resolution, '1080p');
      expect(item.releaseTags.codec, 'H265');
      expect(item.releaseTags.source, 'BD');
      expect(cloud.parse(path).seriesName, item.title);
      expect(local.parse('/动漫/$name'), isNull);
    }
    const bare = '/下载/合集/01.mkv';
    final mixed = analyzer.analyze([
      bare,
      '/下载/合集/甲剧.S01E02.mkv',
      '/下载/合集/乙剧.S01E03.mkv',
    ]);
    expect(mixed[bare]?.isCandidate, isTrue);
    expect(mixed[bare]?.isEpisode, isFalse);
    expect(mixed[bare]?.identity, isEmpty);
  });

  test('电影原名保留数字，特别篇和花絮不为正剧提供连号证据', () {
    final titles = ['速度与激情1', '速度与激情2', '速度与激情3', '银翼杀手2049'];
    final movies = analyzer.analyze([
      for (final title in titles) '/电影/$title [1080P].mkv',
    ]);
    expect(movies.values.map((e) => e.title), titles);
    expect(movies.values.every((e) => e.episodeNumber == null), isTrue);
    for (final (relative, kind) in [
      ('剧场版/01.mkv', MediaContentHint.movie),
      ('特别篇/01.mkv', MediaContentHint.special),
      ('花絮/01.mkv', MediaContentHint.extra),
      ('作品 剧场版 第03集.mkv', MediaContentHint.movie),
      ('作品 特别篇 01.mkv', MediaContentHint.special),
      ('作品 幕后花絮 S01E01.mkv', MediaContentHint.extra),
    ]) {
      final path = '/动漫/作品/$relative';
      final entry = analyzer.analyze([path])[path]!;
      expect(entry.contentHint, kind, reason: relative);
      expect(entry.isEpisode, isFalse, reason: relative);
      expect(entry.isCandidate, isFalse, reason: relative);
      expect(entry.isAbsoluteNumber, isFalse, reason: relative);
    }
  });
}

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/modules/local/media_location.dart';
import 'package:kanyingyin/services/local_media_entry_provider.dart';
import 'package:kanyingyin/services/local_subtitle_matcher.dart';
import 'package:path/path.dart' as p;

void main() {
  test('蓝光原盘按作品名和片段名找字幕，优先使用同目录精确同名文件', () async {
    final root = await Directory.systemTemp.createTemp('subtitle_disc_');
    addTearDown(() => root.delete(recursive: true));
    final work = p.join(root.path, '流浪地球.2019.UHD.BluRay');
    final stream = p.join(work, 'bDmV', 'StReAm');
    final video = p.join(stream, '00042.m2ts');
    final named = p.join(work, '中文字幕', '流浪地球.zh-Hans.sup');
    final fragment = p.join(work, 'bDmV', '00042.chs.ass');
    final direct = p.join(stream, '00042.srt');
    for (final path in [
      video,
      named,
      p.join(work, '字幕', '另一部电影.chs.sup'),
      p.join(work, '字幕', '00043.srt'),
      p.join(root.path, '00042.srt'),
    ]) {
      await File(path).create(recursive: true);
    }
    final matcher = LocalSubtitleMatcher();
    expect(await matcher.findForVideo(video), named);
    await File(fragment).create();
    expect(await matcher.findForVideo(video), fragment);
    await File(direct).create();
    expect(await matcher.findAllForVideo(video), [direct, fragment, named]);
  });

  test('上级目录只收同名字幕，普通电影支持语言后缀且不会串到同集其它作品', () async {
    final root = await Directory.systemTemp.createTemp('subtitle_parent_');
    addTearDown(() => root.delete(recursive: true));
    final dir = p.join(root.path, 'Videos');
    final movie = p.join(dir, 'A Movie.mkv');
    final episode = p.join(dir, '节目 S01E01.mkv');
    final subtitle = p.join(root.path, 'Subs', 'A.Movie.zh-CN.srt');
    for (final path in [
      movie,
      episode,
      subtitle,
      p.join(root.path, '别的节目 S01E01.chs.ass'),
    ]) {
      await File(path).create(recursive: true);
    }
    final matcher = LocalSubtitleMatcher();
    expect(await matcher.findForVideo(movie), subtitle);
    expect(await matcher.findForVideo(episode), isNull);
    expect(await matcher.findAllForVideo(episode), isEmpty);
    final other = await File(p.join(dir, '别的节目 S01E01.ass')).create();
    expect(await matcher.findForVideo(episode), isNull);
    expect(await matcher.findAllForVideo(episode), [other.path]);
    final same = await File(p.join(dir, 'A Movie.chs.ass')).create();
    expect(await matcher.findForVideo(movie), same.path);
  });

  test('电影压制版按作品名匹配上级字幕，其他年份的版本不自动加载', () async {
    final root = await Directory.systemTemp.createTemp('subtitle_release_');
    addTearDown(() => root.delete(recursive: true));
    final video = p.join(root.path, '影片', 'Solaris.1972.1080p.BluRay.mkv');
    final sub = p.join(root.path, 'Solaris.chs.srt');
    for (final path in [
      video,
      sub,
      p.join(root.path, 'Solaris.2002.zh.srt'),
    ]) {
      await File(path).create(recursive: true);
    }
    final matcher = LocalSubtitleMatcher();
    expect(await matcher.findAllForVideo(video), [sub]);
    expect(await matcher.findForVideo(video), sub);
  });

  test('扫描会话复用目录候选且不影响实时读取和后续会话', () async {
    final dir = await Directory.systemTemp.createTemp('subtitle_session_');
    addTearDown(() => dir.delete(recursive: true));
    final firstVideo = '${dir.path}${Platform.pathSeparator}First.mkv';
    final secondVideo = '${dir.path}${Platform.pathSeparator}Second.mkv';
    final matcher = LocalSubtitleMatcher();
    final session = LocalSubtitleScanSession();
    expect(
        await matcher.findForVideo(firstVideo, scanSession: session), isNull);
    final subtitle = File('${dir.path}${Platform.pathSeparator}Second.srt');
    await subtitle.writeAsString('subtitle');
    expect(
        await matcher.findForVideo(secondVideo, scanSession: session), isNull);
    expect(await matcher.findForVideo(secondVideo), subtitle.path);
    expect(
      await matcher.findForVideo(secondVideo,
          scanSession: LocalSubtitleScanSession()),
      subtitle.path,
    );
  });

  test('字幕目录枚举接口异步执行', () async {
    final dir =
        await Directory.systemTemp.createTemp('kanyingyin_subtitle_async_');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final video = File('${dir.path}${Platform.pathSeparator}Show S01E01.mkv');
    await video.writeAsBytes([0]);

    final result = LocalSubtitleMatcher().findAllForVideo(video.path);

    expect(result, isA<Future<List<String>>>());
  });

  test('LocalSubtitleMatcher returns empty list when no subtitle exists',
      () async {
    final dir =
        await Directory.systemTemp.createTemp('kanyingyin_subtitle_empty_');
    addTearDown(() async {
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    });

    final video = File('${dir.path}${Platform.pathSeparator}Show S01E01.mkv');
    await video.writeAsBytes([0]);

    expect(await LocalSubtitleMatcher().findAllForVideo(video.path), isEmpty);
    expect(await LocalSubtitleMatcher().findForVideo(video.path), isNull);
  });

  test('LocalSubtitleMatcher findAllForVideo sorts nearby subtitles', () async {
    final dir =
        await Directory.systemTemp.createTemp('kanyingyin_subtitle_all_');
    addTearDown(() async {
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    });

    final video = File('${dir.path}${Platform.pathSeparator}Show S01E03.mkv');
    final sameName =
        File('${dir.path}${Platform.pathSeparator}Show S01E03.ass');
    final sameEpisodeSibling =
        File('${dir.path}${Platform.pathSeparator}Show - 03.tc.srt');
    final subtitleDir = Directory('${dir.path}${Platform.pathSeparator}Subs');
    final subtitleDirMatch =
        File('${subtitleDir.path}${Platform.pathSeparator}Show - 03.zh.srt');
    final unrelated =
        File('${dir.path}${Platform.pathSeparator}Another Show.srt');

    await video.writeAsBytes([0]);
    await subtitleDir.create();
    await sameName.writeAsString('[Script Info]');
    await sameEpisodeSibling
        .writeAsString('1\n00:00:00,000 --> 00:00:01,000\nHi');
    await subtitleDirMatch
        .writeAsString('1\n00:00:00,000 --> 00:00:01,000\nHi');
    await unrelated.writeAsString('1\n00:00:00,000 --> 00:00:01,000\nHi');

    final result = await LocalSubtitleMatcher().findAllForVideo(video.path);

    expect(result.first, sameName.path);
    expect(result[1], subtitleDirMatch.path);
    expect(result[2], sameEpisodeSibling.path);
    expect(result.last, unrelated.path);
  });

  test('LocalSubtitleMatcher keeps auto match limited to relevant subtitles',
      () async {
    final dir =
        await Directory.systemTemp.createTemp('kanyingyin_subtitle_auto_');
    addTearDown(() async {
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    });

    final video = File('${dir.path}${Platform.pathSeparator}Show S01E04.mkv');
    final unrelated =
        File('${dir.path}${Platform.pathSeparator}Another Show.srt');

    await video.writeAsBytes([0]);
    await unrelated.writeAsString('1\n00:00:00,000 --> 00:00:01,000\nHi');

    expect(await LocalSubtitleMatcher().findAllForVideo(video.path),
        [unrelated.path]);
    expect(await LocalSubtitleMatcher().findForVideo(video.path), isNull);
  });

  test('LocalSubtitleMatcher 按显示名称匹配 Android 文档字幕', () {
    final treeUri = 'content://provider/tree/root';
    final video = _documentEntry(
      treeUri: treeUri,
      uri: 'content://provider/document/video',
      name: 'Show S01E03.mkv',
      mimeType: 'video/x-matroska',
    );
    final subtitle = _documentEntry(
      treeUri: treeUri,
      uri: 'content://provider/document/subtitle',
      name: 'Show S01E03.ass',
      mimeType: 'text/x-ssa',
    );
    final unrelated = _documentEntry(
      treeUri: treeUri,
      uri: 'content://provider/document/unrelated',
      name: 'Other S01E01.srt',
      mimeType: 'application/x-subrip',
    );

    final matched = LocalSubtitleMatcher().findForEntry(
      video: video,
      siblings: <LocalMediaEntry>[video, unrelated, subtitle],
    );

    expect(matched?.location, subtitle.location);
  });
}

LocalMediaEntry _documentEntry({
  required String treeUri,
  required String uri,
  required String name,
  required String mimeType,
}) {
  return LocalMediaEntry(
    location: MediaLocation.document(uri: uri, treeUri: treeUri),
    name: name,
    isDirectory: false,
    size: 1024,
    modified: DateTime(2026, 7, 29),
    mimeType: mimeType,
  );
}

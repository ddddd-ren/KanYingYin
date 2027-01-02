import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/modules/local/local_media_index_item.dart';
import 'package:kanyingyin/services/tmdb/tmdb_ai_search_assist.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_subject.dart';
import 'package:kanyingyin/services/tmdb/tmdb_vision_model_client.dart';

void main() {
  const config = TmdbVisionModelConfig(
      enabled: true, baseUrl: 'https://example.com/v1', model: 'test');
  const subject = TmdbScrapeSubject(
      stableKey: 'work',
      titleCandidates: ['旧显示标题'],
      sourceNames: ['原始目录', '原始片名.S01E01.mkv']);

  test('本地取帧时配置失效，不发出旧文件的识别请求', () async {
    final client = _Client();
    final assist = TmdbAiSearchAssist(
        config: () => config, readKey: () async => 'key', client: client);
    final item = LocalMediaIndexItem(
      name: '剧名.S01E01.mkv',
      path: 'D:/Video/剧名.S01E01.mkv',
      parentPath: 'D:/Video',
      sourcePath: 'D:/Video',
      size: 100,
      modified: DateTime.utc(2026),
      indexedAt: DateTime.utc(2026),
      seriesName: '剧名',
      episodeNumber: 1,
      seasonNumber: 1,
    );
    client.result.complete(null);
    final pending =
        assist.identifyLocal('剧名', [item], extractFrames: (_) async {
      assist.clearCache();
      return [];
    });
    await expectLater(pending, throwsA(isA<TmdbVisionException>()));
    expect(client.calls, 0);
    await assist.identifyLocal('剧名', [item], extractFrames: (_) async => []);
    expect(client.calls, 1);
    expect(client.names, [item.name]);
    expect(client.info, contains('季：1，集：1'));
  });

  test('模型区分未编号的特别篇和完全缺失的季号，保留原始文件名', () async {
    final client = _Client();
    final assist = TmdbAiSearchAssist(
        config: () => config, readKey: () async => 'test', client: client);
    client.result.complete(null);
    await assist.identify(const TmdbScrapeSubject(
      stableKey: 'work',
      titleCandidates: ['作品'],
      sourceNames: ['原始片名.mkv'],
      seasonNumbers: {0},
    ));
    expect(client.names, ['原始片名.mkv']);
    expect(client.info, contains('季：0'));
    expect(client.info, contains('集：未知'));
    expect(client.info, contains('特别篇'));
    await assist.identify(const TmdbScrapeSubject(
      stableKey: 'work',
      titleCandidates: ['作品'],
      sourceNames: ['原始片名.mkv'],
    ));
    expect(client.calls, 2);
    expect(client.info, contains('季：未知'));
  });

  test('原始资料识别合并并发请求，清除配置后丢弃旧响应', () async {
    final client = _Client();
    final assist = TmdbAiSearchAssist(
        config: () => config, readKey: () async => 'test', client: client);
    final first = assist.identify(subject);
    final second = assist.identify(subject);
    await client.started.future;
    expect(client.calls, 1);
    expect(client.names, subject.sourceNames);
    assist.clearCache();
    client.result.complete(const TmdbVisionSuggestion(
        title: '正式片名', confidence: .95, mediaType: 'tv'));
    expect(await first, isNull);
    expect(await second, isNull);
    expect(await assist.identify(subject), isNotNull);
    expect(client.calls, 2);
  });

  test('读取密钥期间清除模型配置，停止旧识别请求', () async {
    final client = _Client();
    final key = Completer<String>();
    final assist = TmdbAiSearchAssist(
        config: () => config, readKey: () => key.future, client: client);
    final pending = assist.identify(subject);
    assist.clearCache();
    key.complete('old');
    client.result.complete(null);
    expect(await pending, isNull);
    expect(client.calls, 0);
  });

  test('安全存储读取失败给出可见错误，不发送请求', () async {
    final client = _Client();
    final assist = TmdbAiSearchAssist(
        config: () => config,
        readKey: () async => throw StateError('sensitive'),
        client: client);
    await expectLater(
        assist.identify(subject),
        throwsA(isA<TmdbVisionException>()
            .having((error) => error.message, 'message', contains('密钥读取失败'))));
    expect(client.calls, 0);
  });
}

class _Client extends TmdbVisionModelClient {
  final started = Completer<void>();
  final result = Completer<TmdbVisionSuggestion?>();
  var calls = 0;
  List<String> names = [];
  String? info;

  @override
  Future<TmdbVisionSuggestion?> identify({
    required TmdbVisionModelConfig config,
    required String apiKey,
    required String fileName,
    required List<Uint8List> frames,
    String? directoryName,
    String? seasonEpisodeInfo,
    List<String> sourceNames = const [],
    Map<String, Object?> existingTmdbInfo = const {},
  }) {
    calls++;
    names = sourceNames;
    info = seasonEpisodeInfo;
    if (!started.isCompleted) started.complete();
    return result.future;
  }
}

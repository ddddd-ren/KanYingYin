import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/modules/local/local_media_index_item.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/repositories/local_media_index_repository.dart';
import 'package:kanyingyin/repositories/tmdb_metadata_repository.dart';
import 'package:kanyingyin/services/local_episode_parser.dart';
import 'package:kanyingyin/services/tmdb/local_tmdb_episode_binding.dart';
import 'package:kanyingyin/services/tmdb/local_tmdb_scrape_service.dart';
import 'package:kanyingyin/services/tmdb/tmdb_ai_search_assist.dart';
import 'package:kanyingyin/services/tmdb/tmdb_client.dart';
import 'package:kanyingyin/services/tmdb/tmdb_client_capabilities.dart';
import 'package:kanyingyin/services/tmdb/tmdb_prepared_search.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_options.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_subject.dart';
import 'package:kanyingyin/services/tmdb/tmdb_vision_model_client.dart';

void main() {
  test('本地画面识别只能扩大搜索，未知文件不能凭 AI 片名自动写入', () async {
    final item = _item(
      'unknown S01E01.mkv',
      seasonNumber: 1,
      seriesName: '错名',
    ).copyWith(
      episodeNumber: 1,
    );
    final index = _MemoryIndexRepository(<LocalMediaIndexItem>[item]);
    var assistCalls = 0;
    final service = LocalTmdbScrapeService(
      indexRepository: index,
      metadataRepository: _MemoryMetadataRepository(),
      clientFactory: (_) => _FakeClient(),
      posterDownloader: _successfulDownload,
      visionSearchAssist: (seriesName, items) async {
        assistCalls++;
        expect(seriesName, '错名');
        expect(items, contains(item));
        return const TmdbVisionSuggestion(
          title: '流浪地球',
          confidence: 0.95,
          year: 2019,
          mediaType: 'tv',
        );
      },
    );

    final result = await service.scrapeItem(
      apiKey: 'configured-key',
      itemId: item.id,
      options: const TmdbScrapeOptions.defaults().copyWith(
        mediaTypeMode: TmdbMediaTypeMode.tv,
      ),
    );

    expect(assistCalls, 1);
    expect(result.status, TmdbScrapeStatus.pending);
    expect(result.candidates.single.title, '流浪地球');
    expect(index.getByPath(item.path)?.tmdb, isNull);
  });

  test('本地 47 集带 BD 尾缀只查询一次电视剧，按英文别名匹配全部文件', () async {
    const title = 'Kamen Rider Black RX';
    final parser = LocalEpisodeParser();
    final entries = parser.directoryAnalyzer.analyze([
      for (var number = 1; number <= 47; number++)
        'D:/Video/$title ${number.toString().padLeft(2, '0')} (BD).mkv',
    ]);
    final items = [
      for (final entry in entries.values)
        _item(entry.analysis.originalName,
                seriesName: parser.fromEntry(entry)!.seriesName)
            .copyWith(episodeNumber: parser.fromEntry(entry)!.episodeNumber),
    ];
    expect(items.map((item) => item.seriesName).toSet(), {title});
    final index = _MemoryIndexRepository(items);
    final client = _RiderClient();
    var aiCalls = 0;
    final service = LocalTmdbScrapeService(
      indexRepository: index,
      metadataRepository: _MemoryMetadataRepository(),
      clientFactory: (_) => client,
      visionSearchAssist: (_, __) async {
        aiCalls++;
        return null;
      },
    );
    final result =
        await service.scrapeSeries(apiKey: 'configured-key', seriesName: title);
    expect(client.queries, [(title, TmdbMediaType.tv)]);
    expect(client.detailCalls, 1);
    expect(aiCalls, 0);
    expect(result.status, TmdbScrapeStatus.matched);
    expect(index.items.map((item) => item.effectiveTmdbIdentity).toSet(),
        {'tv:42'});
    expect(index.items.map((item) => (item.seasonNumber, item.episodeNumber)),
        [for (var i = 1; i <= 47; i++) (1, i)]);
  });

  test('本地并发识别复用同一请求，AI 片名经原始文件别名和季度验证后可采用', () async {
    final item = _item('Kamen Rider Black RX 01 (BD).mkv', seriesName: '旧索引')
        .copyWith(episodeNumber: 1);
    final index = _MemoryIndexRepository([item]);
    final client = _RiderClient(onlyChineseQuery: true);
    var calls = 0;
    final started = Completer<void>();
    final pending = Completer<TmdbVisionSuggestion?>();
    final service = LocalTmdbScrapeService(
      indexRepository: index,
      metadataRepository: _MemoryMetadataRepository(),
      clientFactory: (_) => client,
      visionSearchAssist: (_, __) {
        calls++;
        if (!started.isCompleted) started.complete();
        return pending.future;
      },
    );
    final requests = Future.wait([
      for (var i = 0; i < 2; i++)
        service.scrapeItem(apiKey: 'configured-key', itemId: item.id),
    ]);
    await started.future;
    await Future<void>.delayed(Duration.zero);
    pending.complete(const TmdbVisionSuggestion(
        title: '假面骑士 BLACK RX', mediaType: 'tv', confidence: .99));
    final results = await requests;
    expect(calls, 1);
    expect(client.detailCalls, 1);
    expect(results.any((result) => result.status == TmdbScrapeStatus.matched),
        isTrue);
    expect(index.items.single.effectiveTmdbIdentity, 'tv:42');
  });

  test('单集和整剧强制重刮遇到 AI 超时，保留原有匹配状态和版本', () async {
    for (final wholeSeries in [false, true]) {
      final target = _item('a.mkv').copyWith(
        tmdb: TmdbMetadata(
          id: 9,
          mediaType: TmdbMediaType.tv,
          title: '原有作品',
          language: 'zh-CN',
          matchedAt: DateTime(2026),
          matchConfidence: .95,
        ),
        tmdbIdentity: 'tv:9',
        scrapeStatus: TmdbScrapeStatus.matched,
        tmdbMatchOrigin: TmdbMatchOrigin.automatic,
        tmdbRuleVersion: currentTmdbRuleVersion - 1,
      );
      final index = _MemoryIndexRepository([target]);
      final service = LocalTmdbScrapeService(
        indexRepository: index,
        metadataRepository: _MemoryMetadataRepository(),
        clientFactory: (_) => _EmptyClient(),
        visionSearchAssist: (_, __) async => throw TimeoutException('超时'),
      );
      final result = wholeSeries
          ? await service.scrapeSeries(
              apiKey: 'key', seriesName: target.seriesName, force: true)
          : await service.scrapeItem(
              apiKey: 'key', itemId: target.id, force: true);
      expect(result.status, TmdbScrapeStatus.pending);
      expect(index.items.single, same(target));
    }
  });

  test('本地 AI 关闭时自动检索静默跳过，手动识别仍提示配置', () async {
    final target = _item('未知文件.mkv');
    final assist = TmdbAiSearchAssist(
      config: () => TmdbVisionModelConfig.fromMap(null),
      readKey: () async => throw StateError('不应读取密钥'),
      client: TmdbVisionModelClient(),
    );
    final service = LocalTmdbScrapeService(
      indexRepository: _MemoryIndexRepository([target]),
      metadataRepository: _MemoryMetadataRepository(),
      clientFactory: (_) => _EmptyClient(),
      visionSearchAssist: (title, items) => assist.identifyLocal(
        title,
        items,
        extractFrames: (_) async => throw StateError('不应提取画面'),
      ),
    );
    final before = TmdbVisionModelClient.activity.value;
    final result = await service.scrapeItem(apiKey: 'key', itemId: target.id);
    expect(result.status, TmdbScrapeStatus.pending);
    expect(TmdbVisionModelClient.activity.value, before);
    await expectLater(
        service.identifySeries(target.seriesName),
        throwsA(isA<TmdbVisionException>()
            .having((error) => error.message, 'message', contains('配置 AI'))));
  });

  test('画面识别不可用时保留原 TMDB 待确认结果', () async {
    final item = _item('unknown S01E01.mkv', seasonNumber: 1).copyWith(
      episodeNumber: 1,
    );
    final index = _MemoryIndexRepository(<LocalMediaIndexItem>[item]);
    final service = LocalTmdbScrapeService(
      indexRepository: index,
      metadataRepository: _MemoryMetadataRepository(),
      clientFactory: (_) => _EmptyClient(),
      posterDownloader: _successfulDownload,
      visionSearchAssist: (_, __) async => null,
    );

    final outcome = await service.searchItemPrepared(
      apiKey: 'configured-key',
      itemId: item.id,
      request: const TmdbPreparedSearchRequest(
        queryTitle: 'unknown',
        mediaTypeMode: TmdbMediaTypeMode.tv,
        options: TmdbScrapeOptions.defaults(),
      ),
    );

    expect(outcome.ranked.candidates, isEmpty);
    expect(outcome.ranked.shouldAutoMatch, isFalse);
  });

  test('显式 AI 识别后的准备搜索不会重复调用模型', () async {
    final item = _item('unknown S01E01.mkv', seasonNumber: 1).copyWith(
      episodeNumber: 1,
    );
    var assistCalls = 0;
    final service = LocalTmdbScrapeService(
      indexRepository: _MemoryIndexRepository(<LocalMediaIndexItem>[item]),
      metadataRepository: _MemoryMetadataRepository(),
      clientFactory: (_) => _EmptyClient(),
      posterDownloader: _successfulDownload,
      visionSearchAssist: (_, __) async {
        assistCalls++;
        return const TmdbVisionSuggestion(
          title: '不应再次调用',
          confidence: 0.95,
        );
      },
    );

    await service.searchItemPrepared(
      apiKey: 'configured-key',
      itemId: item.id,
      request: const TmdbPreparedSearchRequest(
        queryTitle: '显式识别结果',
        mediaTypeMode: TmdbMediaTypeMode.tv,
        options: TmdbScrapeOptions.defaults(),
        skipVisionAssist: true,
      ),
    );
    expect(assistCalls, 0);
  });

  test('本地单视频准备搜索按 TMDB ID 直接读取电影详情', () async {
    final item = _item('未知视频.mkv');
    final index = _MemoryIndexRepository(<LocalMediaIndexItem>[item]);
    final service = LocalTmdbScrapeService(
      indexRepository: index,
      metadataRepository: _MemoryMetadataRepository(),
      clientFactory: (_) => _FakeClient(),
      posterDownloader: _successfulDownload,
    );

    final outcome = await service.searchItemPrepared(
      apiKey: 'configured-key',
      itemId: item.id,
      request: const TmdbPreparedSearchRequest(
        queryTitle: '',
        queryTmdbId: 977142,
        mediaTypeMode: TmdbMediaTypeMode.movie,
        options: TmdbScrapeOptions.defaults(),
      ),
    );

    expect(outcome.ranked.candidates, hasLength(1));
    expect(outcome.ranked.best?.metadata.id, 977142);
    expect(outcome.ranked.best?.metadata.mediaType, TmdbMediaType.movie);
    expect(index.getByPath(item.path), same(item));
  });

  test('TMDB 刮削成功后触发 AI 分类回调', () async {
    final item = _item('流浪地球.mkv');
    final index = _MemoryIndexRepository(<LocalMediaIndexItem>[item]);
    var calls = 0;
    final service = LocalTmdbScrapeService(
      indexRepository: index,
      metadataRepository: _MemoryMetadataRepository(),
      clientFactory: (_) => _FakeClient(),
      posterDownloader: _successfulDownload,
      visionClassificationApply: (seriesName, items, metadata) async {
        calls++;
        expect(seriesName, '流浪地球');
        expect(items, contains(item));
        expect(metadata.title, '流浪地球');
      },
    );

    final result = await service.scrapeSeries(
      apiKey: 'configured-key',
      seriesName: '流浪地球',
    );

    expect(result.status, TmdbScrapeStatus.matched);
    expect(calls, 1);
  });

  test('本地准备搜索返回候选但不修改索引', () async {
    final original = _item('Season 2/a.mkv', seasonNumber: 2);
    final index = _MemoryIndexRepository(<LocalMediaIndexItem>[original]);
    final service = LocalTmdbScrapeService(
      indexRepository: index,
      metadataRepository: _MemoryMetadataRepository(),
      clientFactory: (_) => _FakeClient(),
      posterDownloader: _successfulDownload,
    );

    final outcome = await service.searchPrepared(
      apiKey: 'configured-key',
      seriesName: '流浪地球',
      request: const TmdbPreparedSearchRequest(
        queryTitle: '流浪地球',
        queryYear: 2019,
        mediaTypeMode: TmdbMediaTypeMode.tv,
        options: TmdbScrapeOptions.defaults(),
      ),
    );

    expect(outcome.ranked.candidates, isNotEmpty);
    expect(index.getByPath(original.path), same(original));
  });

  test('本地准备搜索没有 API Key 时明确提示且不创建客户端', () async {
    var clientCreated = false;
    final service = LocalTmdbScrapeService(
      indexRepository: _MemoryIndexRepository(<LocalMediaIndexItem>[
        _item('a.mkv'),
      ]),
      metadataRepository: _MemoryMetadataRepository(),
      clientFactory: (_) {
        clientCreated = true;
        return _FakeClient();
      },
      posterDownloader: _successfulDownload,
    );

    expect(
      () => service.searchPrepared(
        apiKey: '',
        seriesName: '流浪地球',
        request: const TmdbPreparedSearchRequest(
          queryTitle: '流浪地球',
          mediaTypeMode: TmdbMediaTypeMode.auto,
          options: TmdbScrapeOptions.defaults(),
        ),
      ),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          '请先在设置中填写 TMDB API Key',
        ),
      ),
    );
    expect(clientCreated, isFalse);
  });

  test('没有 API Key 时跳过刮削且不修改索引', () async {
    final index = _MemoryIndexRepository([_item('a.mkv')]);
    var clientCreated = false;
    final service = LocalTmdbScrapeService(
      indexRepository: index,
      metadataRepository: _MemoryMetadataRepository(),
      clientFactory: (_) {
        clientCreated = true;
        return _FakeClient();
      },
      posterDownloader: _successfulDownload,
    );

    final result = await service.scrapeSeries(
      apiKey: '',
      seriesName: '流浪地球',
    );

    expect(result.status, TmdbScrapeStatus.none);
    expect(clientCreated, isFalse);
    expect(index.getAll().single.tmdb, isNull);
  });

  test('匹配成功后更新同系列全部剧集', () async {
    final index = _MemoryIndexRepository([
      _item('a.mkv'),
      _item('b.mkv'),
    ]);
    final service = LocalTmdbScrapeService(
      indexRepository: index,
      metadataRepository: _MemoryMetadataRepository(),
      clientFactory: (_) => _FakeClient(),
      posterDownloader: _successfulDownload,
    );

    final result = await service.scrapeSeries(
      apiKey: 'configured-key',
      seriesName: '流浪地球',
      mediaType: TmdbMediaType.movie,
    );

    expect(result.status, TmdbScrapeStatus.matched);
    expect(index.getAll(), everyElement(isA<LocalMediaIndexItem>()));
    expect(index.getAll().map((item) => item.tmdb?.id), everyElement(1));
    expect(
      index.getAll().map((item) => item.tmdbMatchOrigin),
      everyElement(TmdbMatchOrigin.automatic),
    );
    expect(
      index.getAll().map((item) => item.tmdbRuleVersion),
      everyElement(currentTmdbRuleVersion),
    );
    expect(
      index.getAll().first.tmdb?.seasons.map((item) => item.seasonNumber),
      <int>[1, 2],
    );
  });

  test('自动批量和单集刮削均不补抓缺失集名，主动重新刮削仍可补齐', () async {
    final index = _MemoryIndexRepository([
      _item(
        'Season 1/S01E01.mkv',
        seasonNumber: 1,
        seriesName: '异世界悠闲农家',
      ).copyWith(
        episodeNumber: 1,
        tmdb: TmdbMetadata(
          id: 196285,
          mediaType: TmdbMediaType.tv,
          title: '异世界悠闲农家',
          language: 'zh-CN',
          matchedAt: DateTime(2026),
          matchConfidence: 1,
          seasons: const <TmdbSeasonMetadata>[
            TmdbSeasonMetadata(
              id: 19628501,
              seasonNumber: 1,
              name: '第 1 季',
              episodeCount: 12,
            ),
          ],
        ),
        scrapeStatus: TmdbScrapeStatus.matched,
        tmdbRuleVersion: currentTmdbRuleVersion,
      ),
    ]);
    final client = _EpisodeCapableClient();
    var clientCreations = 0;
    final service = LocalTmdbScrapeService(
      indexRepository: index,
      metadataRepository: _MemoryMetadataRepository(),
      clientFactory: (_) {
        clientCreations++;
        return client;
      },
      posterDownloader: _successfulDownload,
    );

    final result = await service.scrapeSeries(
      apiKey: 'configured-key',
      seriesName: '异世界悠闲农家',
      options: const TmdbScrapeOptions.defaults().copyWith(
        mediaTypeMode: TmdbMediaTypeMode.tv,
      ),
    );

    expect(result.status, TmdbScrapeStatus.matched);
    final previous = index.getAll().single;
    final skipped = await service.scrapeItem(
      apiKey: 'configured-key',
      itemId: previous.id,
    );
    expect(skipped.status, TmdbScrapeStatus.matched);
    expect(index.getAll().single, same(previous));
    expect(clientCreations, 0);
    expect(client.seasonCalls, 0);
    final refreshed = await service.scrapeSeries(
      apiKey: 'configured-key',
      seriesName: '异世界悠闲农家',
      mediaType: TmdbMediaType.tv,
      force: true,
    );
    final saved = index.getAll().single;
    expect(refreshed.status, TmdbScrapeStatus.matched);
    expect(client.seasonCalls, 1);
    expect(saved.tmdb?.seasons.single.episodes.single.name, '万能农具');
    expect(saved.displayTitle, '异世界悠闲农家 S01E01 万能农具');
  });

  test('本地选定作品后加载全部季度，映射特别篇并保留歧义文件原名和手动结果', () async {
    final client = _CatalogClient();
    final candidate = await client.details(196285, TmdbMediaType.tv);
    final ambiguous = _item('02.mkv', seasonNumber: 1).copyWith(
      episodeNumber: 2,
      subtitlePath: 'D:/Video/02.ass',
    );
    final manual = _item('Show.S02E02.mkv').copyWith(
      tmdb: candidate.copyWith(title: '手工剧名'),
      titleLocked: true,
      manualOverride: true,
      seasonNumber: 1,
      episodeNumber: 2,
      tmdbMatchOrigin: TmdbMatchOrigin.manual,
    );
    final index = _MemoryIndexRepository([
      _item('Show.S01E01.mkv'),
      _item('Show.S02E01.mkv'),
      _item('Show.OVA01.mkv'),
      ambiguous,
      manual,
    ]);
    final service = LocalTmdbScrapeService(
      indexRepository: index,
      metadataRepository: _MemoryMetadataRepository(),
      clientFactory: (_) => client,
      posterDownloader: _successfulDownload,
    );
    final result = await service.selectCandidate(
      apiKey: 'key',
      seriesName: '流浪地球',
      candidate: candidate,
    );
    expect(result.status, TmdbScrapeStatus.matched);
    expect(client.requested, unorderedEquals([0, 1, 2]));
    final byName = {for (final item in index.getAll()) item.name: item};
    expect(byName['Show.S01E01.mkv']!.tmdbEpisodeName, '首季开篇');
    expect(byName['Show.S02E01.mkv']!.tmdbEpisodeName, '次季开篇');
    final special = byName['Show.OVA01.mkv']!;
    expect(special.seasonNumber, 0);
    expect(special.episodeDisplayTitle, 'S00E01  幕后故事');
    expect(special.tmdb!.seasons, hasLength(3));
    final pending =
        LocalMediaIndexItem.fromJson(byName[ambiguous.name]!.toJson());
    expect(pending.episodeMatchPending, isTrue);
    expect(pending.seasonNumber, isNull);
    expect(pending.tmdbEpisodeName, isNull);
    expect(pending.displayTitle, ambiguous.name);
    expect(pending.playbackTitleFor('剧名'), '02');
    expect(pending.path, ambiguous.path);
    expect(pending.subtitlePath, ambiguous.subtitlePath);
    expect(pending.needsTmdbEpisodeHydration, isFalse);
    expect(byName[manual.name]!.seasonNumber, 1);
    expect(byName[manual.name]!.tmdb?.title, '手工剧名');
    expect(byName[manual.name]!.tmdbMatchOrigin, TmdbMatchOrigin.manual);
  });

  test('同名作品只更新用户选择的文件，只有剧名时不跨来源或目录套用候选', () async {
    final first = _item('A/Show.S01E01.mkv').copyWith(parentPath: 'D:/Video/A');
    final sibling =
        _item('B/Show.S01E01.mkv').copyWith(parentPath: 'D:/Video/B');
    final otherSource = first.copyWith(
      path: 'E:/Video/A/Show.S01E01.mkv',
      parentPath: 'E:/Video/A',
      sourcePath: 'E:/Video',
    );
    final index = _MemoryIndexRepository([first, sibling, otherSource]);
    final client = _CatalogClient();
    final candidate = await client.details(196285, TmdbMediaType.tv);
    final service = LocalTmdbScrapeService(
      indexRepository: index,
      metadataRepository: _MemoryMetadataRepository(),
      clientFactory: (_) => client,
      posterDownloader: _successfulDownload,
    );
    final ambiguous = await service.selectCandidate(
      apiKey: 'key',
      seriesName: first.seriesName,
      candidate: candidate,
    );
    expect(ambiguous.status, TmdbScrapeStatus.pending);
    expect(index.getAll().map((item) => item.tmdb), everyElement(isNull));
    expect(client.requested, isEmpty);
    final selected = await service.selectCandidate(
      apiKey: 'key',
      seriesName: first.seriesName,
      itemIds: {first.id},
      candidate: candidate,
    );
    expect(selected.status, TmdbScrapeStatus.matched);
    expect(index.getByPath(first.path)?.tmdbEpisodeName, '首季开篇');
    expect(index.getByPath(sibling.path), same(sibling));
    expect(index.getByPath(otherSource.path), same(otherSource));
  });

  test('45 集正片误选 3 集 OVA 时不写入作品身份、缓存或海报', () async {
    final files = [
      for (var i = 1; i <= 45; i++)
        _item('Show.S01E$i.mkv', seasonNumber: 1).copyWith(episodeNumber: i),
    ];
    final index = _MemoryIndexRepository(files);
    final metadata = _MemoryMetadataRepository();
    final client = _ShortCatalogClient();
    final candidate = await client.details(15, TmdbMediaType.tv);
    final service = LocalTmdbScrapeService(
      indexRepository: index,
      metadataRepository: metadata,
      clientFactory: (_) => client,
      posterDownloader: (_, __) => throw StateError('误匹配不能下载海报'),
    );
    final result = await service.selectCandidate(
      apiKey: 'key',
      seriesName: '流浪地球',
      candidate: candidate,
    );
    expect(result.status, TmdbScrapeStatus.pending);
    expect(result.isolatedItemIds, hasLength(45));
    expect(index.getAll().map((item) => item.effectiveTmdbIdentity),
        everyElement(isNull));
    expect(index.getAll().map((item) => item.episodeMatchPending),
        everyElement(isTrue));
    expect(index.getAll().first.displayTitle, files.first.name);
    final single = await service.selectItemCandidate(
      apiKey: 'key',
      itemId: files.first.id,
      candidate: candidate,
    );
    expect(single.status, TmdbScrapeStatus.pending);
    expect(index.getAll().map((item) => item.tmdb), everyElement(isNull));
    expect(metadata.values, isEmpty);
  });

  test('作品根目录的无编号特别篇可用下一级已确认电视剧的唯一集名离线核对', () async {
    final metadata = TmdbMetadata(
      id: 42,
      mediaType: TmdbMediaType.tv,
      title: '石纪元',
      aliases: const ['Dr. Stone'],
      language: 'zh-CN',
      matchedAt: DateTime.utc(2026),
      matchConfidence: 1,
      seasons: const [
        TmdbSeasonMetadata(
          id: 100,
          seasonNumber: 0,
          name: '特别篇',
          episodeCount: 1,
          episodes: [
            TmdbEpisodeMetadata(
                id: 101, episodeNumber: 1, name: '龙水', aliases: ['Ryusui']),
          ],
        ),
      ],
    );
    final target = _item('Dr. Stone/[Dr. Stone Ryuusui].mkv',
            seriesName: 'Dr. Stone Ryuusui')
        .copyWith(
            parentPath: 'D:/Video/Dr. Stone', name: '[Dr. Stone Ryuusui].mkv');
    final anchor =
        _item('Dr. Stone/New World/01.mkv', seriesName: '石纪元').copyWith(
      parentPath: 'D:/Video/Dr. Stone/New World',
      seasonNumber: 3,
      episodeNumber: 1,
      tmdb: metadata,
      scrapeStatus: TmdbScrapeStatus.matched,
    );
    final unmatched =
        target.copyWith(path: 'D:/Video/Dr. Stone/[Dr. Stone Other].mkv');
    final ova = target.copyWith(
        path: 'D:/Video/Dr. Stone/[OVA][01].mkv', name: '[OVA][01].mkv');
    final locked = target.copyWith(
        path: 'D:/Video/Dr. Stone/Dr. Stone Ryusui.mkv', titleLocked: true);
    final index =
        _MemoryIndexRepository([target, anchor, unmatched, locked, ova]);
    final service = LocalTmdbScrapeService(
      indexRepository: index,
      metadataRepository: _MemoryMetadataRepository(),
      clientFactory: (_) => _NeverCalledClient(),
    );
    expect(await service.inheritMatchedSeriesMetadata(), 2);
    expect(index.getByPath(ova.path)?.tmdbEpisodeName, '龙水');
    final matched = index.getByPath(target.path)!;
    expect(matched.seasonNumber, 0);
    expect(matched.episodeNumber, 1);
    expect(matched.tmdbEpisodeName, '龙水');
    expect(matched.path, target.path);
    expect(index.getByPath(unmatched.path), same(unmatched));
    expect(index.getByPath(locked.path), same(locked));
    expect(
        LocalTmdbEpisodeBinding.specialCandidates([
          target,
          anchor.copyWith(episodeLinkDisabled: true),
        ]),
        isEmpty);
    expect(
        LocalTmdbEpisodeBinding.specialCandidates([
          target,
          anchor.copyWith(sourcePath: 'D:/Video/Dr. Stone'),
        ]),
        isEmpty);
    expect(
        LocalTmdbEpisodeBinding.specialCandidates([
          target,
          anchor,
          anchor.copyWith(
            path: 'D:/Video/Dr. Stone/Season 1/02.mkv',
            parentPath: 'D:/Video/Dr. Stone/Season 1',
            tmdb: TmdbMetadata.fromJson({...metadata.toJson(), 'id': 43}),
          ),
        ]),
        isEmpty);
  });

  test('根目录无编号文件优先按已确认电视剧补抓全季，集名不符时保留原名', () async {
    final client = _CatalogClient();
    final metadata = (await client.details(196285, TmdbMediaType.tv))
        .copyWith(matchConfidence: 1, seasons: []);
    final anchor =
        _item('异世界悠闲农家/Season 1/01.mkv', seriesName: metadata.title).copyWith(
      parentPath: 'D:/Video/异世界悠闲农家/Season 1',
      seasonNumber: 1,
      episodeNumber: 1,
      tmdb: metadata,
      scrapeStatus: TmdbScrapeStatus.matched,
    );
    final file = _item('异世界悠闲农家/[幕后故事].mkv', seriesName: '幕后故事')
        .copyWith(parentPath: 'D:/Video/异世界悠闲农家');
    final unknown =
        file.copyWith(path: 'D:/Video/异世界悠闲农家/未知花絮.mkv', seriesName: '未知花絮');
    final index = _MemoryIndexRepository([anchor, file, unknown]);
    final service = LocalTmdbScrapeService(
      indexRepository: index,
      metadataRepository: _MemoryMetadataRepository(),
      clientFactory: (_) => client,
    );
    final result =
        await service.scrapeSeries(apiKey: 'key', seriesName: file.seriesName);
    expect(result.status, TmdbScrapeStatus.matched);
    expect(client.requested, unorderedEquals([0, 1, 2]));
    expect(index.getByPath(file.path)?.tmdbEpisodeName, '幕后故事');
    final pending = await service.scrapeItem(apiKey: 'key', itemId: unknown.id);
    expect(pending.status, TmdbScrapeStatus.pending);
    expect(index.getByPath(unknown.path)?.tmdb, isNull);
    expect(client.searches, 0);
  });

  test('单季请求失败仍显示已核实集名，自动流程保留结果，手选后再补失败季度', () async {
    final client = _CatalogClient()..failSecondSeason = true;
    final candidate = await client.details(196285, TmdbMediaType.tv);
    final index = _MemoryIndexRepository([
      _item('Show.S01E01.mkv'),
      _item('Show.S02E01.mkv'),
    ]);
    final service = LocalTmdbScrapeService(
      indexRepository: index,
      metadataRepository: _MemoryMetadataRepository(),
      clientFactory: (_) => client,
      posterDownloader: _successfulDownload,
    );
    await service.selectCandidate(
      apiKey: 'key',
      seriesName: '流浪地球',
      candidate: candidate,
    );
    expect(index.getAll().first.tmdbEpisodeName, '首季开篇');
    expect(index.getAll().last.displayTitle, 'Show.S02E01.mkv');
    expect(index.getAll().last.needsTmdbEpisodeHydration, isTrue);

    client.failSecondSeason = false;
    final skipped = await service.scrapeSeries(
      apiKey: 'key',
      seriesName: '流浪地球',
    );
    expect(skipped.status, TmdbScrapeStatus.matched);
    expect(client.requested, unorderedEquals([0, 1, 2]));
    expect(index.getAll().last.needsTmdbEpisodeHydration, isTrue);
    final retried = await service.selectCandidate(
      apiKey: 'key',
      seriesName: '流浪地球',
      candidate: candidate,
    );
    expect(retried.status, TmdbScrapeStatus.matched);
    expect(client.requested, unorderedEquals([0, 1, 2, 2]));
    expect(index.getAll().last.tmdbEpisodeName, '次季开篇');
    expect(index.getAll().last.needsTmdbEpisodeHydration, isFalse);
    expect(index.getAll().last.tmdbMatchOrigin, TmdbMatchOrigin.manual);
  });

  test('重新刮削保留已锁定的标题', () async {
    final index = _MemoryIndexRepository([
      _item('a.mkv').copyWith(
        tmdb: TmdbMetadata(
          id: 9,
          mediaType: TmdbMediaType.movie,
          title: '我的标题',
          language: 'zh-CN',
          matchedAt: DateTime(2026),
          matchConfidence: 1,
        ),
        titleLocked: true,
      ),
    ]);
    final service = LocalTmdbScrapeService(
      indexRepository: index,
      metadataRepository: _MemoryMetadataRepository(),
      clientFactory: (_) => _FakeClient(),
      posterDownloader: _successfulDownload,
    );

    await service.scrapeSeries(
      apiKey: 'configured-key',
      seriesName: '流浪地球',
      mediaType: TmdbMediaType.movie,
      force: true,
    );

    expect(index.getAll().single.tmdb?.title, '我的标题');
  });

  test('手动选择候选后更新整个系列', () async {
    final index = _MemoryIndexRepository([_item('a.mkv'), _item('b.mkv')]);
    final service = LocalTmdbScrapeService(
      indexRepository: index,
      metadataRepository: _MemoryMetadataRepository(),
      clientFactory: (_) => _FakeClient(),
      posterDownloader: _successfulDownload,
    );
    final candidate =
        (await _FakeClient().search('流浪地球', TmdbMediaType.movie)).single;

    final selected = await service.selectCandidate(
      apiKey: 'configured-key',
      seriesName: '流浪地球',
      candidate: candidate,
    );

    expect(selected.metadata?.id, 1);
    expect(index.getAll().map((item) => item.tmdb?.id), everyElement(1));
    expect(
      index.getAll().map((item) => item.tmdbIdentity),
      everyElement('movie:1'),
    );
    expect(
      index.getAll().map((item) => item.scrapeStatus),
      everyElement(TmdbScrapeStatus.matched),
    );
    expect(
      index.getAll().map((item) => item.tmdbMatchOrigin),
      everyElement(TmdbMatchOrigin.manual),
    );
  });

  test('旧规则已有自动匹配不重写简介、来源或规则版本', () async {
    final index = _MemoryIndexRepository([
      _item('a.mkv').copyWith(
        tmdb: TmdbMetadata(
          id: 1,
          mediaType: TmdbMediaType.movie,
          title: '流浪地球',
          overview: '旧简介',
          language: 'zh-CN',
          matchedAt: DateTime(2025),
          matchConfidence: 0.8,
        ),
        scrapeStatus: TmdbScrapeStatus.matched,
      ),
    ]);
    final service = LocalTmdbScrapeService(
      indexRepository: index,
      metadataRepository: _MemoryMetadataRepository(),
      clientFactory: (_) => _FakeClient(),
      posterDownloader: _successfulDownload,
    );

    await service.scrapeSeries(
      apiKey: 'configured-key',
      seriesName: '流浪地球',
      mediaType: TmdbMediaType.movie,
    );

    final item = index.getAll().single;
    expect(item.tmdb?.id, 1);
    expect(item.tmdb?.overview, '旧简介');
    expect(item.tmdbMatchOrigin, TmdbMatchOrigin.legacyUnknown);
    expect(item.tmdbRuleVersion, 0);
  });

  test('旧匹配与当前规则结果不同也不能自动降级为待确认', () async {
    final index = _MemoryIndexRepository([
      _item('a.mkv').copyWith(
        tmdb: TmdbMetadata(
          id: 9,
          mediaType: TmdbMediaType.movie,
          title: '用户曾确认的旧结果',
          language: 'zh-CN',
          matchedAt: DateTime(2025),
          matchConfidence: 1,
        ),
        scrapeStatus: TmdbScrapeStatus.matched,
      ),
    ]);
    final service = LocalTmdbScrapeService(
      indexRepository: index,
      metadataRepository: _MemoryMetadataRepository(),
      clientFactory: (_) => _FakeClient(),
      posterDownloader: _successfulDownload,
    );

    final result = await service.scrapeSeries(
      apiKey: 'configured-key',
      seriesName: '流浪地球',
      mediaType: TmdbMediaType.movie,
    );

    final item = index.getAll().single;
    expect(result.status, TmdbScrapeStatus.matched);
    expect(item.tmdb?.id, 9);
    expect(item.tmdb?.title, '用户曾确认的旧结果');
    expect(item.scrapeStatus, TmdbScrapeStatus.matched);
    expect(item.tmdbRuleVersion, 0);
  });

  test('自动混合批次只处理空白文件，原剧名缓存、共享海报和待补结果保持原样', () async {
    final oldMetadata = (await _FakeClient().details(9, TmdbMediaType.movie))
        .copyWith(title: '原作品');
    final existing = _item('a.mkv').copyWith(
      tmdb: oldMetadata,
      scrapeStatus: TmdbScrapeStatus.pending,
      episodeMatchPending: true,
      tmdbMatchOrigin: TmdbMatchOrigin.automatic,
      cover: 'D:/Video/tmdb-poster.jpg',
    );
    final manual = _item('b.mkv').copyWith(manualOverride: true);
    final locked = _item('c.mkv').copyWith(overviewLocked: true);
    final added = _item('d.mkv');
    final index = _MemoryIndexRepository([existing, manual, locked, added]);
    final cache = _MemoryMetadataRepository();
    await cache.save('流浪地球', oldMetadata);
    final classified = <String>[];
    var downloads = 0;
    final service = LocalTmdbScrapeService(
      indexRepository: index,
      metadataRepository: cache,
      clientFactory: (_) => _FakeClient(),
      visionClassificationApply: (_, items, metadata) async {
        classified.addAll(items.map((item) => item.id));
      },
      posterDownloader: (url, path) async {
        downloads++;
        return path;
      },
    );

    final result = await service.scrapeSeries(
      apiKey: 'key',
      seriesName: '流浪地球',
      mediaType: TmdbMediaType.movie,
    );

    expect(result.status, TmdbScrapeStatus.matched);
    for (final item in [existing, manual, locked]) {
      expect(index.getByPath(item.path), same(item));
    }
    expect(index.getByPath(added.path)!.effectiveTmdbIdentity, 'movie:1');
    expect(cache.get('流浪地球'), same(oldMetadata));
    expect(classified, [added.id]);
    expect(downloads, 0);
  });

  test('同作单集继承只补未匹配文件，已匹配且集号待确认的文件保持原样', () async {
    final client = _FakeClient();
    final oldMetadata =
        (await client.details(1, TmdbMediaType.tv)).copyWith(title: '旧标题');
    final target = _item('Show S01E01.mkv', seasonNumber: 1);
    final existing = _item('Show S01E02.mkv', seasonNumber: 1).copyWith(
      episodeNumber: 2,
      tmdb: oldMetadata,
      scrapeStatus: TmdbScrapeStatus.matched,
      episodeMatchPending: true,
    );
    final added = _item('Show S01E03.mkv', seasonNumber: 1);
    final index = _MemoryIndexRepository([target, existing, added]);
    final service = LocalTmdbScrapeService(
      indexRepository: index,
      metadataRepository: _MemoryMetadataRepository(),
      clientFactory: (_) => client,
      posterDownloader: _successfulDownload,
    );

    await service.selectItemCandidate(
      apiKey: 'key',
      itemId: target.id,
      candidate: await client.details(1, TmdbMediaType.tv),
    );

    expect(index.getByPath(existing.path), same(existing));
    expect(index.getByPath(added.path)!.effectiveTmdbIdentity, 'tv:1');
    expect(index.getByPath(target.path)!.effectiveTmdbIdentity, 'tv:1');
  });

  test('强制重新刮削可以纠正未锁定的旧自动身份', () async {
    final old = _item('a.mkv').copyWith(
      tmdb: await _FakeClient().details(9, TmdbMediaType.movie),
      tmdbMatchOrigin: TmdbMatchOrigin.automatic,
      scrapeStatus: TmdbScrapeStatus.matched,
    );
    final index = _MemoryIndexRepository([old]);
    final service = LocalTmdbScrapeService(
      indexRepository: index,
      metadataRepository: _MemoryMetadataRepository(),
      clientFactory: (_) => _FakeClient(),
      posterDownloader: _successfulDownload,
    );
    final result = await service.scrapeSeries(
      apiKey: 'key',
      seriesName: '流浪地球',
      mediaType: TmdbMediaType.movie,
      force: true,
    );
    expect(result.status, TmdbScrapeStatus.matched);
    expect(index.getAll().single.effectiveTmdbIdentity, 'movie:1');
    expect(index.getAll().single.tmdbRuleVersion, currentTmdbRuleVersion);
  });

  test('批量刮削隔离人工匹配项并继续更新未确认剧集', () async {
    final manual = _item('a.mkv').copyWith(
      tmdb: TmdbMetadata(
        id: 9,
        mediaType: TmdbMediaType.movie,
        title: '人工确认作品',
        language: 'zh-CN',
        matchedAt: DateTime(2026),
        matchConfidence: 1,
      ),
      tmdbIdentity: 'movie:9',
      scrapeStatus: TmdbScrapeStatus.matched,
      tmdbMatchOrigin: TmdbMatchOrigin.manual,
      tmdbRuleVersion: currentTmdbRuleVersion,
    );
    final automatic = _item('b.mkv');
    final index = _MemoryIndexRepository([manual, automatic]);
    final service = LocalTmdbScrapeService(
      indexRepository: index,
      metadataRepository: _MemoryMetadataRepository(),
      clientFactory: (_) => _FakeClient(),
      posterDownloader: _successfulDownload,
    );

    final result = await service.scrapeSeries(
      apiKey: 'configured-key',
      seriesName: '流浪地球',
      mediaType: TmdbMediaType.movie,
      force: true,
    );

    final savedManual = index.getByPath(manual.path)!;
    final savedAutomatic = index.getByPath(automatic.path)!;
    expect(result.status, TmdbScrapeStatus.matched);
    expect(result.isolatedItemIds, <String>[manual.id]);
    expect(savedManual.tmdb?.id, 9);
    expect(savedManual.scrapeStatus, TmdbScrapeStatus.matched);
    expect(savedManual.tmdbMatchOrigin, TmdbMatchOrigin.manual);
    expect(savedAutomatic.tmdb?.id, 1);
    expect(savedAutomatic.tmdbMatchOrigin, TmdbMatchOrigin.automatic);
  });

  test('单集自动刮削后继承同季度未匹配集资料且不锁定字段', () async {
    final target = _item('a.mkv').copyWith(
      seasonNumber: 1,
      episodeNumber: 1,
    );
    final sibling = _item('b.mkv').copyWith(
      seasonNumber: 1,
      episodeNumber: 2,
    );
    final otherSeason = _item('c.mkv').copyWith(
      seasonNumber: 2,
      episodeNumber: 1,
    );
    final protected = _item('d.mkv').copyWith(
      seasonNumber: 1,
      episodeNumber: 3,
      titleLocked: true,
    );
    final manualOverride = _item('e.mkv').copyWith(
      seasonNumber: 1,
      episodeNumber: 4,
      manualOverride: true,
    );
    final index = _MemoryIndexRepository(
      [target, sibling, otherSeason, protected, manualOverride],
    );
    final service = LocalTmdbScrapeService(
      indexRepository: index,
      metadataRepository: _MemoryMetadataRepository(),
      clientFactory: (_) => _FakeClient(),
      posterDownloader: _successfulDownload,
    );

    final result = await service.scrapeItem(
      apiKey: 'configured-key',
      itemId: target.id,
      options: const TmdbScrapeOptions.defaults().copyWith(
        mediaTypeMode: TmdbMediaTypeMode.tv,
      ),
    );

    final savedTarget = index.getByPath(target.path)!;
    final savedSibling = index.getByPath(sibling.path)!;
    expect(result.status, TmdbScrapeStatus.matched);
    expect(savedTarget.tmdb?.id, 1);
    expect(savedTarget.tmdbIdentity, 'tv:1');
    expect(savedTarget.manualOverride, isFalse);
    expect(savedTarget.tmdbMatchOrigin, TmdbMatchOrigin.automatic);
    expect(savedSibling.tmdb?.id, 1);
    expect(savedSibling.tmdbIdentity, 'tv:1');
    expect(savedSibling.scrapeStatus, TmdbScrapeStatus.matched);
    expect(savedSibling.tmdbMatchOrigin, TmdbMatchOrigin.automatic);
    expect(savedSibling.titleLocked, isFalse);
    expect(index.getByPath(otherSeason.path)!.tmdb, isNull);
    expect(
        index.getByPath(otherSeason.path)!.scrapeStatus, TmdbScrapeStatus.none);
    expect(index.getByPath(protected.path)!.tmdb, isNull);
    expect(index.getByPath(protected.path)!.titleLocked, isTrue);
    expect(index.getByPath(manualOverride.path)!.tmdb, isNull);
    expect(index.getByPath(manualOverride.path)!.manualOverride, isTrue);
  });

  test('单集继承遇到同季度其他 TMDB 身份时不跨剧传播', () async {
    final target = _item('a.mkv').copyWith(
      seasonNumber: 1,
      episodeNumber: 1,
    );
    final foreign = _item('b.mkv').copyWith(
      seasonNumber: 1,
      episodeNumber: 2,
      tmdb: TmdbMetadata(
        id: 9,
        mediaType: TmdbMediaType.tv,
        title: '另一部剧',
        language: 'zh-CN',
        matchedAt: DateTime(2026),
        matchConfidence: 1,
      ),
      tmdbIdentity: 'tv:9',
      scrapeStatus: TmdbScrapeStatus.matched,
    );
    final pending = _item('c.mkv').copyWith(
      seasonNumber: 1,
      episodeNumber: 3,
    );
    final index = _MemoryIndexRepository([target, foreign, pending]);
    final service = LocalTmdbScrapeService(
      indexRepository: index,
      metadataRepository: _MemoryMetadataRepository(),
      clientFactory: (_) => _FakeClient(),
      posterDownloader: _successfulDownload,
    );

    final result = await service.scrapeItem(
      apiKey: 'configured-key',
      itemId: target.id,
      options: const TmdbScrapeOptions.defaults().copyWith(
        mediaTypeMode: TmdbMediaTypeMode.tv,
      ),
    );

    expect(result.status, TmdbScrapeStatus.matched);
    expect(index.getByPath(foreign.path)!.tmdb?.id, 9);
    expect(index.getByPath(pending.path)!.tmdb, isNull);
    expect(index.getByPath(pending.path)!.scrapeStatus, TmdbScrapeStatus.none);
  });

  test('单集重新刮削选择电影时搜索并只更新当前视频', () async {
    final target = _item('a.mkv').copyWith(
      seasonNumber: 1,
      episodeNumber: 1,
    );
    final sibling = _item('b.mkv').copyWith(
      seasonNumber: 1,
      episodeNumber: 2,
    );
    final index = _MemoryIndexRepository([target, sibling]);
    final service = LocalTmdbScrapeService(
      indexRepository: index,
      metadataRepository: _MemoryMetadataRepository(),
      clientFactory: (_) => _FakeClient(),
      posterDownloader: _successfulDownload,
    );

    final result = await service.scrapeItem(
      apiKey: 'configured-key',
      itemId: target.id,
      options: const TmdbScrapeOptions.defaults().copyWith(
        mediaTypeMode: TmdbMediaTypeMode.movie,
      ),
    );

    expect(result.status, TmdbScrapeStatus.matched);
    expect(result.metadata?.mediaType, TmdbMediaType.movie);
    expect(index.getByPath(target.path)?.tmdbIdentity, 'movie:1');
    expect(index.getByPath(sibling.path), same(sibling));
  });

  test('单集重新识别无结果时清除旧自动 TMDB 身份', () async {
    final target = _item('a.mkv').copyWith(
      seasonNumber: 1,
      episodeNumber: 1,
      tmdb: TmdbMetadata(
        id: 9,
        mediaType: TmdbMediaType.tv,
        title: '错误作品',
        language: 'zh-CN',
        matchedAt: DateTime(2026),
        matchConfidence: 0.9,
      ),
      tmdbIdentity: 'tv:9',
      scrapeStatus: TmdbScrapeStatus.matched,
      tmdbMatchOrigin: TmdbMatchOrigin.automatic,
      tmdbRuleVersion: currentTmdbRuleVersion,
    );
    final index = _MemoryIndexRepository([target]);
    final service = LocalTmdbScrapeService(
      indexRepository: index,
      metadataRepository: _MemoryMetadataRepository(),
      clientFactory: (_) => _EmptyClient(),
      posterDownloader: _successfulDownload,
    );

    final result = await service.scrapeItem(
      apiKey: 'configured-key',
      itemId: target.id,
      force: true,
      options: const TmdbScrapeOptions.defaults().copyWith(
        mediaTypeMode: TmdbMediaTypeMode.tv,
      ),
    );

    final saved = index.getByPath(target.path)!;
    expect(result.status, TmdbScrapeStatus.pending);
    expect(saved.tmdb, isNull);
    expect(saved.tmdbIdentity, isNull);
    expect(saved.scrapeStatus, TmdbScrapeStatus.pending);
    expect(saved.tmdbMatchOrigin, TmdbMatchOrigin.legacyUnknown);
  });

  test('批量重新匹配无结果时清除未锁定集的旧自动身份', () async {
    final target = _item('a.mkv').copyWith(
      tmdb: TmdbMetadata(
        id: 9,
        mediaType: TmdbMediaType.movie,
        title: '错误作品',
        language: 'zh-CN',
        matchedAt: DateTime(2026),
        matchConfidence: 0.9,
      ),
      tmdbIdentity: 'movie:9',
      scrapeStatus: TmdbScrapeStatus.matched,
      tmdbMatchOrigin: TmdbMatchOrigin.automatic,
      tmdbRuleVersion: currentTmdbRuleVersion,
    );
    final index = _MemoryIndexRepository([target]);
    final service = LocalTmdbScrapeService(
      indexRepository: index,
      metadataRepository: _MemoryMetadataRepository(),
      clientFactory: (_) => _EmptyClient(),
      posterDownloader: _successfulDownload,
    );

    final result = await service.scrapeSeries(
      apiKey: 'configured-key',
      seriesName: '流浪地球',
      mediaType: TmdbMediaType.movie,
      force: true,
    );

    final saved = index.getByPath(target.path)!;
    expect(result.status, TmdbScrapeStatus.pending);
    expect(saved.tmdb, isNull);
    expect(saved.tmdbIdentity, isNull);
    expect(saved.scrapeStatus, TmdbScrapeStatus.pending);
  });

  test('单集手动选择候选按规范剧名继承同季度资料', () async {
    final target = _item('a.mkv', seriesName: '错误剧名').copyWith(
      seasonNumber: 1,
      episodeNumber: 1,
    );
    final sibling = _item('b.mkv', seriesName: '错误剧名').copyWith(
      seasonNumber: 1,
      episodeNumber: 2,
    );
    final canonicalSibling = _item('c.mkv', seriesName: '正确剧名').copyWith(
      seasonNumber: 1,
      episodeNumber: 2,
    );
    final index = _MemoryIndexRepository([target, sibling, canonicalSibling]);
    final client = _FakeClient();
    final service = LocalTmdbScrapeService(
      indexRepository: index,
      metadataRepository: _MemoryMetadataRepository(),
      clientFactory: (_) => client,
      posterDownloader: _successfulDownload,
    );
    final candidate = (await client.search('正确剧名', TmdbMediaType.tv)).single;

    final result = await service.selectItemCandidate(
      apiKey: 'configured-key',
      itemId: target.id,
      candidate: candidate,
      seriesNameOverride: '正确剧名',
      options: const TmdbScrapeOptions.defaults().copyWith(
        mediaTypeMode: TmdbMediaTypeMode.tv,
      ),
    );

    final savedTarget = index.getByPath(target.path)!;
    final savedSibling = index.getByPath(sibling.path)!;
    expect(result.status, TmdbScrapeStatus.matched);
    expect(savedTarget.seriesName, '正确剧名');
    expect(savedTarget.tmdbIdentity, 'tv:1');
    expect(savedTarget.tmdbMatchOrigin, TmdbMatchOrigin.manual);
    expect(savedTarget.manualOverride, isFalse);
    expect(savedSibling.seriesName, '错误剧名');
    expect(savedSibling.tmdb, isNull);
    final savedCanonicalSibling = index.getByPath(canonicalSibling.path)!;
    expect(savedCanonicalSibling.seriesName, '正确剧名');
    expect(savedCanonicalSibling.tmdb?.id, 1);
    expect(savedCanonicalSibling.tmdbIdentity, 'tv:1');
    expect(savedCanonicalSibling.scrapeStatus, TmdbScrapeStatus.matched);
    expect(savedCanonicalSibling.tmdbMatchOrigin, TmdbMatchOrigin.manual);
  });

  test('匹配成功后按目录去重下载 TMDB 海报并更新索引封面', () async {
    final index = _MemoryIndexRepository([
      _item('Season 1/a.mkv'),
      _item('Season 1/b.mkv'),
      _item('Season 2/c.mkv'),
    ]);
    final downloads = <String>[];
    final service = LocalTmdbScrapeService(
      indexRepository: index,
      metadataRepository: _MemoryMetadataRepository(),
      clientFactory: (_) => _FakeClient(),
      posterDownloader: (url, path) async {
        downloads.add(path);
        return path;
      },
    );

    final result = await service.scrapeSeries(
      apiKey: 'configured-key',
      seriesName: '流浪地球',
      mediaType: TmdbMediaType.movie,
    );

    expect(result.posterDownloadFailures, 0);
    expect(downloads, hasLength(2));
    expect(downloads, everyElement(endsWith('tmdb-poster.jpg')));
    expect(index.getAll().map((item) => item.cover), everyElement(isNotNull));
  });

  test('电视剧按季度下载对应 TMDB 海报且同目录只下载一次', () async {
    final index = _MemoryIndexRepository([
      _item('Season 1/a.mkv', seasonNumber: 1),
      _item('Season 1/b.mkv', seasonNumber: 1),
      _item('Season 2/c.mkv', seasonNumber: 2),
    ]);
    final downloads = <({String url, String path})>[];
    final service = LocalTmdbScrapeService(
      indexRepository: index,
      metadataRepository: _MemoryMetadataRepository(),
      clientFactory: (_) => _FakeClient(),
      posterDownloader: (url, path) async {
        downloads.add((url: url, path: path));
        return path;
      },
    );

    await service.scrapeSeries(
      apiKey: 'configured-key',
      seriesName: '流浪地球',
      mediaType: TmdbMediaType.tv,
    );

    expect(downloads.map((item) => item.url), <String>[
      'https://image.tmdb.org/t/p/w780/season-1.jpg',
      'https://image.tmdb.org/t/p/w780/season-2.jpg',
    ]);
    expect(
      downloads.map((item) => item.path),
      everyElement(endsWith('tmdb-poster.jpg')),
    );
  });

  test('季度海报缺失或季度未识别时回退作品总海报', () async {
    final index = _MemoryIndexRepository([
      _item('Season 3/a.mkv', seasonNumber: 3),
      _item('Unknown/b.mkv'),
    ]);
    final urls = <String>[];
    final service = LocalTmdbScrapeService(
      indexRepository: index,
      metadataRepository: _MemoryMetadataRepository(),
      clientFactory: (_) => _FakeClient(),
      posterDownloader: (url, path) async {
        urls.add(url);
        return path;
      },
    );

    await service.scrapeSeries(
      apiKey: 'configured-key',
      seriesName: '流浪地球',
      mediaType: TmdbMediaType.tv,
    );

    expect(
      urls,
      everyElement('https://image.tmdb.org/t/p/w780/poster.jpg'),
    );
  });

  test('部分 TMDB 海报下载失败时仍保留已刮削元数据', () async {
    final index = _MemoryIndexRepository([
      _item('Season 1/a.mkv'),
      _item('Season 2/b.mkv'),
    ]);
    var calls = 0;
    final service = LocalTmdbScrapeService(
      indexRepository: index,
      metadataRepository: _MemoryMetadataRepository(),
      clientFactory: (_) => _FakeClient(),
      posterDownloader: (url, path) async => ++calls == 1 ? path : null,
    );

    final result = await service.scrapeSeries(
      apiKey: 'configured-key',
      seriesName: '流浪地球',
      mediaType: TmdbMediaType.movie,
    );

    expect(result.posterDownloadFailures, 1);
    expect(index.getAll().map((item) => item.tmdb?.id), everyElement(1));
  });

  test('无 API Key 时新增剧集继承同系列唯一 TMDB 身份', () async {
    final metadata = TmdbMetadata(
      id: 42,
      mediaType: TmdbMediaType.tv,
      title: '流浪地球',
      language: 'zh-CN',
      matchedAt: DateTime.utc(2026, 8, 28),
      matchConfidence: 1,
    );
    final anchor = _item('Show S01E01.mkv', seasonNumber: 1).copyWith(
      tmdb: metadata,
      tmdbIdentity: 'tv:42',
      scrapeStatus: TmdbScrapeStatus.matched,
      tmdbMatchOrigin: TmdbMatchOrigin.manual,
      tmdbRuleVersion: currentTmdbRuleVersion,
      titleLocked: true,
    );
    final pending = _item('Show S01E02.mkv', seasonNumber: 1);
    final index =
        _MemoryIndexRepository(<LocalMediaIndexItem>[anchor, pending]);
    final service = LocalTmdbScrapeService(
      indexRepository: index,
      metadataRepository: _MemoryMetadataRepository(),
      clientFactory: (_) => _NeverCalledClient(),
    );

    final inherited = await service.inheritMatchedSeriesMetadata();

    final updated = index.getByPath(pending.path)!;
    expect(inherited, 1);
    expect(updated.tmdb, same(metadata));
    expect(updated.effectiveTmdbIdentity, 'tv:42');
    expect(updated.seasonNumber, pending.seasonNumber);
    expect(updated.tmdbMatchOrigin, TmdbMatchOrigin.manual);
    expect(updated.titleLocked, isTrue);
  });

  test('仅匹配当前或撤销后不作为离线继承的依据，也不被其他剧集覆盖', () async {
    final anchor = _item('Show S01E01.mkv', seasonNumber: 1).copyWith(
      tmdb: await _FakeClient().details(42, TmdbMediaType.tv),
      tmdbIdentity: 'tv:42',
      scrapeStatus: TmdbScrapeStatus.matched,
      tmdbMatchOrigin: TmdbMatchOrigin.manual,
      episodeNumber: 1,
    );
    final target =
        _item('Show S01E02.mkv', seasonNumber: 1).copyWith(episodeNumber: 2);
    for (final disableAnchor in [true, false]) {
      final original = [
        anchor.copyWith(episodeLinkDisabled: disableAnchor),
        target.copyWith(episodeLinkDisabled: !disableAnchor),
      ];
      final index = _MemoryIndexRepository([...original]);
      final service = LocalTmdbScrapeService(
        indexRepository: index,
        metadataRepository: _MemoryMetadataRepository(),
        clientFactory: (_) => _NeverCalledClient(),
      );
      expect(await service.inheritMatchedSeriesMetadata(), 0);
      expect(index.items, original);
    }
  });

  test('单集与整剧检索期间撤销联动，晚到的检索结果不能重新绑定', () async {
    for (final wholeSeries in [false, true]) {
      final item = _item('Kamen Rider Black RX 01 (BD).mkv', seriesName: '旧索引')
          .copyWith(episodeNumber: 1);
      final index = _MemoryIndexRepository([item]);
      final cancelled = item.copyWith(episodeLinkDisabled: true);
      final service = LocalTmdbScrapeService(
        indexRepository: index,
        metadataRepository: _MemoryMetadataRepository(),
        clientFactory: (_) => _RiderClient(onlyChineseQuery: true),
        visionSearchAssist: (_, __) async {
          index.items[0] = cancelled;
          return const TmdbVisionSuggestion(
              title: '假面骑士 BLACK RX', mediaType: 'tv', confidence: .99);
        },
      );
      final result = wholeSeries
          ? await service.scrapeSeries(
              apiKey: 'key', seriesName: item.seriesName)
          : await service.scrapeItem(apiKey: 'key', itemId: item.id);
      expect(result.status, TmdbScrapeStatus.pending);
      expect(index.items.single, same(cancelled));
    }
  });

  test('同系列存在多个 TMDB 身份时不执行离线继承', () async {
    LocalMediaIndexItem matched(String name, int id) =>
        _item(name, seasonNumber: 1).copyWith(
          tmdb: TmdbMetadata(
            id: id,
            mediaType: TmdbMediaType.tv,
            title: '流浪地球',
            language: 'zh-CN',
            matchedAt: DateTime.utc(2026, 8, 28),
            matchConfidence: 1,
          ),
          tmdbIdentity: 'tv:$id',
          scrapeStatus: TmdbScrapeStatus.matched,
        );
    final pending = _item('Show S01E03.mkv', seasonNumber: 1);
    final index = _MemoryIndexRepository(<LocalMediaIndexItem>[
      matched('Show S01E01.mkv', 42),
      matched('Show S01E02.mkv', 99),
      pending,
    ]);
    final service = LocalTmdbScrapeService(
      indexRepository: index,
      metadataRepository: _MemoryMetadataRepository(),
      clientFactory: (_) => _NeverCalledClient(),
    );

    expect(await service.inheritMatchedSeriesMetadata(), 0);
    expect(index.getByPath(pending.path)!.tmdb, isNull);
  });

  test('同名电影不继承剧集 TMDB 身份', () async {
    final anchor = _item('Show S01E01.mkv', seasonNumber: 1).copyWith(
      tmdb: TmdbMetadata(
        id: 42,
        mediaType: TmdbMediaType.tv,
        title: '同名作品',
        language: 'zh-CN',
        matchedAt: DateTime.utc(2026, 8, 28),
        matchConfidence: 1,
      ),
      tmdbIdentity: 'tv:42',
      scrapeStatus: TmdbScrapeStatus.matched,
    );
    final movie = _item('同名作品.mkv');
    final index = _MemoryIndexRepository(<LocalMediaIndexItem>[anchor, movie]);
    final service = LocalTmdbScrapeService(
      indexRepository: index,
      metadataRepository: _MemoryMetadataRepository(),
      clientFactory: (_) => _NeverCalledClient(),
    );

    expect(await service.inheritMatchedSeriesMetadata(), 0);
    expect(index.getByPath(movie.path)!.tmdb, isNull);
  });
}

Future<String?> _successfulDownload(String url, String path) async => path;

LocalMediaIndexItem _item(
  String name, {
  int? seasonNumber,
  String seriesName = '流浪地球',
}) {
  return LocalMediaIndexItem(
    path: 'D:/Video/$name',
    name: name,
    parentPath: 'D:/Video',
    sourcePath: 'D:/Video',
    size: 100,
    modified: DateTime(2026),
    seriesName: seriesName,
    seasonNumber: seasonNumber,
    indexedAt: DateTime(2026),
  );
}

class _EpisodeCapableClient implements ITmdbClient, ITmdbClientCapabilities {
  int seasonCalls = 0;

  TmdbMetadata _metadata(TmdbMediaType mediaType) => TmdbMetadata(
        id: 196285,
        mediaType: mediaType,
        title: '异世界悠闲农家',
        language: 'zh-CN',
        matchedAt: DateTime(2026),
        matchConfidence: 0,
        seasons: const <TmdbSeasonMetadata>[
          TmdbSeasonMetadata(
            id: 19628501,
            seasonNumber: 1,
            name: '第 1 季',
            episodeCount: 12,
          ),
        ],
      );

  @override
  Future<List<TmdbMetadata>> search(
    String query,
    TmdbMediaType mediaType, {
    String language = 'zh-CN',
  }) async {
    return [_metadata(mediaType)];
  }

  @override
  Future<TmdbSearchPage> searchPage(
    String query,
    TmdbMediaType mediaType, {
    String language = 'zh-CN',
    required int page,
  }) async {
    return TmdbSearchPage(
      page: page,
      totalPages: 1,
      results: [_metadata(mediaType)],
    );
  }

  @override
  Future<List<String>> alternativeTitles(
    int id,
    TmdbMediaType mediaType, {
    String language = 'zh-CN',
  }) async =>
      const <String>[];

  @override
  Future<TmdbMetadata> details(
    int id,
    TmdbMediaType mediaType, {
    String language = 'zh-CN',
  }) async =>
      _metadata(mediaType);

  @override
  Future<TmdbSeasonMetadata> seasonDetails(
    int id,
    int seasonNumber, {
    String language = 'zh-CN',
  }) async {
    seasonCalls++;
    return const TmdbSeasonMetadata(
      id: 19628501,
      seasonNumber: 1,
      name: '第 1 季',
      episodeCount: 12,
      episodes: <TmdbEpisodeMetadata>[
        TmdbEpisodeMetadata(
          id: 196285011,
          episodeNumber: 1,
          name: '万能农具',
        ),
      ],
    );
  }
}

class _CatalogClient extends _EpisodeCapableClient {
  final requested = <int>[];
  bool failSecondSeason = false;
  int searches = 0;

  @override
  Future<TmdbSearchPage> searchPage(String query, TmdbMediaType mediaType,
      {String language = 'zh-CN', required int page}) {
    searches++;
    return super.searchPage(query, mediaType, language: language, page: page);
  }

  @override
  TmdbMetadata _metadata(TmdbMediaType mediaType) =>
      super._metadata(mediaType).copyWith(
        seasons: [
          for (var season = 0; season <= 2; season++)
            TmdbSeasonMetadata(
              id: 100 + season,
              seasonNumber: season,
              name: '第 $season 季',
              episodeCount: season == 0 ? 1 : 2,
            ),
        ],
      );

  @override
  Future<TmdbSeasonMetadata> seasonDetails(
    int id,
    int seasonNumber, {
    String language = 'zh-CN',
  }) async {
    requested.add(seasonNumber);
    if (seasonNumber == 2 && failSecondSeason) throw StateError('单季暂不可用');
    final season = _metadata(TmdbMediaType.tv).seasons[seasonNumber];
    return season.copyWith(
      episodes: [
        TmdbEpisodeMetadata(
          id: seasonNumber * 10 + 1,
          episodeNumber: 1,
          name: ['幕后故事', '首季开篇', '次季开篇'][seasonNumber],
        ),
        if (seasonNumber > 0)
          TmdbEpisodeMetadata(
            id: seasonNumber * 10 + 2,
            episodeNumber: 2,
            name: '第 $seasonNumber 季续集',
          ),
      ],
    );
  }
}

class _ShortCatalogClient extends _FakeClient {
  @override
  Future<TmdbMetadata> details(int id, TmdbMediaType mediaType,
      {String language = 'zh-CN'}) async {
    final details = await super.details(id, mediaType, language: language);
    return details.copyWith(
      title: '短篇 OVA',
      seasons: const [
        TmdbSeasonMetadata(
            id: 101, seasonNumber: 1, name: '第一季', episodeCount: 3),
      ],
    );
  }
}

class _FakeClient implements ITmdbClient {
  @override
  Future<TmdbMetadata> details(
    int id,
    TmdbMediaType mediaType, {
    String language = 'zh-CN',
  }) async {
    return TmdbMetadata(
      id: id,
      mediaType: mediaType,
      title: '流浪地球',
      overview: '简介',
      posterUrl: '/poster.jpg',
      backdropUrl: '/backdrop.jpg',
      releaseDate: '2019-02-05',
      language: language,
      matchedAt: DateTime(2026),
      matchConfidence: 0,
      seasons: const <TmdbSeasonMetadata>[
        TmdbSeasonMetadata(
          id: 101,
          seasonNumber: 1,
          name: '第 1 季',
          episodeCount: 10,
          posterUrl: '/season-1.jpg',
        ),
        TmdbSeasonMetadata(
          id: 102,
          seasonNumber: 2,
          name: '第 2 季',
          episodeCount: 10,
          posterUrl: '/season-2.jpg',
        ),
      ],
    );
  }

  @override
  Future<List<TmdbMetadata>> search(
    String query,
    TmdbMediaType mediaType, {
    String language = 'zh-CN',
  }) async {
    return [await details(1, mediaType, language: language)];
  }
}

class _RiderClient implements ITmdbClient {
  _RiderClient({this.onlyChineseQuery = false});
  final bool onlyChineseQuery;
  final queries = <(String, TmdbMediaType)>[];
  var detailCalls = 0;

  final _show = TmdbMetadata(
    id: 42,
    mediaType: TmdbMediaType.tv,
    title: '假面骑士 BLACK RX',
    aliases: const ['Kamen Rider Black RX'],
    releaseDate: '1988-10-23',
    language: 'zh-CN',
    matchedAt: DateTime(2026),
    matchConfidence: 0,
  );

  @override
  Future<List<TmdbMetadata>> search(String query, TmdbMediaType mediaType,
      {String language = 'zh-CN'}) async {
    queries.add((query, mediaType));
    if (query == _show.title ||
        !onlyChineseQuery && _show.aliases.contains(query)) {
      return [_show];
    }
    return [];
  }

  @override
  Future<TmdbMetadata> details(int id, TmdbMediaType mediaType,
      {String language = 'zh-CN'}) async {
    detailCalls++;
    return _show.copyWith(seasons: [
      TmdbSeasonMetadata(
        id: 421,
        seasonNumber: 1,
        name: '第一季',
        episodeCount: 47,
        episodes: [
          for (var i = 1; i <= 47; i++)
            TmdbEpisodeMetadata(id: 1000 + i, episodeNumber: i, name: '剧集 $i'),
        ],
      ),
    ]);
  }
}

class _EmptyClient implements ITmdbClient {
  @override
  Future<TmdbMetadata> details(
    int id,
    TmdbMediaType mediaType, {
    String language = 'zh-CN',
  }) {
    throw StateError('无结果时不应读取详情');
  }

  @override
  Future<List<TmdbMetadata>> search(
    String query,
    TmdbMediaType mediaType, {
    String language = 'zh-CN',
  }) async {
    return const <TmdbMetadata>[];
  }
}

class _NeverCalledClient implements ITmdbClient {
  @override
  Future<TmdbMetadata> details(
    int id,
    TmdbMediaType mediaType, {
    String language = 'zh-CN',
  }) =>
      throw StateError('离线继承不应调用 TMDB');

  @override
  Future<List<TmdbMetadata>> search(
    String query,
    TmdbMediaType mediaType, {
    String language = 'zh-CN',
  }) =>
      throw StateError('离线继承不应调用 TMDB');
}

class _MemoryMetadataRepository implements ITmdbMetadataRepository {
  final values = <String, TmdbMetadata>{};

  @override
  TmdbMetadata? get(String mediaKey) => values[mediaKey];

  @override
  Future<void> remove(String mediaKey) async => values.remove(mediaKey);

  @override
  Future<void> save(String mediaKey, TmdbMetadata metadata) async {
    values[mediaKey] = metadata;
  }
}

class _MemoryIndexRepository extends ILocalMediaIndexRepository {
  final List<LocalMediaIndexItem> items;

  _MemoryIndexRepository(this.items);

  @override
  Future<void> clear() async => items.clear();

  @override
  List<LocalMediaIndexItem> getAll() => List.of(items);

  @override
  List<LocalMediaIndexItem> getBySourcePath(String sourcePath) =>
      items.where((item) => item.sourcePath == sourcePath).toList();

  @override
  Map<String, String> getDirectoryFingerprints(String sourcePath) => {};

  @override
  LocalMediaIndexItem? getByPath(String path) {
    for (final item in items) {
      if (item.path == path) return item;
    }
    return null;
  }

  @override
  Future<void> removeSource(String sourcePath) async =>
      items.removeWhere((item) => item.sourcePath == sourcePath);

  @override
  Future<void> saveDirectoryFingerprints(
    String sourcePath,
    Map<String, String> fingerprints,
  ) async {}

  @override
  Future<void> saveForSource(
    String sourcePath,
    List<LocalMediaIndexItem> next,
  ) async {
    items
      ..removeWhere((item) => item.sourcePath == sourcePath)
      ..addAll(next);
  }

  @override
  Future<void> updateItem(LocalMediaIndexItem item) async {
    final index = items.indexWhere((current) => current.id == item.id);
    if (index < 0) {
      items.add(item);
    } else {
      items[index] = item;
    }
  }
}

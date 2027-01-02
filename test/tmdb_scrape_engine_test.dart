import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/services/tmdb/tmdb_client.dart';
import 'package:kanyingyin/services/tmdb/tmdb_client_capabilities.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_engine.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_options.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_subject.dart';
import 'package:kanyingyin/services/tmdb/tmdb_vision_model_client.dart';

void main() {
  test('特别篇仅有编号时 AI 不能自动确认，同名电影建议也要遵守原始季集证据', () async {
    final client = _RecordingClient({
      '三体|movie': [_metadata(id: 1, title: '三体')],
      '三体|tv': [_metadata(id: 2, title: '三体', type: TmdbMediaType.tv)],
    });
    final engine = TmdbScrapeEngine(
      client: client,
      identify: (_) async => const TmdbVisionSuggestion(
        title: '三体',
        confidence: 1,
        mediaType: 'movie',
      ),
    );
    final outcome = await engine.search(
      const TmdbScrapeSubject(
        stableKey: 'special',
        titleCandidates: ['OVA 01'],
        sourceNames: ['Specials', 'OVA 01.mkv'],
        mediaEvidence: TmdbMediaEvidence.movie,
      ),
      const TmdbScrapeOptions.defaults(),
    );
    expect(outcome.ranked.best?.metadata.id, 2);
    expect(outcome.ranked.shouldAutoMatch, isFalse);
    expect(client.calls, ['三体|tv']);
  });

  test('AI 服务异常退回普通搜索，无候选时也不抛出模型异常', () async {
    for (final hasCandidates in [false, true]) {
      final engine = TmdbScrapeEngine(
        client: _RecordingClient({
          if (hasCandidates)
            '不明文件|tv': [
              _metadata(id: 42, title: '无关作品', type: TmdbMediaType.tv)
            ],
        }),
        identify: (_) async => throw const TmdbVisionException('AI 请求超时'),
      );
      final outcome = await engine.search(
          const TmdbScrapeSubject(
              stableKey: 'work',
              titleCandidates: ['不明文件'],
              mediaEvidence: TmdbMediaEvidence.tv),
          const TmdbScrapeOptions.defaults());
      expect(outcome.ranked.candidates, hasLength(hasCandidates ? 1 : 0));
      expect(outcome.ranked.shouldAutoMatch, isFalse);
    }
  });

  testWidgets('AI 未响应时及时退回普通搜索，过期结果不继续发起候选查询', (tester) async {
    final delayed = Completer<TmdbVisionSuggestion?>();
    final client = _RecordingClient({
      '未知剧名|tv': [_metadata(id: 7, title: '待核对', type: TmdbMediaType.tv)]
    });
    final engine = TmdbScrapeEngine(
      client: client,
      identify: (_) => delayed.future,
    );
    TmdbScrapeSearchOutcome? result;
    final task = engine
        .search(
            const TmdbScrapeSubject(
                stableKey: 'work',
                titleCandidates: ['未知剧名'],
                mediaEvidence: TmdbMediaEvidence.tv),
            const TmdbScrapeOptions.defaults())
        .then((value) => result = value);
    await tester.pump();
    await tester.pump(const Duration(seconds: 12));
    final returnedOnTime = result != null;
    delayed.complete(const TmdbVisionSuggestion(title: '过期片名', confidence: 1));
    await task;
    expect(returnedOnTime, isTrue);
    expect(result?.ranked.best?.metadata.id, 7);
    expect(result?.ranked.shouldAutoMatch, isFalse);
    expect(client.calls, ['未知剧名|tv']);
  });

  test('连续剧不自动套用缺少剧名后缀、原始年份冲突的候选', () async {
    for (final candidate in [
      _metadata(id: 1, title: 'Kamen Rider Black', type: TmdbMediaType.tv),
      _metadata(id: 2, title: 'Kamen Rider Black RX', type: TmdbMediaType.tv)
          .copyWith(releaseDate: '2019-01-01'),
    ]) {
      final engine = TmdbScrapeEngine(
        client: _RecordingClient({
          'Kamen Rider Black RX|tv': [candidate],
          '模型建议|tv': [candidate],
        }),
        identify: (_) async => const TmdbVisionSuggestion(
            title: '模型建议', mediaType: 'tv', confidence: 1),
      );
      final result = await engine.search(
        TmdbScrapeSubject(
          stableKey: 'rx',
          titleCandidates: const ['Kamen Rider Black RX'],
          sourceNames: const ['Kamen Rider Black RX 01 (BD).mkv'],
          year: candidate.id == 1 ? null : 1988,
          episodeNumbers: const {1, 47},
        ),
        const TmdbScrapeOptions.defaults(),
      );
      expect(result.ranked.shouldAutoMatch, isFalse, reason: candidate.title);
      expect(result.ranked.best?.metadata.id, candidate.id);
    }
  });

  test('AI 搜出的别名虽一致，但剧目总集数不足时不自动采纳', () async {
    final candidate = _metadata(id: 42, title: '假面骑士', type: TmdbMediaType.tv)
        .copyWith(aliases: [
      'Kamen Rider Black RX'
    ], seasons: const [
      TmdbSeasonMetadata(id: 1, seasonNumber: 1, name: '第一季', episodeCount: 3),
    ]);
    final engine = TmdbScrapeEngine(
      client: _RecordingClient({
        '假面骑士|tv': [candidate],
      }),
      identify: (_) async => const TmdbVisionSuggestion(
          title: '假面骑士', mediaType: 'tv', confidence: 1),
    );
    final result = await engine.search(
      const TmdbScrapeSubject(
        stableKey: 'rx',
        titleCandidates: ['Kamen Rider Black RX'],
        sourceNames: ['Kamen Rider Black RX 01 (BD).mkv'],
        episodeNumbers: {1, 47},
      ),
      const TmdbScrapeOptions.defaults(),
    );
    expect(result.ranked.shouldAutoMatch, isFalse);
    expect(result.ranked.best?.metadata.id, 42);
  });

  test('验证 AI 别名时保留检索计划从原始剧名提取的年份', () async {
    final candidate =
        _metadata(id: 42, title: '假面骑士', type: TmdbMediaType.tv).copyWith(
      aliases: ['Kamen Rider Black RX'],
      releaseDate: '2019-01-01',
      seasons: const [
        TmdbSeasonMetadata(
            id: 1, seasonNumber: 1, name: '第一季', episodeCount: 47),
      ],
    );
    final engine = TmdbScrapeEngine(
      client: _RecordingClient({
        '假面骑士|tv': [candidate]
      }),
      identify: (_) async => const TmdbVisionSuggestion(
          title: '假面骑士', mediaType: 'tv', confidence: 1),
    );
    for (final (title, source) in [
      ('Kamen Rider Black RX (1988)', 'Kamen Rider Black RX 01 (BD).mkv'),
      ('Kamen Rider Black RX (2019)', 'Kamen Rider Black RX (1988) S01E01.mkv'),
    ]) {
      final result = await engine.search(
        TmdbScrapeSubject(
          stableKey: 'rx',
          titleCandidates: [title],
          sourceNames: [source],
          episodeNumbers: const {1, 47},
        ),
        const TmdbScrapeOptions.defaults(),
      );
      expect(result.ranked.shouldAutoMatch, isFalse, reason: source);
      expect(result.ranked.best?.metadata.id, 42);
    }
  });

  test('AI 找到别名后查询季度摘要失败，保留候选供手动确认', () async {
    final candidate = _metadata(id: 42, title: '假面骑士', type: TmdbMediaType.tv)
        .copyWith(aliases: ['Kamen Rider Black RX']);
    final engine = TmdbScrapeEngine(
      client: _RecordingClient({
        '假面骑士|tv': [candidate]
      }),
      identify: (_) async => const TmdbVisionSuggestion(
          title: '假面骑士', mediaType: 'tv', confidence: 1),
    );
    final result = await engine.search(
      const TmdbScrapeSubject(
        stableKey: 'rx',
        titleCandidates: ['Kamen Rider Black RX'],
        sourceNames: ['Kamen Rider Black RX 01 (BD).mkv'],
        episodeNumbers: {1, 47},
      ),
      const TmdbScrapeOptions.defaults(),
    );
    expect(result.ranked.shouldAutoMatch, isFalse);
    expect(result.ranked.best?.metadata.id, 42);
    expect(result.assistFailed, isTrue);
  });

  test('普通搜索无结果后自动调用 AI 并用原始别名验证后采用', () async {
    var calls = 0;
    final candidate = _metadata(id: 42, title: '三体', type: TmdbMediaType.tv)
        .copyWith(aliases: ['Three Body']);
    final engine = TmdbScrapeEngine(
      client: _RecordingClient({
        '三体|tv': [candidate]
      }),
      identify: (subject) async {
        calls++;
        expect(subject.sourceNames, ['Three Body S01E01.mkv']);
        return const TmdbVisionSuggestion(
            title: '三体', confidence: .95, mediaType: 'tv');
      },
    );
    final outcome = await engine.search(
        const TmdbScrapeSubject(
          stableKey: 'cloud:test',
          titleCandidates: ['Three Body'],
          sourceNames: ['Three Body S01E01.mkv'],
          mediaEvidence: TmdbMediaEvidence.tv,
        ),
        const TmdbScrapeOptions.defaults());
    expect(calls, 1);
    expect(outcome.ranked.best?.metadata.id, 42);
    expect(outcome.ranked.shouldAutoMatch, isTrue);
  });

  test('AI 猜出的现存片名不能独自证明未知文件身份', () async {
    final engine = TmdbScrapeEngine(
      client: _RecordingClient({
        '三体|tv': [_metadata(id: 42, title: '三体', type: TmdbMediaType.tv)]
      }),
      identify: (_) async => const TmdbVisionSuggestion(
          title: '三体', confidence: 1, mediaType: 'tv'),
    );
    final outcome = await engine.search(
        const TmdbScrapeSubject(
          stableKey: 'unknown',
          titleCandidates: ['不明文件'],
          mediaEvidence: TmdbMediaEvidence.tv,
        ),
        const TmdbScrapeOptions.defaults());
    expect(outcome.ranked.best?.metadata.id, 42);
    expect(outcome.ranked.shouldAutoMatch, isFalse);
  });

  test('已有可靠匹配或人工搜索时不调用 AI', () async {
    var calls = 0;
    final engine = TmdbScrapeEngine(
      client: _RecordingClient({
        '三体|tv': [_metadata(id: 42, title: '三体', type: TmdbMediaType.tv)]
      }),
      identify: (_) async {
        calls++;
        return null;
      },
    );
    await engine.search(
        const TmdbScrapeSubject(
            stableKey: 'known',
            titleCandidates: ['三体'],
            mediaEvidence: TmdbMediaEvidence.tv),
        const TmdbScrapeOptions.defaults());
    await engine.search(
        const TmdbScrapeSubject(
            stableKey: 'manual',
            titleCandidates: ['用户输入'],
            manualSearchTitle: '用户输入'),
        const TmdbScrapeOptions.defaults());
    expect(calls, 0);
  });

  test('首个标题只有低分结果时继续使用后续标题自动匹配', () async {
    final client = _RecordingClient(<String, List<TmdbMetadata>>{
      '错误标题|tv': <TmdbMetadata>[
        _metadata(id: 1, title: '无关作品', type: TmdbMediaType.tv),
      ],
      '三体|tv': <TmdbMetadata>[
        _metadata(id: 42, title: '三体', type: TmdbMediaType.tv),
      ],
    });
    final engine = TmdbScrapeEngine(client: client);
    const subject = TmdbScrapeSubject(
      stableKey: 'work',
      titleCandidates: <String>['错误标题', '三体'],
      mediaEvidence: TmdbMediaEvidence.tv,
    );

    final outcome = await engine.search(
      subject,
      const TmdbScrapeOptions.defaults(),
    );

    expect(outcome.queryTitle, '三体');
    expect(outcome.ranked.shouldAutoMatch, isTrue);
    expect(outcome.ranked.best?.metadata.id, 42);
    expect(client.calls, <String>['错误标题|tv', '三体|tv']);
  });

  test('电影和电视剧相同数字ID分别保留且同类型重复候选去重', () async {
    final movie = _metadata(id: 7, title: '同名作品');
    final tv = _metadata(
      id: 7,
      title: '同名作品',
      type: TmdbMediaType.tv,
    );
    final client = _RecordingClient(<String, List<TmdbMetadata>>{
      '同名作品|movie': <TmdbMetadata>[movie, movie],
      '同名作品|tv': <TmdbMetadata>[tv, tv],
    });
    final engine = TmdbScrapeEngine(client: client);
    const subject = TmdbScrapeSubject(
      stableKey: 'unknown',
      titleCandidates: <String>['同名作品'],
    );

    final outcome = await engine.search(
      subject,
      const TmdbScrapeOptions.defaults(),
    );

    expect(outcome.ranked.candidates, hasLength(2));
    expect(
      outcome.ranked.candidates
          .map((candidate) => candidate.metadata.mediaType),
      <TmdbMediaType>[TmdbMediaType.movie, TmdbMediaType.tv],
    );
    expect(outcome.ranked.shouldAutoMatch, isFalse);
  });

  test('所有请求成功但没有候选时返回空结果', () async {
    final engine = TmdbScrapeEngine(
      client: _RecordingClient(const <String, List<TmdbMetadata>>{}),
    );
    const subject = TmdbScrapeSubject(
      stableKey: 'empty',
      titleCandidates: <String>['没有结果'],
      mediaEvidence: TmdbMediaEvidence.movie,
    );

    final outcome = await engine.search(
      subject,
      const TmdbScrapeOptions.defaults(),
    );

    expect(outcome.queryTitle, isNull);
    expect(outcome.ranked.candidates, isEmpty);
    expect(outcome.ranked.shouldAutoMatch, isFalse);
  });

  test('TMDB 请求异常向调用方抛出而不伪装成未匹配', () async {
    final engine = TmdbScrapeEngine(client: _ThrowingClient());
    const subject = TmdbScrapeSubject(
      stableKey: 'failed',
      titleCandidates: <String>['三体'],
      mediaEvidence: TmdbMediaEvidence.tv,
    );

    await expectLater(
      engine.search(subject, const TmdbScrapeOptions.defaults()),
      throwsA(isA<StateError>()),
    );
  });

  test('分页搜索读取第二页并按媒体类型和 ID 去重，同时补充别名', () async {
    final client = _PagedClient();
    final engine = TmdbScrapeEngine(client: client);
    const subject = TmdbScrapeSubject(
      stableKey: 'paged',
      titleCandidates: <String>['Avatar'],
      mediaEvidence: TmdbMediaEvidence.movie,
    );

    final outcome = await engine.search(
      subject,
      const TmdbScrapeOptions.defaults(),
    );

    expect(outcome.ranked.candidates, hasLength(2));
    expect(
      outcome.ranked.candidates.map((item) => item.metadata.id),
      containsAll(<int>[1, 2]),
    );
    expect(outcome.ranked.candidates.first.metadata.aliases, contains('阿凡达'));
    expect(client.pageCalls, <String>['movie:1', 'movie:2']);
    expect(client.aliasCalls, <int>[1, 2]);
  });

  test('人工搜索并发读取分页候选，不等待别名补全', () async {
    final client = _PagedClient(totalPages: 3);
    final engine = TmdbScrapeEngine(client: client);
    const subject = TmdbScrapeSubject(
      stableKey: 'manual',
      titleCandidates: <String>['阿凡达'],
      manualSearchTitle: '阿凡达',
      mediaEvidence: TmdbMediaEvidence.movie,
    );

    final outcome = await engine.search(
      subject,
      const TmdbScrapeOptions.defaults(),
    );

    expect(outcome.ranked.candidates, hasLength(2));
    expect(client.pageCalls, <String>['movie:1', 'movie:2', 'movie:3']);
    expect(client.maximumConcurrentPageCalls, 2);
    expect(client.aliasCalls, isEmpty);
  });

  test('TMDB ID 查询直接读取详情并返回精确候选', () async {
    final client = _IdClient();
    final engine = TmdbScrapeEngine(client: client);

    final result = await engine.searchById(977142, TmdbMediaType.movie);

    expect(client.requestedId, 977142);
    expect(client.requestedType, TmdbMediaType.movie);
    expect(result.shouldAutoMatch, isTrue);
    expect(result.candidates, hasLength(1));
    expect(result.best?.metadata.title, '假面骑士欧兹 10周年 诞骑X诞生秘话');
    expect(result.best?.metadata.id, 977142);
    expect(result.best?.score, 1);
    expect(result.best?.matchReason, 'TMDB ID 精确匹配');
  });

  test('补充逐集详情并在失败时保留摘要', () async {
    final client = _SeasonClient();
    final metadata = _metadata(
      id: 9,
      title: '三体',
      type: TmdbMediaType.tv,
    ).copyWith(
      seasons: <TmdbSeasonMetadata>[
        TmdbSeasonMetadata(
          id: 91,
          seasonNumber: 1,
          name: '第一季',
          episodeCount: 1,
        ),
        TmdbSeasonMetadata(
          id: 92,
          seasonNumber: 2,
          name: '第二季摘要',
          episodeCount: 1,
        ),
      ],
    );
    final hydrated = await TmdbScrapeEngine(client: client).hydrateSeasons(
      metadata,
      seasonNumbers: const <int>{1, 2},
    );

    expect(client.seasonCalls, <int>[1, 2]);
    expect(hydrated.seasons.first.episodes.single.name, '第一集');
    expect(hydrated.seasons[1].name, '第二季摘要');
  });

  test('手动季集目录只预载涉及的季度', () async {
    final client = _SeasonClient();
    final metadata = _metadata(
      id: 9,
      title: '三体',
      type: TmdbMediaType.tv,
    ).copyWith(
      seasons: const <TmdbSeasonMetadata>[
        TmdbSeasonMetadata(
            id: 91, seasonNumber: 1, name: '第一季', episodeCount: 1),
        TmdbSeasonMetadata(
            id: 92, seasonNumber: 2, name: '第二季', episodeCount: 1),
        TmdbSeasonMetadata(
            id: 93, seasonNumber: 3, name: '第三季', episodeCount: 1),
      ],
    );

    final hydrated = await TmdbScrapeEngine(client: client).hydrateSeasons(
      metadata,
      seasonNumbers: const <int>{2},
      includeAllSeasons: false,
      includeEpisodeGroups: false,
    );

    expect(client.seasonCalls, <int>[2]);
    expect(
        hydrated.seasons.map((season) => season.seasonNumber), <int>[1, 2, 3]);
  });
}

class _RecordingClient implements ITmdbClient {
  _RecordingClient(this.responses);

  final Map<String, List<TmdbMetadata>> responses;
  final List<String> calls = <String>[];

  @override
  Future<List<TmdbMetadata>> search(
    String query,
    TmdbMediaType mediaType, {
    String language = 'zh-CN',
  }) async {
    final key = '$query|${mediaType.name}';
    calls.add(key);
    return responses[key] ?? const <TmdbMetadata>[];
  }

  @override
  Future<TmdbMetadata> details(
    int id,
    TmdbMediaType mediaType, {
    String language = 'zh-CN',
  }) {
    throw UnimplementedError();
  }
}

class _IdClient implements ITmdbClient {
  int? requestedId;
  TmdbMediaType? requestedType;

  @override
  Future<TmdbMetadata> details(
    int id,
    TmdbMediaType mediaType, {
    String language = 'zh-CN',
  }) async {
    requestedId = id;
    requestedType = mediaType;
    return _metadata(
      id: id,
      title: '假面骑士欧兹 10周年 诞骑X诞生秘话',
      type: mediaType,
    );
  }

  @override
  Future<List<TmdbMetadata>> search(
    String query,
    TmdbMediaType mediaType, {
    String language = 'zh-CN',
  }) =>
      throw StateError('按 ID 查询不应执行片名搜索');
}

class _ThrowingClient implements ITmdbClient {
  @override
  Future<List<TmdbMetadata>> search(
    String query,
    TmdbMediaType mediaType, {
    String language = 'zh-CN',
  }) {
    throw StateError('模拟网络失败');
  }

  @override
  Future<TmdbMetadata> details(
    int id,
    TmdbMediaType mediaType, {
    String language = 'zh-CN',
  }) {
    throw UnimplementedError();
  }
}

class _PagedClient implements ITmdbClient, ITmdbClientCapabilities {
  _PagedClient({this.totalPages = 2});

  final int totalPages;
  final List<String> pageCalls = <String>[];
  final List<int> aliasCalls = <int>[];
  int _activePageCalls = 0;
  int maximumConcurrentPageCalls = 0;

  @override
  Future<TmdbSearchPage> searchPage(
    String query,
    TmdbMediaType mediaType, {
    String language = 'zh-CN',
    required int page,
  }) async {
    pageCalls.add('${mediaType.name}:$page');
    _activePageCalls++;
    if (_activePageCalls > maximumConcurrentPageCalls) {
      maximumConcurrentPageCalls = _activePageCalls;
    }
    await Future<void>.delayed(const Duration(milliseconds: 1));
    _activePageCalls--;
    final first = _metadata(id: 1, title: 'Avatar', type: mediaType);
    final second = _metadata(id: 2, title: 'Avatar 2', type: mediaType);
    return TmdbSearchPage(
      page: page,
      totalPages: totalPages,
      results:
          page == 1 ? <TmdbMetadata>[first] : <TmdbMetadata>[first, second],
    );
  }

  @override
  Future<List<String>> alternativeTitles(
    int id,
    TmdbMediaType mediaType, {
    String language = 'zh-CN',
  }) async {
    aliasCalls.add(id);
    return id == 1 ? const <String>['阿凡达'] : const <String>[];
  }

  @override
  Future<TmdbSeasonMetadata> seasonDetails(
    int id,
    int seasonNumber, {
    String language = 'zh-CN',
  }) {
    throw UnimplementedError();
  }

  @override
  Future<List<TmdbMetadata>> search(
    String query,
    TmdbMediaType mediaType, {
    String language = 'zh-CN',
  }) async =>
      const <TmdbMetadata>[];

  @override
  Future<TmdbMetadata> details(
    int id,
    TmdbMediaType mediaType, {
    String language = 'zh-CN',
  }) {
    throw UnimplementedError();
  }
}

class _SeasonClient implements ITmdbClient, ITmdbClientCapabilities {
  final List<int> seasonCalls = <int>[];

  @override
  Future<TmdbSearchPage> searchPage(
    String query,
    TmdbMediaType mediaType, {
    String language = 'zh-CN',
    required int page,
  }) =>
      throw UnimplementedError();

  @override
  Future<List<String>> alternativeTitles(
    int id,
    TmdbMediaType mediaType, {
    String language = 'zh-CN',
  }) =>
      throw UnimplementedError();

  @override
  Future<TmdbSeasonMetadata> seasonDetails(
    int id,
    int seasonNumber, {
    String language = 'zh-CN',
  }) async {
    seasonCalls.add(seasonNumber);
    if (seasonNumber == 2) throw StateError('详情失败');
    return TmdbSeasonMetadata(
      id: 91,
      seasonNumber: 1,
      name: '第一季',
      episodeCount: 1,
      episodes: const <TmdbEpisodeMetadata>[
        TmdbEpisodeMetadata(id: 911, episodeNumber: 1, name: '第一集'),
      ],
    );
  }

  @override
  Future<List<TmdbMetadata>> search(
    String query,
    TmdbMediaType mediaType, {
    String language = 'zh-CN',
  }) =>
      throw UnimplementedError();

  @override
  Future<TmdbMetadata> details(
    int id,
    TmdbMediaType mediaType, {
    String language = 'zh-CN',
  }) =>
      throw UnimplementedError();
}

TmdbMetadata _metadata({
  required int id,
  required String title,
  TmdbMediaType type = TmdbMediaType.movie,
}) {
  return TmdbMetadata(
    id: id,
    mediaType: type,
    title: title,
    language: 'zh-CN',
    matchedAt: DateTime(2026),
    matchConfidence: 0,
  );
}

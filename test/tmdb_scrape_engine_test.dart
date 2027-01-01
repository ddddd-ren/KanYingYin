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

  test('AI 服务异常保留已有候选，无候选时上报失败以允许重试', () async {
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
      final pending = engine.search(
          const TmdbScrapeSubject(
              stableKey: 'work',
              titleCandidates: ['不明文件'],
              mediaEvidence: TmdbMediaEvidence.tv),
          const TmdbScrapeOptions.defaults());
      if (hasCandidates) {
        final outcome = await pending;
        expect(outcome.ranked.candidates, hasLength(1));
        expect(outcome.ranked.shouldAutoMatch, isFalse);
      } else {
        await expectLater(pending, throwsA(isA<TmdbVisionException>()));
      }
    }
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
  final List<String> pageCalls = <String>[];
  final List<int> aliasCalls = <int>[];

  @override
  Future<TmdbSearchPage> searchPage(
    String query,
    TmdbMediaType mediaType, {
    String language = 'zh-CN',
    required int page,
  }) async {
    pageCalls.add('${mediaType.name}:$page');
    final first = _metadata(id: 1, title: 'Avatar', type: mediaType);
    final second = _metadata(id: 2, title: 'Avatar 2', type: mediaType);
    return TmdbSearchPage(
      page: page,
      totalPages: 2,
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

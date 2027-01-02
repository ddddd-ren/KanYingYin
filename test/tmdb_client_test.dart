import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/services/tmdb/tmdb_client.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_cache.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_engine.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_options.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_subject.dart';

void main() {
  test('本地和网盘并发检索同一剧名，共用客户端时搜索、别名和详情各请求一次', () async {
    final paths = <String>[];
    final adapter = _HostAdapter((request) {
      final path = request.uri.path;
      paths.add(path);
      if (path.endsWith('/search/tv')) {
        return _jsonResponse('{"results":[{"id":42,"name":"假面骑士"}]}');
      }
      if (path.endsWith('/tv/42/alternative_titles')) {
        return _jsonResponse('{"results":[{"title":"Kamen Rider Black RX"}]}');
      }
      if (path.endsWith('/tv/42')) {
        return _jsonResponse('{"id":42,"name":"假面骑士"}');
      }
      throw StateError('出现计划外请求');
    });
    final cache = TmdbScrapeCache();
    final registry = TmdbClientContextRegistry(
      cacheFactory: (_) => cache,
      clientFactory: (key) => TmdbClient(
        apiKey: key,
        dio: Dio()..httpClientAdapter = adapter,
        cache: cache,
      ),
    );
    final options =
        const TmdbScrapeOptions.defaults().copyWith(language: 'en-US');
    final results = await Future.wait([
      for (final (source, title) in [
        ('local', 'Kamen Rider Black RX'),
        ('cloud', 'kamen  rider Black RX'),
      ])
        () async {
          final context = registry.contextFor('key');
          final engine =
              TmdbScrapeEngine(client: context.client, cache: context.cache);
          final search = await engine.search(
            TmdbScrapeSubject(
              stableKey: source,
              titleCandidates: [title],
              episodeNumbers: const {1, 47},
            ),
            options,
          );
          expect(search.ranked.shouldAutoMatch, isTrue);
          return engine.details(
              search.ranked.best!.metadata.id, TmdbMediaType.tv,
              language: options.language);
        }(),
    ]);
    expect(results.map((result) => result.id), [42, 42]);
    expect(paths.map((path) => path.replaceFirst('/3/', '/')),
        ['/search/tv', '/tv/42/alternative_titles', '/tv/42']);
    expect(cache.inFlightCount, 0);
  });

  test('分页搜索保留页码、总页数和候选热度字段', () async {
    final adapter = _CapabilitiesAdapter();
    final dio = Dio()..httpClientAdapter = adapter;
    final client = TmdbClient(apiKey: 'key', dio: dio);

    final page = await client.searchPage(
      'Avatar',
      TmdbMediaType.movie,
      page: 2,
    );

    expect(page.page, 2);
    expect(page.totalPages, 3);
    expect(page.results.single.title, 'Avatar');
    expect(page.results.single.popularity, 12.5);
    expect(page.results.single.voteCount, 321);
    expect(adapter.requests.single.queryParameters['page'], 2);
  });

  test('替代标题兼容电视剧响应结构并去重', () async {
    final adapter = _CapabilitiesAdapter();
    final dio = Dio()..httpClientAdapter = adapter;
    final client = TmdbClient(apiKey: 'key', dio: dio);

    final aliases = await client.alternativeTitles(42, TmdbMediaType.tv);

    expect(aliases, <String>['The Three-Body Problem', '三体']);
  });

  test('季度详情合并中文集名和英文补充字段', () async {
    final adapter = _CapabilitiesAdapter();
    final dio = Dio()..httpClientAdapter = adapter;
    final client = TmdbClient(apiKey: 'key', dio: dio);

    final season = await client.seasonDetails(42, 1);

    expect(season.seasonNumber, 1);
    expect(season.aliases, ['Season 1']);
    expect(season.episodes.single.name, '第一个故事');
    expect(season.episodes.single.aliases, ['The First Story']);
    expect(season.episodes.single.runtime, 42);
    expect(season.episodes.single.episodeNumber, 1);
    expect(season.episodes.single.overview, 'English episode overview');
    expect(season.episodes.single.stillUrl, '/episode-1-en.jpg');
  });

  test('v3 API Key 使用 api_key 查询参数', () async {
    final adapter = _RecordingAdapter();
    final dio = Dio()..httpClientAdapter = adapter;

    await TmdbClient(apiKey: '1234567890abcdef1234567890abcdef', dio: dio)
        .search('Avatar', TmdbMediaType.movie);

    expect(adapter.lastRequest?.queryParameters['api_key'],
        '1234567890abcdef1234567890abcdef');
    expect(adapter.lastRequest?.headers['Authorization'], isNull);
  });

  test('v4 读取令牌使用 Bearer 请求头', () async {
    final adapter = _RecordingAdapter();
    final dio = Dio()..httpClientAdapter = adapter;
    const token = 'eyJhbGciOiJIUzI1NiJ9.long.tmdb.read.access.token';

    await TmdbClient(apiKey: token, dio: dio)
        .search('Avatar', TmdbMediaType.movie);

    expect(adapter.lastRequest?.queryParameters['api_key'], isNull);
    expect(adapter.lastRequest?.headers['Authorization'], 'Bearer $token');
  });

  test('主端点连接失败后使用官方备用端点并在运行期保持', () async {
    final adapter = _HostAdapter((options) {
      if (options.uri.host == 'api.themoviedb.org') {
        throw DioException(
          requestOptions: options,
          type: DioExceptionType.connectionError,
        );
      }
      return ResponseBody.fromString(
        '{"results":[{"id":1,"title":"Avatar"}]}',
        200,
        headers: <String, List<String>>{
          Headers.contentTypeHeader: <String>['application/json'],
        },
      );
    });
    final dio = Dio()..httpClientAdapter = adapter;
    final client = TmdbClient(
      apiKey: 'key',
      dio: dio,
      recoverProxy: () async => false,
      dioFactory: () => dio,
    );

    await client.search('Avatar', TmdbMediaType.movie);
    await client.search('Avatar 2', TmdbMediaType.movie);

    expect(adapter.hosts, <String>[
      'api.themoviedb.org',
      'api.tmdb.org',
      'api.tmdb.org',
    ]);
  });

  test('主端点 401 时不向备用端点重复发送 API Key', () async {
    final adapter = _HostAdapter(
      (_) => ResponseBody.fromString(
        '{"status_code":7}',
        401,
        headers: <String, List<String>>{
          Headers.contentTypeHeader: <String>['application/json'],
        },
      ),
    );
    final dio = Dio()..httpClientAdapter = adapter;
    final client = TmdbClient(apiKey: 'bad-key', dio: dio);

    await expectLater(
      client.search('Avatar', TmdbMediaType.movie),
      throwsA(isA<DioException>()),
    );
    expect(adapter.hosts, <String>['api.themoviedb.org']);
  });

  test('电视剧详情保留特别篇，过滤未知季号并合并多语言季度资料', () async {
    final adapter = _SeasonDetailsAdapter();
    final dio = Dio()..httpClientAdapter = adapter;
    final client = TmdbClient(apiKey: 'key', dio: dio);

    final metadata = await client.details(42, TmdbMediaType.tv);

    expect(metadata.aliases, ['The Show']);
    expect(metadata.seasons.map((item) => item.seasonNumber), [0, 1, 2, 3]);
    expect(metadata.seasons.first.name, '特别篇');
    expect(metadata.seasons[1].name, '第 1 季');
    expect(metadata.seasons[1].aliases, ['Season 1']);
    expect(metadata.seasons[1].episodeCount, 8);
    expect(metadata.seasons[1].posterUrl, '/season-1-zh.jpg');
    expect(metadata.seasons[2].posterUrl, '/season-2-en.jpg');
    expect(metadata.seasons.last.posterUrl, '/season-3-en.jpg');
    expect(metadata.genres, const <String>['动画', '科幻', 'Drama']);
    expect(metadata.originalLanguage, 'ja');
  });

  test('中文和英文详情无主海报时补取原语言海报', () async {
    final adapter = _OriginalLanguagePosterAdapter();
    final dio = Dio()..httpClientAdapter = adapter;
    final client = TmdbClient(apiKey: 'key', dio: dio);

    final metadata = await client.details(985946, TmdbMediaType.movie);

    expect(metadata.originalLanguage, 'ja');
    expect(metadata.posterUrl, '/tour-ja.jpg');
    expect(adapter.languages, <String>['zh-CN', 'en-US', 'ja']);
  });

  test('季度原名使用原语言补充，集号相同但 ID 不同的译名隔离', () async {
    final adapter = _HostAdapter((request) {
      final language = request.queryParameters['language'];
      final episodeId = language == 'en-US' ? 900 : 101;
      return _jsonResponse('''{
        "id":100,"season_number":0,"name":"$language",
        "episodes":[
          {"id":$episodeId,"episode_number":1,"name":"$language 标题"},
          {"id":201,"season_number":2,"episode_number":2,"name":"其他季"},
          {"id":301,"show_id":43,"episode_number":3,"name":"其他作品"}
        ]
      }''');
    });
    final client = TmdbClient(
      apiKey: 'key',
      dio: Dio()..httpClientAdapter = adapter,
    );
    final season = await client.seasonCatalog(42, 0, originalLanguage: 'ja');
    expect(season.seasonNumber, 0);
    expect(season.aliases, ['en-US', 'ja']);
    expect(season.episodes.single.aliases, ['ja 标题']);
    expect(season.episodes.single.id, 101);
  });

  test('季度详情缺失、非法或与请求不符的季号均不能写入特别篇', () async {
    for (final number in ['null', '-1', '0.5', '"无"', '1']) {
      final adapter = _HostAdapter((_) =>
          _jsonResponse('{"id":100,"season_number":$number,"episodes":[]}'));
      final client = TmdbClient(
        apiKey: 'key',
        dio: Dio()..httpClientAdapter = adapter,
      );
      await expectLater(client.seasonDetails(42, 0), throwsFormatException);
    }
  });

  test('分组详情保留标准坐标、原始组号与组内顺序，忽略其他剧目和缺失坐标', () async {
    final paths = <String>[];
    final adapter = _HostAdapter((request) {
      paths.add(request.uri.path);
      if (request.uri.path.endsWith('/episode_groups')) {
        return _jsonResponse('''{
          "id":42,"results":[{"id":"groupA","type":2,"name":"绝对集号"}]
        }''');
      }
      return _jsonResponse('''{
        "id":"groupA","type":2,
        "groups":[{"order":1,"name":"全部","episodes":[
          {"id":502,"show_id":42,"season_number":0,"episode_number":2,"order":0},
          {"id":510,"show_id":43,"season_number":1,"episode_number":1,"order":1},
          {"id":515,"show_id":42,"episode_number":3,"order":2},
          {"id":517,"show_id":42,"season_number":1,"episode_number":4}
        ]}]
      }''');
    });
    final client = TmdbClient(
      apiKey: 'key',
      dio: Dio()..httpClientAdapter = adapter,
    );
    final groups = await client.episodeGroups(42);
    final group = await client.episodeGroupDetails(42, groups.single);
    expect(paths, ['/3/tv/42/episode_groups', '/3/tv/episode_group/groupA']);
    expect(group.name, '绝对集号');
    expect(group.type, 2);
    expect(
        group.entries.single,
        const TmdbEpisodeGroupEntry(
          episodeId: 502,
          seasonNumber: 0,
          episodeNumber: 2,
          groupOrder: 1,
          groupName: '全部',
          order: 0,
        ));
  });

  test('无季摘要时补齐失败季和残缺分组，保留已成功的多语言季和分组请求', () async {
    final calls = <String, int>{};
    final adapter = _HostAdapter((request) {
      final path = request.uri.path;
      final turn = calls.update(path, (value) => value + 1, ifAbsent: () => 1);
      if (path == '/3/tv/42') {
        return _jsonResponse(
          '{"id":42,"name":"测试剧","original_language":"ja",'
          '"poster_path":"/poster.jpg"}',
        );
      }
      if (path.contains('/season/')) {
        final number = int.parse(request.uri.pathSegments.last);
        if (number == 2 && turn == 1) return _jsonResponse('{}');
        final language = request.queryParameters['language'];
        return _jsonResponse('''{
          "id":${10 + number},"season_number":$number,"episodes":[
            {"id":${100 + number},"show_id":42,"season_number":$number,
              "episode_number":1,"name":"$language"}
          ]
        }''');
      }
      if (path == '/3/tv/42/episode_groups') {
        return _jsonResponse('''{"id":42,"results":[
          {"id":"absolute","type":2,"episode_count":1,"group_count":1},
          {"id":"dvd","type":3,"episode_count":2,"group_count":1}
        ]}''');
      }
      final id = request.uri.pathSegments.last;
      final dvd = id == 'dvd';
      final second = dvd && turn > 1
          ? ',{"id":102,"show_id":42,"season_number":2,"episode_number":1,"order":1}'
          : '';
      return _jsonResponse('''{
        "id":"$id","type":${dvd ? 3 : 2},
        "episode_count":${dvd ? 2 : 1},"group_count":1,
        "groups":[{"name":"全部","order":1,"episodes":[
          {"id":101,"show_id":42,"season_number":1,"episode_number":1,"order":0}
          $second
        ]}]
      }''');
    });
    final engine = TmdbScrapeEngine(
      client:
          TmdbClient(apiKey: 'key', dio: Dio()..httpClientAdapter = adapter),
    );
    final show = await engine.details(42, TmdbMediaType.tv);
    final partial = await engine.hydrateSeasons(show, seasonNumbers: [1, 2]);
    expect(partial.seasons.last.needsRetry, isTrue);
    expect(partial.episodeGroups.single.id, 'absolute');
    final full = await engine.hydrateSeasons(show, seasonNumbers: [1, 2]);
    expect(full.seasons.last.needsRetry, isFalse);
    expect(full.seasons.last.episodes.single.aliases, ['en-US', 'ja']);
    expect(full.episodeGroups.last.entries.last.episodeId, 102);
    final saved = TmdbMetadata.fromJson(full.toJson());
    expect(saved.seasons, full.seasons);
    expect(saved.episodeGroups, full.episodeGroups);
    expect(calls, {
      '/3/tv/42': 2,
      '/3/tv/42/season/1': 3,
      '/3/tv/42/season/2': 4,
      '/3/tv/42/episode_groups': 1,
      '/3/tv/episode_group/absolute': 1,
      '/3/tv/episode_group/dvd': 2,
    });
  });

  test('首次连接失败后恢复代理并使用新 Dio 重试一次', () async {
    final firstAdapter = _QueueAdapter([
      DioException(
        requestOptions: RequestOptions(path: '/primary'),
        type: DioExceptionType.connectionError,
      ),
      DioException(
        requestOptions: RequestOptions(path: '/fallback'),
        type: DioExceptionType.connectionError,
      ),
    ]);
    final secondAdapter = _QueueAdapter([
      ResponseBody.fromString(
        '{"results":[{"id":1,"title":"Avatar"}]}',
        200,
        headers: {
          Headers.contentTypeHeader: ['application/json'],
        },
      ),
    ]);
    final firstDio = Dio()..httpClientAdapter = firstAdapter;
    final secondDio = Dio()..httpClientAdapter = secondAdapter;
    var recoveries = 0;
    var rebuilds = 0;
    final client = TmdbClient(
      apiKey: 'key',
      dio: firstDio,
      recoverProxy: () async {
        recoveries += 1;
        return true;
      },
      dioFactory: () {
        rebuilds += 1;
        return secondDio;
      },
    );

    final results = await client.search('Avatar', TmdbMediaType.movie);

    expect(results.single.title, 'Avatar');
    expect(recoveries, 1);
    expect(rebuilds, 1);
    expect(firstAdapter.requestCount, 2);
    expect(secondAdapter.requestCount, 1);
  });

  test('代理恢复失败时返回备用端点异常且不重建 Dio', () async {
    final primaryError = DioException(
      requestOptions: RequestOptions(path: '/primary'),
      type: DioExceptionType.connectionTimeout,
    );
    final fallbackError = DioException(
      requestOptions: RequestOptions(path: '/fallback'),
      type: DioExceptionType.connectionTimeout,
    );
    final adapter = _QueueAdapter([primaryError, fallbackError]);
    final dio = Dio()..httpClientAdapter = adapter;
    var recoveries = 0;
    var rebuilds = 0;
    final client = TmdbClient(
      apiKey: 'key',
      dio: dio,
      recoverProxy: () async {
        recoveries += 1;
        return false;
      },
      dioFactory: () {
        rebuilds += 1;
        return Dio();
      },
    );

    await expectLater(
      client.search('Avatar', TmdbMediaType.movie),
      throwsA(same(fallbackError)),
    );
    expect(recoveries, 1);
    expect(rebuilds, 0);
    expect(adapter.requestCount, 2);
  });

  test('HTTP 响应错误不恢复代理', () async {
    final requestOptions = RequestOptions(path: '/search/movie');
    final error = DioException.badResponse(
      statusCode: 401,
      requestOptions: requestOptions,
      response: Response<void>(
        requestOptions: requestOptions,
        statusCode: 401,
      ),
    );
    final adapter = _QueueAdapter([error]);
    final dio = Dio()..httpClientAdapter = adapter;
    var recoveries = 0;
    final client = TmdbClient(
      apiKey: 'key',
      dio: dio,
      recoverProxy: () async {
        recoveries += 1;
        return true;
      },
      dioFactory: Dio.new,
    );

    await expectLater(
      client.search('Avatar', TmdbMediaType.movie),
      throwsA(same(error)),
    );
    expect(recoveries, 0);
    expect(adapter.requestCount, 1);
  });

  test('代理重建后的请求失败时不进行第四次请求', () async {
    DioException failure(String path) => DioException(
          requestOptions: RequestOptions(path: path),
          type: DioExceptionType.connectionError,
        );
    final firstAdapter = _QueueAdapter([
      failure('/primary'),
      failure('/fallback'),
    ]);
    final secondError = failure('/rebuilt-primary');
    final secondAdapter = _QueueAdapter([secondError]);
    final firstDio = Dio()..httpClientAdapter = firstAdapter;
    final secondDio = Dio()..httpClientAdapter = secondAdapter;
    var recoveries = 0;
    final client = TmdbClient(
      apiKey: 'key',
      dio: firstDio,
      recoverProxy: () async {
        recoveries += 1;
        return true;
      },
      dioFactory: () => secondDio,
    );

    await expectLater(
      client.search('Avatar', TmdbMediaType.movie),
      throwsA(same(secondError)),
    );
    expect(recoveries, 1);
    expect(firstAdapter.requestCount, 2);
    expect(secondAdapter.requestCount, 1);
  });

  test('并发网络失败共享一次恢复和 Dio 重建', () async {
    DioException failure(String path) => DioException(
          requestOptions: RequestOptions(path: path),
          type: DioExceptionType.connectionError,
        );
    ResponseBody success(int id) => ResponseBody.fromString(
          '{"results":[{"id":$id,"title":"Avatar"}]}',
          200,
          headers: {
            Headers.contentTypeHeader: ['application/json'],
          },
        );
    final firstAdapter = _QueueAdapter([
      failure('/request-1-primary'),
      failure('/request-2-primary'),
      failure('/request-1-fallback'),
      failure('/request-2-fallback'),
    ]);
    final secondAdapter = _QueueAdapter([
      success(1),
      success(2),
    ]);
    final firstDio = Dio()..httpClientAdapter = firstAdapter;
    final secondDio = Dio()..httpClientAdapter = secondAdapter;
    final recoveryGate = Completer<bool>();
    var recoveries = 0;
    var rebuilds = 0;
    final client = TmdbClient(
      apiKey: 'key',
      dio: firstDio,
      recoverProxy: () {
        recoveries += 1;
        return recoveryGate.future;
      },
      dioFactory: () {
        rebuilds += 1;
        return secondDio;
      },
    );

    final searches = [
      client.search('Avatar', TmdbMediaType.movie),
      client.search('Avatar 2', TmdbMediaType.movie),
    ];
    for (var attempt = 0;
        attempt < 20 && firstAdapter.requestCount < 4;
        attempt += 1) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(firstAdapter.requestCount, 4);
    for (var attempt = 0; attempt < 5; attempt += 1) {
      await Future<void>.delayed(Duration.zero);
    }
    final recoveriesBeforeRelease = recoveries;
    recoveryGate.complete(true);
    final results = await Future.wait(searches);

    expect(results.expand((items) => items), hasLength(2));
    expect(recoveriesBeforeRelease, 1);
    expect(recoveries, recoveriesBeforeRelease);
    expect(rebuilds, 1);
    expect(firstAdapter.requestCount, 4);
    expect(secondAdapter.requestCount, 2);
  });
}

class _QueueAdapter implements HttpClientAdapter {
  _QueueAdapter(this.outcomes);

  final List<Object> outcomes;
  int requestCount = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final outcome = outcomes[requestCount++];
    if (outcome is DioException) throw outcome;
    return outcome as ResponseBody;
  }

  @override
  void close({bool force = false}) {}
}

typedef _HostResponder = ResponseBody Function(RequestOptions options);

ResponseBody _jsonResponse(String body) => ResponseBody.fromString(
      body,
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );

class _HostAdapter implements HttpClientAdapter {
  _HostAdapter(this.responder);

  final _HostResponder responder;
  final List<String> hosts = <String>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    hosts.add(options.uri.host);
    return responder(options);
  }

  @override
  void close({bool force = false}) {}
}

class _RecordingAdapter implements HttpClientAdapter {
  RequestOptions? lastRequest;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    lastRequest = options;
    return ResponseBody.fromString(
      '{"results":[]}',
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _SeasonDetailsAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final language = options.queryParameters['language'];
    final body = language == 'en-US'
        ? '''
          {
            "id": 42,
            "name": "The Show",
            "overview": "English overview",
            "poster_path": "/show-en.jpg",
            "backdrop_path": "/show-backdrop-en.jpg",
            "genres": [
              {"id": 18, "name": "Drama"}
            ],
            "seasons": [
              {
                "id": 100,
                "season_number": 1,
                "name": "Season 1",
                "episode_count": 8,
                "overview": "Season one",
                "air_date": "2020-12-10",
                "poster_path": "/season-1-en.jpg"
              },
              {
                "id": 200,
                "season_number": 2,
                "name": "Season 2",
                "episode_count": 8,
                "overview": "Season two",
                "air_date": "2022-12-22",
                "poster_path": "/season-2-en.jpg"
              },
              {
                "id": 300,
                "season_number": 3,
                "name": "Season 3",
                "episode_count": 6,
                "poster_path": "/season-3-en.jpg"
              }
            ]
          }
        '''
        : '''
          {
            "id": 42,
            "name": "弥留之国的爱丽丝",
            "original_language": "ja",
            "overview": "中文简介",
            "poster_path": "/show-zh.jpg",
            "backdrop_path": "/show-backdrop-zh.jpg",
            "genres": [
              {"id": 16, "name": "动画"},
              {"id": 878, "name": "科幻"},
              {"id": 999, "name": "动画"}
            ],
            "seasons": [
              {"id":801,"name":"未知"},
              {"id":802,"season_number":null},
              {"id":803,"season_number":"未知"},
              {"id":804,"season_number":-1},
              {"id":805,"season_number":0.5},
              {
                "id": 1,
                "season_number": 0,
                "name": "特别篇",
                "episode_count": 1,
                "poster_path": "/special.jpg"
              },
              {
                "id": 100,
                "season_number": 1,
                "name": "第 1 季",
                "episode_count": 8,
                "overview": "第一季简介",
                "air_date": "2020-12-10",
                "poster_path": "/season-1-zh.jpg"
              },
              {
                "id": 200,
                "season_number": 2,
                "name": "第 2 季",
                "episode_count": 8,
                "overview": "第二季简介",
                "air_date": "2022-12-22",
                "poster_path": null
              }
            ]
          }
        ''';
    return ResponseBody.fromString(
      body,
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _OriginalLanguagePosterAdapter implements HttpClientAdapter {
  final List<String> languages = <String>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final language = options.queryParameters['language']! as String;
    languages.add(language);
    final poster = language == 'ja' ? '"/tour-ja.jpg"' : 'null';
    return _jsonResponse('''{
      "id":985946,
      "title":"Final Live Tour",
      "original_title":"侍戦隊シンケンジャー ファイナルライブツアー２０１０",
      "original_language":"ja",
      "poster_path":$poster
    }''');
  }

  @override
  void close({bool force = false}) {}
}

class _CapabilitiesAdapter implements HttpClientAdapter {
  final List<RequestOptions> requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    final path = options.uri.path;
    String body;
    if (path.endsWith('/search/movie')) {
      body = '''
        {
          "page": 2,
          "total_pages": 3,
          "results": [
            {
              "id": 1,
              "title": "Avatar",
              "popularity": 12.5,
              "vote_count": 321
            }
          ]
        }
      ''';
    } else if (path.endsWith('/tv/42/alternative_titles')) {
      body = '''
        {
          "results": [
            {"title": "The Three-Body Problem"},
            {"title": "三体"},
            {"title": "The Three-Body Problem"},
            {"title": ""}
          ]
        }
      ''';
    } else if (path.endsWith('/tv/42/season/1')) {
      final language = options.queryParameters['language'];
      body = language == 'en-US'
          ? '''
            {
              "id": 100,
              "season_number": 1,
              "name": "Season 1",
              "episode_count": 1,
              "overview": "English season overview",
              "episodes": [
                {
                  "id": 101,
                  "episode_number": 1,
                  "name": "The First Story",
                  "runtime": 42,
                  "overview": "English episode overview",
                  "air_date": "2023-01-15",
                  "still_path": "/episode-1-en.jpg",
                  "vote_average": 8.5
                }
              ]
            }
          '''
          : '''
            {
              "id": 100,
              "season_number": 1,
              "name": "第 1 季",
              "episode_count": 1,
              "episodes": [
                {
                  "id": 101,
                  "episode_number": 1,
                  "name": "第一个故事",
                  "overview": "",
                  "air_date": "2023-01-15"
                }
              ]
            }
          ''';
    } else {
      throw StateError('未处理的 TMDB 测试请求：$path');
    }
    return ResponseBody.fromString(
      body,
      200,
      headers: <String, List<String>>{
        Headers.contentTypeHeader: <String>['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

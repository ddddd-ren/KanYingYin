import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:kanyingyin/features/library/application/media_library_category.dart';
import 'package:kanyingyin/features/resource_search/seed_artwork.dart';
import 'package:kanyingyin/features/resource_search/seed_image_loader.dart';
import 'package:kanyingyin/features/resource_search/seedhub.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/pages/cloud/resource_search/resource_search_page.dart';
import 'package:kanyingyin/services/tmdb/tmdb_client.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_options.dart';

import 'support/magnet_fixture.dart';

const _cdn = 'https://sh1.pcie.pppoe.top/static/pics';
const _naruto = {
  'title': '火影忍者',
  'original': '火影忍者 NARUTO -ナルト-',
  'info': '2002 / 动漫 / 日本',
  'url': 'https://sidhub.cc/movies/1/',
};
const _series = [
  {..._naruto, 'poster': '$_cdn/p1.jpg'},
  {
    'title': '博人传',
    'info': '2017 / 动漫 / 日本',
    'url': 'https://sidhub.cc/movies/2/',
    'poster': '$_cdn/p2.webp',
  },
  {
    'title': '火影忍者剧场版',
    'info': '2016 / 动漫 / 日本',
    'url': 'https://sidhub.cc/movies/3/',
    'poster': '$_cdn/p3.jpg',
  },
  {
    'title': '忍者之路',
    'info': '2024 / 动漫 / 日本',
    'url': 'https://sidhub.cc/movies/4/',
    'poster': '$_cdn/p4.jpg',
  },
];

TmdbMetadata _result({
  int id = 1,
  String title = '火影忍者',
  String? original,
  int year = 2002,
  TmdbMediaType type = TmdbMediaType.tv,
  String? poster = '/poster.jpg',
  String? backdrop = '/wide.jpg',
}) =>
    TmdbMetadata(
      id: id,
      title: title,
      originalTitle: original,
      mediaType: type,
      releaseDate: '$year-10-01',
      posterUrl: poster,
      backdropUrl: backdrop,
      language: 'zh-CN',
      matchedAt: DateTime.utc(2026),
      matchConfidence: 0,
    );

class _Tmdb implements ITmdbClient {
  _Tmdb(this.rows);
  final List<TmdbMetadata> rows;
  final calls = <(String, TmdbMediaType, String)>[];

  @override
  Future<List<TmdbMetadata>> search(String query, TmdbMediaType mediaType,
      {String language = 'zh-CN'}) async {
    calls.add((query, mediaType, language));
    return rows;
  }

  @override
  Future<TmdbMetadata> details(int id, TmdbMediaType mediaType,
          {String language = 'zh-CN'}) =>
      throw StateError('搜索结果已有封面，无需再读取详情');
}

class _Images implements HttpClientAdapter {
  final requests = <RequestOptions>[];
  final responses = <ResponseBody>[];
  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    requests.add(options);
    return responses.removeAt(0);
  }

  @override
  void close({bool force = false}) {}
}

Uint8List _png(int width, int height) =>
    img.encodePng(img.fill(img.Image(width: width, height: height),
        color: img.ColorRgb8(186, 106, 23)));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final poster = MemoryImage(_png(64, 96));
  final wide = MemoryImage(_png(160, 90));
  final first = SeedMovie.read([_naruto]).single;

  test('优先加载站点候选，首个失败时继续，海报墙与详情共享请求', () async {
    final tmdb = _Tmdb([_result()]);
    final requests = <Uri>[];
    final service = SeedArtwork(
        client: () => tmdb,
        readImage: (url) async {
          requests.add(url);
          if (url.path.endsWith('missing.jpg')) throw TimeoutException('超时');
          return poster;
        });
    final movie = SeedMovie.read([
      {
        ..._naruto,
        'posters': ['$_cdn/missing.jpg', '$_cdn/p1.jpg']
      }
    ]).single;
    final result =
        await Future.wait([service.poster(movie), service.poster(movie)]);
    expect(result, [poster, poster]);
    expect(requests.map((item) => item.pathSegments.last),
        ['missing.jpg', 'p1.jpg']);
    expect(tmdb.calls, isEmpty);
  });

  test('原图失败后按标题、年份和类型补图，详情横图与海报只查一次 TMDB', () async {
    final tmdb = _Tmdb([
      _result(id: 2, year: 2017, poster: '/wrong.jpg'),
      _result(id: 3, type: TmdbMediaType.movie, poster: '/wrong.jpg'),
      _result(title: '另一个译名', original: 'Naruto ナルト'),
    ]);
    final requests = <String>[];
    final service = SeedArtwork(
        client: () => tmdb,
        readImage: (url) async {
          requests.add(url.toString());
          if (url.host != 'image.tmdb.org') return null;
          return url.path.endsWith('wide.jpg') ? wide : poster;
        });
    final movie = SeedMovie.read(_series).first;
    expect(await Future.wait([service.poster(movie), service.backdrop(movie)]),
        [poster, wide]);
    expect(tmdb.calls, [('火影忍者', TmdbMediaType.tv, 'zh-CN')]);
    expect(
        requests,
        unorderedEquals([
          '$_cdn/p1.jpg',
          'https://image.tmdb.org/t/p/w500/poster.jpg',
          'https://image.tmdb.org/t/p/w780/wide.jpg',
        ]));
  });

  test('标为综艺的作品按电视节目补图，电影中的脱口秀题材不改变媒体类型', () async {
    final tmdb = _Tmdb([]);
    final service =
        SeedArtwork(client: () => tmdb, readImage: (_) async => null);
    final movies = SeedMovie.read([
      {
        'title': '周末舞台',
        'info': '2024 / 综艺 / 中国',
        'url': 'https://sidhub.cc/movies/1/',
      },
      {
        'title': '舞台特辑',
        'info': '2024 / 电影 / 喜剧 / 脱口秀',
        'url': 'https://sidhub.cc/movies/2/',
      },
    ]);
    expect(movies.first.category, MediaLibraryCategory.variety);
    expect(movies.last.category, MediaLibraryCategory.movie);
    await service.poster(movies.first);
    expect(tmdb.calls.map((call) => call.$2), [TmdbMediaType.tv]);
  });

  test('剧场版按电影匹配，尊重用户选择的图片类型和语言', () async {
    final tmdb = _Tmdb(
        [_result(title: '火影忍者剧场版', year: 2016, type: TmdbMediaType.movie)]);
    final service = SeedArtwork(
        client: () => tmdb,
        options: () => const TmdbScrapeOptions.defaults()
            .copyWith(fetchPoster: false, language: 'ja-JP'),
        readImage: (url) async => url.host == 'image.tmdb.org' ? wide : null);
    final movie = SeedMovie.read(_series)[2];
    expect(await service.poster(movie), isNull);
    expect(tmdb.calls, isEmpty);
    expect(await service.backdrop(movie), wide);
    expect(tmdb.calls, [('火影忍者剧场版', TmdbMediaType.movie, 'ja-JP')]);
  });

  test('同名歧义、年份不符、无年份、未配置 TMDB 或外部图片地址均保留占位', () async {
    final reads = <Uri>[];
    for (final tmdb in [
      _Tmdb([_result(), _result(id: 2)]),
      _Tmdb([_result(year: 2017)]),
      _Tmdb([_result(title: '火影忍者疾风传')]),
      _Tmdb([_result(poster: 'https://unknown.invalid/p.jpg', backdrop: null)]),
      null,
    ]) {
      final service = SeedArtwork(
          client: () => tmdb,
          readImage: (uri) async {
            reads.add(uri);
            return poster;
          });
      expect(await service.poster(first), isNull);
      expect(await service.backdrop(first), isNull);
      final count = tmdb?.calls.length;
      expect(
          await service.poster(SeedMovie.read([
            {..._naruto, 'info': '动漫'}
          ]).single),
          isNull);
      expect(tmdb?.calls.length, count);
    }
    expect(reads, isEmpty);
  });

  test('临时故障只重试一次，实际解码成功后并发和重复请求复用同一图片', () async {
    final adapter = _Images()
      ..responses.addAll([
        ResponseBody.fromString('', 503),
        ResponseBody.fromBytes(_png(90, 120), 200),
      ]);
    final loader = SeedImageLoader(dio: Dio()..httpClientAdapter = adapter);
    addTearDown(loader.dispose);
    final uri = Uri.parse('$_cdn/retry.jpg');
    final result = await Future.wait([loader.load(uri), loader.load(uri)]);
    expect(result.first, isA<ResizeImage>());
    expect(result.last, same(result.first));
    expect(await loader.load(uri), same(result.first));
    expect(adapter.requests, hasLength(2));
    for (final request in adapter.requests) {
      expect(request.followRedirects, isFalse);
      expect(request.headers['Referer'], 'https://sidhub.cc/');
      expect(request.headers.containsKey('Cookie'), isFalse);
    }
  });

  test('损坏图片和验证网页不进缓存，下一次可重新请求，拒绝重定向', () async {
    final adapter = _Images()
      ..responses.addAll([
        ResponseBody.fromBytes([0x89, 0x50, 0x4e, 0x47], 200),
        ResponseBody.fromString('<html></html>', 200, headers: {
          'content-type': ['text/html']
        }),
        ResponseBody.fromBytes(_png(50, 90), 200),
        ResponseBody.fromString('', 302, headers: {
          'location': ['https://unknown.invalid/']
        }),
      ]);
    final loader = SeedImageLoader(dio: Dio()..httpClientAdapter = adapter);
    addTearDown(loader.dispose);
    final uri = Uri.parse('$_cdn/broken.jpg');
    expect(await loader.load(uri), isNull);
    expect(adapter.requests, hasLength(2));
    expect(await loader.load(uri), isNotNull);
    expect(await loader.load(Uri.parse('$_cdn/redirect.jpg')), isNull);
    expect(
        await loader.load(Uri.parse('https://unknown.invalid/p.jpg')), isNull);
    expect(adapter.requests, hasLength(4));
  });

  testWidgets('火影忍者系列有海报，横图优先，快速切换不会串图，读磁力不等图片', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1380, 950);
    addTearDown(tester.view.reset);
    final f = MagnetFixture();
    await f.initialize();
    addTearDown(f.dispose);
    final old = Completer<ImageProvider?>();
    final tmdb = _Tmdb([
      _result(),
      _result(id: 2, title: '博人传', year: 2017, backdrop: '/next.jpg'),
      _result(
          id: 3,
          title: '火影忍者剧场版',
          year: 2016,
          type: TmdbMediaType.movie,
          backdrop: null),
    ]);
    final service = SeedArtwork(
      client: () => tmdb,
      readImage: (uri) async {
        if (uri.path.endsWith('/wide.jpg')) return old.future;
        if (uri.path.endsWith('/next.jpg')) return wide;
        return poster;
      },
    );
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ResourceSearchPage(
      controller: f.controller,
      transfers: f.transfers,
      artwork: service,
      read: (uri) async => SeedHub.page(uri) == SeedPage.search
          ? {'state': 'results', 'rows': _series}
          : {
              'state': 'releases',
              'rows': [
                {'name': '测试样片 1080p', 'url': fixtureLink.url}
              ]
            },
    ))));
    await tester.pumpAndSettle();
    final context = tester.element(find.byType(ResourceSearchPage));
    await tester.runAsync(() async {
      await precacheImage(poster, context);
      if (context.mounted) await precacheImage(wide, context);
    });
    await tester.enterText(find.byType(TextField).first, '火影忍者');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    Finder withImage(ImageProvider provider) => find.byWidgetPredicate(
        (widget) => widget is Image && widget.image == provider);
    Finder decoded(int width) => find.byWidgetPredicate(
        (widget) => widget is RawImage && widget.image?.width == width);
    expect(find.textContaining('测试样片 1080p'), findsOneWidget);
    expect(withImage(poster), findsNWidgets(5));
    expect(decoded(64), findsNWidgets(5));
    await tester.tap(find.text('博人传').first);
    await tester.pumpAndSettle();
    expect(withImage(wide), findsOneWidget);
    expect(decoded(160), findsOneWidget);
    expect(withImage(poster), findsNWidgets(4));
    old.complete(poster);
    await tester.pumpAndSettle();
    expect(withImage(wide), findsOneWidget);
    await tester.tap(find.text('火影忍者剧场版').first);
    await tester.pumpAndSettle();
    expect(withImage(wide), findsNothing);
    expect(withImage(poster), findsNWidgets(5));
    expect(tester.takeException(), isNull);
    expect(f.api.submissions, 0);
  });
}

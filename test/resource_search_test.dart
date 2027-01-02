import 'dart:async';

import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/features/library/application/media_library_category.dart';
import 'package:kanyingyin/features/resource_search/magnet_transfers.dart';
import 'package:kanyingyin/features/resource_search/seed_artwork.dart';
import 'package:kanyingyin/features/resource_search/seedhub.dart';
import 'package:kanyingyin/features/settings/application/typed_settings.dart';
import 'package:kanyingyin/modules/cloud/quark/quark_magnet.dart';
import 'package:kanyingyin/pages/cloud/resource_search/resource_search_page.dart';
import 'package:kanyingyin/pages/cloud/resource_search/seedhub_surface.dart';
import 'package:kanyingyin/services/cloud/core/cloud_core.dart';

import 'support/magnet_fixture.dart';

const _movies = [
  {
    'title': '大都会',
    'original': '大都会 Metropolis',
    'info': '1927 / 电影 / 德国 类型: 科幻 / 剧情 豆瓣评分: 9.1',
    'genres': '科幻 / 剧情',
    'url': 'https://sidhub.cc/movies/989/'
  },
  {
    'title': '大都会',
    'original': '大都会 Megalopolis',
    'info': '2024 / 电影 / 美国 豆瓣评分: 5.0',
    'url': 'https://sidhub.cc/movies/27137/'
  },
  {
    'title': '大都会传奇',
    'info': '1989 / 剧集 / 美国',
    'url': 'https://sidhub.cc/movies/3/'
  },
  {
    'title': '动画作品',
    'info': '2000 / 动漫 / 日本',
    'url': 'https://sidhub.cc/movies/4/'
  },
];

const _versions = [
  {
    'name': 'Metropolis 1927 1080p BluRay',
    'info': '样片 / 30.97G 无损 蓝光 10月',
    'url': 'https://sidhub.cc/link_start/?redirect_to=bt_id_1'
  },
  {
    'name': '4K HDR 样片',
    'info': '样片 / 14.01G 2025年',
    'url': 'https://sidhub.cc/link_start/?redirect_to=bt_id_2'
  },
  {
    'name': '720p 中字',
    'info': '样片 / 4.26GB 5天前',
    'url': 'https://sidhub.cc/link_start/?redirect_to=bt_id_3'
  },
  {'name': '网盘分享', 'url': 'https://sidhub.cc/link_start/?redirect_to=pan_id_1'},
  {'name': '非磁力', 'url': 'https://pan.quark.cn/s/abc'},
];

const _seedRows = [
  {
    'name': '动画合集 A',
    'info': '254.42G 2025年',
    'date': '2025-03-13',
    'url': 'https://sidhub.cc/link_start/?seed_id=100001&movie_title=TV%202002'
  },
  {
    'name': '动画合集 B',
    'info': '159.45G 2025年',
    'url': 'https://sidhub.cc/link_start/?seed_id=100002&movie_title=TV%202002'
  },
  {
    'name': '动画合集 C',
    'info': '257.08G 2025年',
    'url': 'https://sidhub.cc/link_start/?seed_id=100003&movie_title=TV%202002'
  },
];

Future<Map<String, Object?>?> _read(Uri uri) async =>
    switch (SeedHub.page(uri)) {
      SeedPage.search => {'state': 'results', 'rows': _movies},
      SeedPage.movie => {'state': 'releases', 'rows': _versions},
      SeedPage.relay => {'state': 'magnet', 'link': fixtureLink.url},
      null => throw StateError('非站内请求'),
    };

void main() {
  test('SeedHub 实际 JPG 和 WebP 封面可用，仅接受指定图片目录', () {
    const root = 'https://sh1.pcie.pppoe.top';
    const jpg = '$root/static/pics/p1602616896665826855.jpg';
    const webp = '$root/static/pics/p17799859509785295.webp';
    for (final url in [jpg, webp]) {
      expect(SeedHub.poster(url), Uri.parse(url));
      expect(SeedHub.page(Uri.parse(url)), isNull);
    }
    for (final url in [
      '$root/static/icons/logo.jpg',
      '$root/static/pics/p1.js',
      '$root/static/pics/sub/p1.jpg',
      '$root/static/pics/..%2fp1.jpg',
      '$root:8443/static/pics/p1.jpg',
      '$root.invalid/static/pics/p1.jpg',
      'https://other.pppoe.top/static/pics/p1.jpg',
      'https://name@sh1.pcie.pppoe.top/static/pics/p1.jpg',
      'http://sh1.pcie.pppoe.top/static/pics/p1.jpg',
    ]) {
      expect(SeedHub.poster(url), isNull, reason: url);
    }
    final movie = SeedMovie.read([
      {
        'title': '火影忍者',
        'info': '2002 / 动漫 / 日本',
        'url': 'https://sidhub.cc/movies/123/',
        'poster': 'https://other.invalid/loading.jpg',
        'posters': ['data:image/gif;base64,AA==', webp, webp, jpg],
      }
    ]).single;
    expect(movie.poster, Uri.parse(webp));
  });

  test('站内搜索使用独立路径段，拒绝外部站点、中转分享和无效海报', () {
    expect(SeedHub.search('大都会').toString(),
        'https://sidhub.cc/s/%E5%A4%A7%E9%83%BD%E4%BC%9A/');
    expect(SeedHub.search('A ?#', page: 2).pathSegments, ['s', 'A ?#', '']);
    expect(SeedHub.search('A ?#', page: 2).queryParameters, {'page': '2'});
    for (final value in ['', '..', '/movies/1/', 'a\\b']) {
      expect(() => SeedHub.search(value), throwsFormatException);
    }
    for (final value in [
      'http://sidhub.cc/movies/12/',
      'https://sidhub.cc.evil.invalid/movies/12/',
      'https://sidhub.cc:444/movies/1/',
      'https://user@sidhub.cc/movies/1/',
      'https://sidhub.cc/link_start/?redirect_to=pan_id_111',
      'https://sidhub.cc/link_start/?redirect_to=%FF',
      'https://sidhub.cc/link_start/?redirect_to=bt_id_1&redirect_to=pan_id_1',
      'https://sidhub.cc/link_start/?redirect_to=https://example.org',
      'javascript:foo()',
      'file:///C:/x',
    ]) {
      expect(SeedHub.page(Uri.parse(value)), isNull);
    }
    expect(SeedHub.poster('https://localhost/image.jpg'), isNull);
    expect(SeedHub.poster('https://img3.doubanio.com/cover.jpg'), isNotNull);
    final movies = SeedMovie.read([
      ..._movies,
      ..._movies,
      {'url': 'https://other.invalid/movies/1/', 'title': '其他'}
    ]);
    expect(movies, hasLength(4));
    expect(movies.first.year, '1927');
    expect(movies.first.original, 'Metropolis');
    expect(movies.first.rating, '9.1');
    expect(movies[2].category, MediaLibraryCategory.tvSeries);
    expect(movies[3].category, MediaLibraryCategory.anime);
  });

  test('SeedHub 按 seed_id 读取三条磁力版本，排除分享并按编号去重', () {
    final releases = SeedRelease.read([
      ..._seedRows,
      {
        'name': '相同版本',
        'url': 'https://www.sidhub.cc/link_start?movie_title=A&seed_id=100002'
      },
      for (var i = 1; i <= 6; i++)
        {
          'name': '网盘分享',
          'url': 'https://sidhub.cc/link_start/?redirect_to=pan_id_$i'
        },
    ]);
    expect(releases, hasLength(3));
    expect(releases.map((r) => mediaSize(r.bytes)),
        ['254.42 GB', '159.45 GB', '257.08 GB']);
    expect(releases.first.updated, '2025-03-13');
    expect(releases.map((r) => r.uri?.queryParameters['seed_id']),
        ['100001', '100002', '100003']);
    expect(releases.every((r) => r.link == null), isTrue);
  });

  test('磁力编号必须唯一且有效，不能把网盘分享混入中转地址', () {
    for (final query in [
      'seed_id=',
      'seed_id=0',
      'seed_id=-10',
      'seed_id=%FF',
      'seed_id=1.2',
      'seed_id=100001&seed_id=100001',
      'seed_id=100001&seed_id=100002',
      'seed_id=100001&redirect_to=pan_id_1',
      'seed_id=100001&redirect_to=bt_id_1',
      'seed_id=100001&pan_id=1',
      'redirect_to=share_1',
    ]) {
      final url = 'https://sidhub.cc/link_start/?$query';
      expect(SeedHub.page(Uri.parse(url)), isNull, reason: query);
      expect(
          SeedRelease.read([
            {'name': '无效', 'url': url}
          ]),
          isEmpty);
    }
  });

  test('只允许所选磁力编号跳转至指定中转页，搜索和详情不接受该域名', () {
    final selected = Uri.parse(_seedRows.first['url']!);
    final forwarded = Uri.parse(
        'https://seedog.cc/link_start/?movie_title=TV&seed_id=100001');
    expect(SeedHub.page(selected), SeedPage.relay);
    expect(SeedHub.page(forwarded), isNull);
    expect(SeedHub.trusted(forwarded), isFalse);
    expect(SeedHub.allowsNavigation(SeedHub.search('TV'), forwarded), isFalse);
    expect(
        SeedHub.allowsNavigation(Uri.parse(_movies.first['url']!), forwarded),
        isFalse);
    expect(SeedHub.allowsNavigation(selected, forwarded), isTrue);
    expect(SeedHub.matchesPage(selected, forwarded), isTrue);
    expect(SeedHub.matchesPage(selected, selected), isTrue);
    expect(
        SeedHub.matchesPage(
            SeedHub.search('TV'), SeedHub.search('TV', page: 2)),
        isFalse);
    for (final url in [
      'https://sidhub.cc/link_start/?seed_id=100002',
      'https://seedog.cc/link_start/?seed_id=100002',
      'https://seedog.cc/link_start/?redirect_to=bt_id_100001',
      'https://seedog.cc/link_start/?seed_id=100001&redirect_to=pan_id_1',
      'https://seedog.cc/other/?seed_id=100001',
      'https://seedog.cc.evil.invalid/link_start/?seed_id=100001',
      'https://user@seedog.cc/link_start/?seed_id=100001',
      'https://seedog.cc:444/link_start/?seed_id=100001',
      'http://seedog.cc/link_start/?seed_id=100001',
      fixtureLink.url,
    ]) {
      expect(SeedHub.matchesPage(selected, Uri.parse(url)), isFalse,
          reason: url);
      expect(SeedHub.allowsNavigation(selected, Uri.parse(url)), isFalse);
    }
  });

  test('同一条磁力的多种写法只解析一次，冲突或不合法时不代选', () {
    MagnetLink? parse(List<String> values) =>
        SeedHub.relayMagnet({'state': 'copy', 'candidates': values});
    final link = fixtureLink.url;
    expect(parse([link, '$link&dn=TV', link.toUpperCase()])?.url, link);
    expect(parse([link, 'magnet:?xt=urn:btih:${'a' * 40}']), isNull);
    expect(parse([link, 'magnet:?xt=invalid']), isNull);
    expect(parse([]), isNull);
    expect(SeedHub.relayMagnet({'state': 'magnet', 'link': link})?.url, link);
  });

  test('磁力版本只保留站内磁力中转或 BTIH，按大小、清晰度、时间筛选排序', () {
    final releases = SeedRelease.read([..._versions, ..._versions]);
    expect(releases, hasLength(3));
    expect(releases.map((r) => r.quality), [1080, 2160, 720]);
    expect(mediaSize(releases.first.bytes), '30.97 GB');
    expect(SeedRelease.filter(releases, quality: 720).single, releases.last);
    expect(SeedRelease.filter(releases, size: SizeFilter.medium).single,
        releases[1]);
    expect(SeedRelease.filter(releases, size: SizeFilter.large).single,
        releases.first);
    expect(SeedRelease.filter(releases, sort: MagnetSort.quality).first,
        releases[1]);
    expect(
        SeedRelease.filter(releases, descending: false).first, releases.last);
    final now = DateTime(2026, 12, 28);
    expect(
        SeedRelease.filter(releases, sort: MagnetSort.updated, today: now)
            .first,
        releases.last);
    expect(SeedRelease.filter(releases, update: UpdateFilter.year, today: now),
        [releases.first, releases.last]);
    expect(
        SeedRelease.read([
          {'url': fixtureLink.url, 'name': '样片'},
          {'url': '${fixtureLink.url}&dn=other', 'name': '相同磁力'},
        ]),
        hasLength(1));
  });

  test('站点读取取消后旧请求结束，不允许切换为外部网页或下载器', () async {
    final session = SeedSession();
    final first = session.read(SeedHub.search('作品'));
    final next = session.read(SeedHub.search('新作品'));
    expect(await first, isNull);
    session.finish({'state': 'results', 'rows': []});
    expect((await next)?['state'], 'results');
    expect(
        () => session.read(Uri.parse(fixtureLink.url)), throwsFormatException);
    session.dispose();
  });

  test('版本日期跨年时按最近的过去日期筛选，忽略不可能的月日', () {
    final now = DateTime(2026, 1, 6);
    DateTime? parse(String text) =>
        SeedRelease(name: '样例', updated: text).date(now);
    expect(parse('12月'), DateTime(2025, 12));
    expect(parse('1月21日'), DateTime(2025, 1, 21));
    expect(parse('1月1日'), DateTime(2026, 1));
    expect(parse('2月31日'), isNull);
    expect(parse('13月'), isNull);
  });

  Future<MagnetFixture> pumpPage(WidgetTester tester,
      {Size size = const Size(1260, 860), SeedRead? read}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    final fixture = MagnetFixture();
    await fixture.initialize();
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: Scaffold(
            body: ResourceSearchPage(
                artwork: SeedArtwork(readImage: (_) async => null),
                controller: fixture.controller,
                transfers: fixture.transfers,
                read: read ?? _read))));
    await tester.pumpAndSettle();
    return fixture;
  }

  Future<void> search(WidgetTester tester, String text) async {
    await tester.enterText(find.byType(TextField).first, text);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
  }

  testWidgets('三条磁力按大小显示，仅解析选中的 seed_id，预览前不创建任务', (tester) async {
    final requested = <Uri>[];
    final f = await pumpPage(tester, read: (uri) async {
      if (SeedHub.page(uri) == SeedPage.movie) {
        return {'state': 'releases', 'total': 3, 'rows': _seedRows};
      }
      if (SeedHub.page(uri) == SeedPage.relay) requested.add(uri);
      return _read(uri);
    });
    await search(tester, '样片');
    expect(find.text('磁力资源 · 3'), findsOneWidget);
    for (final size in ['254.42 GB', '159.45 GB', '257.08 GB']) {
      expect(find.text(size), findsOneWidget);
    }
    expect(requested, isEmpty);
    expect(f.api.previews, 0);
    await tester.tap(find.text('159.45 GB'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('解析并选择文件'));
    await tester.pumpAndSettle();
    expect(requested.single.queryParameters['seed_id'], '100002');
    expect(f.api.previews, 1);
    expect(f.api.submissions, 0);
    expect(find.text('样片.mkv'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    f.dispose();
  });

  testWidgets('读取失败、站点确实没有磁力和重试成功分别显示', (tester) async {
    var attempts = 0;
    final f = await pumpPage(tester, read: (uri) async {
      if (SeedHub.page(uri) != SeedPage.movie) return _read(uri);
      return switch (++attempts) {
        1 => null,
        2 => {
            'state': 'releases',
            'total': 3,
            'rows': [_versions.last]
          },
        3 => {'state': 'releases', 'total': 0, 'rows': const <Object>[]},
        _ => {'state': 'releases', 'total': 3, 'rows': _seedRows},
      };
    });
    Future<void> retry() async {
      await tester.tap(find.text('重新读取'));
      await tester.pumpAndSettle();
    }

    await search(tester, '样片');
    expect(find.textContaining('未读到磁力列表'), findsOneWidget);
    expect(find.text('磁力资源 · 0'), findsNothing);
    await retry();
    expect(find.textContaining('站点显示 3 条磁力资源'), findsOneWidget);
    expect(find.text('磁力资源 · 0'), findsNothing);
    await retry();
    expect(find.text('磁力资源 · 0'), findsOneWidget);
    expect(find.text('没有可用的磁力版本'), findsOneWidget);
    await retry();
    expect(find.text('磁力资源 · 3'), findsOneWidget);
    expect(f.api.previews, 0);
    f.dispose();
  });

  testWidgets('桌面搜索、选磁力、勾选文件、确认提交和完成入库', (tester) async {
    final reads = <Uri>[];
    final f = await pumpPage(tester, read: (uri) {
      reads.add(uri);
      return _read(uri);
    });
    expect(reads, isEmpty);
    await search(tester, '大都会');
    expect(reads.map(SeedHub.page), [SeedPage.search, SeedPage.movie]);
    expect(find.textContaining('4 部'), findsOneWidget);
    expect(find.text('30.97 GB'), findsOneWidget);
    expect(find.text('网盘分享'), findsNothing);
    expect(find.text('/电影/经典'), findsOneWidget);
    await tester.tap(find.text('4K HDR 样片'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('解析并选择文件'));
    await tester.pumpAndSettle();
    expect(reads.last.queryParameters['redirect_to'], 'bt_id_2');
    expect(f.api.previews, 1);
    expect(f.api.submissions, 0);
    expect(find.text('样片.mkv'), findsOneWidget);
    await tester.tap(find.text('样片.srt'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认转存'));
    await tester.pumpAndSettle();
    expect(f.api.submissions, 1);
    expect(f.api.selected, {8});
    expect(f.api.destination, 'dest');
    expect(f.transfers.jobs.single.stage, MagnetStage.queued);
    await tester.tap(find.text('转存任务'));
    await tester.pumpAndSettle();
    expect(find.textContaining('等待下载'), findsOneWidget);
    f.api
      ..remote = MagnetRemoteState.completed
      ..visible = true;
    await tester.tap(find.text('刷新'));
    await tester.pumpAndSettle();
    expect(f.scans, ['fixture']);
    expect(find.textContaining('媒体库已更新'), findsOneWidget);
    expect(tester.takeException(), isNull);
    f.dispose();
  });

  testWidgets('手动磁力不上送到站点，取消预览不创建任务，关闭站点后仍能使用', (tester) async {
    var reads = 0;
    final f = await pumpPage(tester, read: (uri) {
      reads++;
      return _read(uri);
    });
    await search(tester, 'https://pan.quark.cn/s/test');
    expect(f.api.previews, 0);
    await tester.tap(find.byTooltip('搜索设置'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(CheckedPopupMenuItem<String>));
    await tester.pumpAndSettle();
    expect(f.settings.values[SettingBoxKey.resourceSearchEnabled], isFalse);
    await search(tester, '大都会');
    await search(tester, fixtureLink.url);
    expect(reads, 0);
    await tester.tap(find.text('解析并选择文件'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消全选'));
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, '确认转存'))
            .onPressed,
        isNull);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(f.api.submissions, 0);
    expect(f.transfers.jobs, isEmpty);
    f.dispose();
  });

  testWidgets('窄窗口和小高度显示搜索结果、详情切换和版本筛选', (tester) async {
    final f = await pumpPage(tester, size: const Size(430, 590));
    await search(tester, '大都会');
    await tester.tap(find.text('1927'));
    await tester.pumpAndSettle();
    expect(find.text('返回搜索结果'), findsOneWidget);
    await tester.tap(find.byTooltip('筛选版本'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('小于 5 GB'));
    await tester.tap(find.text('应用筛选'));
    await tester.pumpAndSettle();
    expect(find.text('4.26 GB'), findsOneWidget);
    expect(find.text('30.97 GB'), findsNothing);
    await tester.tap(find.text('返回搜索结果'));
    await tester.pumpAndSettle();
    expect(find.text('1927'), findsOneWidget);
    expect(tester.takeException(), isNull);
    f.dispose();
  });

  testWidgets('快速切换搜索不会让旧结果覆盖新作品', (tester) async {
    final delayed = Completer<Map<String, Object?>?>();
    final f = await pumpPage(tester,
        read: (uri) =>
            uri.pathSegments.contains('旧查询') ? delayed.future : _read(uri));
    await tester.enterText(find.byType(TextField), '旧查询');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    await search(tester, '大都会');
    delayed.complete({'state': 'results', 'rows': []});
    await tester.pumpAndSettle();
    expect(find.text('30.97 GB'), findsOneWidget);
    f.dispose();
  });

  testWidgets('使用现有网盘目录选择器更改本次目标，不改变分享默认目录', (tester) async {
    final f = await pumpPage(tester);
    await search(tester, fixtureLink.url);
    await tester.tap(find.text('更改目录'));
    await tester.pumpAndSettle();
    expect(find.text('选择磁力转存目录'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('select-chosen')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('confirm-cloud-directories')));
    await tester.pumpAndSettle();
    expect(find.text('/本次目录'), findsOneWidget);
    await tester.tap(find.text('完成后自动入库'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('解析并选择文件'));
    await tester.pumpAndSettle();
    expect(find.textContaining('/本次目录'), findsWidgets);
    await tester.tap(find.text('确认转存'));
    await tester.pumpAndSettle();
    expect(f.api.destination, 'chosen');
    expect(f.transfers.jobs.single.autoIndex, isFalse);
    expect(f.transfers.directoryFor(fixtureSource, MediaLibraryCategory.movie),
        fixtureDirectory);
    expect((await f.sources.getById('fixture'))!.defaultTransferDirectory,
        fixtureDirectory);
    f.dispose();
  });

  testWidgets('中转页返回分享地址时不会向夸克提交或解析', (tester) async {
    final f = await pumpPage(tester, read: (uri) async {
      if (SeedHub.page(uri) == SeedPage.relay) {
        return {'state': 'magnet', 'link': 'https://pan.quark.cn/s/ignored'};
      }
      return _read(uri);
    });
    await search(tester, '大都会');
    await tester.tap(find.text('解析并选择文件'));
    await tester.pumpAndSettle();
    expect(find.textContaining('未获得有效磁力链接'), findsOneWidget);
    expect(f.api.previews, 0);
    expect(f.api.submissions, 0);
    f.dispose();
  });

  testWidgets('提交超时后重新选择必须先核实上次任务，保留原勾选', (tester) async {
    final f = await pumpPage(tester);
    f.api.submitError = const CloudDriveException(CloudDriveErrorType.timeout);
    await f.submit(selection: {8});
    f.api.submitError = null;
    await tester.tap(find.text('转存任务'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('重新选择'));
    await tester.pumpAndSettle();
    expect(find.textContaining('已选 1 / 2'), findsOneWidget);
    expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, '确认转存'))
            .onPressed,
        isNull);
    await tester.tap(find.text('我已在夸克核对，上次没有创建任务'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认转存'));
    await tester.pumpAndSettle();
    expect(f.api.selected, {8});
    expect(f.api.submissions, 2);
    expect(f.transfers.jobs.single.stage, MagnetStage.queued);
    f.dispose();
  });
}

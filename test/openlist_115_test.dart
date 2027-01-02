import 'package:dio/dio.dart';
import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/features/cloud/presentation/openlist_playback_dialog.dart';
import 'package:kanyingyin/features/library/application/media_library_category.dart';
import 'package:kanyingyin/features/resource_search/magnet_transfers.dart';
import 'package:kanyingyin/features/resource_search/seed_artwork.dart';
import 'package:kanyingyin/modules/cloud/cloud_source.dart';
import 'package:kanyingyin/pages/cloud/openlist_directory_picker.dart';
import 'package:kanyingyin/pages/cloud/openlist_source_editor.dart';
import 'package:kanyingyin/pages/cloud/p115/p115_source_editor.dart';
import 'package:kanyingyin/pages/cloud/resource_search/resource_search_page.dart';
import 'package:kanyingyin/providers/cloud_library_controller.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resources_controller.dart';
import 'package:kanyingyin/repositories/cloud_hidden_video_repository.dart';
import 'package:kanyingyin/repositories/cloud_media_index_repository.dart';
import 'package:kanyingyin/repositories/cloud_media_tag_repository.dart';
import 'package:kanyingyin/services/cloud/cloud_source_badge.dart';
import 'package:kanyingyin/services/cloud/cloud_playback_resolver.dart';
import 'package:kanyingyin/services/cloud/cloud_provider_registry.dart';
import 'package:kanyingyin/services/cloud/core/cloud_core.dart';
import 'package:kanyingyin/services/cloud/openlist/openlist_client.dart';

import 'support/magnet_fixture.dart';

const _source = CloudSource(
    id: 'local',
    type: CloudSourceType.openList,
    name: '115 · OpenList',
    baseUrl: OpenListAddress.local,
    rootPaths: ['/剧集']);
const _folder = CloudRemoteRef(id: '/115/电影', path: '/115/电影');
const _server = CloudSource(
    id: 'server',
    type: CloudSourceType.openList,
    name: '家庭服务器',
    baseUrl: 'https://mount.example.org',
    rootPaths: ['/剧集']);
const _target = CloudPlaybackTarget(
    sourceId: 'server',
    stableId: 'original',
    remotePath: '/115/电影/原画.mkv',
    title: '原画');
const _size = (137 << 30) + 512;

class _LocalApi extends Interceptor {
  final requests = <RequestOptions>[];
  var tools = ['115 Open'];
  var provider = '115 Open';
  var permission = 12;
  var writable = true;
  var state = 1;
  var addCode = 200;
  var queryCode = 200;
  var taskPath = _folder.path;
  var url = 'http://edge.115cdn.com/original';
  var files = ['已有.mkv'];
  var setup = false;
  var showNewFolderOnRefresh = false;
  var pack = false;
  var code = 200;
  int? directoryCode;
  int get submissions => requests
      .where((e) => e.uri.path.endsWith('/add_offline_download'))
      .length;

  OpenListClient client(CloudSource source, CloudCredentialStore store) =>
      OpenListClient(
          source: source,
          credentialStore: store,
          dio: Dio()..interceptors.add(this));

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    requests.add(options);
    final path = options.uri.path;
    final body = options.data;
    final task = {
      'id': 'task-1',
      'name': 'download ${fixtureLink.url} to ($taskPath)',
      'state': state,
      'progress': 55.5,
      'total_bytes': _size
    };
    final Object data = switch (path) {
      '/api/auth/login' => {'token': 'test-session'},
      '/api/public/offline_download_tools' => tools,
      '/api/me' => {'id': 1, 'permission': permission, 'base_path': '/'},
      '/api/fs/get' => {
          'provider': provider,
          'name': '电影',
          'is_dir': body['path'] == _folder.path,
          'raw_url': url,
          'header': {
            'Authorization': 'private-header',
            'User-Agent': 'wrong-UA'
          }
        },
      '/api/fs/list'
          when showNewFolderOnRefresh &&
              body['path'] == '/115' &&
              body['refresh'] == true =>
        {
          'total': 3,
          'content': [
            {'name': '电影', 'is_dir': true},
            {'name': '大的', 'is_dir': true, 'size': 0},
            {'name': '海报.jpg', 'is_dir': false},
          ],
        },
      '/api/fs/list' when setup => {
          'total': 1,
          'content': [
            {'name': body['path'] == '/' ? '115' : '电影', 'is_dir': true}
          ]
        },
      '/api/fs/list' when pack && body['path'] == _folder.path => {
          'total': 2,
          'write': true,
          'content': [
            {'name': '已有.mkv', 'size': _size, 'is_dir': false},
            {'name': '整包', 'is_dir': true}
          ]
        },
      '/api/fs/list' => {
          'total': files.length,
          'write': writable,
          'provider': 'unknown',
          'content': files.isEmpty
              ? null
              : [
                  for (final name in files)
                    {'name': name, 'size': _size, 'is_dir': false}
                ]
        },
      '/api/fs/add_offline_download' => {
          'tasks': [task]
        },
      '/api/task/offline_download/info' => task,
      '/api/task/offline_download/undone' => <Object>[],
      _ => throw StateError('意外请求 $path'),
    };
    handler.resolve(
        Response<Object?>(requestOptions: options, statusCode: 200, data: {
      'code': switch (path) {
        '/api/fs/add_offline_download' => addCode,
        '/api/task/offline_download/undone' => queryCode,
        '/api/fs/get' => directoryCode ?? code,
        _ => code,
      },
      'data': data
    }));
  }
}

void main() {
  late MagnetFixture f;
  late _LocalApi remote;
  MagnetTransfers create() => MagnetTransfers(
      settings: f.settings,
      sources: f.sources,
      credentials: f.credentials,
      refreshSource: (id) async => f.scans.add(id),
      openListFactory: remote.client);

  setUp(() async {
    f = MagnetFixture();
    remote = _LocalApi();
    await f.sources.save(_source);
    await f.credentials
        .write(_source.id, const CloudCredential(token: 'local-fixture'));
    f.transfers = create();
  });
  tearDown(() => f.dispose());

  Future<MagnetJob> submit({MagnetJob? retry, bool auto = true}) =>
      f.transfers.submit115(
          source: _source,
          directory: _folder,
          link: fixtureLink,
          title: '测试影片',
          autoIndex: auto,
          retry: retry);

  testWidgets('手动刷新挂载目录显示新建空文件夹，失败保留勾选且重试仍请求最新列表', (tester) async {
    remote.setup = true;
    remote.showNewFolderOnRefresh = true;
    final controller = CloudLibraryController(
        repository: f.sources,
        credentialStore: f.credentials,
        clientFactory: (source, store, _) => remote.client(source, store));
    addTearDown(controller.dispose);
    await tester.pumpWidget(MaterialApp(
        home: OpenListDirectoryPickerPage(
            source: _source.copyWith(rootPaths: []), controller: controller)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('115'));
    await tester.pumpAndSettle();
    expect(find.text('大的'), findsNothing);
    expect(remote.requests.every((r) => r.data['refresh'] == false), isTrue);
    final movie = find.byKey(const ValueKey('select-/115/电影'));
    await tester.tap(movie);
    await tester.pumpAndSettle();
    remote.code = 403;
    await tester.tap(find.byTooltip('刷新当前目录'));
    await tester.pumpAndSettle();
    expect(find.textContaining('无权刷新此目录'), findsOneWidget);
    expect(tester.widget<Checkbox>(movie).value, isTrue);
    remote.code = 200;
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('大的'), findsOneWidget);
    expect(find.text('海报.jpg'), findsNothing);
    expect(tester.widget<Checkbox>(movie).value, isTrue);
    expect(
        remote.requests
            .where((r) => r.data['refresh'] == true)
            .map((r) => r.data['path']),
        ['/115', '/115']);
    expect(f.scans, isEmpty);
    await tester.tap(find.byKey(const ValueKey('select-/115/大的')));
    await tester.pumpAndSettle();
    expect(find.text('已选 2 个'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('服务器需可查任务，拒绝时不提交，整包恢复后只刷新原连接的目标目录', () async {
    await f.sources.save(_server);
    await f.credentials.write(
        _server.id,
        CloudCredential(
            openListEndpoint: _server.baseUrl, token: 'server-fixture'));
    await f.controller.load();
    expect(f.controller.isMagnetSourceUsable(_server), isTrue);
    final updated = <(String, CloudRemoteRef)>[];
    f.transfers.dispose();
    f.transfers = MagnetTransfers(
        settings: f.settings,
        sources: f.sources,
        credentials: f.credentials,
        refreshSource: (id) async => f.scans.add(id),
        refreshDirectory: (id, folder) async => updated.add((id, folder)),
        openListFactory: remote.client);
    Future<MagnetJob> send() => f.transfers.submit115(
        source: _server,
        directory: _folder,
        link: fixtureLink,
        title: '测试',
        autoIndex: true);
    await f.transfers.checkOpenList115(_server, _folder);
    remote.queryCode = 403;
    final denied = await send();
    expect(denied.stage, MagnetStage.failed);
    expect(denied.notice, contains('任务查询'));
    expect(remote.submissions, 0);
    remote.queryCode = 200;
    final job = await send();
    expect(job.stage, MagnetStage.queued);
    expect(MagnetJob.restore(job.toJson()).providerLabel, '115 · 服务器 OpenList');
    final queries =
        remote.requests.where((r) => r.uri.path.endsWith('/undone'));
    expect(queries, hasLength(3));
    expect(
        queries.every((r) =>
            r.method == 'GET' &&
            r.headers['Authorization'] == 'server-fixture'),
        isTrue);
    expect(remote.requests.every((r) => r.uri.host == 'mount.example.org'),
        isTrue);
    remote.state = 2;
    remote.files.add('新影片.mkv');
    await f.transfers.refresh(job);
    expect(job.stage, MagnetStage.indexed);
    expect(updated, [(_server.id, _folder)]);
    expect(f.scans, isEmpty);
    expect((await f.sources.getById(_server.id))!.openList115Roots,
        [_folder.path]);
    expect((await f.sources.getById(_source.id))!.rootPaths, ['/剧集']);
    expect(f.settings.values.toString(), isNot(contains('server-fixture')));
    expect(f.settings.values.toString(), isNot(contains('mount.example.org')));
  });

  test('两端目录各自保存，旧任务不会改投更换后的服务器，禁止远端明文连接', () async {
    await f.sources.save(_server);
    const category = MediaLibraryCategory.movie;
    const other = CloudRemoteRef(id: '/影视', path: '/影视');
    await f.transfers.remember(_source, category, _folder);
    await f.transfers.remember(_server, category, other);
    expect(f.transfers.directoryFor(_server, category), other);
    expect(f.transfers.directoryFor(_source, category), _folder);
    final job = await f.transfers.submit115(
        source: _server,
        directory: _folder,
        link: fixtureLink,
        title: '测试',
        autoIndex: true);
    expect(job.stage, MagnetStage.queued);
    final changed = _server.copyWith(baseUrl: 'https://new.example.org');
    await f.sources.save(changed);
    expect(f.transfers.directoryFor(changed, category), isNull);
    remote.requests.clear();
    await f.transfers.refresh(job);
    expect(job.notice, contains('来源已变更'));
    await expectLater(
        f.transfers.submit115(
            source: _server.copyWith(baseUrl: 'http://mount.example.org'),
            directory: _folder,
            link: fixtureLink,
            title: '测试',
            autoIndex: true),
        throwsA(isA<CloudDriveException>()));
    expect(remote.requests, isEmpty);
  });

  for (final host in [
    '115cdn.net',
    'cdnfhnfile.115cdn.net',
    'cdnfhnfdfs.115cdn.net',
    'cdnfhn302.115cdn.net',
  ]) {
    test('本机和服务器 OpenList 均支持 $host 原画直链与分段读取', () async {
      remote.url = 'https://$host/original.mkv?part=1';
      for (final source in [_source, _server]) {
        final client = remote.client(source, f.credentials);
        addTearDown(client.close);
        final resource = await client.resolvePlayback(_target.remotePath);
        expect(resource.uri, Uri.parse(remote.url));
        expect(resource.headers.keys, ['User-Agent']);
        final reader = CloudProviderRegistry().createRangeReader(
            source: source,
            resource: resource,
            refreshResource: () async => resource,
            credentialStore: f.credentials);
        expect(reader, isA<SignedUrlRangeRemoteReader>());
        expect((reader as SignedUrlRangeRemoteReader).requireRanges,
            source == _server);
        await reader.close();
      }
    });
  }

  test('回环隧道使用服务器线路确认和分段保护，未标记的同地址仍是本机', () async {
    final local = _server.copyWith(baseUrl: 'http://127.0.0.1:19333');
    final tunnel = local.copyWith(openListViaTunnel: true);
    expect(
        CloudSource.fromJson(local.toJson()).connection, CloudConnection.local);
    await f.sources.save(tunnel);
    final saved = (await f.sources.getById(tunnel.id))!;
    expect(saved, tunnel);
    expect(saved.connection, CloudConnection.server);
    expect(saved.copyWith(baseUrl: OpenListAddress.local).openListViaTunnel,
        isFalse);
    remote.url = 'https://cdnfhnfile.115cdn.net/movie.mkv?sign=private';
    final client = remote.client(saved, f.credentials);
    addTearDown(client.close);
    final resource = await client.resolvePlayback(_target.remotePath);
    final reader = CloudProviderRegistry().createRangeReader(
        source: saved,
        resource: resource,
        refreshResource: () async => resource,
        credentialStore: f.credentials);
    addTearDown(reader.close);
    expect((reader as SignedUrlRangeRemoteReader).requireRanges, isTrue);
    final routes = <OpenListPlaybackRoute>[];
    final resolver = CloudPlaybackResolver(
        sourceRepository: f.sources,
        credentialStore: f.credentials,
        clientFactory: (source, store, _) => remote.client(source, store),
        confirmOpenListRoute: (_, __, route) async {
          routes.add(route);
          return false;
        });
    await expectLater(
        resolver.resolve(_target), throwsA(isA<CloudPlaybackCancelled>()));
    expect(routes, [OpenListPlaybackRoute.direct]);
  });

  testWidgets('编辑已有回环来源可以开启和关闭隧道，保留来源与目录', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1100, 980);
    addTearDown(tester.view.reset);
    final controller = CloudLibraryController(
        repository: f.sources,
        credentialStore: f.credentials,
        clientFactory: (source, store, _) => remote.client(source, store));
    addTearDown(controller.dispose);
    for (final enabled in [true, false]) {
      final current = (await f.sources.getById(_source.id))!;
      await tester.pumpWidget(MaterialApp(
          home: OpenListSourceEditorPage(
              key: ValueKey(enabled),
              source: current,
              controller: controller,
              ping: (_) async => true)));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('openlist-via-tunnel')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      final saved = (await f.sources.getById(_source.id))!;
      expect(saved.openListViaTunnel, enabled);
      expect(saved.rootPaths, _source.rootPaths);
      expect(saved.baseUrl, _source.baseUrl);
    }
  });

  test('服务器原画只认可信直链或同源代理，线路选择取消后不读取视频', () async {
    await f.sources.save(_server);
    final client = remote.client(_server, f.credentials);
    addTearDown(client.close);
    final direct = await client.resolvePlayback(_target.remotePath);
    expect(direct.headers.keys, ['User-Agent']);
    expect(direct.uri.scheme, 'https');
    expect(direct.transport, CloudPlaybackTransport.rangeRelay);
    final routes = <OpenListPlaybackRoute>[];
    final resolver = CloudPlaybackResolver(
        sourceRepository: f.sources,
        credentialStore: f.credentials,
        clientFactory: (source, store, _) => remote.client(source, store),
        confirmOpenListRoute: (source, target, route) async {
          routes.add(route);
          return false;
        });
    await expectLater(
        resolver.resolve(_target), throwsA(isA<CloudPlaybackCancelled>()));
    remote.url = '${_server.baseUrl}/p/video.mkv?sign=example';
    final proxy = await client.resolvePlayback(_target.remotePath);
    expect(proxy.headers, isEmpty);
    final reader = CloudProviderRegistry().createRangeReader(
        source: _server,
        resource: proxy,
        refreshResource: () async => proxy,
        credentialStore: f.credentials);
    expect((reader as SignedUrlRangeRemoteReader).requireRanges, isTrue);
    await reader.close();
    await expectLater(
        resolver.resolve(_target), throwsA(isA<CloudPlaybackCancelled>()));
    expect(routes, [OpenListPlaybackRoute.direct, OpenListPlaybackRoute.proxy]);
    for (final address in [
      'http://mount.example.org/p/movie',
      'https://other.example.org/p/movie',
      '${_server.baseUrl}/api/fs/get',
      'https://115cdn.com.example.org/video',
      '${_server.baseUrl}/p/path%2Ffile'
    ]) {
      remote.url = address;
      await expectLater(client.resolvePlayback(_target.remotePath),
          throwsA(isA<CloudDriveException>()));
    }
  });

  testWidgets('资源搜索切换本机与服务器会带出各自的保存目录，取消确认不会创建任务', (tester) async {
    await f.sources.save(_server);
    const folder = CloudRemoteRef(id: '/本机电影', path: '/本机电影');
    await f.transfers.remember(_source, MediaLibraryCategory.movie, folder);
    await f.transfers.remember(_server, MediaLibraryCategory.movie, _folder);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ResourceSearchPage(
                artwork: SeedArtwork(readImage: (_) async => null),
                controller: f.controller,
                transfers: f.transfers,
                read: (_) async => throw StateError('手动磁力不访问站点')))));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, fixtureLink.url);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(find.text('/本机电影'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('magnet-connection')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('服务器 OpenList · 家庭服务器').last);
    await tester.pumpAndSettle();
    expect(find.text('/本机电影'), findsNothing);
    expect(find.text(_folder.path), findsOneWidget);
    expect(remote.requests, isEmpty);
    await tester.tap(find.text('检查 115 云下载'));
    await tester.pumpAndSettle();
    expect(find.textContaining('服务器 OpenList · 家庭服务器  ›  /115/电影'),
        findsOneWidget);
    expect(remote.requests.every((r) => r.uri.host == 'mount.example.org'),
        isTrue);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(remote.submissions, 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('服务器线路只开放实际返回的一项，中转前提醒大文件带宽', (tester) async {
    bool? accepted;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Builder(
                builder: (context) => TextButton(
                    onPressed: () async {
                      accepted = await confirmServerPlayback(context, _server,
                          _target, OpenListPlaybackRoute.proxy, null);
                    },
                    child: const Text('播放'))))));
    await tester.tap(find.text('播放'));
    await tester.pumpAndSettle();
    expect(find.text('服务器直链'), findsOneWidget);
    expect(find.text('服务器中转'), findsOneWidget);
    expect(find.textContaining('111 Mbps'), findsOneWidget);
    expect(find.text('使用直链播放'), findsNothing);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(accepted, isFalse);
    await tester.tap(find.text('播放'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('使用中转播放'));
    await tester.pumpAndSettle();
    expect(accepted, isTrue);
  });

  testWidgets('115 的服务器入口禁止回环或 HTTP，复用已保存连接只追加媒体目录', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1100, 880);
    addTearDown(tester.view.reset);
    await f.sources.save(_server);
    remote.setup = true;
    final controller = CloudLibraryController(
        repository: f.sources,
        credentialStore: f.credentials,
        clientFactory: (source, store, _) => remote.client(source, store));
    addTearDown(controller.dispose);
    await tester.pumpWidget(MaterialApp(
        home: P115SourceEditorPage(
            controller: controller,
            credentialStore: f.credentials,
            onRootSelectionChanged: (id) async => f.scans.add(id))));
    await tester.tap(find.text('通过服务器 OpenList 添加'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('重新检测本机服务'), findsNothing);
    final field = find.widgetWithText(TextFormField, '地址');
    for (final address in [
      OpenListAddress.local,
      'http://server.example.org'
    ]) {
      await tester.enterText(field, address);
      await tester.tap(find.text('测试连接'));
      await tester.pumpAndSettle();
      expect(
          find.textContaining(
              address == OpenListAddress.local ? '本机地址请从' : '需要 HTTPS'),
          findsOneWidget);
    }
    expect(remote.requests, isEmpty);
    await tester.tap(find.byKey(const ValueKey('openlist-reuse')));
    await tester.pumpAndSettle();
    expect(find.textContaining('使用已有连接 · 115 · OpenList'), findsNothing);
    await tester.tap(find.textContaining('使用已有连接 · 家庭服务器').last);
    await tester.pumpAndSettle();
    expect(field, findsNothing);
    await tester.tap(find.text('选择扫描目录'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('115').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('select-/115/电影')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(f.scans, [_server.id]);
    final saved = (await f.sources.getById(_server.id))!;
    expect(saved.rootPaths, ['/剧集', '/115/电影']);
    expect(saved.openList115Roots, ['/115/电影']);
    expect(saved.badgeForPath('/剧集/a.mkv'), 'OpenList');
    expect(saved.badgeForPath('/115/电影/a.mkv'), '115');
    expect(await f.sources.getAll(), hasLength(2));
  });

  test('混合连接手动刷新和失败重试只向选中的挂载请求最新列表', () async {
    final source = _source.copyWith(
        rootPaths: [_folder.path, '/其他'], openList115Roots: [_folder.path]);
    await f.sources.save(source);
    final controller = CloudResourcesController(
      repository: f.sources,
      credentialStore: f.credentials,
      mediaIndexRepository:
          CloudMediaIndexRepository(storage: MemoryCloudMediaIndexStorage()),
      mediaTagRepository:
          CloudMediaTagRepository(storage: MemoryCloudMediaTagStorage()),
      hiddenVideoRepository:
          CloudHiddenVideoRepository(storage: MemoryCloudHiddenVideoStorage()),
      providerRegistry: CloudProviderRegistry(clientFactories: {
        CloudSourceType.openList: (s, store, _) => remote.client(s, store),
      }),
    )..enableUnifiedSources();
    addTearDown(controller.dispose);
    await controller.ensureLoaded(startScan: false);
    expect(await controller.refreshWithResult(provider: '夸克'), isNull);
    expect(remote.requests, isEmpty);
    remote.code = 500;
    await controller.refreshWithResult(provider: '115');
    expect(controller.errorMessage, isNotNull);
    expect(controller.unavailable, isFalse);
    remote.code = 200;
    await controller.retry();
    expect(controller.errorMessage, isNull);
    expect(controller.entries.single.remotePath, '${_folder.path}/已有.mkv');
    expect(remote.requests, hasLength(2));
    for (final request in remote.requests) {
      expect(request.uri.path, '/api/fs/list');
      expect(request.data, containsPair('path', _folder.path));
      expect(request.data, containsPair('refresh', true));
    }
  });

  test('升级后按目录核对本机挂载，只请求一次目录提供方并随挂载变化更新标签', () async {
    final source = _source.copyWith(rootPaths: [_folder.path]);
    await f.sources.save(source);
    remote.files = ['电影甲.mkv', '电影乙.mkv', '电影丙.mkv'];
    final controller = CloudResourcesController(
      repository: f.sources,
      credentialStore: f.credentials,
      mediaIndexRepository:
          CloudMediaIndexRepository(storage: MemoryCloudMediaIndexStorage()),
      mediaTagRepository:
          CloudMediaTagRepository(storage: MemoryCloudMediaTagStorage()),
      hiddenVideoRepository:
          CloudHiddenVideoRepository(storage: MemoryCloudHiddenVideoStorage()),
      providerRegistry: CloudProviderRegistry(clientFactories: {
        CloudSourceType.openList: (source, store, _) =>
            remote.client(source, store),
      }),
    )..enableUnifiedSources();
    addTearDown(controller.dispose);
    await controller.ensureLoaded();
    await controller.scanCompletion;
    expect(controller.errorMessage, isNull);
    expect(controller.entries, hasLength(3));
    expect(controller.selectedSource!.providerBadges, {'115'});
    expect(
        (await f.sources.getById(source.id))!.openList115Roots, [_folder.path]);
    expect(remote.requests.where((r) => r.uri.path == '/api/fs/get'),
        hasLength(1));
    expect(controller.mediaLibrarySnapshot.series.map((s) => s.sourceBadge),
        everyElement('115'));
    remote.directoryCode = 429;
    remote.files = ['电影甲.mkv', '电影乙.mkv'];
    await controller.refresh();
    expect(controller.errorMessage, contains('请求受限'));
    expect(controller.unavailable, isFalse);
    expect(controller.entries, hasLength(2));
    expect(controller.selectedSource!.providerBadges, {'115'});
    expect(remote.requests.where((r) => r.uri.path == '/api/fs/get'),
        hasLength(2));
    remote.directoryCode = null;
    remote.provider = 'Other';
    await controller.refresh();
    expect(controller.selectedSource!.providerBadges, {'OpenList'});
    expect((await f.sources.getById(source.id))!.openList115Roots, isEmpty);
    expect(controller.mediaLibrarySnapshot.series.map((s) => s.sourceBadge),
        everyElement('OpenList'));
  });

  test('仅回环地址允许账号登录，不能携带登录信息跟随跳转或发给新地址', () async {
    const account =
        CloudCredential(username: 'demo', password: 'test-password');
    for (final host in ['localhost', '127.0.0.1', '[::1]']) {
      final client = remote.client(
          _source.copyWith(baseUrl: 'http://$host:5244/'), f.credentials);
      await client.ensureAuthenticated(credential: account);
      remote.files = [];
      expect(await client.listDirectory('/'), isEmpty);
      expect(remote.requests.last.headers['Authorization'], 'test-session');
      expect(
          remote.requests.last.uri.host, host == '[::1]' ? '::1' : '127.0.0.1');
      expect(remote.requests.every((r) => !r.followRedirects), isTrue);
      await client.close();
    }
    remote.requests.clear();
    for (final host in [
      'localhost.example.org',
      '127.0.0.1.example.org',
      '192.168.1.100',
      '0.0.0.0'
    ]) {
      final client = remote.client(
          _source.copyWith(baseUrl: 'http://$host:5244'), f.credentials);
      await expectLater(client.ensureAuthenticated(credential: account),
          throwsA(isA<CloudDriveException>()));
      await expectLater(client.listDirectory('/', password: 'directory'),
          throwsA(isA<CloudDriveException>()));
      await client.close();
    }
    for (final invalid in [
      'http://localhost@remote.invalid',
      'http://127.0.0.1?key=x',
      'https://example.com/#secret',
      'http://%31%32%37.0.0.1',
      'http://127.0.0.1:99999'
    ]) {
      expect(() => OpenListAddress.normalize(invalid),
          throwsA(isA<CloudDriveException>()));
    }
    final other = remote.client(
        _source.copyWith(baseUrl: 'https://example.invalid'), f.credentials);
    await expectLater(
        other.listDirectory('/'), throwsA(isA<CloudDriveException>()));
    expect(remote.requests, isEmpty);
    await other.close();
  });

  test('挂载的 115 只把固定 UA 交给原画分段读取器，拒绝外站伪装', () async {
    final client = remote.client(_source, f.credentials);
    addTearDown(client.close);
    final resource = await client.resolvePlayback('/115/电影/样片.mkv');
    expect(resource.transport, CloudPlaybackTransport.rangeRelay);
    expect(resource.networkRoute, PlaybackNetworkRoute.direct);
    expect(resource.uri.scheme, 'https');
    expect(resource.headers,
        {'User-Agent': remote.requests.single.headers['User-Agent']});
    final reader = CloudProviderRegistry().createRangeReader(
        source: _source,
        resource: resource,
        refreshResource: () async => resource,
        credentialStore: f.credentials);
    expect(reader, isA<SignedUrlRangeRemoteReader>());
    await reader.close();
    remote.url = 'https://115cdn.com.example.org/file';
    await expectLater(
        client.resolvePlayback('/video'), throwsA(isA<CloudDriveException>()));
    remote.url = '${OpenListAddress.local}/p/115/movie.mkv';
    expect((await client.resolvePlayback('/video')).headers, isEmpty);
    remote.code = 429;
    await expectLater(
        client.listDirectory('/'),
        throwsA(isA<CloudDriveException>()
            .having((e) => e.type, '限流', CloudDriveErrorType.rateLimited)));
  });

  test('挂载与直连的电影、剧集、动漫目录隔离，切换端点后不会沿用', () async {
    await f.controller.load();
    expect(f.controller.isMagnetSourceUsable(_source), isTrue);
    final remoteSource = _source.copyWith(baseUrl: 'https://remote.invalid');
    expect(f.controller.isMagnetSourceUsable(remoteSource), isFalse);
    for (final category in MediaLibraryCategory.values) {
      final path = '/115/${category.label}';
      await f.transfers
          .remember(_source, category, CloudRemoteRef(id: path, path: path));
    }
    for (final category in MediaLibraryCategory.values) {
      expect(f.transfers.directoryFor(_source, category)?.path,
          '/115/${category.label}');
      expect(f.transfers.directoryFor(remoteSource, category), isNull);
    }
  });

  test('未启用、工具不匹配、没有写权限及非 115 目录均不创建任务', () async {
    Future<void> denied() async {
      await expectLater(f.transfers.checkOpenList115(_source, _folder),
          throwsA(isA<CloudDriveException>()));
      expect((await submit()).stage, MagnetStage.failed);
    }

    remote.tools = ['SimpleHttp'];
    await denied();
    remote.tools = ['115 Cloud'];
    await denied();
    remote.tools = ['115 Open'];
    remote.provider = 'Local';
    await denied();
    remote.provider = '115 Open';
    remote.permission = 8;
    await denied();
    remote.permission = 12;
    remote.writable = false;
    await denied();
    expect(remote.submissions, 0);
    expect(f.scans, isEmpty);
  });

  test('提交前再次检查，整包去重、恢复进度，旧文件和歧义结果不入库', () async {
    final job = await submit();
    expect(job.stage, MagnetStage.queued);
    expect(job.wholePackage, isTrue);
    await expectLater(submit(), throwsFormatException);
    expect(remote.submissions, 1);
    expect(remote.requests.last.data, {
      'urls': [fixtureLink.url],
      'path': _folder.path,
      'tool': '115 Open',
      'delete_policy': 'delete_never'
    });
    expect(f.settings.values.toString(), isNot(contains('local-fixture')));
    expect(f.settings.values.toString(), isNot(contains('已有.mkv')));
    f.transfers.dispose();
    f.transfers = create();
    final restored = f.transfers.jobs.single;
    await f.transfers.refresh(restored);
    expect(remote.requests.last.uri.queryParameters['tid'], 'task-1');
    expect(restored.percent, 55);
    expect(restored.stage, MagnetStage.running);
    remote.state = 2;
    await f.transfers.refresh(restored);
    expect(restored.stage, MagnetStage.checking);
    remote.files = ['已有.mkv', '其他.mkv', '新片.mkv'];
    await f.transfers.refresh(restored);
    expect(restored.stage, MagnetStage.paused);
    expect(f.scans, isEmpty);
    remote.files = ['已有.mkv', '新片.mkv'];
    await f.transfers.refresh(restored);
    expect(restored.stage, MagnetStage.indexed);
    expect(f.scans, [_source.id]);
    expect((await f.sources.getById(_source.id))!.rootPaths,
        contains(_folder.path));
    expect(remote.submissions, 1);
    expect(MagnetJob.restore(restored.toJson()).stage, MagnetStage.indexed);
  });

  test('拒绝或失败可手动重试，提交不自动重发，关闭入库后只核对文件', () async {
    remote.addCode = 401;
    final failed = await submit(auto: false);
    expect(failed.stage, MagnetStage.failed);
    expect(remote.submissions, 1);
    remote.addCode = 200;
    final again = await submit(auto: false, retry: failed);
    remote.state = 7;
    await f.transfers.refresh(again);
    expect(again.stage, MagnetStage.failed);
    final retry = await submit(auto: false, retry: again);
    remote.state = 2;
    remote.files.add('新片.mkv');
    await f.transfers.refresh(retry);
    expect(retry.stage, MagnetStage.saved);
    expect(f.scans, isEmpty);
    expect(remote.submissions, 3);
  });

  test('文件夹整包的总大小与视频均核对无误后才入库，遇到限流停止自动查询', () async {
    final job = await submit();
    remote.code = 429;
    await f.transfers.refresh(job);
    expect(job.stage, MagnetStage.paused);
    expect(job.notice, contains('过于频繁'));
    remote.code = 200;
    remote.pack = true;
    remote.state = 2;
    remote.files = ['宣传.txt'];
    await f.transfers.refresh(job);
    expect(f.scans, isEmpty);
    remote.files = ['影片.mkv'];
    await f.transfers.refresh(job);
    expect(job.stage, MagnetStage.indexed);
    expect(f.scans, [_source.id]);
  });

  test('任务路径不符或来源发生变化时不入库，不把旧任务发到新地址', () async {
    final job = await submit();
    remote.state = 2;
    remote.files.add('新片.mkv');
    remote.taskPath = '/别的主目录${_folder.path}';
    await f.transfers.refresh(job);
    expect(job.stage, MagnetStage.queued);
    await f.sources.save(_source.copyWith(baseUrl: 'http://127.0.0.1:5245'));
    remote.requests.clear();
    await f.transfers.refresh(job);
    expect(remote.requests, isEmpty);
    expect(f.scans, isEmpty);
  });

  testWidgets('添加 115 保留官方扫码，本机入口预填回环地址且不默认扫描整个网盘', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1100, 860);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
        home: P115SourceEditorPage(
            controller: f.controller, credentialStore: f.credentials)));
    expect(find.text('115 开放平台 AppID'), findsOneWidget);
    await tester.tap(find.text('通过本机 OpenList 添加'));
    await tester.pumpAndSettle();
    expect(find.text(OpenListAddress.local), findsOneWidget);
    expect(find.text('打开本机 OpenList'), findsOneWidget);
    expect(find.text('尚未选择'), findsOneWidget);
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('请先选择已挂载的 115 媒体目录'), findsOneWidget);
    expect(remote.requests, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('通过本机连接浏览并核对挂载，确认后保存来源且不重复登录', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1100, 860);
    addTearDown(tester.view.reset);
    remote.setup = true;
    final controller = CloudLibraryController(
        repository: f.sources,
        credentialStore: f.credentials,
        clientFactory: (source, store, _) => remote.client(source, store));
    addTearDown(controller.dispose);
    String? saved;
    await tester.pumpWidget(MaterialApp(
        home: Builder(
            builder: (context) => Scaffold(
                body: TextButton(
                    onPressed: () async {
                      saved = await Navigator.of(context).push<String>(
                          MaterialPageRoute(
                              builder: (_) => P115SourceEditorPage(
                                  controller: controller,
                                  credentialStore: f.credentials,
                                  onRootSelectionChanged: (id) async =>
                                      f.scans.add(id))));
                    },
                    child: const Text('打开'))))));
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('通过本机 OpenList 添加'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextFormField, '用户名'), 'test');
    await tester.enterText(
        find.widgetWithText(TextFormField, '密码'), 'local-test');
    await tester.tap(find.text('测试连接'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('选择扫描目录'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('115').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey<String>('select-/115/电影')));
    await tester.pumpAndSettle();
    expect(find.text('已选 1 个'), findsOneWidget);
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    remote.provider = 'Local';
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(f.scans, isEmpty);
    expect(await f.sources.getAll(), hasLength(1));
    remote.provider = '115 Open';
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(saved, isNotNull);
    expect(f.scans, [saved]);
    expect((await f.sources.getById(saved!))!.rootPaths, [_folder.path]);
    expect(remote.requests.where((r) => r.uri.path == '/api/auth/login'),
        hasLength(1));
    expect((await f.credentials.read(saved!))!.token, 'test-session');
    expect(remote.submissions, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('仅有 SimpleHttp 时可复制磁力并禁止提交，重新检查后才允许整包提交', (tester) async {
    remote.tools = ['SimpleHttp'];
    await f.transfers.remember(_source, MediaLibraryCategory.movie, _folder);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ResourceSearchPage(
                artwork: SeedArtwork(readImage: (_) async => null),
                controller: f.controller,
                transfers: f.transfers,
                read: (_) async => throw StateError('不访问站点')))));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, fixtureLink.url);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(find.byTooltip('复制磁力链接'), findsOneWidget);
    await tester.tap(find.text('检查 115 云下载'));
    await tester.pumpAndSettle();
    expect(find.textContaining('未启用对应的 115'), findsOneWidget);
    expect(find.text('复制磁力链接'), findsOneWidget);
    FilledButton confirm() =>
        tester.widget<FilledButton>(find.widgetWithText(FilledButton, '确认云下载'));
    expect(confirm().onPressed, isNull);
    remote.tools = ['115 Open'];
    await tester.tap(find.byTooltip('重新检查'));
    await tester.pumpAndSettle();
    expect(confirm().onPressed, isNotNull);
    expect(remote.submissions, 0);
    await tester.tap(find.text('确认云下载'));
    await tester.pumpAndSettle();
    expect(remote.submissions, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    f.transfers.dispose();
    f.transfers = MagnetTransfers(
        settings: FixtureSettings(),
        credentials: f.credentials,
        sources: f.sources,
        refreshSource: (_) async {});
  });
}

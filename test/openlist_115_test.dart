import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/features/library/application/media_library_category.dart';
import 'package:kanyingyin/features/resource_search/magnet_transfers.dart';
import 'package:kanyingyin/features/resource_search/seed_artwork.dart';
import 'package:kanyingyin/modules/cloud/cloud_source.dart';
import 'package:kanyingyin/pages/cloud/p115/p115_source_editor.dart';
import 'package:kanyingyin/pages/cloud/resource_search/resource_search_page.dart';
import 'package:kanyingyin/providers/cloud_library_controller.dart';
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
const _size = (137 << 30) + 512;

class _LocalApi extends Interceptor {
  final requests = <RequestOptions>[];
  var tools = ['115 Open'];
  var provider = '115 Open';
  var permission = 12;
  var writable = true;
  var state = 1;
  var addCode = 200;
  var taskPath = _folder.path;
  var url = 'http://edge.115cdn.com/original';
  var files = ['已有.mkv'];
  var setup = false;
  var pack = false;
  var code = 200;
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
      _ => throw StateError('意外请求 $path'),
    };
    handler.resolve(Response<Object?>(
        requestOptions: options,
        statusCode: 200,
        data: {
          'code': path.endsWith('/add_offline_download') ? addCode : code,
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
      await expectLater(f.transfers.checkLocal115(_source, _folder),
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

import 'dart:io';
import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/modules/cloud/cloud_file_entry.dart';
import 'package:kanyingyin/modules/cloud/cloud_source.dart';
import 'package:kanyingyin/repositories/cloud_source_repository.dart';
import 'package:kanyingyin/services/cloud/cloud_credential_store.dart';
import 'package:kanyingyin/services/cloud/cloud_drive_client.dart';
import 'package:kanyingyin/services/cloud/cloud_playback_transport.dart';
import 'package:kanyingyin/services/cloud/cloud_remote_ref.dart';
import 'package:kanyingyin/services/cloud/cloud_playback_resolver.dart';
import 'package:kanyingyin/services/cloud/cloud_subtitle_cache.dart';
import 'package:kanyingyin/services/cloud/range/cloud_range_relay_service.dart';
import 'package:kanyingyin/services/cloud/range/cloud_range_relay_protocol.dart';
import 'package:kanyingyin/services/cloud/range/cloud_range_remote_reader.dart';
import 'package:kanyingyin/services/cloud/cloud_provider_registry.dart';
import 'package:kanyingyin/services/cloud/openlist/openlist_client.dart';
import 'package:kanyingyin/services/cloud/baidu/baidu_range_remote_reader.dart';
import 'package:kanyingyin/services/cloud/quark/quark_range_remote_reader.dart';
import 'package:kanyingyin/pages/video/local_video_controller.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resources_page.dart';
import 'package:kanyingyin/pages/player/player_controller.dart';
import 'package:kanyingyin/modules/local/local_episode.dart';
import 'package:kanyingyin/modules/video/local_playback_session.dart';

void main() {
  late CloudSource source;
  late CloudSourceRepository repository;

  setUp(() async {
    source = CloudSource(
      id: 'openlist-home',
      name: '家庭网盘',
      type: CloudSourceType.openList,
      baseUrl: 'https://drive.example.com',
      rootPaths: const ['/'],
    );
    repository = CloudSourceRepository(
      storage: MemoryCloudSourceStorage(),
      credentialStore: MemoryCloudCredentialStore(),
    );
    await repository.save(source);
  });

  test('观看历史从同一播放列表补齐当前集缺失的海报', () async {
    final controller = LocalVideoController(
      resolveCloudPlayback: (target, {requestToken}) async =>
          CloudResolvedPlayback(
        target: target,
        videoUrl: 'https://cdn.example.com${target.remotePath}',
        httpHeaders: const <String, String>{},
      ),
      initializePlayer: (_) async {},
    );
    await controller.openCloudPlayback(
      seriesTitle: '古灵精探 S01',
      targets: const <CloudPlaybackTarget>[
        CloudPlaybackTarget(
          sourceId: 'quark-home',
          remoteId: '22',
          remotePath: '/古灵精探 S01E22.mkv',
          stableId: '22',
          title: '古灵精探 S01E22.mkv',
          episodeNumber: 22,
          posterUrl: ' ',
          posterCachePath: '',
        ),
        CloudPlaybackTarget(
          sourceId: 'quark-home',
          remoteId: '21',
          remotePath: '/古灵精探 S01E21.mkv',
          stableId: '21',
          title: '古灵精探 S01E21.mkv',
          posterUrl: '/poster.jpg',
          posterCachePath: r'D:\海报\古灵精探.jpg',
        ),
      ],
      selectedStableId: '22',
    );

    final entry = controller.buildPlaybackHistoryEntry(
      position: const Duration(minutes: 14),
      duration: const Duration(minutes: 43),
    );

    expect(entry?.posterUrl, '/poster.jpg');
    expect(entry?.posterCachePath, r'D:\海报\古灵精探.jpg');
    expect(entry?.episodeIndex, 22);
  });

  test('点击解析时才创建客户端并透传实时地址与请求头', () async {
    var factoryCalls = 0;
    var relayCalls = 0;
    final client = _FakeClient(
      resource: CloudPlaybackResource(
        uri: Uri.parse('https://cdn.example.com/live-token'),
        headers: const {'Authorization': 'Bearer token'},
        networkRoute: PlaybackNetworkRoute.direct,
      ),
    );
    final resolver = CloudPlaybackResolver(
      sourceRepository: repository,
      credentialStore: MemoryCloudCredentialStore(),
      clientFactory: (_, __, ___) {
        factoryCalls++;
        return client;
      },
      relayStarter: ({
        required reader,
        required providerKey,
        required providerName,
        required providerType,
      }) async {
        relayCalls++;
        throw StateError('OpenList 不应启动中转');
      },
    );

    expect(factoryCalls, 0);
    final result = await resolver.resolve(
      const CloudPlaybackTarget(
        sourceId: 'openlist-home',
        remotePath: '/Show/E01.mkv',
        stableId: 'episode-1',
        title: '第 1 集',
      ),
    );

    expect(factoryCalls, 1);
    expect(client.authenticateCalls, 0);
    expect(result.videoUrl, 'https://cdn.example.com/live-token');
    expect(result.httpHeaders, {'Authorization': 'Bearer token'});
    expect(result.networkRoute, PlaybackNetworkRoute.direct);
    expect(result.transport, CloudPlaybackTransport.direct);
    expect(result.lease, isNull);
    expect(result.cloudProviderName, 'OpenList');
    expect(client.closed, isTrue);
    expect(relayCalls, 0);
  });

  test('OpenList 首帧前不请求，连续换集及退出时实际取消等待中的 /api/fs/get', () async {
    final adapters = [_WaitingOpenListAdapter(), _WaitingOpenListAdapter()];
    var clients = 0;
    final resolver = CloudPlaybackResolver(
      sourceRepository: repository,
      credentialStore: MemoryCloudCredentialStore(),
      clientFactory: (source, credentials, _) => OpenListClient(
        source: source,
        credentialStore: credentials,
        dio: Dio()..httpClientAdapter = adapters[clients++],
      ),
    );
    final controller = LocalVideoController(
      initializePlayer: (_) async => fail('已取消的取链不能启动播放器'),
    );
    await controller.openCloudPlayback(
      seriesTitle: '剧集',
      targets: [
        for (final id in ['1', '2'])
          CloudPlaybackTarget(
              sourceId: source.id,
              remotePath: '/$id.mkv',
              stableId: id,
              title: id),
      ],
      selectedStableId: '1',
      resolver: resolver.resolve,
    );
    expect(clients, 0);
    final first = controller.changeEpisode(1);
    const limit = Duration(seconds: 3);
    expect(await adapters.first.started.future.timeout(limit), '/api/fs/get');
    final second = controller.changeEpisode(2);
    await adapters.first.cancelled.future.timeout(limit);
    await first.timeout(limit);
    expect(controller.currentEpisode, 2);
    expect(controller.loading, isTrue);
    expect(controller.errorMessage, isNull);
    expect(await adapters.last.started.future.timeout(limit), '/api/fs/get');
    controller.invalidatePlaybackOperations();
    await adapters.last.cancelled.future.timeout(limit);
    await second.timeout(limit);
    expect(adapters.map((adapter) => adapter.forceClosed), [true, true]);
    expect(controller.errorMessage, isNull);
  });

  test('换集前停止播放器和保存进度乱序完成时只请求最后选择的剧集', () async {
    final requests = <String>[];
    final controller = LocalVideoController(
      initializePlayer: (_) async {},
      resolveCloudPlayback: (target, {requestToken}) async {
        requests.add(target.stableId);
        return CloudResolvedPlayback(
            target: target,
            videoUrl: 'https://cdn/file',
            httpHeaders: const {});
      },
    );
    await controller.openCloudPlayback(
      seriesTitle: '剧集',
      targets: [
        for (final id in ['1', '2'])
          CloudPlaybackTarget(
              sourceId: source.id,
              remotePath: '/$id.mkv',
              stableId: id,
              title: id),
      ],
      selectedStableId: '1',
    );
    final wait = Completer<void>();
    final first = controller.changeEpisode(1, readyToPlay: wait.future);
    await controller.changeEpisode(2);
    wait.complete();
    await first;
    expect(requests, ['2']);
    expect(controller.currentEpisode, 2);
    expect(controller.loading, isFalse);
  });

  test('中转探测期间退出立即关闭读取器，迟到的中转服务不交给播放器', () async {
    final probing = Completer<void>();
    final relay = Completer<CloudRangeRelayPlayback>();
    final reader = _FakeRangeReader();
    final lease = _FakePlaybackLease();
    final resolver = CloudPlaybackResolver(
      sourceRepository: repository,
      credentialStore: MemoryCloudCredentialStore(),
      providerRegistry: CloudProviderRegistry(
        clientFactories: {
          CloudSourceType.openList: (_, __, ___) => _FakeClient(
              resource: CloudPlaybackResource(
                  uri: Uri.parse('https://cdn.example.com/file'),
                  transport: CloudPlaybackTransport.rangeRelay)),
        },
        rangeReaderFactories: {
          CloudSourceType.openList: ({
            required source,
            required resource,
            required refreshResource,
            required credentialStore,
          }) =>
              reader,
        },
      ),
      relayStarter: ({
        required reader,
        required providerKey,
        required providerName,
        required providerType,
      }) {
        probing.complete();
        return relay.future;
      },
    );
    final coordinator = CloudPlaybackOperationCoordinator();
    final token = coordinator.beginRequest(coordinator.beginSession());
    final resolving = resolver.resolve(
      CloudPlaybackTarget(
          sourceId: source.id,
          remotePath: '/video.mkv',
          stableId: 'v',
          title: '剧集'),
      requestToken: token,
    );
    await probing.future.timeout(const Duration(seconds: 3));
    coordinator.cancelRequest();
    expect(reader.closeCalls, 1);
    relay.complete(CloudRangeRelayPlayback(
      uri: Uri.parse('http://127.0.0.1:32100/video'),
      lease: lease,
      totalLength: 100,
    ));
    await expectLater(resolving, throwsA(isA<CloudPlaybackCancelled>()));
    expect(lease.closeCalls, 1);
    expect(reader.closeCalls, 1);
  });

  test('夸克原文件转换为本机地址并返回租约', () async {
    const quarkSource = CloudSource(
      id: 'quark-home',
      name: '夸克网盘',
      type: CloudSourceType.quark,
      baseUrl: 'https://pan.quark.cn',
      rootPaths: <String>['/'],
    );
    await repository.save(quarkSource);
    final clients = <_FakeClient>[
      _FakeClient(
        resource: CloudPlaybackResource(
          uri: Uri.parse('https://dl-a.pds.quark.cn/original?token=old'),
          headers: const <String, String>{'Cookie': 'session=old'},
          networkRoute: PlaybackNetworkRoute.direct,
          transport: CloudPlaybackTransport.rangeRelay,
        ),
      ),
      _FakeClient(
        resource: CloudPlaybackResource(
          uri: Uri.parse('https://dl-b.pds.quark.cn/original?token=new'),
          headers: const <String, String>{'Cookie': 'session=new'},
          networkRoute: PlaybackNetworkRoute.direct,
          transport: CloudPlaybackTransport.rangeRelay,
        ),
      ),
    ];
    var clientIndex = 0;
    Future<CloudPlaybackResource> Function()? capturedRefresh;
    final registry = CloudProviderRegistry(
      clientFactories: <CloudSourceType, CloudProviderClientFactory>{
        CloudSourceType.quark: (_, __, ___) => clients[clientIndex++],
      },
      rangeReaderFactories: <CloudSourceType, CloudProviderRangeReaderFactory>{
        CloudSourceType.quark: ({
          required source,
          required resource,
          required refreshResource,
          required credentialStore,
        }) {
          expect(resource.uri.host, 'dl-a.pds.quark.cn');
          capturedRefresh = refreshResource;
          return _FakeRangeReader();
        },
      },
    );
    final lease = _FakePlaybackLease();
    final resolver = CloudPlaybackResolver(
      sourceRepository: repository,
      credentialStore: MemoryCloudCredentialStore(),
      providerRegistry: registry,
      relayStarter: ({
        required reader,
        required providerKey,
        required providerName,
        required providerType,
      }) async {
        expect(providerKey, quarkSource.id);
        expect(providerName, '夸克网盘');
        expect(providerType, CloudSourceType.quark);
        return CloudRangeRelayPlayback(
          uri: Uri.parse('http://127.0.0.1:32100/token'),
          lease: lease,
          totalLength: 1024,
        );
      },
    );

    final result = await resolver.resolve(const CloudPlaybackTarget(
      sourceId: 'quark-home',
      remoteId: 'fid-video',
      remotePath: '/Show/E01.mkv',
      stableId: 'episode-1',
      title: '第 1 集',
    ));

    expect(result.videoUrl, 'http://127.0.0.1:32100/token');
    expect(result.httpHeaders, isEmpty);
    expect(result.networkRoute, PlaybackNetworkRoute.direct);
    expect(result.transport, CloudPlaybackTransport.rangeRelay);
    expect(result.lease, same(lease));
    expect(result.totalBytes, 1024);
    expect(result.cloudProviderName, '夸克网盘');
    expect(clients.first.closed, isTrue);

    final refreshed = await capturedRefresh!();
    expect(refreshed.uri.host, 'dl-b.pds.quark.cn');
    expect(clients.last.closed, isTrue);
  });

  test('百度原文件通过公共读取器转换为无请求头的本机地址', () async {
    const baiduSource = CloudSource(
      id: 'baidu-home',
      name: '百度网盘',
      type: CloudSourceType.baidu,
      baseUrl: 'https://pan.baidu.com',
      rootPaths: <String>['/'],
    );
    await repository.save(baiduSource);
    final credentials = MemoryCloudCredentialStore();
    await credentials.write(
      baiduSource.id,
      CloudCredential(
        clientId: 'client-fixture',
        clientSecret: 'secret-fixture',
        accessToken: 'access-fixture',
        refreshToken: 'refresh-fixture',
        accessTokenExpiresAt: DateTime.utc(2026, 8, 21),
      ),
    );
    final client = _FakeClient(
      resource: CloudPlaybackResource(
        uri: Uri.parse(
          'https://pan.baidu.com/rest/2.0/xpan/file?method=download',
        ),
        networkRoute: PlaybackNetworkRoute.direct,
        transport: CloudPlaybackTransport.rangeRelay,
      ),
    );
    final lease = _FakePlaybackLease();
    final resolver = CloudPlaybackResolver(
      sourceRepository: repository,
      credentialStore: credentials,
      clientFactory: (_, __, ___) => client,
      relayStarter: ({
        required reader,
        required providerKey,
        required providerName,
        required providerType,
      }) async {
        expect(reader, isA<BaiduRangeRemoteReader>());
        expect(providerKey, baiduSource.id);
        expect(providerName, '百度网盘');
        expect(providerType, CloudSourceType.baidu);
        return CloudRangeRelayPlayback(
          uri: Uri.parse('http://127.0.0.1:32100/baidu-token'),
          lease: lease,
          totalLength: 4096,
        );
      },
    );

    final result = await resolver.resolve(const CloudPlaybackTarget(
      sourceId: 'baidu-home',
      remoteId: '1001',
      remotePath: '/影视/示例.mkv',
      stableId: 'baidu-episode-1',
      title: '第 1 集',
    ));

    expect(result.videoUrl, 'http://127.0.0.1:32100/baidu-token');
    expect(result.httpHeaders, isEmpty);
    expect(result.networkRoute, PlaybackNetworkRoute.direct);
    expect(result.transport, CloudPlaybackTransport.rangeRelay);
    expect(result.lease, same(lease));
    expect(result.totalBytes, 4096);
    expect(result.cloudProviderName, '百度网盘');
    expect(client.closed, isTrue);
  });

  test('迅雷原画通过 Range Relay 建立可释放租约并可刷新地址', () async {
    const xunleiSource = CloudSource(
      id: 'xunlei-home',
      name: '迅雷网盘',
      type: CloudSourceType.xunlei,
      baseUrl: 'https://pan.xunlei.com',
      rootPaths: <String>['/'],
    );
    await repository.save(xunleiSource);
    final clients = <_FakeClient>[
      _FakeClient(
        resource: CloudPlaybackResource(
          uri: Uri.parse(
            'https://download.xunlei.com/original?token=secret-old',
          ),
          headers: const <String, String>{'User-Agent': 'fixture'},
          networkRoute: PlaybackNetworkRoute.direct,
          transport: CloudPlaybackTransport.rangeRelay,
        ),
      ),
      _FakeClient(
        resource: CloudPlaybackResource(
          uri: Uri.parse(
            'https://download.xunlei.com/original?token=secret-new',
          ),
          headers: const <String, String>{'User-Agent': 'fixture'},
          networkRoute: PlaybackNetworkRoute.direct,
          transport: CloudPlaybackTransport.rangeRelay,
        ),
      ),
    ];
    var clientIndex = 0;
    Future<CloudPlaybackResource> Function()? capturedRefresh;
    final fakeReader = _FakeRangeReader();
    final registry = CloudProviderRegistry(
      clientFactories: <CloudSourceType, CloudProviderClientFactory>{
        CloudSourceType.xunlei: (_, __, ___) => clients[clientIndex++],
      },
      rangeReaderFactories: <CloudSourceType, CloudProviderRangeReaderFactory>{
        CloudSourceType.xunlei: ({
          required source,
          required resource,
          required refreshResource,
          required credentialStore,
        }) {
          expect(resource.uri.host, 'download.xunlei.com');
          capturedRefresh = refreshResource;
          return fakeReader;
        },
      },
    );
    final resolver = CloudPlaybackResolver(
      sourceRepository: repository,
      credentialStore: MemoryCloudCredentialStore(),
      providerRegistry: registry,
      relayStarter: ({
        required reader,
        required providerKey,
        required providerName,
        required providerType,
      }) async {
        expect(reader, same(fakeReader));
        expect(providerKey, xunleiSource.id);
        expect(providerName, '迅雷网盘');
        expect(providerType, CloudSourceType.xunlei);
        return CloudRangeRelayPlayback(
          uri: Uri.parse('http://127.0.0.1:32100/xunlei-token'),
          lease: _ReaderClosingLease(reader),
          totalLength: 8192,
        );
      },
    );

    final result = await resolver.resolve(const CloudPlaybackTarget(
      sourceId: 'xunlei-home',
      remoteId: 'video-fixture',
      remotePath: '/影视/示例.mkv',
      stableId: 'xunlei-episode-1',
      title: '第 1 集',
    ));

    expect(result.videoUrl, 'http://127.0.0.1:32100/xunlei-token');
    expect(result.httpHeaders, isEmpty);
    expect(result.transport, CloudPlaybackTransport.rangeRelay);
    expect(result.cloudProviderName, '迅雷网盘');
    final refreshed = await capturedRefresh!();
    expect(refreshed.uri.queryParameters['token'], 'secret-new');
    await result.lease!.close();
    expect(fakeReader.closeCalls, 1);
  });

  test('迅雷播放诊断只保留来源和错误类型', () {
    const source = CloudSource(
      id: 'xunlei-diagnostic',
      type: CloudSourceType.xunlei,
      name: '迅雷网盘',
      baseUrl: 'https://pan.xunlei.com',
      rootPaths: <String>['/'],
    );
    final diagnostic = cloudPlaybackFailureDiagnostic(
      source,
      HttpException(
        'https://download.xunlei.com/private-fixture?token=secret',
      ),
    );

    expect(diagnostic, contains('provider=xunlei'));
    expect(diagnostic, contains('sourceId=xunlei-diagnostic'));
    expect(diagnostic, contains('errorType=HttpException'));
    expect(diagnostic, isNot(contains('download.xunlei.com')));
    expect(diagnostic, isNot(contains('secret')));
  });

  test('中转启动失败时回退现有夸克直连', () async {
    const quarkSource = CloudSource(
      id: 'quark-fallback',
      name: '夸克网盘',
      type: CloudSourceType.quark,
      baseUrl: 'https://pan.quark.cn',
      rootPaths: <String>['/'],
    );
    await repository.save(quarkSource);
    final client = _FakeClient(
      resource: CloudPlaybackResource(
        uri: Uri.parse('https://dl-a.pds.quark.cn/original'),
        headers: const <String, String>{'Cookie': 'session=old'},
        networkRoute: PlaybackNetworkRoute.direct,
        transport: CloudPlaybackTransport.rangeRelay,
      ),
    );
    final resolver = CloudPlaybackResolver(
      sourceRepository: repository,
      credentialStore: MemoryCloudCredentialStore(),
      clientFactory: (_, __, ___) => client,
      relayStarter: ({
        required reader,
        required providerKey,
        required providerName,
        required providerType,
      }) async =>
          throw const QuarkRemoteTransportException('启动失败'),
    );

    final result = await resolver.resolve(const CloudPlaybackTarget(
      sourceId: 'quark-fallback',
      remoteId: 'fid-video',
      remotePath: '/Show/E01.mkv',
      stableId: 'episode-1',
      title: '第 1 集',
    ));

    expect(result.videoUrl, 'https://dl-a.pds.quark.cn/original');
    expect(result.httpHeaders, const <String, String>{'Cookie': 'session=old'});
    expect(result.transport, CloudPlaybackTransport.direct);
    expect(result.lease, isNull);
    expect(client.closed, isTrue);
  });

  test('恶意相似域名中转失败时禁止携带 Cookie 直连回退', () async {
    const quarkSource = CloudSource(
      id: 'quark-untrusted',
      name: '夸克网盘',
      type: CloudSourceType.quark,
      baseUrl: 'https://pan.quark.cn',
      rootPaths: <String>['/'],
    );
    await repository.save(quarkSource);
    final client = _FakeClient(
      resource: CloudPlaybackResource(
        uri: Uri.parse('https://drive.quark.cn.example.com/original'),
        headers: const <String, String>{'Cookie': 'session=secret'},
        networkRoute: PlaybackNetworkRoute.direct,
        transport: CloudPlaybackTransport.rangeRelay,
      ),
    );
    final resolver = CloudPlaybackResolver(
      sourceRepository: repository,
      credentialStore: MemoryCloudCredentialStore(),
      clientFactory: (_, __, ___) => client,
      relayStarter: ({
        required reader,
        required providerKey,
        required providerName,
        required providerType,
      }) async =>
          throw const QuarkRemoteProtocolException('不可信地址'),
    );

    await expectLater(
      resolver.resolve(const CloudPlaybackTarget(
        sourceId: 'quark-untrusted',
        remoteId: 'fid-video',
        remotePath: '/Show/E01.mkv',
        stableId: 'episode-1',
        title: '第 1 集',
      )),
      throwsA(isA<QuarkRemoteProtocolException>()),
    );
    expect(client.closed, isTrue);
  });

  test('解析失败也会关闭客户端', () async {
    final client = _FakeClient(error: StateError('解析失败'));
    final resolver = CloudPlaybackResolver(
      sourceRepository: repository,
      credentialStore: MemoryCloudCredentialStore(),
      clientFactory: (_, __, ___) => client,
    );

    await expectLater(
      resolver.resolve(const CloudPlaybackTarget(
        sourceId: 'openlist-home',
        remotePath: '/Show/E01.mkv',
        stableId: 'episode-1',
        title: '第 1 集',
      )),
      throwsA(isA<StateError>()),
    );
    expect(client.closed, isTrue);
  });

  test('解析视频时不等待字幕，后台下载失败仍可播放', () async {
    var downloads = 0;
    final root = await Directory.systemTemp.createTemp('cloud-playback-');
    addTearDown(() => root.delete(recursive: true));
    final client = _FakeClient(
      resource: CloudPlaybackResource(uri: Uri.parse('https://cdn/video')),
      subtitle: const CloudFileEntry(
        id: 'sub-1',
        name: 'E01.ass',
        remotePath: '/Show/E01.ass',
        isDirectory: false,
        size: 100,
        modifiedAt: null,
      ),
    );
    final resolver = CloudPlaybackResolver(
      sourceRepository: repository,
      credentialStore: MemoryCloudCredentialStore(),
      clientFactory: (_, __, ___) => client,
      subtitleCache: CloudSubtitleCache(
        cacheRoot: root,
        downloader: (_) async {
          downloads++;
          throw const SocketException('断网');
        },
      ),
    );

    final result = await resolver.resolve(const CloudPlaybackTarget(
      sourceId: 'openlist-home',
      remotePath: '/Show/E01.mkv',
      stableId: 'episode-1',
      title: '第 1 集',
      subtitleRemotePath: '/Show/E01.ass',
    ));

    expect(result.videoUrl, 'https://cdn/video');
    expect(result.subtitlePath, isNull);
    expect(downloads, 0);
    final session = result.cloudSubtitles!;
    expect(await session.download(session.initial!), isNull);
    expect(downloads, 1);
    expect(client.closed, isTrue);
  });

  test('远程字幕偏移 key 按来源和规范化路径隔离', () {
    expect(
      cloudSubtitleOffsetKey('source-a', r'/Show/../Show/E01.MKV'),
      'cloud:source-a:/show/e01.mkv',
    );
    expect(
      cloudSubtitleOffsetKey('source-b', '/Show/E01.mkv'),
      isNot(cloudSubtitleOffsetKey('source-a', '/Show/E01.mkv')),
    );
  });

  test('只对明确鉴权、权限或签名过期错误刷新', () {
    expect(
        shouldRefreshCloudLink(const CloudPlaybackHttpException(401)), isTrue);
    expect(
        shouldRefreshCloudLink(const CloudPlaybackHttpException(403)), isTrue);
    expect(
        shouldRefreshCloudLink(const CloudPlaybackHttpException(412)), isTrue);
    expect(
      shouldRefreshCloudLink(
        const CloudDriveException(CloudDriveErrorType.expiredLink),
      ),
      isTrue,
    );
    expect(shouldRefreshCloudLink(Exception('decoder returned 403 frames')),
        isFalse);
    expect(
        shouldRefreshCloudLink(const CloudPlaybackHttpException(500)), isFalse);
    expect(
      shouldRefreshCloudLink('Failed to open https://cdn.example.com'),
      isTrue,
    );
    expect(
      shouldRefreshCloudLink('HTTP error 412 Precondition Failed'),
      isTrue,
    );
    expect(shouldRefreshCloudLink('status code 412'), isTrue);
    expect(shouldRefreshCloudLink('decoder initialization failed'), isFalse);
    expect(shouldRefreshCloudLink('Failed to open codec.'), isFalse);
    expect(
      cloudPlaybackFailureMessage('夸克'),
      '夸克播放地址不可用，请重新登录或稍后重试',
    );
    expect(
      cloudPlaybackFailureMessage(null),
      '网盘播放地址不可用，请重新登录或稍后重试',
    );
  });

  test('同来源播放列表切集时重新解析对应远程路径', () async {
    final resolvedPaths = <String>[];
    final controller = LocalVideoController(
      resolveCloudPlayback: (target, {requestToken}) async {
        resolvedPaths.add(target.remotePath);
        return CloudResolvedPlayback(
          target: target,
          videoUrl: 'https://cdn${target.remotePath}',
          httpHeaders: const {'Referer': 'https://drive.example.com'},
        );
      },
      initializePlayer: (_) async {},
    );
    await controller.openCloudPlayback(
      seriesTitle: '测试动画',
      targets: const [
        CloudPlaybackTarget(
          sourceId: 'openlist-home',
          remotePath: '/Show/E01.mkv',
          stableId: 'e1',
          title: '第 1 集',
        ),
        CloudPlaybackTarget(
          sourceId: 'openlist-home',
          remotePath: '/Show/E02.mkv',
          stableId: 'e2',
          title: '第 2 集',
        ),
      ],
      selectedStableId: 'e1',
    );

    await controller.changeEpisode(1);
    await controller.changeEpisode(2);

    expect(resolvedPaths, ['/Show/E01.mkv', '/Show/E02.mkv']);
    expect(controller.roadList.single.data, ['/Show/E01.mkv', '/Show/E02.mkv']);
  });

  test('进入播放页前只准备选集，首帧后才取链并传入续播进度', () async {
    var resolveCalls = 0;
    final relayLease = _FakePlaybackLease();
    final initialized = <PlaybackInitParams>[];
    final controller = LocalVideoController(
      resolveCloudPlayback: (target, {requestToken}) async {
        resolveCalls++;
        return CloudResolvedPlayback(
          target: target,
          videoUrl: 'https://cdn/first',
          httpHeaders: const {'X-Token': 'first'},
          networkRoute: PlaybackNetworkRoute.direct,
          cloudProviderName: '夸克',
          transport: CloudPlaybackTransport.rangeRelay,
          lease: relayLease,
          totalBytes: 4096,
        );
      },
      initializePlayer: (params) async => initialized.add(params),
    );

    await controller.openCloudPlayback(
      seriesTitle: '测试动画',
      targets: const [
        CloudPlaybackTarget(
          sourceId: 'openlist-home',
          remotePath: '/Show/E01.mkv',
          stableId: 'e1',
          title: '第 1 集',
        )
      ],
      selectedStableId: 'e1',
    );
    expect(resolveCalls, 0);
    expect(controller.loading, isTrue);
    expect(controller.currentPlaybackHistoryKey, 'openlist-home|e1');
    expect(initialized, isEmpty);

    await controller.changeEpisode(1, offset: 37);
    expect(resolveCalls, 1);
    expect(controller.loading, isFalse);
    expect(initialized.single.offset, 37);
    expect(initialized.single.httpHeaders, {'X-Token': 'first'});
    expect(initialized.single.networkRoute, PlaybackNetworkRoute.direct);
    expect(initialized.single.cloudProviderName, '夸克');
    expect(
      initialized.single.transport,
      CloudPlaybackTransport.rangeRelay,
    );
    expect(initialized.single.lease, same(relayLease));
    expect(initialized.single.totalBytes, 4096);
  });

  test('云盘字幕使用原始文件名作为播放器轨道标题', () async {
    const cachedSubtitlePath =
        r'C:\cache\fcfbab7f75d5bce9db75428927450312e36554be0123456789abcdef01234567.ass';
    final initialized = <PlaybackInitParams>[];
    final controller = LocalVideoController(
      resolveCloudPlayback: (target, {requestToken}) async =>
          CloudResolvedPlayback(
        target: target,
        videoUrl: 'https://cdn/episode',
        httpHeaders: const <String, String>{},
        subtitlePath: cachedSubtitlePath,
      ),
      initializePlayer: (params) async => initialized.add(params),
    );

    await controller.openCloudPlayback(
      seriesTitle: '测试动画',
      targets: const <CloudPlaybackTarget>[
        CloudPlaybackTarget(
          sourceId: 'openlist-home',
          remotePath: '/Show/E01.mkv',
          stableId: 'e1',
          title: '第 1 集',
          subtitleRemotePath: '/Show/外挂字幕/测试动画 S01E01 简体中文.ass',
        ),
      ],
      selectedStableId: 'e1',
    );
    await controller.changeEpisode(1);

    expect(initialized.single.subtitlePath, cachedSubtitlePath);
    expect(
      initialized.single.subtitleDisplayName,
      '测试动画 S01E01 简体中文.ass',
    );
    final playerSource = File('lib/pages/player/player_controller.dart')
            .readAsStringSync() +
        File('lib/pages/player/player_playback_application_coordinator.dart')
            .readAsStringSync();
    expect(
      playerSource,
      contains('displayName: initParams.subtitleDisplayName'),
    );
  });

  test('换集取链失败留在所选集，重试清除错误并按原进度播放', () async {
    final attempts = <String>[];
    final initialized = <PlaybackInitParams>[];
    final controller = LocalVideoController(
      resolveCloudPlayback: (target, {requestToken}) async {
        attempts.add(target.stableId);
        if (attempts.length == 2) {
          throw const CloudDriveException(CloudDriveErrorType.timeout);
        }
        return CloudResolvedPlayback(
            target: target,
            videoUrl: 'https://cdn/${target.stableId}',
            httpHeaders: const {});
      },
      initializePlayer: (params) async => initialized.add(params),
    );

    await controller.openCloudPlayback(
      seriesTitle: '测试动画',
      targets: const [
        CloudPlaybackTarget(
            sourceId: 's', remotePath: '/1.mkv', stableId: '1', title: '1'),
        CloudPlaybackTarget(
            sourceId: 's', remotePath: '/2.mkv', stableId: '2', title: '2'),
      ],
      selectedStableId: '1',
    );
    await controller.changeEpisode(1);
    await controller.changeEpisode(2, offset: 18);
    expect(controller.loading, isFalse);
    expect(controller.errorMessage, contains('超时'));
    expect(controller.currentEpisode, 2);
    expect(initialized, hasLength(1));
    await controller.changeEpisode(controller.currentEpisode, offset: 18);
    expect(attempts, ['1', '2', '2']);
    expect(controller.errorMessage, isNull);
    expect(initialized.last.offset, 18);
    expect(initialized.last.episode, 2);
  });

  test('取链期间退出播放页，迟到的中转租约释放且不初始化播放器', () async {
    final lease = _FakePlaybackLease();
    final resolved = Completer<CloudResolvedPlayback>();
    var started = false;
    var initialized = false;
    final controller = LocalVideoController(
      resolveCloudPlayback: (target, {requestToken}) {
        started = true;
        return resolved.future;
      },
      initializePlayer: (_) async => initialized = true,
    );

    final opened = controller.openCloudPlayback(
      seriesTitle: '测试动画',
      targets: const <CloudPlaybackTarget>[
        CloudPlaybackTarget(
          sourceId: 'quark-home',
          remotePath: '/Show/E01.mkv',
          stableId: 'e1',
          title: '第 1 集',
        ),
      ],
      selectedStableId: 'e1',
    );
    expect(started, isFalse);
    await opened;
    final loading = controller.changeEpisode(1);
    expect(started, isTrue);
    expect(controller.loading, isTrue);
    controller.invalidatePlaybackOperations();
    resolved.complete(CloudResolvedPlayback(
      target: controller.currentCloudPlaybackTarget!,
      videoUrl: 'http://127.0.0.1:32000/token',
      httpHeaders: const <String, String>{},
      transport: CloudPlaybackTransport.rangeRelay,
      lease: lease,
    ));
    await loading;

    expect(lease.closeCalls, 1);
    expect(initialized, isFalse);
    expect(controller.errorMessage, isNull);
  });

  test('刷新链接沿用旧有效字幕并替换地址和请求头', () {
    final target = const CloudPlaybackTarget(
      sourceId: 'openlist-home',
      remotePath: '/Show/E01.mkv',
      stableId: 'e1',
      title: '第 1 集',
    );
    PlaybackInitParams params({
      required String url,
      String? subtitle,
      PlaybackNetworkRoute networkRoute = PlaybackNetworkRoute.inheritProxy,
      CloudPlaybackTransport transport = CloudPlaybackTransport.direct,
      CloudPlaybackLease? lease,
      int? totalBytes,
    }) =>
        PlaybackInitParams(
          videoUrl: url,
          offset: 0,
          isLocalPlayback: false,
          mediaId: 1,
          sourceLabel: '网盘媒体库',
          episode: 1,
          httpHeaders: {'Token': url},
          episodeTitle: target.title,
          referer: '',
          currentRoad: 0,
          subtitlePath: subtitle,
          networkRoute: networkRoute,
          transport: transport,
          lease: lease,
          totalBytes: totalBytes,
        );

    final oldLease = _FakePlaybackLease();
    final newLease = _FakePlaybackLease();
    final merged = mergeRefreshedCloudPlayback(
      previous: params(
        url: 'old',
        subtitle: r'C:\cache\old.ass',
        lease: oldLease,
      ),
      refreshed: params(
        url: 'new',
        networkRoute: PlaybackNetworkRoute.direct,
        transport: CloudPlaybackTransport.rangeRelay,
        lease: newLease,
        totalBytes: 8192,
      ),
      position: const Duration(seconds: 42),
    );
    expect(merged.videoUrl, 'new');
    expect(merged.httpHeaders, {'Token': 'new'});
    expect(merged.subtitlePath, r'C:\cache\old.ass');
    expect(merged.offset, 42);
    expect(merged.networkRoute, PlaybackNetworkRoute.direct);
    expect(merged.transport, CloudPlaybackTransport.rangeRelay);
    expect(merged.lease, same(newLease));
    expect(merged.totalBytes, 8192);
  });

  test('播放器只为继承策略应用已启用的 HTTP 代理', () {
    expect(
      shouldApplyPlayerProxy(
        proxyEnabled: true,
        networkRoute: PlaybackNetworkRoute.direct,
      ),
      isFalse,
    );
    expect(
      shouldApplyPlayerProxy(
        proxyEnabled: true,
        networkRoute: PlaybackNetworkRoute.inheritProxy,
      ),
      isTrue,
    );
    expect(
      shouldApplyPlayerProxy(
        proxyEnabled: false,
        networkRoute: PlaybackNetworkRoute.inheritProxy,
      ),
      isFalse,
    );
  });

  test('切集解析乱序时只有最新请求可以提交', () {
    final coordinator = CloudPlaybackOperationCoordinator();
    final session = coordinator.beginSession();
    final episode2 = coordinator.beginRequest(session);
    final episode3 = coordinator.beginRequest(session);
    expect(coordinator.isCurrent(episode2), isFalse);
    expect(coordinator.isCurrent(episode3), isTrue);
  });

  test('两个打开请求乱序时旧会话不能覆盖新会话', () {
    final coordinator = CloudPlaybackOperationCoordinator();
    final oldSession = coordinator.beginSession();
    final oldRequest = coordinator.beginRequest(oldSession);
    final newSession = coordinator.beginSession();
    final newRequest = coordinator.beginRequest(newSession);
    expect(coordinator.isCurrent(oldRequest), isFalse);
    expect(coordinator.isCurrent(newRequest), isTrue);
  });

  test('导航协调器拒绝重复入口且旧请求不能导航', () {
    final coordinator = CloudPlaybackNavigationCoordinator();
    final first = coordinator.tryBegin();
    expect(first, isNotNull);
    expect(coordinator.tryBegin(), isNull);
    coordinator.finish(first!);
    final second = coordinator.tryBegin();
    expect(second, isNotNull);
    expect(coordinator.isCurrent(first), isFalse);
    expect(coordinator.isCurrent(second!), isTrue);
  });

  test('导航协调器失效后旧请求不能恢复或完成新租约', () {
    final coordinator = CloudPlaybackNavigationCoordinator();
    final old = coordinator.tryBegin();
    expect(old, isNotNull);

    coordinator.invalidate();
    final current = coordinator.tryBegin();

    expect(current, isNotNull);
    expect(coordinator.isCurrent(old!), isFalse);
    coordinator.finish(old);
    expect(coordinator.tryBegin(), isNull);
    coordinator.finish(current!);
    expect(coordinator.tryBegin(), isNotNull);
  });

  test('媒体描述不泄露查询签名和用户信息', () {
    final description = sanitizeMediaDescription(
      'https://user:password@cdn.example.com/video.mkv?signature=secret&token=x',
      isLocalPlayback: false,
    );
    expect(description, 'https://cdn.example.com');
    expect(description, isNot(contains('secret')));
    expect(
      sanitizeMediaDescription(r'C:\Private\movie.mkv', isLocalPlayback: true),
      'movie.mkv',
    );
  });

  test('播放器诊断文本不泄露远程媒体签名', () {
    const secretUrl =
        'https://user:password@cdn.example.com/video/episode.mkv?signature=secret&token=x';
    final logText = sanitizeMediaDiagnosticText(
      'PlayerLog(prefix: ffmpeg, text: Opening $secretUrl)',
      isLocalPlayback: false,
    );
    final sourceText = sanitizeMediaDiagnosticText(
      secretUrl,
      isLocalPlayback: false,
    );

    for (final text in [logText, sourceText]) {
      expect(text, contains('https://cdn.example.com'));
      expect(text, isNot(contains('episode.mkv')));
      expect(text, isNot(contains('signature')));
      expect(text, isNot(contains('secret')));
      expect(text, isNot(contains('password')));
    }
    expect(logText, startsWith('PlayerLog(prefix: ffmpeg'));
  });

  test('播放器诊断文本保留本地调试信息', () {
    const localPlaylist =
        r'Playlist(medias: [Media(C:\Videos\Anime\episode.mkv)], index: 0)';
    expect(
      sanitizeMediaDiagnosticText(
        localPlaylist,
        isLocalPlayback: true,
      ),
      localPlaylist,
    );
  });

  test('播放器协调器忽略旧媒体错误且刷新单飞', () {
    final coordinator = PlayerMediaOperationCoordinator();
    final oldMedia = coordinator.beginMedia('old');
    final currentMedia = coordinator.beginMedia('new');
    expect(
      coordinator.tryBeginRefresh(
        oldMedia,
        const CloudPlaybackHttpException(403),
      ),
      isFalse,
    );
    expect(
      coordinator.tryBeginRefresh(
        currentMedia,
        const CloudPlaybackHttpException(403),
      ),
      isTrue,
    );
    expect(
      coordinator.tryBeginRefresh(
        currentMedia,
        const CloudPlaybackHttpException(403),
      ),
      isFalse,
    );
    coordinator.finishRefresh(currentMedia);
    expect(
      coordinator.tryBeginRefresh(
        currentMedia,
        const CloudPlaybackHttpException(403),
      ),
      isFalse,
    );
  });

  test('初始化等待执行时退出会同步使token失效且不创建资源', () async {
    final coordinator = PlayerMediaOperationCoordinator();
    final token = coordinator.beginMedia('video');
    final releaseLock = Completer<void>();
    var createCalls = 0;
    final pending = () async {
      await releaseLock.future;
      if (!coordinator.isCurrent(token)) return;
      createCalls++;
    }();
    coordinator.invalidate();
    releaseLock.complete();
    await pending;
    expect(createCalls, 0);
  });

  test('创建进行中退出会在创建完成后立即释放资源', () async {
    final coordinator = PlayerMediaOperationCoordinator();
    final token = coordinator.beginMedia('video');
    final created = Completer<String>();
    final disposed = <String>[];
    final pending = () async {
      final resource = await created.future;
      if (!coordinator.isCurrent(token)) disposed.add(resource);
    }();
    coordinator.invalidate();
    created.complete('player');
    await pending;
    expect(disposed, ['player']);
  });

  test('内部换媒体建立新token且重复退出安全', () {
    final coordinator = PlayerMediaOperationCoordinator();
    final oldToken = coordinator.beginMedia('old');
    final newToken = coordinator.beginMedia('new');
    expect(coordinator.isCurrent(oldToken), isFalse);
    expect(coordinator.isCurrent(newToken), isTrue);
    coordinator.invalidate();
    coordinator.invalidate();
    expect(coordinator.isCurrent(newToken), isFalse);
  });

  test('播放器生命周期退出后旧token失效且新页面可重新激活', () {
    final coordinator = PlayerLifecycleCoordinator();
    final oldPage = coordinator.activate();
    var createCalls = 0;
    void createFor(PlayerLifecycleToken token) {
      if (coordinator.isCurrent(token)) createCalls++;
    }

    expect(coordinator.isCurrent(oldPage), isTrue);
    coordinator.invalidate();
    createFor(oldPage);
    expect(coordinator.isCurrent(oldPage), isFalse);
    final newPage = coordinator.activate();
    createFor(newPage);
    expect(coordinator.isCurrent(newPage), isTrue);
    expect(coordinator.isCurrent(oldPage), isFalse);
    expect(createCalls, 1);
  });

  test('本地换集等待停止时退出则放行后不调用播放器初始化', () async {
    final releaseStop = Completer<void>();
    var initializeCalls = 0;
    final controller = LocalVideoController(
      initializePlayer: (_) async => initializeCalls++,
    );
    controller.openSession(LocalPlaybackSession(
      seriesId: 'local',
      seriesTitle: '本地',
      episodes: const [
        LocalEpisode(id: '1', path: '1.mkv', title: '1'),
        LocalEpisode(id: '2', path: '2.mkv', title: '2'),
      ],
      currentEpisodeId: '1',
    ));

    final change = () async {
      await releaseStop.future;
      await controller.changeEpisode(2);
    }();
    controller.invalidatePlaybackOperations();
    releaseStop.complete();
    await change;

    expect(initializeCalls, 0);
    expect(controller.currentEpisode, 1);
    expect(controller.session.currentEpisodeId, '1');
  });

  test('本地切集异步完成后若播放会话已退出则不提交旧集状态', () async {
    final release = Completer<void>();
    final controller = LocalVideoController(
      initializePlayer: (_) => release.future,
    );
    controller.openSession(LocalPlaybackSession(
      seriesId: 'local',
      seriesTitle: '本地',
      episodes: const [
        LocalEpisode(id: '1', path: '1.mkv', title: '1'),
        LocalEpisode(id: '2', path: '2.mkv', title: '2'),
      ],
      currentEpisodeId: '1',
    ));
    final change = controller.changeEpisode(2);
    controller.invalidatePlaybackOperations();
    release.complete();
    await change;
    expect(controller.currentEpisode, 1);
    expect(controller.session.currentEpisodeId, '1');
  });

  test('控制器丢弃乱序切集解析结果', () async {
    final episode2 = Completer<CloudResolvedPlayback>();
    final episode3 = Completer<CloudResolvedPlayback>();
    final initialized = <String>[];
    final staleLease = _FakePlaybackLease();
    final currentLease = _FakePlaybackLease();
    final targets = const [
      CloudPlaybackTarget(
          sourceId: 's', remotePath: '/1.mkv', stableId: '1', title: '1'),
      CloudPlaybackTarget(
          sourceId: 's', remotePath: '/2.mkv', stableId: '2', title: '2'),
      CloudPlaybackTarget(
          sourceId: 's', remotePath: '/3.mkv', stableId: '3', title: '3'),
    ];
    final controller = LocalVideoController(
      resolveCloudPlayback: (target, {requestToken}) {
        if (target.stableId == '2') return episode2.future;
        if (target.stableId == '3') return episode3.future;
        return Future.value(CloudResolvedPlayback(
            target: target, videoUrl: 'https://cdn/1', httpHeaders: const {}));
      },
      initializePlayer: (params) async => initialized.add(params.videoUrl),
    );
    await controller.openCloudPlayback(
        seriesTitle: 'S', targets: targets, selectedStableId: '1');
    await controller.changeEpisode(1);
    final second = controller.changeEpisode(2);
    final third = controller.changeEpisode(3);
    episode3.complete(CloudResolvedPlayback(
      target: targets[2],
      videoUrl: 'https://cdn/3',
      httpHeaders: const {},
      lease: currentLease,
    ));
    await third;
    episode2.complete(CloudResolvedPlayback(
      target: targets[1],
      videoUrl: 'https://cdn/2',
      httpHeaders: const {},
      lease: staleLease,
    ));
    await second;
    expect(controller.currentEpisode, 3);
    expect(initialized, ['https://cdn/1', 'https://cdn/3']);
    expect(staleLease.closeCalls, 1);
    expect(currentLease.closeCalls, 0);
  });

  test('控制器丢弃较晚完成的旧打开请求', () async {
    final oldResult = Completer<CloudResolvedPlayback>();
    final newResult = Completer<CloudResolvedPlayback>();
    final controller = LocalVideoController(
      resolveCloudPlayback: (target, {requestToken}) =>
          target.sourceId == 'old' ? oldResult.future : newResult.future,
      initializePlayer: (_) async {},
    );
    const oldTarget = CloudPlaybackTarget(
        sourceId: 'old', remotePath: '/old.mkv', stableId: 'old', title: '旧');
    const newTarget = CloudPlaybackTarget(
        sourceId: 'new', remotePath: '/new.mkv', stableId: 'new', title: '新');
    await controller.openCloudPlayback(
        seriesTitle: '旧系列',
        targets: const [oldTarget],
        selectedStableId: 'old');
    final oldOpen = controller.changeEpisode(1);
    await controller.openCloudPlayback(
        seriesTitle: '新系列',
        targets: const [newTarget],
        selectedStableId: 'new');
    final newOpen = controller.changeEpisode(1);
    newResult.complete(const CloudResolvedPlayback(
        target: newTarget, videoUrl: 'https://new', httpHeaders: {}));
    await newOpen;
    oldResult.complete(const CloudResolvedPlayback(
        target: oldTarget, videoUrl: 'https://old', httpHeaders: {}));
    await oldOpen;
    expect(controller.title, '新系列');
  });

  test('刷新事务保留暂停态和进度', () {
    final transaction = CloudPlaybackRefreshTransaction(
      previous: PlaybackInitParams(
        videoUrl: 'old',
        offset: 0,
        isLocalPlayback: false,
        mediaId: 1,
        sourceLabel: '网盘媒体库',
        episode: 1,
        httpHeaders: const {},
        episodeTitle: '1',
        referer: '',
        currentRoad: 0,
      ),
      position: const Duration(seconds: 31),
      wasPlaying: false,
    );
    expect(transaction.shouldPauseAfterRefresh, isTrue);
    expect(transaction.merge(transaction.previous).offset, 31);
  });

  test('每个云媒体过期链接只允许刷新一次且普通错误不消耗次数', () {
    final guard = CloudLinkRefreshGuard();
    expect(guard.tryAcquire(Exception('decode failed')), isFalse);
    expect(guard.tryAcquire(const CloudPlaybackHttpException(403)), isTrue);
    expect(guard.tryAcquire(const CloudPlaybackHttpException(403)), isFalse);
    guard.reset();
    expect(guard.tryAcquire('Failed to open https://cdn.example.com'), isTrue);
    expect(guard.tryAcquire('Failed to open https://cdn.example.com'), isFalse);
    guard.reset();
    expect(guard.tryAcquire('HTTP error 412 Precondition Failed'), isTrue);
    expect(guard.tryAcquire('HTTP error 412 Precondition Failed'), isFalse);
  });

  test('本地媒体库不再注入网盘播放回调', () {
    final page = File('lib/pages/local/local_page.dart').readAsStringSync();
    final videoPage =
        File('lib/pages/video/video_page.dart').readAsStringSync();
    expect(page, isNot(contains('onPlayCloud:')));
    expect(page, isNot(contains('_playCloudLibraryEpisode')));
    expect(page, isNot(contains('播放服务暂不可用')));
    expect(videoPage, contains('addPostFrameCallback((_) async'));
    expect(videoPage, contains('await changeEpisode('));
    expect(videoPage, contains("'VideoPage: failed to initialize playback'"));
  });
}

class _WaitingOpenListAdapter implements HttpClientAdapter {
  final started = Completer<String>();
  final cancelled = Completer<void>();
  bool forceClosed = false;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    started.complete(options.path);
    // 只有 Dio 的取消信号能结束等待，单纯丢弃返回值不会通过测试。
    if (cancelFuture == null) fail('取链请求未绑定取消信号');
    await cancelFuture;
    cancelled.complete();
    throw DioException.requestCancelled(
        requestOptions: options, reason: 'cancelled');
  }

  @override
  void close({bool force = false}) => forceClosed = force;
}

class _FakeClient implements CloudDriveClient {
  _FakeClient({this.resource, this.subtitle, this.error});

  final CloudPlaybackResource? resource;
  final CloudFileEntry? subtitle;
  final Object? error;
  bool closed = false;
  int authenticateCalls = 0;

  @override
  Future<void> authenticate(
      CloudSource source, CloudCredential credential) async {
    authenticateCalls++;
  }

  @override
  Future<void> close() async => closed = true;

  @override
  Future<CloudFileEntry> getFile(CloudRemoteRef file) async => subtitle!;

  @override
  Future<List<CloudFileEntry>> listDirectory(CloudRemoteRef directory) async =>
      const [];

  @override
  Future<CloudPlaybackResource> resolvePlayback(CloudRemoteRef file) async {
    if (error != null) throw error!;
    return resource!;
  }
}

class _FakePlaybackLease implements CloudPlaybackLease {
  var closeCalls = 0;

  @override
  CloudRangeRelayStatus get currentStatus => const CloudRangeRelayStatus(
        providerName: '测试网盘',
        phase: CloudRangeRelayPhase.ready,
      );

  @override
  Stream<CloudRangeRelayStatus> get statuses =>
      const Stream<CloudRangeRelayStatus>.empty();

  @override
  Future<void> close() async => closeCalls++;
}

class _FakeRangeReader implements CloudRangeRemoteReader {
  var closeCalls = 0;

  @override
  String get contentType => 'video/mp4';

  @override
  Stream<CloudRangeReaderEvent> get events =>
      const Stream<CloudRangeReaderEvent>.empty();

  @override
  int? get totalLength => 1024;

  @override
  Future<void> close() async => closeCalls++;

  @override
  Future<CloudRangeRemoteMetadata> probe() async =>
      const CloudRangeRemoteMetadata(
        totalLength: 1024,
        contentType: 'video/mp4',
        supportsRanges: true,
      );

  @override
  Future<void> readTo(ByteRange range, File destination) =>
      throw UnimplementedError();

  @override
  Future<void> streamAll(IOSink destination) => throw UnimplementedError();
}

class _ReaderClosingLease implements CloudPlaybackLease {
  _ReaderClosingLease(this.reader);

  final CloudRangeRemoteReader reader;

  @override
  CloudRangeRelayStatus get currentStatus => const CloudRangeRelayStatus(
        providerName: '迅雷网盘',
        phase: CloudRangeRelayPhase.ready,
      );

  @override
  Stream<CloudRangeRelayStatus> get statuses =>
      const Stream<CloudRangeRelayStatus>.empty();

  @override
  Future<void> close() => reader.close();
}

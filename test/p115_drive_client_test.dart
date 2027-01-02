import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/modules/cloud/cloud_source.dart';
import 'package:kanyingyin/pages/cloud/p115/p115_source_editor.dart';
import 'package:kanyingyin/providers/cloud_library_controller.dart';
import 'package:kanyingyin/repositories/cloud_media_index_repository.dart';
import 'package:kanyingyin/repositories/cloud_source_repository.dart';
import 'package:kanyingyin/services/cloud/cloud_media_indexer.dart';
import 'package:kanyingyin/services/cloud/cloud_provider_registry.dart';
import 'package:kanyingyin/services/cloud/core/cloud_core.dart';
import 'package:kanyingyin/services/cloud/p115/p115_api.dart';
import 'package:kanyingyin/services/cloud/p115/p115_drive_client.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'support/p115_fixture.dart';

void main() {
  late P115Fixture f;
  setUp(() async {
    f = P115Fixture();
    await f.store.write(p115Source.id, p115Credential);
  });

  test('扫码走官方 PKCE，确认后才换取授权，校验值对应本次挑战码', () async {
    final api = f.api();
    addTearDown(api.close);
    await expectLater(api.begin(' '), throwsA(isA<P115Error>()));
    expect(f.requests, isEmpty);
    f
      ..qr()
      ..respond(null)
      ..respond({'status': 1})
      ..respond({'status': 2})
      ..respond(p115Tokens)
      ..respond({'user_id': 9, 'user_name': '测试用户'});
    final code = await api.begin('example-app');
    expect(code.qrCode, 'test-qr');
    for (final status in [0, 1, 2]) {
      expect(await api.poll(code), status);
    }
    final result = await api.exchange(code);
    expect(result.userId, '9');
    expect(result.refreshToken, 'sample-rotated');
    expect(result.accessTokenExpiresAt!.isAfter(DateTime.now()), isTrue);
    final start = Uri.splitQueryString(f.bodies.first);
    final end = Uri.splitQueryString(f.bodies[4]);
    expect(start['code_challenge_method'], 'sha256');
    final verifier = end['code_verifier']!;
    expect(verifier.length, inInclusiveRange(43, 128));
    expect(
        start['code_challenge'],
        base64Url
            .encode(sha256.convert(ascii.encode(verifier)).bytes)
            .replaceAll('=', ''));
    expect(f.requests.first.uri.toString(),
        'https://passportapi.115.com/open/authDeviceCode');
    expect(f.requests[1].uri.queryParameters,
        {'uid': 'test-device', 'time': '1234', 'sign': 'test-signature'});
    expect(f.requests[4].uri.path, '/open/deviceCodeToToken');
    expect(f.requests.last.headers['Authorization'], 'Bearer sample-next');
    for (final r in f.requests.take(5)) {
      expect(r.headers.containsKey('Authorization'), isFalse);
      expect(r.followRedirects, isFalse);
    }
    expect(result.toString(), isNot(contains('sample-next')));
  });

  test('未审核应用和失效二维码给出可处理的错误，不透传服务端正文', () async {
    final api = f.api();
    addTearDown(api.close);
    f.responses.add({'state': 0, 'code': 40140108, 'message': 'private error'});
    await expectLater(
        api.begin('demo'),
        throwsA(isA<P115Error>()
            .having((e) => e.message, 'message', '115 应用尚未通过审核')));
    f.qr();
    final device = await api.begin('demo');
    f.responses.add({'state': 0, 'code': 0});
    await expectLater(
        api.poll(device),
        throwsA(isA<CloudDriveException>()
            .having((e) => e.type, 'type', CloudDriveErrorType.expiredLink)));
    expect(f.requests, hasLength(3));
  });

  test('过期时不同客户端只刷新一次，整组保存新令牌并保留账号', () async {
    await f.store.write(
        p115Source.id,
        const CloudCredential(
            clientId: 'demo',
            userId: '9',
            accessToken: 'old',
            refreshToken: 'old-refresh'));
    f
      ..respond(p115Tokens)
      ..files([])
      ..files([]);
    final first = f.client();
    final second = f.client();
    addTearDown(first.close);
    addTearDown(second.close);
    await Future.wait([
      first.listDirectory(p115Directory),
      second.listDirectory(p115Directory)
    ]);
    expect(
        f.requests.where((r) => r.path.endsWith('refreshToken')), hasLength(1));
    expect(f.bodies.first, 'refresh_token=old-refresh');
    expect(
        f.requests
            .skip(1)
            .every((r) => r.headers['Authorization'] == 'Bearer sample-next'),
        isTrue);
    final current = await f.store.read(p115Source.id);
    expect(current!.userId, '9');
    expect(current.refreshToken, 'sample-rotated');
    expect(current.accessToken, 'sample-next');
  });

  test('请求被拒绝后续期一次，失效的刷新令牌停止轮询', () async {
    final client = f.client();
    addTearDown(client.close);
    f.responses.add({'state': false, 'code': 40140126});
    f
      ..respond(p115Tokens)
      ..files([]);
    await client.listDirectory(p115Directory);
    expect(f.requests.last.headers['Authorization'], 'Bearer sample-next');
    f.responses.addAll([
      {'state': false, 'code': 40140125},
      {'state': 0, 'code': 40140137}
    ]);
    for (var i = 0; i < 2; i++) {
      await expectLater(
          client.listDirectory(p115Directory),
          throwsA(isA<CloudDriveException>().having(
              (e) => e.type, 'type', CloudDriveErrorType.authentication)));
    }
    expect(f.requests, hasLength(5));
    expect((await f.store.read(p115Source.id))!.refreshToken, isNull);
  });

  test('115 分页及子目录进入共享索引，匹配字幕，保留完整长 ID', () async {
    final client = f.client();
    addTearDown(client.close);
    final repository =
        CloudMediaIndexRepository(storage: MemoryCloudMediaIndexStorage());
    final indexer = CloudMediaIndexer(
        repository: repository, minRecognizedVideoSizeBytesProvider: () => 0);
    const id = '2323423573680609857';
    f
      ..files([
        {'fid': '88', 'fn': '电影', 'fc': '0', 'pid': 7}
      ], cid: '7')
      ..files([
        {
          'fid': id,
          'fn': '样片.mkv',
          'fc': '1',
          'pid': 88,
          'fs': '3000000000',
          'upt': 1700000000
        }
      ], count: 3)
      ..files([
        {'fid': '45', 'fn': '样片.srt', 'fc': 1, 'fs': 320},
        {'fid': '46', 'fn': '未完成.mkv', 'fc': 1, 'fs': 100, 'fta': '2'}
      ], offset: 1, count: 3);
    final scan = await indexer.scan(source: p115Source, client: client);
    expect(scan.failures, 0);
    final item = (await repository.getBySource(p115Source.id)).single;
    expect(item.remoteId, id);
    expect(item.remotePath, '/纪录片/电影/样片.mkv');
    expect(item.subtitleRefs.single.id, '45');
    expect(f.requests.last.uri.queryParameters['offset'], '1');
    expect(f.requests.first.uri.queryParameters['show_dir'], '1');
    f
      ..files([
        {'fid': '1', 'fn': 'a', 'fc': 0}
      ], count: 2)
      ..files([
        {'fid': '1', 'fn': 'a', 'fc': 0}
      ], count: 2, offset: 1);
    await expectLater(client.listDirectory(p115Directory),
        throwsA(isA<CloudDriveException>()));
  });

  test('原画按文件 ID 获取直链，注册分段读取，不向播放地址传授权头', () async {
    final registry = CloudProviderRegistry();
    final normalized = registry.normalizeSource(p115Source.copyWith(
        baseUrl: 'https://wrong.invalid', allowSelfSignedCertificate: true));
    expect(normalized.baseUrl, P115Api.origin);
    expect(normalized.allowSelfSignedCertificate, isFalse);
    expect(registry.supportsShareTransfer(CloudSourceType.p115), isFalse);
    expect(registry.providerName(p115Source.type), '115 网盘');
    final registered = registry.createClient(normalized, f.store);
    expect(registered, isA<P115DriveClient>());
    await registered.close();
    final client = f.client();
    addTearDown(client.close);
    const file = CloudRemoteRef(id: '47', path: '/电影/样片.mkv');
    void queue(String url) {
      f
        ..respond(
            {'file_id': '47', 'file_category': 1, 'pick_code': 'test-code'})
        ..respond({
          '47': {
            'pick_code': 'test-code',
            'url': {'url': url}
          }
        });
    }

    queue('https://cdn.115cdn.com/example.mkv');
    final resource = await client.resolvePlayback(file);
    expect(resource.transport, CloudPlaybackTransport.rangeRelay);
    expect(resource.networkRoute, PlaybackNetworkRoute.direct);
    expect(resource.headers, {'User-Agent': P115Api.userAgent});
    expect(f.requests.last.uri.path, '/open/ufile/downurl');
    expect(f.bodies.last, contains('name="pick_code"'));
    final reader = registry.createRangeReader(
        source: normalized,
        resource: resource,
        refreshResource: () async => resource,
        credentialStore: f.store);
    expect(reader, isA<SignedUrlRangeRemoteReader>());
    await reader.close();
    queue('https://115cdn.net/example.mkv');
    expect((await client.resolvePlayback(file)).uri.host, '115cdn.net');
    queue('https://cdnfhnfile.115cdn.net/movie.mkv');
    expect(
        (await client.resolvePlayback(file)).uri.host, 'cdnfhnfile.115cdn.net');
    queue('https://cdnfhnfdfs.115cdn.net/movie.mkv');
    expect(
        (await client.resolvePlayback(file)).uri.host, 'cdnfhnfdfs.115cdn.net');
    queue('https://cdnfhn302.115cdn.net/movie.mkv');
    expect(
        (await client.resolvePlayback(file)).uri.host, 'cdnfhn302.115cdn.net');
    for (final url in [
      'https://cdnfhnfile.115cdn.net.example.org/a',
      'https://edge.cdnfhnfile.115cdn.net/a',
      'https://cdnfhnfdfs.115cdn.net.example.org/a',
      'https://edge.cdnfhnfdfs.115cdn.net/a',
      'https://cdnfhnfile.115cdn.net:8443/a',
      'https://user@cdnfhnfile.115cdn.net/a',
      'https://cdnfhnfile.115cdn.net/a#fragment',
      'https://cdnfhnfdfs.115cdn.net:8443/a',
      'https://user@cdnfhnfdfs.115cdn.net/a',
      'https://cdnfhnfdfs.115cdn.net/a#fragment',
      'https://cdnfhn302.115cdn.net.example.org/a',
      'https://edge.cdnfhn302.115cdn.net/a',
      'https://cdnfhn302.115cdn.net:8443/a',
      'https://user@cdnfhn302.115cdn.net/a',
      'https://cdnfhn302.115cdn.net/a#fragment',
      'https://edge.115cdn.net/a',
      'https://115cdn.net.example.org/a',
      'https://fake115cdn.net/a',
      'https://115cdn.net:8443/a',
      'https://user@115cdn.net/a',
      'https://115cdn.net/a#part',
      'https://cdn.115.com.invalid/a',
      'https://user@115.com/a',
      'https://127.0.0.1/a',
      'file:///a'
    ]) {
      queue(url);
      await expectLater(
          client.resolvePlayback(file), throwsA(isA<CloudDriveException>()));
    }
  });

  testWidgets('115 编辑器等待手机确认，取消扫码不会保存凭据', (tester) async {
    final sources = CloudSourceRepository(
        storage: MemoryCloudSourceStorage(), credentialStore: f.store);
    final controller =
        CloudLibraryController(repository: sources, credentialStore: f.store);
    addTearDown(controller.dispose);
    f
      ..qr()
      ..respond({'status': 1});
    await tester.pumpWidget(MaterialApp(
        home: P115SourceEditorPage(
            controller: controller,
            credentialStore: f.store,
            apiFactory: f.api)));
    await tester.enterText(find.byType(TextField).last, 'example-app');
    await tester.tap(find.text('扫码授权'));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    expect(f.requests, hasLength(2));
    expect(find.byType(QrImageView), findsOneWidget);
    expect(find.textContaining('已扫码'), findsOneWidget);
    await tester.ensureVisible(find.text('取消扫码'));
    await tester.tap(find.text('取消扫码'));
    await tester.pump(const Duration(seconds: 2));
    expect(find.byType(QrImageView), findsNothing);
    expect(f.requests, hasLength(2));
    expect(await sources.getAll(), isEmpty);
  });

  testWidgets('扫码后使用临时授权浏览目录，保存时才写入来源并触发刷新', (tester) async {
    final sources = CloudSourceRepository(
        storage: MemoryCloudSourceStorage(), credentialStore: f.store);
    final controller = CloudLibraryController(
      repository: sources,
      credentialStore: f.store,
      clientFactory: (source, store, _) =>
          P115DriveClient(P115Session(source.id, store, api: f.api())),
    );
    addTearDown(controller.dispose);
    f
      ..qr()
      ..respond({'status': 2})
      ..respond(p115Tokens)
      ..respond({'user_id': 9, 'user_name': '测试用户'})
      ..files([
        {'fid': '88', 'fc': '0', 'fn': '电影'},
        {'fid': '92', 'fc': '1', 'fn': '样片.mkv', 'fs': 4000},
      ], cid: '0');
    final scanned = <String>[];
    await tester.pumpWidget(MaterialApp(
        home: Builder(
      builder: (context) => FilledButton(
        onPressed: () => Navigator.of(context).push(MaterialPageRoute<String>(
          builder: (_) => P115SourceEditorPage(
              controller: controller,
              credentialStore: f.store,
              onRootSelectionChanged: (id) async => scanned.add(id),
              apiFactory: f.api),
        )),
        child: const Text('添加'),
      ),
    )));
    await tester.tap(find.text('添加'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'example-app');
    await tester.tap(find.text('扫码授权'));
    await tester.pumpAndSettle();
    expect(find.text('已授权 测试用户'), findsOneWidget);
    await tester.tap(find.text('选择目录'));
    await tester.pumpAndSettle();
    expect(find.text('电影'), findsOneWidget);
    expect(find.text('样片.mkv'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('select-88')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('confirm-cloud-directories')));
    await tester.pumpAndSettle();
    expect(await sources.getAll(), isEmpty);
    expect(scanned, isEmpty);
    await tester.ensureVisible(find.text('保存'));
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    final saved = (await sources.getAll()).single;
    expect(saved.remoteRoots, [const CloudRemoteRef(id: '88', path: '/电影')]);
    expect(scanned, [saved.id]);
    expect((await f.store.read(saved.id))!.refreshToken, 'sample-rotated');
    expect(jsonEncode(saved.toJson()), isNot(contains('sample-rotated')));
    expect(controller.isMagnetSourceUsable(saved), isTrue);
    expect(tester.takeException(), isNull);
  });
}

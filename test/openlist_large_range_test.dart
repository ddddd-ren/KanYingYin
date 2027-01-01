import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/services/cloud/core/cloud_core.dart';

const _size = (137 << 30) + 512;

void main() {
  test('同一批失效链接只续签一次，两个并发分段各自续读', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final root = await Directory.systemTemp.createTemp('kyy-115-refresh-');
    addTearDown(() => root.delete(recursive: true));
    var refreshes = 0;
    server.listen((request) async {
      if (request.uri.path == '/old') {
        request.response.statusCode = 403;
      } else {
        final n = int.parse(
            request.headers.value('Range')!.split('=').last.split('-').first);
        request.response
          ..statusCode = 206
          ..headers.set('Content-Range', 'bytes $n-$n/$_size')
          ..contentLength = 1
          ..add([n]);
      }
      await request.response.close();
    });
    CloudRangeRemoteResource link(String part) => CloudRangeRemoteResource(
        uri: Uri.parse('http://127.0.0.1:${server.port}/$part'),
        totalLength: _size);
    final reader = SignedUrlRangeRemoteReader(
        resource: link('old'),
        uriValidator: (uri) => uri.origin == link('old').uri.origin,
        refreshResource: () async {
          refreshes++;
          await Future<void>.delayed(const Duration(milliseconds: 40));
          return link('new');
        });
    addTearDown(reader.close);
    await Future.wait([
      for (final n in [5, 8])
        reader.readTo(ByteRange(n, n), File('${root.path}/$n'))
    ]);
    expect(refreshes, 1);
    for (final n in [5, 8]) {
      expect(await File('${root.path}/$n').readAsBytes(), [n]);
    }
  });

  test('短读续传时若文件总长变化，拒绝拼接并移除不完整块', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final root = await Directory.systemTemp.createTemp('kyy-115-length-');
    addTearDown(() => root.delete(recursive: true));
    var requests = 0;
    server.listen((request) async {
      final n = requests++;
      request.response
        ..statusCode = 206
        ..headers.set('Content-Range', 'bytes $n-1/${10 + n}')
        ..add([n]);
      await request.response.close();
    });
    final link = CloudRangeRemoteResource(
        uri: Uri.parse('http://127.0.0.1:${server.port}/v'));
    final reader = SignedUrlRangeRemoteReader(
        resource: link,
        uriValidator: (u) => u == link.uri,
        refreshResource: () async => link,
        delay: (_) async {});
    addTearDown(reader.close);
    final file = File('${root.path}/data');
    await expectLater(reader.readTo(const ByteRange(0, 1), file),
        throwsA(isA<CloudRangeRemoteProtocolException>()));
    expect(requests, 2);
    expect(await file.exists(), isFalse);
  });

  test('短读和上游暂时失败后只补剩余字节，禁止拼入另一份文件', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final dir = await Directory.systemTemp.createTemp('kyy-resume-');
    addTearDown(() => dir.delete(recursive: true));
    final seen = <String>[];
    server.listen((request) async {
      seen.add(request.headers.value('Range')!);
      if (seen.length == 2) {
        request.response.statusCode = 503;
      } else {
        final start = seen.length == 1 ? 10 : 12;
        request.response
          ..statusCode = 206
          ..headers.set('Content-Range', 'bytes $start-13/$_size')
          ..add([start, start + 1]);
      }
      await request.response.close();
    });
    final resource = CloudRangeRemoteResource(
        uri: Uri.parse('http://127.0.0.1:${server.port}/film'));
    final reader = SignedUrlRangeRemoteReader(
        resource: resource,
        refreshResource: () async => resource,
        uriValidator: (uri) => uri == resource.uri,
        delay: (_) async {});
    addTearDown(reader.close);
    final file = File('${dir.path}/block');
    await reader.readTo(const ByteRange(10, 13), file);
    expect(await file.readAsBytes(), [10, 11, 12, 13]);
    expect(seen, ['bytes=10-13', 'bytes=12-13', 'bytes=12-13']);
  });

  test('115 直链在跳转和续签时复用相同的主机校验并保留原始 UA', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final seen = <String>[];
    server.listen((request) async {
      expect(request.headers.value('Authorization'), isNull);
      expect(request.headers.value('User-Agent'), 'local-playback');
      expect(request.headers.value('Range'), 'bytes=0-0');
      switch (request.uri.path) {
        case '/old':
          request.response
            ..statusCode = 302
            ..headers.set('Location', 'https://cdnfhnfile.115cdn.net/edge');
        case '/edge':
          request.response.statusCode = 403;
        case '/new':
          request.response
            ..statusCode = 206
            ..headers.set('Content-Range', 'bytes 0-0/$_size')
            ..contentLength = 1
            ..add([9]);
        case '/reject':
          request.response
            ..statusCode = 302
            ..headers
                .set('Location', 'https://cdnfhnfile.115cdn.net.invalid/fake');
        case '/limit':
          request.response.statusCode = 429;
        default:
          fail('不应请求未验证的目标');
      }
      await request.response.close();
    });
    final client = _LocalDownloadClient(server.port, seen);
    CloudRangeRemoteResource resource(String path) => CloudRangeRemoteResource(
            uri: Uri.parse('https://cdnfhnfile.115cdn.net/$path'),
            headers: const {
              'User-Agent': 'local-playback',
              'Authorization': 'private'
            });
    SignedUrlRangeRemoteReader readerFor(String path, {bool unsafe = false}) {
      final reader = SignedUrlRangeRemoteReader(
          resource: resource(path),
          refreshResource: () async => unsafe
              ? CloudRangeRemoteResource(
                  uri: Uri.parse('https://edge.115cdn.net/new'))
              : resource('new'),
          httpClientFactory: () => client,
          uriValidator: isTrusted115Download,
          requireRanges: true);
      addTearDown(reader.close);
      return reader;
    }

    expect((await readerFor('old').probe()).totalLength, _size);
    expect(seen, ['/old', '/edge', '/new']);
    for (final path in ['reject', 'edge']) {
      await expectLater(
          readerFor(path, unsafe: true).probe(),
          throwsA(isA<CloudRangeRemoteProtocolException>()
              .having((e) => e.untrustedAddress, '拦截不可信地址', isTrue)));
    }
    await expectLater(
        readerFor('limit').probe(),
        throwsA(isA<CloudDriveException>()
            .having((e) => e.type, '识别限流', CloudDriveErrorType.rateLimited)));
    expect(seen, ['/old', '/edge', '/new', '/reject', '/edge', '/limit']);
  });

  test('探测本机只访问回环的 ping，带前缀时保留路径且不跟随重定向', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final paths = <String>[];
    server.listen((request) async {
      paths.add(request.uri.path);
      expect(request.headers.value('Authorization'), isNull);
      if (request.uri.path == '/prefix/ping') {
        request.response.write('pong');
      } else {
        request.response
          ..statusCode = 302
          ..headers.set('Location', '/prefix/ping');
      }
      await request.response.close();
    });
    final url = 'http://localhost:${server.port}';
    expect(await OpenListAddress.pingLocal('$url/prefix/'), isTrue);
    expect(await OpenListAddress.pingLocal(url), isFalse);
    expect(
        await OpenListAddress.pingLocal('https://mount.example.org'), isFalse);
    expect(paths, ['/prefix/ping', '/ping']);
  });

  test('服务器忽略 Range 时停止探测，不降级成整部下载', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    var requests = 0;
    server.listen((request) async {
      requests++;
      expect(request.headers.value('Range'), 'bytes=0-0');
      request.response
        ..statusCode = 200
        ..contentLength = 3
        ..add([1, 2, 3]);
      await request.response.close();
    });
    final resource = CloudRangeRemoteResource(
        uri: Uri.parse('http://127.0.0.1:${server.port}/p/film'));
    final reader = SignedUrlRangeRemoteReader(
        resource: resource,
        refreshResource: () async => resource,
        requireRanges: true,
        uriValidator: (uri) => uri == resource.uri);
    addTearDown(reader.close);
    await expectLater(
        reader.probe(), throwsA(isA<CloudRangeRemoteProtocolException>()));
    expect(requests, 1);
  });

  test('模拟 137 GiB 原画，探测后远距离跳转、刷新失效链接并在相同位置重新读取', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final seen = <String>[];
    final dir = await Directory.systemTemp.createTemp('kyy-large-range-');
    addTearDown(() async {
      await server.close(force: true);
      await dir.delete(recursive: true);
    });
    const offset = 116 << 30;
    server.listen((request) async {
      final range = request.headers.value('range')!;
      seen.add(range);
      expect(request.headers.value('authorization'), isNull);
      expect(request.headers.value('user-agent'), 'local-playback');
      if (seen.length == 2) {
        request.response.statusCode = 403;
      } else {
        final start = range == 'bytes=0-0' ? 0 : offset;
        request.response
          ..statusCode = 206
          ..headers.set('Content-Range', 'bytes $start-$start/$_size')
          ..contentLength = 1
          ..add([9]);
      }
      await request.response.close();
    });
    CloudRangeRemoteResource resource(String path) => CloudRangeRemoteResource(
            uri: Uri.parse('http://127.0.0.1:${server.port}/$path'),
            headers: const {
              'User-Agent': 'local-playback',
              'Authorization': 'private'
            });
    SignedUrlRangeRemoteReader createReader() => SignedUrlRangeRemoteReader(
        resource: resource('original'),
        refreshResource: () async => resource('new'),
        uriValidator: (uri) =>
            uri.host == '127.0.0.1' && uri.port == server.port);
    final reader = createReader();
    await reader.probe();
    expect(reader.totalLength, _size);
    await reader.readTo(
        const ByteRange(offset, offset), File('${dir.path}/first'));
    await reader.close();
    final resumed = createReader();
    await resumed.readTo(
        const ByteRange(offset, offset), File('${dir.path}/second'));
    await resumed.close();
    expect(seen, ['bytes=0-0', ...List.filled(3, 'bytes=$offset-$offset')]);
  });
}

/// 保留生产代码的 URL 校验，网络层只连接测试进程的回环服务。
class _LocalDownloadClient implements HttpClient {
  _LocalDownloadClient(this.port, this.seen);
  final int port;
  final List<String> seen;
  final _client = HttpClient()..findProxy = (_) => 'DIRECT';

  @override
  Future<HttpClientRequest> getUrl(Uri url) {
    expect(url.host, 'cdnfhnfile.115cdn.net');
    seen.add(url.path);
    return _client.getUrl(Uri.http('127.0.0.1:$port', url.path));
  }

  @override
  void close({bool force = false}) => _client.close(force: force);

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

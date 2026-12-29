import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/services/cloud/core/cloud_core.dart';

const _size = (137 << 30) + 512;

void main() {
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

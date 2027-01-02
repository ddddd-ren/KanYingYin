import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/services/cloud/range/cloud_range_relay_session.dart';
import 'package:kanyingyin/services/cloud/range/cloud_range_remote_reader.dart';
import 'package:kanyingyin/services/cloud/range/signed_url_range_reader.dart';

void main() {
  test('前台进入已开始预读的相邻段时立即追赶前缀，不等待整段完成', () async {
    const segment = 4 << 20;
    const prefix = 64;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    final allowFirst = Completer<void>();
    final allowSecond = Completer<void>();
    final prefixObserved = Completer<void>();
    final resource = CloudRangeRemoteResource(
        uri: Uri.parse('http://127.0.0.1:${server.port}/video'),
        totalLength: segment * 2);
    server.listen((request) async {
      final range = request.headers.value('range')!.substring(6).split('-');
      final start = int.parse(range.first), end = int.parse(range.last);
      final response = request.response
        ..bufferOutput = false
        ..statusCode = HttpStatus.partialContent
        ..contentLength = end - start + 1
        ..headers.set('Content-Range', 'bytes $start-$end/${segment * 2}');
      if (start == segment) {
        response.add(List<int>.filled(prefix, 2));
        await response.flush();
        await allowSecond.future;
        response.add(List<int>.filled(end - start + 1 - prefix, 2));
      } else {
        if (end > start) await allowFirst.future;
        response.add(List<int>.filled(end - start + 1, 1));
      }
      await response.close();
    });
    final reader = SignedUrlRangeRemoteReader(
      resource: resource,
      refreshResource: () async => resource,
      uriValidator: (uri) => uri == resource.uri,
    );
    final relay = await CloudRangeRelaySession.start(
      reader: reader,
      directory: await Directory.systemTemp.createTemp('kyy-prefix-'),
      providerName: '115',
      tuning: CloudRangeRelayTuning.windows115,
      chunkSize: segment,
      adaptiveOpenList: true,
      log: (_) {},
    );
    final observe = reader.onValidatedData;
    reader.onValidatedData = (offset, bytes) {
      observe?.call(offset, bytes);
      if (offset == segment && !prefixObserved.isCompleted) {
        prefixObserved.complete();
      }
    };
    addTearDown(() async {
      if (!allowFirst.isCompleted) allowFirst.complete();
      if (!allowSecond.isCompleted) allowSecond.complete();
      client.close(force: true);
      await relay.close();
      await server.close(force: true);
    });
    final request = await client.getUrl(relay.uri);
    request.headers.set('Range', 'bytes=0-${segment + prefix * 2 - 1}');
    final body = StreamIterator(await request.close());
    await prefixObserved.future.timeout(const Duration(seconds: 2),
        onTimeout: () => throw StateError('相邻段前缀尚未完成预读'));
    allowFirst.complete();
    var count = 0;
    while (count < segment + prefix) {
      expect(
        await body.moveNext().timeout(const Duration(seconds: 2),
            onTimeout: () => throw StateError('已交付 $count 字节，仍在等待整段')),
        isTrue,
      );
      expect(body.current.first, count < segment ? 1 : 2);
      count += body.current.length;
    }
    expect(count, segment + prefix);
    final seek = await client.getUrl(relay.uri);
    seek.headers.set('Range', 'bytes=${segment + 8}-${segment + 15}');
    final seekBytes = await (await seek.close())
        .expand((bytes) => bytes)
        .toList()
        .timeout(const Duration(seconds: 2));
    expect(seekBytes, List<int>.filled(8, 2));
    allowSecond.complete();
    while (await body.moveNext()) {
      expect(body.current.first, 2);
      count += body.current.length;
    }
    expect(count, segment + prefix * 2);
  });

  test('115 前台接管预读后边收边播，断流续传及缓存重读不重不漏', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    final sendPrefix = Completer<void>();
    final sendSuffix = Completer<void>();
    final requests = <String>[];
    final resource = CloudRangeRemoteResource(
        uri: Uri.parse('http://127.0.0.1:${server.port}/video'),
        totalLength: 32);
    server.listen((request) async {
      final range = request.headers.value('range')!;
      requests.add(range);
      final parts = range.substring(6).split('-').map(int.parse);
      final start = parts.first, end = parts.last;
      final response = request.response
        ..bufferOutput = false
        ..statusCode = 206
        ..headers.set('Content-Range', 'bytes $start-$end/32');
      if (range == 'bytes=0-31') {
        await sendPrefix.future;
        response.add([for (var n = 0; n < 12; n++) n]);
        await response.flush();
        await sendSuffix.future;
        // 模拟服务器提前结束，下一次只能补齐已交付前缀后的缺口。
      } else {
        response.add([for (var n = start; n <= end; n++) n]);
      }
      await response.close();
    });
    final reader = SignedUrlRangeRemoteReader(
      resource: resource,
      refreshResource: () async => resource,
      uriValidator: (uri) => uri == resource.uri,
      delay: (_) async {},
    );
    final relay = await CloudRangeRelaySession.start(
      reader: reader,
      directory: await Directory.systemTemp.createTemp('kyy-stream-'),
      providerName: '115',
      tuning: CloudRangeRelayTuning.windows115,
      adaptiveOpenList: true,
      log: (_) {},
    );
    addTearDown(() async {
      if (!sendPrefix.isCompleted) sendPrefix.complete();
      if (!sendSuffix.isCompleted) sendSuffix.complete();
      client.close(force: true);
      await relay.close();
      await server.close(force: true);
    });
    Future<HttpClientResponse> getRange() async {
      final request = await client.getUrl(relay.uri);
      request.headers.set('Range', 'bytes=9-14');
      return request.close();
    }

    final body = StreamIterator(await getRange());
    sendPrefix.complete();
    final result = <int>[];
    while (result.length < 3) {
      expect(
        await body.moveNext().timeout(
              const Duration(seconds: 2),
              onTimeout: () => throw StateError(
                '前台流未到达，requests=$requests '
                'status=${relay.currentStatus.phase} '
                'cached=${relay.currentStatus.cachedBytes}',
              ),
            ),
        isTrue,
      );
      result.addAll(body.current);
    }
    expect(result, [9, 10, 11]);
    sendSuffix.complete();
    while (await body.moveNext()) {
      result.addAll(body.current);
    }
    expect(result, [9, 10, 11, 12, 13, 14]);
    expect(await (await getRange()).expand((bytes) => bytes).toList(), result);
    expect(requests.where((r) => r == 'bytes=0-31'), hasLength(1));
    expect(requests.where((r) => r == 'bytes=12-31'), hasLength(1));
  });
}

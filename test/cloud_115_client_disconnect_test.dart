import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/services/cloud/range/cloud_range_relay_session.dart';
import 'package:kanyingyin/services/cloud/range/cloud_range_remote_reader.dart';
import 'package:kanyingyin/services/cloud/range/signed_url_range_reader.dart';

void main() {
  test('115 播放端在旁路交付中断开不产生未处理错误，共用下载及后续请求继续可用', () async {
    final unhandled = <Object>[];
    final finished = Completer<void>();
    runZonedGuarded(() async {
      try {
        await _disconnectDuringSharedDownload();
        finished.complete();
      } on Object catch (error, stackTrace) {
        finished.completeError(error, stackTrace);
      }
    }, (error, _) => unhandled.add(error));
    await finished.future.timeout(const Duration(seconds: 15));
    expect(unhandled, isEmpty, reason: '旧播放连接的异步写入错误必须由中转层接住');
  });
}

Future<void> _disconnectDuringSharedDownload() async {
  const prefixLength = 16 * 1024;
  const middleLength = 80 * 1024;
  final source = List<int>.generate(128 * 1024, (index) => index % 251);
  final sendPrefix = Completer<void>();
  final sendMiddle = Completer<void>();
  final sendTail = Completer<void>();
  final originalPrefix = Completer<void>();
  final sharedPrefix = Completer<void>();
  final sharedMiddle = Completer<void>();
  final sharedComplete = Completer<void>();
  final requests = <String>[];
  final upstreamErrors = <Object>[];
  final sharedBytes = <int>[];
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final client = HttpClient()..findProxy = (_) => 'DIRECT';
  final directory = await Directory.systemTemp.createTemp('kyy-disconnect-');
  CloudRangeRelaySession? relay;
  Socket? original;
  StreamSubscription<List<int>>? originalSubscription;
  StreamSubscription<List<int>>? sharedSubscription;
  try {
    server.listen((request) async {
      try {
        final range = request.headers.value(HttpHeaders.rangeHeader)!;
        requests.add(range);
        final bounds = range.substring(6).split('-').map(int.parse).toList();
        final start = bounds[0], end = bounds[1];
        final response = request.response
          ..bufferOutput = false
          ..statusCode = HttpStatus.partialContent
          ..headers.set(HttpHeaders.contentRangeHeader,
              'bytes $start-$end/${source.length}')
          ..contentLength = end - start + 1;
        if (range == 'bytes=0-${source.length - 1}') {
          await sendPrefix.future;
          response.add(source.sublist(0, prefixLength));
          await response.flush();
          await sendMiddle.future;
          // 多次继续写入，让旧连接关闭后的异步套接字错误在尾段放行前出现。
          for (var offset = prefixLength;
              offset < middleLength;
              offset += prefixLength) {
            response.add(source.sublist(offset, offset + prefixLength));
            await response.flush();
            await Future<void>.delayed(const Duration(milliseconds: 30));
          }
          await sendTail.future;
          response.add(source.sublist(middleLength));
        } else {
          response.add(source.sublist(start, end + 1));
        }
        await response.close();
      } on Object catch (error) {
        upstreamErrors.add(error);
      }
    });
    final resource = CloudRangeRemoteResource(
      uri: Uri.parse('http://127.0.0.1:${server.port}/video'),
      totalLength: source.length,
    );
    final reader = SignedUrlRangeRemoteReader(
      resource: resource,
      refreshResource: () async => resource,
      uriValidator: (uri) => uri == resource.uri,
    );
    relay = await CloudRangeRelaySession.start(
      reader: reader,
      directory: directory,
      providerName: '115',
      tuning: CloudRangeRelayTuning.windows115,
      adaptiveOpenList: true,
      log: (_) {},
    );
    original = await Socket.connect('127.0.0.1', relay.uri.port);
    final originalBytes = <int>[];
    originalSubscription = original.listen((bytes) {
      originalBytes.addAll(bytes);
      final headerEnd = _httpHeaderEnd(originalBytes);
      if (headerEnd >= 0 &&
          originalBytes.length - headerEnd >= prefixLength &&
          !originalPrefix.isCompleted) {
        originalPrefix.complete();
      }
    }, onError: (Object error, StackTrace stackTrace) {
      if (!originalPrefix.isCompleted) {
        originalPrefix.completeError(error, stackTrace);
      }
    });
    original.write('GET ${relay.uri.path} HTTP/1.1\r\n'
        'Host: 127.0.0.1:${relay.uri.port}\r\n'
        'Range: bytes=0-${source.length - 1}\r\n'
        'Connection: close\r\n\r\n');
    await original.flush();
    final sharedRequest = await client.getUrl(relay.uri);
    sharedRequest.headers
        .set(HttpHeaders.rangeHeader, 'bytes=0-${source.length - 1}');
    final sharedResponse = await sharedRequest.close();
    sharedSubscription = sharedResponse.listen((bytes) {
      sharedBytes.addAll(bytes);
      if (sharedBytes.length >= prefixLength && !sharedPrefix.isCompleted) {
        sharedPrefix.complete();
      }
      if (sharedBytes.length >= middleLength && !sharedMiddle.isCompleted) {
        sharedMiddle.complete();
      }
    }, onDone: sharedComplete.complete, onError: sharedComplete.completeError);
    sendPrefix.complete();
    await Future.wait([originalPrefix.future, sharedPrefix.future]);
    original.destroy();
    await originalSubscription.cancel();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    sendMiddle.complete();
    await sharedMiddle.future;
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(sendTail.isCompleted, isFalse);
    expect(relay.currentStatus.cachedBytes, 0,
        reason: '此时整段尚未完成，仍处于旁路交付和共享下载阶段');
    expect(sharedComplete.isCompleted, isFalse);
    sendTail.complete();
    await sharedComplete.future;
    expect(sharedBytes, source);
    final cachedRequest = await client.getUrl(relay.uri);
    cachedRequest.headers.set(HttpHeaders.rangeHeader, 'bytes=3-31');
    final cachedResponse = await cachedRequest.close();
    expect(await cachedResponse.expand((bytes) => bytes).toList(),
        source.sublist(3, 32));
    expect(requests.where((range) => range == 'bytes=0-${source.length - 1}'),
        hasLength(1));
    expect(upstreamErrors, isEmpty);
  } finally {
    if (!sendPrefix.isCompleted) sendPrefix.complete();
    if (!sendMiddle.isCompleted) sendMiddle.complete();
    if (!sendTail.isCompleted) sendTail.complete();
    original?.destroy();
    await originalSubscription?.cancel();
    await sharedSubscription?.cancel();
    client.close(force: true);
    await relay?.close();
    await server.close(force: true);
    if (await directory.exists()) await directory.delete(recursive: true);
  }
}

int _httpHeaderEnd(List<int> bytes) {
  for (var index = 0; index <= bytes.length - 4; index++) {
    if (bytes[index] == 13 &&
        bytes[index + 1] == 10 &&
        bytes[index + 2] == 13 &&
        bytes[index + 3] == 10) {
      return index + 4;
    }
  }
  return -1;
}

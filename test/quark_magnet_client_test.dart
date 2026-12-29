import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/modules/cloud/quark/quark_magnet.dart';
import 'package:kanyingyin/services/cloud/cloud_drive_client.dart';
import 'package:kanyingyin/services/cloud/quark/quark_api_client.dart';
import 'package:kanyingyin/services/cloud/quark/quark_offline_codec.dart';

const _hash = '0123456789abcdef0123456789abcdef01234567';
final _magnet = MagnetLink.tryParse('magnet:?xt=urn:btih:$_hash')!;

class _Adapter implements HttpClientAdapter {
  final requests = <RequestOptions>[];
  final bodies = <Map<String, Object?>>[];
  final responses = <ResponseBody>[];

  Future<void> add(Map<String, Object?> data, {bool wire = false}) async {
    final body = jsonEncode({'code': 0, 'status': 200, 'data': data});
    responses.add(ResponseBody.fromString(
      wire ? await QuarkOfflineCodec.encode(body) : body,
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
        if (wire) 'x-u-content-encoding': ['wg'],
      },
    ));
  }

  void directory(List<Map<String, Object?>> files, {int page = 1, int? total}) {
    responses.add(ResponseBody.fromString(
        jsonEncode({
          'code': 0,
          'status': 200,
          'data': {'list': files},
          'metadata': {
            '_page': page,
            '_size': 1,
            '_total': total ?? files.length
          },
        }),
        200,
        headers: {
          Headers.contentTypeHeader: ['application/json']
        }));
  }

  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    requests.add(options);
    if (requestStream != null) {
      final body = await utf8.decodeStream(requestStream);
      final json = jsonDecode(await QuarkOfflineCodec.decode(body));
      bodies.add(json as Map<String, Object?>);
    }
    return responses.removeAt(0);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  late _Adapter adapter;
  late QuarkMagnetClient api;
  setUp(() {
    adapter = _Adapter();
    api = QuarkMagnetClient(
        cookie: 'fixture=local-only',
        dio: Dio()..httpClientAdapter = adapter,
        delay: (_) async {});
  });

  test('磁力只接受 BTIH，统一十六进制与 Base32，剥离外部参数', () {
    expect(
        MagnetLink.tryParse(
                'MAGNET:?dn=movie&xt=urn%3Abtih%3A${_hash.toUpperCase()}&tr=https://invalid.test')
            ?.url,
        _magnet.url);
    expect(
        MagnetLink.tryParse(
                'magnet:?xt=urn:btih:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA')
            ?.hash,
        '0' * 40);
    expect(
        MagnetLink.tryParse('magnet:?xt=urn:btih:${'7' * 32}')?.hash, 'f' * 40);
    for (final text in [
      'https://pan.quark.cn/s/123',
      'https://invalid.test/${_magnet.url}',
      'ed2k://x',
      'thunder://x',
      'file:///video.torrent',
      'magnet:?xt=urn:btih:x',
      'magnet:?dn=x',
      '${_magnet.url}&xt=urn:btih:${'f' * 40}',
      '${_magnet.url}\r\nx',
      '${_magnet.url}#anything',
    ]) {
      expect(MagnetLink.tryParse(text), isNull);
    }
    expect(_magnet.toString(), isNot(contains(_hash)));
  });

  test('夸克公开协议样例与本地编解码一致，拒绝损坏的版本头', () async {
    const vector = 'NxTFGiL/qySwJSpexPNDuS1r';
    expect(await QuarkOfflineCodec.encode('hello'), vector);
    expect(await QuarkOfflineCodec.decode(vector), 'hello');
    await expectLater(QuarkOfflineCodec.decode('AAAB'), throwsFormatException);
    await expectLater(QuarkOfflineCodec.decode('AAAFGiL/qySwJSpexPNDuS1r'),
        throwsFormatException);
  });

  test('解析中不下载，按勾选编号提交到指定目录，独立查询状态并核对文件', () async {
    await adapter.add({'finished': false});
    await adapter.add({
      'finished': true,
      'token': 'one-use-fixture',
      'title': '样例',
      'files': [
        {'file_no': '6', 'file_name': '样例.mkv', 'size': '1024', 'path': '样例'},
        {'file_no': 0, 'file_name': '样例.srt', 'size': 27},
        {'file_no': 3, 'file_name': '不下载.exe'},
        {'file_no': '1,2', 'file_name': '文件夹.mp4'},
        {
          'file_no': '8,9',
          'children': [
            {'file_no': 8, 'file_name': '另一个视频.MP4'},
            {'file_no': 9, 'file_name': '说明.txt'},
          ]
        },
      ],
    }, wire: true);
    final preview = await api.preview(_magnet);
    expect(preview.files.map((f) => f.number), [6, 0, 8]);
    expect(preview.toString(), isNot(contains('one-use-fixture')));
    expect(adapter.requests, hasLength(2));
    for (final request in adapter.requests) {
      expect(request.uri.host, 'drive.quark.cn');
      expect(request.uri.path, '/1/clouddrive/offline/download/parse');
      expect(request.uri.queryParameters['api_ver'], '2');
      expect(request.followRedirects, isFalse);
      expect(request.headers['Cookie'], 'fixture=local-only');
      expect(request.headers['X-U-Content-Encoding'], 'wg');
    }
    expect(adapter.bodies.first['url'], _magnet.url);
    expect(adapter.bodies.first['auto_download'], isFalse);
    expect(adapter.bodies.first['cookie'], isEmpty);
    for (final selection in [
      <int>{},
      {3},
      {7, 8}
    ]) {
      await expectLater(
          api.submit(
              preview: preview, numbers: selection, directoryId: 'target'),
          throwsFormatException);
    }
    expect(adapter.requests, hasLength(2));
    await adapter.add({'task_id': 'id-1'});
    final id = await api.submit(
        preview: preview, numbers: {6, 0}, directoryId: 'target');
    expect(id, 'id-1');
    expect(
        adapter.requests.last.uri.path, endsWith('/offline/download/submit'));
    expect(adapter.bodies.last['pdir_fid'], 'target');
    expect(adapter.bodies.last['selected_files'], [0, 6]);
    expect(adapter.bodies.last['auto_select'], isFalse);
    expect(adapter.bodies.last['token'], 'one-use-fixture');
    for (final state in MagnetRemoteState.values) {
      await adapter.add({'status': state.index, 'task_id': id});
      expect(await api.status(id), state);
      expect(adapter.requests.last.uri.queryParameters['task_id'], id);
    }
    adapter.directory([
      {'fid': '1', 'file_name': '样例.srt', 'size': 27, 'dir': false}
    ], total: 2);
    adapter.directory([
      {'fid': 'sub', 'file_name': '样例', 'size': 0, 'dir': true}
    ], page: 2, total: 2);
    adapter.directory([
      {'fid': '3', 'file_name': '样例.mkv', 'size': 1024, 'dir': false}
    ]);
    expect(
        await api.saved(
            directoryId: 'target',
            title: preview.title,
            files: preview.selected({0, 6})),
        isTrue);
    expect(adapter.requests.last.uri.queryParameters['pdir_fid'], 'sub');
    adapter.directory([
      {'fid': '4', 'file_name': '样例.mkv', 'size': 100, 'dir': false}
    ]);
    expect(
        await api.saved(
            directoryId: 'target',
            title: preview.title,
            files: preview.selected({6})),
        isFalse);
  });

  test('提交遇到服务错误不可重发，接口异常不暴露令牌', () async {
    adapter.responses.add(ResponseBody.fromString('secret-error', 503));
    final preview = MagnetPreview(
        link: _magnet,
        token: 'one-use-fixture',
        title: '样例',
        files: const [MagnetFile(number: 9, name: '样例.mp4', size: 12)]);
    await expectLater(
        api.submit(preview: preview, numbers: {9}, directoryId: 'target'),
        throwsA(isA<CloudDriveException>()
            .having((e) => e.type, 'type', CloudDriveErrorType.network)));
    expect(adapter.requests, hasLength(1));
    await adapter.add({'task_id': 'other', 'status': 2});
    await expectLater(api.status('task'), throwsA(isA<CloudDriveException>()));
    await adapter.add({'task_id': 'task', 'status': 9});
    await expectLater(api.status('task'), throwsA(isA<CloudDriveException>()));
  });

  test('解析有限重试，取消和目录清单缺失时不会提交', () async {
    for (var i = 0; i < 15; i++) {
      await adapter.add({'finished': false});
    }
    await expectLater(
        api.preview(_magnet),
        throwsA(isA<CloudDriveException>()
            .having((e) => e.type, 'type', CloudDriveErrorType.taskTimeout)));
    await expectLater(api.preview(_magnet, cancelled: () => true),
        throwsA(isA<CloudDriveException>()));
    expect(adapter.requests, hasLength(15));
    await adapter.add({'finished': true, 'files': []});
    await expectLater(
        api.preview(_magnet), throwsA(isA<CloudDriveException>()));
    await adapter.add({
      'finished': true,
      'token': 'fixture',
      'files': [
        {'file_no': '1,2', 'file_name': 'folder'},
        {'file_no': 3, 'file_name': 'readme.txt'},
      ]
    });
    await expectLater(
        api.preview(_magnet),
        throwsA(isA<CloudDriveException>()
            .having((e) => e.type, 'type', CloudDriveErrorType.notFound)));
    expect(
        adapter.requests.every((r) => r.uri.path.endsWith('/parse')), isTrue);
  });
}

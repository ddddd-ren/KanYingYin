import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:kanyingyin/modules/cloud/cloud_source.dart';
import 'package:kanyingyin/services/cloud/core/cloud_core.dart';
import 'package:kanyingyin/services/cloud/p115/p115_api.dart';
import 'package:kanyingyin/services/cloud/p115/p115_drive_client.dart';

const p115Directory = CloudRemoteRef(id: '88', path: '/电影/经典');
const p115Source = CloudSource(
  id: 'p115-demo',
  name: '115 网盘',
  type: CloudSourceType.p115,
  rootPaths: ['/纪录片'],
  rootRefs: [CloudRemoteRef(id: '7', path: '/纪录片')],
  baseUrl: P115Api.origin,
);
final p115Credential = CloudCredential(
  clientId: 'example-app',
  userId: '9',
  accountLabel: '测试用户',
  accessToken: 'sample-access',
  refreshToken: 'sample-refresh',
  accessTokenExpiresAt: DateTime.now().add(const Duration(hours: 1)),
);
const p115Tokens = {
  'access_token': 'sample-next',
  'refresh_token': 'sample-rotated',
  'expires_in': 7200,
};

final class P115Fixture implements HttpClientAdapter {
  final requests = <RequestOptions>[];
  final bodies = <String>[];
  final responses = <P115Map>[];
  final store = MemoryCloudCredentialStore();

  P115Api api() => P115Api(dio: Dio()..httpClientAdapter = this);
  P115DriveClient client() =>
      P115DriveClient(P115Session(p115Source.id, store, api: api()));

  void respond(Object? data, {P115Map extra = const {}}) =>
      responses.add({'state': true, 'code': 0, 'data': data, ...extra});

  void files(List<P115Map> rows,
          {int? count, int offset = 0, String cid = '88'}) =>
      respond(rows,
          extra: {'count': count ?? rows.length, 'offset': offset, 'cid': cid});

  void qr() => respond({
        'uid': 'test-device',
        'time': 1234,
        'sign': 'test-signature',
        'qrcode': 'test-qr'
      });

  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    requests.add(options);
    bodies.add(
        requestStream == null ? '' : await utf8.decodeStream(requestStream));
    if (responses.isEmpty) throw StateError('缺少模拟响应 ${options.uri.path}');
    return ResponseBody.fromString(jsonEncode(responses.removeAt(0)), 200,
        headers: {
          Headers.contentTypeHeader: ['application/json']
        });
  }

  @override
  void close({bool force = false}) {}
}

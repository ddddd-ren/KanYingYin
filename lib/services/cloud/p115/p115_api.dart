import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:kanyingyin/services/cloud/core/cloud_core.dart';
import 'package:synchronized/synchronized.dart';

typedef P115Map = Map<String, Object?>;

const p115Invalid = CloudDriveException(CloudDriveErrorType.incompatible);
const p115Login = CloudDriveException(CloudDriveErrorType.authentication);

P115Map p115Map(Object? value) => value is P115Map ? value : throw p115Invalid;

String p115Text(Object? value) {
  if (value is String && value.trim().isNotEmpty) return value.trim();
  throw p115Invalid;
}

String p115Id(Object? value) {
  if (value is int && value >= 0) return '$value';
  if (value is String && RegExp(r'^\d+$').hasMatch(value)) return value;
  throw p115Invalid;
}

bool hasP115Credential(CloudCredential? credential) =>
    credential?.accessToken?.isNotEmpty == true &&
    credential?.refreshToken?.isNotEmpty == true &&
    credential?.userId?.isNotEmpty == true;

final class P115Error extends CloudDriveException {
  const P115Error(super.type, this.code, {super.message});
  final int code;

  bool get expired => code == 40140125 || code == 40140126 || code == 401;
  bool get revoked =>
      const {40140116, 40140119, 40140120, 40140137}.contains(code);

  static void check(P115Map body, {int httpStatus = 200}) {
    final code = int.tryParse('${body['code']}') ?? 0;
    if ((body['state'] == true || body['state'] == 1) &&
        code == 0 &&
        httpStatus == 200) {
      return;
    }
    final reason =
        code != 0 ? code : int.tryParse('${body['errno']}') ?? httpStatus;
    throw switch (reason) {
      40140100 || 40140106 || 40140107 || 40140135 => P115Error(
          CloudDriveErrorType.permission, reason,
          message: '请检查 115 开放平台 AppID'),
      40140108 => P115Error(CloudDriveErrorType.permission, reason,
          message: '115 应用尚未通过审核'),
      40140109 || 40140110 || 40140118 => P115Error(
          CloudDriveErrorType.permission, reason,
          message: '115 应用已停用或过期，请检查开放平台状态'),
      40140117 || 429 => P115Error(CloudDriveErrorType.rateLimited, reason),
      401 ||
      >= 40140114 && <= 40140126 ||
      40140137 =>
        P115Error(CloudDriveErrorType.authentication, reason),
      403 => P115Error(CloudDriveErrorType.permission, reason),
      404 => P115Error(CloudDriveErrorType.notFound, reason),
      91006 => P115Error(CloudDriveErrorType.insufficientSpace, reason),
      1000012 => P115Error(CloudDriveErrorType.permission, reason,
          message: '115 云下载配额已用完'),
      990002 || 1000011 => P115Error(CloudDriveErrorType.taskFailed, reason),
      _ => P115Error(CloudDriveErrorType.incompatible, reason),
    };
  }
}

final class P115DeviceCode {
  const P115DeviceCode._(this._appId, this._verifier, this._query, this.qrCode);
  final String _appId;
  final String _verifier;
  final Map<String, String> _query;
  final String qrCode;
}

/// 只向官方固定端点发送授权信息。二维码、令牌、错误正文和下载地址不进日志。
final class P115Api {
  P115Api({Dio? dio}) : _dio = dio ?? Dio() {
    _dio.options
      ..connectTimeout = const Duration(seconds: 10)
      ..sendTimeout = const Duration(seconds: 15)
      ..receiveTimeout = const Duration(seconds: 30);
  }

  static const origin = 'https://proapi.115.com';
  static const _passport = 'https://passportapi.115.com/open';
  static const userAgent = 'KanYingYin/2.1 (Windows)';
  final Dio _dio;

  Future<P115Map> _send(
    String url, {
    String? token,
    Map<String, String>? query,
    Map<String, String>? form,
    bool polling = false,
  }) async {
    try {
      final response = await _dio.request<Object?>(
        url,
        queryParameters: query,
        data: form == null || token == null ? form : FormData.fromMap(form),
        options: Options(
          method: form == null ? 'GET' : 'POST',
          followRedirects: false,
          validateStatus: (status) =>
              status != null &&
              (status == 200 || status >= 400 && status < 500),
          responseType: ResponseType.plain,
          contentType: form != null && token == null
              ? Headers.formUrlEncodedContentType
              : null,
          headers: {
            'User-Agent': userAgent,
            if (token != null) 'Authorization': 'Bearer $token',
          },
        ),
      );
      final raw = response.data;
      final status = response.statusCode ?? 0;
      if (status != 200 && raw is String && !raw.trimLeft().startsWith('{')) {
        P115Error.check(const {}, httpStatus: status);
      }
      final body = p115Map(raw is String ? jsonDecode(raw) : raw);
      if (polling && (body['state'] == 0 || body['state'] == false)) {
        throw const CloudDriveException(CloudDriveErrorType.expiredLink);
      }
      P115Error.check(body, httpStatus: status);
      return body;
    } on DioException catch (error) {
      throw CloudDriveException(switch (error.type) {
        DioExceptionType.cancel => CloudDriveErrorType.cancelled,
        DioExceptionType.connectionTimeout ||
        DioExceptionType.receiveTimeout ||
        DioExceptionType.sendTimeout =>
          CloudDriveErrorType.timeout,
        DioExceptionType.badCertificate => CloudDriveErrorType.certificate,
        _ => CloudDriveErrorType.network,
      });
    } on FormatException {
      throw p115Invalid;
    }
  }

  Future<P115DeviceCode> begin(String appId) async {
    if (appId.trim().isEmpty) {
      throw const P115Error(CloudDriveErrorType.permission, 40140100,
          message: '请先填写 115 开放平台 AppID');
    }
    final random = Random.secure();
    String encode(List<int> bytes) =>
        base64Url.encode(bytes).replaceAll('=', '');
    final verifier = encode(List.generate(48, (_) => random.nextInt(256)));
    final response = await _send('$_passport/authDeviceCode', form: {
      'client_id': appId.trim(),
      'code_challenge': encode(sha256.convert(ascii.encode(verifier)).bytes),
      'code_challenge_method': 'sha256',
    });
    final data = p115Map(response['data']);
    return P115DeviceCode._(
        appId.trim(),
        verifier,
        {
          'uid': p115Text(data['uid']),
          'time': p115Id(data['time']),
          'sign': p115Text(data['sign']),
        },
        p115Text(data['qrcode']));
  }

  Future<int> poll(P115DeviceCode device) async {
    final response = await _send('https://qrcodeapi.115.com/get/status/',
        query: device._query, polling: true);
    final data = response['data'];
    if (data == null || data is List && data.isEmpty) return 0;
    final status = int.tryParse('${p115Map(data)['status'] ?? 0}');
    if (status == -2) {
      throw const CloudDriveException(CloudDriveErrorType.cancelled);
    }
    if (status == -1) {
      throw const CloudDriveException(CloudDriveErrorType.expiredLink);
    }
    if (status == null || status < 0 || status > 2) throw p115Invalid;
    return status;
  }

  Future<CloudCredential> exchange(P115DeviceCode device) async {
    final response = await _send('$_passport/deviceCodeToToken', form: {
      'uid': device._query['uid']!,
      'code_verifier': device._verifier,
    });
    final data = p115Map(response['data']);
    final user = await _send('$origin/open/user/info',
        token: p115Text(data['access_token']));
    final account = p115Map(user['data']);
    return _tokens(
        data,
        CloudCredential(
          clientId: device._appId,
          userId: p115Id(account['user_id']),
          accountLabel: account['user_name'] is String
              ? account['user_name'] as String
              : null,
        ));
  }

  CloudCredential _tokens(P115Map data, CloudCredential previous) {
    final seconds = int.tryParse('${data['expires_in']}');
    if (seconds == null || seconds <= 0) throw p115Invalid;
    return CloudCredential(
      clientId: previous.clientId,
      userId: previous.userId,
      accountLabel: previous.accountLabel,
      accessToken: p115Text(data['access_token']),
      refreshToken: p115Text(data['refresh_token']),
      accessTokenExpiresAt:
          DateTime.now().toUtc().add(Duration(seconds: seconds)),
    );
  }

  Future<CloudCredential> _refresh(CloudCredential previous) async {
    final result = await _send('$_passport/refreshToken',
        form: {'refresh_token': previous.refreshToken!});
    return _tokens(p115Map(result['data']), previous);
  }

  void close() => _dio.close(force: true);
}

/// 扫描、播放器和下载任务各持有自己的客户端，续期时需要跨客户端串行化。
final class P115Session {
  P115Session(this.sourceId, this.store, {P115Api? api})
      : _api = api ?? P115Api();

  final String sourceId;
  final CloudCredentialStore store;
  final P115Api _api;
  static final _refreshLock = Lock();

  Future<CloudCredential> _read() async {
    final value = await store.read(sourceId);
    if (!hasP115Credential(value)) throw p115Login;
    return value!;
  }

  Future<void> authenticate(CloudCredential credential) async {
    if (!hasP115Credential(credential)) throw p115Login;
    final result = await _api._send('${P115Api.origin}/open/user/info',
        token: credential.accessToken);
    if (p115Id(p115Map(result['data'])['user_id']) != credential.userId) {
      throw p115Login;
    }
    await store.write(sourceId, credential);
  }

  Future<CloudCredential> _renew(CloudCredential previous) =>
      _refreshLock.synchronized(() async {
        final current = await _read();
        if (current.userId != previous.userId) throw p115Login;
        if (current.accessToken != previous.accessToken ||
            current.refreshToken != previous.refreshToken) {
          return current;
        }
        late CloudCredential next;
        try {
          next = await _api._refresh(current);
        } on P115Error catch (error) {
          if (!error.revoked) rethrow;
          // 终态错误停止使用旧令牌，保留来源绑定，供原账号重新扫码。
          next = CloudCredential(
              clientId: current.clientId, userId: current.userId);
        }
        final latest = await store.read(sourceId);
        if (latest?.refreshToken != current.refreshToken) throw p115Login;
        await store.write(sourceId, next);
        if (!hasP115Credential(next)) throw p115Login;
        return next;
      });

  Future<P115Map> request(
    String path, {
    Map<String, String>? query,
    Map<String, String>? form,
  }) async {
    var credential = await _read();
    final expiry = credential.accessTokenExpiresAt;
    if (expiry == null ||
        !expiry.isAfter(DateTime.now().add(const Duration(minutes: 1)))) {
      credential = await _renew(credential);
    }
    Future<P115Map> send() => _api._send('${P115Api.origin}/open/$path',
        token: credential.accessToken, query: query, form: form);
    try {
      return await send();
    } on P115Error catch (error) {
      // 仅在明确拒绝授权时重试一次。网络超时或未知提交结果绝不自动重发。
      if (!error.expired) rethrow;
      credential = await _renew(credential);
      return send();
    }
  }

  void close() => _api.close();
}

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:kanyingyin/modules/cloud/cloud_file_entry.dart';
import 'package:kanyingyin/modules/cloud/cloud_source.dart';
import 'package:kanyingyin/modules/cloud/magnet_link.dart';
import 'package:kanyingyin/services/cloud/core/cloud_core.dart';
import 'package:kanyingyin/services/cloud/openlist/openlist_models.dart';

part 'openlist_offline.dart';

class OpenListClient implements CloudDriveClient {
  OpenListClient({
    required CloudSource source,
    required CloudCredentialStore credentialStore,
    Dio? dio,
    bool allowSelfSignedCertificate = false,
  })  : _source = source,
        _credentialStore = credentialStore,
        _dio = dio ?? Dio() {
    _dio.options.baseUrl = normalizeBaseUrl(source.baseUrl);
    _dio.options.followRedirects = false;
    _dio.options.headers['User-Agent'] = _userAgent;
    _dio.options.connectTimeout = const Duration(seconds: 15);
    _dio.options.receiveTimeout = const Duration(seconds: 30);
    final local = OpenListAddress.isLocal(_dio.options.baseUrl);
    if (dio == null && (allowSelfSignedCertificate || local)) {
      _dio.httpClientAdapter = IOHttpClientAdapter(
          createHttpClient: () => OpenListAddress.createHttpClient(
              _dio.options.baseUrl,
              allowSelfSigned: allowSelfSignedCertificate));
    }
  }

  final CloudSource _source;
  final CloudCredentialStore _credentialStore;
  final Dio _dio;
  final _pending = <CancelToken>{};
  bool _closed = false;

  CancelToken _beginRequest() {
    if (_closed) {
      throw const CloudDriveException(CloudDriveErrorType.cancelled);
    }
    final token = CancelToken();
    _pending.add(token);
    return token;
  }

  static const _userAgent = 'KanYingYin/2.1 (Windows)';
  static const _providers115 = {'115 Open', '115 Cloud'};
  static String normalizeBaseUrl(String value) =>
      OpenListAddress.normalize(value);

  @override
  Future<void> authenticate(
    CloudSource source,
    CloudCredential credential,
  ) =>
      ensureAuthenticated(credential: credential);

  Future<void> ensureAuthenticated({CloudCredential? credential}) async {
    await _authenticated(credential);
  }

  Future<CloudCredential?> _authenticated(CloudCredential? credential) async {
    final current = credential ?? await _credentialStore.read(_source.id);
    OpenListAddress.checkAccount(_dio.options.baseUrl, current);
    if (current?.token?.isNotEmpty != true && _hasAccountCredential(current)) {
      return _login(current!);
    }
    if (credential != null) {
      await _credentialStore.write(_source.id, credential);
    }
    return current;
  }

  Future<CloudCredential> _login(CloudCredential credential) async {
    final request = _beginRequest();
    try {
      final response = await _dio.post<Object?>(
        '/api/auth/login',
        cancelToken: request,
        data: <String, Object?>{
          'username': credential.username ?? '',
          'password': credential.password ?? '',
        },
      );
      final data = _responseData(response.data, authenticationRequest: true);
      final token = data['token'];
      if (token is! String || token.isEmpty) {
        throw const CloudDriveException(CloudDriveErrorType.incompatible);
      }
      final updated = CloudCredential(
        openListEndpoint: _dio.options.baseUrl,
        username: credential.username,
        password: credential.password,
        cookie: credential.cookie,
        token: token,
      );
      await _credentialStore.write(_source.id, updated);
      return updated;
    } on CloudDriveException {
      rethrow;
    } on DioException catch (error) {
      throw _mapDioError(error, authenticationRequest: true);
    } on FormatException {
      throw const CloudDriveException(CloudDriveErrorType.incompatible);
    } finally {
      _pending.remove(request);
    }
  }

  @override
  Future<List<CloudFileEntry>> listDirectory(
    Object directory, {
    String password = '',
    bool refresh = false,
  }) =>
      _listing(_pathOf(directory), password: password, refresh: refresh);

  Future<List<CloudFileEntry>> _listing(String remotePath,
      {String password = '',
      bool refresh = false,
      bool requireWrite = false}) async {
    OpenListAddress.checkAccount(_dio.options.baseUrl, null,
        directoryPassword: password);
    const perPage = 100;
    var page = 1;
    final result = <CloudFileEntry>[];
    while (true) {
      final data = await _post(
        '/api/fs/list',
        <String, Object?>{
          'path': remotePath,
          'password': password,
          'page': page,
          'per_page': perPage,
          'refresh': refresh && page == 1,
        },
      );
      if (requireWrite && data['write'] != true) {
        throw const CloudDriveException(CloudDriveErrorType.permission);
      }
      OpenListListPage parsed;
      try {
        parsed = OpenListListPage.fromJson(data, parentPath: remotePath);
      } on FormatException {
        throw const CloudDriveException(CloudDriveErrorType.incompatible);
      }
      result.addAll(parsed.files.map((file) => file.entry));
      if (result.length >= parsed.total) break;
      if (parsed.files.isEmpty) {
        throw const CloudDriveException(CloudDriveErrorType.incompatible);
      }
      if (OpenListAddress.supports115(_source.baseUrl)) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
      page++;
    }
    return result;
  }

  Future<List<String>> verify115Roots(
      {required bool Function() cancelled,
      void Function()? onRateLimit}) async {
    final roots = _source.remoteRoots;
    final known = _source.openList115Roots.toSet();
    for (final root in roots) {
      if (cancelled()) break;
      if (root != roots.first) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
        if (cancelled()) break;
      }
      try {
        if (await directory115Provider(root) == null) {
          known.remove(root.path);
        } else {
          known.add(root.path);
        }
      } on Object catch (error) {
        // 临时离线时保留上一次核对的归属，限流时停止请求。
        if (error is CloudDriveException &&
            error.type == CloudDriveErrorType.rateLimited) {
          onRateLimit?.call();
          break;
        }
      }
    }
    return [
      for (final root in roots)
        if (known.contains(root.path)) root.path
    ];
  }

  Future<OpenListFile> _fetchFile(String remotePath) async {
    final data = await _post(
      '/api/fs/get',
      <String, Object?>{'path': remotePath, 'password': ''},
    );
    try {
      final file = OpenListFile.fromJson(data, remotePath: remotePath);
      if (file.entry.name.isEmpty || file.entry.remotePath.isEmpty) {
        throw const FormatException();
      }
      return file;
    } on FormatException {
      throw const CloudDriveException(CloudDriveErrorType.incompatible);
    }
  }

  @override
  Future<CloudFileEntry> getFile(Object file) async =>
      (await _fetchFile(_pathOf(file))).entry;

  @override
  Future<CloudPlaybackResource> resolvePlayback(Object reference) async {
    final file = await _fetchFile(_pathOf(reference));
    final raw = file.rawUrl;
    if (raw == null) {
      throw CloudDriveException(CloudDriveErrorType.incompatible,
          addressIssue: file.hasMalformedUrl
              ? CloudPlaybackAddressIssue.malformedLink
              : CloudPlaybackAddressIssue.missingLink);
    }
    if (raw.hasScheme && !const {'http', 'https'}.contains(raw.scheme)) {
      throw const CloudDriveException(CloudDriveErrorType.incompatible,
          addressIssue: CloudPlaybackAddressIssue.unsupportedProtocol);
    }
    if (!raw.hasScheme ||
        !raw.hasAuthority ||
        raw.host.isEmpty ||
        raw.userInfo.isNotEmpty) {
      throw const CloudDriveException(CloudDriveErrorType.incompatible,
          addressIssue: CloudPlaybackAddressIssue.malformedLink);
    }
    if (_providers115.contains(file.provider)) {
      if (!OpenListAddress.supports115(_source.baseUrl)) {
        throw const CloudDriveException(CloudDriveErrorType.invalidAddress,
            addressIssue: CloudPlaybackAddressIssue.unsupported115Source);
      }
      // 只使用当前服务实际给出的同源代理链接，不拼接路径或转发登录信息。
      if (OpenListAddress.isProxyUrl(_source.baseUrl, raw)) {
        return CloudPlaybackResource(
            uri: raw,
            networkRoute: PlaybackNetworkRoute.direct,
            transport: CloudPlaybackTransport.rangeRelay);
      }
      final uri = raw.scheme == 'http' && raw.port == 80
          ? raw.replace(scheme: 'https', port: 443)
          : raw;
      if (!isTrusted115Download(uri)) {
        throw CloudDriveException(CloudDriveErrorType.incompatible,
            addressIssue: CloudPlaybackAddressIssue.unsupported115Download,
            downloadHost: uri.host);
      }
      // 115 的下载地址绑定取链请求的 UA，不能把 OpenList 登录头发给下载站。
      return CloudPlaybackResource(
          uri: uri,
          headers: const {'User-Agent': _userAgent},
          transport: CloudPlaybackTransport.rangeRelay,
          networkRoute: PlaybackNetworkRoute.direct);
    }
    return CloudPlaybackResource(uri: raw, headers: file.headers);
  }

  static String _pathOf(Object reference) => switch (reference) {
        CloudRemoteRef(:final path) => path,
        String path => path,
        _ => throw ArgumentError.value(reference, 'reference'),
      };

  Future<Map<String, dynamic>> _post(String path, Map<String, Object?> body,
      {bool retryLogin = true, bool get = false}) async {
    final credential = await _authenticated(null);
    try {
      return await _postOnce(path, body, credential?.token, get: get);
    } on CloudDriveException catch (error) {
      final canRefresh = error.type == CloudDriveErrorType.authentication &&
          _hasAccountCredential(credential);
      if (!retryLogin || !canRefresh) rethrow;
      final refreshed = await _login(credential!);
      return _postOnce(path, body, refreshed.token, get: get);
    }
  }

  static bool _hasAccountCredential(CloudCredential? credential) =>
      (credential?.username?.isNotEmpty ?? false) &&
      (credential?.password?.isNotEmpty ?? false);

  Future<Map<String, dynamic>> _postOnce(
      String path, Map<String, Object?> body, String? token,
      {required bool get}) async {
    final request = _beginRequest();
    try {
      final response = await _dio.request<Object?>(
        path,
        cancelToken: request,
        data: get ? null : body,
        options:
            Options(method: get ? 'GET' : 'POST', headers: <String, Object?>{
          if (token?.isNotEmpty ?? false) 'Authorization': token,
        }),
      );
      return _responseData(response.data);
    } on CloudDriveException {
      rethrow;
    } on DioException catch (error) {
      throw _mapDioError(error);
    } on FormatException {
      throw const CloudDriveException(CloudDriveErrorType.incompatible);
    } finally {
      _pending.remove(request);
    }
  }

  static Map<String, dynamic> _responseData(
    Object? value, {
    bool authenticationRequest = false,
  }) {
    if (value is! Map) throw const FormatException();
    final response = Map<String, dynamic>.from(value);
    final code = response['code'];
    if (code is num && code.toInt() != 200) {
      if (RegExp(r'40140117|too many requests|请求过于频繁|访问频繁',
              caseSensitive: false)
          .hasMatch('${response['message']}')) {
        throw const CloudDriveException(CloudDriveErrorType.rateLimited);
      }
      if (!authenticationRequest &&
          _expiredLink.hasMatch('${response['message']}')) {
        throw const CloudDriveException(CloudDriveErrorType.expiredLink);
      }
      throw CloudDriveException(
        _mapStatus(
          code.toInt(),
          authenticationRequest: authenticationRequest,
        ),
      );
    }
    final data = response['data'];
    if (data is! Map) throw const FormatException();
    return Map<String, dynamic>.from(data);
  }

  static final _expiredLink = RegExp(
    r'(?:signature|download link|signed url|直链|下载链接|签名)\s*(?:has |is |已)?(?:expired|过期|失效)',
    caseSensitive: false,
  );

  static CloudDriveException _mapDioError(
    DioException error, {
    bool authenticationRequest = false,
  }) {
    if (CancelToken.isCancel(error)) {
      return const CloudDriveException(CloudDriveErrorType.cancelled);
    }
    final cause = error.error;
    if (error.type == DioExceptionType.connectionTimeout ||
        error.type == DioExceptionType.sendTimeout ||
        error.type == DioExceptionType.receiveTimeout) {
      return const CloudDriveException(CloudDriveErrorType.timeout);
    }
    if (error.type == DioExceptionType.badCertificate ||
        cause is HandshakeException ||
        cause.toString().toLowerCase().contains('certificate')) {
      return const CloudDriveException(CloudDriveErrorType.certificate);
    }
    if (cause is FormatException || cause is ArgumentError) {
      return const CloudDriveException(CloudDriveErrorType.invalidAddress);
    }
    final status = error.response?.statusCode;
    final body = error.response?.data;
    if (!authenticationRequest &&
        body is Map &&
        _expiredLink.hasMatch('${body['message']}')) {
      return const CloudDriveException(CloudDriveErrorType.expiredLink);
    }
    if (status != null) {
      return CloudDriveException(
        _mapStatus(
          status,
          authenticationRequest: authenticationRequest,
        ),
      );
    }
    return const CloudDriveException(CloudDriveErrorType.network);
  }

  static CloudDriveErrorType _mapStatus(
    int status, {
    bool authenticationRequest = false,
  }) =>
      switch (status) {
        400 when authenticationRequest => CloudDriveErrorType.authentication,
        401 => CloudDriveErrorType.authentication,
        403 => CloudDriveErrorType.permission,
        404 => CloudDriveErrorType.notFound,
        410 => CloudDriveErrorType.expiredLink,
        408 || 504 => CloudDriveErrorType.timeout,
        429 => CloudDriveErrorType.rateLimited,
        502 || 503 => CloudDriveErrorType.network,
        _ => CloudDriveErrorType.incompatible,
      };

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    for (final token in _pending) {
      token.cancel();
    }
    _pending.clear();
    _dio.close(force: true);
  }

  @override
  String toString() => 'OpenListClient(sourceId: ${_source.id})';
}

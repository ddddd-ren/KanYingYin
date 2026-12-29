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
      _dio.httpClientAdapter = IOHttpClientAdapter(createHttpClient: () {
        final client = HttpClient();
        if (local) client.findProxy = (_) => 'DIRECT';
        if (allowSelfSignedCertificate) {
          client.badCertificateCallback = (_, __, ___) => true;
        }
        return client;
      });
    }
  }

  final CloudSource _source;
  final CloudCredentialStore _credentialStore;
  final Dio _dio;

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
    try {
      final response = await _dio.post<Object?>(
        '/api/auth/login',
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
    }
  }

  @override
  Future<List<CloudFileEntry>> listDirectory(
    Object directory, {
    String password = '',
  }) =>
      _listing(_pathOf(directory), password: password);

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
      if (OpenListAddress.isLocal(_source.baseUrl)) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
      page++;
    }
    return result;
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
    if (raw == null ||
        !raw.hasAuthority ||
        raw.host.isEmpty ||
        raw.userInfo.isNotEmpty ||
        !const {'http', 'https'}.contains(raw.scheme)) {
      throw const CloudDriveException(CloudDriveErrorType.incompatible);
    }
    if (_providers115.contains(file.provider) &&
        OpenListAddress.isLocal(_source.baseUrl)) {
      final endpoint = Uri.parse(_dio.options.baseUrl);
      // 开启了 OpenList 本机代理时，沿用同源的签名代理链接。
      if (raw.origin == endpoint.origin &&
          raw.path.startsWith('${endpoint.path}/p/')) {
        return CloudPlaybackResource(
            uri: raw, networkRoute: PlaybackNetworkRoute.direct);
      }
      final uri = raw.scheme == 'http' && raw.port == 80
          ? raw.replace(scheme: 'https', port: 443)
          : raw;
      if (!isTrusted115Download(uri)) {
        throw const CloudDriveException(CloudDriveErrorType.incompatible);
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
    try {
      final response = await _dio.request<Object?>(
        path,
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

  static CloudDriveException _mapDioError(
    DioException error, {
    bool authenticationRequest = false,
  }) {
    final cause = error.error;
    if (error.type == DioExceptionType.badCertificate ||
        cause is HandshakeException ||
        cause.toString().toLowerCase().contains('certificate')) {
      return const CloudDriveException(CloudDriveErrorType.certificate);
    }
    if (cause is FormatException || cause is ArgumentError) {
      return const CloudDriveException(CloudDriveErrorType.invalidAddress);
    }
    final status = error.response?.statusCode;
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
        429 => CloudDriveErrorType.rateLimited,
        _ => CloudDriveErrorType.incompatible,
      };

  @override
  Future<void> close() async => _dio.close(force: true);

  @override
  String toString() => 'OpenListClient(sourceId: ${_source.id})';
}

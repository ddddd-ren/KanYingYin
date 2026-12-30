import 'dart:io';

import 'package:kanyingyin/services/cloud/cloud_credential_store.dart';
import 'package:kanyingyin/services/cloud/cloud_drive_client.dart';

abstract final class OpenListAddress {
  static const local = 'http://127.0.0.1:5244';

  static String normalize(String value) {
    final text = value.trim().replaceFirst(RegExp(r'/+$'), '');
    final uri = Uri.tryParse(text);
    if (uri == null ||
        !uri.hasAuthority ||
        uri.host.isEmpty ||
        !const {'http', 'https'}.contains(uri.scheme) ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        uri.port < 1 ||
        uri.port > 65535 ||
        RegExp(r'[\s\\@]').hasMatch(text) ||
        text.split('://').length != 2 ||
        text.split('://').last.split('/').first.contains('%')) {
      throw const CloudDriveException(CloudDriveErrorType.invalidAddress);
    }
    // 将 localhost 固定到回环地址，避免代理和名称解析改变实际目标。
    return (uri.host == 'localhost' ? uri.replace(host: '127.0.0.1') : uri)
        .toString();
  }

  static bool isLocal(String value) {
    try {
      return const {'127.0.0.1', '::1'}
          .contains(Uri.parse(normalize(value)).host);
    } on CloudDriveException {
      return false;
    }
  }

  static bool supports115(String value) {
    try {
      return isLocal(value) || Uri.parse(normalize(value)).scheme == 'https';
    } on CloudDriveException {
      return false;
    }
  }

  static bool isProxyUrl(String address, Uri uri) {
    final endpoint = Uri.parse(normalize(address));
    return uri.hasAuthority &&
        uri.userInfo.isEmpty &&
        !uri.hasFragment &&
        uri.scheme == endpoint.scheme &&
        uri.host == endpoint.host &&
        uri.port == endpoint.port &&
        uri.path.startsWith('${endpoint.path}/p/') &&
        !uri.pathSegments.any((part) =>
            part == '..' || part.contains('/') || part.contains(r'\'));
  }

  // 自签名证书的例外只适用于用户已选择的服务地址，不能扩展到下载站。
  static HttpClient createHttpClient(String address,
      {required bool allowSelfSigned}) {
    final endpoint = Uri.parse(normalize(address));
    final client = HttpClient();
    if (isLocal(address)) client.findProxy = (_) => 'DIRECT';
    if (allowSelfSigned) {
      client.badCertificateCallback =
          (_, host, port) => host == endpoint.host && port == endpoint.port;
    }
    return client;
  }

  /// 服务探测不读取已保存的账号，不跟随跳转，也不触发网盘扫描。
  static Future<bool> pingLocal(String value) async {
    if (!isLocal(value)) return false;
    final client = HttpClient()
      ..findProxy = ((_) => 'DIRECT')
      ..connectionTimeout = const Duration(seconds: 2);
    try {
      final request =
          await client.getUrl(Uri.parse('${normalize(value)}/ping'));
      request.followRedirects = false;
      final response =
          await request.close().timeout(const Duration(seconds: 2));
      if (response.statusCode != 200 || response.contentLength > 32) {
        return false;
      }
      final bytes = await response
          .expand((part) => part)
          .take(33)
          .toList()
          .timeout(const Duration(seconds: 2));
      return String.fromCharCodes(bytes).trim() == 'pong';
    } on Object {
      return false;
    } finally {
      client.close(force: true);
    }
  }

  static void checkAccount(String value, CloudCredential? credential,
      {String directoryPassword = ''}) {
    if (credential?.openListEndpoint != null &&
        credential!.openListEndpoint != normalize(value)) {
      throw const CloudDriveException(CloudDriveErrorType.authentication);
    }
    if (Uri.parse(value).scheme != 'https' &&
        !isLocal(value) &&
        (credential?.isEmpty == false || directoryPassword.isNotEmpty)) {
      throw const CloudDriveException(CloudDriveErrorType.invalidAddress);
    }
  }
}

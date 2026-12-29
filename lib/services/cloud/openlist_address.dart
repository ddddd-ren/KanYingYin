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

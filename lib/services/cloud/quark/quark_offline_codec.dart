import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// 夸克云下载的 WG 传输格式。版本和参数仅用于协议互通，不能用于本地保密。
/// https://github.com/TabNahida/QuarkPlusPlus/blob/main/docs/protocol.md
abstract final class QuarkOfflineCodec {
  static const _version = 14100;
  static final _parameter = ascii.encode('e21247a68938d36f');
  static final _cipher = AesCbc.with128bits(macAlgorithm: MacAlgorithm.empty);

  static Future<String> encode(String payload) async {
    final box = await _cipher.encrypt(
      utf8.encode(payload),
      secretKey: SecretKey(_parameter),
      nonce: _parameter,
    );
    return base64Encode([_version >> 8, _version & 255, ...box.cipherText]);
  }

  static Future<String> decode(String payload) async {
    final bytes = base64Decode(payload.trim());
    if (bytes.length < 18 ||
        (bytes.length - 2) % 16 != 0 ||
        ByteData.sublistView(bytes).getUint16(0) != _version) {
      throw const FormatException('夸克云下载版本不兼容');
    }
    final data = await _cipher.decrypt(
      SecretBox(
        Uint8List.sublistView(bytes, 2),
        nonce: _parameter,
        mac: Mac.empty,
      ),
      secretKey: SecretKey(_parameter),
    );
    return utf8.decode(data);
  }
}

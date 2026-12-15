import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// 局域网设备同步的最小传输层。仅接受明确配对的设备，内容使用 AES-GCM 加密。
class LanSync {
  LanSync({
    required this.name,
    required Future<Map<String, Object?>?> Function(
      Map<String, Object?>? incoming,
    ) exchange,
    String? id,
    Random? random,
  })  : _exchange = exchange,
        id = id ?? _randomId(random ?? Random.secure());

  final String name;
  final String id;
  final Future<Map<String, Object?>?> Function(
    Map<String, Object?>? incoming,
  ) _exchange;
  final Random _random = Random.secure();
  final Map<String, _LanPeer> _peers = <String, _LanPeer>{};
  final Map<String, Future<bool> Function(Map<String, Object?>)> _invites =
      <String, Future<bool> Function(Map<String, Object?>)>{};
  HttpServer? _server;

  int get port => _server?.port ?? 0;
  Iterable<LanSyncPeer> get peers => _peers.values.map((peer) => peer.info);

  static String _randomId(Random random) => List<String>.generate(
        16,
        (_) => random.nextInt(16).toRadixString(16),
      ).join();

  static bool isLocal(String address) {
    final ip = InternetAddress.tryParse(address);
    if (ip == null) return false;
    if (ip.type == InternetAddressType.IPv4) {
      final parts = ip.address.split('.').map(int.parse).toList();
      return parts[0] == 10 ||
          parts[0] == 127 ||
          (parts[0] == 172 && parts[1] >= 16 && parts[1] <= 31) ||
          (parts[0] == 192 && parts[1] == 168);
    }
    return ip.address == '::1' || ip.address.toLowerCase().startsWith('fd');
  }

  String invite(Future<bool> Function(Map<String, Object?> request) onPair) {
    final code = List<String>.generate(
      8,
      (_) => _random.nextInt(10).toString(),
    ).join();
    _invites
      ..clear()
      ..[code] = onPair;
    return code;
  }

  Future<void> listen(InternetAddress address, int port) async {
    _server = await HttpServer.bind(address, port, shared: true);
    unawaited(_serve(_server!));
  }

  Future<void> _serve(HttpServer server) async {
    await for (final request in server) {
      try {
        if (request.method != 'POST') {
          request.response.statusCode = HttpStatus.methodNotAllowed;
          await request.response.close();
          continue;
        }
        final body = await utf8.decoder.bind(request).join();
        final decoded = jsonDecode(body);
        if (decoded is! Map) throw const FormatException('invalid request');
        final operation = decoded['op'];
        if (operation == 'pair') {
          await _handlePair(request, Map<String, Object?>.from(decoded));
        } else if (operation == 'sync') {
          await _handleSync(request, Map<String, Object?>.from(decoded));
        } else {
          request.response.statusCode = HttpStatus.notFound;
          await request.response.close();
        }
      } on Object {
        request.response
          ..statusCode = HttpStatus.badRequest
          ..headers.contentType = ContentType.json;
        request.response.write(jsonEncode({'error': 'invalid_request'}));
        await request.response.close();
      }
    }
  }

  Future<void> _handlePair(
    HttpRequest request,
    Map<String, Object?> body,
  ) async {
    final rawCode = body['code'];
    final peerId = body['peerId']?.toString() ?? '';
    final peerName = body['name']?.toString() ?? '';
    final code = rawCode is String ? rawCode : null;
    final callback = code == null ? null : _invites.remove(code);
    if (callback == null || peerId.isEmpty) {
      request.response
        ..statusCode = HttpStatus.unauthorized
        ..headers.contentType = ContentType.json;
      request.response.write(jsonEncode({'error': 'pairing_rejected'}));
      await request.response.close();
      return;
    }
    final accepted = await callback(<String, Object?>{
      'id': peerId,
      'name': peerName,
      'address': request.connectionInfo?.remoteAddress.address ?? '',
    });
    if (!accepted) {
      if (code != null && !_invites.containsKey(code)) {
        _invites[code] = callback;
      }
      request.response
        ..statusCode = HttpStatus.forbidden
        ..headers.contentType = ContentType.json;
      request.response.write(jsonEncode({'error': 'pairing_rejected'}));
      await request.response.close();
      return;
    }
    final key = await _keyFor(code!);
    _peers[peerId] = _LanPeer(
      id: peerId,
      name: peerName,
      host: request.connectionInfo?.remoteAddress.address ?? '',
      port: body['port'] is int ? body['port'] as int : 0,
      key: key,
    );
    request.response.headers.contentType = ContentType.json;
    request.response.write(jsonEncode(<String, Object?>{
      'id': id,
      'name': name,
      'port': port,
      'token': base64UrlEncode(key),
    }));
    await request.response.close();
  }

  Future<void> _handleSync(
    HttpRequest request,
    Map<String, Object?> body,
  ) async {
    final peerId = body['peerId']?.toString() ?? '';
    final peer = _peers[peerId];
    if (peer == null) {
      request.response
        ..statusCode = HttpStatus.forbidden
        ..headers.contentType = ContentType.json;
      request.response.write(jsonEncode({'error': 'not_paired'}));
      await request.response.close();
      return;
    }
    final encrypted = body['payload'];
    if (encrypted is! Map) throw const FormatException('invalid payload');
    final incoming = await _decrypt(
      Map<String, Object?>.from(encrypted),
      peer.key,
    );
    final response = await _exchange(incoming);
    final encryptedResponse =
        response == null ? null : await _encrypt(response, peer.key);
    request.response.headers.contentType = ContentType.json;
    request.response.write(jsonEncode(<String, Object?>{
      'payload': encryptedResponse,
    }));
    await request.response.close();
  }

  Future<void> pair(String host, int port, String code) async {
    if (code.length != 8 || !RegExp(r'^\d{8}$').hasMatch(code)) {
      throw const FormatException('配对码无效');
    }
    final client = HttpClient();
    try {
      final request = await client.post(host, port, '/');
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode(<String, Object?>{
        'op': 'pair',
        'code': code,
        'peerId': id,
        'name': name,
        'port': this.port,
      }));
      final response = await request.close();
      final decoded = jsonDecode(await response.transform(utf8.decoder).join());
      if (response.statusCode != HttpStatus.ok || decoded is! Map) {
        throw StateError('配对被拒绝');
      }
      final remoteId = decoded['id']?.toString() ?? '';
      final key =
          Uint8List.fromList(base64Url.decode(decoded['token'] as String));
      if (remoteId.isEmpty || key.length != 32) {
        throw StateError('配对响应无效');
      }
      _peers[remoteId] = _LanPeer(
        id: remoteId,
        name: decoded['name']?.toString() ?? '设备',
        host: host,
        port: decoded['port'] is int ? decoded['port'] as int : port,
        key: key,
      );
    } finally {
      client.close(force: true);
    }
  }

  Future<void> sync(String peerId) async {
    final peer = _peers[peerId];
    if (peer == null) throw StateError('设备尚未配对');
    final outgoing = await _exchange(null);
    final client = HttpClient();
    try {
      final request = await client.post(peer.host, peer.port, '/');
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode(<String, Object?>{
        'op': 'sync',
        'peerId': id,
        'payload': await _encrypt(outgoing ?? <String, Object?>{}, peer.key),
      }));
      final response = await request.close();
      final decoded = jsonDecode(await response.transform(utf8.decoder).join());
      if (response.statusCode != HttpStatus.ok || decoded is! Map) {
        throw StateError('同步传输失败');
      }
      final encrypted = decoded['payload'];
      if (encrypted is Map) {
        final incoming = await _decrypt(
          Map<String, Object?>.from(encrypted),
          peer.key,
        );
        await _exchange(incoming);
      }
    } finally {
      client.close(force: true);
    }
  }

  Future<void> unpair(String peerId) async => _peers.remove(peerId);
  Future<void> close() async {
    await _server?.close(force: true);
    _server = null;
    _peers.clear();
  }

  Future<Uint8List> _keyFor(String code) async => Uint8List.fromList(
      (await Sha256().hash(utf8.encode('kanyingyin-lan:$code'))).bytes);

  Future<Map<String, Object?>> _encrypt(
    Map<String, Object?> value,
    Uint8List key,
  ) async {
    final cipher = AesGcm.with256bits();
    final secret = SecretKeyData(key);
    final box = await cipher.encrypt(
      utf8.encode(jsonEncode(value)),
      secretKey: secret,
      nonce: Uint8List.fromList(
        List<int>.generate(12, (_) => _random.nextInt(256)),
      ),
    );
    return <String, Object?>{
      'nonce': base64UrlEncode(box.nonce),
      'ciphertext': base64UrlEncode(box.cipherText),
      'mac': base64UrlEncode(box.mac.bytes),
    };
  }

  Future<Map<String, Object?>> _decrypt(
    Map<String, Object?> value,
    Uint8List key,
  ) async {
    final clear = await AesGcm.with256bits().decrypt(
      SecretBox(
        base64Url.decode(value['ciphertext'] as String),
        nonce: base64Url.decode(value['nonce'] as String),
        mac: Mac(base64Url.decode(value['mac'] as String)),
      ),
      secretKey: SecretKeyData(key),
    );
    final decoded = jsonDecode(utf8.decode(clear));
    if (decoded is! Map) {
      throw const FormatException('invalid encrypted payload');
    }
    return Map<String, Object?>.from(decoded);
  }
}

class LanSyncPeer {
  const LanSyncPeer({
    required this.id,
    required this.name,
  });

  final String id;
  final String name;
}

class _LanPeer {
  _LanPeer({
    required this.id,
    required this.name,
    required this.host,
    required this.port,
    required this.key,
  });

  final String id;
  final String name;
  final String host;
  final int port;
  final Uint8List key;
  LanSyncPeer get info => LanSyncPeer(id: id, name: name);
}

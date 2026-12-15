import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:synchronized/synchronized.dart';

/// 局域网设备同步传输层。配对令牌只用于本地证明，数据密钥通过 X25519 协商。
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

  static const Duration _inviteLifetime = Duration(minutes: 5);
  static const Duration _challengeLifetime = Duration(seconds: 30);
  static const int _maximumBodyBytes = 8 * 1024 * 1024;
  static const int _maximumChallenges = 16;
  static const String _protocolContext = 'kanyingyin-device-sync-v2';

  final String name;
  final String id;
  final Future<Map<String, Object?>?> Function(
    Map<String, Object?>? incoming,
  ) _exchange;
  final Random _random = Random.secure();
  final Map<String, _LanPeer> _peers = <String, _LanPeer>{};
  final Map<String, _PairInvite> _invites = <String, _PairInvite>{};
  final Map<String, _PairChallenge> _pairChallenges =
      <String, _PairChallenge>{};
  final Set<String> _pairingInvites = <String>{};
  final Map<String, DateTime> _lastPairAttemptByAddress = <String, DateTime>{};
  HttpServer? _server;
  int? _advertisedPort;

  int get port => _server?.port ?? 0;
  int get advertisedPort => _advertisedPort ?? port;
  Iterable<LanSyncPeer> get peers => _peers.values.map((peer) => peer.info);

  static String _randomId(Random random) =>
      base64UrlEncode(_randomBytes(random, 16)).replaceAll('=', '');

  static Uint8List _randomBytes(Random random, int length) =>
      Uint8List.fromList(
        List<int>.generate(length, (_) => random.nextInt(256)),
      );

  static bool isLocal(String address) {
    final ip = InternetAddress.tryParse(address);
    if (ip == null) return false;
    if (ip.type == InternetAddressType.IPv4) {
      final parts = ip.address.split('.').map(int.parse).toList();
      return parts[0] == 10 ||
          parts[0] == 127 ||
          (parts[0] == 172 && parts[1] >= 16 && parts[1] <= 31) ||
          (parts[0] == 192 && parts[1] == 168) ||
          (parts[0] == 169 && parts[1] == 254);
    }
    final normalized = ip.address.toLowerCase();
    return normalized == '::1' ||
        normalized.startsWith('fd') ||
        normalized.startsWith('fc') ||
        normalized.startsWith('fe80:') ||
        normalized.startsWith('::ffff:127.');
  }

  /// 生成一次性邀请。令牌由公开邀请编号和 256 位随机秘密组成。
  String invite(Future<bool> Function(Map<String, Object?> request) onPair) {
    if (_pairingInvites.isNotEmpty) {
      throw StateError('请先完成当前配对请求');
    }
    _expireInvites();
    _clearInvites();
    _clearPairChallenges();
    final inviteId = _randomId(_random);
    final secret = _randomBytes(_random, 32);
    _invites[inviteId] = _PairInvite(
      secret: secret,
      onPair: onPair,
      expiresAt: DateTime.now().add(_inviteLifetime),
    );
    return '$inviteId.${base64UrlEncode(secret).replaceAll('=', '')}';
  }

  Future<void> listen(
    InternetAddress address,
    int port, {
    int? advertisedPort,
  }) async {
    if (_server != null) throw StateError('局域网同步已启动');
    if (advertisedPort != null &&
        (advertisedPort < 1 || advertisedPort > 65535)) {
      throw const FormatException('同步端口无效');
    }
    _server = await HttpServer.bind(address, port, shared: true);
    _advertisedPort = advertisedPort;
    unawaited(_serve(_server!));
  }

  Future<void> _serve(HttpServer server) async {
    await for (final request in server) {
      unawaited(_handleRequest(request));
    }
  }

  Future<void> _handleRequest(HttpRequest request) async {
    try {
      if (request.method != 'POST') {
        await _writeError(request, HttpStatus.methodNotAllowed, 'method');
        return;
      }
      final body = await _readJson(request);
      switch (body['op']) {
        case 'pair_start':
          await _handlePairStart(request, body);
          break;
        case 'pair_finish':
          await _handlePairFinish(request, body);
          break;
        case 'sync':
          await _handleSync(request, body);
          break;
        default:
          await _writeError(request, HttpStatus.notFound, 'unknown_operation');
      }
    } on _RequestTooLarge {
      await _writeError(request, HttpStatus.requestEntityTooLarge, 'too_large');
    } on TimeoutException {
      await _writeError(request, HttpStatus.requestTimeout, 'timeout');
    } on Object {
      await _writeError(request, HttpStatus.badRequest, 'invalid_request');
    }
  }

  Future<Map<String, Object?>> _readJson(HttpRequest request) async {
    final bytes = <int>[];
    await for (final chunk
        in request.timeout(const Duration(seconds: 30), onTimeout: (sink) {
      sink.addError(TimeoutException('请求读取超时'));
      sink.close();
    })) {
      if (bytes.length + chunk.length > _maximumBodyBytes) {
        throw const _RequestTooLarge();
      }
      bytes.addAll(chunk);
    }
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is! Map) throw const FormatException('invalid request');
    return Map<String, Object?>.from(decoded);
  }

  Future<void> _handlePairStart(
    HttpRequest request,
    Map<String, Object?> body,
  ) async {
    final inviteId = body['inviteId'];
    final peerId = body['peerId'];
    final peerName = body['name'];
    final peerPort = body['port'];
    final publicKey = _decodeBytes(body['publicKey'], expectedLength: 32);
    final clientNonce = _decodeBytes(body['clientNonce'], expectedLength: 32);
    final remoteAddress = request.connectionInfo?.remoteAddress.address ?? '';
    _expireInvites();
    final invite = inviteId is String ? _invites[inviteId] : null;
    if (!isLocal(remoteAddress) ||
        invite == null ||
        inviteId is! String ||
        peerId is! String ||
        peerId.isEmpty ||
        peerId.length > 128 ||
        peerName is! String ||
        peerName.isEmpty ||
        peerName.length > 128 ||
        peerPort is! int ||
        peerPort < 1 ||
        peerPort > 65535 ||
        publicKey == null ||
        clientNonce == null ||
        _pairChallenges.length >= _maximumChallenges) {
      await _writeError(request, HttpStatus.unauthorized, 'pairing_rejected');
      return;
    }
    final previousAttempt = _lastPairAttemptByAddress[remoteAddress];
    final now = DateTime.now();
    _lastPairAttemptByAddress.removeWhere(
      (_, timestamp) => now.difference(timestamp) > const Duration(minutes: 1),
    );
    if (previousAttempt != null &&
        now.difference(previousAttempt) < const Duration(seconds: 1)) {
      await _writeError(request, HttpStatus.tooManyRequests, 'try_later');
      return;
    }
    _lastPairAttemptByAddress[remoteAddress] = now;

    final keyPair = await X25519().newKeyPair();
    final serverPublicKey = await keyPair.extractPublicKey();
    final challengeId = _randomId(_random);
    final serverNonce = _randomBytes(_random, 32);
    _pairChallenges[challengeId] = _PairChallenge(
      inviteId: inviteId,
      peerId: peerId,
      peerName: peerName,
      peerAddress: remoteAddress,
      peerPort: peerPort,
      clientPublicKey: publicKey,
      clientNonce: clientNonce,
      serverPublicKey: Uint8List.fromList(serverPublicKey.bytes),
      serverNonce: serverNonce,
      keyPair: keyPair,
      expiresAt: now.add(_challengeLifetime),
    );
    request.response.headers.contentType = ContentType.json;
    request.response.write(jsonEncode(<String, Object?>{
      'challengeId': challengeId,
      'peerId': id,
      'name': name,
      'port': advertisedPort,
      'publicKey': base64UrlEncode(serverPublicKey.bytes),
      'serverNonce': base64UrlEncode(serverNonce),
    }));
    await request.response.close();
  }

  Future<void> _handlePairFinish(
    HttpRequest request,
    Map<String, Object?> body,
  ) async {
    final challengeId = body['challengeId'];
    final peerId = body['peerId'];
    final proof = _decodeBytes(body['proof'], expectedLength: 32);
    _expireInvites();
    final challenge =
        challengeId is String ? _pairChallenges.remove(challengeId) : null;
    final invite = challenge == null ? null : _invites[challenge.inviteId];
    if (challenge == null ||
        invite == null ||
        proof == null ||
        peerId != challenge.peerId ||
        challenge.expiresAt.isBefore(DateTime.now()) ||
        _pairingInvites.contains(challenge.inviteId)) {
      challenge?.keyPair.destroy();
      await _writeError(request, HttpStatus.unauthorized, 'pairing_rejected');
      return;
    }

    _pairingInvites.add(challenge.inviteId);
    _DirectionalKeys? pendingDirectionalKeys;
    var directionalKeysTransferred = false;
    try {
      final transcript = _transcript(
        inviteId: challenge.inviteId,
        challengeId: challengeId as String,
        clientId: challenge.peerId,
        clientName: challenge.peerName,
        clientPort: challenge.peerPort,
        serverId: id,
        serverName: name,
        serverPort: advertisedPort,
        clientPublicKey: challenge.clientPublicKey,
        clientNonce: challenge.clientNonce,
        serverPublicKey: challenge.serverPublicKey,
        serverNonce: challenge.serverNonce,
      );
      final expectedProof = await _proof(invite.secret, 'client', transcript);
      if (!_constantTimeEquals(proof, expectedProof)) {
        await _writeError(request, HttpStatus.unauthorized, 'pairing_rejected');
        return;
      }
      final sharedSecret = await X25519().sharedSecretKey(
        keyPair: challenge.keyPair,
        remotePublicKey: SimplePublicKey(
          challenge.clientPublicKey,
          type: KeyPairType.x25519,
        ),
      );
      final directionalKeys = await _deriveDirectionalKeys(
        sharedSecret,
        transcript,
      );
      pendingDirectionalKeys = directionalKeys;
      final accepted = await invite.onPair(<String, Object?>{
        'id': challenge.peerId,
        'name': challenge.peerName,
        'address': challenge.peerAddress,
      }).timeout(const Duration(seconds: 45), onTimeout: () => false);
      if (!accepted) {
        await _writeError(request, HttpStatus.forbidden, 'pairing_rejected');
        return;
      }

      if (!identical(_invites[challenge.inviteId], invite) ||
          _server == null ||
          invite.expiresAt.isBefore(DateTime.now())) {
        await _writeError(request, HttpStatus.forbidden, 'pairing_rejected');
        return;
      }

      final serverProof = await _proof(invite.secret, 'server', transcript);
      if (!identical(_invites[challenge.inviteId], invite) ||
          _server == null ||
          invite.expiresAt.isBefore(DateTime.now())) {
        serverProof.fillRange(0, serverProof.length, 0);
        await _writeError(request, HttpStatus.forbidden, 'pairing_rejected');
        return;
      }
      _invites.remove(challenge.inviteId);
      invite.destroy();
      _peers[challenge.peerId] = _LanPeer(
        id: challenge.peerId,
        name: challenge.peerName,
        host: challenge.peerAddress,
        port: challenge.peerPort,
        outboundKey: directionalKeys.serverToClient,
        inboundKey: directionalKeys.clientToServer,
      );
      directionalKeysTransferred = true;
      request.response.headers.contentType = ContentType.json;
      request.response.write(jsonEncode(<String, Object?>{
        'peerId': id,
        'name': name,
        'port': advertisedPort,
        'proof': base64UrlEncode(serverProof),
      }));
      await request.response.close();
    } finally {
      if (!directionalKeysTransferred) {
        pendingDirectionalKeys?.destroy();
      }
      challenge.keyPair.destroy();
      _pairingInvites.remove(challenge.inviteId);
      if (invite.expiresAt.isBefore(DateTime.now()) &&
          identical(_invites[challenge.inviteId], invite)) {
        _invites.remove(challenge.inviteId);
        invite.destroy();
      }
    }
  }

  Future<void> _handleSync(
    HttpRequest request,
    Map<String, Object?> body,
  ) async {
    final peerId = body['peerId'];
    final peer = peerId is String ? _peers[peerId] : null;
    final packet = body['packet'];
    if (peer == null || packet is! Map) {
      await _writeError(request, HttpStatus.forbidden, 'not_paired');
      return;
    }
    await peer.lock.synchronized(() async {
      final incoming = await _decryptPacket(
        Map<String, Object?>.from(packet),
        peer.inboundKey,
        senderId: peer.id,
        receiverId: id,
        lastReceivedCounter: peer.lastReceivedCounter,
      );
      peer.lastReceivedCounter = incoming.counter;
      final response = await _exchange(incoming.value);
      final encryptedResponse = response == null
          ? null
          : await _encryptPacket(
              response,
              peer.outboundKey,
              senderId: id,
              receiverId: peer.id,
              counter: ++peer.sentCounter,
            );
      request.response.headers.contentType = ContentType.json;
      request.response.write(jsonEncode(<String, Object?>{
        'packet': encryptedResponse,
      }));
      await request.response.close();
    });
  }

  Future<void> pair(String host, int port, String token) async {
    final parsedHost = InternetAddress.tryParse(host);
    final tokenParts = token.trim().split('.');
    final inviteId = tokenParts.length == 2 ? tokenParts.first : '';
    final secret = tokenParts.length == 2
        ? _decodeBytes(tokenParts.last, expectedLength: 32)
        : null;
    if (parsedHost == null ||
        !isLocal(parsedHost.address) ||
        port < 1 ||
        port > 65535 ||
        inviteId.isEmpty ||
        secret == null) {
      throw const FormatException('局域网地址或邀请令牌无效');
    }

    final client = _newHttpClient();
    SimpleKeyPair? clientKeyPair;
    try {
      final algorithm = X25519();
      clientKeyPair = await algorithm.newKeyPair();
      final clientPublicKey = await clientKeyPair.extractPublicKey();
      final clientNonce = _randomBytes(_random, 32);
      final startRequest = await client.post(host, port, '/');
      startRequest.headers.contentType = ContentType.json;
      startRequest.write(jsonEncode(<String, Object?>{
        'op': 'pair_start',
        'inviteId': inviteId,
        'peerId': id,
        'name': name,
        'port': this.port,
        'publicKey': base64UrlEncode(clientPublicKey.bytes),
        'clientNonce': base64UrlEncode(clientNonce),
      }));
      final startResponse = await startRequest.close();
      final startBody = await _readResponseJson(startResponse);
      if (startResponse.statusCode != HttpStatus.ok || startBody == null) {
        throw StateError('配对请求被拒绝');
      }
      final challengeId = startBody['challengeId'];
      final remoteId = startBody['peerId'];
      final remoteName = startBody['name'];
      final remotePort = startBody['port'];
      final serverPublicKey =
          _decodeBytes(startBody['publicKey'], expectedLength: 32);
      final serverNonce =
          _decodeBytes(startBody['serverNonce'], expectedLength: 32);
      if (challengeId is! String ||
          remoteId is! String ||
          remoteId.isEmpty ||
          remoteName is! String ||
          remotePort is! int ||
          remotePort < 1 ||
          remotePort > 65535 ||
          serverPublicKey == null ||
          serverNonce == null) {
        throw StateError('配对响应无效');
      }
      final transcript = _transcript(
        inviteId: inviteId,
        challengeId: challengeId,
        clientId: id,
        clientName: name,
        clientPort: this.port,
        serverId: remoteId,
        serverName: remoteName,
        serverPort: remotePort,
        clientPublicKey: Uint8List.fromList(clientPublicKey.bytes),
        clientNonce: clientNonce,
        serverPublicKey: serverPublicKey,
        serverNonce: serverNonce,
      );
      final clientProof = await _proof(secret, 'client', transcript);
      final finishRequest = await client.post(host, port, '/');
      finishRequest.headers.contentType = ContentType.json;
      finishRequest.write(jsonEncode(<String, Object?>{
        'op': 'pair_finish',
        'challengeId': challengeId,
        'peerId': id,
        'proof': base64UrlEncode(clientProof),
      }));
      final finishResponse = await finishRequest.close();
      final finishBody = await _readResponseJson(finishResponse);
      if (finishResponse.statusCode != HttpStatus.ok || finishBody == null) {
        throw StateError('对方拒绝了配对请求');
      }
      final remoteProof = _decodeBytes(finishBody['proof'], expectedLength: 32);
      final expectedRemoteProof = await _proof(secret, 'server', transcript);
      if (remoteProof == null ||
          !_constantTimeEquals(remoteProof, expectedRemoteProof) ||
          finishBody['peerId'] != remoteId ||
          finishBody['port'] != remotePort) {
        throw StateError('配对认证失败');
      }
      final sharedSecret = await algorithm.sharedSecretKey(
        keyPair: clientKeyPair,
        remotePublicKey: SimplePublicKey(
          serverPublicKey,
          type: KeyPairType.x25519,
        ),
      );
      final directionalKeys = await _deriveDirectionalKeys(
        sharedSecret,
        transcript,
      );
      _peers[remoteId] = _LanPeer(
        id: remoteId,
        name: remoteName,
        host: parsedHost.address,
        port: remotePort,
        outboundKey: directionalKeys.clientToServer,
        inboundKey: directionalKeys.serverToClient,
      );
    } finally {
      clientKeyPair?.destroy();
      client.close(force: true);
    }
  }

  Future<void> sync(String peerId) async {
    final peer = _peers[peerId];
    if (peer == null) throw StateError('设备尚未配对');
    await peer.lock.synchronized(() async {
      final outgoing = await _exchange(null) ?? <String, Object?>{};
      final client = _newHttpClient();
      try {
        final request = await client.post(peer.host, peer.port, '/');
        request.headers.contentType = ContentType.json;
        request.write(jsonEncode(<String, Object?>{
          'op': 'sync',
          'peerId': id,
          'packet': await _encryptPacket(
            outgoing,
            peer.outboundKey,
            senderId: id,
            receiverId: peer.id,
            counter: ++peer.sentCounter,
          ),
        }));
        final response = await request.close();
        final decoded = await _readResponseJson(response);
        if (response.statusCode != HttpStatus.ok || decoded == null) {
          throw StateError('同步传输失败');
        }
        final encrypted = decoded['packet'];
        if (encrypted is Map) {
          final incoming = await _decryptPacket(
            Map<String, Object?>.from(encrypted),
            peer.inboundKey,
            senderId: peer.id,
            receiverId: id,
            lastReceivedCounter: peer.lastReceivedCounter,
          );
          peer.lastReceivedCounter = incoming.counter;
          await _exchange(incoming.value);
        }
      } finally {
        client.close(force: true);
      }
    });
  }

  Future<void> unpair(String peerId) async {
    _peers.remove(peerId)?.destroy();
  }

  Future<void> close() async {
    await _server?.close(force: true);
    _server = null;
    _advertisedPort = null;
    for (final peer in _peers.values) {
      peer.destroy();
    }
    _peers.clear();
    _clearInvites();
    _clearPairChallenges();
    _pairingInvites.clear();
    _lastPairAttemptByAddress.clear();
  }

  static HttpClient _newHttpClient() => HttpClient()
    ..connectionTimeout = const Duration(seconds: 10)
    ..idleTimeout = const Duration(seconds: 30)
    ..maxConnectionsPerHost = 4;

  static Future<Map<String, Object?>?> _readResponseJson(
    HttpClientResponse response,
  ) async {
    if (response.contentLength > _maximumBodyBytes) {
      throw const FormatException('同步响应超过大小限制');
    }
    final bytes = <int>[];
    await for (final chunk in response.timeout(const Duration(seconds: 30))) {
      if (bytes.length + chunk.length > _maximumBodyBytes) {
        throw const FormatException('同步响应超过大小限制');
      }
      bytes.addAll(chunk);
    }
    if (bytes.isEmpty) return null;
    final decoded = jsonDecode(utf8.decode(bytes));
    return decoded is Map ? Map<String, Object?>.from(decoded) : null;
  }

  static Uint8List? _decodeBytes(
    Object? value, {
    required int expectedLength,
  }) {
    if (value is! String || value.length > expectedLength * 2) return null;
    try {
      final padded = value.padRight((value.length + 3) ~/ 4 * 4, '=');
      final bytes = Uint8List.fromList(base64Url.decode(padded));
      return bytes.length == expectedLength ? bytes : null;
    } on FormatException {
      return null;
    }
  }

  static Map<String, Object?> _transcript({
    required String inviteId,
    required String challengeId,
    required String clientId,
    required String clientName,
    required int clientPort,
    required String serverId,
    required String serverName,
    required int serverPort,
    required Uint8List clientPublicKey,
    required Uint8List clientNonce,
    required Uint8List serverPublicKey,
    required Uint8List serverNonce,
  }) =>
      <String, Object?>{
        'protocol': 2,
        'inviteId': inviteId,
        'challengeId': challengeId,
        'clientId': clientId,
        'clientName': clientName,
        'clientPort': clientPort,
        'serverId': serverId,
        'serverName': serverName,
        'serverPort': serverPort,
        'clientPublicKey': base64UrlEncode(clientPublicKey),
        'clientNonce': base64UrlEncode(clientNonce),
        'serverPublicKey': base64UrlEncode(serverPublicKey),
        'serverNonce': base64UrlEncode(serverNonce),
      };

  Future<Uint8List> _proof(
    Uint8List secret,
    String role,
    Map<String, Object?> transcript,
  ) async {
    final mac = await Hmac.sha256().calculateMac(
      <int>[
        ...utf8.encode('$role:'),
        ...utf8.encode(jsonEncode(transcript)),
      ],
      secretKey: SecretKeyData(secret),
    );
    return Uint8List.fromList(mac.bytes);
  }

  static bool _constantTimeEquals(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var difference = 0;
    for (var index = 0; index < a.length; index++) {
      difference |= a[index] ^ b[index];
    }
    return difference == 0;
  }

  static Future<_DirectionalKeys> _deriveDirectionalKeys(
    SecretKey sharedSecret,
    Map<String, Object?> transcript,
  ) async {
    final transcriptBytes = utf8.encode(jsonEncode(transcript));
    final salt = (await Sha256().hash(transcriptBytes)).bytes;
    final material = await Hkdf(
      hmac: Hmac.sha256(),
      outputLength: 64,
    ).deriveKey(
      secretKey: sharedSecret,
      nonce: salt,
      info: utf8.encode(_protocolContext),
    );
    final bytes = await material.extractBytes();
    return _DirectionalKeys(
      Uint8List.fromList(bytes.sublist(0, 32)),
      Uint8List.fromList(bytes.sublist(32, 64)),
    );
  }

  static Future<Map<String, Object?>> _encryptPacket(
    Map<String, Object?> value,
    Uint8List key, {
    required String senderId,
    required String receiverId,
    required int counter,
  }) async {
    if (utf8.encode(jsonEncode(value)).length > _maximumBodyBytes) {
      throw const FormatException('同步数据超过大小限制');
    }
    final nonce = _counterNonce(counter);
    final aad = _packetAad(senderId, receiverId, counter);
    final box = await AesGcm.with256bits().encrypt(
      utf8.encode(jsonEncode(value)),
      secretKey: SecretKeyData(key),
      nonce: nonce,
      aad: aad,
    );
    return <String, Object?>{
      'counter': counter,
      'ciphertext': base64UrlEncode(box.cipherText),
      'mac': base64UrlEncode(box.mac.bytes),
    };
  }

  static Future<_DecryptedPacket> _decryptPacket(
    Map<String, Object?> value,
    Uint8List key, {
    required String senderId,
    required String receiverId,
    required int lastReceivedCounter,
  }) async {
    final counter = value['counter'];
    if (counter is! int ||
        counter <= lastReceivedCounter ||
        counter > 0x7fffffffffffffff) {
      throw const FormatException('同步消息序号无效');
    }
    final cipherText = _decodeVariableBytes(value['ciphertext']);
    final macBytes = _decodeBytes(value['mac'], expectedLength: 16);
    if (cipherText == null || macBytes == null) {
      throw const FormatException('同步消息格式无效');
    }
    final clear = await AesGcm.with256bits().decrypt(
      SecretBox(
        cipherText,
        nonce: _counterNonce(counter),
        mac: Mac(macBytes),
      ),
      secretKey: SecretKeyData(key),
      aad: _packetAad(senderId, receiverId, counter),
    );
    final decoded = jsonDecode(utf8.decode(clear));
    if (decoded is! Map) {
      throw const FormatException('同步负载格式无效');
    }
    return _DecryptedPacket(
      counter,
      Map<String, Object?>.from(decoded),
    );
  }

  static Uint8List? _decodeVariableBytes(Object? value) {
    if (value is! String || value.length > _maximumBodyBytes * 2) return null;
    try {
      final padded = value.padRight((value.length + 3) ~/ 4 * 4, '=');
      return Uint8List.fromList(base64Url.decode(padded));
    } on FormatException {
      return null;
    }
  }

  static Uint8List _counterNonce(int counter) {
    final data = ByteData(12)..setUint32(0, 0);
    data.setUint64(4, counter);
    return data.buffer.asUint8List();
  }

  static List<int> _packetAad(
    String senderId,
    String receiverId,
    int counter,
  ) =>
      utf8.encode('sync-v2:$senderId:$receiverId:$counter');

  void _expireInvites() {
    final now = DateTime.now();
    for (final entry in _invites.entries.toList()) {
      if (entry.value.expiresAt.isBefore(now) &&
          !_pairingInvites.contains(entry.key)) {
        entry.value.destroy();
        _invites.remove(entry.key);
      }
    }
    for (final entry in _pairChallenges.entries.toList()) {
      if (entry.value.expiresAt.isBefore(now)) {
        entry.value.keyPair.destroy();
        _pairChallenges.remove(entry.key);
      }
    }
  }

  void _clearInvites() {
    for (final invite in _invites.values) {
      invite.destroy();
    }
    _invites.clear();
  }

  void _clearPairChallenges() {
    for (final challenge in _pairChallenges.values) {
      challenge.keyPair.destroy();
    }
    _pairChallenges.clear();
  }

  static Future<void> _writeError(
    HttpRequest request,
    int statusCode,
    String code,
  ) async {
    try {
      request.response
        ..statusCode = statusCode
        ..headers.contentType = ContentType.json
        ..write(jsonEncode(<String, String>{'error': code}));
      await request.response.close();
    } on Object {
      // 忽略对端已断开的请求。
    }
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

class _PairInvite {
  const _PairInvite({
    required this.secret,
    required this.onPair,
    required this.expiresAt,
  });

  final Uint8List secret;
  final Future<bool> Function(Map<String, Object?> request) onPair;
  final DateTime expiresAt;

  void destroy() {
    secret.fillRange(0, secret.length, 0);
  }
}

class _PairChallenge {
  _PairChallenge({
    required this.inviteId,
    required this.peerId,
    required this.peerName,
    required this.peerAddress,
    required this.peerPort,
    required this.clientPublicKey,
    required this.clientNonce,
    required this.serverPublicKey,
    required this.serverNonce,
    required this.keyPair,
    required this.expiresAt,
  });

  final String inviteId;
  final String peerId;
  final String peerName;
  final String peerAddress;
  final int peerPort;
  final Uint8List clientPublicKey;
  final Uint8List clientNonce;
  final Uint8List serverPublicKey;
  final Uint8List serverNonce;
  final SimpleKeyPair keyPair;
  final DateTime expiresAt;
}

class _DirectionalKeys {
  const _DirectionalKeys(this.clientToServer, this.serverToClient);

  final Uint8List clientToServer;
  final Uint8List serverToClient;

  void destroy() {
    clientToServer.fillRange(0, clientToServer.length, 0);
    serverToClient.fillRange(0, serverToClient.length, 0);
  }
}

class _DecryptedPacket {
  const _DecryptedPacket(this.counter, this.value);

  final int counter;
  final Map<String, Object?> value;
}

class _LanPeer {
  _LanPeer({
    required this.id,
    required this.name,
    required this.host,
    required this.port,
    required this.outboundKey,
    required this.inboundKey,
  });

  final String id;
  final String name;
  final String host;
  final int port;
  final Uint8List outboundKey;
  final Uint8List inboundKey;
  final Lock lock = Lock();
  int sentCounter = 0;
  int lastReceivedCounter = 0;
  LanSyncPeer get info => LanSyncPeer(id: id, name: name);

  void destroy() {
    outboundKey.fillRange(0, outboundKey.length, 0);
    inboundKey.fillRange(0, inboundKey.length, 0);
    sentCounter = 0;
    lastReceivedCounter = 0;
  }
}

class _RequestTooLarge implements Exception {
  const _RequestTooLarge();
}

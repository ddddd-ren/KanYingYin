import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:kanyingyin/features/device_sync/lan_sync.dart';

/// 应用启动后可调用的同步入口。未显式启用配对时不会监听或接受连接。
class DeviceSyncRuntime extends ChangeNotifier {
  DeviceSyncRuntime._();
  static final DeviceSyncRuntime instance = DeviceSyncRuntime._();

  LanSync? _transport;
  Timer? _timer;
  bool _restored = false;
  bool _autoSync = false;

  bool get isSupported => !kIsWeb && (Platform.isWindows || Platform.isAndroid);
  bool get isEnabled => _transport != null;
  bool get autoSync => _autoSync;
  Iterable<LanSyncPeer> get peers => _transport?.peers ?? const <LanSyncPeer>[];

  /// 保持公开入口稳定，具体的存储绑定由设置页创建 DeviceSyncStore。
  Future<void> restore() async {
    if (_restored || !isSupported) return;
    _restored = true;
    // 未获得用户授权前不打开端口。设置页调用 enable 后才开始监听。
  }

  Future<String> enable({
    required String name,
    required Future<Map<String, Object?>?> Function(
      Map<String, Object?>? incoming,
    ) exchange,
    InternetAddress? address,
    int port = 0,
    bool autoSync = false,
  }) async {
    if (!isSupported) throw UnsupportedError('当前设备不支持局域网同步');
    await disable();
    final transport = LanSync(name: name, exchange: exchange);
    await transport.listen(address ?? InternetAddress.loopbackIPv4, port);
    _transport = transport;
    _autoSync = autoSync;
    if (autoSync) {
      _timer = Timer.periodic(const Duration(minutes: 5), (_) {
        // 没有已配对设备时不发起请求。
        for (final peer in transport.peers) {
          unawaited(transport.sync(peer.id).catchError((_) {}));
        }
      });
    }
    notifyListeners();
    return transport.id;
  }

  String createPairingCode(Future<bool> Function(Map<String, Object?>) onPair) {
    final transport = _transport;
    if (transport == null) throw StateError('请先启用局域网同步');
    return transport.invite(onPair);
  }

  Future<void> pair(String host, int port, String code) {
    final transport = _transport;
    if (transport == null) throw StateError('请先启用局域网同步');
    return transport.pair(host, port, code);
  }

  Future<void> sync(String peerId) {
    final transport = _transport;
    if (transport == null) throw StateError('请先启用局域网同步');
    return transport.sync(peerId);
  }

  Future<void> unpair(String peerId) async {
    await _transport?.unpair(peerId);
    notifyListeners();
  }

  Future<void> disable() async {
    _timer?.cancel();
    _timer = null;
    await _transport?.close();
    _transport = null;
    notifyListeners();
  }
}

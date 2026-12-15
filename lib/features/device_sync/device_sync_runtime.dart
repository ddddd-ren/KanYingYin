import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:kanyingyin/features/device_sync/lan_sync.dart';
import 'package:kanyingyin/platform/app_platform_io.dart';

/// 应用启动后可调用的同步入口。未显式启用配对时不会监听或接受连接。
class DeviceSyncRuntime extends ChangeNotifier {
  DeviceSyncRuntime._();
  static final DeviceSyncRuntime instance = DeviceSyncRuntime._();

  LanSync? _transport;
  Timer? _timer;
  bool _restored = false;
  bool _autoSync = false;

  bool get isSupported {
    if (kIsWeb) return false;
    try {
      final platform = detectAppPlatform();
      return platform.isWindows || platform.isAndroid;
    } on UnsupportedError {
      return false;
    }
  }

  bool get isEnabled => _transport != null;
  bool get autoSync => _autoSync;
  int get port => _transport?.port ?? 0;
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
    _autoSync = false;
    await setAutoSync(autoSync, notify: false);
    notifyListeners();
    return transport.id;
  }

  String createPairingCode(Future<bool> Function(Map<String, Object?>) onPair) {
    final transport = _transport;
    if (transport == null) throw StateError('请先启用局域网同步');
    return transport.invite(onPair);
  }

  Future<void> pair(String host, int port, String code) async {
    final transport = _transport;
    if (transport == null) throw StateError('请先启用局域网同步');
    await transport.pair(host, port, code);
    notifyListeners();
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

  Future<void> setAutoSync(bool enabled, {bool notify = true}) async {
    _timer?.cancel();
    _timer = null;
    _autoSync = enabled;
    final transport = _transport;
    if (enabled && transport != null) {
      _timer = Timer.periodic(const Duration(minutes: 5), (_) {
        for (final peer in transport.peers) {
          unawaited(transport.sync(peer.id).catchError((_) {}));
        }
      });
    }
    if (notify) notifyListeners();
  }

  Future<void> disable() async {
    _timer?.cancel();
    _timer = null;
    await _transport?.close();
    _transport = null;
    _autoSync = false;
    notifyListeners();
  }
}

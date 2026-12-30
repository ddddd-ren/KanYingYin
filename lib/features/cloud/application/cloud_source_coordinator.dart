import 'dart:async';

import 'package:kanyingyin/services/cloud/cloud_media_indexer.dart';

/// 管理网盘来源扫描的互斥、取消与完成等待。
class CloudSourceCoordinator {
  final _active = <String, CloudSourceScanHandle>{};

  String? get activeSourceId => _active.keys.lastOrNull;

  bool isScanning(String sourceId) => _active.containsKey(sourceId);

  CloudSourceScanHandle beginScan(String sourceId) {
    if (isScanning(sourceId)) {
      throw CloudScanInProgressException(sourceId);
    }
    final handle = CloudSourceScanHandle._(this, sourceId);
    _active[sourceId] = handle;
    return handle;
  }

  void cancel(String sourceId) {
    _active[sourceId]?.token.cancel();
  }

  void cancelActive() {
    for (final handle in _active.values) {
      handle.token.cancel();
    }
  }

  Future<void> waitFor(String sourceId) {
    return _active[sourceId]?.completed ?? Future<void>.value();
  }

  void _complete(CloudSourceScanHandle handle) {
    if (!identical(_active[handle.sourceId], handle)) return;
    _active.remove(handle.sourceId);
    handle._complete();
  }
}

class CloudSourceScanHandle {
  CloudSourceScanHandle._(this._owner, this.sourceId);

  final CloudSourceCoordinator _owner;
  final String sourceId;
  final CloudScanCancellationToken token = CloudScanCancellationToken();
  final Completer<void> _completion = Completer<void>();

  Future<void> get completed => _completion.future;

  void complete() => _owner._complete(this);

  void _complete() {
    if (!_completion.isCompleted) _completion.complete();
  }
}

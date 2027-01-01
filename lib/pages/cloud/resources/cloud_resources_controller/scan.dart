part of '../cloud_resources_controller.dart';

/// 扫描：网盘索引快照加载与目录扫描（含取消与进度通知）。
mixin _CloudScanMixin on _CloudResourcesControllerBase {
  @override
  Future<CloudMediaIndexSnapshot?> _loadSnapshot(
      CloudSource source, int generation,
      {bool publish = true}) async {
    // 首次进入时每帧最多开始恢复一个附加网盘，避免大目录挤在首帧。
    final parent = _parent;
    if (parent != null && loading && WindowsStartupTrace.enabled) {
      await parent._peerPaintLock.synchronized(() async {
        if (_isCurrent(generation)) await WindowsStartupTrace.nextPaint();
      });
      if (!_isCurrent(generation)) return null;
    }
    final snapshot = await _mediaIndexRepository.snapshot(source.id);
    bool current() => _isCurrent(generation) && selectedSource?.id == source.id;
    if (!current()) return null;
    Map<String, List<String>> customTags;
    try {
      customTags = await _mediaTagRepository.getBySource(source.id);
    } on Object {
      customTags = <String, List<String>>{};
    }
    if (!current()) return null;
    final inScope = CloudSourcePathScope.matcherFor(source);
    final scopedItems = snapshot.items
        .where((item) => inScope(item.remotePath))
        .toList(growable: false);
    _customTagsByResourceKey
      ..clear()
      ..addAll(customTags);
    final tree = _treeFor(
        source,
        snapshot,
        _SourceTrees.effectiveThreshold(
            snapshot, _minRecognizedVideoSizeBytesProvider()));
    _mediaTree = tree;
    _works = tree.works;
    final repairs = {...CloudNumberedEpisodes.repairs(scopedItems, _works)};
    final legacy = {
      for (final item in scopedItems)
        if (!item.hasSavedMatch &&
            item.recognitionVersion <
                CloudMediaIndexItem.currentRecognitionVersion)
          item.remotePath: item,
    };
    if (legacy.isNotEmpty || repairs.isNotEmpty) {
      try {
        final candidates = {...legacy, ...repairs};
        await _episodeMatchService.applySavedAssignments(source.id, candidates);
        for (final item
            in candidates.values.where((item) => item.manualEpisodeOverride)) {
          repairs[item.remotePath] = item;
        }
      } on Object {
        // 无法确认人工规则时，只处理原本没有季集的独立电影。
        for (final item in scopedItems) {
          if (item.mediaType == CloudMediaType.episode) {
            repairs.remove(item.remotePath);
          }
        }
      }
      if (!current()) return null;
    }
    _indexedItems
      ..clear()
      ..addEntries(
        scopedItems.map((item) => MapEntry(
            _resourceKeyForItem(item), repairs[item.remotePath] ?? item)),
      );
    entries = scopedItems
        .map(
          (item) => CloudFileEntry(
            id: item.remoteId,
            remotePath: item.remotePath,
            name: item.name,
            size: item.size,
            modifiedAt: item.modifiedAt,
            isDirectory: false,
          ),
        )
        .toList(growable: false);
    _invalidateDirectoryScopeTree();
    _reconcileDirectoryScope();
    _reconcileSelectedGenres();
    if (repairs.isNotEmpty) {
      _notify();
      if (WindowsStartupTrace.nextPaint() case final paint?) await paint;
      if (!current()) return null;
      final originals = {for (final item in scopedItems) item.remotePath: item};
      try {
        await _mediaIndexRepository.updateMatching(source.id, (current) {
          final old = originals[current.remotePath];
          return _isCurrent(generation) &&
              repairs.containsKey(current.remotePath) &&
              old != null &&
              old.remoteId == current.remoteId &&
              old.workKey == current.workKey &&
              old.tmdbId == current.tmdbId &&
              old.modifiedAt == current.modifiedAt &&
              old.size == current.size &&
              old.mediaType == current.mediaType &&
              old.displayName == current.displayName &&
              old.seasonNumber == current.seasonNumber &&
              old.episodeNumber == current.episodeNumber &&
              old.manualEpisodeOverride == current.manualEpisodeOverride &&
              old.episodeMatchPending == current.episodeMatchPending &&
              old.absoluteEpisodeNumber == current.absoluteEpisodeNumber;
        }, (current) => repairs[current.remotePath]!);
      } on Object {
        // 磁盘写入失败时保留本次内存中的正确分组，下次加载再试。
        AppLogger().w('网盘连号剧集索引未能保存，将在下次加载时重试');
      }
      if (!current()) return null;
    }
    // 首次恢复分盘缓存时，主控制器已经负责汇总全库。
    if (publish && (_parent == null || !loading)) {
      if (loading && _unified && entries.isNotEmpty) {
        _notify();
        if (WindowsStartupTrace.nextPaint() case final paint?) await paint;
        if (!current()) return null;
      }
      await reloadMediaLibrarySnapshot(
          force: true, sourceId: loading ? null : source.id);
    }
    return current() ? snapshot : null;
  }

  @override
  Future<CloudMediaScanResult?> _startScan(CloudSource source, int generation,
      {bool manual = false, String? provider}) {
    final future = _scanSelectedSource(source, generation,
        manual: manual, provider: provider);
    _scanFuture = future;
    unawaited(
      future.whenComplete(() {
        if (identical(_scanFuture, future)) _scanFuture = null;
      }),
    );
    return future;
  }

  Future<CloudMediaScanResult?> _scanSelectedSource(
      CloudSource source, int generation,
      {required bool manual, String? provider}) async {
    final token = CloudScanCancellationToken();
    final previousMessage = errorMessage;
    final previousFailures = scanFailureTypes;
    final previousProvider = _retryProvider;
    _scanToken = token;
    if (_isCurrent(generation)) {
      scanning = true;
      scannedDirectories = 0;
      currentScanPath = null;
      errorMessage = null;
      scanFailureTypes = const {};
      _retryProvider = provider;
      _notify();
    }
    CloudDriveClient? client;
    var publishFailure = false;
    try {
      client = _providerRegistry.createClient(source, _credentialStore);
      final mount = client is OpenListClient ? client : null;
      final scanSource = source;
      List<String>? verifiedRoots;
      final result = await _mediaIndexer.scan(
        source: source,
        client: client,
        cancellationToken: token,
        protectOpenList: mount != null,
        refreshOpenList: manual,
        openListProvider: provider,
        verifyRoots: () async {
          if (mount == null ||
              !(_unified || _parent != null) ||
              !OpenListAddress.supports115(scanSource.baseUrl)) {
            return;
          }
          verifiedRoots = await mount.verify115Roots(
              cancelled: () => !_isCurrent(generation) || token.isCancelled,
              onRateLimit: () {
                if (_isCurrent(generation)) {
                  errorMessage = '网盘请求受限，已暂停核对挂载类型，可稍后重试';
                }
              });
        },
        onProgress: (progress) {
          if (!_isCurrent(generation)) return;
          scannedDirectories = progress.scanned;
          currentScanPath = progress.currentPath;
          _notify();
        },
      );
      if (!_isCurrent(generation) || result.cancelled || token.isCancelled) {
        return null;
      }
      final verified = verifiedRoots;
      var sourceChanged = false;
      if (verified != null && !listEquals(verified, source.openList115Roots)) {
        final updated = await _repository.saveVerifiedRoots(source, verified);
        if (!_isCurrent(generation)) return null;
        if (updated != null) {
          sourceChanged = true;
          selectedSource = updated;
          source = updated;
          final host = _parent ?? this;
          host.sources = [
            for (final s in host.sources) s.id == updated.id ? updated : s
          ];
        }
      }
      final wasUnavailable = _scanUnavailable;
      // 混合挂载中的一个网盘读取失败，不影响同一连接上的其他网盘。
      if (provider == null || result.scanned > 0) {
        _scanUnavailable = result.failures > 0 && result.scanned == 0;
      }
      lastScanResult = result;
      scanFailureTypes = result.failureTypes;
      if (result.indexChanged ||
          result.failures > 0 ||
          !_unified && _parent == null) {
        await _loadSnapshot(source, generation);
      } else if (sourceChanged || wasUnavailable != _scanUnavailable) {
        await reloadMediaLibrarySnapshot(force: true, sourceId: source.id);
      }
      if (!_isCurrent(generation)) return null;
      if (result.indexChanged) _classificationInputs.notifyListeners();
      if (result.failures > 0) {
        final type = scanRecoveryType;
        final reason = type == null
            ? '目录读取失败'
            : _providerRegistry.errorMessage(
                source.type,
                CloudDriveException(type),
              );
        errorMessage = '$reason，${result.failures} 个目录未读取，已保留原有资料';
      }
      if (result.scanned > 0 &&
          (result.indexChanged || !_unified && _parent == null)) {
        _scheduleTmdb(source, entries, provider: provider);
      }
      return result;
    } on CloudScanInProgressException {
      if (!_isCurrent(generation)) return null;
      errorMessage = '该来源正在扫描，正在显示上次索引';
    } on CloudDriveException catch (error) {
      if (!_isCurrent(generation) || token.isCancelled) return null;
      publishFailure = provider == null && !_scanUnavailable;
      if (provider == null) _scanUnavailable = true;
      scanFailureTypes = {error.type};
      errorMessage = _providerRegistry.errorMessage(source.type, error);
    } on Object {
      if (!_isCurrent(generation) || token.isCancelled) return null;
      publishFailure = provider == null && !_scanUnavailable;
      if (provider == null) _scanUnavailable = true;
      errorMessage = '网盘媒体扫描失败，已保留上次索引';
    } finally {
      try {
        await client?.close();
      } on Object catch (error, stackTrace) {
        AppLogger().w(
          'CloudResourcesController: failed to close scan client',
          error: error,
          stackTrace: stackTrace,
        );
      }
      // 直接抛出的限流或授权错误不会经过正常的快照发布路径。
      if (publishFailure &&
          (_unified || _parent != null) &&
          _isCurrent(generation)) {
        try {
          await reloadMediaLibrarySnapshot(force: true, sourceId: source.id);
        } on Object {
          // 保留原错误提示和缓存，允许用户针对该盘重试。
        }
      }
      if (_isCurrent(generation)) {
        if (token.isCancelled && errorMessage == null) {
          errorMessage = previousMessage;
          scanFailureTypes = previousFailures;
          _retryProvider = previousProvider;
        }
        scanning = false;
        currentScanPath = null;
        _notify();
      }
    }
    return null;
  }

  @override
  Future<void> refresh() async {
    if (_disposed || loading) return;
    if (scanning) return scanCompletion;
    await refreshWithResult();
  }

  /// 只返回本次主动发起的扫描结果，跳过或中断时不沿用上次记录。
  @override
  Future<CloudMediaScanResult?> refreshWithResult({String? provider}) async {
    if (_disposed || loading || scanning || autoOrganizing) return null;
    final source = selectedSource;
    if (source == null || !source.enabled || source.remoteRoots.isEmpty) {
      return null;
    }
    final badges = source.providerBadges;
    if (provider != null && !badges.contains(provider)) return null;
    final generation = ++_generation;
    final result = await _startScan(source, generation,
        manual: true, provider: badges.length > 1 ? provider : null);
    // 关闭客户端期间仍可能取消扫描或切换来源。
    if (!_isCurrent(generation) ||
        selectedSource?.id != source.id ||
        _scanToken?.isCancelled == true) {
      return null;
    }
    return result;
  }
}

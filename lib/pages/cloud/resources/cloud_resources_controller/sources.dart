part of '../cloud_resources_controller.dart';

/// 索引恢复、海报墙和分类页共用解析结果。逐字段核对目录以兼容缺少指纹的旧缓存。
class _SourceTrees {
  _SourceTrees(this.roots, this.directories);
  final List<String> roots;
  final Map<String, List<CloudFileEntry>> directories;
  final byThreshold = <int, CloudMediaTree>{};

  // 目录里没有被阈值排除的视频时，分类页和未过滤的历史视图使用同一棵树。
  static int effectiveThreshold(CloudMediaIndexSnapshot snapshot, int size) {
    if (size <= 0) return 0;
    for (final files in snapshot.directoryEntries.values) {
      if (files.any((file) =>
          !file.isDirectory &&
          file.size > 0 &&
          file.size <= size &&
          LocalVideoFileTypes.isVideoPath(file.remotePath))) {
        return size;
      }
    }
    return 0;
  }

  bool matches(List<String> nextRoots, Map<String, List<CloudFileEntry>> next) {
    if (!listEquals(roots, nextRoots) || next.length != directories.length) {
      return false;
    }
    for (final entry in next.entries) {
      final old = directories[entry.key];
      if (old == null || old.length != entry.value.length) return false;
      for (var i = 0; i < old.length; i++) {
        final a = old[i];
        final b = entry.value[i];
        if (a.id != b.id ||
            a.remotePath != b.remotePath ||
            a.name != b.name ||
            a.size != b.size ||
            a.modifiedAt != b.modifiedAt ||
            a.isDirectory != b.isDirectory) {
          return false;
        }
      }
    }
    return true;
  }
}

/// 来源加载：来源列表、选中来源切换与媒体库快照加载。
mixin _CloudSourcesMixin on _CloudResourcesControllerBase {
  Future<void> load({bool startScan = true}) =>
      _loadSources(startScan: startScan);

  Future<void> ensureLoaded({bool startScan = true}) {
    if (_resourcesInitialized) return Future<void>.value();
    final pending = _resourcesLoadFuture;
    if (pending != null) return pending;
    final future = load(startScan: startScan);
    _resourcesLoadFuture = future;
    return future.whenComplete(() {
      if (identical(_resourcesLoadFuture, future)) {
        _resourcesLoadFuture = null;
        if (!_disposed && !_sourceLoadFailed) {
          _resourcesInitialized = true;
        }
      }
    });
  }

  Future<void> retry({bool startScan = true}) async {
    if (loading) return;
    if (scanning) return scanCompletion;
    if (_sourceLoadFailed || selectedSource == null) {
      await load(startScan: startScan);
    } else {
      await refreshWithResult(provider: _retryProvider);
    }
  }

  Future<void> ensureMediaLibrarySnapshot() {
    if (_mediaLibrarySnapshotInitialized) return Future<void>.value();
    return reloadMediaLibrarySnapshot();
  }

  @override
  Future<void> reloadMediaLibrarySnapshot(
      {bool force = false, String? sourceId}) {
    if (_disposed) return Future<void>.value();
    if (_parent case final parent?) {
      return parent.reloadMediaLibrarySnapshot(
          force: force, sourceId: sourceId);
    }
    final pending = _mediaLibraryReloadFuture;
    if (pending == null || force) {
      if (sourceId == null || !_mediaLibrarySnapshotInitialized) {
        _fullReload = true;
      } else {
        _dirtySources.add(sourceId);
      }
    }
    if (pending != null) {
      if (force) _mediaLibraryReloadGeneration++;
      return pending;
    }
    final future = _reloadLatestMediaLibrarySnapshot(
      ++_mediaLibraryReloadGeneration,
    );
    final completion = future.whenComplete(() {
      _mediaLibraryReloadFuture = null;
    });
    _mediaLibraryReloadFuture = completion;
    return completion;
  }

  Future<void> _reloadLatestMediaLibrarySnapshot(int generation) async {
    while (!_disposed) {
      try {
        await _reloadMediaLibrarySnapshot(generation);
      } catch (_) {
        if (_disposed || generation == _mediaLibraryReloadGeneration) rethrow;
      }
      if (generation == _mediaLibraryReloadGeneration) return;
      // 连续刮削通知只补读最新快照，避免同时重建多份媒体库。
      generation = _mediaLibraryReloadGeneration;
    }
  }

  Future<void> _reloadMediaLibrarySnapshot(int generation) async {
    if (WindowsStartupTrace.pendingShell case final ready?) await ready;
    if (_disposed || generation != _mediaLibraryReloadGeneration) return;
    var complete = true;
    final threshold = _minRecognizedVideoSizeBytesProvider();
    final full = _fullReload || _snapshotThreshold != threshold;
    final dirty = Set<String>.of(_dirtySources);
    final previous = {
      for (final source in _mediaLibrarySources) source.id: source
    };
    final nextSeries = Map<String, List<MediaLibrarySeries>>.from(
      _mediaLibrarySeriesBySource,
    );
    final nextCached = Map<String, List<MediaLibrarySeries>>.from(
      _cachedMediaLibrarySeriesBySource,
    );
    final cachedSources = await _repository.getAll();
    if (_disposed || generation != _mediaLibraryReloadGeneration) return;
    final records = await (!full &&
                dirty.length == 1 &&
                listEquals(cachedSources, _mediaLibrarySources)
            ? _workTmdbRepository?.getBySource(dirty.single)
            : _workTmdbRepository?.getAll()) ??
        workTmdbRecords.values.toList(growable: false);
    Map<String, CloudResourceTmdbRecord>? fileRecords;
    final nextSourceIds = cachedSources.map((source) => source.id).toSet();

    var processedSource = false;
    for (final source in cachedSources) {
      if (_disposed || generation != _mediaLibraryReloadGeneration) return;
      if (!full &&
          !dirty.contains(source.id) &&
          previous[source.id] == source &&
          nextSeries.containsKey(source.id) &&
          nextCached.containsKey(source.id)) {
        continue;
      }
      if (processedSource &&
          !_mediaLibrarySnapshotInitialized &&
          WindowsStartupTrace.enabled) {
        await WindowsStartupTrace.nextPaint();
        if (_disposed || generation != _mediaLibraryReloadGeneration) return;
      }
      processedSource = true;
      try {
        final snapshot = await _mediaIndexRepository.snapshot(source.id);
        if (_disposed || generation != _mediaLibraryReloadGeneration) return;
        final hidden = await _hiddenVideoRepository.getBySource(source.id);
        if (_disposed || generation != _mediaLibraryReloadGeneration) return;
        final inScope = CloudSourcePathScope.matcherFor(source);
        final items = snapshot.items.where((item) {
          if (!inScope(item.remotePath)) return false;
          final isHidden = hidden.any(
            (record) => record.matches(
              sourceId: item.sourceId,
              remoteId: item.remoteId,
              remotePath: item.remotePath,
            ),
          );
          return !isHidden;
        }).toList(growable: false);
        final sourceRecords = <String, CloudWorkTmdbRecord>{
          for (final record in records)
            if (record.sourceId == source.id) record.workKey: record,
        };
        // 分类页可以先于网盘页打开，不能只依赖当前网盘已加载的文件记录。
        if (fileRecords == null && items.isNotEmpty) {
          try {
            fileRecords =
                await _tmdbCoordinator?.readStoredFiles() ?? tmdbRecords;
          } on Object catch (error, stackTrace) {
            complete = false;
            fileRecords = tmdbRecords;
            AppLogger().w('零散视频匹配记录读取失败，保留已加载的资料',
                error: error, stackTrace: stackTrace);
          }
          if (_disposed || generation != _mediaLibraryReloadGeneration) return;
        }
        List<MediaLibrarySeries> build(
            List<CloudMediaIndexItem> visible, int threshold) {
          final tree = _treeFor(source, snapshot, threshold);
          return _mediaLibraryAdapter.convert(
            source: _unified &&
                    (selectedSource?.id == source.id
                        ? _scanUnavailable
                        : _peers[source.id]?._scanUnavailable ?? false)
                ? source.copyWith(enabled: false)
                : source,
            collection: _collectionGrouper.group(
              sourceId: source.id,
              items: visible,
              works: tree.works,
              records: fileRecords ?? const {},
              recordsByWorkKey: sourceRecords,
              query: '',
            ),
            indexedItems: visible,
          );
        }

        nextCached[source.id] = build(items, 0);
        final visible = items
            .where((item) => LocalVideoFileTypes.isRecognizedVideoSize(
                item.size,
                minSizeBytes: threshold))
            .toList(growable: false);
        nextSeries[source.id] = source.enabled
            ? (threshold == 0 ||
                    (items.length == visible.length &&
                        _SourceTrees.effectiveThreshold(snapshot, threshold) ==
                            0)
                ? nextCached[source.id]!
                : build(visible, threshold))
            : const [];
      } on Object catch (error, stackTrace) {
        complete = false;
        AppLogger().w(
          'CloudResourcesController: failed to load media library snapshot '
          'sourceId=${source.id}',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }
    if (_disposed || generation != _mediaLibraryReloadGeneration) return;
    _dirtySources.clear();
    _fullReload = false;
    _snapshotThreshold = threshold;
    _treesBySource.removeWhere((id, _) => !nextSourceIds.contains(id));
    _mediaLibrarySources = cachedSources;
    nextSeries.removeWhere(
      (sourceId, _) => !nextSourceIds.contains(sourceId),
    );
    _mediaLibrarySeriesBySource
      ..clear()
      ..addAll(nextSeries);
    nextCached.removeWhere((sourceId, _) => !nextSourceIds.contains(sourceId));
    _cachedMediaLibrarySeriesBySource
      ..clear()
      ..addAll(nextCached);
    mediaLibrarySnapshotVersion++;
    mediaLibrarySnapshotComplete = complete;
    _mediaLibrarySnapshotInitialized = complete;
    if (!_disposed) {
      _mediaLibraryNotifier.notifyListeners();
      _notify();
    }
  }

  Future<void> reloadSourcesAndSnapshot({String? preferredSourceId}) async {
    if (_unified && selectedSource != null && !_sourceLoadFailed) {
      try {
        final available = await _repository.getAll();
        if (_disposed) return;
        final primary = available
            .where((s) => s.enabled && s.id == selectedSource?.id)
            .firstOrNull;
        if (primary != null && primary == selectedSource) {
          sources = available.where((s) => s.enabled).toList();
          _syncPeers(primary.id, startScan: false);
          // 设置或转存页更新索引时，未变化的其他网盘继续扫描。
          for (final owner in [this, ..._peers.values]) {
            final source = owner.selectedSource;
            if (source == null ||
                owner.loading ||
                owner.scanning ||
                (preferredSourceId != null && preferredSourceId != source.id)) {
              continue;
            }
            final generation = owner._generation;
            try {
              await owner._loadSnapshot(source, generation, publish: false);
              if (owner._isCurrent(generation) &&
                  owner.selectedSource == source) {
                owner._scheduleTmdb(source, owner.entries);
              }
            } on Object {
              if (owner._isCurrent(generation)) {
                owner.errorMessage = '网盘缓存读取失败，请重试';
              }
            }
            owner._notify();
          }
          await reloadMediaLibrarySnapshot(force: true);
          _notify();
          return;
        }
      } on Object {
        if (_disposed) return;
        errorMessage = '网盘来源加载失败，请重试';
        _sourceLoadFailed = true;
        _notify();
        return;
      }
    }
    _scanToken?.cancel();
    await scanCompletion;
    final sourceListBeforeLoad = sources;
    final previousSources = List<CloudSource>.from(sources);
    final previousEntries = List<CloudFileEntry>.from(entries);
    final previousSelectedSource = selectedSource;
    final previousIndexedItems = Map<String, CloudMediaIndexItem>.from(
      _indexedItems,
    );
    final previousHiddenVideos = List<CloudHiddenVideo>.from(_hiddenVideos);
    final previousWorks = List<CloudWorkIdentity>.from(_works);
    final previousMediaTree = _mediaTree;
    final previousQuery = query;
    final previousDirectoryScope = currentDirectoryScope;
    final previousSelectedGenres = Set<String>.from(_selectedGenres);
    final previousCustomTags = <String, List<String>>{
      for (final entry in _customTagsByResourceKey.entries)
        entry.key: List<String>.unmodifiable(entry.value),
    };
    final generation = _generation + 1;
    await _loadSources(
      startScan: false,
      preferredSourceId: preferredSourceId,
    );
    if (!_isCurrent(generation) || !_sourceLoadFailed) return;
    if (identical(sources, sourceListBeforeLoad)) {
      errorMessage = '网盘来源加载失败，请重试';
      _notify();
      return;
    }
    sources = previousSources;
    entries = previousEntries;
    selectedSource = previousSelectedSource;
    _indexedItems
      ..clear()
      ..addAll(previousIndexedItems);
    _hiddenVideos = previousHiddenVideos;
    _works = previousWorks;
    _mediaTree = previousMediaTree;
    query = previousQuery;
    currentDirectoryScope = previousDirectoryScope;
    _selectedGenres
      ..clear()
      ..addAll(previousSelectedGenres);
    _customTagsByResourceKey
      ..clear()
      ..addAll(previousCustomTags);
    _invalidateDirectoryScopeTree();
    loading = false;
    scanning = false;
    errorMessage = '网盘来源加载失败，请重试';
    _notify();
  }

  Future<void> _loadSources({
    required bool startScan,
    String? preferredSourceId,
  }) async {
    final generation = ++_generation;
    _scanToken?.cancel();
    loading = true;
    _sourceLoadFailed = false;
    errorMessage = null;
    scanFailureTypes = const {};
    lastScanResult = null;
    _notify();
    var sourcesRead = false;
    try {
      if (WindowsStartupTrace.pendingShell case final ready?) await ready;
      if (!_isCurrent(generation)) return;
      final allSources = await _repository.getAll();
      final loadedSources =
          allSources.where((source) => source.enabled).toList(growable: false);
      if (!_isCurrent(generation)) return;
      sourcesRead = true;
      sources = loadedSources;
      // 只有成功读到来源列表才移除快照成员，同时废弃仍在读取的旧快照。
      _mediaLibraryReloadGeneration++;
      _mediaLibrarySources = allSources;
      final sourceIds = allSources.map((source) => source.id).toSet();
      _treesBySource.removeWhere((id, _) => !sourceIds.contains(id));
      _mediaLibrarySeriesBySource
          .removeWhere((id, _) => !sourceIds.contains(id));
      _cachedMediaLibrarySeriesBySource
          .removeWhere((id, _) => !sourceIds.contains(id));
      if (loadedSources.isEmpty && allSources.isNotEmpty) {
        await reloadMediaLibrarySnapshot(force: true);
      }
      if (!_isCurrent(generation)) return;
      _mediaLibraryNotifier.notifyListeners();
      final currentId = selectedSource?.id;
      final nextId =
          _unified && loadedSources.any((source) => source.id == currentId)
              ? currentId
              : loadedSources.any(
                  (source) => source.id == preferredSourceId,
                )
                  ? preferredSourceId
                  : loadedSources.any((source) => source.id == currentId)
                      ? currentId
                      : loadedSources.firstOrNull?.id;
      if (_unified) _syncPeers(nextId, startScan: startScan);
      await _selectSource(
        nextId,
        generation: generation,
        startScan: startScan,
      );
      if (_isCurrent(generation) &&
          _unified &&
          _peers.isNotEmpty &&
          (selectedSource?.remoteRoots.isEmpty == true ||
              errorMessage != null) &&
          !mediaLibrarySnapshotComplete) {
        await reloadMediaLibrarySnapshot(force: true);
      }
      if (_isCurrent(generation)) {
        _resourcesInitialized = true;
        if (_unified &&
            _workTmdbRepository != null &&
            mediaLibrarySnapshotComplete) {
          _classificationInputs.notifyListeners();
        }
      }
    } on Object {
      if (!_isCurrent(generation)) return;
      // 来源读取失败时尚未切换状态，保留期间已经成功提交的隐藏等操作。
      if (sourcesRead) {
        sources = <CloudSource>[];
        if (_unified) _syncPeers(null, startScan: false);
        selectedSource = null;
        entries = <CloudFileEntry>[];
        _indexedItems.clear();
        _customTagsByResourceKey.clear();
        _selectedGenres.clear();
        _hiddenVideos = <CloudHiddenVideo>[];
        _works = <CloudWorkIdentity>[];
        _mediaTree = null;
        currentDirectoryScope = null;
        _invalidateDirectoryScopeTree();
      }
      loading = false;
      scanning = false;
      _sourceLoadFailed = true;
      _resourcesInitialized = false;
      errorMessage = '网盘来源加载失败';
      _notify();
    }
  }

  Future<void> selectSource(String? sourceId) {
    final generation = ++_generation;
    _scanToken?.cancel();
    return _selectSource(
      sourceId,
      generation: generation,
      startScan: true,
    );
  }

  Future<void> _selectSource(
    String? sourceId, {
    required int generation,
    required bool startScan,
  }) async {
    final previousSourceId = selectedSource?.id;
    _scanUnavailable = false;
    _retryProvider = null;
    scanning = false;
    if (!_unified && _parent == null) query = '';
    entries = <CloudFileEntry>[];
    _indexedItems.clear();
    _customTagsByResourceKey.clear();
    _hiddenVideos = <CloudHiddenVideo>[];
    _works = <CloudWorkIdentity>[];
    _mediaTree = null;
    currentDirectoryScope = null;
    errorMessage = null;
    scanFailureTypes = const {};
    lastScanResult = null;
    selectedSource = sourceId == null
        ? null
        : sources.where((source) => source.id == sourceId).firstOrNull;
    if (!_unified &&
        _parent == null &&
        previousSourceId != selectedSource?.id) {
      _selectedGenres.clear();
    }
    _invalidateDirectoryScopeTree();
    final source = selectedSource;
    if (source == null) {
      loading = false;
      scanning = false;
      _notify();
      return;
    }
    if (source.remoteRoots.isEmpty) {
      loading = false;
      errorMessage = '尚未配置媒体根目录，请点击“编辑来源”，选择视频所在目录并保存';
      _notify();
      return;
    }
    loading = true;
    _notify();
    String? hiddenVideoWarning;
    final hiddenVideosRevision = _hiddenVideosRevision;
    try {
      final hiddenVideos = await _hiddenVideoRepository.getBySource(source.id);
      if (!_isCurrent(generation) || selectedSource?.id != source.id) return;
      if (hiddenVideosRevision == _hiddenVideosRevision) {
        _hiddenVideos = hiddenVideos;
      }
    } on Object {
      if (!_isCurrent(generation) || selectedSource?.id != source.id) return;
      if (hiddenVideosRevision == _hiddenVideosRevision) {
        _hiddenVideos = <CloudHiddenVideo>[];
        hiddenVideoWarning = '隐藏视频设置读取失败，已显示全部视频';
      }
    }
    final CloudMediaIndexSnapshot? snapshot;
    try {
      snapshot = await _loadSnapshot(source, generation);
    } on Object {
      if (!_unified && _parent == null) rethrow;
      if (!_isCurrent(generation)) return;
      loading = false;
      errorMessage = '网盘缓存读取失败，请重试';
      _notify();
      return;
    }
    if (snapshot == null || !_isCurrent(generation)) return;
    loading = false;
    errorMessage ??= hiddenVideoWarning;
    _notify();
    if (WindowsStartupTrace.enabled) {
      await WindowsStartupTrace.nextPaint();
      if (!_isCurrent(generation)) return;
      WindowsStartupTrace.cacheReady();
      // 同一轮先让各盘显示本地海报，再发起自动扫描和刮削。
      final restoring = _parent?._resourcesLoadFuture;
      if (restoring != null) await restoring;
      if (!_isCurrent(generation)) return;
    }
    _scheduleTmdb(source, entries);
    if (startScan && !scanning) {
      // Windows 首次恢复各盘时使用完整缓存。切换来源和主动刷新仍会扫描。
      if (previousSourceId == null &&
          (_unified || _parent != null) &&
          CloudMediaIndexer.hasDirectoryCache(source, snapshot)) {
        return;
      }
      _startScan(source, generation);
    }
  }
}

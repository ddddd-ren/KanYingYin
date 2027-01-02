part of 'local_controller.dart';

/// 本地媒体库应用协调逻辑；控制器只保留状态和兼容入口。
mixin _LocalLibraryApplicationCoordinator on _LocalController {
  int _addressProbeId = 0;
  final _directoryAction = AsyncAction('LocalController.openDirectory');
  final _directoryScanStopped = Observable(false);
  final _directoryProgress = Observable<LocalDirectoryScanProgress?>(null);
  final _derivedProgress = Observable<LocalLibraryBatchProgress?>(null);
  int _derivedRequestId = 0;

  bool get directoryScanStopped => _directoryScanStopped.value;
  LocalDirectoryScanProgress? get directoryScanProgress =>
      _directoryProgress.value;
  LocalLibraryBatchProgress? get derivedMetadataProgress =>
      _derivedProgress.value;

  void cancelDirectoryScan() {
    if (!isLoading) return;
    ++_navigationRequestId;
    runInAction(() {
      isLoading = false;
      _directoryProgress.value = null;
      _directoryScanStopped.value = true;
    });
  }

  void cancelDerivedMetadataRefresh() {
    ++_derivedRequestId;
    runInAction(() => _derivedProgress.value = null);
  }

  // 手输地址先验证，输错时保留正在浏览的目录和它的扫描。
  Future<String?> submitDirectoryAddress(
    String path, {
    bool Function()? isCancelled,
  }) async {
    final probeId = ++_addressProbeId;
    final navigationId = _navigationRequestId;
    final exists = await _canOpenDirectory(path);
    if (probeId != _addressProbeId ||
        navigationId != _navigationRequestId ||
        isCancelled?.call() == true) {
      return null;
    }
    if (!exists) return '目录不存在或无法访问';
    final requestId = ++_navigationRequestId;
    unawaited(_directoryAction.run(
      () => _navigateTo(path, requestId, directoryVerified: true),
    ));
    return null;
  }

  Future<bool> _canOpenDirectory(String path) async {
    try {
      return path.isNotEmpty && await _directoryExists(path);
    } on FileSystemException {
      return false;
    } on ArgumentError {
      return false;
    }
  }

  @override
  @action
  Future<void> init() async {
    final requestId = ++_navigationRequestId;
    _directoryScanStopped.value = false;
    _directoryProgress.value = null;
    _derivedProgress.value = null;
    _reloadMediaSourcesSafe();
    _reloadLocalLibraryIndexSafe();
    unawaited(_loadRecentDirectoriesSafe());
    unawaited(_loadStartupLibrary(++_derivedRequestId));
    await _restoreStartDirectory(requestId);
  }

  Future<void> _loadStartupLibrary(int requestId) async {
    // 首屏先使用已有索引，慢盘探测、网盘快照和本地资料维护互不等待。
    await Future<void>.delayed(Duration.zero);
    if (requestId != _derivedRequestId) return;
    unawaited(refreshSourceAvailability());
    unawaited(reloadCloudLibraryIndex());
    try {
      final repaired = await const LocalEpisodeRecognition().repair(
        _mediaIndexRepository,
        customTitle: _seriesTitleOverrideRepository.getForDirectory,
        cancelled: () => requestId != _derivedRequestId,
      );
      if (requestId != _derivedRequestId) return;
      if (repaired > 0) runInAction(_reloadLocalLibraryIndexSafe);
    } on Object catch (error, stackTrace) {
      AppLogger()
          .w('媒体库剧集整理暂未完成，将在下次加载时重试', error: error, stackTrace: stackTrace);
    }
    if (cachedLocalLibraryItems.any(
        (item) => item.location.isFile && !item.hasCurrentDerivedMetadata)) {
      await _refreshLocalLibraryDerivedMetadataSafe(requestId);
    }
    if (requestId == _derivedRequestId) _autoScrapeTmdbAfterScan();
  }

  Future<void> _restoreStartDirectory(int requestId) async {
    final lastDir = _preferences.lastLocalDirectory;
    final userDefaultPath = _preferences.defaultPath;
    var path = userDefaultPath.isNotEmpty ? userDefaultPath : lastDir;
    if (path.isEmpty) {
      isLoading = false;
      errorMessage = null;
      items.clear();
      lastDirectoryScan = null;
      currentPath = '';
      _lastResolvedStartPath = '';
      return;
    }

    if (currentPath.isNotEmpty && path == _lastResolvedStartPath) {
      path = currentPath;
    }
    isLoading = true;
    errorMessage = null;
    _showCachedDirectory(path);
    var accessible = await _canOpenDirectory(path);
    if (requestId != _navigationRequestId) return;
    if (!accessible && lastDir.isNotEmpty && lastDir != path) {
      accessible = await _canOpenDirectory(lastDir);
      if (requestId != _navigationRequestId) return;
      if (accessible) {
        path = lastDir;
        _showCachedDirectory(path);
      }
    }
    if (accessible) _lastResolvedStartPath = path;
    await _navigateTo(path, requestId,
        directoryVerified: accessible, recursive: false);
  }

  void _showCachedDirectory(String path) {
    if (currentPath == path && items.isNotEmpty) return;
    final disabled = {
      for (final source in mediaSources)
        if (!source.enabled) source.id,
    };
    final cached = _applySeriesTitleOverrides(
      localLibraryItems
          .where((item) =>
              item.location.isFile &&
              !disabled.contains(item.sourceLocation.stableId) &&
              p.isWithin(path, item.path))
          .map((item) => item.toFileItem()),
    );
    LocalMediaScanner.sortItems(
        cached, LocalSortMode.fromValue(sortBy), sortAscending);
    currentPath = path;
    lastDirectoryScan = null;
    items = ObservableList.of(cached);
  }

  @override
  @action
  Future<void> navigateTo(String path) =>
      _navigateTo(path, ++_navigationRequestId);

  Future<void> _navigateTo(String path, int requestId,
      {bool? directoryVerified, bool recursive = true}) async {
    _directoryScanStopped.value = false;
    _directoryProgress.value = null;
    isLoading = true;
    final exists = directoryVerified ?? await _canOpenDirectory(path);
    if (requestId != _navigationRequestId) return;
    if (!exists) {
      isLoading = false;
      lastDirectoryScan = LocalScanResult(
        currentPath: path,
        items: const [],
        skippedCount: 1,
        sourceAccessible: false,
        failedPaths: [path],
        minSizeBytes: lastDirectoryScan?.minSizeBytes ?? 800 * 1024 * 1024,
      );
      errorMessage = '目录暂不可用，请连接磁盘后重试，或重新选择目录：$path';
      AppLogger().w('LocalController: directory not found: $path');
      return;
    }

    errorMessage = null;
    if (currentPath != path) {
      items.clear();
      lastDirectoryScan = null;
    }
    currentPath = path;
    _recordPathHistory(path);
    await _trySaveLastDirectory(path);
    if (requestId != _navigationRequestId) return;

    try {
      final previous = {for (final item in items) item.location: item};
      final visible = previous.keys.toSet();
      bool cancelled() => requestId != _navigationRequestId;
      void publish(LocalDirectoryScanProgress progress) {
        if (cancelled()) return;
        runInAction(() {
          _directoryProgress.value = progress;
          final additions =
              progress.newItems.where((item) => visible.add(item.location));
          items.addAll(_applySeriesTitleOverrides(additions));
        });
      }

      final scanner = _scanner;
      final sortMode = LocalSortMode.fromValue(sortBy);
      final ascending = sortAscending;
      final result = scanner is IProgressiveLocalMediaScanner
          ? await scanner.scan(
              path,
              sortMode: sortMode,
              ascending: ascending,
              isCancelled: cancelled,
              recursive: recursive,
              cachedItems: recursive ? const {} : previous,
              onProgress: publish,
            )
          : await scanner.scan(
              path,
              sortMode: sortMode,
              ascending: ascending,
              isCancelled: cancelled,
            );
      if (requestId != _navigationRequestId) {
        AppLogger().i('LocalController: ignored stale scan result from $path');
        return;
      }
      lastDirectoryScan = result;
      final scanned = result.items.map((item) => item.location).toSet();
      // 快速读取只核对当前层，子目录仍使用缓存，不能据此覆盖完整扫描统计。
      final retained = previous.values.where(
        (item) =>
            !scanned.contains(item.location) &&
            ((!recursive && !p.equals(path, p.dirname(item.path))) ||
                result.failedPaths.any((failed) =>
                    p.equals(failed, item.path) ||
                    p.isWithin(failed, item.path))),
      );
      final combined = [...result.items, ...retained];
      if (combined.length != result.items.length ||
          sortMode.value != sortBy ||
          ascending != sortAscending) {
        LocalMediaScanner.sortItems(
            combined, LocalSortMode.fromValue(sortBy), sortAscending);
      }
      items = ObservableList.of(
          _mergeIndexedMetadata(_applySeriesTitleOverrides(combined)));
      if (result.failedPaths.isNotEmpty) {
        errorMessage = result.sourceAccessible
            ? '${result.failedPaths.length} 项读取失败，已保留可用内容；请检查目录权限后重试'
            : '目录暂不可用，已保留原有资料；请连接磁盘或重新选择目录';
      }
      if (recursive && result.failedPaths.isEmpty) {
        await _tryUpdateMediaSourceScanSummary(path, result);
      }
      if (requestId != _navigationRequestId) return;
      AppLogger().i(
        'LocalController: loaded ${items.length} items from $path, skipped ${result.skippedCount}',
      );
    } on LocalDirectoryScanCancelled {
      if (requestId == _navigationRequestId) _directoryScanStopped.value = true;
    } catch (e) {
      if (requestId != _navigationRequestId) {
        AppLogger().i(
          'LocalController: ignored stale scan error from $path: $e',
        );
        return;
      }
      errorMessage = '读取目录失败: $e';
      AppLogger().e('LocalController: failed to read directory: $e');
    } finally {
      if (requestId == _navigationRequestId) {
        _directoryProgress.value = null;
        isLoading = false;
      }
    }
  }

  @override
  @action
  Future<Map<String, int>> fetchPosters() async {
    final groups = _seriesGrouper.group(items);
    final targets =
        groups.expand((group) => group.episodes).toList(growable: false);
    return _fetchPostersForItems(targets);
  }

  @override
  @action
  Future<Map<String, int>> fetchPosterForItem(LocalFileItem item) async {
    return _fetchPostersForItems([item]);
  }

  @override
  @action
  Future<Map<String, int>> fetchPosterForItems(
    List<LocalFileItem> targetItems,
  ) async {
    return _fetchPostersForItems(targetItems);
  }

  Future<Map<String, int>> _fetchPostersForItems(
    List<LocalFileItem> targetItems,
  ) async {
    if (isFetchingPosters) {
      return PosterScrapeResult.empty.toMap();
    }

    final posterRequestId = ++_posterRequestId;
    final posterPath = currentPath;
    final navigationRequestId = _navigationRequestId;
    isFetchingPosters = true;
    _applyPosterProgress(const PosterScrapeProgress(
      phase: PosterScrapePhase.preparing,
      current: 0,
      total: 0,
      fileName: '',
      progress: 0,
    ));

    PosterScrapeResult result = PosterScrapeResult.empty;
    var cancelled = false;
    try {
      final batchResult = await _metadataCoordinator.fetchPosters(
        targetItems,
        isCancelled: () => !_isCurrentPosterRequest(
          posterRequestId,
          posterPath,
          navigationRequestId,
        ),
        onProgress: (progress) {
          if (_isCurrentPosterRequest(
            posterRequestId,
            posterPath,
            navigationRequestId,
          )) {
            _applyPosterProgress(progress);
          }
        },
        fallbackCover: (item) {
          return _fallbackCoverForPoster(item, targetItems);
        },
      );
      result = batchResult.result;
      cancelled = batchResult.cancelled;
    } catch (e) {
      AppLogger().e('LocalController: fetchPosters error: $e');
    } finally {
      if (posterRequestId == _posterRequestId) {
        isFetchingPosters = false;
        _resetPosterProgress();
      }
    }

    if (!cancelled &&
        _isCurrentPosterRequest(
          posterRequestId,
          posterPath,
          navigationRequestId,
        )) {
      final refreshNavigationRequestId = _navigationRequestId + 1;
      await refresh();
      if (_isCurrentPosterRequest(
        posterRequestId,
        posterPath,
        refreshNavigationRequestId,
      )) {
        await _syncIndexedCovers(
          targetItems,
          coversByLocationId: result.coversByLocationId,
          posterRequestId: posterRequestId,
          posterPath: posterPath,
          navigationRequestId: refreshNavigationRequestId,
        );
      }
    }
    return result.toMap();
  }

  FutureOr<String?> _fallbackCoverForPoster(
    LocalFileItem item,
    List<LocalFileItem> targetItems,
  ) async {
    final cached = _findIndexedTmdbCover(item.path);
    if (cached != null) return cached;

    final seriesName = item.episodeInfo?.seriesName.trim();
    if (seriesName == null || seriesName.isEmpty) return null;

    final indexed = _mediaIndexRepository.getByLocation(item.location);
    if (indexed == null) return null;
    final scope = LocalTmdbEpisodeBinding.scope(indexed);
    final result = await _tmdbScrapeService.scrapeSeries(
      apiKey: _tmdbApiKey,
      seriesName: seriesName,
      itemIds: {
        for (final entry in _mediaIndexRepository.getAll())
          if (LocalTmdbEpisodeBinding.scope(entry) == scope) entry.id,
      },
      options: tmdbScrapeOptions,
    );
    return _tmdbImageUrl(
      result.metadata?.imageOverride.poster ?? result.metadata?.posterUrl,
    );
  }

  String? _findIndexedTmdbCover(String path) {
    for (final indexed in localLibraryItems) {
      if (indexed.path == path) {
        final cover = _tmdbImageUrl(
          indexed.tmdb?.imageOverride.poster ?? indexed.tmdb?.posterUrl,
        );
        if (cover != null && cover.isNotEmpty) return cover;
      }
    }
    return null;
  }

  Future<void> _syncIndexedCovers(
    List<LocalFileItem> targetItems, {
    required Map<String, String> coversByLocationId,
    required int posterRequestId,
    required String posterPath,
    required int navigationRequestId,
  }) async {
    var updated = false;
    for (final item in targetItems) {
      if (!_isCurrentPosterRequest(
        posterRequestId,
        posterPath,
        navigationRequestId,
      )) {
        return;
      }
      final indexed = _mediaIndexRepository.getByLocation(item.location);
      if (indexed == null) continue;

      final cover = coversByLocationId[item.location.stableId] ??
          (item.location.isFile
              ? await LocalCoverFinder().findVideoCover(item.path)
              : null);
      if (cover == null || cover.isEmpty || cover == indexed.cover) {
        continue;
      }

      if (!_isCurrentPosterRequest(
        posterRequestId,
        posterPath,
        navigationRequestId,
      )) {
        return;
      }
      await _mediaIndexRepository.patchItem(
          indexed, indexed.copyWith(cover: cover));
      if (!_isCurrentPosterRequest(
        posterRequestId,
        posterPath,
        navigationRequestId,
      )) {
        return;
      }
      updated = true;
    }
    if (updated &&
        _isCurrentPosterRequest(
          posterRequestId,
          posterPath,
          navigationRequestId,
        )) {
      _reloadLocalLibraryIndexSafe();
    }
  }

  @override
  @action
  Future<int> fetchMediaInfo() async {
    if (isFetchingMediaInfo) return 0;

    final videoItems = items.where((item) => item.isVideo).toList();
    if (videoItems.isEmpty) return 0;

    final path = currentPath;
    final navigationRequestId = _navigationRequestId;
    isFetchingMediaInfo = true;
    mediaInfoCurrent = 0;
    mediaInfoTotal = videoItems.length;
    mediaInfoCurrentFile = '';
    final indexUpdates = <String, LocalMediaIndexItem>{};
    final indexOriginals = <String, LocalMediaIndexItem>{};
    try {
      final result = await _metadataCoordinator.probeMediaInfo(
        videoItems,
        isCancelled: () =>
            path != currentPath || navigationRequestId != _navigationRequestId,
        onProgress: (progress) {
          mediaInfoCurrent = progress.current;
          mediaInfoCurrentFile = progress.fileName;
        },
        onResult: (update) {
          final index = items.indexWhere(
            (currentItem) => currentItem.path == update.item.path,
          );
          if (index < 0) return;
          items[index] = items[index].copyWith(
            duration: update.info.duration,
            videoWidth: update.info.width,
            videoHeight: update.info.height,
          );
          final indexed = _mediaIndexRepository.getByPath(update.item.path);
          if (indexed != null) {
            indexOriginals[indexed.id] = indexed;
            indexUpdates[indexed.id] = indexed.copyWith(
              durationMillis: update.info.duration?.inMilliseconds ??
                  indexed.durationMillis,
              videoWidth: update.info.width ?? indexed.videoWidth,
              videoHeight: update.info.height ?? indexed.videoHeight,
              indexedAt: DateTime.now(),
            );
          }
        },
      );
      if (indexUpdates.isNotEmpty) {
        await _mediaIndexRepository.patchItems(indexUpdates,
            originals: indexOriginals);
        _reloadLocalLibraryIndexSafe();
      }
      return result.updated;
    } finally {
      isFetchingMediaInfo = false;
      mediaInfoCurrentFile = '';
      mediaInfoCurrent = 0;
      mediaInfoTotal = 0;
    }
  }

  @override
  @action
  Future<int> fetchThumbnails() async {
    if (isFetchingThumbnails) return 0;

    final videoItems = items
        .where((item) =>
            item.isVideo && (item.cover == null || item.cover!.isEmpty))
        .toList();
    if (videoItems.isEmpty) return 0;

    final path = currentPath;
    final navigationRequestId = _navigationRequestId;
    isFetchingThumbnails = true;
    thumbnailCurrent = 0;
    thumbnailTotal = videoItems.length;
    thumbnailCurrentFile = '';
    try {
      final result = await _metadataCoordinator.generateThumbnails(
        videoItems,
        isCancelled: () =>
            path != currentPath || navigationRequestId != _navigationRequestId,
        onProgress: (progress) {
          thumbnailCurrent = progress.current;
          thumbnailCurrentFile = progress.fileName;
        },
        onResult: (update) {
          final index = items.indexWhere(
            (currentItem) => currentItem.path == update.item.path,
          );
          if (index < 0) return;
          items[index] = items[index].copyWith(cover: update.thumbnailPath);
        },
      );
      return result.updated;
    } finally {
      isFetchingThumbnails = false;
      thumbnailCurrentFile = '';
      thumbnailCurrent = 0;
      thumbnailTotal = 0;
    }
  }

  Future<bool> setRootDirectory(String path) =>
      _directoryAction.run(() => _setRootDirectory(path));

  Future<bool> _setRootDirectory(String path) async {
    final requestId = ++_navigationRequestId;
    _directoryScanStopped.value = false;
    _directoryProgress.value = null;
    isLoading = true;
    final exists = await _canOpenDirectory(path);
    if (requestId != _navigationRequestId) return false;
    if (!exists) {
      isLoading = false;
      errorMessage = '目录暂不可用，请连接磁盘后重试，或重新选择目录：$path';
      AppLogger().w('LocalController: root directory not found: $path');
      return false;
    }
    final saved = await _tryUpsertMediaSource(path);
    if (requestId != _navigationRequestId) return false;
    if (!saved) {
      isLoading = false;
      errorMessage = '未能将文件夹保存为媒体源，请重新添加：$path';
      return false;
    }
    await _trySaveDefaultDirectory(path);
    if (requestId != _navigationRequestId) return false;
    _lastResolvedStartPath = path;
    await _navigateTo(path, requestId, directoryVerified: true);
    return requestId == _navigationRequestId;
  }

  @override
  @action
  void reloadMediaSources() {
    _verifiedAt = null;
    _indexGeneration++;
    _reloadMediaSourcesSafe();
    unawaited(refreshSourceAvailability());
  }

  @override
  @action
  Future<bool> removeMediaSource(String path) async {
    try {
      final removed = await _sourceCoordinator.removeSource(
        path,
        scanInProgress: isIndexingLibrary,
      );
      if (isIndexingLibrary) return false;
      _reloadMediaSourcesSafe();
      _reloadLocalLibraryIndexSafe();
      return removed;
    } catch (e) {
      AppLogger().w(
        'LocalController: failed to remove local media source: $path',
        error: e,
      );
      return false;
    }
  }

  int _sourceProbeGeneration = 0;
  final _categorySourceGeneration = <String, int>{};

  bool isMediaSourceAvailable(LocalMediaSource source) =>
      _sourceAccessibility[source.id] ?? true;

  Future<void> refreshSourceAvailability() async {
    final generation = ++_sourceProbeGeneration;
    final sources =
        mediaSources.where((source) => source.location.isFile).toList();
    await Future.wait(sources.map((source) async {
      try {
        final available = await _directoryExists(source.path);
        if (generation != _sourceProbeGeneration ||
            (_categorySourceGeneration[source.id] ?? -1) >= generation ||
            !mediaSources.any((current) => current.id == source.id)) {
          return;
        }
        runInAction(() => _recordSourceAvailability(source, available));
      } on FileSystemException catch (error) {
        AppLogger().w('本地来源可用性检查失败', error: error);
      }
    }));
  }

  void _recordSourceAvailability(LocalMediaSource source, bool available) {
    if (_sourceAccessibility[source.id] == available) return;
    _sourceAccessibility[source.id] = available;
    _cachedLocalSourceAvailability[source.id] = source.enabled && available;
    _verifiedAt = null;
    _indexGeneration++;
  }

  int unavailableMediaSourceCount() =>
      mediaSources.where((source) => !isMediaSourceAvailable(source)).length;

  @override
  @action
  Future<int> removeUnavailableMediaSources() async {
    final removedCount = await _sourceCoordinator.removeUnavailableSources(
      mediaSources.where((source) => source.location.isFile),
      scanInProgress: isIndexingLibrary,
    );
    if (isIndexingLibrary) return 0;
    _reloadMediaSourcesSafe();
    _reloadLocalLibraryIndexSafe();
    return removedCount;
  }

  @override
  @computed
  int get localLibraryVideoCount => localLibraryItems.length;

  @override
  @computed
  int get mediaLibraryVideoCount => localLibraryItems.length;

  @override
  @computed
  int get localLibrarySeriesCount => localLibrarySeries.length;

  @override
  @computed
  List<LocalMediaSeries> get localLibrarySeries => _libraryBuilder.buildSeries(
        localLibraryItems,
        sourceTitlesByMediaId: localSourceTitlesByMediaId,
        legacyTitlesByMediaId: localLegacySeriesTitlesByMediaId,
      );

  Map<String, String> get localSourceTitlesByMediaId => _availableTitles.value;

  late final _availableTitles =
      Computed(() => _sourceTitlesFor(localLibraryItems), keepAlive: true);

  Map<String, String> _sourceTitlesFor(
      Iterable<LocalMediaIndexItem> indexedItems) {
    return {
      for (final group
          in _localSourceGroups(indexedItems, applyTitleOverrides: true))
        for (final item in group.episodes)
          (item.location.isFile
              ? LocalMediaIndexItem.normalizePath(item.path)
              : item.location.stableId): group.title,
    };
  }

  Map<String, List<String>> get localLegacySeriesTitlesByMediaId =>
      _availableLegacyTitles.value;

  late final _availableLegacyTitles =
      Computed(() => _legacyTitlesFor(localLibraryItems), keepAlive: true);

  Map<String, List<String>> _legacyTitlesFor(
      Iterable<LocalMediaIndexItem> indexedItems) {
    final indexedById = {for (final item in indexedItems) item.id: item};
    final sourceTitles = _sourceTitlesFor(indexedItems);
    final oldTitles = {
      for (final group in _libraryBuilder.buildSeries(indexedItems))
        for (final item in group.episodes) item.id: group.title,
    };
    final candidatesById = <String, Set<String>>{};
    final owners = <String, Set<String>>{};
    String aliasKey(LocalMediaIndexItem item, String title) =>
        '${item.parentLocation.stableId}|${Uri.encodeComponent(title.toLowerCase())}';
    for (final group
        in _localSourceGroups(indexedItems, applyTitleOverrides: false)) {
      for (final file in group.episodes) {
        final id = file.location.isFile
            ? LocalMediaIndexItem.normalizePath(file.path)
            : file.location.stableId;
        final item = indexedById[id]!;
        final rawTitle = _seriesGrouper.group([file]).single.title;
        final owner = rawTitle.toLowerCase();
        final candidates = <String>{
          rawTitle,
          ...[sourceTitles[id], oldTitles[id], item.tmdb?.title]
              .whereType<String>()
              .map((title) => title.trim())
              .where((title) => title.isNotEmpty),
        };
        candidatesById[id] = candidates;
        for (final title in candidates) {
          owners
              .putIfAbsent(aliasKey(item, title), () => <String>{})
              .add(owner);
        }
      }
    }
    return {
      for (final entry in candidatesById.entries)
        entry.key: entry.value
            .where((title) =>
                owners[aliasKey(indexedById[entry.key]!, title)]!.length == 1)
            .toList(growable: false),
    };
  }

  Iterable<LocalVideoGroup> _localSourceGroups(
    Iterable<LocalMediaIndexItem> indexedItems, {
    required bool applyTitleOverrides,
  }) {
    final parser = LocalEpisodeParser();
    final entries = parser.directoryAnalyzer.analyze(
      indexedItems
          .where((item) => item.location.isFile)
          .map((item) => item.path),
    );
    final byDirectory = <String, List<LocalFileItem>>{};
    for (final item in indexedItems) {
      byDirectory.putIfAbsent(item.parentLocation.stableId, () => []).add(
            LocalFileItem(
              location: item.location,
              name: item.name,
              size: item.size,
              modified: item.modified,
              isDirectory: false,
              isVideo: true,
              episodeInfo: item.episodeSection != null
                  ? item.displayEpisodeInfo
                  : item.location.isFile
                      ? parser.fromEntry(entries[item.path]!)
                      : item.episodeInfo,
              seriesTitleOverride: applyTitleOverrides
                  ? _seriesTitleOverrideRepository
                      .getForDirectory(item.parentPath)
                  : null,
            ),
          );
    }
    return byDirectory.values.expand(_seriesGrouper.group);
  }

  CloudMediaLibrary get localMediaLibrary => _availableSnapshot.value;

  late final _availableSnapshot = Computed(
      () => const CloudMediaLibraryAggregator().build(
            localItems: localLibraryItems,
            localSourceTitlesByMediaId: localSourceTitlesByMediaId,
            localLegacyTitlesByMediaId: localLegacySeriesTitlesByMediaId,
            cloudItems: const <CloudMediaIndexItem>[],
            cloudSources: const <CloudSource>[],
          ),
      keepAlive: true);

  CloudMediaLibrary get cachedLocalMediaLibrary => _cachedSnapshot.value;

  late final _cachedSnapshot = Computed(
      () => const CloudMediaLibraryAggregator().build(
            localItems: cachedLocalLibraryItems,
            localSourceTitlesByMediaId:
                _sourceTitlesFor(cachedLocalLibraryItems),
            localLegacyTitlesByMediaId:
                _legacyTitlesFor(cachedLocalLibraryItems),
            localSourceAvailability: _cachedLocalSourceAvailability,
            missingLocalIds: _missingPaths.value,
            localSourceNames: _cachedLocalSourceNames,
            cloudItems: const [],
            cloudSources: const [],
          ),
      keepAlive: true);

  CloudMediaLibrary get combinedMediaLibrary =>
      const CloudMediaLibraryAggregator().build(
        localItems: localLibraryItems,
        localSourceTitlesByMediaId: localSourceTitlesByMediaId,
        localLegacyTitlesByMediaId: localLegacySeriesTitlesByMediaId,
        cloudItems: cloudLibraryItems,
        cloudSources: cloudLibrarySources,
      );

  List<MediaLibrarySeries> get visibleMediaLibrarySeries =>
      combinedMediaLibrary.filterBySource(selectedLibrarySourceId);

  void selectLibrarySource(String sourceId) {
    selectedLibrarySourceId = sourceId;
  }

  Future<void> reloadCloudLibraryIndex({bool throwOnFailure = false}) async {
    try {
      final sources = await _cloudSourceRepository.getAll();
      final items = <CloudMediaIndexItem>[];
      for (final source in sources) {
        final sourceItems =
            await _cloudMediaIndexRepository.getBySource(source.id);
        items.addAll(
          sourceItems.where(
            (item) =>
                CloudSourcePathScope.containsSourcePath(
                  source,
                  item.remotePath,
                ) &&
                LocalVideoFileTypes.isRecognizedVideoSize(item.size,
                    minSizeBytes: _cloudMinSizeBytesProvider?.call() ?? 0),
          ),
        );
      }
      runInAction(() {
        cloudLibrarySources
          ..clear()
          ..addAll(sources);
        cloudLibraryItems
          ..clear()
          ..addAll(items);
      });
    } on Object catch (error, stackTrace) {
      AppLogger().w(
        'LocalController: failed to load cloud media library',
        error: error,
        stackTrace: stackTrace,
      );
      if (throwOnFailure) rethrow;
    }
  }

  @override
  @action
  Future<LibraryGenreBackfillResult> refreshLibraryGenres() async {
    if (isRefreshingLibraryGenres) {
      return const LibraryGenreBackfillResult(
        updatedWorks: 0,
        failedWorks: 0,
      );
    }
    isRefreshingLibraryGenres = true;
    libraryGenreRefreshProgress = '正在检查类型标签';
    libraryGenreRefreshError = null;
    try {
      final result = await _genreBackfillService.backfill(
        apiKey: _tmdbApiKey,
        localItems: localLibraryItems.toList(growable: false),
        cloudItems: cloudLibraryItems.toList(growable: false),
        onProgress: (current, total) => runInAction(() {
          libraryGenreRefreshProgress = '正在补齐类型 $current/$total';
        }),
      );
      _reloadLocalLibraryIndexSafe();
      await reloadCloudLibraryIndex();
      libraryGenreRefreshProgress = '已更新 ${result.updatedWorks} 个作品类型';
      if (result.failedWorks > 0) {
        libraryGenreRefreshError = '${result.failedWorks} 个作品暂时无法更新';
      }
      return result;
    } on Object catch (error, stackTrace) {
      libraryGenreRefreshError = '类型标签更新失败，请稍后重试';
      AppLogger().w(
        'LocalController: genre backfill failed',
        error: error,
        stackTrace: stackTrace,
      );
      return const LibraryGenreBackfillResult(
        updatedWorks: 0,
        failedWorks: 1,
      );
    } finally {
      isRefreshingLibraryGenres = false;
    }
  }

  Future<void> revealCloudLibrarySource(String sourceId) async {
    await reloadCloudLibraryIndex();
    runInAction(() => selectedLibrarySourceId = sourceId);
  }

  Future<bool> refreshCloudLibrarySource(String sourceId) async {
    final scan = _scanCloudSource;
    if (scan == null || refreshingCloudSourceIds.contains(sourceId)) {
      return false;
    }
    runInAction(() {
      refreshingCloudSourceIds.add(sourceId);
      cloudRefreshError = null;
    });
    try {
      await scan(sourceId);
      await reloadCloudLibraryIndex();
      return true;
    } on Object {
      runInAction(() => cloudRefreshError = '刷新网盘来源失败，请检查连接后重试');
      return false;
    } finally {
      runInAction(() => refreshingCloudSourceIds.remove(sourceId));
    }
  }

  int _indexGeneration = 0;
  final _cachedIndexVersion = Observable(0);
  int get cachedIndexVersion => _cachedIndexVersion.value;
  int? _verifiedThreshold;
  DateTime? _verifiedAt;
  Future<void>? _verification;
  final _missingPaths = Observable<Set<String>>(const {});

  Future<void> ensureCategoryIndex({bool refresh = false}) {
    final running = _verification;
    if (running != null) {
      if (refresh) _indexGeneration++;
      return running;
    }
    final checked = _verifiedAt;
    if (!refresh &&
        checked != null &&
        _verifiedThreshold == (_localMinSizeBytesProvider?.call() ?? 0) &&
        DateTime.now().difference(checked) < const Duration(minutes: 1)) {
      return Future.value();
    }
    final future = _verifyCategoryIndex().whenComplete(() {
      _verification = null;
    });
    _verification = future;
    return future;
  }

  Future<void> _verifyCategoryIndex() async {
    while (true) {
      final generation = _indexGeneration;
      final threshold = _localMinSizeBytesProvider?.call() ?? 0;
      final sourceGeneration = _sourceProbeGeneration;
      final indexed = _mediaIndexRepository.getAll().toList(growable: false);
      final sources = _indexedSources();
      final locations = {
        for (final item in indexed)
          item.sourceLocation.stableId: item.sourceLocation
      };
      final availability = <String, bool>{};
      await Future.wait(locations.entries.map((entry) async {
        final location = entry.value;
        availability[entry.key] = sources[entry.key]?.enabled != false &&
            (location.isDocument
                ? _sourceAccessibility[entry.key] ?? true
                : await _directoryExists(location.value));
      }));
      if (generation != _indexGeneration) continue;
      final missing = <String>{};
      for (var start = 0; start < indexed.length; start += 32) {
        await Future.wait(indexed.skip(start).take(32).map((item) async {
          if (availability[item.sourceLocation.stableId] == false ||
              (!item.location.isDocument && !await File(item.path).exists())) {
            missing.add(item.id);
          }
        }));
        if (generation != _indexGeneration) break;
      }
      if (generation != _indexGeneration ||
          sourceGeneration != _sourceProbeGeneration ||
          threshold != (_localMinSizeBytesProvider?.call() ?? 0)) {
        continue;
      }

      final available = indexed
          .where((item) =>
              !missing.contains(item.id) &&
              availability[item.sourceLocation.stableId] != false &&
              LocalVideoFileTypes.isRecognizedVideoSize(item.size,
                  minSizeBytes: threshold))
          .toList();
      runInAction(() {
        for (final entry in availability.entries) {
          final source = sources[entry.key];
          if (source != null && source.enabled) {
            _categorySourceGeneration[entry.key] = sourceGeneration;
            _sourceAccessibility[entry.key] = entry.value;
          }
        }
        _publishCachedIndex(indexed, sources, availability);
        if (!setEquals(_missingPaths.value, missing)) {
          _missingPaths.value = missing;
        }
        _publishLocalItems(available);
      });
      _verifiedAt = DateTime.now();
      _verifiedThreshold = threshold;
      return;
    }
  }

  @override
  @action
  void reloadLocalLibraryIndex() {
    _reloadLocalLibraryIndexSafe();
  }

  @override
  Future<void> reloadAvailableLocalLibraryIndex() =>
      ensureCategoryIndex(refresh: true);

  Future<int> refreshLocalLibraryDerivedMetadata() =>
      _refreshLocalLibraryDerivedMetadataSafe(++_derivedRequestId);

  @override
  @action
  Future<Map<String, int>> refreshLocalLibraryIndex({
    bool throwOnFailure = false,
  }) =>
      _refreshLocalLibraryIndex(throwOnFailure: throwOnFailure);

  Future<Map<String, int>> _refreshLocalLibraryIndex({
    bool throwOnFailure = false,
    Set<String>? onlySourceIds,
  }) async {
    if (isIndexingLibrary) {
      if (throwOnFailure) {
        throw const LocalLibraryScanInProgressException();
      }
      return const <String, int>{};
    }

    final availableSources = mediaSources
        .where((source) =>
            source.enabled &&
            (onlySourceIds == null || onlySourceIds.contains(source.id)))
        .toList(growable: false);
    if (availableSources.isEmpty) {
      libraryIndexSummary = '没有可扫描的媒体源';
      return const <String, int>{
        'sources': 0,
        'total': 0,
        'added': 0,
        'updated': 0,
        'reused': 0,
        'removed': 0,
        'skipped': 0,
        'changes': 0,
      };
    }

    cancelDerivedMetadataRefresh();
    isIndexingLibrary = true;
    cancelLibraryIndexRequested = false;
    libraryIndexFailures.clear();
    libraryIndexChanges.clear();
    libraryIndexCurrent = 0;
    libraryIndexTotal = 0;
    libraryIndexProgressValue = 0;
    libraryIndexCurrentFile = '';
    libraryIndexProgress = '正在准备媒体库索引';
    libraryIndexSummary = '';
    final task = LibraryTaskCenter.instance.start(
      LibraryTaskKind.localScan,
      '本地媒体库扫描',
      scope: availableSources.length == 1
          ? availableSources.single.name
          : '${availableSources.length} 个本地来源',
      retry: (keys) async {
        final retryIds = keys.isEmpty
            ? availableSources.map((source) => source.id).toSet()
            : keys.intersection(availableSources.map((s) => s.id).toSet());
        await _refreshLocalLibraryIndex(
          throwOnFailure: true,
          onlySourceIds: retryIds,
        );
      },
      onCancel: () => cancelLibraryIndexRequested = true,
    );
    task.updateProgress(total: availableSources.length, completed: 0);

    var totalCount = 0;
    var addedCount = 0;
    var updatedCount = 0;
    var reusedCount = 0;
    var removedCount = 0;
    var skippedCount = 0;
    var filteredBySizeCount = 0;
    var scanCancelled = false;

    try {
      for (var sourceIndex = 0;
          sourceIndex < availableSources.length;
          sourceIndex++) {
        final source = availableSources[sourceIndex];
        void onProgress(LocalMediaIndexProgress progress) {
          _applyLibraryIndexProgress(
            progress,
            sourceIndex: sourceIndex,
            sourceCount: availableSources.length,
          );
          task.updateProgress(
            value: ((sourceIndex + progress.progress) / availableSources.length)
                .clamp(0, 1)
                .toDouble(),
            completed: sourceIndex,
            total: availableSources.length,
            current: progress.currentPath,
          );
        }

        final typedIndexer = _mediaIndexer is ILocalMediaLocationIndexer
            ? _mediaIndexer as ILocalMediaLocationIndexer
            : null;
        final LocalMediaIndexResult result;
        if (typedIndexer != null) {
          result = await typedIndexer.indexSourceLocation(
            source.location,
            enrichMediaInfo: true,
            generateThumbnails: true,
            isCancelled: () => cancelLibraryIndexRequested,
            checkpoint: task.checkpoint,
            onProgress: onProgress,
          );
        } else if (source.location.isFile) {
          result = await _mediaIndexer.indexSource(
            source.path,
            enrichMediaInfo: true,
            generateThumbnails: true,
            isCancelled: () => cancelLibraryIndexRequested,
            checkpoint: task.checkpoint,
            onProgress: onProgress,
          );
        } else {
          throw UnsupportedError('当前索引器不支持 Android 文档来源');
        }
        _sourceProbeGeneration++;
        _recordSourceAvailability(source, result.sourceAccessible);
        if (result.mediaIdAliases.isNotEmpty) {
          try {
            await MediaLibraryUserStateRepository()
                .remapMediaIds(result.mediaIdAliases);
          } on Object {
            libraryIndexFailures.add(LocalMediaIndexFailure(
              path: source.path,
              message: '改名后的收藏关联未保存，原记录已保留，可在媒体分类中手动关联',
            ));
          }
        }
        totalCount += result.totalCount;
        addedCount += result.addedCount;
        updatedCount += result.updatedCount;
        reusedCount += result.reusedCount;
        removedCount += result.removedCount;
        skippedCount += result.skippedCount;
        filteredBySizeCount += result.filteredBySizeCount;
        libraryIndexFailures.addAll(result.failures);
        libraryIndexChanges.addAll(result.changes);
        for (final failure in result.failures) {
          task.failure(
            p.basename(failure.path.replaceAll('\\', '/')),
            failure.message,
            key: source.id,
          );
        }
        for (final change in result.changes) {
          final label = _taskChangeLabel(change.after ?? change.before);
          task.change(
            switch (change.kind) {
              LocalMediaIndexChangeKind.added => LibraryChangeKind.added,
              LocalMediaIndexChangeKind.removed => LibraryChangeKind.removed,
              LocalMediaIndexChangeKind.updated => LibraryChangeKind.updated,
              LocalMediaIndexChangeKind.failed => LibraryChangeKind.failed,
            },
            label,
            before:
                change.before == null ? null : _taskChangeLabel(change.before),
            after: change.after == null ? null : _taskChangeLabel(change.after),
          );
        }
        if (result.cancelled || cancelLibraryIndexRequested) {
          scanCancelled = true;
          libraryIndexSummary = '媒体库扫描已取消，已保留 $localLibraryVideoCount 个已索引视频';
          break;
        }
        if (result.sourceAccessible) {
          await _mediaSourceRepository.updateScanSummaryForLocation(
            location: source.location,
            fileCount: result.totalCount,
            videoCount: result.totalCount,
            directoryCount: 0,
            skippedCount: result.skippedCount,
          );
        }
      }
      _reloadMediaSourcesSafe();
      _reloadLocalLibraryIndexSafe();
      if (!scanCancelled) {
        try {
          final inherited =
              await _tmdbScrapeService.inheritMatchedSeriesMetadata();
          if (inherited > 0) {
            _reloadLocalLibraryIndexSafe();
            AppLogger().i(
              'LocalController: inherited TMDB metadata for '
              '$inherited index items',
            );
          }
        } on Object catch (error, stackTrace) {
          AppLogger().w(
            'LocalController: failed to inherit local TMDB metadata',
            error: error,
            stackTrace: stackTrace,
          );
        }
        final failureText = libraryIndexFailures.isEmpty
            ? ''
            : '，${libraryIndexFailures.length} 项需要处理';
        libraryIndexSummary =
            '媒体库已更新：$totalCount 个视频，$filteredBySizeCount 个因大小过滤，$localLibrarySeriesCount 个系列$failureText${totalCount == 0 && filteredBySizeCount == 0 && libraryIndexFailures.isEmpty ? '，未发现视频文件' : ''}';
        _autoScrapeTmdbAfterScan();
      }
      task.updateProgress(
        value: scanCancelled ? task.progress : 1,
        completed: availableSources.length,
        total: availableSources.length,
        current: scanCancelled ? '扫描已取消' : '本地媒体库扫描完成',
      );
      if (scanCancelled) {
        task.cancel();
      } else {
        task.finish();
      }
    } catch (e, stackTrace) {
      task.failure('本地媒体库扫描', '索引读取或保存失败', key: 'local-scan');
      task.fail('索引读取或保存失败');
      libraryIndexSummary = '媒体库索引失败，已保留原有资料，请重试';
      libraryIndexFailures.add(LocalMediaIndexFailure(
          path: currentPath, message: '索引读取或保存失败，请检查目录和磁盘后重试'));
      AppLogger().w(
        'LocalController: failed to refresh local library index',
        error: e,
        stackTrace: stackTrace,
      );
      if (throwOnFailure) rethrow;
    } finally {
      isIndexingLibrary = false;
      libraryIndexCurrentFile = '';
      libraryIndexCurrent = 0;
      libraryIndexTotal = 0;
      libraryIndexProgressValue = 0;
      libraryIndexProgress = '';
      if (task.status == LibraryTaskStatus.running ||
          task.status == LibraryTaskStatus.paused) {
        task.finish();
      }
    }

    if (throwOnFailure && scanCancelled) {
      throw const LocalLibraryScanCancelledException();
    }

    return <String, int>{
      'sources': availableSources.length,
      'total': totalCount,
      'added': addedCount,
      'updated': updatedCount,
      'reused': reusedCount,
      'removed': removedCount,
      'skipped': skippedCount,
      'filteredBySize': filteredBySizeCount,
      'failed': libraryIndexFailures.length,
      'changes': libraryIndexChanges.length,
      'cancelled': scanCancelled ? 1 : 0,
    };
  }

  String _taskChangeLabel(LocalMediaIndexItem? item) {
    if (item == null) return '媒体条目';
    final title = item.seriesName.trim();
    if (title.isNotEmpty) return title;
    final name = p.basename(item.path.replaceAll('\\', '/')).trim();
    return name.isEmpty ? '媒体条目' : name;
  }

  @override
  @action
  void cancelLocalLibraryIndex() {
    if (!isIndexingLibrary) return;
    cancelLibraryIndexRequested = true;
    libraryIndexProgress = '正在取消媒体库扫描';
  }

  @override
  @action
  Future<Map<String, int>> retryFailedLocalLibraryIndexItems() async {
    if (libraryIndexFailures.isEmpty) {
      return const <String, int>{};
    }
    final failedSourceIds = <String>{};
    for (final failure in libraryIndexFailures) {
      final source = mediaSources.where((item) =>
          failure.path == item.path ||
          failure.path.startsWith('${item.path}${Platform.pathSeparator}'));
      if (source.isNotEmpty) failedSourceIds.add(source.first.id);
    }
    return _refreshLocalLibraryIndex(
      onlySourceIds: failedSourceIds.isEmpty ? null : failedSourceIds,
    );
  }

  @override
  @action
  Future<int> scrapeTmdbMetadata() async {
    if (isScrapingTmdb) return 0;

    final items = localLibraryItems;
    if (items.isEmpty) return 0;

    final groups = <(String, String, String), List<LocalMediaIndexItem>>{};
    for (final item in items) {
      if (item.seriesName.trim().isEmpty ||
          !_tmdbCoordinator.needsScrape(item)) {
        continue;
      }
      (groups[LocalTmdbEpisodeBinding.scope(item)] ??= []).add(item);
    }
    // 先取得有编号正片的目录，再用已确认的剧集资料核对根目录中的无编号特别篇。
    final unmatched = groups.values.toList()
      ..sort((a, b) {
        final left = a.any((item) => item.episodeNumber != null);
        final right = b.any((item) => item.episodeNumber != null);
        return left == right
            ? 0
            : left
                ? -1
                : 1;
      });
    if (unmatched.isEmpty) {
      tmdbScrapeProgress = '所有系列已完成 TMDB 刮削';
      return 0;
    }
    if (_tmdbApiKey.isEmpty) {
      tmdbScrapeProgress = '请先在设置中填写 TMDB API Key';
      return 0;
    }

    isScrapingTmdb = true;
    tmdbScrapeCurrent = 0;
    tmdbScrapeTotal = unmatched.length;
    tmdbScrapeProgress = '正在刮削 TMDB 信息...';
    var matched = 0;

    try {
      for (final group in unmatched) {
        final seriesName = group.first.seriesName.trim();
        tmdbScrapeCurrent++;
        tmdbScrapeProgress =
            '正在匹配 $seriesName ($tmdbScrapeCurrent/$tmdbScrapeTotal)';

        final result = await _tmdbScrapeService.scrapeSeries(
          apiKey: _tmdbApiKey,
          seriesName: seriesName,
          itemIds: group.map((item) => item.id).toSet(),
          options: tmdbScrapeOptions,
        );
        if (result.status == TmdbScrapeStatus.matched) matched++;
      }
      _reloadLocalLibraryIndexSafe();
      tmdbScrapeProgress =
          matched > 0 ? '已完成 $matched 个系列的 TMDB 刮削' : '没有可自动匹配的 TMDB 信息';
    } catch (e) {
      tmdbScrapeProgress = 'TMDB 刮削出错';
      AppLogger().w('LocalController: TMDB scrape failed', error: e);
    } finally {
      isScrapingTmdb = false;
    }

    return matched;
  }

  Future<TmdbScrapeResult> scrapeSeriesWithTmdb(
    String seriesName, {
    bool force = true,
    TmdbScrapeOptions? options,
    Set<String>? itemIds,
  }) async {
    final result = await _tmdbScrapeService.scrapeSeries(
      apiKey: _tmdbApiKey,
      seriesName: seriesName,
      itemIds: itemIds,
      force: force,
      options: options ?? tmdbScrapeOptions,
    );
    _reloadLocalLibraryIndexSafe();
    return result;
  }

  Future<TmdbScrapeResult> selectTmdbCandidate(
      String seriesName, TmdbMetadata candidate,
      {TmdbScrapeOptions? options, Set<String>? itemIds}) async {
    final result = await _tmdbScrapeService.selectCandidate(
      apiKey: _tmdbApiKey,
      seriesName: seriesName,
      candidate: candidate,
      itemIds: itemIds,
      options: options ?? tmdbScrapeOptions,
    );
    _reloadLocalLibraryIndexSafe();
    return result;
  }

  Future<TmdbImageSet> loadLocalTmdbImages(
    String seriesName, {
    TmdbImageKind kind = TmdbImageKind.poster,
    int? seasonNumber,
    int? episodeNumber,
  }) async {
    final service = LocalTmdbImageSelectionService(
      indexRepository: _mediaIndexRepository,
      metadataRepository: TmdbMetadataRepository(),
      client: _tmdbClientContextRegistry.contextFor(_tmdbApiKey).client,
    );
    return service.imagesForSeries(
      seriesName,
      kind: kind,
      seasonNumber: seasonNumber,
      episodeNumber: episodeNumber,
      language: tmdbScrapeOptions.language,
    );
  }

  Future<void> selectLocalTmdbImage({
    required String seriesName,
    required TmdbImageKind kind,
    required String filePath,
    int? seasonNumber,
    int? episodeNumber,
  }) async {
    final startedAt = DateTime.now();
    final normalized = normalizeTmdbImagePath(filePath);
    if (normalized == null) throw ArgumentError.value(filePath, 'filePath');
    final service = LocalTmdbImageSelectionService(
      indexRepository: _mediaIndexRepository,
      metadataRepository: TmdbMetadataRepository(),
      client: _tmdbClientContextRegistry.contextFor(_tmdbApiKey).client,
    );
    await service.selectSeriesImage(
      seriesName: seriesName,
      kind: kind,
      filePath: filePath,
      seasonNumber: seasonNumber,
      episodeNumber: episodeNumber,
    );
    _reloadLocalLibraryIndexSafe();
    _logLocalTmdbImageDisplay(
      seriesName: seriesName,
      kind: kind,
      seasonNumber: seasonNumber,
      episodeNumber: episodeNumber,
      selectedPath: normalized,
      startedAt: startedAt,
    );
  }

  Future<void> clearLocalTmdbImage({
    required String seriesName,
    required TmdbImageKind kind,
    int? seasonNumber,
    int? episodeNumber,
  }) async {
    final startedAt = DateTime.now();
    final service = LocalTmdbImageSelectionService(
      indexRepository: _mediaIndexRepository,
      metadataRepository: TmdbMetadataRepository(),
      client: _tmdbClientContextRegistry.contextFor(_tmdbApiKey).client,
    );
    await service.clearSeriesImage(
      seriesName: seriesName,
      kind: kind,
      seasonNumber: seasonNumber,
      episodeNumber: episodeNumber,
    );
    _reloadLocalLibraryIndexSafe();
    _logLocalTmdbImageDisplay(
      seriesName: seriesName,
      kind: kind,
      seasonNumber: seasonNumber,
      episodeNumber: episodeNumber,
      startedAt: startedAt,
    );
  }

  Future<CloudTmdbMatchOutcome> scrapeCloudSeries(MediaLibrarySeries series,
      {bool forceManual = false}) async {
    final service = await _cloudTmdbService();
    final result = forceManual
        ? await service.searchCandidates(
            seriesName: series.seriesKey, options: tmdbScrapeOptions)
        : await service.match(
            sourceId: series.sourceId,
            seriesName: series.seriesKey,
            options: tmdbScrapeOptions,
          );
    await reloadCloudLibraryIndex();
    return result;
  }

  Future<void> selectCloudTmdbCandidate(
      MediaLibrarySeries series, TmdbMetadata candidate) async {
    final service = await _cloudTmdbService();
    await service.select(
      sourceId: series.sourceId,
      seriesName: series.seriesKey,
      candidate: candidate,
      options: tmdbScrapeOptions,
    );
    await reloadCloudLibraryIndex();
  }

  Future<CloudTmdbMetadataService> _cloudTmdbService() async {
    final existing = _cloudTmdbMetadataService;
    if (existing != null) return existing;
    final apiKey = _tmdbApiKey;
    if (apiKey.isEmpty) throw StateError('请先在设置中填写 TMDB API Key');
    final cache = CloudPosterCache(
      cacheRoot: await _cloudCacheRootProvider(),
      downloader: TmdbImageClient.shared.downloadBytes,
    );
    final context = _tmdbClientContextRegistry.contextFor(apiKey);
    return _cloudTmdbMetadataService = CloudTmdbMetadataService(
      repository: _cloudMediaIndexRepository,
      client: context.client,
      cache: context.cache,
      posterCache: cache,
    );
  }

  String get _tmdbApiKey => _tmdbApiKeyProvider.read();

  TmdbScrapeOptions get tmdbScrapeOptions {
    return _tmdbCoordinator.options;
  }

  String? indexedSeriesNameForPaths(Iterable<String> paths) {
    final ids = paths.map(LocalMediaIndexItem.normalizePath).toSet();
    final indexedItems = <LocalMediaIndexItem>[
      ...localLibraryItems,
      ..._mediaIndexRepository.getAll(),
    ];
    for (final item in indexedItems) {
      if (!ids.contains(item.id)) continue;
      final name = item.seriesName.trim();
      if (name.isNotEmpty) return name;
    }
    return null;
  }

  TmdbMatchDraft localTmdbDraftForPaths({
    required String originalName,
    required Iterable<String> paths,
  }) {
    final ids = paths.map(LocalMediaIndexItem.normalizePath).toSet();
    final indexedById = <String, LocalMediaIndexItem>{
      for (final item in _mediaIndexRepository.getAll()) item.id: item,
      for (final item in localLibraryItems) item.id: item,
    };
    final items = indexedById.values
        .where((item) => ids.contains(item.id))
        .toList(growable: false);
    if (items.isEmpty) {
      throw StateError('请先扫描媒体库，再进行 TMDB 刮削');
    }
    final seasons = items
        .map((item) => item.seasonNumber)
        .whereType<int>()
        .where((value) => value >= 0)
        .toSet();
    final episodes = items
        .map((item) => item.episodeNumber)
        .whereType<int>()
        .where((value) => value > 0)
        .toSet();
    final releaseDate = items
        .map((item) => item.tmdb?.releaseDate)
        .whereType<String>()
        .firstOrNull;
    final year = releaseDate != null && releaseDate.length >= 4
        ? int.tryParse(releaseDate.substring(0, 4))
        : null;
    return TmdbMatchDraft(
      originalName: originalName,
      searchTitle: items.first.seriesName,
      mediaTypeMode: seasons.isNotEmpty || episodes.isNotEmpty
          ? TmdbMediaTypeMode.tv
          : TmdbMediaTypeMode.auto,
      year: year,
      seasonNumber: seasons.length == 1 ? seasons.single : null,
      episodeNumber: episodes.length == 1 ? episodes.single : null,
    );
  }

  Future<TmdbPreparedSearchOutcome> searchLocalTmdb(
    String seriesName,
    TmdbPreparedSearchRequest request, {
    Set<String>? itemIds,
  }) {
    return _tmdbScrapeService.searchPrepared(
      apiKey: _tmdbApiKey,
      seriesName: seriesName,
      request: request,
      itemIds: itemIds,
    );
  }

  Future<TmdbVisionSuggestion?> identifyLocalTmdb(String seriesName,
          {Set<String>? itemIds}) =>
      _tmdbScrapeService.identifySeries(seriesName, itemIds: itemIds);

  Future<TmdbPreparedSearchOutcome> searchLocalTmdbItem(
    String itemId,
    TmdbPreparedSearchRequest request,
  ) {
    return _tmdbScrapeService.searchItemPrepared(
      apiKey: _tmdbApiKey,
      itemId: itemId,
      request: request,
    );
  }

  Future<TmdbScrapeResult> scrapeEpisodeWithTmdb(
    String itemId, {
    bool force = true,
    TmdbScrapeOptions? options,
  }) async {
    final result = await _tmdbScrapeService.scrapeItem(
      apiKey: _tmdbApiKey,
      itemId: itemId,
      force: force,
      options: options ?? tmdbScrapeOptions,
    );
    _reloadLocalLibraryIndexSafe();
    return result;
  }

  Future<TmdbScrapeResult> selectTmdbCandidateForEpisode(
    String itemId,
    TmdbMetadata candidate, {
    String? seriesNameOverride,
    TmdbScrapeOptions? options,
  }) async {
    final result = await _tmdbScrapeService.selectItemCandidate(
      apiKey: _tmdbApiKey,
      itemId: itemId,
      candidate: candidate,
      seriesNameOverride: seriesNameOverride,
      options: options ?? tmdbScrapeOptions,
    );
    _reloadLocalLibraryIndexSafe();
    return result;
  }

  ManualEpisodeMatchController manualEpisodeMatchControllerForPaths({
    required Iterable<String> paths,
    required TmdbMetadata selectedSeries,
  }) =>
      manualEpisodeMatchSessionForPaths(
              paths: paths, selectedSeries: selectedSeries)
          .controller;

  ({
    ManualEpisodeMatchController controller,
    Map<String, LocalMediaIndexItem> snapshot,
  }) manualEpisodeMatchSessionForPaths({
    required Iterable<String> paths,
    required TmdbMetadata selectedSeries,
  }) {
    final apiKey = _tmdbApiKey;
    if (apiKey.isEmpty) {
      throw StateError('请先在设置中填写 TMDB API Key');
    }
    if (selectedSeries.mediaType != TmdbMediaType.tv) {
      throw StateError('剧集匹配只支持 TMDB 电视剧');
    }
    final selectedPaths = paths.toSet();
    final ids = selectedPaths.map(LocalMediaIndexItem.normalizePath).toSet();
    final indexedById = <String, LocalMediaIndexItem>{
      for (final item in localLibraryItems) item.id: item,
      for (final item in _mediaIndexRepository.getAll()) item.id: item,
    };
    for (final item in indexedById.values) {
      if (item.location.isDocument && selectedPaths.contains(item.path)) {
        ids.remove(LocalMediaIndexItem.normalizePath(item.path));
        ids.add(item.id);
      }
    }
    final selectedItems = indexedById.values
        .where((item) => ids.contains(item.id))
        .toList(growable: false);
    if (selectedItems.length != ids.length) {
      throw StateError('请先扫描媒体库，再进行剧集匹配');
    }
    final directories = selectedItems
        .map((item) =>
            (item.sourceLocation.stableId, item.parentLocation.stableId))
        .toSet();
    final related = const EpisodeLinkPlanner().relatedIds(
      selectedIds: ids,
      items: indexedById.values
          .where((item) => directories.contains(
                (item.sourceLocation.stableId, item.parentLocation.stableId),
              ))
          .map(LocalEpisodeRecognition.matchItem),
    );
    final snapshot = {
      for (final item in selectedItems) item.id: item,
      for (final item in indexedById.values)
        if (related.contains(item.id)) item.id: item,
    };
    const preMatcher = ManualEpisodePreMatcher();
    final matchItems = snapshot.values.map((item) {
      final parentName = p.basename(item.parentPath);
      final automatic = preMatcher.match(
        originalName: item.name,
        parentName: parentName,
        grandParentName: p.basename(p.dirname(item.parentPath)),
        expectedSeriesName: item.seriesName,
      );
      final input = LocalEpisodeRecognition.matchItem(item);
      return ManualEpisodeMatchItem(
        resourceId: item.id,
        sourceId: input.sourceId,
        originalName: item.name,
        originalPath: input.originalPath,
        seriesKey: item.seriesName,
        tmdbId: input.tmdbId,
        parentName: parentName,
        existingSeasonNumber: item.seasonNumber,
        existingEpisodeNumber: item.episodeNumber,
        automaticSeasonNumber: automatic?.seasonNumber ?? item.seasonNumber,
        automaticEpisodeNumber: automatic?.episodeNumber ?? item.episodeNumber,
        manualOverride: input.manualOverride,
      );
    }).toList(growable: false);
    final client = _tmdbClientContextRegistry.contextFor(apiKey).client;
    if (client is! ITmdbClientCapabilities) {
      throw StateError('当前 TMDB 客户端不支持季度详情');
    }
    final capabilities = client as ITmdbClientCapabilities;
    final controller = ManualEpisodeMatchController(
      selectedSeries: selectedSeries,
      items: matchItems,
      requestedIds: ids,
      loadDetails: (id, mediaType, language) =>
          _tmdbScrapeService.loadEpisodeCatalog(
        apiKey: apiKey,
        selected: selectedSeries,
        language: language,
        seasonNumbers: selectedItems.map((item) => item.seasonNumber).nonNulls,
      ),
      loadSeason: (id, seasonNumber, language) => capabilities.seasonDetails(
        id,
        seasonNumber,
        language: language,
      ),
    );
    return (controller: controller, snapshot: snapshot);
  }

  Future<LocalEpisodeMatchOutcome> saveManualEpisodeAssignments({
    required Iterable<String> paths,
    required List<ManualEpisodeAssignment> assignments,
    required TmdbMetadata metadata,
    required int selectedSeasonNumber,
    String? seriesNameOverride,
    Map<String, LocalMediaIndexItem>? snapshot,
    Set<String> automaticIds = const {},
    Set<String> excludedIds = const {},
    bool onlyCurrent = false,
  }) async {
    final documentIds = {
      for (final item in snapshot?.values ?? const <LocalMediaIndexItem>[])
        if (item.location.isDocument) item.path: item.id,
    };
    final outcome =
        await LocalEpisodeMatchService(repository: _mediaIndexRepository).save(
      resourceIds: paths
          .map((path) =>
              documentIds[path] ?? LocalMediaIndexItem.normalizePath(path))
          .toSet(),
      assignments: assignments,
      metadata: metadata,
      selectedSeasonNumber: selectedSeasonNumber,
      seriesNameOverride: seriesNameOverride,
      snapshot: snapshot,
      automaticIds: automaticIds,
      excludedIds: excludedIds,
      onlyCurrent: onlyCurrent,
    );
    _reloadLocalLibraryIndexSafe();
    final undo = outcome.undoAutomatic;
    return LocalEpisodeMatchOutcome(
      automatic: outcome.automatic,
      undoAutomatic: undo == null
          ? null
          : () async {
              await undo();
              runInAction(_reloadLocalLibraryIndexSafe);
            },
    );
  }

  String? _tmdbImageUrl(String? path) {
    if (path == null || path.trim().isEmpty) return null;
    if (path.startsWith('http://') || path.startsWith('https://')) return path;
    return 'https://image.tmdb.org/t/p/w780$path';
  }

  String? tmdbPosterUrlForPaths(Iterable<String> paths) {
    final ids = paths.map(LocalMediaIndexItem.normalizePath).toSet();
    final matches = localLibraryItems
        .where((item) => ids.contains(item.id))
        .toList(growable: false);
    final metadata = matches.map((item) => item.tmdb).nonNulls.firstOrNull;
    if (metadata == null) return null;
    final seasons = matches
        .map((item) => item.seasonNumber)
        .whereType<int>()
        .where((value) => value >= 0)
        .toSet();
    final poster = const TmdbPosterPolicy().select(
      metadata,
      seasonNumber: seasons.length == 1 ? seasons.single : null,
      options: const TmdbScrapeOptions.defaults(),
    );
    return _tmdbImageUrl(poster);
  }

  void _logLocalTmdbImageDisplay({
    required String seriesName,
    required TmdbImageKind kind,
    int? seasonNumber,
    int? episodeNumber,
    String? selectedPath,
    required DateTime startedAt,
  }) {
    final key = seriesName.trim().toLowerCase();
    final matching = localLibraryItems
        .where((item) => item.seriesName.trim().toLowerCase() == key)
        .toList(growable: false);
    final metadata = matching.map((item) => item.tmdb).nonNulls.firstOrNull;
    if (metadata == null) return;
    final displayPath = switch (kind) {
      TmdbImageKind.poster => const TmdbPosterPolicy().select(
          metadata,
          seasonNumber: seasonNumber,
          options: const TmdbScrapeOptions.defaults(),
        ),
      TmdbImageKind.backdrop =>
        metadata.imageOverride.backdrop ?? metadata.backdropUrl,
      TmdbImageKind.still => seasonNumber == null || episodeNumber == null
          ? null
          : metadata
              .imageOverride.episodeStills['$seasonNumber:$episodeNumber'],
    };
    final synced = selectedPath == null || kind == TmdbImageKind.still
        ? null
        : normalizeTmdbImagePath(displayPath) ==
            normalizeTmdbImagePath(selectedPath);
    TmdbImageSelectionLogger.write(
      scope: 'local',
      phase: 'display',
      target: episodeNumber != null
          ? 'episode'
          : seasonNumber != null
              ? 'season'
              : 'series',
      kind: kind,
      identity: seriesName,
      tmdbId: metadata.id,
      seasonNumber: seasonNumber,
      episodeNumber: episodeNumber,
      selectedPath: selectedPath,
      displayPath: displayPath,
      indexSynced: synced,
      elapsedMs: DateTime.now().difference(startedAt).inMilliseconds,
      result: synced == false ? 'mismatch' : 'success',
    );
  }

  @override
  @action
  Future<void> updateLocalLibraryItem(
    LocalMediaIndexItem item, {
    required String seriesName,
    int? seasonNumber,
    int? episodeNumber,
    String? episodeTitle,
    String? releaseGroup,
    String? resolution,
    String? source,
    String? codec,
  }) async {
    final updated = item.copyWith(
      seriesName:
          seriesName.trim().isEmpty ? item.seriesName : seriesName.trim(),
      seasonNumber: seasonNumber,
      episodeNumber: episodeNumber,
      episodeTitle: _emptyAsNull(episodeTitle),
      releaseGroup: _emptyAsNull(releaseGroup),
      resolution: _emptyAsNull(resolution),
      source: _emptyAsNull(source),
      codec: _emptyAsNull(codec),
      manualOverride: true,
      episodeMatchPending: false,
      indexedAt: DateTime.now(),
    );
    await _mediaIndexRepository.patchItem(item, updated);
    _reloadLocalLibraryIndexSafe();
  }

  @override
  @action
  Future<bool> updateLocalSeriesTitle(
    Iterable<String> videoPaths,
    String title,
  ) async {
    final normalizedTitle = title.trim();
    final paths = videoPaths.toSet();
    if (normalizedTitle.isEmpty || paths.isEmpty) return false;

    final ids = paths.map(LocalMediaIndexItem.normalizePath).toSet();
    await _seriesTitleOverrideRepository.saveForDirectories(
      paths.map(p.dirname).toSet(),
      normalizedTitle,
    );
    items = ObservableList.of(items.map((item) {
      return ids.contains(LocalMediaIndexItem.normalizePath(item.path))
          ? item.copyWith(seriesTitleOverride: normalizedTitle)
          : item;
    }));
    final originals = <String, LocalMediaIndexItem>{
      for (final item in _mediaIndexRepository.getAll())
        if (ids.contains(item.id)) item.id: item,
    };
    if (originals.isNotEmpty) {
      await _mediaIndexRepository.patchItems(
        {
          for (final item in originals.values)
            item.id: item.copyWith(
              seriesName: normalizedTitle,
              manualOverride: true,
              indexedAt: DateTime.now(),
            ),
        },
        originals: originals,
      );
    }
    _reloadLocalLibraryIndexSafe();
    return true;
  }

  String? _emptyAsNull(String? value) {
    final text = value?.trim();
    return text == null || text.isEmpty ? null : text;
  }

  @override
  @action
  Future<void> navigateUp() async {
    if (currentPath.isEmpty) return;
    final parent = Directory(currentPath).parent.path;
    if (parent == currentPath) return;
    await navigateTo(parent);
  }

  @override
  @action
  Future<void> refresh() async {
    if (currentPath.isEmpty) {
      await init();
      return;
    }
    await Future.wait([navigateTo(currentPath), refreshSourceAvailability()]);
  }

  @override
  @action
  Future<void> toggleSort(String field) async {
    if (sortBy == field) {
      sortAscending = !sortAscending;
    } else {
      sortBy = field;
      sortAscending = true;
    }
    if (_scanner is IProgressiveLocalMediaScanner) {
      final sorted = items.toList();
      LocalMediaScanner.sortItems(
          sorted, LocalSortMode.fromValue(sortBy), sortAscending);
      items = ObservableList.of(sorted);
    } else {
      await refresh();
    }
  }

  void _applyPosterProgress(PosterScrapeProgress progress) {
    posterCurrent = progress.current;
    posterTotal = progress.total;
    posterCurrentFile = progress.fileName;
    posterProgressValue = progress.progress;
    posterProgress = progress.label;
  }

  bool _isCurrentPosterRequest(
    int posterRequestId,
    String posterPath,
    int navigationRequestId,
  ) {
    return posterRequestId == _posterRequestId &&
        currentPath == posterPath &&
        _navigationRequestId == navigationRequestId;
  }

  void _resetPosterProgress() {
    posterProgress = '';
    posterProgressValue = 0;
    posterCurrentFile = '';
    posterCurrent = 0;
    posterTotal = 0;
  }

  void _applyLibraryIndexProgress(
    LocalMediaIndexProgress progress, {
    required int sourceIndex,
    required int sourceCount,
  }) {
    libraryIndexCurrent = progress.current;
    libraryIndexTotal = progress.total;
    libraryIndexCurrentFile = progress.currentPath.isEmpty
        ? ''
        : progress.currentPath.split(Platform.pathSeparator).last;
    final sourceProgress =
        sourceCount <= 0 ? 0.0 : (sourceIndex / sourceCount).clamp(0, 1);
    final perSourceProgress =
        sourceCount <= 0 ? 0.0 : progress.progress / sourceCount;
    libraryIndexProgressValue =
        (sourceProgress + perSourceProgress).clamp(0, 1);
    libraryIndexProgress =
        '${progress.label} (${sourceIndex + 1}/$sourceCount)';
  }

  void _recordPathHistory(String path) {
    if (pathHistory.isEmpty || pathHistory.first != path) {
      pathHistory.remove(path);
      pathHistory.insert(0, path);
      while (pathHistory.length > _LocalController._maxRecentDirectories) {
        pathHistory.removeLast();
      }
      unawaited(_trySaveRecentDirectories());
    }
  }

  Future<void> _loadRecentDirectoriesSafe() async {
    try {
      final paths = _preferences.recentDirectories
          .where((path) => path.isNotEmpty)
          .toList();
      pathHistory =
          ObservableList.of(paths.take(_LocalController._maxRecentDirectories));
      final missing = <String>{};
      await Future.wait(paths.toSet().map((path) async {
        if (!await _directoryExists(path)) missing.add(path);
      }));
      runInAction(() {
        final valid = {
          ...pathHistory
              .where((path) => path == currentPath || !missing.contains(path)),
          ...paths.where((path) => !missing.contains(path)),
        };
        pathHistory = ObservableList.of(
            valid.take(_LocalController._maxRecentDirectories));
      });
    } catch (e) {
      AppLogger()
          .w('LocalController: failed to load recent directories', error: e);
    }
  }

  Future<void> _trySaveRecentDirectories() async {
    final paths = pathHistory.toList();
    _recentDirectoriesWriteQueue = _recentDirectoriesWriteQueue
        .catchError((_) {})
        .then((_) => _preferences.saveRecentDirectories(paths));
    try {
      await _recentDirectoriesWriteQueue;
    } catch (e) {
      AppLogger()
          .w('LocalController: failed to save recent directories', error: e);
    }
  }

  Future<void> _trySaveLastDirectory(String path) async {
    try {
      await _preferences.saveLastLocalDirectory(path);
    } catch (e) {
      AppLogger().w(
        'LocalController: failed to save last directory: $path',
        error: e,
      );
    }
  }

  Future<void> _trySaveDefaultDirectory(String path) async {
    try {
      await _preferences.saveDefaultPath(path);
    } catch (e) {
      AppLogger().w(
        'LocalController: failed to save default directory: $path',
        error: e,
      );
    }
  }

  Future<bool> _tryUpsertMediaSource(String path) async {
    try {
      await _mediaSourceRepository.upsertPath(path);
      _reloadMediaSourcesSafe();
      return true;
    } catch (e) {
      AppLogger().w(
        'LocalController: failed to save local media source: $path',
        error: e,
      );
      return false;
    }
  }

  Future<void> addMediaSourceLocation(
    MediaLocation location, {
    required String displayName,
  }) async {
    await _mediaSourceRepository.upsertLocation(
      location,
      displayName: displayName,
    );
    _reloadMediaSourcesSafe();
  }

  Future<void> _tryUpdateMediaSourceScanSummary(
    String path,
    LocalScanResult result,
  ) async {
    try {
      // 浏览和访问上级目录只记录历史，只有明确添加的媒体源才写入统计。
      if (_mediaSourceRepository.getByPath(path) == null) return;
      await _mediaSourceRepository.updateScanSummary(
        path: path,
        fileCount: result.items.length,
        videoCount: result.items.where((item) => item.isVideo).length,
        directoryCount: result.items.where((item) => item.isDirectory).length,
        skippedCount: result.skippedCount,
      );
      _reloadMediaSourcesSafe();
    } catch (e) {
      AppLogger().w(
        'LocalController: failed to update local media source scan: $path',
        error: e,
      );
    }
  }

  void _reloadMediaSourcesSafe() {
    try {
      mediaSources = ObservableList.of(_mediaSourceRepository.getAll());
      final sourceIds = mediaSources.map((source) => source.id).toSet();
      _sourceAccessibility.removeWhere((id, _) => !sourceIds.contains(id));
      _categorySourceGeneration.removeWhere((id, _) => !sourceIds.contains(id));
    } catch (e) {
      AppLogger()
          .w('LocalController: failed to load local media sources', error: e);
    }
  }

  /// Fetch TMDB posters for directories that don't have a local cover.
  @override
  @action
  Future<int> fetchDirectoryCovers() async {
    if (isFetchingDirCovers) return 0;

    final dirs = items
        .where((item) =>
            item.isDirectory && (item.cover == null || item.cover!.isEmpty))
        .toList();
    if (dirs.isEmpty) {
      dirCoverProgress = '所有文件夹已有封面';
      return 0;
    }

    isFetchingDirCovers = true;
    dirCoverCurrent = 0;
    dirCoverTotal = dirs.length;
    dirCoverProgress = '正在获取封面...';
    var fetched = 0;

    try {
      for (final dirItem in dirs) {
        dirCoverCurrent++;
        dirCoverProgress =
            '正在获取 ${dirItem.name} ($dirCoverCurrent/$dirCoverTotal)';

        try {
          final posterUrl = await _posterService.searchPoster(
            rawFilename: dirItem.name,
          );
          if (posterUrl == null) continue;

          final savePath = LocalCoverFinder.directoryCoverPath(dirItem.path);

          final savedPath = await _posterService.downloadPosterTo(
            posterUrl,
            savePath,
          );
          if (savedPath != null) {
            fetched++;
          }
        } catch (e) {
          AppLogger().w(
            'LocalController: failed to fetch cover for ${dirItem.name}',
            error: e,
          );
        }
      }

      // Refresh items to pick up new covers.
      if (currentPath.isNotEmpty) {
        await navigateTo(currentPath);
      }

      dirCoverProgress = fetched > 0 ? '已获取 $fetched 个文件夹封面' : '未找到可用封面';
    } catch (e) {
      dirCoverProgress = '封面获取出错';
      AppLogger().w('LocalController: fetchDirectoryCovers failed', error: e);
    } finally {
      isFetchingDirCovers = false;
    }

    return fetched;
  }

  void _autoScrapeTmdbAfterScan() {
    if (!_tmdbCoordinator.shouldAutoScrape(localLibraryItems)) return;
    final unmatched = _tmdbCoordinator.unmatchedSeriesNames(localLibraryItems);
    if (unmatched.isEmpty) return;
    AppLogger().i(
      'LocalController: auto-scraping ${unmatched.length} series with TMDB',
    );
    unawaited(scrapeTmdbMetadata().then((matched) {
      if (matched > 0) {
        AppLogger().i(
          'LocalController: auto-scraped $matched series with TMDB',
        );
      }
    }).catchError((Object e) {
      AppLogger().w(
        'LocalController: automatic TMDB scrape failed',
        error: e,
      );
    }));
  }

  Map<String, LocalMediaSource> _indexedSources() => {
        for (final source in _mediaSourceRepository.getAll()) source.id: source,
      };

  void _publishCachedIndex(List<LocalMediaIndexItem> cached,
      Map<String, LocalMediaSource> sources, Map<String, bool> availability) {
    if (!mapEquals(_cachedLocalSourceAvailability, availability)) {
      _cachedLocalSourceAvailability
        ..clear()
        ..addAll(availability);
    }
    final names = {
      for (final entry in sources.entries) entry.key: entry.value.name
    };
    if (!mapEquals(_cachedLocalSourceNames, names)) {
      _cachedLocalSourceNames
        ..clear()
        ..addAll(names);
    }
    if (cachedIndexVersion == 0 ||
        cached.length != cachedLocalLibraryItems.length ||
        cached.asMap().entries.any((entry) =>
            !identical(entry.value, cachedLocalLibraryItems[entry.key]))) {
      cachedLocalLibraryItems
        ..clear()
        ..addAll(cached);
      _cachedIndexVersion.value++;
    }
  }

  void _reloadLocalLibraryIndexSafe() {
    _indexGeneration++;
    _verifiedAt = null;
    try {
      final threshold = _localMinSizeBytesProvider?.call() ?? 0;
      final cached = _mediaIndexRepository.getAll();
      final sources = _indexedSources();
      final availability = <String, bool>{};
      for (final item in cached) {
        final id = item.sourceLocation.stableId;
        availability.putIfAbsent(
            id,
            () =>
                sources[id]?.enabled != false &&
                (item.sourceLocation.isDocument
                    ? _sourceAccessibility[id] ?? true
                    : _sourceAccessibility[id] ??
                        _cachedLocalSourceAvailability[id] ??
                        false));
      }
      _publishCachedIndex(cached, sources, availability);
      final indexedItems = cached
          .where((item) => LocalVideoFileTypes.isRecognizedVideoSize(item.size,
              minSizeBytes: threshold))
          .toList(growable: false);
      final nextItems = indexedItems
          .where((item) =>
              !_missingPaths.value.contains(item.id) &&
              (_verifiedThreshold == null ||
                  availability[item.sourceLocation.stableId] != false))
          .toList();
      _publishLocalItems(nextItems);
    } catch (e) {
      AppLogger().w(
        'LocalController: failed to load local media index',
        error: e,
      );
    }
  }

  void _publishLocalItems(List<LocalMediaIndexItem> nextItems) {
    final currentItems = localLibraryItems;
    var unchanged = currentItems.length == nextItems.length;
    for (var index = 0; unchanged && index < currentItems.length; index++) {
      unchanged = currentItems[index].id == nextItems[index].id &&
          identical(currentItems[index], nextItems[index]);
    }
    if (unchanged) {
      return;
    }
    localLibraryItems = ObservableList.of(nextItems);
    if (items.isNotEmpty) {
      items = ObservableList.of(_mergeIndexedMetadata(items));
    }
  }

  List<LocalFileItem> _applySeriesTitleOverrides(
    Iterable<LocalFileItem> scanItems,
  ) {
    final titles = <String, String?>{};
    return scanItems.map((item) {
      if (!item.isVideo) return item;
      final directory = p.dirname(item.path);
      final title = titles.putIfAbsent(
        directory,
        () => _seriesTitleOverrideRepository.getForDirectory(directory),
      );
      return title == null ? item : item.copyWith(seriesTitleOverride: title);
    }).toList(growable: false);
  }

  List<LocalFileItem> _mergeIndexedMetadata(
    Iterable<LocalFileItem> scanItems,
  ) {
    final indexedByLocation = <MediaLocation, LocalMediaIndexItem>{
      for (final indexed in localLibraryItems) indexed.location: indexed,
    };
    return scanItems.map((item) {
      final indexed = indexedByLocation[item.location];
      if (indexed == null ||
          item.size != indexed.size ||
          item.modified.millisecondsSinceEpoch !=
              indexed.modified.millisecondsSinceEpoch) {
        return item;
      }
      // 目录刷新会重新解析文件名，已核实的作品和季集仍以同一文件的索引为准。
      final base = !indexed.canAutoScrapeTmdb || item.tmdbIdentity != null
          ? indexed.toFileItem()
          : item;
      return base.copyWith(
        seriesTitleOverride: item.seriesTitleOverride,
        cover: indexed.posterLocked
            ? indexed.cover ?? item.cover
            : item.cover ?? indexed.cover,
        subtitlePath: item.subtitlePath,
        originalNames: item.originalNames.isEmpty
            ? indexed.originalNames
            : item.originalNames,
        duration: item.duration ??
            (indexed.durationMillis == null
                ? null
                : Duration(milliseconds: indexed.durationMillis!)),
        videoWidth: item.videoWidth ?? indexed.videoWidth,
        videoHeight: item.videoHeight ?? indexed.videoHeight,
        releaseGroup: item.releaseGroup ?? indexed.releaseGroup,
        resolution: item.resolution ?? indexed.resolution,
        source: item.source ?? indexed.source,
        codec: item.codec ?? indexed.codec,
      );
    }).toList(growable: false);
  }

  Future<int> _refreshLocalLibraryDerivedMetadataSafe(int requestId) async {
    bool cancelled() => requestId != _derivedRequestId;
    final elapsed = Stopwatch()..start();
    try {
      final batchResult = await _metadataCoordinator.refreshDerivedMetadata(
        isCancelled: cancelled,
        onProgress: (progress) {
          if (cancelled()) return;
          if (progress.current > 1 &&
              progress.current != progress.total &&
              elapsed.elapsedMilliseconds < 100) {
            return;
          }
          elapsed.reset();
          runInAction(() => _derivedProgress.value = progress);
        },
      );
      if (cancelled() || batchResult.cancelled) return 0;
      final result = batchResult.result;
      if (result.refreshedCount > 0) {
        runInAction(_reloadLocalLibraryIndexSafe);
        AppLogger().i(
          'LocalController: refreshed ${result.refreshedCount} local media index metadata items',
        );
      }
      return result.refreshedCount;
    } catch (e, stackTrace) {
      AppLogger().w(
        'LocalController: failed to refresh local media index metadata',
        error: e,
        stackTrace: stackTrace,
      );
      return 0;
    } finally {
      if (!cancelled()) runInAction(() => _derivedProgress.value = null);
    }
  }
}

part of '../cloud_resources_controller.dart';

/// 复用原来的单来源操作边界。各来源只共享存储和整库快照，绝不切换正在操作的账号。
mixin _CloudMultipleSourcesMixin on _CloudSourcesMixin {
  void enableUnifiedSources() {
    if (_unified || _parent != null) return;
    _unified = true;
    if (_resourcesInitialized) _syncPeers(selectedSource?.id, startScan: true);
  }

  List<CloudResourcesController> get sourceControllers => [
        if (selectedSource != null) this as CloudResourcesController,
        ..._peers.values,
      ];

  CloudResourcesController? ownerForSource(String id) =>
      selectedSource?.id == id ? this as CloudResourcesController : _peers[id];

  void stopScan() {
    if (!scanning) return;
    _scanToken?.cancel();
    _notify();
  }

  bool get stopping => scanning && _scanToken?.isCancelled == true;
  bool get unavailable =>
      selectedSource?.remoteRoots.isEmpty == true || _scanUnavailable;

  @override
  void _syncPeers(String? primaryId, {required bool startScan}) {
    final next = {
      for (final source in sources)
        if (source.id != primaryId) source.id: source
    };
    _peers.removeWhere((id, peer) {
      if (peer.selectedSource == next[id] && next.containsKey(id)) return false;
      peer.dispose();
      return true;
    });
    for (final source in next.values) {
      final existing = _peers[source.id];
      if (existing != null) {
        if (startScan && !existing.scanning && !existing.loading) {
          unawaited(existing.refresh());
        }
        continue;
      }
      final peer = CloudResourcesController(
        repository: _repository,
        credentialStore: _credentialStore,
        providerRegistry: _providerRegistry,
        tmdbCoordinator: _tmdbCoordinator?.forAnotherSource(),
        workTmdbCoordinator: _workTmdbCoordinator?.forAnotherSource(),
        autoOrganizer: _autoOrganizer,
        minRecognizedVideoSizeBytesProvider:
            _minRecognizedVideoSizeBytesProvider,
        collectionGrouper: _collectionGrouper,
        mediaIndexRepository: _mediaIndexRepository,
        workTmdbRepository: _workTmdbRepository,
        mediaTagRepository: _mediaTagRepository,
        hiddenVideoRepository: _hiddenVideoRepository,
        mediaIndexer: _mediaIndexer,
        mediaTreeResolver: _mediaTreeResolver,
        directoryScopeTreeBuilder: _directoryScopeTreeBuilder,
        mediaLibraryAdapter: _mediaLibraryAdapter,
        episodeMatchService: _episodeMatchService,
        tmdbApiKeyProvider: _tmdbApiKeyProvider,
        tmdbClientContextRegistry: _tmdbClientContextRegistry,
      )
        .._parent = this as CloudResourcesController
        .._classificationStates = _classificationStates
        ..classificationMode = classificationMode
        ..sources = [source]
        ..addListener(_notify);
      peer.classificationInputsChanged
          .addListener(_classificationInputs.notifyListeners);
      _peers[source.id] = peer;
      unawaited(peer._selectSource(source.id,
          generation: ++peer._generation, startScan: startScan));
    }
    _applySharedFilters();
  }
}

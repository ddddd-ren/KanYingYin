import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:synchronized/synchronized.dart';
import 'package:kanyingyin/features/cloud/application/cloud_directory_scope_tree.dart';
import 'package:kanyingyin/features/cloud/application/cloud_genre_filter.dart';
import 'package:kanyingyin/features/library/application/media_library_classification.dart';
import 'package:kanyingyin/features/library/application/media_library_user_state.dart';
import 'package:kanyingyin/features/cloud/application/cloud_resource_tmdb_facade.dart';
import 'package:kanyingyin/features/episode_matching/application/cloud_episode_match_service.dart';
import 'package:kanyingyin/features/episode_matching/application/manual_episode_match_controller.dart';
import 'package:kanyingyin/features/episode_matching/domain/manual_episode_match.dart';
import 'package:kanyingyin/modules/cloud/cloud_file_entry.dart';
import 'package:kanyingyin/modules/cloud/cloud_hidden_video.dart';
import 'package:kanyingyin/modules/cloud/cloud_media_index_item.dart';
import 'package:kanyingyin/modules/cloud/cloud_media_tree.dart';
import 'package:kanyingyin/modules/cloud/cloud_resource_tmdb_record.dart';
import 'package:kanyingyin/modules/cloud/cloud_source.dart';
import 'package:kanyingyin/modules/cloud/cloud_work_tmdb_record.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/modules/local/tmdb_image_metadata.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resource_collection.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resource_media_library_adapter.dart';
import 'package:kanyingyin/repositories/cloud_hidden_video_repository.dart';
import 'package:kanyingyin/repositories/cloud_episode_match_rule_repository.dart';
import 'package:kanyingyin/repositories/cloud_media_index_repository.dart';
import 'package:kanyingyin/repositories/cloud_media_tag_repository.dart';
import 'package:kanyingyin/repositories/cloud_source_repository.dart';
import 'package:kanyingyin/repositories/cloud_work_tmdb_repository.dart';
import 'package:kanyingyin/services/cloud/cloud_credential_store.dart';
import 'package:kanyingyin/services/cloud/cloud_drive_client.dart';
import 'package:kanyingyin/services/cloud/cloud_episode_binding.dart';
import 'package:kanyingyin/services/cloud/cloud_episode_index_repair.dart';
import 'package:kanyingyin/services/cloud/cloud_media_indexer.dart';
import 'package:kanyingyin/services/cloud/cloud_media_library.dart';
import 'package:kanyingyin/services/cloud/cloud_media_tree_resolver.dart';
import 'package:kanyingyin/services/cloud/cloud_provider_registry.dart';
import 'package:kanyingyin/services/cloud/openlist/openlist_client.dart';
import 'package:kanyingyin/services/cloud/openlist_address.dart';
import 'package:kanyingyin/services/cloud/cloud_remote_ref.dart';
import 'package:kanyingyin/services/cloud/cloud_resource_auto_organizer.dart';
import 'package:kanyingyin/services/cloud/cloud_series_identity_resolver.dart';
import 'package:kanyingyin/services/cloud/cloud_source_badge.dart';
import 'package:kanyingyin/services/cloud/cloud_resource_tmdb_search.dart';
import 'package:kanyingyin/services/cloud/cloud_resource_tmdb_coordinator.dart';
import 'package:kanyingyin/services/cloud/cloud_resource_tmdb_service.dart';
import 'package:kanyingyin/services/cloud/cloud_source_path_scope.dart';
import 'package:kanyingyin/services/cloud/cloud_work_tmdb_coordinator.dart';
import 'package:kanyingyin/services/cloud/cloud_work_tmdb_service.dart';
import 'package:kanyingyin/services/cloud/cloud_work_selection.dart';
import 'package:kanyingyin/services/local_video_file_types.dart';
import 'package:kanyingyin/services/tmdb/tmdb_matcher.dart';
import 'package:kanyingyin/services/tmdb/tmdb_api_key_provider.dart';
import 'package:kanyingyin/services/tmdb/tmdb_client.dart';
import 'package:kanyingyin/services/tmdb/tmdb_client_capabilities.dart';
import 'package:kanyingyin/services/tmdb/tmdb_image_selection_logger.dart';
import 'package:kanyingyin/services/tmdb/tmdb_prepared_search.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_engine.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_options.dart';
import 'package:kanyingyin/utils/logger.dart';
import 'package:kanyingyin/utils/windows_startup_trace.dart';
import 'package:kanyingyin/services/media_recognition_settings.dart';

part 'cloud_resources_controller/directory_scope.dart';
part 'cloud_resources_controller/filter_tags.dart';
part 'cloud_resources_controller/hidden_videos.dart';
part 'cloud_resources_controller/sources.dart';
part 'cloud_resources_controller/multiple_sources.dart';
part 'cloud_resources_controller/scan.dart';
part 'cloud_resources_controller/tmdb_entry.dart';
part 'cloud_resources_controller/tmdb_work.dart';
part 'cloud_resources_controller/episode_match.dart';
part 'cloud_resources_controller/auto_organize.dart';

int _defaultCloudMinSizeBytes() => MediaRecognitionSettings.cloudDefaultBytes;

typedef CloudDirectoryScopeTreeBuilder = CloudDirectoryScopeTree Function({
  required Iterable<String> rootPaths,
  required Iterable<String> mediaPaths,
});

CloudDirectoryScopeTree _buildDirectoryScopeTree({
  required Iterable<String> rootPaths,
  required Iterable<String> mediaPaths,
}) =>
    CloudDirectoryScopeTree.build(
      rootPaths: rootPaths,
      mediaPaths: mediaPaths,
    );

enum CloudResourceAutoOrganizePhase { scanning, scraping }

class CloudResourceAutoOrganizeProgress {
  const CloudResourceAutoOrganizeProgress({
    required this.phase,
    required this.scannedDirectories,
    required this.discoveredTargets,
    required this.completedTargets,
    required this.totalTargets,
  });

  final CloudResourceAutoOrganizePhase phase;
  final int scannedDirectories;
  final int discoveredTargets;
  final int completedTargets;
  final int totalTargets;
}

class CloudResourceAutoOrganizeSummary {
  const CloudResourceAutoOrganizeSummary({
    required this.matched,
    required this.pending,
    required this.noResult,
    required this.failed,
    required this.skipped,
  });

  final int matched;
  final int pending;
  final int noResult;
  final int failed;
  final int skipped;
}

/// 比较两份隐藏视频记录是否一致（拆分自原类的静态方法）。
bool _sameHiddenVideos(
  List<CloudHiddenVideo> current,
  List<CloudHiddenVideo> next,
) {
  if (current.length != next.length) return false;
  final currentByIdentity = <String, CloudHiddenVideo>{
    for (final record in current) record.identityKey: record,
  };
  return next.every(
    (record) => currentByIdentity[record.identityKey] == record,
  );
}

/// 生成索引项的 TMDB 稳定键（拆分自原类的静态方法）。
String _resourceKeyForItem(CloudMediaIndexItem item) => cloudResourceTmdbKey(
      sourceId: item.sourceId,
      remoteId: item.remoteId,
      remotePath: item.remotePath,
    );

/// 归一化网盘路径（拆分自原类的静态方法）。
String _normalizeCloudPath(String value) {
  var path = value.trim().replaceAll('\\', '/');
  path = path.replaceAll(RegExp(r'/+'), '/');
  if (path.isEmpty) return '/';
  if (!path.startsWith('/')) path = '/$path';
  if (path.length > 1 && path.endsWith('/')) {
    path = path.substring(0, path.length - 1);
  }
  return path;
}

/// 网盘资源控制器基类：集中持有全部依赖、状态字段、基础 getter 与通用工具，
/// 各职责分组的方法由同目录 part 文件中的 mixin 提供，跨分组成员在下方抽象声明。
abstract class _CloudResourcesControllerBase extends ChangeNotifier {
  _CloudResourcesControllerBase({
    required CloudSourceRepository repository,
    required CloudCredentialStore credentialStore,
    CloudProviderRegistry? providerRegistry,
    CloudResourceTmdbCoordinator? tmdbCoordinator,
    CloudWorkTmdbCoordinator? workTmdbCoordinator,
    CloudResourceAutoOrganizer? autoOrganizer,
    int Function()? minRecognizedVideoSizeBytesProvider,
    CloudResourceCollectionGrouper? collectionGrouper,
    CloudMediaIndexRepository? mediaIndexRepository,
    CloudWorkTmdbRepository? workTmdbRepository,
    ICloudMediaTagRepository? mediaTagRepository,
    ICloudHiddenVideoRepository? hiddenVideoRepository,
    CloudMediaIndexer? mediaIndexer,
    CloudMediaTreeResolver? mediaTreeResolver,
    CloudDirectoryScopeTreeBuilder? directoryScopeTreeBuilder,
    CloudResourceMediaLibraryAdapter? mediaLibraryAdapter,
    CloudEpisodeMatchService? episodeMatchService,
    TmdbApiKeyProvider? tmdbApiKeyProvider,
    TmdbClientContextRegistry? tmdbClientContextRegistry,
  })  : _repository = repository,
        _credentialStore = credentialStore,
        _mediaIndexRepository =
            mediaIndexRepository ?? CloudMediaIndexRepository(),
        _workTmdbRepository = workTmdbRepository,
        _mediaTagRepository = mediaTagRepository ?? CloudMediaTagRepository(),
        _hiddenVideoRepository =
            hiddenVideoRepository ?? CloudHiddenVideoRepository(),
        _providerRegistry = providerRegistry ?? CloudProviderRegistry(),
        _tmdbCoordinator = tmdbCoordinator,
        _workTmdbCoordinator = workTmdbCoordinator,
        _minRecognizedVideoSizeBytesProvider =
            minRecognizedVideoSizeBytesProvider ?? _defaultCloudMinSizeBytes,
        _collectionGrouper =
            collectionGrouper ?? CloudResourceCollectionGrouper(),
        _mediaTreeResolver =
            mediaTreeResolver ?? const CloudMediaTreeResolver(),
        _directoryScopeTreeBuilder =
            directoryScopeTreeBuilder ?? _buildDirectoryScopeTree,
        _mediaLibraryAdapter =
            mediaLibraryAdapter ?? const CloudResourceMediaLibraryAdapter(),
        _autoOrganizer = autoOrganizer ??
            CloudResourceAutoOrganizer(
              minRecognizedVideoSizeBytesProvider:
                  minRecognizedVideoSizeBytesProvider ??
                      _defaultCloudMinSizeBytes,
            ) {
    _episodeMatchService = episodeMatchService ??
        CloudEpisodeMatchService(
          ruleRepository: CloudEpisodeMatchRuleRepository(),
          indexRepository: _mediaIndexRepository,
        );
    _tmdbApiKeyProvider =
        tmdbApiKeyProvider ?? TmdbApiKeyProvider(userKeyReader: () => '');
    _tmdbClientContextRegistry =
        tmdbClientContextRegistry ?? TmdbClientContextRegistry();
    _mediaIndexer = mediaIndexer ??
        CloudMediaIndexer(
          repository: _mediaIndexRepository,
          episodeMatchRuleRepository: episodeMatchService?.ruleRepository,
          workTmdbRepository:
              _workTmdbRepository ?? _workTmdbCoordinator?.repository,
          minRecognizedVideoSizeBytesProvider:
              _minRecognizedVideoSizeBytesProvider,
        );
    _resourceTmdbRecordsRevision = _tmdbCoordinator?.recordsRevision ?? 0;
    _workTmdbRecordsRevision = _workTmdbCoordinator?.recordsRevision ?? 0;
    _tmdbCoordinator?.addListener(_handleTmdbChange);
    _workTmdbCoordinator?.addListener(_handleTmdbChange);
  }

  final CloudSourceRepository _repository;
  bool _unified = false;
  CloudResourcesController? _parent;
  final _peers = <String, CloudResourcesController>{};
  void _syncPeers(String? primaryId, {required bool startScan});
  void _applySharedFilters() {
    for (final peer in _peers.values) {
      peer.query = query;
      if (setEquals(peer._selectedGenres, _selectedGenres)) continue;
      peer._selectedGenres
        ..clear()
        ..addAll(_selectedGenres);
      peer._invalidateCollection();
    }
  }

  final CloudCredentialStore _credentialStore;
  final CloudMediaIndexRepository _mediaIndexRepository;
  final CloudWorkTmdbRepository? _workTmdbRepository;
  final ICloudMediaTagRepository _mediaTagRepository;
  final ICloudHiddenVideoRepository _hiddenVideoRepository;
  late final CloudMediaIndexer _mediaIndexer;
  final CloudProviderRegistry _providerRegistry;
  final CloudResourceTmdbCoordinator? _tmdbCoordinator;
  final CloudWorkTmdbCoordinator? _workTmdbCoordinator;
  final CloudResourceAutoOrganizer _autoOrganizer;
  final int Function() _minRecognizedVideoSizeBytesProvider;
  final CloudResourceCollectionGrouper _collectionGrouper;
  final CloudMediaTreeResolver _mediaTreeResolver;
  final CloudDirectoryScopeTreeBuilder _directoryScopeTreeBuilder;
  final CloudResourceMediaLibraryAdapter _mediaLibraryAdapter;
  final CloudResourceTmdbFacade _tmdbFacade = const CloudResourceTmdbFacade();
  late final CloudEpisodeMatchService _episodeMatchService;
  late final TmdbApiKeyProvider _tmdbApiKeyProvider;
  late final TmdbClientContextRegistry _tmdbClientContextRegistry;
  final CloudGenreFilter _genreFilter = const CloudGenreFilter();
  final Map<String, CloudMediaIndexItem> _indexedItems =
      <String, CloudMediaIndexItem>{};
  final Map<String, List<String>> _customTagsByResourceKey =
      <String, List<String>>{};
  final Set<String> _selectedGenres = <String>{};
  Map<String, MediaLibraryUserState> _classificationStates = const {};
  MediaClassificationMode classificationMode =
      MediaClassificationMode.conservative;
  List<MediaLibrarySeries>? _classificationSeriesCache;
  Map<String, MediaLibrarySeries>? _classificationSeriesByKey;
  Map<String, List<String>>? _classificationGenresCache;

  Map<String, MediaLibraryUserState> get classificationStates =>
      _classificationStates;

  void updateClassifications(
    Map<String, MediaLibraryUserState> states,
    MediaClassificationMode mode,
  ) {
    for (final peer in _peers.values) {
      peer._classificationStates = states;
      peer.classificationMode = mode;
      peer._invalidateCollection();
    }
    _classificationStates = Map.unmodifiable(states);
    classificationMode = mode;
    _invalidateCollection();
    _reconcileSelectedGenres();
    _notify();
  }

  List<CloudHiddenVideo> _hiddenVideos = <CloudHiddenVideo>[];
  int _hiddenVideosRevision = 0;
  List<CloudWorkIdentity> _works = <CloudWorkIdentity>[];
  CloudMediaTree? _mediaTree;
  final _treesBySource = <String, _SourceTrees>{};
  final _peerPaintLock = Lock();

  CloudMediaTree _treeFor(
      CloudSource source, CloudMediaIndexSnapshot snapshot, int threshold) {
    final cache = (_parent ?? this)._treesBySource;
    final roots = source.remoteRoots.map((root) => root.path).toList();
    final directories = snapshot.directoryEntries;
    var trees = cache[source.id];
    if (trees == null || !trees.matches(roots, directories)) {
      trees = cache[source.id] = _SourceTrees(roots, directories);
    }
    // 只保留不限大小和当前阈值两种视图，切换设置不会累积旧树。
    if (threshold != 0) {
      trees.byThreshold
          .removeWhere((size, _) => size != 0 && size != threshold);
    }
    final tree = trees.byThreshold.putIfAbsent(
        threshold,
        () => _mediaTreeResolver.resolve(
              sourceId: source.id,
              configuredRoots: roots,
              directoryEntries: directories,
              minSizeBytes: threshold,
            ));
    return CloudWorkSelection.applyToTree(tree, snapshot.items, threshold);
  }

  final Map<String, List<MediaLibrarySeries>> _mediaLibrarySeriesBySource =
      <String, List<MediaLibrarySeries>>{};
  final Map<String, List<MediaLibrarySeries>>
      _cachedMediaLibrarySeriesBySource = {};
  List<CloudSource> _mediaLibrarySources = const <CloudSource>[];
  final ChangeNotifier _mediaLibraryNotifier = ChangeNotifier();
  final ChangeNotifier _classificationInputs = ChangeNotifier();

  /// 只有扫描更新了索引或刮削资料发生变化时才通知分类器。
  Listenable get classificationInputsChanged => _classificationInputs;

  List<CloudSource> sources = <CloudSource>[];
  List<CloudFileEntry> entries = <CloudFileEntry>[];
  CloudSource? selectedSource;
  bool loading = false;
  bool scanning = false;
  bool _scanUnavailable = false;
  int scannedDirectories = 0;
  String? currentScanPath;
  bool autoOrganizing = false;
  String query = '';
  String? errorMessage;
  Set<CloudDriveErrorType> scanFailureTypes = const {};
  CloudMediaScanResult? lastScanResult;
  String? _retryProvider;
  int get minRecognizedVideoSizeBytes => _minRecognizedVideoSizeBytesProvider();
  CloudDriveErrorType? get scanRecoveryType {
    for (final type in const [
      CloudDriveErrorType.authentication,
      CloudDriveErrorType.invalidPassword,
      CloudDriveErrorType.verificationRequired,
      CloudDriveErrorType.permission,
      CloudDriveErrorType.protocolUpdated,
      CloudDriveErrorType.notFound,
      CloudDriveErrorType.invalidAddress,
    ]) {
      if (scanFailureTypes.contains(type)) return type;
    }
    return scanFailureTypes.firstOrNull;
  }

  String? get scanRecoveryLabel {
    if (selectedSource?.remoteRoots.isEmpty == true) return '编辑来源';
    return switch (scanRecoveryType) {
      CloudDriveErrorType.authentication ||
      CloudDriveErrorType.invalidPassword ||
      CloudDriveErrorType.verificationRequired ||
      CloudDriveErrorType.permission ||
      CloudDriveErrorType.protocolUpdated =>
        '重新授权',
      CloudDriveErrorType.notFound ||
      CloudDriveErrorType.invalidAddress =>
        '编辑来源',
      _ => null,
    };
  }

  String? get scanSummary {
    final result = lastScanResult;
    if (result == null || result.cancelled) return null;
    return '${result.videoCount} 个视频，${result.filteredBySizeCount} 个因大小过滤，${result.failures} 个目录读取失败${result.videoCount == 0 && result.filteredBySizeCount == 0 && result.failures == 0 ? '，未发现视频文件' : ''}';
  }

  String? currentDirectoryScope;

  int _generation = 0;
  bool _disposed = false;
  CloudScanCancellationToken? _scanToken;
  Future<void>? _scanFuture;
  CloudDirectoryScopeTree? _directoryScopeTreeCache;
  CloudResourceCollection? _baseCollection;
  CloudResourceCollection? _collectionCache;
  String? _collectionQuery;
  int? _collectionMinSizeBytes;
  int _resourceTmdbRecordsRevision = 0;
  int _workTmdbRecordsRevision = 0;
  bool _resourcesInitialized = false;
  bool _sourceLoadFailed = false;
  Future<void>? _resourcesLoadFuture;
  bool _mediaLibrarySnapshotInitialized = false;
  bool mediaLibrarySnapshotComplete = false;
  int mediaLibrarySnapshotVersion = 0;
  Future<void>? _mediaLibraryReloadFuture;
  int _mediaLibraryReloadGeneration = 0;
  final _dirtySources = <String>{};
  bool _fullReload = false;
  int? _snapshotThreshold;

  Future<void> get scanCompletion => _scanFuture ?? Future<void>.value();

  Map<String, CloudResourceTmdbRecord> get tmdbRecords =>
      _tmdbCoordinator?.records ?? const <String, CloudResourceTmdbRecord>{};

  Map<String, CloudWorkTmdbRecord> get workTmdbRecords =>
      _workTmdbCoordinator?.recordsByWorkKey ??
      const <String, CloudWorkTmdbRecord>{};

  CloudMediaLibrary get mediaLibrarySnapshot => CloudMediaLibrary(
        series: <MediaLibrarySeries>[
          for (final source
              in _mediaLibrarySources.where((source) => source.enabled))
            ...?_mediaLibrarySeriesBySource[source.id],
        ],
        filters: <MediaLibrarySourceFilter>[
          const MediaLibrarySourceFilter('all', '全部', null),
          for (final source
              in _mediaLibrarySources.where((source) => source.enabled))
            MediaLibrarySourceFilter(
              source.id,
              source.name,
              MediaSourceKind.cloud,
            ),
        ],
      );

  CloudMediaLibrary get cachedMediaLibrarySnapshot => CloudMediaLibrary(
        series: [
          for (final source in _mediaLibrarySources)
            ...?_cachedMediaLibrarySeriesBySource[source.id]
        ],
        filters: [
          const MediaLibrarySourceFilter('all', '全部来源', null),
          for (final source in _mediaLibrarySources)
            MediaLibrarySourceFilter(
                source.id, source.name, MediaSourceKind.cloud),
        ],
      );

  Listenable get mediaLibrarySnapshotListenable => _mediaLibraryNotifier;

  List<CloudWorkIdentity> get works =>
      List<CloudWorkIdentity>.unmodifiable(_works);

  List<CloudHiddenVideo> get hiddenVideos =>
      List<CloudHiddenVideo>.unmodifiable(_hiddenVideos);

  Set<String> get selectedGenres => Set<String>.unmodifiable(_selectedGenres);

  Set<String> get tmdbScrapingKeys => {
        ...?_workTmdbCoordinator?.scrapingWorkKeys,
        ...?_tmdbCoordinator?.scrapingKeys,
      };

  int get tmdbCompletedCount =>
      _workTmdbCoordinator?.completedCount ??
      _tmdbCoordinator?.completedCount ??
      0;
  int get tmdbTotalCount =>
      _workTmdbCoordinator?.totalCount ?? _tmdbCoordinator?.totalCount ?? 0;
  TmdbScrapeOptions get tmdbScrapeOptions =>
      _workTmdbCoordinator?.options ??
      _tmdbCoordinator?.options ??
      const TmdbScrapeOptions.defaults();

  bool get isCurrentDirectoryConfiguredRoot => false;

  // ==== 以下成员由各职责 mixin（part 文件）提供实现 ====
  // 跨分组调用统一经由基类声明，保证 mixin 之间的可见性。

  CloudDirectoryScopeTree get _directoryScopeTree;
  bool _isHiddenEntry(CloudFileEntry entry);
  bool _isHidden({
    required String sourceId,
    required String remoteId,
    required String remotePath,
  });
  CloudMediaIndexItem? _indexedItemFor(CloudFileEntry entry);
  Future<void> _bindMappedWork(CloudSource source,
      CloudResourceMediaGroup group, Set<String> mapped, TmdbMetadata metadata);
  void _reconcileDirectoryScope();
  void _reconcileSelectedGenres();
  Future<void> reloadMediaLibrarySnapshot(
      {bool force = false, String? sourceId});
  Future<void> refresh();
  Future<CloudMediaScanResult?> refreshWithResult({String? provider});
  Future<CloudMediaIndexSnapshot?> _loadSnapshot(
      CloudSource source, int generation,
      {bool publish = true});
  Future<CloudMediaScanResult?> _startScan(CloudSource source, int generation);
  CloudResourceTmdbTarget tmdbTargetFor(CloudFileEntry entry);
  void _scheduleTmdb(
    CloudSource source,
    List<CloudFileEntry> loadedEntries, {
    String? provider,
  });
  void _handleTmdbChange();

  bool _isCurrent(int generation) => !_disposed && generation == _generation;

  void _invalidateCollection() {
    _baseCollection = null;
    _collectionCache = null;
    _collectionQuery = null;
    _collectionMinSizeBytes = null;
    _classificationSeriesCache = null;
    _classificationSeriesByKey = null;
    _classificationGenresCache = null;
  }

  void _invalidateDirectoryScopeTree() {
    _directoryScopeTreeCache = null;
    _invalidateCollection();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void _verifyImageTarget(CloudMediaIndexItem item) {
    final current = _indexedItems[_resourceKeyForItem(item)];
    if (current == null || selectedSource?.id != item.sourceId) {
      throw StateError('文件已变化，请重新打开详情');
    }
    CloudWorkSelection([item]).verify([current]);
    if (item.workKey == null || _workTmdbCoordinator == null) return;
    final metadata = workTmdbRecords[item.workKey]?.metadata;
    if (metadata == null || !CloudEpisodeBinding.sameWork(item, metadata)) {
      throw StateError('文件与所属作品不一致，请先通过“选择刮削范围或拆分作品”单独匹配');
    }
  }

  // 自动恢复只补缺失资料。用户主动编辑后从已落盘的索引刷新详情和片库。
  Future<void> _reloadAfterTmdbEdit(String sourceId, int generation) async {
    final source = selectedSource;
    if (source == null || source.id != sourceId || !_isCurrent(generation)) {
      return;
    }
    await _loadSnapshot(source, generation);
    if (!_isCurrent(generation) || selectedSource?.id != sourceId) return;
    _classificationInputs.notifyListeners();
    _notify();
  }

  Future<TmdbImageSet> loadTmdbImagesForItem(
    CloudMediaIndexItem item, {
    required TmdbImageKind kind,
  }) async {
    _verifyImageTarget(item);
    final apiKey = _tmdbApiKeyProvider.read().trim();
    if (apiKey.isEmpty) throw StateError('尚未配置 TMDB API Key');
    final client = _tmdbClientContextRegistry.contextFor(apiKey).client;
    if (client is! ITmdbImageCapabilities) {
      throw StateError('当前 TMDB 客户端不支持图片选择');
    }
    final id = item.tmdbId;
    if (id == null || id <= 0) throw StateError('该资源尚未完成 TMDB 刮削');
    final season = kind == TmdbImageKind.backdrop ? null : item.seasonNumber;
    final episode = kind == TmdbImageKind.still ? item.episodeNumber : null;
    return (client as ITmdbImageCapabilities).images(
      id,
      item.mediaType == CloudMediaType.movie
          ? TmdbMediaType.movie
          : TmdbMediaType.tv,
      seasonNumber: season,
      episodeNumber: episode,
      language: tmdbScrapeOptions.language,
    );
  }

  Future<void> saveTmdbImageForItem(
    CloudMediaIndexItem item, {
    required TmdbImageKind kind,
    required String filePath,
  }) async {
    _verifyImageTarget(item);
    final generation = _generation;
    final startedAt = DateTime.now();
    final normalized = normalizeTmdbImagePath(filePath);
    if (normalized == null) throw ArgumentError.value(filePath, 'filePath');
    final season = item.seasonNumber;
    final episode = item.episodeNumber;
    final workKey = item.workKey;
    final workCoordinator = _workTmdbCoordinator;
    if (workCoordinator != null && workKey != null) {
      final work = _works.firstWhere(
        (value) => value.workKey == workKey,
        orElse: () => throw StateError('找不到网盘作品'),
      );
      await workCoordinator.saveImageOverride(
        work,
        kind: kind,
        filePath: normalized,
        seasonNumber: season,
        episodeNumber: episode,
      );
      await _reloadAfterTmdbEdit(item.sourceId, generation);
      _logTmdbImageDisplay(
        item,
        kind: kind,
        selectedPath: normalized,
        startedAt: startedAt,
      );
      return;
    }
    final coordinator = _tmdbCoordinator;
    if (coordinator == null) throw StateError('TMDB 刮削服务不可用');
    final entry = entries.firstWhere(
      (value) =>
          value.id == item.remoteId &&
          _normalizeCloudPath(value.remotePath) ==
              _normalizeCloudPath(item.remotePath),
      orElse: () => throw StateError('找不到网盘资源'),
    );
    await coordinator.saveImageOverride(
      tmdbTargetFor(entry),
      kind: kind,
      filePath: normalized,
      seasonNumber: season,
      episodeNumber: episode,
    );
    await _reloadAfterTmdbEdit(item.sourceId, generation);
    _logTmdbImageDisplay(
      item,
      kind: kind,
      selectedPath: normalized,
      startedAt: startedAt,
    );
  }

  Future<void> clearTmdbImageForItem(
    CloudMediaIndexItem item, {
    required TmdbImageKind kind,
  }) async {
    _verifyImageTarget(item);
    final generation = _generation;
    final startedAt = DateTime.now();
    final workKey = item.workKey;
    final workCoordinator = _workTmdbCoordinator;
    if (workCoordinator != null && workKey != null) {
      final work = _works.firstWhere(
        (value) => value.workKey == workKey,
        orElse: () => throw StateError('找不到网盘作品'),
      );
      await workCoordinator.clearImageOverride(
        work,
        kind: kind,
        seasonNumber: item.seasonNumber,
        episodeNumber: item.episodeNumber,
      );
      await _reloadAfterTmdbEdit(item.sourceId, generation);
      _logTmdbImageDisplay(item, kind: kind, startedAt: startedAt);
      return;
    }
    final coordinator = _tmdbCoordinator;
    if (coordinator == null) throw StateError('TMDB 刮削服务不可用');
    final entry = entries.firstWhere(
      (value) =>
          value.id == item.remoteId &&
          _normalizeCloudPath(value.remotePath) ==
              _normalizeCloudPath(item.remotePath),
      orElse: () => throw StateError('找不到网盘资源'),
    );
    await coordinator.clearImageOverride(
      tmdbTargetFor(entry),
      kind: kind,
      seasonNumber: item.seasonNumber,
      episodeNumber: item.episodeNumber,
    );
    await _reloadAfterTmdbEdit(item.sourceId, generation);
    _logTmdbImageDisplay(item, kind: kind, startedAt: startedAt);
  }

  void _logTmdbImageDisplay(
    CloudMediaIndexItem item, {
    required TmdbImageKind kind,
    String? selectedPath,
    required DateTime startedAt,
  }) {
    final refreshed = _indexedItems[_resourceKeyForItem(item)];
    final displayPath = switch (kind) {
      TmdbImageKind.poster => refreshed?.tmdbPosterUrl,
      TmdbImageKind.backdrop => refreshed?.tmdbBackdropUrl,
      TmdbImageKind.still => null,
    };
    final synced = selectedPath == null || kind == TmdbImageKind.still
        ? null
        : normalizeTmdbImagePath(displayPath) ==
            normalizeTmdbImagePath(selectedPath);
    TmdbImageSelectionLogger.write(
      scope: 'cloud',
      phase: 'display',
      target: item.episodeNumber != null
          ? 'episode'
          : item.seasonNumber != null
              ? 'season'
              : 'series',
      kind: kind,
      identity: '${item.sourceId}:${item.remoteId}',
      tmdbId: refreshed?.tmdbId ?? item.tmdbId,
      seasonNumber: item.seasonNumber,
      episodeNumber: item.episodeNumber,
      selectedPath: selectedPath,
      displayPath: displayPath,
      indexSynced: synced,
      elapsedMs: DateTime.now().difference(startedAt).inMilliseconds,
      result: refreshed == null || synced == false ? 'mismatch' : 'success',
    );
  }

  @override
  void dispose() {
    _disposed = true;
    for (final peer in _peers.values) {
      peer.dispose();
    }
    _peers.clear();
    if (_parent != null) {
      _tmdbCoordinator?.cancelPending();
      _workTmdbCoordinator?.cancelPending();
    }
    _generation++;
    _scanToken?.cancel();
    _tmdbCoordinator?.removeListener(_handleTmdbChange);
    _workTmdbCoordinator?.removeListener(_handleTmdbChange);
    _classificationInputs.dispose();
    _mediaLibraryNotifier.dispose();
    super.dispose();
  }
}

/// 对外网盘资源控制器：组合基类状态与各职责 mixin。
/// 构造参数与公开 API 与拆分前完全一致。
class CloudResourcesController extends _CloudResourcesControllerBase
    with
        _CloudDirectoryScopeMixin,
        _CloudFilterTagsMixin,
        _CloudHiddenVideosMixin,
        _CloudSourcesMixin,
        _CloudMultipleSourcesMixin,
        _CloudScanMixin,
        _CloudTmdbEntryMixin,
        _CloudTmdbWorkMixin,
        _CloudEpisodeMatchMixin,
        _CloudAutoOrganizeMixin {
  CloudResourcesController({
    required super.repository,
    required super.credentialStore,
    super.providerRegistry,
    super.tmdbCoordinator,
    super.workTmdbCoordinator,
    super.autoOrganizer,
    super.minRecognizedVideoSizeBytesProvider,
    super.collectionGrouper,
    super.mediaIndexRepository,
    super.workTmdbRepository,
    super.mediaTagRepository,
    super.hiddenVideoRepository,
    super.mediaIndexer,
    super.mediaTreeResolver,
    super.directoryScopeTreeBuilder,
    super.mediaLibraryAdapter,
    super.episodeMatchService,
    super.tmdbApiKeyProvider,
    super.tmdbClientContextRegistry,
  });
}

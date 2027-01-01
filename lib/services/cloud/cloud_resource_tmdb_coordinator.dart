import 'dart:async';
import 'dart:convert';
import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:kanyingyin/services/cloud/cloud_background_work.dart';
import 'package:kanyingyin/modules/cloud/cloud_file_entry.dart';
import 'package:kanyingyin/modules/cloud/cloud_media_index_item.dart';
import 'package:kanyingyin/modules/cloud/cloud_resource_tmdb_record.dart';
import 'package:kanyingyin/modules/cloud/cloud_source.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/modules/local/tmdb_image_metadata.dart';
import 'package:kanyingyin/modules/local/tmdb_image_override.dart';
import 'package:kanyingyin/repositories/cloud_resource_tmdb_repository.dart';
import 'package:kanyingyin/services/cloud/cloud_episode_binding.dart';
import 'package:kanyingyin/services/cloud/cloud_remote_ref.dart';
import 'package:kanyingyin/services/cloud/cloud_resource_tmdb_search.dart';
import 'package:kanyingyin/services/cloud/cloud_resource_tmdb_service.dart';
import 'package:kanyingyin/services/cloud/cloud_series_identity_resolver.dart';
import 'package:kanyingyin/services/cloud/cloud_series_match_service.dart';
import 'package:kanyingyin/services/local_video_file_types.dart';
import 'package:kanyingyin/services/tmdb/tmdb_matcher.dart';
import 'package:kanyingyin/services/tmdb/tmdb_image_selection_logger.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_options.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_subject.dart';

typedef CloudResourceTmdbServiceFactory = FutureOr<CloudResourceTmdbService>
    Function(String apiKey);

class CloudResourceDirectoryContext {
  const CloudResourceDirectoryContext({
    required this.source,
    required this.directory,
    required this.entries,
    required this.isConfiguredRoot,
    this.indexedItemsByKey = const <String, CloudMediaIndexItem>{},
  });

  final CloudSource source;
  final CloudRemoteRef directory;
  final List<CloudFileEntry> entries;
  final bool isConfiguredRoot;
  final Map<String, CloudMediaIndexItem> indexedItemsByKey;
}

class CloudResourceTmdbCoordinator extends ChangeNotifier {
  CloudResourceTmdbCoordinator({
    required CloudResourceTmdbRepository repository,
    required CloudResourceTmdbServiceFactory serviceFactory,
    required String Function() apiKeyProvider,
    CloudSeriesMatchService? seriesMatchService,
    TmdbScrapeOptions Function()? optionsProvider,
    DateTime Function()? now,
  })  : _repository = repository,
        _serviceFactory = serviceFactory,
        _apiKeyProvider = apiKeyProvider,
        _seriesMatchService = seriesMatchService,
        _optionsProvider =
            optionsProvider ?? (() => const TmdbScrapeOptions.defaults()),
        _now = now ?? DateTime.now;

  static const Duration unmatchedRetryInterval = Duration(days: 7);
  static const int maximumConcurrentScrapes = 2;

  final CloudResourceTmdbRepository _repository;
  final CloudResourceTmdbServiceFactory _serviceFactory;
  final String Function() _apiKeyProvider;
  final CloudSeriesMatchService? _seriesMatchService;
  final TmdbScrapeOptions Function() _optionsProvider;
  final DateTime Function() _now;
  final Map<String, CloudResourceTmdbRecord> _records =
      <String, CloudResourceTmdbRecord>{};
  final Set<String> _scrapingKeys = <String>{};
  final Map<String, CloudResourceTmdbTarget> _pendingIndexSyncTargets =
      <String, CloudResourceTmdbTarget>{};

  int _generation = 0;
  int _completedCount = 0;
  int _totalCount = 0;
  int _recordsRevision = 0;
  String? _serviceApiKey;
  Future<CloudResourceTmdbService>? _service;

  Map<String, CloudResourceTmdbRecord> get records =>
      UnmodifiableMapView<String, CloudResourceTmdbRecord>(_records);

  /// 每个网盘有独立的任务代次、刮削队列和记录缓存。
  CloudResourceTmdbCoordinator forAnotherSource() =>
      CloudResourceTmdbCoordinator(
        repository: _repository,
        seriesMatchService: _seriesMatchService,
        serviceFactory: _serviceFactory,
        apiKeyProvider: _apiKeyProvider,
        optionsProvider: _optionsProvider,
        now: _now,
      );

  void cancelPending() {
    _generation++;
  }

  int get recordsRevision => _recordsRevision;
  bool _restoringCache = false;
  bool get restoringCache => _restoringCache;

  Set<String> get scrapingKeys => UnmodifiableSetView<String>(_scrapingKeys);

  int get completedCount => _completedCount;
  int get totalCount => _totalCount;
  bool get isScraping => _scrapingKeys.isNotEmpty;
  bool get hasApiKey => _apiKeyProvider().trim().isNotEmpty;
  TmdbScrapeOptions get options => _optionsProvider();

  Future<Map<String, CloudResourceTmdbRecord>> readStoredFiles() async => {
        for (final record in await _repository.getAll())
          if (record.resourceKind == CloudResourceKind.standaloneVideo)
            record.stableKey: record,
      };

  Future<List<CloudResourceTmdbRecord>> storedForSource(String sourceId) =>
      _repository.getBySource(sourceId);

  /// 作品队列已负责自动刮削。零散视频只恢复文件记录，不重复请求 TMDB。
  Future<void> restoreFiles(Set<String> keys) async {
    final generation = ++_generation;
    if (keys.isEmpty) return;
    final before = {for (final key in keys) key: _records[key]};
    final stored = await readStoredFiles();
    if (generation != _generation) return;
    var changed = false;
    for (final key in keys) {
      // 读取期间新保存的手动匹配优先。
      if (!identical(before[key], _records[key])) continue;
      final record = stored[key];
      if (record == before[key]) continue;
      changed = true;
      if (record == null) {
        _records.remove(key);
      } else {
        _records[key] = record;
      }
    }
    if (!changed) return;
    _markRecordsChanged();
    _restoringCache = true;
    try {
      notifyListeners();
    } finally {
      _restoringCache = false;
    }
  }

  Future<void> loadAndSchedule(CloudResourceDirectoryContext context) async {
    final generation = ++_generation;
    final stored = await _repository.getBySource(context.source.id);
    if (generation != _generation) return;
    _records
      ..clear()
      ..addEntries(stored.map((record) => MapEntry(record.stableKey, record)));
    _restorePendingIndexSyncTargets(context);
    _markRecordsChanged();
    _scrapingKeys.clear();
    _completedCount = 0;
    _totalCount = 0;
    notifyListeners();

    await _retryPendingIndexSyncWithSeries(context);
    await _applySeriesRules(context);

    final apiKey = _apiKeyProvider().trim();
    if (apiKey.isEmpty) return;
    final service = await _serviceFor(apiKey);
    if (_seriesMatchService == null) {
      await _retryPendingIndexSync(context, service);
    }
    if (generation != _generation) return;
    final propagationCandidates = _propagationCandidates(context);
    final targets = _targetsToSchedule(context, _now())
        .map((target) => (target, _records[target.stableKey]))
        .toList(growable: false);
    _totalCount = targets.length;
    if (targets.isEmpty) {
      notifyListeners();
      return;
    }
    notifyListeners();

    var nextIndex = 0;
    Future<void> worker() async {
      while (generation == _generation && nextIndex < targets.length) {
        final (target, previous) = targets[nextIndex++];
        await CloudBackgroundWork.shared.automatic(() async {
          if (generation != _generation) return;
          if (_scrapingKeys.contains(target.stableKey) ||
              !identical(_records[target.stableKey], previous)) {
            _completedCount++;
            notifyListeners();
            return;
          }
          await _autoScrape(
            target,
            apiKey,
            generation,
            propagationCandidates: propagationCandidates,
          );
        });
      }
    }

    final workerCount = targets.length < maximumConcurrentScrapes
        ? targets.length
        : maximumConcurrentScrapes;
    await Future.wait(
      List<Future<void>>.generate(workerCount, (_) => worker()),
    );
  }

  Future<CloudResourceTmdbOutcome> scrape(
    CloudResourceTmdbTarget target, {
    TmdbScrapeOptions? options,
  }) =>
      scrapeWithPropagation(target, options: options);

  Future<CloudResourceTmdbOutcome> scrapeWithPropagation(
    CloudResourceTmdbTarget target, {
    TmdbScrapeOptions? options,
    List<CloudResourceTmdbTarget> propagationCandidates =
        const <CloudResourceTmdbTarget>[],
  }) async {
    if (_records[target.stableKey]?.protectedFromAutoMatch == true) {
      return const CloudResourceTmdbOutcome(candidates: [], skipped: true);
    }
    final ruleApplication = await applySeriesRule(target);
    if (ruleApplication != null) {
      return CloudResourceTmdbOutcome(
        candidates: <TmdbMetadata>[ruleApplication.metadata],
        selected: ruleApplication.record,
        indexSynced: ruleApplication.indexSynced,
      );
    }
    final apiKey = _requiredApiKey();
    return _tracked(target, () async {
      final service = await _serviceFor(apiKey);
      final resolvedOptions = options ?? _optionsProvider();
      final outcome = await service.match(
        target,
        options: resolvedOptions,
      );
      if (outcome.selected case final selected?) {
        await _rememberAutomaticSelection(
          target,
          selected,
          service: service,
          indexSynced: outcome.indexSynced,
          propagationCandidates: propagationCandidates,
          language: resolvedOptions.language,
        );
      } else {
        await _refreshRecord(target);
      }
      return outcome;
    });
  }

  Future<CloudSeriesRuleApplication?> applySeriesRule(
    CloudResourceTmdbTarget target,
  ) async {
    final seriesMatchService = _seriesMatchService;
    if (seriesMatchService == null ||
        _records[target.stableKey]?.protectedFromAutoMatch == true) {
      return null;
    }
    final application = await seriesMatchService.applyRule(
      target: target,
      existingRecord: _records[target.stableKey],
    );
    if (application == null) return null;
    _records[application.record.stableKey] = application.record;
    _markRecordsChanged();
    if (application.indexSynced) {
      _pendingIndexSyncTargets.remove(target.stableKey);
    } else {
      _pendingIndexSyncTargets[target.stableKey] = target;
    }
    notifyListeners();
    return application;
  }

  Future<CloudResourceTmdbOutcome> rematch(
    CloudResourceTmdbTarget target, {
    TmdbScrapeOptions? options,
  }) async {
    final apiKey = _requiredApiKey();
    return _tracked(target, () async {
      final service = await _serviceFor(apiKey);
      return service.searchCandidates(
        target,
        options: options ?? _optionsProvider(),
      );
    });
  }

  Future<CloudResourceTmdbSearchOutcome> searchPrepared(
    CloudResourceTmdbTarget target,
    CloudResourceTmdbSearchRequest request,
  ) async {
    final apiKey = _requiredApiKey();
    return _tracked(target, () async {
      final service = await _serviceFor(apiKey);
      return service.searchPrepared(target, request);
    });
  }

  Future<CloudResourceTmdbSelectionOutcome> selectPrepared(
    CloudResourceTmdbTarget target,
    TmdbRankedCandidate candidate, {
    required TmdbScrapeOptions options,
    List<CloudResourceTmdbTarget> propagationCandidates =
        const <CloudResourceTmdbTarget>[],
  }) async {
    final apiKey = _requiredApiKey();
    return _tracked(target, () async {
      final service = await _serviceFor(apiKey);
      final outcome = await service.selectWithOutcome(
        target,
        candidate.metadata,
        options: options,
      );
      return _rememberSelection(
        target,
        outcome,
        propagationCandidates: propagationCandidates,
        language: options.language,
      );
    });
  }

  Future<CloudResourceTmdbRecord> select(
    CloudResourceTmdbTarget target,
    TmdbMetadata candidate, {
    TmdbScrapeOptions? options,
    List<CloudResourceTmdbTarget> propagationCandidates =
        const <CloudResourceTmdbTarget>[],
  }) async {
    final apiKey = _requiredApiKey();
    return _tracked(target, () async {
      final service = await _serviceFor(apiKey);
      final resolvedOptions = options ?? _optionsProvider();
      final outcome = await service.selectWithOutcome(
        target,
        candidate,
        options: resolvedOptions,
      );
      final remembered = await _rememberSelection(
        target,
        outcome,
        propagationCandidates: propagationCandidates,
        language: resolvedOptions.language,
      );
      return remembered.record;
    });
  }

  Future<CloudResourceTmdbSelectionOutcome> _rememberSelection(
    CloudResourceTmdbTarget target,
    CloudResourceTmdbSelectionOutcome outcome, {
    required List<CloudResourceTmdbTarget> propagationCandidates,
    required String language,
  }) async {
    _records[outcome.record.stableKey] = outcome.record;
    _markRecordsChanged();
    if (outcome.indexSynced) {
      _pendingIndexSyncTargets.remove(target.stableKey);
    } else {
      _pendingIndexSyncTargets[target.stableKey] = target;
    }
    final seriesMatchService = _seriesMatchService;
    if (seriesMatchService == null) return outcome;

    final propagation = await seriesMatchService.learnAndPropagate(
      anchor: target,
      anchorRecord: outcome.record,
      candidates: propagationCandidates,
      existingRecords: _records,
      language: language,
    );
    for (final record in propagation.records) {
      _records[record.stableKey] = record;
      _pendingIndexSyncTargets.remove(record.stableKey);
    }
    for (final pendingTarget in propagation.pendingIndexSyncTargets) {
      _pendingIndexSyncTargets[pendingTarget.stableKey] = pendingTarget;
    }
    if (propagation.records.isNotEmpty) {
      _markRecordsChanged();
    }
    notifyListeners();
    return CloudResourceTmdbSelectionOutcome(
      record: outcome.record,
      posterCached: outcome.posterCached,
      indexSynced: outcome.indexSynced,
      seriesPropagation: CloudSeriesPropagationSummary(
        eligible: propagation.eligible,
        ruleSaved: propagation.ruleSaved,
        propagatedCount: propagation.records.length,
        indexSyncFailures: propagation.indexSyncFailures,
      ),
    );
  }

  Future<void> _retryPendingIndexSync(
    CloudResourceDirectoryContext context,
    CloudResourceTmdbService service,
  ) async {
    if (_pendingIndexSyncTargets.isEmpty) return;
    final visibleKeys = context.entries
        .map(
          (entry) => cloudResourceTmdbKey(
            sourceId: context.source.id,
            remoteId: entry.id,
            remotePath: entry.remotePath,
          ),
        )
        .toSet();
    for (final key in visibleKeys) {
      final target = _pendingIndexSyncTargets[key];
      final record = _records[key];
      if (target == null || record == null) continue;
      if (await service.syncRecordToIndex(target, record)) {
        _pendingIndexSyncTargets.remove(key);
      }
    }
  }

  void _restorePendingIndexSyncTargets(
    CloudResourceDirectoryContext context,
  ) {
    for (final entry in context.entries) {
      final key = cloudResourceTmdbKey(
        sourceId: context.source.id,
        remoteId: entry.id,
        remotePath: entry.remotePath,
      );
      final record = _records[key];
      if (record?.status != CloudResourceTmdbStatus.matched) continue;
      if (_isRecordSyncedToIndex(context, record!)) {
        _pendingIndexSyncTargets.remove(key);
        continue;
      }
      _pendingIndexSyncTargets.putIfAbsent(
        key,
        () => _targetForEntry(context, entry, record),
      );
    }
  }

  bool _isRecordSyncedToIndex(
    CloudResourceDirectoryContext context,
    CloudResourceTmdbRecord record,
  ) {
    final indexedItems = context.indexedItemsByKey.values;
    if (indexedItems.isEmpty) return false;

    if (record.resourceKind == CloudResourceKind.standaloneVideo) {
      final indexedItem = context.indexedItemsByKey[record.stableKey];
      return indexedItem == null || _isIndexItemSynced(indexedItem, record);
    }

    final targetPath =
        CloudSeriesIdentityResolver.normalizeRemotePath(record.remotePath);
    final matchingItems = indexedItems.where((item) {
      if (item.sourceId != record.sourceId) return false;
      final itemPath =
          CloudSeriesIdentityResolver.normalizeRemotePath(item.remotePath);
      return itemPath.startsWith(targetPath == '/' ? '/' : '$targetPath/');
    });
    if (matchingItems.isEmpty) return true;

    return matchingItems.every((item) => _isIndexItemSynced(item, record));
  }

  bool _isIndexItemSynced(
    CloudMediaIndexItem item,
    CloudResourceTmdbRecord record,
  ) {
    if (item.hasSavedMatch) return true;
    final seasonNumber = item.seasonNumber;
    final seasonPoster = seasonNumber == null
        ? null
        : record.imageOverride.seasonPosters[seasonNumber];
    return item.tmdbId == record.tmdbId &&
        item.tmdbTitle == record.title &&
        item.tmdbOriginalTitle == record.originalTitle &&
        item.tmdbOverview == record.overview &&
        item.tmdbRating == record.rating &&
        item.tmdbPosterUrl ==
            (seasonPoster ?? record.imageOverride.poster ?? record.posterUrl) &&
        item.tmdbBackdropUrl ==
            (record.imageOverride.backdrop ?? record.backdropUrl) &&
        listEquals(item.tmdbGenres, record.genres) &&
        item.posterCachePath == record.posterCachePath;
  }

  Future<void> _retryPendingIndexSyncWithSeries(
    CloudResourceDirectoryContext context,
  ) async {
    final seriesMatchService = _seriesMatchService;
    if (seriesMatchService == null || _pendingIndexSyncTargets.isEmpty) return;
    final visibleKeys = context.entries
        .map(
          (entry) => cloudResourceTmdbKey(
            sourceId: context.source.id,
            remoteId: entry.id,
            remotePath: entry.remotePath,
          ),
        )
        .toSet();
    for (final key in visibleKeys) {
      final target = _pendingIndexSyncTargets[key];
      final record = _records[key];
      if (target == null || record == null) continue;
      if (await seriesMatchService.syncRecordToIndex(
        target: target,
        record: record,
      )) {
        _pendingIndexSyncTargets.remove(key);
      }
    }
  }

  Future<void> _applySeriesRules(
    CloudResourceDirectoryContext context,
  ) async {
    if (_seriesMatchService == null) return;
    for (final entry in context.entries) {
      if (entry.isDirectory || !LocalVideoFileTypes.isVideoPath(entry.name)) {
        continue;
      }
      final key = cloudResourceTmdbKey(
        sourceId: context.source.id,
        remoteId: entry.id,
        remotePath: entry.remotePath,
      );
      if (context.indexedItemsByKey[key]?.hasSavedMatch == true) continue;
      await applySeriesRule(_targetForEntry(context, entry, _records[key]));
    }
  }

  Future<CloudResourceTmdbRecord> saveCustomTitle(
    CloudResourceTmdbTarget target,
    String title,
  ) async {
    final normalized = title.trim();
    if (normalized.isEmpty) throw ArgumentError.value(title, 'title');
    final existing = await _repository.get(target.stableKey);
    final record = (existing ?? _uncheckedRecord(target)).withCustomTitle(
      normalized,
    );
    await _repository.upsert(record);
    _records[record.stableKey] = record;
    _markRecordsChanged();
    notifyListeners();
    return record;
  }

  Future<CloudResourceTmdbRecord> clearCustomTitle(
    CloudResourceTmdbTarget target,
  ) async {
    final existing = await _repository.get(target.stableKey);
    final record = (existing ?? _uncheckedRecord(target)).clearCustomTitle();
    await _repository.upsert(record);
    _records[record.stableKey] = record;
    _markRecordsChanged();
    notifyListeners();
    return record;
  }

  Future<CloudResourceTmdbRecord> saveImageOverride(
    CloudResourceTmdbTarget target, {
    required TmdbImageKind kind,
    required String filePath,
    int? seasonNumber,
    int? episodeNumber,
  }) async {
    final path = normalizeTmdbImagePath(filePath);
    if (path == null) throw ArgumentError.value(filePath, 'filePath');
    final current =
        _records[target.stableKey] ?? await _repository.get(target.stableKey);
    if (current == null || current.status != CloudResourceTmdbStatus.matched) {
      throw StateError('该网盘资源尚未完成 TMDB 刮削');
    }
    final startedAt = DateTime.now();
    final previousPath = _overridePath(
      current.imageOverride,
      kind: kind,
      seasonNumber: seasonNumber,
      episodeNumber: episodeNumber,
    );
    TmdbImageSelectionLogger.write(
      scope: 'cloud',
      phase: 'save_start',
      target: _targetFor(seasonNumber, episodeNumber),
      kind: kind,
      identity: '${target.sourceId}:${target.remote.id}',
      tmdbId: current.tmdbId,
      seasonNumber: seasonNumber,
      episodeNumber: episodeNumber,
      previousPath: previousPath,
      selectedPath: path,
    );
    final override = _updateImageOverride(
      current.imageOverride,
      kind: kind,
      path: path,
      seasonNumber: seasonNumber,
      episodeNumber: episodeNumber,
    );
    final seasons = kind == TmdbImageKind.poster && seasonNumber != null
        ? [
            for (final season in current.seasons)
              season.seasonNumber == seasonNumber
                  ? season.clearPosterCache()
                  : season,
          ]
        : null;
    final updated = current.withImageOverride(
      override,
      clearPosterCachePath:
          kind == TmdbImageKind.poster && seasonNumber == null,
      seasons: seasons,
    );
    try {
      await _repository.upsert(updated);
      _records[updated.stableKey] = updated;
      _markRecordsChanged();
      notifyListeners();
      final indexSynced = await _syncUpdatedImage(
          target, updated, (kind: kind, seasonNumber: seasonNumber));
      final readBack = await _repository.get(updated.stableKey);
      TmdbImageSelectionLogger.write(
        scope: 'cloud',
        phase: 'save_success',
        target: _targetFor(seasonNumber, episodeNumber),
        kind: kind,
        identity: '${target.sourceId}:${target.remote.id}',
        tmdbId: current.tmdbId,
        seasonNumber: seasonNumber,
        episodeNumber: episodeNumber,
        previousPath: previousPath,
        selectedPath: path,
        savedPath: path,
        repositoryReadBack: _overridePath(
          readBack?.imageOverride,
          kind: kind,
          seasonNumber: seasonNumber,
          episodeNumber: episodeNumber,
        ),
        indexSynced: indexSynced,
        elapsedMs: DateTime.now().difference(startedAt).inMilliseconds,
        result: indexSynced ? 'success' : 'partial',
      );
      return updated;
    } catch (error, stackTrace) {
      TmdbImageSelectionLogger.write(
        scope: 'cloud',
        phase: 'save_failed',
        target: _targetFor(seasonNumber, episodeNumber),
        kind: kind,
        identity: '${target.sourceId}:${target.remote.id}',
        tmdbId: current.tmdbId,
        seasonNumber: seasonNumber,
        episodeNumber: episodeNumber,
        selectedPath: path,
        elapsedMs: DateTime.now().difference(startedAt).inMilliseconds,
        result: 'error',
        error: error,
        stackTrace: stackTrace,
      );
      rethrow;
    }
  }

  Future<CloudResourceTmdbRecord> clearImageOverride(
    CloudResourceTmdbTarget target, {
    required TmdbImageKind kind,
    int? seasonNumber,
    int? episodeNumber,
  }) async {
    final current =
        _records[target.stableKey] ?? await _repository.get(target.stableKey);
    if (current == null || current.status != CloudResourceTmdbStatus.matched) {
      throw StateError('该网盘资源尚未完成 TMDB 刮削');
    }
    final startedAt = DateTime.now();
    final previousPath = _overridePath(
      current.imageOverride,
      kind: kind,
      seasonNumber: seasonNumber,
      episodeNumber: episodeNumber,
    );
    TmdbImageSelectionLogger.write(
      scope: 'cloud',
      phase: 'clear_start',
      target: _targetFor(seasonNumber, episodeNumber),
      kind: kind,
      identity: '${target.sourceId}:${target.remote.id}',
      tmdbId: current.tmdbId,
      seasonNumber: seasonNumber,
      episodeNumber: episodeNumber,
      previousPath: previousPath,
    );
    final override = switch (kind) {
      TmdbImageKind.poster when seasonNumber != null =>
        current.imageOverride.clearSeasonPoster(seasonNumber),
      TmdbImageKind.poster => current.imageOverride.clearPoster(),
      TmdbImageKind.backdrop => current.imageOverride.clearBackdrop(),
      TmdbImageKind.still when seasonNumber != null && episodeNumber != null =>
        current.imageOverride.clearEpisodeStill(seasonNumber, episodeNumber),
      TmdbImageKind.still => throw ArgumentError('清除单集剧照时必须提供季度号和集数'),
    };
    final updated = current.withImageOverride(override);
    try {
      await _repository.upsert(updated);
      _records[updated.stableKey] = updated;
      _markRecordsChanged();
      notifyListeners();
      final indexSynced = await _syncUpdatedImage(
          target, updated, (kind: kind, seasonNumber: seasonNumber));
      final readBack = await _repository.get(updated.stableKey);
      TmdbImageSelectionLogger.write(
        scope: 'cloud',
        phase: 'clear_success',
        target: _targetFor(seasonNumber, episodeNumber),
        kind: kind,
        identity: '${target.sourceId}:${target.remote.id}',
        tmdbId: current.tmdbId,
        seasonNumber: seasonNumber,
        episodeNumber: episodeNumber,
        previousPath: previousPath,
        repositoryReadBack: _overridePath(
          readBack?.imageOverride,
          kind: kind,
          seasonNumber: seasonNumber,
          episodeNumber: episodeNumber,
        ),
        indexSynced: indexSynced,
        elapsedMs: DateTime.now().difference(startedAt).inMilliseconds,
        result: indexSynced ? 'success' : 'partial',
      );
      return updated;
    } catch (error, stackTrace) {
      TmdbImageSelectionLogger.write(
        scope: 'cloud',
        phase: 'clear_failed',
        target: _targetFor(seasonNumber, episodeNumber),
        kind: kind,
        identity: '${target.sourceId}:${target.remote.id}',
        tmdbId: current.tmdbId,
        seasonNumber: seasonNumber,
        episodeNumber: episodeNumber,
        elapsedMs: DateTime.now().difference(startedAt).inMilliseconds,
        result: 'error',
        error: error,
        stackTrace: stackTrace,
      );
      rethrow;
    }
  }

  Future<bool> _syncUpdatedImage(
    CloudResourceTmdbTarget target,
    CloudResourceTmdbRecord record,
    CloudImageEdit imageEdit,
  ) async {
    final service = await _serviceFor(_apiKeyProvider().trim());
    return service.syncImageToIndex(target, record, imageEdit);
  }

  static String _targetFor(int? seasonNumber, int? episodeNumber) {
    if (episodeNumber != null) return 'episode';
    if (seasonNumber != null) return 'season';
    return 'series';
  }

  static String? _overridePath(
    TmdbImageOverride? override, {
    required TmdbImageKind kind,
    int? seasonNumber,
    int? episodeNumber,
  }) {
    if (override == null) return null;
    return switch (kind) {
      TmdbImageKind.poster when seasonNumber != null =>
        override.seasonPosters[seasonNumber],
      TmdbImageKind.poster => override.poster,
      TmdbImageKind.backdrop => override.backdrop,
      TmdbImageKind.still when seasonNumber != null && episodeNumber != null =>
        override.episodeStills['$seasonNumber:$episodeNumber'],
      TmdbImageKind.still => null,
    };
  }

  TmdbImageOverride _updateImageOverride(
    TmdbImageOverride current, {
    required TmdbImageKind kind,
    required String path,
    int? seasonNumber,
    int? episodeNumber,
  }) {
    switch (kind) {
      case TmdbImageKind.poster:
        if (seasonNumber != null) {
          return current.copyWith(
            seasonPosters: <int, String>{
              ...current.seasonPosters,
              seasonNumber: path,
            },
          );
        }
        return current.copyWith(poster: path);
      case TmdbImageKind.backdrop:
        return current.copyWith(backdrop: path);
      case TmdbImageKind.still:
        if (seasonNumber == null || episodeNumber == null) {
          throw ArgumentError('选择单集剧照时必须提供季度号和集数');
        }
        return current.copyWith(
          episodeStills: <String, String>{
            ...current.episodeStills,
            '$seasonNumber:$episodeNumber': path,
          },
        );
    }
  }

  List<CloudResourceTmdbTarget> _targetsToSchedule(
    CloudResourceDirectoryContext context,
    DateTime now,
  ) {
    final targets = <CloudResourceTmdbTarget>[];
    for (final entry in context.entries) {
      if (!entry.isDirectory &&
          (!context.isConfiguredRoot ||
              !LocalVideoFileTypes.isVideoPath(entry.name))) {
        continue;
      }
      final key = cloudResourceTmdbKey(
        sourceId: context.source.id,
        remoteId: entry.id,
        remotePath: entry.remotePath,
      );
      final cached = _records[key];
      if (cached?.protectedFromAutoMatch == true ||
          context.indexedItemsByKey[key]?.hasSavedMatch == true) {
        continue;
      }
      final target = _targetForEntry(context, entry, cached);
      if (cached != null && cached.displayName == target.displayName) {
        if (cached.status == CloudResourceTmdbStatus.unmatched &&
            cached.tmdbRuleVersion >= currentTmdbRuleVersion &&
            cached.checkedAt.add(unmatchedRetryInterval).isAfter(now)) {
          continue;
        }
      }
      targets.add(target);
    }
    return targets;
  }

  CloudResourceTmdbTarget _targetForEntry(
    CloudResourceDirectoryContext context,
    CloudFileEntry entry,
    CloudResourceTmdbRecord? cached,
  ) {
    final key = cloudResourceTmdbKey(
      sourceId: context.source.id,
      remoteId: entry.id,
      remotePath: entry.remotePath,
    );
    final indexed = context.indexedItemsByKey[key];
    final indexedEpisode = indexed?.mediaType == CloudMediaType.episode ||
        indexed?.mediaType == CloudMediaType.special;
    return CloudResourceTmdbTarget(
      sourceId: context.source.id,
      remote: CloudRemoteRef(id: entry.id, path: entry.remotePath),
      displayName: entry.name,
      resourceKind: entry.isDirectory
          ? CloudResourceKind.directory
          : CloudResourceKind.standaloneVideo,
      customTitle: cached?.customTitle,
      matchingTitle: indexedEpisode ? indexed?.seriesName : null,
      matchingSeasonNumber:
          (indexedEpisode ? indexed?.seasonNumber : null) ?? entry.seasonNumber,
      matchingEpisodeNumber: (indexedEpisode ? indexed?.episodeNumber : null) ??
          entry.episodeNumber,
      size: entry.isDirectory ? null : entry.size,
    );
  }

  List<CloudResourceTmdbTarget> _propagationCandidates(
    CloudResourceDirectoryContext context,
  ) {
    return context.entries
        .where(
          (entry) =>
              !entry.isDirectory && LocalVideoFileTypes.isVideoPath(entry.name),
        )
        .map(
          (entry) => _targetForEntry(
            context,
            entry,
            _records[cloudResourceTmdbKey(
              sourceId: context.source.id,
              remoteId: entry.id,
              remotePath: entry.remotePath,
            )],
          ),
        )
        .toList(growable: false);
  }

  Future<void> _autoScrape(
    CloudResourceTmdbTarget target,
    String apiKey,
    int generation, {
    required List<CloudResourceTmdbTarget> propagationCandidates,
  }) async {
    final previous = _records[target.stableKey];
    _scrapingKeys.add(target.stableKey);
    if (generation == _generation) notifyListeners();
    try {
      final service = await _serviceFor(apiKey);
      final outcome = await service.match(target,
          options: _optionsProvider(),
          isCurrent: () => generation == _generation);
      if (generation == _generation) {
        if (outcome.selected case final selected?) {
          await _rememberAutomaticSelection(
            target,
            selected,
            service: service,
            indexSynced: outcome.indexSynced,
            propagationCandidates: propagationCandidates,
            language: _optionsProvider().language,
          );
        } else {
          await _refreshRecord(target);
        }
      }
    } on TmdbAutomaticMatchCancelled {
      // 过期任务或人工修正已接管，不写失败记录。
    } on Object {
      if (generation != _generation) return;
      if (previous?.protectedFromAutoMatch == true) {
        await _refreshRecord(target);
        return;
      }
      final failed = CloudResourceTmdbRecord.failed(
        sourceId: target.sourceId,
        remoteId: target.remote.id,
        remotePath: target.remote.path,
        displayName: target.displayName,
        resourceKind: target.resourceKind,
        checkedAt: _now(),
        customTitle: target.customTitle,
      );
      try {
        await _repository.upsert(failed, checkCurrent: (current) {
          if (generation != _generation ||
              jsonEncode(current?.toJson()) != jsonEncode(previous?.toJson())) {
            throw const TmdbAutomaticMatchCancelled();
          }
        });
      } on TmdbAutomaticMatchCancelled {
        if (generation == _generation) await _refreshRecord(target);
        return;
      }
      if (generation == _generation) {
        _records[failed.stableKey] = failed;
        _markRecordsChanged();
      }
    } finally {
      _scrapingKeys.remove(target.stableKey);
      if (generation == _generation) {
        _completedCount++;
        notifyListeners();
      }
    }
  }

  Future<CloudResourceTmdbSelectionOutcome> _rememberAutomaticSelection(
    CloudResourceTmdbTarget target,
    CloudResourceTmdbRecord record, {
    required CloudResourceTmdbService service,
    required bool? indexSynced,
    required List<CloudResourceTmdbTarget> propagationCandidates,
    required String language,
  }) async {
    var resolvedIndexSynced = indexSynced;
    if (resolvedIndexSynced == null) {
      try {
        resolvedIndexSynced = await service.syncRecordToIndex(target, record);
      } on Object {
        resolvedIndexSynced = false;
      }
    }
    return _rememberSelection(
      target,
      CloudResourceTmdbSelectionOutcome(
        record: record,
        posterCached: true,
        indexSynced: resolvedIndexSynced,
      ),
      propagationCandidates: propagationCandidates,
      language: language,
    );
  }

  Future<T> _tracked<T>(
    CloudResourceTmdbTarget target,
    Future<T> Function() operation,
  ) async {
    _scrapingKeys.add(target.stableKey);
    notifyListeners();
    try {
      return await operation();
    } finally {
      _scrapingKeys.remove(target.stableKey);
      notifyListeners();
    }
  }

  Future<void> _refreshRecord(CloudResourceTmdbTarget target) async {
    final record = await _repository.get(target.stableKey);
    if (record != null) {
      _records[record.stableKey] = record;
      _markRecordsChanged();
    }
  }

  void _markRecordsChanged() {
    _recordsRevision++;
  }

  CloudResourceTmdbRecord _uncheckedRecord(
    CloudResourceTmdbTarget target,
  ) {
    return CloudResourceTmdbRecord.unchecked(
      sourceId: target.sourceId,
      remoteId: target.remote.id,
      remotePath: target.remote.path,
      displayName: target.displayName,
      resourceKind: target.resourceKind,
      checkedAt: _now(),
      customTitle: target.customTitle,
    );
  }

  String _requiredApiKey() {
    final apiKey = _apiKeyProvider().trim();
    if (apiKey.isEmpty) throw StateError('请先在设置中填写 TMDB API Key');
    return apiKey;
  }

  Future<CloudResourceTmdbService> _serviceFor(String apiKey) async {
    if (_service == null || _serviceApiKey != apiKey) {
      _service = Future<CloudResourceTmdbService>.sync(
        () => _serviceFactory(apiKey),
      );
      _serviceApiKey = apiKey;
    }
    final service = _service!;
    try {
      return await service;
    } on Object {
      if (identical(_service, service)) _service = null;
      rethrow;
    }
  }
}

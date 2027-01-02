import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:kanyingyin/modules/cloud/cloud_media_tree.dart';
import 'package:kanyingyin/modules/cloud/cloud_resource_tmdb_record.dart';
import 'package:kanyingyin/modules/cloud/cloud_work_tmdb_record.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/modules/local/tmdb_image_metadata.dart';
import 'package:kanyingyin/modules/local/tmdb_image_override.dart';
import 'package:kanyingyin/repositories/cloud_media_index_repository.dart';
import 'package:kanyingyin/repositories/cloud_resource_tmdb_repository.dart';
import 'package:kanyingyin/repositories/cloud_work_tmdb_repository.dart';
import 'package:kanyingyin/services/cloud/cloud_resource_tmdb_search.dart';
import 'package:kanyingyin/services/cloud/cloud_background_work.dart';
import 'package:kanyingyin/services/cloud/cloud_work_tmdb_service.dart';
import 'package:kanyingyin/services/cloud/cloud_work_selection.dart';
import 'package:kanyingyin/services/local_episode_parser.dart';
import 'package:kanyingyin/services/media_name_analyzer.dart';
import 'package:kanyingyin/services/tmdb/tmdb_matcher.dart';
import 'package:kanyingyin/services/tmdb/tmdb_image_selection_logger.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_options.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_subject.dart';
import 'package:kanyingyin/utils/logger.dart';

typedef CloudWorkTmdbServiceFactory = FutureOr<CloudWorkTmdbService> Function(
  String apiKey,
);

class CloudWorkTmdbCoordinator extends ChangeNotifier {
  CloudWorkTmdbCoordinator({
    required CloudWorkTmdbRepository repository,
    required CloudResourceTmdbRepository legacyRepository,
    required CloudMediaIndexRepository indexRepository,
    required CloudWorkTmdbServiceFactory serviceFactory,
    required String Function() apiKeyProvider,
    TmdbScrapeOptions Function()? optionsProvider,
    DateTime Function()? now,
  })  : _repository = repository,
        _legacyRepository = legacyRepository,
        _indexRepository = indexRepository,
        _serviceFactory = serviceFactory,
        _apiKeyProvider = apiKeyProvider,
        _optionsProvider =
            optionsProvider ?? (() => const TmdbScrapeOptions.defaults()),
        _now = now ?? DateTime.now;

  static const int maximumConcurrentScrapes = 2;
  static const Duration unmatchedRetryInterval = Duration(days: 7);
  static const MediaNameAnalyzer _nameAnalyzer = MediaNameAnalyzer();
  static final LocalEpisodeParser _episodeParser = LocalEpisodeParser(
    nameAnalyzer: _nameAnalyzer,
  );

  final CloudWorkTmdbRepository _repository;
  final CloudResourceTmdbRepository _legacyRepository;
  final CloudMediaIndexRepository _indexRepository;
  final CloudWorkTmdbServiceFactory _serviceFactory;
  final String Function() _apiKeyProvider;
  final TmdbScrapeOptions Function() _optionsProvider;
  final DateTime Function() _now;
  final Map<String, CloudWorkTmdbRecord> _records =
      <String, CloudWorkTmdbRecord>{};
  final Set<String> _scrapingWorkKeys = <String>{};
  final Set<String> _manualScrapingKeys = <String>{};

  int _generation = 0;
  int _completedCount = 0;
  int _totalCount = 0;
  int _recordsRevision = 0;
  String? _serviceApiKey;
  Future<CloudWorkTmdbService>? _service;

  Map<String, CloudWorkTmdbRecord> get recordsByWorkKey =>
      UnmodifiableMapView<String, CloudWorkTmdbRecord>(_records);

  CloudWorkTmdbRepository get repository => _repository;

  /// 手动联动已经写好索引和作品，只刷新当前网盘的内存记录，不启动刮削队列。
  Future<void> refreshStoredRecords(String sourceId) async {
    final generation = _generation;
    final revision = _recordsRevision;
    final stored = await _repository.getBySource(sourceId);
    if (generation != _generation) return;
    if (revision != _recordsRevision) {
      return refreshStoredRecords(sourceId);
    }
    _records
      ..removeWhere((_, record) => record.sourceId == sourceId)
      ..addEntries(stored.map((record) => MapEntry(record.workKey, record)));
    _markRecordsChanged();
    _restoringCache = true;
    try {
      notifyListeners();
    } finally {
      _restoringCache = false;
    }
  }

  /// 每个网盘有独立的任务代次、刮削队列和记录缓存。
  CloudWorkTmdbCoordinator forAnotherSource() => CloudWorkTmdbCoordinator(
        repository: _repository,
        legacyRepository: _legacyRepository,
        indexRepository: _indexRepository,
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

  Set<String> get scrapingWorkKeys =>
      UnmodifiableSetView<String>(_scrapingWorkKeys);

  int get completedCount => _completedCount;
  int get totalCount => _totalCount;
  bool get isScraping => _scrapingWorkKeys.isNotEmpty;
  bool get hasApiKey => _apiKeyProvider().trim().isNotEmpty;
  TmdbScrapeOptions get options => _optionsProvider();

  Future<void> loadAndSchedule(CloudMediaTree tree) async {
    final generation = ++_generation;
    final uniqueWorks = <String, CloudWorkIdentity>{
      for (final work in tree.works) work.workKey: work,
    };
    final stored = await _repository.getBySource(tree.sourceId);
    if (generation != _generation) return;
    _records
      ..clear()
      ..addEntries(stored.map((record) => MapEntry(record.workKey, record)));
    _scrapingWorkKeys
      ..clear()
      ..addAll(_manualScrapingKeys);
    _completedCount = 0;
    _totalCount = 0;

    Future<void> saveMigrations(List<CloudWorkTmdbRecord> records) async {
      if (records.isEmpty) return;
      final conflicts = await _repository.patchRecords(
        {for (final record in records) record.workKey: record},
        originals: {
          for (final record in records)
            record.workKey: _records[record.workKey],
        },
        skipConflicts: true,
      );
      if (generation != _generation) return;
      if (conflicts.isNotEmpty) {
        final current = await _repository.getBySource(tree.sourceId);
        if (generation != _generation) return;
        _records
          ..clear()
          ..addEntries(
              current.map((record) => MapEntry(record.workKey, record)));
        return;
      }
      for (final record in records) {
        _records[record.workKey] = record;
      }
    }

    final reclassifiedMigrations = _migrateReclassifiedWorkRecords(
      uniqueWorks.values,
      stored,
    );
    if (reclassifiedMigrations.isNotEmpty) {
      await saveMigrations(reclassifiedMigrations);
      if (generation != _generation) return;
    }
    final migrations = await _migrateLegacyRecords(
      tree.sourceId,
      uniqueWorks.values,
    );
    if (generation != _generation) return;
    if (migrations.isNotEmpty) {
      await saveMigrations(migrations);
      if (generation != _generation) return;
    }
    _markRecordsChanged();
    _restoringCache = migrations.isEmpty && reclassifiedMigrations.isEmpty;
    try {
      notifyListeners();
    } finally {
      _restoringCache = false;
    }

    if (generation != _generation) return;
    try {
      await CloudWorkTmdbService.syncMatchedRecordsToIndex(
        indexRepository: _indexRepository,
        sourceId: tree.sourceId,
        records: {
          for (final key in uniqueWorks.keys)
            if (_records[key] case final record?) key: record,
        },
        isCurrent: (record) =>
            generation == _generation &&
            identical(_records[record.workKey], record) &&
            !_manualScrapingKeys.contains(record.workKey),
      );
    } on Object catch (error, stackTrace) {
      AppLogger().w(
        'CloudWorkTmdbCoordinator: failed to sync matched records to index',
        error: error,
        stackTrace: stackTrace,
      );
    }
    if (generation != _generation) return;

    final apiKey = _apiKeyProvider().trim();
    if (apiKey.isEmpty) return;
    final now = _now();
    final candidates = uniqueWorks.values
        .where((work) {
          if (_manualScrapingKeys.any((key) =>
              key == work.workKey ||
              key.startsWith('${work.workKey}|season:'))) {
            return false;
          }
          final cached = _records[work.workKey];
          if (cached == null) return true;
          if (cached.protectedFromAutoMatch) return false;
          return cached.status != CloudWorkTmdbStatus.unmatched ||
              cached.tmdbRuleVersion < currentTmdbRuleVersion ||
              !cached.checkedAt.add(unmatchedRetryInterval).isAfter(now);
        })
        .map((work) => (work, _records[work.workKey]))
        .toList(growable: false);
    // 旧版或导入的文件可能只有索引资料，不能因缺少独立作品记录就重新识别。
    final protectedKeys = <String>{
      if (candidates.isNotEmpty)
        for (final item in await _indexRepository.getBySource(tree.sourceId))
          if (item.hasSavedMatch && item.workKey != null) item.workKey!,
    };
    if (generation != _generation) return;
    final works = candidates
        .where((entry) => !protectedKeys.contains(entry.$1.workKey))
        .toList(growable: false);
    _totalCount = works.length;
    notifyListeners();
    if (works.isEmpty) return;

    var nextIndex = 0;
    Future<void> worker() async {
      while (generation == _generation && nextIndex < works.length) {
        // 入队时保留原记录，等待其他作品完成期间的手动修正也必须生效。
        final (work, previous) = works[nextIndex++];
        await CloudBackgroundWork.shared.automatic(() async {
          if (generation != _generation) return;
          if (!identical(_records[work.workKey], previous) ||
              _manualScrapingKeys.any((key) =>
                  key == work.workKey ||
                  key.startsWith('${work.workKey}|season:'))) {
            _completedCount++;
            notifyListeners();
            return;
          }
          await _autoScrape(work, apiKey, generation);
        });
      }
    }

    final workerCount = works.length < maximumConcurrentScrapes
        ? works.length
        : maximumConcurrentScrapes;
    await Future.wait(
      List<Future<void>>.generate(workerCount, (_) => worker()),
    );
  }

  List<CloudWorkTmdbRecord> _migrateReclassifiedWorkRecords(
    Iterable<CloudWorkIdentity> works,
    List<CloudWorkTmdbRecord> stored,
  ) {
    final migrations = <CloudWorkTmdbRecord>[];
    for (final work in works) {
      if (work.workKey.startsWith('${work.sourceId}|work|bound-')) continue;
      final existing = _records[work.workKey];
      if (existing?.protectedFromAutoMatch == true) {
        continue;
      }
      final workRoot = _normalizePath(work.root.remotePath);
      final existingRoot =
          existing == null ? null : _normalizePath(existing.workRootPath);
      final prefix = workRoot == '/' ? '/' : '$workRoot/';
      final expectedMediaType =
          work.seasons.isEmpty ? TmdbMediaType.movie : TmdbMediaType.tv;
      final numberedPaths = work.usesAbsoluteNumbers
          ? {
              for (final season in work.seasons)
                for (final episode in season.episodes)
                  _normalizePath(episode.entry.remotePath)
            }
          : const <String>{};
      final candidates = stored.where((record) {
        final metadata = record.metadata;
        if (record.workKey == work.workKey ||
            record.workKey.startsWith('${work.sourceId}|work|bound-') ||
            record.status != CloudWorkTmdbStatus.matched ||
            metadata?.mediaType != expectedMediaType) {
          return false;
        }
        final recordRoot = _normalizePath(record.workRootPath);
        // 连号合集可以在同一目录含多部作品，不能仅根据父目录继承旧刮削结果。
        if (work.usesAbsoluteNumbers ||
            CloudWorkIdentity.hasAbsoluteNumbers(record.workKey)) {
          if (recordRoot != workRoot && !numberedPaths.contains(recordRoot)) {
            return false;
          }
          final titles = work.titleCandidates.map(_normalizeTitle).toSet();
          return titles.contains(_normalizeTitle(metadata?.title)) ||
              titles.contains(_normalizeTitle(metadata?.originalTitle)) ||
              (metadata?.aliases.any(
                      (title) => titles.contains(_normalizeTitle(title))) ??
                  false);
        }
        if (recordRoot == workRoot ||
            (work.root.id.isNotEmpty && record.workRootId == work.root.id)) {
          return _workTitlesOverlap(work, record);
        }
        if (expectedMediaType != TmdbMediaType.tv) return false;
        if (existingRoot != null && recordRoot == existingRoot) return true;
        return recordRoot.startsWith(prefix) &&
            _workTitlesOverlap(work, record);
      }).toList(growable: false);
      if (candidates.isEmpty) continue;

      final identities = candidates
          .map((record) => record.metadata)
          .whereType<TmdbMetadata>()
          .map((metadata) => '${metadata.mediaType.name}:${metadata.id}')
          .toSet();
      final checkedAt = <CloudWorkTmdbRecord>[
        ...candidates,
        if (existing != null) existing,
      ]
          .map((record) => record.checkedAt)
          .reduce((first, second) => first.isAfter(second) ? first : second);
      if (identities.length != 1) {
        migrations.add(
          CloudWorkTmdbRecord.conflict(
            sourceId: work.sourceId,
            workKey: work.workKey,
            workRootId: work.root.id,
            workRootPath: work.root.remotePath,
            remoteName: work.remoteName,
            checkedAt: checkedAt,
          ),
        );
        continue;
      }
      candidates.sort((first, second) {
        final manual = _manualPriority(second).compareTo(
          _manualPriority(first),
        );
        return manual != 0
            ? manual
            : second.checkedAt.compareTo(first.checkedAt);
      });
      final anchor = candidates.first;
      migrations.add(
        CloudWorkTmdbRecord.matched(
          sourceId: work.sourceId,
          workKey: work.workKey,
          workRootId: work.root.id,
          workRootPath: work.root.remotePath,
          remoteName: work.remoteName,
          metadata: anchor.metadata!,
          checkedAt: checkedAt,
          scrapeTitleOverride:
              existing?.scrapeTitleOverride ?? anchor.scrapeTitleOverride,
          posterCachePath: anchor.posterCachePath,
          tmdbMatchOrigin: anchor.tmdbMatchOrigin,
          tmdbRuleVersion: anchor.tmdbRuleVersion,
        ),
      );
    }
    return migrations;
  }

  int _manualPriority(CloudWorkTmdbRecord record) =>
      record.tmdbMatchOrigin == TmdbMatchOrigin.manual ? 1 : 0;

  bool _workTitlesOverlap(
    CloudWorkIdentity work,
    CloudWorkTmdbRecord record,
  ) {
    final workTitles = <String>{
      for (final value in <String>[work.displayTitle, ...work.titleCandidates])
        if (_normalizeTitle(value).isNotEmpty) _normalizeTitle(value),
    };
    final metadata = record.metadata;
    final recognizedTitles = _nameAnalyzer
        .analyze(record.remoteName, isDirectory: false)
        .titleCandidates;
    final parsedTitle = _episodeParser.parse(record.remoteName)?.seriesName;
    final recordTitles = <String>{
      for (final value in <String?>[
        metadata?.title,
        metadata?.originalTitle,
        record.scrapeTitleOverride,
        parsedTitle,
        ...recognizedTitles,
      ])
        if (_normalizeTitle(value).isNotEmpty) _normalizeTitle(value),
    };
    return workTitles.intersection(recordTitles).isNotEmpty;
  }

  String _normalizeTitle(String? value) =>
      value
          ?.toLowerCase()
          .replaceAll(RegExp(r'\[[^\]]*\]|【[^】]*】'), ' ')
          .replaceAll(RegExp(r'[\s._\-:：·!！?？,，、~～()（）]+'), '')
          .trim() ??
      '';

  Future<CloudWorkTmdbRecord> saveScrapeTitle(
    CloudWorkIdentity work,
    String title,
  ) async {
    final normalized = title.trim();
    if (normalized.isEmpty) throw ArgumentError.value(title, 'title');
    final current = _records[work.workKey] ??
        await _repository.get(work.workKey) ??
        CloudWorkTmdbRecord.uncheckedFromWork(work, checkedAt: _now());
    final updated = current.copyWithScrapeTitle(normalized);
    await _repository.upsert(updated);
    await _indexRepository.updateMatching(
      work.sourceId,
      (item) => item.workKey == work.workKey,
      (item) => item.withEffectiveWorkTitle(normalized),
    );
    _records[work.workKey] = updated;
    _markRecordsChanged();
    notifyListeners();
    return updated;
  }

  Future<CloudWorkTmdbRecord> clearScrapeTitle(CloudWorkIdentity work) async {
    final current = _records[work.workKey] ??
        await _repository.get(work.workKey) ??
        CloudWorkTmdbRecord.uncheckedFromWork(work, checkedAt: _now());
    final updated = current.clearScrapeTitle();
    await _repository.upsert(updated);
    _records[work.workKey] = updated;
    _markRecordsChanged();
    notifyListeners();
    return updated;
  }

  Future<CloudWorkTmdbRecord> saveImageOverride(
    CloudWorkIdentity work, {
    required TmdbImageKind kind,
    required String filePath,
    int? seasonNumber,
    int? episodeNumber,
  }) async {
    final path = normalizeTmdbImagePath(filePath);
    if (path == null) throw ArgumentError.value(filePath, 'filePath');
    final current =
        _records[work.workKey] ?? await _repository.get(work.workKey);
    final metadata = current?.metadata;
    if (current == null ||
        metadata == null ||
        current.status != CloudWorkTmdbStatus.matched) {
      throw StateError('该网盘作品尚未完成 TMDB 刮削');
    }
    final startedAt = DateTime.now();
    final previousPath = _overridePath(
      metadata.imageOverride,
      kind: kind,
      seasonNumber: seasonNumber,
      episodeNumber: episodeNumber,
    );
    TmdbImageSelectionLogger.write(
      scope: 'cloud',
      phase: 'save_start',
      target: _targetFor(seasonNumber, episodeNumber),
      kind: kind,
      identity: work.workKey,
      tmdbId: metadata.id,
      seasonNumber: seasonNumber,
      episodeNumber: episodeNumber,
      previousPath: previousPath,
      selectedPath: path,
    );
    final updatedMetadata = metadata.copyWith(
      imageOverride: _updateImageOverride(
        metadata.imageOverride,
        kind: kind,
        path: path,
        seasonNumber: seasonNumber,
        episodeNumber: episodeNumber,
      ),
      seasons: kind == TmdbImageKind.poster && seasonNumber != null
          ? [
              for (final season in metadata.seasons)
                season.seasonNumber == seasonNumber
                    ? season.clearPosterCache()
                    : season,
            ]
          : null,
    );
    final updated = current.withMetadata(updatedMetadata).withPosterCachePath(
          kind == TmdbImageKind.poster && seasonNumber == null
              ? null
              : current.posterCachePath,
        );
    try {
      await _repository.patchRecords({work.workKey: updated},
          originals: {work.workKey: current});
      _records[work.workKey] = updated;
      _markRecordsChanged();
      notifyListeners();
      final syncedCount = await CloudWorkTmdbService.syncMatchedRecordToIndex(
        indexRepository: _indexRepository,
        work: work,
        record: updated,
        imageEdit: (kind: kind, seasonNumber: seasonNumber),
      );
      final readBack = await _repository.get(work.workKey);
      TmdbImageSelectionLogger.write(
        scope: 'cloud',
        phase: 'save_success',
        target: _targetFor(seasonNumber, episodeNumber),
        kind: kind,
        identity: work.workKey,
        tmdbId: metadata.id,
        seasonNumber: seasonNumber,
        episodeNumber: episodeNumber,
        previousPath: previousPath,
        selectedPath: path,
        savedPath: path,
        repositoryReadBack: _overridePath(
          readBack?.metadata?.imageOverride,
          kind: kind,
          seasonNumber: seasonNumber,
          episodeNumber: episodeNumber,
        ),
        indexSynced: syncedCount > 0,
        elapsedMs: DateTime.now().difference(startedAt).inMilliseconds,
        result: syncedCount > 0 ? 'success' : 'partial',
      );
      return updated;
    } catch (error, stackTrace) {
      TmdbImageSelectionLogger.write(
        scope: 'cloud',
        phase: 'save_failed',
        target: _targetFor(seasonNumber, episodeNumber),
        kind: kind,
        identity: work.workKey,
        tmdbId: metadata.id,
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

  Future<CloudWorkTmdbRecord> clearImageOverride(
    CloudWorkIdentity work, {
    required TmdbImageKind kind,
    int? seasonNumber,
    int? episodeNumber,
  }) async {
    final current =
        _records[work.workKey] ?? await _repository.get(work.workKey);
    final metadata = current?.metadata;
    if (current == null ||
        metadata == null ||
        current.status != CloudWorkTmdbStatus.matched) {
      throw StateError('该网盘作品尚未完成 TMDB 刮削');
    }
    final startedAt = DateTime.now();
    final previousPath = _overridePath(
      metadata.imageOverride,
      kind: kind,
      seasonNumber: seasonNumber,
      episodeNumber: episodeNumber,
    );
    TmdbImageSelectionLogger.write(
      scope: 'cloud',
      phase: 'clear_start',
      target: _targetFor(seasonNumber, episodeNumber),
      kind: kind,
      identity: work.workKey,
      tmdbId: metadata.id,
      seasonNumber: seasonNumber,
      episodeNumber: episodeNumber,
      previousPath: previousPath,
    );
    final override = switch (kind) {
      TmdbImageKind.poster when seasonNumber != null =>
        metadata.imageOverride.clearSeasonPoster(seasonNumber),
      TmdbImageKind.poster => metadata.imageOverride.clearPoster(),
      TmdbImageKind.backdrop => metadata.imageOverride.clearBackdrop(),
      TmdbImageKind.still when seasonNumber != null && episodeNumber != null =>
        metadata.imageOverride.clearEpisodeStill(seasonNumber, episodeNumber),
      TmdbImageKind.still => throw ArgumentError('清除单集剧照时必须提供季度号和集数'),
    };
    final updated =
        current.withMetadata(metadata.copyWith(imageOverride: override));
    try {
      await _repository.patchRecords({work.workKey: updated},
          originals: {work.workKey: current});
      _records[work.workKey] = updated;
      _markRecordsChanged();
      notifyListeners();
      final syncedCount = await CloudWorkTmdbService.syncMatchedRecordToIndex(
        indexRepository: _indexRepository,
        work: work,
        record: updated,
        imageEdit: (kind: kind, seasonNumber: seasonNumber),
      );
      final readBack = await _repository.get(work.workKey);
      TmdbImageSelectionLogger.write(
        scope: 'cloud',
        phase: 'clear_success',
        target: _targetFor(seasonNumber, episodeNumber),
        kind: kind,
        identity: work.workKey,
        tmdbId: metadata.id,
        seasonNumber: seasonNumber,
        episodeNumber: episodeNumber,
        previousPath: previousPath,
        repositoryReadBack: _overridePath(
          readBack?.metadata?.imageOverride,
          kind: kind,
          seasonNumber: seasonNumber,
          episodeNumber: episodeNumber,
        ),
        indexSynced: syncedCount > 0,
        elapsedMs: DateTime.now().difference(startedAt).inMilliseconds,
        result: syncedCount > 0 ? 'success' : 'partial',
      );
      return updated;
    } catch (error, stackTrace) {
      TmdbImageSelectionLogger.write(
        scope: 'cloud',
        phase: 'clear_failed',
        target: _targetFor(seasonNumber, episodeNumber),
        kind: kind,
        identity: work.workKey,
        tmdbId: metadata.id,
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

  Future<CloudWorkTmdbOutcome> scrape(
    CloudWorkIdentity work, {
    TmdbScrapeOptions? options,
  }) async {
    if (_records[work.workKey]?.protectedFromAutoMatch == true) {
      return const CloudWorkTmdbOutcome(candidates: [], skipped: true);
    }
    final apiKey = _requiredApiKey();
    return _tracked(work, () async {
      final service = await _serviceFor(apiKey);
      final outcome = await service.match(
        work,
        record: _records[work.workKey],
        options: options ?? _optionsProvider(),
      );
      await _refreshRecord(work.workKey);
      return outcome;
    });
  }

  Future<List<TmdbMetadata>> rematch(
    CloudWorkIdentity work, {
    TmdbScrapeOptions? options,
  }) async {
    final apiKey = _requiredApiKey();
    return _tracked(work, () async {
      final service = await _serviceFor(apiKey);
      return service.searchCandidates(
        work,
        record: _records[work.workKey],
        options: options ?? _optionsProvider(),
      );
    });
  }

  Future<TmdbRankedResult> searchPrepared(
    CloudWorkIdentity work,
    CloudResourceTmdbSearchRequest request, {
    int? seasonNumber,
  }) async {
    final apiKey = _requiredApiKey();
    return _tracked(work, () async {
      final service = await _serviceFor(apiKey);
      return service.searchPrepared(work, request);
    }, seasonNumber: seasonNumber);
  }

  Future<CloudWorkTmdbSelectionOutcome> selectPrepared(
    CloudWorkIdentity work,
    TmdbRankedCandidate candidate, {
    required TmdbScrapeOptions options,
    int? seasonNumber,
  }) {
    if (seasonNumber != null) {
      final apiKey = _requiredApiKey();
      return _tracked(work, () async {
        final service = await _serviceFor(apiKey);
        final outcome = await service.selectSeason(work, candidate.metadata,
            seasonNumber: seasonNumber, options: options);
        await _refreshRecord(work.workKey);
        notifyListeners();
        return outcome;
      }, seasonNumber: seasonNumber);
    }
    return selectCandidate(work, candidate.metadata, options: options);
  }

  Future<CloudWorkTmdbSelectionOutcome> selectFiles(
    CloudWorkSelection selection,
    TmdbMetadata candidate, {
    required TmdbScrapeOptions options,
    required bool Function() isCurrent,
    bool alreadyMapped = false,
  }) {
    final apiKey = _requiredApiKey();
    final work = selection.forCandidate(candidate);
    return _tracked(work, () async {
      final service = await _serviceFor(apiKey);
      final outcome = await service.selectFiles(
        selection,
        candidate,
        isCurrent: isCurrent,
        alreadyMapped: alreadyMapped,
        options: options,
      );
      if (isCurrent()) {
        _records[work.workKey] = outcome.record;
        _markRecordsChanged();
        notifyListeners();
      }
      return outcome;
    });
  }

  Future<CloudWorkTmdbSelectionOutcome> selectCandidate(
    CloudWorkIdentity work,
    TmdbMetadata candidate, {
    TmdbScrapeOptions? options,
  }) async {
    final apiKey = _requiredApiKey();
    return _tracked(work, () async {
      final service = await _serviceFor(apiKey);
      final outcome = await service.select(
        work,
        candidate,
        existingSeasons:
            work.seasons.map((season) => season.seasonNumber).nonNulls.toSet(),
        options: options ?? _optionsProvider(),
      );
      _records[work.workKey] = outcome.record;
      _markRecordsChanged();
      notifyListeners();
      return outcome;
    });
  }

  Future<List<CloudWorkTmdbRecord>> _migrateLegacyRecords(
    String sourceId,
    Iterable<CloudWorkIdentity> works,
  ) async {
    if (works.every((work) => _records.containsKey(work.workKey))) return [];
    final legacy = await _legacyRepository.getBySource(sourceId);
    final migrations = <CloudWorkTmdbRecord>[];
    final roots = <String, int>{};
    for (final work in works) {
      final path = _normalizePath(work.root.remotePath);
      roots[path] = (roots[path] ?? 0) + 1;
    }
    for (final work in works) {
      if (_records.containsKey(work.workKey) ||
          work.workKey.startsWith('$sourceId|work|bound-')) {
        continue;
      }
      final rootPath = _normalizePath(work.root.remotePath);
      final files = {
        for (final entry in [
          ...work.standaloneVideos,
          for (final season in work.seasons)
            for (final episode in season.episodes) episode.entry,
        ])
          (_normalizePath(entry.remotePath), entry.id),
      };
      final scoped = legacy.where((record) {
        final path = _normalizePath(record.remotePath);
        if (record.resourceKind == CloudResourceKind.directory) {
          return roots[rootPath] == 1 &&
              !work.usesAbsoluteNumbers &&
              (path == rootPath ||
                  work.seasons.expand((season) => season.remoteDirectories).any(
                      (directory) =>
                          _normalizePath(directory.remotePath) == path));
        }
        // 旧单文件记录不能凭所在目录升级成其他分集的整剧绑定。
        if (!files.contains((path, record.remoteId)) ||
            (files.length > 1 && record.mediaType == TmdbMediaType.movie)) {
          return false;
        }
        return !work.usesAbsoluteNumbers ||
            (record.mediaType == TmdbMediaType.tv &&
                work.titleCandidates
                    .map(_normalizeTitle)
                    .contains(_normalizeTitle(record.title)));
      }).toList(growable: false);
      if (scoped.isEmpty) continue;
      final matched = scoped
          .where(
            (record) =>
                record.status == CloudResourceTmdbStatus.matched &&
                record.tmdbId != null,
          )
          .toList(growable: false);
      final ids = matched.map((record) => record.tmdbId!).toSet();
      final customTitle = scoped
          .map((record) => record.customTitle?.trim())
          .whereType<String>()
          .where((value) => value.isNotEmpty)
          .firstOrNull;
      final checkedAt = scoped
          .map((record) => record.checkedAt)
          .reduce((first, second) => first.isAfter(second) ? first : second);
      if (ids.length > 1) {
        migrations.add(
          CloudWorkTmdbRecord.conflict(
            sourceId: work.sourceId,
            workKey: work.workKey,
            workRootId: work.root.id,
            workRootPath: work.root.remotePath,
            remoteName: work.remoteName,
            checkedAt: checkedAt,
            scrapeTitleOverride: customTitle,
          ),
        );
      } else if (ids.length == 1) {
        final anchor = matched.firstWhere(
          (record) => record.tmdbId == ids.single,
        );
        final seasonsByNumber = <int, TmdbSeasonMetadata>{
          for (final record in matched)
            for (final season in record.seasons) season.seasonNumber: season,
        };
        final seasons = seasonsByNumber.values.toList(growable: false)
          ..sort(
            (first, second) =>
                first.seasonNumber.compareTo(second.seasonNumber),
          );
        migrations.add(
          CloudWorkTmdbRecord.matched(
            sourceId: work.sourceId,
            workKey: work.workKey,
            workRootId: work.root.id,
            workRootPath: work.root.remotePath,
            remoteName: work.remoteName,
            checkedAt: checkedAt,
            scrapeTitleOverride: customTitle,
            posterCachePath: anchor.posterCachePath,
            metadata: _metadataFromLegacy(
              anchor,
              work.displayTitle,
              seasons,
            ),
          ),
        );
      } else if (customTitle != null) {
        migrations.add(
          CloudWorkTmdbRecord.unchecked(
            sourceId: work.sourceId,
            workKey: work.workKey,
            workRootId: work.root.id,
            workRootPath: work.root.remotePath,
            remoteName: work.remoteName,
            checkedAt: checkedAt,
            scrapeTitleOverride: customTitle,
          ),
        );
      }
    }
    return migrations;
  }

  TmdbMetadata _metadataFromLegacy(
    CloudResourceTmdbRecord record,
    String fallbackTitle,
    List<TmdbSeasonMetadata> seasons,
  ) {
    return TmdbMetadata(
      id: record.tmdbId!,
      mediaType: record.mediaType ?? TmdbMediaType.tv,
      title: record.title?.trim().isNotEmpty == true
          ? record.title!.trim()
          : fallbackTitle,
      originalTitle: record.originalTitle,
      originalLanguage: record.originalLanguage,
      aliases: record.aliases,
      episodeGroups: record.episodeGroups,
      genres: record.genres,
      overview: record.overview,
      releaseDate: record.releaseDate,
      rating: record.rating,
      posterUrl: record.posterUrl,
      backdropUrl: record.backdropUrl,
      imageOverride: record.imageOverride,
      language: 'zh-CN',
      matchedAt: record.checkedAt,
      matchConfidence: 1,
      seasons: seasons,
    );
  }

  Future<void> _autoScrape(
    CloudWorkIdentity work,
    String apiKey,
    int generation,
  ) async {
    final previous = _records[work.workKey];
    _scrapingWorkKeys.add(work.workKey);
    if (generation == _generation) notifyListeners();
    try {
      final service = await _serviceFor(apiKey);
      await service.match(
        work,
        record: _records[work.workKey],
        options: _optionsProvider(),
        isCurrent: () => generation == _generation,
      );
      if (generation == _generation) await _refreshRecord(work.workKey);
    } on TmdbAutomaticMatchCancelled {
      // 过期任务或人工修正已接管，不写失败记录。
    } on Object {
      if (generation != _generation) return;
      if (previous?.protectedFromAutoMatch == true) {
        await _refreshRecord(work.workKey);
        return;
      }
      final failed = CloudWorkTmdbRecord.failed(
        sourceId: work.sourceId,
        workKey: work.workKey,
        workRootId: work.root.id,
        workRootPath: work.root.remotePath,
        remoteName: work.remoteName,
        checkedAt: _now(),
        scrapeTitleOverride: _records[work.workKey]?.scrapeTitleOverride,
      );
      try {
        await _repository.update(work.workKey, (current) {
          if (generation != _generation ||
              jsonEncode(current?.toJson()) != jsonEncode(previous?.toJson())) {
            throw const TmdbAutomaticMatchCancelled();
          }
          return failed;
        });
      } on TmdbAutomaticMatchCancelled {
        if (generation == _generation) await _refreshRecord(work.workKey);
        return;
      }
      if (generation == _generation) {
        _records[work.workKey] = failed;
        _markRecordsChanged();
      }
    } finally {
      _scrapingWorkKeys.remove(work.workKey);
      if (generation == _generation) {
        _completedCount++;
        notifyListeners();
      }
    }
  }

  Future<T> _tracked<T>(
    CloudWorkIdentity work,
    Future<T> Function() operation, {
    int? seasonNumber,
  }) async {
    final key = seasonNumber == null
        ? work.workKey
        : '${work.workKey}|season:$seasonNumber';
    if (_scrapingWorkKeys.contains(key) ||
        _scrapingWorkKeys.contains(work.workKey) ||
        (seasonNumber == null &&
            _scrapingWorkKeys.any(
              (key) => key.startsWith('${work.workKey}|season:'),
            ))) {
      throw StateError('该作品正在刮削，请稍后重试');
    }
    _scrapingWorkKeys.add(key);
    _manualScrapingKeys.add(key);
    notifyListeners();
    try {
      return await operation();
    } finally {
      _scrapingWorkKeys.remove(key);
      _manualScrapingKeys.remove(key);
      notifyListeners();
    }
  }

  Future<void> _refreshRecord(String workKey) async {
    final record = await _repository.get(workKey);
    if (record != null) {
      _records[workKey] = record;
      _markRecordsChanged();
    }
  }

  void _markRecordsChanged() {
    _recordsRevision++;
  }

  String _requiredApiKey() {
    final apiKey = _apiKeyProvider().trim();
    if (apiKey.isEmpty) throw StateError('请先在设置中填写 TMDB API Key');
    return apiKey;
  }

  Future<CloudWorkTmdbService> _serviceFor(String apiKey) async {
    if (_service == null || _serviceApiKey != apiKey) {
      _service = Future<CloudWorkTmdbService>.sync(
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

  String _normalizePath(String value) {
    var path = value.trim().replaceAll('\\', '/');
    path = path.replaceAll(RegExp(r'/+'), '/');
    if (path.isEmpty) return '/';
    if (!path.startsWith('/')) path = '/$path';
    if (path.length > 1 && path.endsWith('/')) {
      path = path.substring(0, path.length - 1);
    }
    return path;
  }
}

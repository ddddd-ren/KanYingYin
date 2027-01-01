part of '../cloud_resources_controller.dart';

/// 自动整理：按 TMDB 规则批量整理当前来源。
mixin _CloudAutoOrganizeMixin
    on _CloudResourcesControllerBase, _CloudFilterTagsMixin {
  /// 作品与零散文件分别入队。已匹配的作品不能在过滤后退回逐文件刮削。
  ({List<CloudWorkIdentity> works, List<CloudFileEntry> entries, int skipped})
      get pendingScrapeBatch {
    final protected = _protectedTargets();
    final workKeys = _workTmdbCoordinator == null
        ? <String>{}
        : collection.groups.expand((group) => group.workKeys).toSet();
    final works = <CloudWorkIdentity>[];
    final files = <CloudFileEntry>[];
    var skipped = 0;
    for (final work in _works) {
      if (!workKeys.remove(work.workKey)) continue;
      if (protected.works.contains(work.workKey)) {
        skipped++;
      } else {
        works.add(work);
      }
    }
    for (final file in tmdbEntriesForSelectedSource) {
      final item = _indexedItemFor(file);
      if (_workTmdbCoordinator != null && item?.workKey?.isNotEmpty == true) {
        continue;
      }
      final key = item == null
          ? tmdbTargetFor(file).stableKey
          : _resourceKeyForItem(item);
      if (protected.files.contains(key)) {
        skipped++;
      } else {
        files.add(file);
      }
    }
    return (works: works, entries: files, skipped: skipped);
  }

  Future<CloudWorkTmdbOutcome> scrapeBatchWork(CloudWorkIdentity work) {
    final coordinator = _workTmdbCoordinator;
    if (coordinator == null || selectedSource?.id != work.sourceId) {
      throw StateError('网盘来源已变化');
    }
    return coordinator.scrape(work);
  }

  _ProtectedCloudTargets _protectedTargets({
    Iterable<CloudResourceTmdbRecord> stored = const [],
    Iterable<CloudWorkTmdbRecord> storedWorks = const [],
    Iterable<CloudMediaIndexItem> indexed = const [],
  }) {
    final result = _ProtectedCloudTargets();
    for (final record in storedWorks.followedBy(workTmdbRecords.values)) {
      if (record.sourceId != selectedSource?.id ||
          !record.protectedFromAutoMatch) {
        continue;
      }
      result.works.add(record.workKey);
      result.directories.add(_normalizeCloudPath(record.workRootPath));
      result.protectParents(record.workRootPath);
    }
    for (final record in stored.followedBy(tmdbRecords.values)) {
      if (record.sourceId != selectedSource?.id ||
          !record.protectedFromAutoMatch) {
        continue;
      }
      if (record.resourceKind == CloudResourceKind.directory) {
        result.directories.add(_normalizeCloudPath(record.remotePath));
      } else {
        result.files.add(record.stableKey);
      }
      result.protectParents(record.remotePath);
    }
    for (final item in indexed.followedBy(_indexedItems.values)) {
      if (item.sourceId != selectedSource?.id) continue;
      final key = _resourceKeyForItem(item);
      if (!item.hasSavedMatch &&
          !result.files.contains(key) &&
          !result.works.contains(item.workKey)) {
        continue;
      }
      if (item.workKey case final workKey?) result.works.add(workKey);
      result.files.add(key);
      result.protectParents(item.remotePath);
    }
    return result;
  }

  Future<CloudResourceAutoOrganizeSummary> autoOrganizeSelectedSource({
    void Function(CloudResourceAutoOrganizeProgress progress)? onProgress,
  }) async {
    final source = selectedSource;
    final coordinator = _tmdbCoordinator;
    if (source == null || coordinator == null) {
      throw StateError('当前没有可整理的网盘来源');
    }
    if (!coordinator.hasApiKey) {
      throw StateError('请先在设置中填写 TMDB API Key');
    }
    if (coordinator.isScraping || _workTmdbCoordinator?.isScraping == true) {
      throw StateError('当前目录正在刮削，请稍后再试');
    }
    if (autoOrganizing) throw StateError('自动整理正在进行');

    final generation = _generation;
    void checkSource() {
      if (!_isCurrent(generation) || selectedSource?.id != source.id) {
        throw StateError('网盘来源已变化，已停止整理');
      }
    }

    final client = _providerRegistry.createClient(source, _credentialStore);
    autoOrganizing = true;
    _notify();
    try {
      final discovery = await _autoOrganizer.discover(
        source: source,
        client: client,
        onProgress: (scannedDirectories, discoveredCandidates) {
          onProgress?.call(
            CloudResourceAutoOrganizeProgress(
              phase: CloudResourceAutoOrganizePhase.scanning,
              scannedDirectories: scannedDirectories,
              discoveredTargets: discoveredCandidates,
              completedTargets: 0,
              totalTargets: 0,
            ),
          );
        },
      );
      checkSource();
      final protected = _protectedTargets(
        stored: await coordinator.storedForSource(source.id),
        storedWorks:
            await _workTmdbRepository?.getBySource(source.id) ?? const [],
        indexed: await _mediaIndexRepository.getBySource(source.id),
      );
      checkSource();
      final targets = <CloudResourceTmdbTarget>[];
      var matched = 0;
      var skipped = 0;
      final now = DateTime.now();
      for (final target in discovery.candidates) {
        checkSource();
        if (protected.contains(target) ||
            coordinator.records[target.stableKey]?.protectedFromAutoMatch ==
                true ||
            coordinator.scrapingKeys.contains(target.stableKey)) {
          skipped++;
          continue;
        }
        try {
          final application = await coordinator.applySeriesRule(target);
          if (application != null) {
            matched++;
            continue;
          }
        } on Object {
          // 规则读取失败时继续使用原有 TMDB 整理流程。
        }
        final record = coordinator.records[target.stableKey];
        final sameName = record?.displayName == target.displayName;
        final recentlyUnmatched =
            record?.status == CloudResourceTmdbStatus.unmatched &&
                record!.checkedAt
                    .add(CloudResourceTmdbCoordinator.unmatchedRetryInterval)
                    .isAfter(now);
        if ((sameName && recentlyUnmatched) ||
            record?.protectedFromAutoMatch == true ||
            coordinator.scrapingKeys.contains(target.stableKey)) {
          skipped++;
        } else {
          targets.add(target);
        }
      }

      var completed = matched;
      var pending = 0;
      var noResult = 0;
      var failed = discovery.failedDirectories;
      final totalTargets = matched + targets.length;
      onProgress?.call(
        CloudResourceAutoOrganizeProgress(
          phase: CloudResourceAutoOrganizePhase.scraping,
          scannedDirectories: discovery.scannedDirectories,
          discoveredTargets: discovery.candidates.length,
          completedTargets: completed,
          totalTargets: totalTargets,
        ),
      );
      for (final target in targets) {
        checkSource();
        try {
          if (coordinator.records[target.stableKey]?.protectedFromAutoMatch ==
              true) {
            skipped++;
            continue;
          }
          final outcome = await coordinator.scrape(target);
          if (outcome.skipped) {
            skipped++;
          } else if (outcome.selected != null) {
            matched++;
          } else if (outcome.candidates.isNotEmpty) {
            pending++;
          } else {
            noResult++;
          }
        } on Object {
          failed++;
        } finally {
          completed++;
          onProgress?.call(
            CloudResourceAutoOrganizeProgress(
              phase: CloudResourceAutoOrganizePhase.scraping,
              scannedDirectories: discovery.scannedDirectories,
              discoveredTargets: discovery.candidates.length,
              completedTargets: completed,
              totalTargets: totalTargets,
            ),
          );
        }
      }
      return CloudResourceAutoOrganizeSummary(
        matched: matched,
        pending: pending,
        noResult: noResult,
        failed: failed,
        skipped: skipped,
      );
    } finally {
      try {
        await client.close();
      } finally {
        autoOrganizing = false;
        _notify();
      }
    }
  }
}

class _ProtectedCloudTargets {
  final works = <String>{};
  final files = <String>{};
  final directories = <String>{};

  // 目录级刮削会作用于整棵子树，不能覆盖其中已确认的文件。
  void protectParents(String raw) {
    final path = _normalizeCloudPath(raw);
    for (var end = path.lastIndexOf('/');
        end > 0;
        end = path.lastIndexOf('/', end - 1)) {
      if (!directories.add(path.substring(0, end))) break;
    }
  }

  bool contains(CloudResourceTmdbTarget target) =>
      target.resourceKind == CloudResourceKind.directory
          ? directories.contains(_normalizeCloudPath(target.remote.path))
          : files.contains(target.stableKey);
}

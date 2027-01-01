part of '../cloud_resources_controller.dart';

/// 条目级 TMDB：单视频刮削入口与索引详情查询。
mixin _CloudTmdbEntryMixin on _CloudResourcesControllerBase {
  CloudRemoteRef? subtitleFor(CloudFileEntry video) =>
      _indexedItemFor(video)?.subtitleRefs.firstOrNull;

  bool hasSubtitle(CloudFileEntry video) =>
      _indexedItemFor(video)?.subtitleRefs.isNotEmpty == true;

  @override
  CloudResourceTmdbTarget tmdbTargetFor(CloudFileEntry entry) {
    final source = selectedSource;
    if (source == null) throw StateError('尚未选择网盘来源');
    final key = cloudResourceTmdbKey(
      sourceId: source.id,
      remoteId: entry.id,
      remotePath: entry.remotePath,
    );
    return _tmdbFacade.targetFor(
      source: source,
      entry: entry,
      record: tmdbRecords[key],
      indexed: _indexedItemFor(entry),
    );
  }

  CloudResourceTmdbRecord? tmdbRecordFor(CloudFileEntry entry) {
    return tmdbRecords[tmdbTargetFor(entry).stableKey];
  }

  TmdbMatchDraft tmdbDraftFor(CloudFileEntry entry) {
    return _tmdbFacade.draftFor(
      entry: entry,
      record: tmdbRecordFor(entry),
      indexed: _indexedItemFor(entry),
    );
  }

  CloudMediaIndexItem detailsFor(CloudFileEntry video) {
    final item = _indexedItemFor(video);
    if (item == null) throw StateError('找不到媒体索引详情');
    final root = workTmdbRecords[item.workKey];
    final metadata = root?.metadata;
    final id = item.tmdbId;
    if (metadata != null &&
        id != null &&
        !CloudEpisodeBinding.sameWork(item, metadata)) {
      final exact = tmdbRecords[_resourceKeyForItem(item)];
      final file = exact?.status == CloudResourceTmdbStatus.matched
          ? exact?.toMetadata(matchConfidence: exact.verifiedConfidence ?? 0)
          : null;
      if (file != null && CloudEpisodeBinding.sameWork(item, file)) {
        return CloudEpisodeBinding.withMetadata(
            item, file, exact?.posterCachePath);
      }
      // 旧索引只写入了新 ID 和地址，缓存路径可能仍指向正剧。
      final ambiguous = id == metadata.id;
      return item.replaceTmdb(
        tmdbId: id,
        tmdbTitle:
            ambiguous ? item.remoteName : item.tmdbTitle ?? item.seriesName,
        tmdbOriginalTitle: ambiguous ? null : item.tmdbOriginalTitle,
        tmdbOverview: ambiguous ? null : item.tmdbOverview,
        tmdbRating: ambiguous ? null : item.tmdbRating,
        tmdbPosterUrl: ambiguous ? null : item.tmdbPosterUrl,
        tmdbBackdropUrl: ambiguous ? null : item.tmdbBackdropUrl,
        tmdbGenres: ambiguous ? const [] : item.tmdbGenres,
      );
    }
    return item;
  }

  Future<CloudResourceTmdbSearchOutcome> searchTmdb(
    CloudFileEntry entry,
    CloudResourceTmdbSearchRequest request,
  ) {
    final coordinator = _tmdbCoordinator;
    if (coordinator == null) throw StateError('TMDB 刮削服务不可用');
    return coordinator.searchPrepared(tmdbTargetFor(entry), request);
  }

  Future<CloudResourceTmdbSelectionOutcome> applyTmdbCandidate(
    CloudFileEntry entry,
    TmdbRankedCandidate candidate, {
    required TmdbScrapeOptions options,
  }) async {
    final coordinator = _tmdbCoordinator;
    if (coordinator == null) throw StateError('TMDB 刮削服务不可用');
    final generation = _generation;
    final target = tmdbTargetFor(entry);
    final outcome = await coordinator.selectPrepared(
      target,
      candidate,
      options: options,
      propagationCandidates: _tmdbPropagationCandidates(),
    );
    if (outcome.indexSynced) {
      await _reloadAfterTmdbEdit(target.sourceId, generation);
    }
    return outcome;
  }

  Future<CloudResourceTmdbOutcome> scrapeTmdb(
    CloudFileEntry entry, {
    TmdbScrapeOptions? options,
  }) {
    final coordinator = _tmdbCoordinator;
    if (coordinator == null) throw StateError('TMDB 刮削服务不可用');
    if (_indexedItemFor(entry)?.hasSavedMatch == true) {
      return Future.value(
          const CloudResourceTmdbOutcome(candidates: [], skipped: true));
    }
    return coordinator.scrapeWithPropagation(
      tmdbTargetFor(entry),
      options: options,
      propagationCandidates: _tmdbPropagationCandidates(),
    );
  }

  Future<CloudResourceTmdbOutcome> rematchTmdb(
    CloudFileEntry entry, {
    TmdbScrapeOptions? options,
  }) {
    final coordinator = _tmdbCoordinator;
    if (coordinator == null) throw StateError('TMDB 刮削服务不可用');
    return coordinator.rematch(tmdbTargetFor(entry), options: options);
  }

  Future<CloudResourceTmdbRecord> selectTmdbCandidate(
    CloudFileEntry entry,
    TmdbMetadata candidate, {
    TmdbScrapeOptions? options,
  }) async {
    final coordinator = _tmdbCoordinator;
    if (coordinator == null) throw StateError('TMDB 刮削服务不可用');
    final generation = _generation;
    final target = tmdbTargetFor(entry);
    final record = await coordinator.select(
      target,
      candidate,
      options: options,
      propagationCandidates: _tmdbPropagationCandidates(),
    );
    await _reloadAfterTmdbEdit(target.sourceId, generation);
    return record;
  }

  Future<CloudResourceTmdbRecord> saveCustomTitle(
    CloudFileEntry entry,
    String title,
  ) {
    final coordinator = _tmdbCoordinator;
    if (coordinator == null) throw StateError('TMDB 元数据服务不可用');
    return coordinator.saveCustomTitle(tmdbTargetFor(entry), title);
  }

  Future<CloudResourceTmdbRecord> clearCustomTitle(CloudFileEntry entry) {
    final coordinator = _tmdbCoordinator;
    if (coordinator == null) throw StateError('TMDB 元数据服务不可用');
    return coordinator.clearCustomTitle(tmdbTargetFor(entry));
  }

  @override
  CloudMediaIndexItem? _indexedItemFor(CloudFileEntry entry) {
    final source = selectedSource;
    if (source == null) return null;
    return _indexedItems[cloudResourceTmdbKey(
      sourceId: source.id,
      remoteId: entry.id,
      remotePath: entry.remotePath,
    )];
  }

  List<CloudResourceTmdbTarget> _tmdbPropagationCandidates() {
    return entries
        .where(
          (entry) =>
              !entry.isDirectory && LocalVideoFileTypes.isVideoPath(entry.name),
        )
        .map(tmdbTargetFor)
        .toList(growable: false);
  }
}

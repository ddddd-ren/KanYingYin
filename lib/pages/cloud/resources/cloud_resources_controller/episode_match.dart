part of '../cloud_resources_controller.dart';

/// 剧集手动匹配：手动集数匹配与保存。
mixin _CloudEpisodeMatchMixin on _CloudResourcesControllerBase {
  Future<List<ManualEpisodeMatchItem>> manualEpisodeItemsForGroup(
    CloudResourceMediaGroup group,
  ) async =>
      (await _manualEpisodeSnapshot(group)).items;

  Future<CloudEpisodeMatchSnapshot> _manualEpisodeSnapshot(
    CloudResourceMediaGroup group, {
    bool includeSiblings = false,
  }) async {
    final source = selectedSource;
    if (source == null) throw StateError('尚未选择网盘来源');
    final resourceIds =
        group.videos.map((video) => video.id).toSet().toList(growable: false);
    if (resourceIds.isEmpty) throw StateError('当前分组没有可匹配的视频');
    final snapshot = await _episodeMatchService.loadSnapshot(
      sourceId: source.id,
      resourceIds: resourceIds,
      expectedSeriesName: group.seriesName,
      selectedSeasonNumber: group.seasonNumber,
      includeSiblings: includeSiblings,
    );
    final paths = {
      for (final item in snapshot.items) item.resourceId: item.originalPath
    };
    if (selectedSource?.id != source.id ||
        group.videos.any((file) => paths[file.id] != file.remotePath)) {
      throw StateError('网盘文件已变化，请刷新后再匹配');
    }
    return snapshot;
  }

  Future<ManualEpisodeMatchController> manualEpisodeMatchControllerForGroup({
    required CloudResourceMediaGroup group,
    required TmdbMetadata selectedSeries,
  }) async =>
      (await manualEpisodeMatchSessionForGroup(
        group: group,
        selectedSeries: selectedSeries,
      ))
          .controller;

  Future<
      ({
        ManualEpisodeMatchController controller,
        CloudEpisodeMatchSnapshot snapshot,
      })> manualEpisodeMatchSessionForGroup({
    required CloudResourceMediaGroup group,
    required TmdbMetadata selectedSeries,
  }) async {
    final apiKey = _tmdbApiKeyProvider.read().trim();
    if (apiKey.isEmpty) {
      throw StateError('请先在设置中填写 TMDB API Key');
    }
    if (selectedSeries.mediaType != TmdbMediaType.tv) {
      throw StateError('剧集匹配只支持 TMDB 电视剧');
    }
    final context = _tmdbClientContextRegistry.contextFor(apiKey);
    final client = context.client;
    if (client is! ITmdbClientCapabilities) {
      throw StateError('当前 TMDB 客户端不支持季度详情');
    }
    final capabilities = client as ITmdbClientCapabilities;
    final engine = TmdbScrapeEngine(client: client, cache: context.cache);
    final snapshot = await _manualEpisodeSnapshot(group, includeSiblings: true);
    final controller = ManualEpisodeMatchController(
      selectedSeries: selectedSeries,
      items: snapshot.items,
      requestedIds: group.videos.map((video) => video.id).toSet(),
      loadDetails: (id, mediaType, language) async {
        final details = await engine.details(id, mediaType, language: language);
        final seasonNumber = group.pendingSectionFor(details)?.seasonNumber ??
            group.seasonNumber;
        return engine.hydrateSeasons(
          details,
          seasonNumbers:
              seasonNumber == null ? const <int>[] : <int>[seasonNumber],
          language: language,
        );
      },
      loadSeason: (id, seasonNumber, language) => capabilities.seasonDetails(
        id,
        seasonNumber,
        language: language,
      ),
    );
    return (controller: controller, snapshot: snapshot);
  }

  Future<CloudEpisodeMatchSaveOutcome> saveManualEpisodeAssignments({
    required CloudResourceMediaGroup group,
    required List<ManualEpisodeAssignment> assignments,
    required TmdbMetadata metadata,
    required int selectedSeasonNumber,
    CloudEpisodeMatchSnapshot? snapshot,
    bool confirmWorkChange = false,
    Set<String> automaticIds = const {},
    Set<String> excludedIds = const {},
    bool onlyCurrent = false,
  }) async {
    final source = selectedSource;
    if (source == null) throw StateError('尚未选择网盘来源');
    var outcome = await _episodeMatchService.save(
      sourceId: source.id,
      resourceIds: group.videos.map((video) => video.id).toSet(),
      assignments: assignments,
      metadata: metadata,
      selectedSeasonNumber: selectedSeasonNumber,
      snapshot: snapshot,
      confirmWorkChange: confirmWorkChange,
      automaticIds: automaticIds,
      excludedIds: excludedIds,
      onlyCurrent: onlyCurrent,
      workRepository: _workTmdbRepository ?? _workTmdbCoordinator?.repository,
    );
    if (selectedSource?.id != source.id) return outcome;
    if (outcome.workPersisted) {
      Future<void> refresh() async {
        if (_disposed || selectedSource?.id != source.id) return;
        final generation = _generation;
        await _workTmdbCoordinator?.refreshStoredRecords(source.id);
        if (!_isCurrent(generation)) return;
        await _loadSnapshot(source, generation);
        if (!_isCurrent(generation)) return;
        _invalidateCollection();
        _notify();
      }

      final undo = outcome.undoAutomatic;
      var synced = true;
      try {
        await refresh();
      } on Object {
        synced = false;
      }
      return CloudEpisodeMatchSaveOutcome(
        rulesSaved: outcome.rulesSaved,
        indexSynced: outcome.indexSynced,
        workSynced: synced,
        workPersisted: true,
        undoAutomatic: undo == null
            ? null
            : () async {
                await undo();
                await refresh();
              },
      );
    }

    final mapped = {
      for (final assignment in assignments)
        if (assignment.mode == ManualEpisodeAssignmentMode.mapped)
          assignment.resourceId,
    };
    final workCoordinator = _workTmdbCoordinator;
    final changed = {
      for (final assignment in assignments)
        if (snapshot?.workChanges(metadata, [assignment]).isNotEmpty == true)
          assignment.resourceId,
    };
    final remaining = <String>{
      ...mapped,
      for (final assignment in assignments)
        if (assignment.mode == ManualEpisodeAssignmentMode.keepOriginal &&
            changed.contains(assignment.resourceId))
          assignment.resourceId,
    };
    void markWorkSyncFailed() {
      outcome = CloudEpisodeMatchSaveOutcome(
        rulesSaved: outcome.rulesSaved,
        indexSynced: outcome.indexSynced,
        workSynced: false,
        undoAutomatic: outcome.undoAutomatic,
      );
    }

    // 卡片可能合并多个原始目录。只有整部作品的文件全部被明确选中时，才允许整部同步。
    try {
      if (outcome.indexSynced && workCoordinator != null) {
        for (final work in _works) {
          if (selectedSource?.id != source.id) return outcome;
          if (work.sourceId != source.id ||
              !group.workKeys.contains(work.workKey)) {
            continue;
          }
          final ids = {
            for (final season in work.seasons)
              for (final episode in season.episodes) episode.entry.id,
            for (final video in work.standaloneVideos) video.id,
            for (final file in _indexedItems.values)
              if (file.workKey == work.workKey) file.remoteId,
          };
          if (ids.isEmpty ||
              !mapped.containsAll(ids) ||
              ids.any(changed.contains)) {
            continue;
          }
          final existing =
              workCoordinator.recordsByWorkKey[work.workKey]?.metadata;
          if (existing != null &&
              (existing.id != metadata.id ||
                  existing.mediaType != metadata.mediaType)) {
            continue;
          }
          final result = await workCoordinator.selectCandidate(
            _workForManualEpisodeSelection(
              work,
              assignments: assignments,
              selectedSeasonNumber: selectedSeasonNumber,
            ),
            metadata,
            options: tmdbScrapeOptions.copyWith(
              mediaTypeMode: TmdbMediaTypeMode.tv,
            ),
          );
          if (!result.indexSynced) markWorkSyncFailed();
          remaining.removeAll(ids);
        }
        if (remaining.isNotEmpty && selectedSource?.id == source.id) {
          await _bindMappedWork(source, group, remaining, metadata);
          // 选中文件写入独立作品时已同时刷新索引和分类快照。
          return outcome;
        }
      } else if (outcome.indexSynced &&
          _tmdbCoordinator != null &&
          group.videos.length == 1 &&
          mapped.contains(group.videos.single.id) &&
          !_works.any((work) => group.workKeys.contains(work.workKey))) {
        await _tmdbCoordinator.select(
          tmdbTargetFor(group.videos.single),
          metadata,
          options: tmdbScrapeOptions.copyWith(
            mediaTypeMode: TmdbMediaTypeMode.tv,
          ),
        );
      }
    } on Object catch (error, stackTrace) {
      markWorkSyncFailed();
      AppLogger().w(
        'CloudResourcesController: 作品元数据同步失败，已保留剧集匹配结果',
        error: error,
        stackTrace: stackTrace,
      );
    }
    if (selectedSource?.id != source.id) return outcome;
    await _loadSnapshot(source, _generation);
    _invalidateCollection();
    _notify();
    return outcome;
  }

  CloudWorkIdentity _workForManualEpisodeSelection(
    CloudWorkIdentity work, {
    required List<ManualEpisodeAssignment> assignments,
    required int selectedSeasonNumber,
  }) {
    if (work.seasons.length != 1) return work;
    final season = work.seasons.single;
    if (season.seasonNumber == selectedSeasonNumber ||
        season.episodes.isEmpty) {
      return work;
    }
    final assignmentsById = <String, ManualEpisodeAssignment>{
      for (final assignment in assignments) assignment.resourceId: assignment,
    };
    final remappedEpisodes = <CloudEpisodeIdentity>[];
    for (final episode in season.episodes) {
      final assignment = assignmentsById[episode.entry.id];
      if (assignment?.mode != ManualEpisodeAssignmentMode.mapped ||
          assignment?.seasonNumber != selectedSeasonNumber ||
          assignment?.episodeNumber == null) {
        return work;
      }
      remappedEpisodes.add(
        CloudEpisodeIdentity(
          entry: episode.entry,
          remoteName: episode.remoteName,
          displayName: episode.displayName,
          seasonNumber: selectedSeasonNumber,
          episodeNumber: assignment!.episodeNumber!,
          releaseTags: episode.releaseTags,
        ),
      );
    }
    return CloudWorkIdentity(
      sourceId: work.sourceId,
      workKey: work.workKey,
      root: work.root,
      remoteName: work.remoteName,
      displayTitle: work.displayTitle,
      titleCandidates: work.titleCandidates,
      seasons: <CloudSeasonIdentity>[
        CloudSeasonIdentity(
          workKey: season.workKey,
          seasonNumber: selectedSeasonNumber,
          displayName: '${work.displayTitle} 第 $selectedSeasonNumber 季',
          remoteDirectories: season.remoteDirectories,
          episodes: remappedEpisodes,
          year: season.year,
        ),
      ],
      standaloneVideos: work.standaloneVideos,
      standaloneReleaseTags: work.standaloneReleaseTags,
    );
  }
}

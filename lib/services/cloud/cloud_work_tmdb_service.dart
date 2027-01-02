import 'dart:convert';
import 'package:kanyingyin/modules/cloud/cloud_media_index_item.dart';
import 'package:kanyingyin/modules/cloud/cloud_media_tree.dart';
import 'package:kanyingyin/modules/cloud/cloud_work_tmdb_record.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/repositories/cloud_media_index_repository.dart';
import 'package:kanyingyin/repositories/cloud_work_tmdb_repository.dart';
import 'package:kanyingyin/services/cloud/cloud_episode_binding.dart';
import 'package:kanyingyin/services/cloud/cloud_poster_cache.dart';
import 'package:kanyingyin/services/cloud/cloud_numbered_episodes.dart';
import 'package:kanyingyin/services/cloud/cloud_resource_tmdb_search.dart';
import 'package:kanyingyin/services/cloud/cloud_tmdb_subject_builder.dart';
import 'package:kanyingyin/services/cloud/cloud_work_selection.dart';
import 'package:kanyingyin/services/tmdb/tmdb_client.dart';
import 'package:kanyingyin/services/tmdb/tmdb_client_capabilities.dart';
import 'package:kanyingyin/services/tmdb/tmdb_episode_section.dart';
import 'package:kanyingyin/services/tmdb/tmdb_matcher.dart';
import 'package:kanyingyin/services/tmdb/tmdb_metadata_merge_policy.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_engine.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_options.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_policy.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_subject.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_cache.dart';

class CloudWorkTmdbOutcome {
  const CloudWorkTmdbOutcome(
      {required this.candidates, this.selected, this.skipped = false});

  final List<TmdbMetadata> candidates;
  final CloudWorkTmdbRecord? selected;
  final bool skipped;
}

class CloudWorkTmdbSelectionOutcome {
  const CloudWorkTmdbSelectionOutcome({
    required this.record,
    required this.updatedIndexItems,
    required this.posterCached,
    required this.indexSynced,
  });

  final CloudWorkTmdbRecord record;
  final int updatedIndexItems;
  final bool posterCached;
  final bool indexSynced;
}

class CloudWorkTmdbIdentityChangeException extends StateError {
  CloudWorkTmdbIdentityChangeException() : super('更换 TMDB 剧目会影响整部剧，请确认整剧更新');
}

class CloudWorkTmdbService {
  CloudWorkTmdbService({
    required CloudWorkTmdbRepository repository,
    required CloudMediaIndexRepository indexRepository,
    required ITmdbClient client,
    CloudPosterCache? posterCache,
    DateTime Function()? now,
    TmdbScrapeEngine? engine,
    TmdbAiIdentify? identify,
    TmdbScrapeCache? cache,
  })  : _repository = repository,
        _indexRepository = indexRepository,
        _client = client,
        _engine = engine ??
            TmdbScrapeEngine(client: client, cache: cache, identify: identify),
        _posterCache = posterCache,
        _now = now ?? DateTime.now;

  final CloudWorkTmdbRepository _repository;
  final CloudMediaIndexRepository _indexRepository;
  final ITmdbClient _client;
  final TmdbScrapeEngine _engine;
  final CloudPosterCache? _posterCache;
  final DateTime Function() _now;

  CloudResourceTmdbSearchRequest requestFor(
    CloudWorkIdentity work,
    CloudWorkTmdbRecord? record, [
    TmdbScrapeOptions options = const TmdbScrapeOptions.defaults(),
  ]) {
    final subject = const CloudTmdbSubjectBuilder().forWork(
      work,
      record: record,
    );
    final plan = const TmdbScrapePolicy().build(subject, options);
    return CloudResourceTmdbSearchRequest(
      queryTitle: plan.queries.firstOrNull ?? work.displayTitle.trim(),
      queryYear: plan.year,
      mediaTypeMode: plan.mediaTypes.length == 1
          ? plan.mediaTypes.single == TmdbMediaType.tv
              ? TmdbMediaTypeMode.tv
              : TmdbMediaTypeMode.movie
          : options.mediaTypeMode,
      options: options,
    );
  }

  Future<List<TmdbMetadata>> searchCandidates(
    CloudWorkIdentity work, {
    CloudWorkTmdbRecord? record,
    TmdbScrapeOptions options = const TmdbScrapeOptions.defaults(),
  }) async {
    final subject = const CloudTmdbSubjectBuilder().forWork(
      work,
      record: record,
    );
    final search = await _engine.search(subject, options);
    return search.ranked.candidates
        .map((candidate) => candidate.metadata)
        .toList(growable: false);
  }

  Future<TmdbRankedResult> searchPrepared(
    CloudWorkIdentity work,
    CloudResourceTmdbSearchRequest request,
  ) async {
    final base = const CloudTmdbSubjectBuilder().forWork(work);
    final subject = TmdbScrapeSubject(
      stableKey: base.stableKey,
      titleCandidates: <String>[request.queryTitle],
      manualSearchTitle: request.queryTitle,
      year: request.queryYear,
      seasonNumbers: base.seasonNumbers,
      episodeNumbers: base.episodeNumbers,
      mediaEvidence: base.mediaEvidence,
    );
    final resolvedOptions = request.options.copyWith(
      mediaTypeMode: request.mediaTypeMode,
    );
    if (request.queryTmdbId case final tmdbId?) {
      final mediaType = request.tmdbIdMediaType;
      if (mediaType == null) {
        throw StateError('按 TMDB ID 搜索时请先选择电影或电视剧 / 综艺');
      }
      return _engine.searchById(
        tmdbId,
        mediaType,
        language: resolvedOptions.language,
      );
    }
    if (request.queryTitle.trim().isEmpty) {
      throw ArgumentError.value(request.queryTitle, 'queryTitle');
    }
    final outcome = await _engine.search(
      subject,
      resolvedOptions,
      minimumScore: request.options.minimumScore,
      minimumLead: request.options.minimumLead,
    );
    return outcome.ranked;
  }

  Future<CloudWorkTmdbOutcome> match(
    CloudWorkIdentity work, {
    CloudWorkTmdbRecord? record,
    bool Function()? isCurrent,
    TmdbScrapeOptions options = const TmdbScrapeOptions.defaults(),
  }) async {
    final existing = record ?? await _repository.get(work.workKey);
    if (existing?.protectedFromAutoMatch == true) {
      return const CloudWorkTmdbOutcome(candidates: [], skipped: true);
    }
    void checkCurrent(CloudWorkTmdbRecord? current) {
      if (isCurrent?.call() == false ||
          jsonEncode(current?.toJson()) != jsonEncode(existing?.toJson())) {
        throw const TmdbAutomaticMatchCancelled();
      }
    }

    final subject = const CloudTmdbSubjectBuilder().forWork(
      work,
      record: existing,
    );
    final search = await _engine.search(subject, options);
    checkCurrent(await _repository.get(work.workKey));
    final ranked = search.ranked;
    if (ranked.candidates.isEmpty) {
      if (search.assistFailed) {
        return const CloudWorkTmdbOutcome(candidates: []);
      }
      await _repository.update(work.workKey, (current) {
        checkCurrent(current);
        return CloudWorkTmdbRecord.unmatched(
          sourceId: work.sourceId,
          workKey: work.workKey,
          workRootId: work.root.id,
          workRootPath: work.root.remotePath,
          remoteName: work.remoteName,
          checkedAt: _now(),
          scrapeTitleOverride: record?.scrapeTitleOverride,
          tmdbRuleVersion: currentTmdbRuleVersion,
        );
      });
      return const CloudWorkTmdbOutcome(candidates: <TmdbMetadata>[]);
    }
    final candidates = ranked.candidates
        .map((candidate) => candidate.metadata)
        .toList(growable: false);
    if (!ranked.shouldAutoMatch || ranked.best == null) {
      return CloudWorkTmdbOutcome(candidates: candidates);
    }
    final best = ranked.best!;
    if (work.usesAbsoluteNumbers &&
        best.metadata.mediaType != TmdbMediaType.tv) {
      return CloudWorkTmdbOutcome(candidates: candidates);
    }
    // 同名短剧可能得到很高的标题分。集数明确不足时保留候选，交给用户整剧确认。
    TmdbMetadata? details;
    if (work.usesAbsoluteNumbers) {
      details = await _engine.details(best.metadata.id, best.metadata.mediaType,
          language: options.language);
      final plan = CloudNumberedEpisodes(details);
      if (details.id != best.metadata.id ||
          details.mediaType != TmdbMediaType.tv ||
          (plan.hasSeasonCounts &&
              subject.episodeNumbers
                  .any((number) => plan.position(number) == null))) {
        return CloudWorkTmdbOutcome(candidates: candidates);
      }
      checkCurrent(await _repository.get(work.workKey));
    }
    final CloudWorkTmdbSelectionOutcome selected;
    try {
      selected = await _select(
        work,
        best.metadata.copyWith(matchConfidence: best.score),
        details: details,
        existingSeasons:
            work.seasons.map((season) => season.seasonNumber).nonNulls.toSet(),
        options: options,
        origin: TmdbMatchOrigin.automatic,
        existing: existing,
        checkCurrent: checkCurrent,
      );
    } on CloudEpisodeCatalogConflict {
      return CloudWorkTmdbOutcome(candidates: candidates);
    }
    return CloudWorkTmdbOutcome(
      candidates: candidates,
      selected: selected.record,
    );
  }

  Future<CloudWorkTmdbSelectionOutcome> select(
    CloudWorkIdentity work,
    TmdbMetadata candidate, {
    required Set<int> existingSeasons,
    TmdbScrapeOptions options = const TmdbScrapeOptions.defaults(),
  }) async {
    return _select(
      work,
      candidate,
      existingSeasons: existingSeasons,
      options: options,
      origin: TmdbMatchOrigin.manual,
    );
  }

  Future<CloudWorkTmdbSelectionOutcome> selectFiles(
    CloudWorkSelection selection,
    TmdbMetadata candidate, {
    required TmdbScrapeOptions options,
    required bool Function() isCurrent,
    bool alreadyMapped = false,
  }) {
    final work = selection.forCandidate(candidate);
    return _select(
      work,
      candidate,
      existingSeasons: const {},
      options: options,
      origin: TmdbMatchOrigin.manual,
      selection: selection,
      isCurrent: isCurrent,
      mappedDetails: alreadyMapped ? candidate : null,
    );
  }

  Future<CloudWorkTmdbSelectionOutcome> selectSeason(
    CloudWorkIdentity work,
    TmdbMetadata candidate, {
    required int seasonNumber,
    required TmdbScrapeOptions options,
  }) async {
    if (seasonNumber < 0 || candidate.mediaType != TmdbMediaType.tv) {
      throw CloudWorkTmdbIdentityChangeException();
    }
    final previous = await _repository.get(work.workKey);
    if (previous?.metadata == null && work.seasons.length > 1) {
      throw CloudWorkTmdbIdentityChangeException();
    }
    void checkIdentity(CloudWorkTmdbRecord? record) {
      final metadata = record?.metadata;
      if (metadata != null &&
          (metadata.id != candidate.id ||
              metadata.mediaType != candidate.mediaType)) {
        throw CloudWorkTmdbIdentityChangeException();
      }
    }

    checkIdentity(previous);

    // 手动重刮直接读取最新目标季；不复用自动刮削的摘要兜底或整剧缓存。
    final fetched = await _client.details(candidate.id, candidate.mediaType,
        language: options.language);
    if (fetched.id != candidate.id ||
        fetched.mediaType != candidate.mediaType) {
      throw StateError('TMDB 返回的剧目与当前选择不一致');
    }
    final tmdbSeasonNumber = seasonNumber;
    final client = _client;
    final fetchedSeason = client is ITmdbClientCapabilities
        ? await (client as ITmdbClientCapabilities).seasonDetails(
            candidate.id, tmdbSeasonNumber,
            language: options.language)
        : fetched.seasons.firstWhere(
            (season) => season.seasonNumber == tmdbSeasonNumber,
            orElse: () => throw StateError('TMDB 未返回当前季度资料'),
          );
    if (fetchedSeason.seasonNumber != tmdbSeasonNumber) {
      throw StateError('TMDB 返回的季度与当前选择不一致');
    }
    final normalized =
        fetched.copyWith(seasons: <TmdbSeasonMetadata>[fetchedSeason]);
    var season = const TmdbMetadataMergePolicy()
        .merge(
          existing: previous?.metadata,
          fetched: normalized,
          options: options,
          matchConfidence: 1,
          existingSeasons: <int>{seasonNumber},
        )
        .seasons
        .singleWhere((season) => season.seasonNumber == seasonNumber);
    final posterUrl = season.posterUrl;
    if (_posterCache != null && options.fetchPoster && posterUrl != null) {
      final imageUrl = _imageUrl(posterUrl);
      // 新地址写入独立缓存文件，保存成功前保留旧图及其解码缓存。
      final resolved = await _posterCache.resolve(
        sourceId: work.sourceId,
        stableId: '${work.workKey}|season:$seasonNumber|$posterUrl',
        url: imageUrl,
      );
      if (resolved == imageUrl) throw StateError('本季海报下载失败，已保留原资料');
      season = season.copyWith(posterCachePath: resolved);
    }

    final record = await _repository.update(work.workKey, (current) {
      if (previous != null && current == null) {
        throw StateError('作品已被移除，请重新加载媒体库');
      }
      checkIdentity(current);
      final base = current?.metadata ??
          fetched.copyWith(seasons: const <TmdbSeasonMetadata>[]);
      final seasons = <TmdbSeasonMetadata>[
        for (final existing in base.seasons)
          if (existing.seasonNumber != seasonNumber) existing,
        season,
      ]..sort(
          (first, second) => first.seasonNumber.compareTo(second.seasonNumber));
      final metadata = base.copyWith(seasons: seasons, matchConfidence: 1);
      return CloudWorkTmdbRecord.matched(
        sourceId: work.sourceId,
        workKey: work.workKey,
        workRootId: work.root.id,
        workRootPath: work.root.remotePath,
        remoteName: work.remoteName,
        metadata: metadata,
        checkedAt: _now(),
        scrapeTitleOverride: current?.scrapeTitleOverride,
        posterCachePath: current?.posterCachePath,
        tmdbMatchOrigin: TmdbMatchOrigin.manual,
        tmdbRuleVersion: currentTmdbRuleVersion,
      );
    });
    var updatedIndexItems = 0;
    var indexSynced = true;
    try {
      updatedIndexItems = await _indexRepository.updateMatchingBatch(
        work.sourceId,
        (item) =>
            item.workKey == work.workKey &&
            item.seasonNumber == seasonNumber &&
            CloudEpisodeBinding.canInherit(item, record.metadata!),
        (items) => CloudEpisodeBinding.sync(
          items,
          record.metadata!,
          record.posterCachePath,
          useWorkTitle: true,
        ),
      );
    } on Object {
      indexSynced = false;
    }
    return CloudWorkTmdbSelectionOutcome(
      record: record,
      updatedIndexItems: updatedIndexItems,
      posterCached: true,
      indexSynced: indexSynced,
    );
  }

  Future<CloudWorkTmdbSelectionOutcome> _select(
    CloudWorkIdentity work,
    TmdbMetadata candidate, {
    required Set<int> existingSeasons,
    required TmdbScrapeOptions options,
    required TmdbMatchOrigin origin,
    CloudWorkTmdbRecord? existing,
    TmdbMetadata? details,
    void Function(CloudWorkTmdbRecord?)? checkCurrent,
    CloudWorkSelection? selection,
    bool Function()? isCurrent,
    TmdbMetadata? mappedDetails,
  }) async {
    if (candidate.mediaType == TmdbMediaType.movie &&
        ((selection?.files.length ?? 0) > 1 ||
            work.seasons.expand((season) => season.episodes).length > 1)) {
      throw CloudEpisodeCatalogConflict();
    }
    final previous = existing ?? await _repository.get(work.workKey);
    final subject = const CloudTmdbSubjectBuilder().forWork(
      work,
      record: previous,
    );
    final fetched = mappedDetails ??
        details ??
        await _engine.details(
          candidate.id,
          candidate.mediaType,
          language: options.language,
        );
    if (fetched.id != candidate.id ||
        fetched.mediaType != candidate.mediaType) {
      throw StateError('TMDB 返回的剧目与当前选择不一致');
    }
    final pendingSection = selection?.pendingSection;
    final hydrated = mappedDetails ??
        await _engine.hydrateSeasons(
          fetched,
          subject: pendingSection == null ? subject : null,
          seasonNumbers: [
            if (pendingSection != null) pendingSection.seasonNumber
          ],
          language: options.language,
        );
    if (pendingSection != null) {
      final current =
          TmdbEpisodeSection.virtualSeason(hydrated, pendingSection.seasonHint);
      if (current == null || !current.sameMappingAs(pendingSection)) {
        throw StateError('TMDB 季度编排已变化或暂不可用，请刷新后再匹配');
      }
    }
    if (mappedDetails == null) {
      CloudEpisodeBinding.checkWorkCatalog(work, hydrated);
    }
    if (hydrated.mediaType == TmdbMediaType.tv &&
        work.seasons.every((season) => season.episodes.isEmpty)) {
      final items = await _indexRepository.getBySource(work.sourceId);
      CloudEpisodeBinding.checkIndexedCatalog(
          items.where((item) => item.workKey == work.workKey), hydrated);
    }
    var metadata = const TmdbMetadataMergePolicy().merge(
      existing: subject.existingMetadata,
      fetched: hydrated,
      options: options,
      locks: subject.fieldLocks,
      matchConfidence:
          origin == TmdbMatchOrigin.manual ? 1 : candidate.matchConfidence,
      // 作品记录需要保留完整季度资料，海报墙才能在跨目录归并后显示
      // 任意季度的 TMDB 海报；当前作品实际包含哪些季度由索引项决定。
      existingSeasons: hydrated.mediaType == TmdbMediaType.tv
          ? const <int>{}
          : existingSeasons,
    );
    var posterCached = true;
    String? posterCachePath;
    final changedWork = previous?.metadata != null &&
        (previous!.metadata!.id != metadata.id ||
            previous.metadata!.mediaType != metadata.mediaType);
    final changedPoster = previous?.metadata != null &&
        previous!.metadata!.posterUrl != metadata.posterUrl;
    final cacheKey = changedWork ||
            selection != null ||
            work.workKey.startsWith('${work.sourceId}|work|bound-')
        ? '${work.workKey}|${metadata.mediaType.name}:${metadata.id}'
        : work.workKey;
    final posterUrl = metadata.posterUrl;
    if (_posterCache != null && options.fetchPoster && posterUrl != null) {
      final imageUrl = _imageUrl(posterUrl);
      try {
        final resolved = await _posterCache.resolve(
          sourceId: work.sourceId,
          stableId: cacheKey == work.workKey && !changedPoster
              ? cacheKey
              : '$cacheKey|$posterUrl',
          url: imageUrl,
        );
        if (resolved == imageUrl) {
          posterCached = false;
        } else {
          posterCachePath = resolved;
        }
      } on Object {
        posterCached = false;
      }
    }

    final actualSeasons = metadata.seasons
        .where((season) => season.seasonNumber >= 0)
        .toList(growable: false);
    if (_posterCache != null && options.fetchPoster) {
      final cachedSeasons = <TmdbSeasonMetadata>[];
      for (final season in actualSeasons) {
        final seasonPosterUrl = season.posterUrl;
        if (seasonPosterUrl == null) {
          cachedSeasons.add(season);
          continue;
        }
        final imageUrl = _imageUrl(seasonPosterUrl);
        final previousSeason = previous?.metadata?.seasons
            .where((value) => value.seasonNumber == season.seasonNumber)
            .firstOrNull;
        final changedSeasonPoster = previousSeason != null &&
            previousSeason.posterUrl != seasonPosterUrl;
        try {
          final resolved = await _posterCache.resolve(
            sourceId: work.sourceId,
            stableId: '$cacheKey|season:${season.seasonNumber}'
                '${cacheKey == work.workKey && !changedSeasonPoster ? '' : '|$seasonPosterUrl'}',
            url: imageUrl,
          );
          if (resolved == imageUrl) {
            posterCached = false;
            cachedSeasons.add(season);
          } else {
            cachedSeasons.add(season.copyWith(posterCachePath: resolved));
          }
        } on Object {
          posterCached = false;
          cachedSeasons.add(season);
        }
      }
      metadata = metadata.copyWith(seasons: cachedSeasons);
    } else {
      metadata = metadata.copyWith(seasons: actualSeasons);
    }

    final record = CloudWorkTmdbRecord.matched(
      sourceId: work.sourceId,
      workKey: work.workKey,
      workRootId: work.root.id,
      workRootPath: work.root.remotePath,
      remoteName: work.remoteName,
      metadata: metadata,
      checkedAt: _now(),
      scrapeTitleOverride: previous?.scrapeTitleOverride,
      posterCachePath: posterCachePath,
      tmdbMatchOrigin: origin,
      tmdbRuleVersion: currentTmdbRuleVersion,
    );
    if (selection != null) {
      final count = await _bindSelectedFiles(
        selection,
        record,
        previous,
        isCurrent: isCurrent!,
        alreadyMapped: mappedDetails != null,
      );
      return CloudWorkTmdbSelectionOutcome(
        record: record,
        updatedIndexItems: count,
        posterCached: posterCached,
        indexSynced: true,
      );
    }
    await _repository.update(work.workKey, (current) {
      checkCurrent?.call(current);
      return record;
    });

    var updatedIndexItems = 0;
    var indexSynced = true;
    try {
      updatedIndexItems = await _syncIndex(
        work,
        metadata,
        posterCachePath,
        previous: previous?.metadata,
        preserveExisting: origin != TmdbMatchOrigin.manual,
      );
    } on Object {
      indexSynced = false;
    }
    return CloudWorkTmdbSelectionOutcome(
      record: record,
      updatedIndexItems: updatedIndexItems,
      posterCached: posterCached,
      indexSynced: indexSynced,
    );
  }

  Future<int> _bindSelectedFiles(
    CloudWorkSelection selection,
    CloudWorkTmdbRecord record,
    CloudWorkTmdbRecord? previous, {
    required bool Function() isCurrent,
    required bool alreadyMapped,
  }) async {
    final metadata = record.metadata!;
    var saved = false;
    try {
      final count = await _indexRepository.updateMatchingBatch(
        selection.sourceId,
        selection.contains,
        (files) {
          selection.verify(files);
          final scoped = <CloudMediaIndexItem>[];
          for (final file in files) {
            if (file.manualEpisodeOverride &&
                !alreadyMapped &&
                !CloudEpisodeBinding.sameWork(file, metadata) &&
                selection.files.length > 1) {
              throw StateError('所选文件含其他作品的人工匹配，请逐项确认或使用“匹配剧集”');
            }
            var item = file.copyWith(
              workKey: record.workKey,
              workRootId: record.workRootId,
              workRootPath: record.workRootPath,
              seriesName: metadata.title,
              recognitionVersion: CloudMediaIndexItem.currentRecognitionVersion,
            );
            if (metadata.mediaType == TmdbMediaType.tv &&
                !CloudEpisodeBinding.sameWork(item, metadata) &&
                !alreadyMapped) {
              item = item.withEpisodeMapping(
                seasonNumber: item.seasonNumber,
                episodeNumber: item.episodeNumber,
                keepOriginal: true,
              );
            }
            scoped.add(CloudEpisodeBinding.withMetadata(
                item, metadata, record.posterCachePath));
          }
          if (alreadyMapped || metadata.mediaType == TmdbMediaType.movie) {
            return scoped;
          }
          return CloudEpisodeBinding.sync(
              scoped, metadata, record.posterCachePath,
              useWorkTitle: true);
        },
        beforeWrite: () async {
          if (!isCurrent()) throw StateError('来源或文件已变化，请重新选择');
          await _repository.patchRecords({record.workKey: record},
              originals: {record.workKey: previous});
          saved = true;
        },
      );
      if (count != selection.files.length) {
        throw StateError('文件或匹配资料已变化，请重新选择');
      }
      return count;
    } on Object {
      if (saved) {
        await _repository.patchRecords({record.workKey: previous},
            originals: {record.workKey: record}, skipConflicts: true);
      }
      rethrow;
    }
  }

  Future<int> syncRecordToIndex(
    CloudWorkIdentity work,
    CloudWorkTmdbRecord record,
  ) {
    return syncMatchedRecordToIndex(
      indexRepository: _indexRepository,
      work: work,
      record: record,
    );
  }

  static Future<int> syncMatchedRecordToIndex({
    required CloudMediaIndexRepository indexRepository,
    required CloudWorkIdentity work,
    required CloudWorkTmdbRecord record,
    CloudImageEdit? imageEdit,
  }) {
    return syncMatchedRecordsToIndex(
      indexRepository: indexRepository,
      sourceId: work.sourceId,
      records: {work.workKey: record},
      imageEdit: imageEdit,
    );
  }

  /// 每个来源在同一次索引读改写中恢复所有作品，保留逐集的海报和虚拟文件名。
  static Future<int> syncMatchedRecordsToIndex({
    required CloudMediaIndexRepository indexRepository,
    required String sourceId,
    required Map<String, CloudWorkTmdbRecord> records,
    bool Function(CloudWorkTmdbRecord)? isCurrent,
    CloudImageEdit? imageEdit,
  }) {
    final matched = <String, CloudWorkTmdbRecord>{
      for (final entry in records.entries)
        if (entry.value.sourceId == sourceId &&
            entry.value.workKey == entry.key &&
            entry.value.status == CloudWorkTmdbStatus.matched &&
            entry.value.metadata != null)
          entry.key: entry.value,
    };
    if (matched.isEmpty) return Future<int>.value(0);
    return indexRepository.updateMatchingBatch(
      sourceId,
      (item) {
        final record = matched[item.workKey];
        return record != null &&
            CloudEpisodeBinding.canInherit(item, record.metadata!) &&
            (isCurrent == null || isCurrent(record));
      },
      (items) =>
          CloudEpisodeBinding.syncWorks(items, matched, imageEdit: imageEdit),
    );
  }

  Future<int> _syncIndex(
    CloudWorkIdentity work,
    TmdbMetadata metadata,
    String? posterCachePath, {
    required TmdbMetadata? previous,
    required bool preserveExisting,
  }) {
    return _indexRepository.updateMatchingBatch(
      work.sourceId,
      (item) =>
          item.workKey == work.workKey &&
          (CloudEpisodeBinding.canInherit(item, metadata) ||
              (!preserveExisting &&
                  !item.manualEpisodeOverride &&
                  (item.tmdbId == null ||
                      previous != null &&
                          CloudEpisodeBinding.sameWork(item, previous)))),
      (items) => CloudEpisodeBinding.sync(items, metadata, posterCachePath,
          useWorkTitle: true, preserveExisting: preserveExisting),
    );
  }

  static String _imageUrl(String value) => value.startsWith('http')
      ? value
      : 'https://image.tmdb.org/t/p/w500$value';
}

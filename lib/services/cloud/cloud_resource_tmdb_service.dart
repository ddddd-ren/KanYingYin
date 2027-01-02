import 'dart:convert';
import 'package:kanyingyin/modules/cloud/cloud_resource_tmdb_record.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/repositories/cloud_media_index_repository.dart';
import 'package:kanyingyin/repositories/cloud_resource_tmdb_repository.dart';
import 'package:kanyingyin/services/cloud/cloud_episode_binding.dart';
import 'package:kanyingyin/services/cloud/cloud_poster_cache.dart';
import 'package:kanyingyin/services/cloud/cloud_remote_ref.dart';
import 'package:kanyingyin/services/cloud/cloud_resource_tmdb_search.dart';
import 'package:kanyingyin/services/cloud/cloud_tmdb_subject_builder.dart';
import 'package:kanyingyin/services/tmdb/tmdb_client.dart';
import 'package:kanyingyin/services/tmdb/tmdb_metadata_merge_policy.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_engine.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_options.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_policy.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_subject.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_cache.dart';

class CloudResourceTmdbTarget {
  const CloudResourceTmdbTarget({
    required this.sourceId,
    required this.remote,
    required this.displayName,
    required this.resourceKind,
    this.customTitle,
    this.matchingTitle,
    this.matchingSeasonNumber,
    this.matchingEpisodeNumber,
    this.size,
  });

  final String sourceId;
  final CloudRemoteRef remote;
  final String displayName;
  final CloudResourceKind resourceKind;
  final String? customTitle;
  final String? matchingTitle;
  final int? matchingSeasonNumber;
  final int? matchingEpisodeNumber;
  final int? size;

  String? get effectiveMatchingTitle {
    final custom = customTitle?.trim();
    if (custom != null && custom.isNotEmpty) return custom;
    final indexed = matchingTitle?.trim();
    return indexed == null || indexed.isEmpty ? null : indexed;
  }

  String get queryDisplayName => effectiveMatchingTitle ?? displayName;

  String get stableKey => cloudResourceTmdbKey(
        sourceId: sourceId,
        remoteId: remote.id,
        remotePath: remote.path,
      );
}

class CloudResourceTmdbOutcome {
  const CloudResourceTmdbOutcome({
    required this.candidates,
    this.selected,
    this.indexSynced,
    this.skipped = false,
  });

  final List<TmdbMetadata> candidates;
  final CloudResourceTmdbRecord? selected;
  final bool? indexSynced;
  final bool skipped;
}

class CloudResourceTmdbService {
  CloudResourceTmdbService({
    required CloudResourceTmdbRepository repository,
    required CloudMediaIndexRepository indexRepository,
    required ITmdbClient client,
    CloudPosterCache? posterCache,
    DateTime Function()? now,
    Duration searchCacheTtl = const Duration(minutes: 10),
    int maximumCachedSearches = 50,
    TmdbScrapeEngine? engine,
    TmdbAiIdentify? identify,
    TmdbScrapeCache? cache,
  })  : _repository = repository,
        _indexRepository = indexRepository,
        _engine = engine ??
            TmdbScrapeEngine(
              client: client,
              identify: identify,
              cache: cache ??
                  TmdbScrapeCache(
                    searchTtl: searchCacheTtl,
                    maximumEntries: maximumCachedSearches,
                    now: now,
                  ),
            ),
        _posterCache = posterCache,
        _now = now ?? DateTime.now {
    if (maximumCachedSearches <= 0) {
      throw ArgumentError.value(
        maximumCachedSearches,
        'maximumCachedSearches',
      );
    }
  }

  final CloudResourceTmdbRepository _repository;
  final CloudMediaIndexRepository _indexRepository;
  final TmdbScrapeEngine _engine;
  final CloudPosterCache? _posterCache;
  final DateTime Function() _now;

  Future<CloudResourceTmdbOutcome> match(
    CloudResourceTmdbTarget target, {
    bool Function()? isCurrent,
    TmdbScrapeOptions options = const TmdbScrapeOptions.defaults(),
  }) async {
    final existing = await _repository.get(target.stableKey);
    if (existing?.protectedFromAutoMatch == true) {
      return const CloudResourceTmdbOutcome(candidates: [], skipped: true);
    }
    void checkCurrent(CloudResourceTmdbRecord? current) {
      if (isCurrent?.call() == false ||
          jsonEncode(current?.toJson()) != jsonEncode(existing?.toJson())) {
        throw const TmdbAutomaticMatchCancelled();
      }
    }

    final subject = const CloudTmdbSubjectBuilder().forResource(
      target,
      record: existing,
    );
    final search = await _engine.search(subject, options);
    checkCurrent(await _repository.get(target.stableKey));
    if (search.ranked.candidates.isEmpty) {
      if (search.assistFailed) {
        return const CloudResourceTmdbOutcome(candidates: []);
      }
      final record = CloudResourceTmdbRecord.unmatched(
        sourceId: target.sourceId,
        remoteId: target.remote.id,
        remotePath: target.remote.path,
        displayName: target.displayName,
        resourceKind: target.resourceKind,
        checkedAt: _now(),
        customTitle: target.customTitle,
        tmdbRuleVersion: currentTmdbRuleVersion,
      );
      await _repository.upsert(record, checkCurrent: checkCurrent);
      return const CloudResourceTmdbOutcome(candidates: <TmdbMetadata>[]);
    }

    if (!search.ranked.shouldAutoMatch || search.ranked.best == null) {
      return CloudResourceTmdbOutcome(
        candidates: search.ranked.candidates
            .map((candidate) => candidate.metadata)
            .toList(growable: false),
      );
    }
    final best = search.ranked.best!;
    final CloudResourceTmdbSelectionOutcome selected;
    try {
      selected = await _selectWithOutcome(
        target,
        best.metadata.copyWith(matchConfidence: best.score),
        options: options,
        origin: TmdbMatchOrigin.automatic,
        existing: existing,
        checkCurrent: checkCurrent,
      );
    } on CloudEpisodeCatalogConflict {
      return CloudResourceTmdbOutcome(
        candidates: search.ranked.candidates
            .map((candidate) => candidate.metadata)
            .toList(growable: false),
      );
    }
    return CloudResourceTmdbOutcome(
      candidates: search.ranked.candidates
          .map((candidate) => candidate.metadata)
          .toList(growable: false),
      selected: selected.record,
      indexSynced: selected.indexSynced,
    );
  }

  Future<CloudResourceTmdbOutcome> searchCandidates(
    CloudResourceTmdbTarget target, {
    TmdbScrapeOptions options = const TmdbScrapeOptions.defaults(),
  }) async {
    final existing = await _repository.get(target.stableKey);
    final subject = const CloudTmdbSubjectBuilder().forResource(
      target,
      record: existing,
    );
    final search = await _engine.search(subject, options);
    return CloudResourceTmdbOutcome(
      candidates: search.ranked.candidates
          .map((candidate) => candidate.metadata)
          .toList(growable: false),
    );
  }

  Future<CloudResourceTmdbSearchOutcome> searchPrepared(
    CloudResourceTmdbTarget target,
    CloudResourceTmdbSearchRequest request,
  ) async {
    final base = const CloudTmdbSubjectBuilder().forResource(target);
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
      return CloudResourceTmdbSearchOutcome(
        ranked: await _engine.searchById(
          tmdbId,
          mediaType,
          language: resolvedOptions.language,
        ),
      );
    }
    final plan = const TmdbScrapePolicy().build(subject, resolvedOptions);
    final query = plan.queries.firstOrNull;
    if (query == null || query.isEmpty) {
      throw ArgumentError.value(request.queryTitle, 'queryTitle');
    }
    final outcome = await _engine.search(
      subject,
      resolvedOptions,
      minimumScore: request.options.minimumScore,
      minimumLead: request.options.minimumLead,
    );
    return CloudResourceTmdbSearchOutcome(ranked: outcome.ranked);
  }

  Future<CloudResourceTmdbRecord> select(
    CloudResourceTmdbTarget target,
    TmdbMetadata candidate, {
    TmdbScrapeOptions options = const TmdbScrapeOptions.defaults(),
  }) async {
    return (await selectWithOutcome(target, candidate, options: options))
        .record;
  }

  Future<CloudResourceTmdbSelectionOutcome> selectWithOutcome(
    CloudResourceTmdbTarget target,
    TmdbMetadata candidate, {
    TmdbScrapeOptions options = const TmdbScrapeOptions.defaults(),
  }) async {
    return _selectWithOutcome(
      target,
      candidate,
      options: options,
      origin: TmdbMatchOrigin.manual,
    );
  }

  Future<CloudResourceTmdbSelectionOutcome> _selectWithOutcome(
    CloudResourceTmdbTarget target,
    TmdbMetadata candidate, {
    required TmdbScrapeOptions options,
    required TmdbMatchOrigin origin,
    CloudResourceTmdbRecord? existing,
    void Function(CloudResourceTmdbRecord?)? checkCurrent,
  }) async {
    final previous = existing ?? await _repository.get(target.stableKey);
    final subject = const CloudTmdbSubjectBuilder().forResource(
      target,
      record: previous,
    );
    final fetched = await _engine.details(
      candidate.id,
      candidate.mediaType,
      language: options.language,
    );
    if (fetched.id != candidate.id ||
        fetched.mediaType != candidate.mediaType) {
      throw StateError('TMDB 返回的剧目与当前选择不一致');
    }
    final hydrated = await _engine.hydrateSeasons(
      fetched,
      subject: subject,
      language: options.language,
    );
    if (hydrated.mediaType == TmdbMediaType.tv && hydrated.seasons.isNotEmpty) {
      CloudEpisodeBinding.checkTargetCatalog(
        await _indexRepository.getBySource(target.sourceId),
        hydrated,
        target.remote,
        directory: target.resourceKind == CloudResourceKind.directory,
      );
    }
    var metadata = const TmdbMetadataMergePolicy().merge(
      existing: subject.existingMetadata,
      fetched: hydrated,
      options: options,
      locks: subject.fieldLocks,
      matchConfidence:
          origin == TmdbMatchOrigin.manual ? 1 : candidate.matchConfidence,
      existingSeasons: const <int>{},
    );
    String? posterCachePath;
    var posterCached = true;
    if (_posterCache != null &&
        options.fetchPoster &&
        metadata.posterUrl != null) {
      final imageUrl = _imageUrl(metadata.posterUrl!);
      try {
        final resolved = await _posterCache.resolve(
          sourceId: target.sourceId,
          stableId: target.stableKey,
          url: imageUrl,
        );
        if (resolved != imageUrl) {
          posterCachePath = resolved;
        } else {
          posterCached = false;
        }
      } on Object {
        posterCached = false;
      }
    }
    if (_posterCache != null &&
        options.fetchPoster &&
        metadata.seasons.isNotEmpty) {
      final seasons = <TmdbSeasonMetadata>[];
      for (final season in metadata.seasons) {
        final posterUrl = season.posterUrl;
        if (season.seasonNumber < 0 || posterUrl == null) {
          seasons.add(season);
          continue;
        }
        final imageUrl = _imageUrl(posterUrl);
        try {
          final resolved = await _posterCache.resolve(
            sourceId: target.sourceId,
            stableId: '${target.stableKey}|season:${season.seasonNumber}',
            url: imageUrl,
          );
          if (resolved == imageUrl) {
            posterCached = false;
            seasons.add(season);
          } else {
            seasons.add(season.copyWith(posterCachePath: resolved));
          }
        } on Object {
          posterCached = false;
          seasons.add(season);
        }
      }
      metadata = metadata.copyWith(seasons: seasons);
    }
    final record = CloudResourceTmdbRecord.matched(
      sourceId: target.sourceId,
      remoteId: target.remote.id,
      remotePath: target.remote.path,
      displayName: target.displayName,
      resourceKind: target.resourceKind,
      metadata: metadata,
      posterCachePath: posterCachePath,
      checkedAt: _now(),
      customTitle: target.customTitle,
      tmdbMatchOrigin: origin,
      tmdbRuleVersion: currentTmdbRuleVersion,
    );
    await _repository.upsert(record, checkCurrent: checkCurrent);
    var indexSynced = true;
    try {
      await _syncIndex(target, metadata, posterCachePath,
          preserveExisting: origin != TmdbMatchOrigin.manual);
    } on Object {
      indexSynced = false;
    }
    return CloudResourceTmdbSelectionOutcome(
      record: record,
      posterCached: posterCached,
      indexSynced: indexSynced,
    );
  }

  Future<bool> syncRecordToIndex(
    CloudResourceTmdbTarget target,
    CloudResourceTmdbRecord record,
  ) =>
      _syncRecord(target, record);

  Future<bool> syncImageToIndex(
    CloudResourceTmdbTarget target,
    CloudResourceTmdbRecord record,
    CloudImageEdit imageEdit,
  ) =>
      _syncRecord(target, record, imageEdit: imageEdit);

  Future<bool> _syncRecord(
    CloudResourceTmdbTarget target,
    CloudResourceTmdbRecord record, {
    CloudImageEdit? imageEdit,
  }) async {
    final metadata = record.toMetadata(matchConfidence: 1);
    if (record.status != CloudResourceTmdbStatus.matched || metadata == null) {
      return false;
    }
    try {
      await _syncIndex(target, metadata, record.posterCachePath,
          preserveExisting: true, imageEdit: imageEdit);
      return true;
    } on Object {
      return false;
    }
  }

  static String queryName(String displayName, {required bool isDirectory}) {
    final plan = const TmdbScrapePolicy().build(
      TmdbScrapeSubject(
        stableKey: displayName,
        titleCandidates: <String>[displayName],
        mediaEvidence:
            isDirectory ? TmdbMediaEvidence.unknown : TmdbMediaEvidence.movie,
      ),
      const TmdbScrapeOptions.defaults(),
    );
    final title = plan.queries.firstOrNull ?? '';
    return plan.year == null ? title : '$title (${plan.year})';
  }

  Future<void> _syncIndex(
    CloudResourceTmdbTarget target,
    TmdbMetadata metadata,
    String? posterCachePath, {
    required bool preserveExisting,
    CloudImageEdit? imageEdit,
  }) async {
    final targetPath = _normalizePath(target.remote.path);
    await _indexRepository.updateMatchingBatch(
      target.sourceId,
      (item) {
        final itemPath = _normalizePath(item.remotePath);
        return target.resourceKind == CloudResourceKind.directory
            ? (item.tmdbId == null || item.tmdbId == metadata.id) &&
                itemPath.startsWith(targetPath == '/' ? '/' : '$targetPath/')
            : itemPath == targetPath && item.remoteId == target.remote.id;
      },
      (items) => CloudEpisodeBinding.sync(items, metadata, posterCachePath,
          preserveExisting: preserveExisting, imageEdit: imageEdit),
    );
  }

  static String _normalizePath(String value) {
    var path = value.trim().replaceAll('\\', '/');
    path = path.replaceAll(RegExp(r'/+'), '/');
    if (path.isEmpty) return '/';
    if (!path.startsWith('/')) path = '/$path';
    if (path.length > 1 && path.endsWith('/')) {
      path = path.substring(0, path.length - 1);
    }
    return path;
  }

  static String _imageUrl(String value) => value.startsWith('http')
      ? value
      : 'https://image.tmdb.org/t/p/w500$value';
}

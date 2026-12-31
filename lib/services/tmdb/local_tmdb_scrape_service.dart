import 'package:kanyingyin/modules/local/local_media_index_item.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/repositories/local_media_index_repository.dart';
import 'package:kanyingyin/repositories/tmdb_metadata_repository.dart';
import 'package:kanyingyin/services/poster_service.dart';
import 'package:kanyingyin/services/tmdb/local_tmdb_episode_binding.dart';
import 'package:kanyingyin/services/tmdb/local_tmdb_subject_builder.dart';
import 'package:kanyingyin/services/tmdb/tmdb_client.dart';
import 'package:kanyingyin/services/tmdb/tmdb_episode_matcher.dart';
import 'package:kanyingyin/services/tmdb/tmdb_metadata_merge_policy.dart';
import 'package:kanyingyin/services/tmdb/tmdb_poster_policy.dart';
import 'package:kanyingyin/services/tmdb/tmdb_prepared_search.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_engine.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_options.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_subject.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_cache.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scraper.dart';
import 'package:kanyingyin/services/tmdb/tmdb_vision_model_client.dart';
import 'package:path/path.dart' as p;

typedef TmdbPosterDownloader = Future<String?> Function(
  String posterUrl,
  String savePath,
);
typedef TmdbScrapeEngineFactory = TmdbScrapeEngine Function(
  ITmdbClient client,
);
typedef TmdbScrapeCacheFactory = TmdbScrapeCache Function(String apiKey);
typedef TmdbVisionSearchAssist = Future<TmdbVisionSuggestion?> Function(
  String seriesName,
  List<LocalMediaIndexItem> items,
);
typedef TmdbVisionClassificationApply = Future<void> Function(
  String seriesName,
  List<LocalMediaIndexItem> items,
  TmdbMetadata metadata,
);

class LocalTmdbScrapeService {
  LocalTmdbScrapeService({
    required this.indexRepository,
    required this.metadataRepository,
    required this.clientFactory,
    TmdbPosterDownloader? posterDownloader,
    this.subjectBuilder = const LocalTmdbSubjectBuilder(),
    this.mergePolicy = const TmdbMetadataMergePolicy(),
    this.posterPolicy = const TmdbPosterPolicy(),
    this.engineFactory,
    this.cacheFactory,
    this.visionSearchAssist,
    this.visionClassificationApply,
  }) : posterDownloader = posterDownloader ??
            ((url, path) =>
                PosterService().downloadPosterTo(url, path, overwrite: true));

  final ILocalMediaIndexRepository indexRepository;
  final ITmdbMetadataRepository metadataRepository;
  final ITmdbClient Function(String apiKey) clientFactory;
  final TmdbPosterDownloader posterDownloader;
  final LocalTmdbSubjectBuilder subjectBuilder;
  final TmdbMetadataMergePolicy mergePolicy;
  final TmdbPosterPolicy posterPolicy;
  final TmdbScrapeEngineFactory? engineFactory;
  final TmdbScrapeCacheFactory? cacheFactory;
  final TmdbVisionSearchAssist? visionSearchAssist;
  final TmdbVisionClassificationApply? visionClassificationApply;
  final Map<String, TmdbScrapeCache> _fallbackCaches =
      <String, TmdbScrapeCache>{};

  List<LocalMediaIndexItem> _seriesItems(String name, Set<String>? itemIds) {
    final key = name.trim().toLowerCase();
    return indexRepository
        .getAll()
        .where((item) =>
            itemIds?.contains(item.id) ??
            (item.seriesName.trim().toLowerCase() == key))
        .toList(growable: false);
  }

  Future<void> classifyExistingSeries({
    required String seriesName,
    Set<String>? itemIds,
  }) async {
    final normalizedKey = seriesName.trim().toLowerCase();
    if (normalizedKey.isEmpty || visionClassificationApply == null) return;
    final items = _seriesItems(seriesName, itemIds);
    if (items.isEmpty) return;
    final metadata =
        items.map((item) => item.tmdb).whereType<TmdbMetadata>().firstOrNull;
    if (metadata == null) return;
    await _applyVisionClassification(seriesName, items, metadata);
  }

  Future<TmdbVisionSuggestion?> identifySeries(String seriesName,
      {Set<String>? itemIds}) async {
    final assist = visionSearchAssist;
    final normalizedKey = seriesName.trim().toLowerCase();
    if (assist == null || normalizedKey.isEmpty) return null;
    final items = _seriesItems(seriesName, itemIds);
    if (items.isEmpty) return null;
    return assist(seriesName, items);
  }

  Future<TmdbScrapeSearchOutcome> _searchWithVisionAssist({
    required TmdbScrapeEngine engine,
    required TmdbScrapeSubject subject,
    required TmdbScrapeOptions options,
    required String seriesName,
    required List<LocalMediaIndexItem> items,
    bool skipVisionAssist = false,
  }) async {
    final original = await engine.search(subject, options);
    final assist = visionSearchAssist;
    if (skipVisionAssist || original.ranked.shouldAutoMatch || assist == null) {
      return original;
    }
    try {
      final suggestion = await assist(seriesName, items);
      if (suggestion == null || suggestion.title.trim().isEmpty) {
        return original;
      }
      final mediaEvidence = switch (suggestion.mediaType) {
        'tv' => TmdbMediaEvidence.tv,
        'movie' => TmdbMediaEvidence.movie,
        _ => subject.mediaEvidence,
      };
      final assistedSubject = TmdbScrapeSubject(
        stableKey: subject.stableKey,
        titleCandidates: <String>[suggestion.title],
        manualSearchTitle: suggestion.title,
        year: suggestion.year ?? subject.year,
        seasonNumbers: subject.seasonNumbers,
        episodeNumbers: subject.episodeNumbers,
        mediaEvidence: mediaEvidence,
        existingMetadata: subject.existingMetadata,
        fieldLocks: subject.fieldLocks,
        matchOrigin: subject.matchOrigin,
        ruleVersion: subject.ruleVersion,
      );
      final assisted = await engine.search(assistedSubject, options);
      return (assisted.ranked.best?.score ?? 0) >
              (original.ranked.best?.score ?? 0)
          ? assisted
          : original;
    } on Object {
      return original;
    }
  }

  Future<void> _applyVisionClassification(
    String seriesName,
    List<LocalMediaIndexItem> items,
    TmdbMetadata metadata,
  ) async {
    final apply = visionClassificationApply;
    if (apply == null) return;
    try {
      await apply(seriesName, items, metadata);
    } on Object {
      // AI 分类失败不能影响已经完成的 TMDB 刮削。
    }
  }

  static const _binding = LocalTmdbEpisodeBinding();

  Future<int> inheritMatchedSeriesMetadata() async {
    final snapshot = indexRepository.getAll();
    final groups = <(String, String, String), List<LocalMediaIndexItem>>{};
    for (final item in snapshot) {
      final key = LocalTmdbEpisodeBinding.scope(item);
      if (key.$3.isEmpty) continue;
      groups.putIfAbsent(key, () => []).add(item);
    }

    final updates = <String, LocalMediaIndexItem>{};
    for (final items in groups.values) {
      final matched = items
          .where((item) =>
              item.scrapeStatus == TmdbScrapeStatus.matched &&
              item.tmdb?.mediaType == TmdbMediaType.tv &&
              item.effectiveTmdbIdentity != null &&
              !(item.manualOverride && item.episodeNumber == null))
          .toList();
      if (matched.isEmpty || matched.length == items.length) continue;
      final identities =
          items.map((item) => item.effectiveTmdbIdentity).nonNulls.toSet();
      final policies = matched
          .map((item) => (
                item.tmdbMatchOrigin,
                item.titleLocked,
                item.posterLocked,
                item.overviewLocked
              ))
          .toSet();
      if (identities.length != 1 || policies.length != 1) continue;
      final anchor = matched.reduce((first, second) =>
          first.tmdb!.matchedAt.isAfter(second.tmdb!.matchedAt)
              ? first
              : second);
      final inherited = _binding.inherit(
        anchors: matched,
        siblings: items,
        metadata: anchor.tmdb!,
        matchOrigin: anchor.tmdbMatchOrigin,
      );
      for (final item in items) {
        final update = inherited[item.id];
        if (update == null || item.tmdb != null) continue;
        updates[item.id] = update.copyWith(
          titleLocked: anchor.titleLocked,
          posterLocked: anchor.posterLocked,
          overviewLocked: anchor.overviewLocked,
        );
      }
    }
    updates.addAll(_binding.namedSpecials(snapshot));
    if (updates.isNotEmpty) {
      return indexRepository.patchUnchangedItems(updates, originals: {
        for (final item in snapshot) item.id: item,
      });
    }
    return 0;
  }

  TmdbScrapeEngine _engineFor(ITmdbClient client, String apiKey) {
    final custom = engineFactory;
    if (custom != null) return custom(client);
    final cache = cacheFactory?.call(apiKey) ??
        (_fallbackCaches[apiKey] ??= TmdbScrapeCache());
    return TmdbScrapeEngine(client: client, cache: cache);
  }

  Future<TmdbMetadata> loadEpisodeCatalog({
    required String apiKey,
    required TmdbMetadata selected,
    required String language,
    required Iterable<int> seasonNumbers,
  }) {
    final key = apiKey.trim();
    if (key.isEmpty) throw StateError('请先在设置中填写 TMDB API Key');
    return _loadMetadata(
      _engineFor(clientFactory(key), key),
      selected,
      language,
      1,
      seasonNumbers,
    );
  }

  Future<TmdbPreparedSearchOutcome> searchPrepared({
    required String apiKey,
    required String seriesName,
    required TmdbPreparedSearchRequest request,
    Set<String>? itemIds,
  }) async {
    final key = apiKey.trim();
    if (key.isEmpty) {
      throw StateError('请先在设置中填写 TMDB API Key');
    }
    final items = _seriesItems(seriesName, itemIds);
    if (items.isEmpty) {
      throw StateError('本地媒体索引中没有该作品');
    }
    final base = subjectBuilder.build(seriesName: seriesName, items: items);
    final subject = TmdbScrapeSubject(
      stableKey: base.stableKey,
      titleCandidates: <String>[request.queryTitle],
      manualSearchTitle: request.queryTitle,
      year: request.queryYear,
      seasonNumbers: base.seasonNumbers,
      episodeNumbers: base.episodeNumbers,
      mediaEvidence: base.mediaEvidence,
      existingMetadata: base.existingMetadata,
      fieldLocks: base.fieldLocks,
      matchOrigin: base.matchOrigin,
      ruleVersion: base.ruleVersion,
    );
    final client = clientFactory(key);
    final engine = _engineFor(client, key);
    final options = request.options.copyWith(
      mediaTypeMode: request.mediaTypeMode,
    );
    if (request.queryTmdbId case final tmdbId?) {
      final mediaType = request.tmdbIdMediaType;
      if (mediaType == null) {
        throw StateError('按 TMDB ID 搜索时请先选择电影或电视剧 / 综艺');
      }
      return TmdbPreparedSearchOutcome(
        ranked: await engine.searchById(
          tmdbId,
          mediaType,
          language: options.language,
        ),
      );
    }
    final outcome = await _searchWithVisionAssist(
      engine: engine,
      subject: subject,
      options: options,
      seriesName: seriesName,
      items: items,
      skipVisionAssist: request.skipVisionAssist,
    );
    return TmdbPreparedSearchOutcome(ranked: outcome.ranked);
  }

  Future<TmdbPreparedSearchOutcome> searchItemPrepared({
    required String apiKey,
    required String itemId,
    required TmdbPreparedSearchRequest request,
  }) async {
    final key = apiKey.trim();
    if (key.isEmpty) {
      throw StateError('请先在设置中填写 TMDB API Key');
    }
    final item = _findItem(itemId);
    if (item == null) {
      throw StateError('本地媒体索引中不存在该视频');
    }
    final base = subjectBuilder.build(
      seriesName: item.seriesName,
      items: <LocalMediaIndexItem>[item],
    );
    final subject = TmdbScrapeSubject(
      stableKey: item.id,
      titleCandidates: <String>[request.queryTitle],
      manualSearchTitle: request.queryTitle,
      year: request.queryYear,
      seasonNumbers: base.seasonNumbers,
      episodeNumbers: base.episodeNumbers,
      mediaEvidence: base.mediaEvidence,
      existingMetadata: item.tmdb,
      fieldLocks: base.fieldLocks,
      matchOrigin: item.tmdbMatchOrigin,
      ruleVersion: item.tmdbRuleVersion,
    );
    final client = clientFactory(key);
    final engine = _engineFor(client, key);
    final options = request.options.copyWith(
      mediaTypeMode: request.mediaTypeMode,
    );
    if (request.queryTmdbId case final tmdbId?) {
      final mediaType = request.tmdbIdMediaType;
      if (mediaType == null) {
        throw StateError('按 TMDB ID 搜索时请先选择电影或电视剧 / 综艺');
      }
      return TmdbPreparedSearchOutcome(
        ranked: await engine.searchById(
          tmdbId,
          mediaType,
          language: options.language,
        ),
      );
    }
    final outcome = await _searchWithVisionAssist(
      engine: engine,
      subject: subject,
      options: options,
      seriesName: item.seriesName,
      items: <LocalMediaIndexItem>[item],
      skipVisionAssist: request.skipVisionAssist,
    );
    return TmdbPreparedSearchOutcome(ranked: outcome.ranked);
  }

  Future<TmdbScrapeResult> scrapeSeries({
    required String apiKey,
    required String seriesName,
    TmdbMediaType? mediaType,
    Set<String>? itemIds,
    bool force = false,
    TmdbScrapeOptions options = const TmdbScrapeOptions.defaults(),
  }) async {
    final seriesItems = _seriesItems(seriesName, itemIds);
    if (apiKey.trim().isEmpty || seriesItems.isEmpty) {
      return const TmdbScrapeResult(status: TmdbScrapeStatus.none);
    }
    final ambiguous = _ambiguousSelection(seriesItems, itemIds);
    if (ambiguous != null) return ambiguous;

    final resolvedOptions = mediaType == null
        ? options
        : options.copyWith(
            mediaTypeMode: mediaType == TmdbMediaType.movie
                ? TmdbMediaTypeMode.movie
                : TmdbMediaTypeMode.tv,
          );
    final subject = subjectBuilder.build(
      seriesName: seriesName,
      items: seriesItems,
    );
    final allMatched = seriesItems.every(
      (item) =>
          item.scrapeStatus == TmdbScrapeStatus.matched && item.tmdb != null,
    );
    final needsEpisodeHydration =
        seriesItems.any((item) => item.needsTmdbEpisodeHydration);
    final protected = subject.matchOrigin == TmdbMatchOrigin.manual ||
        subject.fieldLocks.title ||
        subject.fieldLocks.overview ||
        subject.fieldLocks.poster;
    if (!force &&
        allMatched &&
        !needsEpisodeHydration &&
        (subject.ruleVersion >= currentTmdbRuleVersion || protected)) {
      if (subject.ruleVersion < currentTmdbRuleVersion) {
        await indexRepository.patchItems({
          for (final item in seriesItems)
            item.id: item.copyWith(tmdbRuleVersion: currentTmdbRuleVersion),
        }, originals: {
          for (final item in seriesItems) item.id: item
        });
      }
      final failures = await _downloadPosters(seriesItems, resolvedOptions);
      return TmdbScrapeResult(
        status: TmdbScrapeStatus.matched,
        metadata: subject.existingMetadata,
        posterDownloadFailures: failures,
      );
    }

    try {
      final key = apiKey.trim();
      final client = clientFactory(key);
      final engine = _engineFor(client, key);
      if (seriesItems.length == 1) {
        final special =
            await _tryNamedSpecial(engine, seriesItems.single, resolvedOptions);
        if (special != null) return special;
      }
      if (!force && allMatched && needsEpisodeHydration) {
        final byIdentity = <String, List<LocalMediaIndexItem>>{};
        for (final item in seriesItems) {
          final identity = item.effectiveTmdbIdentity;
          if (identity == null) continue;
          byIdentity.putIfAbsent(identity, () => []).add(item);
        }
        TmdbScrapeResult? result;
        for (final group in byIdentity.values) {
          if (!group.any((item) => item.needsTmdbEpisodeHydration)) continue;
          final selected = group.first.tmdb!;
          result = await _applySeries(
            engine: engine,
            seriesName: seriesName,
            seriesItems: group,
            selected: selected,
            confidence: selected.matchConfidence,
            options: resolvedOptions,
            origin: TmdbMatchOrigin.automatic,
          );
        }
        if (result != null) return result;
      }
      final search = await _searchWithVisionAssist(
        engine: engine,
        subject: subject,
        options: resolvedOptions,
        seriesName: seriesName,
        items: seriesItems,
      );
      final candidates = search.ranked.candidates
          .map((candidate) => candidate.metadata)
          .toList(growable: false);
      final best = search.ranked.best;
      if (!search.ranked.shouldAutoMatch || best == null) {
        final isolated = await _markPending(
          seriesItems,
          clearAutomaticMatches: force,
        );
        return TmdbScrapeResult(
          status: TmdbScrapeStatus.pending,
          metadata: subject.existingMetadata,
          candidates: candidates,
          isolatedItemIds: isolated,
        );
      }

      return await _applySeries(
        engine: engine,
        seriesName: seriesName,
        seriesItems: seriesItems,
        selected: best.metadata,
        confidence: best.score,
        options: resolvedOptions,
        origin: TmdbMatchOrigin.automatic,
        candidates: candidates,
      );
    } catch (error) {
      return TmdbScrapeResult(
        status: TmdbScrapeStatus.failed,
        metadata: subject.existingMetadata,
        error: error,
      );
    }
  }

  Future<TmdbScrapeResult> scrapeItem({
    required String apiKey,
    required String itemId,
    bool force = true,
    TmdbScrapeOptions options = const TmdbScrapeOptions.defaults(),
  }) async {
    final key = apiKey.trim();
    if (key.isEmpty) {
      return const TmdbScrapeResult(status: TmdbScrapeStatus.none);
    }
    final item = _findItem(itemId);
    if (item == null) {
      return TmdbScrapeResult(
        status: TmdbScrapeStatus.failed,
        error: StateError('本地媒体索引中不存在该视频'),
      );
    }
    final subject = subjectBuilder.build(
      seriesName: item.seriesName,
      items: <LocalMediaIndexItem>[item],
    );
    try {
      final client = clientFactory(key);
      final engine = _engineFor(client, key);
      final special = await _tryNamedSpecial(engine, item, options);
      if (special != null) return special;
      final search = await _searchWithVisionAssist(
        engine: engine,
        subject: subject,
        options: options,
        seriesName: item.seriesName,
        items: <LocalMediaIndexItem>[item],
      );
      final candidates = search.ranked.candidates
          .map((candidate) => candidate.metadata)
          .toList(growable: false);
      final best = search.ranked.best;
      if (!search.ranked.shouldAutoMatch || best == null) {
        final isolated = force && !_hasProtectedMatch(item)
            ? await _resetAutomaticMatchToPending(item)
            : await _markPending(<LocalMediaIndexItem>[item]);
        return TmdbScrapeResult(
          status: TmdbScrapeStatus.pending,
          metadata: item.tmdb,
          candidates: candidates,
          isolatedItemIds: isolated,
        );
      }
      if (_isProtectedConflict(item, best.metadata,
          allowAutomaticReplacement: force)) {
        return TmdbScrapeResult(
          status: TmdbScrapeStatus.pending,
          metadata: item.tmdb,
          candidates: candidates,
          isolatedItemIds: <String>[item.id],
        );
      }
      return await _applyItem(
        engine: engine,
        item: item,
        selected: best.metadata,
        confidence: best.score,
        options: options,
        origin: TmdbMatchOrigin.automatic,
        candidates: candidates,
      );
    } catch (error) {
      return TmdbScrapeResult(
        status: TmdbScrapeStatus.failed,
        metadata: item.tmdb,
        error: error,
      );
    }
  }

  Future<TmdbScrapeResult> selectItemCandidate({
    required String apiKey,
    required String itemId,
    required TmdbMetadata candidate,
    String? seriesNameOverride,
    TmdbScrapeOptions options = const TmdbScrapeOptions.defaults(),
  }) async {
    final key = apiKey.trim();
    if (key.isEmpty) {
      return const TmdbScrapeResult(status: TmdbScrapeStatus.none);
    }
    final item = _findItem(itemId);
    if (item == null) {
      return TmdbScrapeResult(
        status: TmdbScrapeStatus.failed,
        error: StateError('本地媒体索引中不存在该视频'),
      );
    }
    try {
      final client = clientFactory(key);
      final engine = _engineFor(client, key);
      return await _applyItem(
        engine: engine,
        item: item,
        selected: candidate,
        confidence: 1,
        options: options,
        origin: TmdbMatchOrigin.manual,
        seriesNameOverride: seriesNameOverride,
      );
    } catch (error) {
      return TmdbScrapeResult(
        status: TmdbScrapeStatus.failed,
        metadata: item.tmdb,
        error: error,
      );
    }
  }

  Future<TmdbScrapeResult> selectCandidate({
    required String apiKey,
    required String seriesName,
    required TmdbMetadata candidate,
    Set<String>? itemIds,
    TmdbScrapeOptions options = const TmdbScrapeOptions.defaults(),
  }) async {
    if (apiKey.trim().isEmpty) {
      return const TmdbScrapeResult(status: TmdbScrapeStatus.none);
    }
    final seriesItems = _seriesItems(seriesName, itemIds);
    if (seriesItems.isEmpty) {
      return const TmdbScrapeResult(status: TmdbScrapeStatus.none);
    }
    final ambiguous = _ambiguousSelection(seriesItems, itemIds);
    if (ambiguous != null) return ambiguous;

    try {
      final key = apiKey.trim();
      final client = clientFactory(key);
      final engine = _engineFor(client, key);
      return await _applySeries(
        engine: engine,
        seriesName: seriesName,
        seriesItems: seriesItems,
        selected: candidate,
        confidence: 1,
        options: options,
        origin: TmdbMatchOrigin.manual,
      );
    } catch (error) {
      return TmdbScrapeResult(
        status: TmdbScrapeStatus.failed,
        error: error,
      );
    }
  }

  TmdbScrapeResult? _ambiguousSelection(
    List<LocalMediaIndexItem> items,
    Set<String>? itemIds,
  ) {
    if (itemIds != null ||
        items.map(LocalTmdbEpisodeBinding.scope).toSet().length <= 1) {
      return null;
    }
    return TmdbScrapeResult(
      status: TmdbScrapeStatus.pending,
      isolatedItemIds: items.map((item) => item.id).toList(),
      error: StateError('多个目录中存在同名作品，请从具体作品进入匹配'),
    );
  }

  Future<TmdbScrapeResult?> _tryNamedSpecial(
    TmdbScrapeEngine engine,
    LocalMediaIndexItem item,
    TmdbScrapeOptions options,
  ) async {
    if (options.mediaTypeMode == TmdbMediaTypeMode.movie ||
        item.episodeNumber != null ||
        item.effectiveTmdbIdentity != null) {
      return null;
    }
    TmdbMetadata? candidate() => LocalTmdbEpisodeBinding.specialCandidates(
          indexRepository.getAll(),
          itemIds: {item.id},
        )[item.id];
    final anchor = candidate();
    if (anchor == null) return null;
    final hasSpecials = anchor.seasons.any(
      (season) => season.seasonNumber == 0 && season.episodes.isNotEmpty,
    );
    final catalog =
        hasSpecials && !anchor.seasons.any((season) => season.needsRetry)
            ? anchor
            : await _loadMetadata(
                engine, anchor, options.language, anchor.matchConfidence, [0]);
    final updates = _binding.namedSpecials(
      [item],
      candidates: {item.id: catalog},
      options: options,
    );
    if (candidate()?.id == anchor.id && updates.isNotEmpty) {
      final applied = await indexRepository
          .patchUnchangedItems(updates, originals: {item.id: item});
      if (applied == 1) {
        return TmdbScrapeResult(
          status: TmdbScrapeStatus.matched,
          metadata: updates[item.id]!.tmdb,
        );
      }
    }
    return TmdbScrapeResult(
      status: TmdbScrapeStatus.pending,
      candidates: [anchor],
      isolatedItemIds: [item.id],
    );
  }

  Future<TmdbMetadata> _loadMetadata(
    TmdbScrapeEngine engine,
    TmdbMetadata selected,
    String language,
    double confidence,
    Iterable<int> seasonNumbers,
  ) async {
    final details = await engine.details(
      selected.id,
      selected.mediaType,
      language: language,
    );
    if (_tmdbIdentity(details) != _tmdbIdentity(selected)) {
      throw StateError('TMDB 返回的作品与所选作品不一致');
    }
    final hydrated = await engine.hydrateSeasons(
      details,
      seasonNumbers: seasonNumbers,
      language: language,
    );
    return hydrated.copyWith(matchConfidence: confidence);
  }

  Future<TmdbScrapeResult> _applySeries({
    required TmdbScrapeEngine engine,
    required String seriesName,
    required List<LocalMediaIndexItem> seriesItems,
    required TmdbMetadata selected,
    required double confidence,
    required TmdbScrapeOptions options,
    required TmdbMatchOrigin origin,
    List<TmdbMetadata> candidates = const [],
  }) async {
    final fetched = await _loadMetadata(
      engine,
      selected,
      options.language,
      confidence,
      seriesItems.map((item) => item.seasonNumber).nonNulls,
    );
    final latest = {for (final item in indexRepository.getAll()) item.id: item};
    final isolated = <String>[];
    final eligible = <LocalMediaIndexItem>[];
    final pending = <String, LocalMediaIndexItem>{};
    for (final item in seriesItems) {
      final current = latest[item.id];
      if (current == null || !_canApply(item, current)) {
        isolated.add(item.id);
        continue;
      }
      final identity = current.effectiveTmdbIdentity;
      if (identity != null && identity != _tmdbIdentity(selected)) {
        isolated.add(item.id);
        if (!_hasProtectedMatch(current) &&
            current.tmdbRuleVersion < currentTmdbRuleVersion) {
          pending[item.id] = current.copyWith(
            scrapeStatus: TmdbScrapeStatus.pending,
            tmdbRuleVersion: currentTmdbRuleVersion,
          );
        }
        continue;
      }
      eligible.add(current);
    }
    final decisions = <String, TmdbEpisodeDecision>{};
    final updates = _binding.apply(
      eligible,
      fetched,
      decisions: decisions,
      options: options,
      matchOrigin: origin,
      mergePolicy: mergePolicy,
    );
    final conflicts = {
      for (final item in eligible)
        if (decisions[item.id]?.catalogConflict == true)
          LocalTmdbEpisodeBinding.scope(item),
    };
    if (conflicts.isNotEmpty) {
      for (final item in eligible) {
        if (!conflicts.contains(LocalTmdbEpisodeBinding.scope(item))) continue;
        updates.remove(item.id);
        isolated.add(item.id);
        if (!_hasProtectedMatch(item) && item.tmdb == null) {
          pending[item.id] = item.copyWith(
            scrapeStatus: TmdbScrapeStatus.pending,
            episodeMatchPending: true,
          );
        }
      }
    }
    if (updates.isNotEmpty || pending.isNotEmpty) {
      await indexRepository
          .patchItems({...updates, ...pending}, originals: latest);
    }
    if (updates.isEmpty) {
      return TmdbScrapeResult(
        status: TmdbScrapeStatus.pending,
        metadata: seriesItems.first.tmdb,
        candidates: candidates,
        isolatedItemIds: isolated,
        error: conflicts.isEmpty ? null : StateError('目录集数明显多于所选作品，请核对作品'),
      );
    }
    final metadata = updates.values.first.tmdb!;
    await metadataRepository.save(seriesName.trim().toLowerCase(), metadata);
    final failures = await _downloadPosters(updates.values, options);
    if (origin == TmdbMatchOrigin.automatic) {
      await _applyVisionClassification(
        seriesName,
        eligible.where((item) => updates.containsKey(item.id)).toList(),
        metadata,
      );
    }
    return TmdbScrapeResult(
      status: TmdbScrapeStatus.matched,
      metadata: metadata,
      candidates: candidates,
      posterDownloadFailures: failures,
      isolatedItemIds: isolated,
    );
  }

  Future<TmdbScrapeResult> _applyItem({
    required TmdbScrapeEngine engine,
    required LocalMediaIndexItem item,
    required TmdbMetadata selected,
    required double confidence,
    required TmdbScrapeOptions options,
    required TmdbMatchOrigin origin,
    List<TmdbMetadata> candidates = const [],
    String? seriesNameOverride,
  }) async {
    final fetched = await _loadMetadata(
      engine,
      selected,
      options.language,
      confidence,
      [item.seasonNumber].nonNulls,
    );
    final latest = {
      for (final entry in indexRepository.getAll()) entry.id: entry
    };
    final current = latest[item.id];
    if (current == null || !_canApply(item, current)) {
      return TmdbScrapeResult(
        status: TmdbScrapeStatus.pending,
        metadata: current?.tmdb,
        isolatedItemIds: [item.id],
      );
    }
    final renamed = seriesNameOverride?.trim();
    final replacing = current.effectiveTmdbIdentity != null &&
        current.effectiveTmdbIdentity != _tmdbIdentity(fetched);
    final target = current.copyWith(
      seriesName: renamed == null || renamed.isEmpty ? null : renamed,
      clearTmdb: replacing,
      clearTmdbIdentity: replacing,
    );
    final updates = _binding.inherit(
      anchors: [target],
      siblings: latest.values,
      metadata: fetched,
      matchOrigin: origin,
      options: options,
      mergePolicy: mergePolicy,
    );
    if (!updates.containsKey(item.id)) {
      return TmdbScrapeResult(
        status: TmdbScrapeStatus.pending,
        metadata: current.tmdb,
        isolatedItemIds: [item.id],
        error: StateError('目录集数明显多于所选作品，请核对作品'),
      );
    }
    await indexRepository.patchItems(updates, originals: latest);
    final updated = updates[item.id]!;
    final metadata = updated.tmdb!;
    await metadataRepository.save(
      updated.seriesName.trim().toLowerCase(),
      metadata,
    );
    final failures = await _downloadPosters([updated], options);
    if (origin == TmdbMatchOrigin.automatic) {
      await _applyVisionClassification(updated.seriesName, [updated], metadata);
    }
    return TmdbScrapeResult(
      status: TmdbScrapeStatus.matched,
      metadata: metadata,
      candidates: candidates,
      posterDownloadFailures: failures,
    );
  }

  bool _canApply(LocalMediaIndexItem original, LocalMediaIndexItem current) =>
      indexRepository.isCurrentGeneration(original) &&
      original.pathFingerprint == current.pathFingerprint &&
      original.sourceLocation == current.sourceLocation &&
      original.parentLocation == current.parentLocation &&
      original.seriesName == current.seriesName &&
      original.effectiveTmdbIdentity == current.effectiveTmdbIdentity &&
      original.tmdbMatchOrigin == current.tmdbMatchOrigin &&
      original.manualOverride == current.manualOverride &&
      original.seasonNumber == current.seasonNumber &&
      original.episodeNumber == current.episodeNumber;

  bool _isProtectedConflict(
    LocalMediaIndexItem item,
    TmdbMetadata selected, {
    bool allowAutomaticReplacement = false,
  }) {
    final existing = item.tmdb;
    if (existing == null ||
        (existing.id == selected.id &&
            existing.mediaType == selected.mediaType)) {
      return false;
    }
    if (_hasProtectedMatch(item)) {
      return true;
    }
    return !allowAutomaticReplacement &&
        item.tmdbRuleVersion < currentTmdbRuleVersion;
  }

  Future<List<String>> _markPending(
    List<LocalMediaIndexItem> items, {
    bool clearAutomaticMatches = false,
  }) async {
    final isolated = <String>[];
    final updates = <String, LocalMediaIndexItem>{};
    for (final item in items) {
      if (_hasProtectedMatch(item)) {
        isolated.add(item.id);
        continue;
      }
      final clearAutomatic = clearAutomaticMatches &&
          item.tmdbMatchOrigin == TmdbMatchOrigin.automatic;
      updates[item.id] = item.copyWith(
        clearTmdb: clearAutomatic,
        clearTmdbIdentity: clearAutomatic,
        scrapeStatus: TmdbScrapeStatus.pending,
        tmdbMatchOrigin: clearAutomatic
            ? TmdbMatchOrigin.legacyUnknown
            : item.tmdbMatchOrigin,
        tmdbRuleVersion: currentTmdbRuleVersion,
      );
    }
    await indexRepository.patchUnchangedItems(
      updates,
      originals: {for (final item in items) item.id: item},
    );
    return isolated;
  }

  bool _hasProtectedMatch(LocalMediaIndexItem item) {
    return item.manualOverride ||
        item.tmdbMatchOrigin == TmdbMatchOrigin.manual ||
        item.titleLocked ||
        item.overviewLocked ||
        item.posterLocked;
  }

  Future<List<String>> _resetAutomaticMatchToPending(
    LocalMediaIndexItem item,
  ) async {
    await indexRepository.patchItem(
      item,
      item.copyWith(
        clearTmdb: true,
        clearTmdbIdentity: true,
        scrapeStatus: TmdbScrapeStatus.pending,
        tmdbMatchOrigin: TmdbMatchOrigin.legacyUnknown,
        tmdbRuleVersion: currentTmdbRuleVersion,
      ),
    );
    return const <String>[];
  }

  LocalMediaIndexItem? _findItem(String itemId) {
    for (final item in indexRepository.getAll()) {
      if (item.id == itemId) return item;
    }
    return null;
  }

  Future<int> _downloadPosters(
    Iterable<LocalMediaIndexItem> seriesItems,
    TmdbScrapeOptions options,
  ) async {
    if (!options.fetchPoster) return 0;
    final latest = {for (final item in indexRepository.getAll()) item.id: item};
    final itemsByDirectory = <String, List<LocalMediaIndexItem>>{};
    for (final original in seriesItems) {
      final item = latest[original.id];
      if (item == null ||
          item.posterLocked ||
          item.effectiveTmdbIdentity != original.effectiveTmdbIdentity) {
        continue;
      }
      final metadata = item.tmdb;
      if (metadata == null) continue;
      final posterPath = posterPolicy.select(
        metadata,
        seasonNumber: item.seasonNumber,
        options: options,
        locks: TmdbFieldLocks(poster: item.posterLocked),
        existingPoster: item.cover,
      );
      if (posterPath == null) continue;
      (itemsByDirectory[p.dirname(item.path)] ??= <LocalMediaIndexItem>[])
          .add(item);
    }

    var failures = 0;
    final updates = <String, LocalMediaIndexItem>{};
    for (final entry in itemsByDirectory.entries) {
      final first = entry.value.first;
      final posterPath = posterPolicy.select(
        first.tmdb!,
        seasonNumber: first.seasonNumber,
        options: options,
        existingPoster: first.cover,
      );
      if (posterPath == null) continue;
      final url = posterPath.startsWith('http')
          ? posterPath
          : 'https://image.tmdb.org/t/p/w780$posterPath';
      final target = p.join(entry.key, 'tmdb-poster.jpg');
      final savedPath = await posterDownloader(url, target);
      if (savedPath == null) {
        failures++;
        continue;
      }
      for (final item in entry.value) {
        updates[item.id] = item.copyWith(cover: savedPath);
      }
    }
    await indexRepository.patchUnchangedItems(updates, originals: latest);
    return failures;
  }

  String _tmdbIdentity(TmdbMetadata metadata) {
    return '${metadata.mediaType.name}:${metadata.id}';
  }
}

import 'dart:async';

import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/services/tmdb/tmdb_catalog_cache.dart';
import 'package:kanyingyin/services/tmdb/tmdb_client.dart';
import 'package:kanyingyin/services/tmdb/tmdb_client_capabilities.dart';
import 'package:kanyingyin/services/tmdb/tmdb_episode_section.dart';
import 'package:kanyingyin/services/tmdb/tmdb_error.dart';
import 'package:kanyingyin/services/tmdb/tmdb_matcher.dart';
import 'package:kanyingyin/services/tmdb/tmdb_metadata_merge_policy.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_options.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_policy.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_subject.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_cache.dart';
import 'package:kanyingyin/utils/logger.dart';
import 'package:kanyingyin/services/tmdb/tmdb_vision_model_client.dart';

typedef TmdbAiIdentify = Future<TmdbVisionSuggestion?> Function(
    TmdbScrapeSubject subject);

class TmdbScrapeSearchOutcome {
  const TmdbScrapeSearchOutcome({
    required this.queryTitle,
    required this.ranked,
    this.assistFailed = false,
  });

  final String? queryTitle;
  final TmdbRankedResult ranked;

  /// 辅助服务暂时不可用时，空结果不能当作已经确认的长期未匹配记录。
  final bool assistFailed;
}

class TmdbScrapeEngine {
  TmdbScrapeEngine({
    required ITmdbClient client,
    TmdbScrapePolicy policy = const TmdbScrapePolicy(),
    TmdbMatcher matcher = const TmdbMatcher(),
    TmdbScrapeCache? cache,
    TmdbCatalogCache? catalogCache,
    this.identify,
  })  : _client = client,
        _policy = policy,
        _matcher = matcher,
        _cache = cache ?? TmdbScrapeCache() {
    _catalog = catalogCache ?? TmdbCatalogCache.forRequests(_cache);
  }

  final ITmdbClient _client;
  final TmdbScrapePolicy _policy;
  final TmdbMatcher _matcher;
  final TmdbScrapeCache _cache;
  late final TmdbCatalogCache _catalog;
  final TmdbAiIdentify? identify;

  TmdbScrapeCache get cache => _cache;

  /// 通过共享缓存读取作品详情。
  Future<TmdbMetadata> details(
    int id,
    TmdbMediaType mediaType, {
    String language = 'zh-CN',
  }) {
    return _cache.getOrLoad<TmdbMetadata>(
      _detailsCacheKey(id, mediaType, language),
      () => _client.details(id, mediaType, language: language),
      kind: TmdbScrapeCacheKind.details,
    );
  }

  /// 按作品 ID 直接读取详情，避免标题检索遗漏条目。
  Future<TmdbRankedResult> searchById(
    int id,
    TmdbMediaType mediaType, {
    String language = 'zh-CN',
  }) async {
    if (id <= 0) throw ArgumentError.value(id, 'id', 'TMDB ID 必须大于 0');
    final metadata = await details(id, mediaType, language: language);
    if (metadata.id != id || metadata.mediaType != mediaType) {
      throw StateError('TMDB 返回的作品与指定 ID 或类型不一致');
    }
    return TmdbRankedResult(
      candidates: <TmdbRankedCandidate>[
        TmdbRankedCandidate(
          metadata: metadata,
          score: 1,
          titleMatched: true,
          yearMatched: false,
          typeMatched: true,
          titleSimilarity: 1,
          matchReason: 'TMDB ID 精确匹配',
        ),
      ],
      shouldAutoMatch: true,
    );
  }

  /// 已选定剧目后合并 TMDB 目录与文件识别出的季度并补全详情。
  Future<TmdbMetadata> hydrateSeasons(
    TmdbMetadata metadata, {
    Iterable<int> seasonNumbers = const <int>[],
    TmdbScrapeSubject? subject,
    String? language,
    bool includeAllSeasons = true,
    bool includeEpisodeGroups = true,
  }) async {
    if (metadata.mediaType != TmdbMediaType.tv || metadata.id <= 0) {
      return metadata;
    }
    final client = _client;
    final batchGeneration = _catalog.generation;
    final locale = language ?? metadata.language;
    final summaries = <int, TmdbSeasonMetadata>{
      for (final season in metadata.seasons)
        if (season.seasonNumber >= 0) season.seasonNumber: season,
    };
    final requested = <int>{
      if (includeAllSeasons) ...summaries.keys,
      ...seasonNumbers.where((number) => number >= 0),
      ...?subject?.seasonNumbers.where((number) => number >= 0),
    }.toList();
    requested.sort();
    if (client is ITmdbClientCapabilities) {
      await _forEachWithLimit(requested, 4, (number) async {
        final summary = summaries[number];
        try {
          final fetched = await _loadSeason(
            client as ITmdbClientCapabilities,
            metadata,
            number,
            summary,
            locale,
            batchGeneration,
          );
          summaries[number] =
              const TmdbMetadataMergePolicy().mergeSeason(fetched, summary);
        } on Object catch (error) {
          // 404 确认该季不存在。临时网络错误才保留摘要供单季重试。
          if (isTmdbNotFound(error)) {
            summaries.remove(number);
            return;
          }
          summaries[number] = summary?.copyWith(needsRetry: true) ??
              TmdbSeasonMetadata(
                id: 0,
                seasonNumber: number,
                name: '',
                episodeCount: 0,
                needsRetry: true,
              );
          AppLogger().w(
            'TMDB: 季度详情失败 id=${metadata.id} season=$number '
            'errorType=${error.runtimeType}，保留季度摘要',
          );
        }
      });
    }
    final seasons = summaries.values.toList(growable: false)
      ..sort((a, b) => a.seasonNumber.compareTo(b.seasonNumber));
    final groups =
        includeEpisodeGroups && client is ITmdbEpisodeGroupCapabilities
            ? await _loadEpisodeGroups(client as ITmdbEpisodeGroupCapabilities,
                metadata, locale, batchGeneration)
            : metadata.episodeGroups;
    final hydrated = metadata.copyWith(seasons: seasons, episodeGroups: groups);
    // 只有季度编排能解释文件标注的虚拟季，平台排序不能掩盖标准季度加载失败。
    if (groups.isEmpty || !seasons.any((season) => season.needsRetry)) {
      return hydrated;
    }
    final grouped = {
      for (final section in TmdbEpisodeSection.verified(hydrated))
        if (section.group.type == 6)
          if (section.seasonHint case final int hint) hint,
    };
    return hydrated.copyWith(seasons: [
      for (final season in seasons)
        if (!season.needsRetry ||
            season.id != 0 ||
            season.episodeCount != 0 ||
            season.episodes.isNotEmpty ||
            !grouped.contains(season.seasonNumber))
          season,
    ]);
  }

  Future<TmdbSeasonMetadata> _loadSeason(
    ITmdbClientCapabilities client,
    TmdbMetadata metadata,
    int number,
    TmdbSeasonMetadata? summary,
    String language,
    int batchGeneration,
  ) {
    final seasonId = summary?.id ?? 0;
    final expected = summary?.episodeCount ?? 0;
    bool sameSeason(TmdbSeasonMetadata value) =>
        value.seasonNumber == number &&
        (seasonId <= 0 || value.id <= 0 || value.id == seasonId);
    return _catalog.getOrLoad<TmdbSeasonMetadata>(
      key: 'tv|${metadata.id}|$language|season|$number',
      batchGeneration: batchGeneration,
      revision:
          '$seasonId|$expected|${summary?.airDate}|${metadata.originalLanguage}',
      decode: TmdbSeasonMetadata.fromJson,
      encode: (season) => season.toJson(),
      cacheIf: (season) =>
          sameSeason(season) &&
          !season.needsRetry &&
          season.episodes.length >= expected,
      invalidateOnFailure: isTmdbNotFound,
      onFailure: (old, error) => !isTmdbNotFound(error) && sameSeason(old)
          ? old.copyWith(
              needsRetry: true, episodeCount: expected > 0 ? expected : null)
          : null,
      load: () async {
        final season = client is ITmdbSeasonCatalogCapabilities
            ? await (client as ITmdbSeasonCatalogCapabilities).seasonCatalog(
                metadata.id,
                number,
                language: language,
                originalLanguage: metadata.originalLanguage,
              )
            : await client.seasonDetails(metadata.id, number,
                language: language);
        if (!sameSeason(season)) throw const FormatException('TMDB 季度与目录不符');
        final byNumber = <int, TmdbEpisodeMetadata>{
          for (final episode in season.episodes)
            if (episode.episodeNumber > 0) episode.episodeNumber: episode,
        };
        final episodes = byNumber.values.toList(growable: false)
          ..sort((a, b) => a.episodeNumber.compareTo(b.episodeNumber));
        final count =
            season.episodeCount > expected ? season.episodeCount : expected;
        return season.copyWith(
          episodeCount: count > episodes.length ? count : episodes.length,
          episodes: episodes,
          needsRetry: season.needsRetry || episodes.length < count,
        );
      },
    );
  }

  Future<List<TmdbEpisodeGroup>> _loadEpisodeGroups(
    ITmdbEpisodeGroupCapabilities client,
    TmdbMetadata metadata,
    String language,
    int batchGeneration,
  ) async {
    final key = 'tv|${metadata.id}|$language|groups';
    // 分组列表只跟随剧目摘要更新，补齐先前失败的季不影响其他分组。
    final revision = metadata.seasons
        .map((season) =>
            '${season.seasonNumber}:${season.id}:${season.episodeCount}')
        .join(',');
    final existing = {
      for (final group in metadata.episodeGroups) group.id: group
    };
    final List<TmdbEpisodeGroup> groups;
    try {
      groups = await _catalog.getOrLoad<List<TmdbEpisodeGroup>>(
        key: key,
        revision: revision,
        batchGeneration: batchGeneration,
        load: () => client.episodeGroups(metadata.id),
        decode: (json) => (json['groups'] as List)
            .whereType<Map<Object?, Object?>>()
            .map(TmdbEpisodeGroup.fromJson)
            .toList(growable: false),
        encode: (items) =>
            {'groups': items.map((item) => item.toJson()).toList()},
      );
    } on Object {
      return metadata.episodeGroups;
    }
    final loaded = <String, TmdbEpisodeGroup>{};
    await _forEachWithLimit(groups, 4, (group) async {
      if (group.episodeCount == 0 || group.groupCount == 0) return;
      try {
        loaded[group.id] = await _catalog.getOrLoad<TmdbEpisodeGroup>(
          key: '$key|${group.id}',
          batchGeneration: batchGeneration,
          revision: '${group.type}|${group.episodeCount}|'
              '${group.groupCount}|${group.name}',
          load: () => client.episodeGroupDetails(metadata.id, group),
          decode: TmdbEpisodeGroup.fromJson,
          encode: (item) => item.toJson(),
          cacheIf: (item) =>
              item.id == group.id &&
              item.type == group.type &&
              item.entries.isNotEmpty &&
              item.entries.length >= (group.episodeCount ?? 0),
        );
      } on Object {
        // 某一套编排不可用时保留其他分组及标准季集资料，失败请求下次重试。
        final previous = existing[group.id];
        if (previous != null && previous.type == group.type) {
          loaded[group.id] = previous;
        }
      }
    });
    return [
      for (final summary in groups)
        if (loaded[summary.id] case final detail?)
          if (detail.id == summary.id && detail.entries.isNotEmpty) detail,
    ];
  }

  Future<TmdbScrapeSearchOutcome> search(
    TmdbScrapeSubject subject,
    TmdbScrapeOptions options, {
    double? minimumScore,
    double? minimumLead,
    TmdbAiIdentify? identifyFallback,
  }) async {
    final plan = _policy.build(subject, options);
    AppLogger().i(
      'TMDB: 搜索计划 queries=${plan.queries.map(_safeQueryForLog).toList()} '
      'types=${plan.mediaTypes.map((type) => type.name).toList()} '
      'year=${plan.year ?? "unknown"}',
    );
    TmdbScrapeSearchOutcome? fallback;
    for (final query in plan.queries) {
      final candidates = await _searchCandidates(
        query,
        plan.mediaTypes,
        options,
      );
      if (candidates.isEmpty) continue;
      // 手动候选由用户直接选择。别名只影响自动排序，不应额外等待批量详情请求。
      final enriched = subject.manualSearchTitle == null
          ? await _enrichAliases(candidates, options)
          : candidates;
      final ranked = _matcher.rank(
        queryTitle: query,
        queryYear: plan.year,
        expectedTypes: plan.mediaTypes.toSet(),
        seasonEvidence: subject.hasEpisodeEvidence,
        candidates: enriched,
        minimumScore: minimumScore ?? options.minimumScore,
        minimumLead: minimumLead ?? options.minimumLead,
      );
      final current = TmdbScrapeSearchOutcome(
        queryTitle: query,
        ranked: ranked,
      );
      final candidateSummary = ranked.candidates
          .take(5)
          .map(
            (candidate) =>
                '${candidate.metadata.mediaType.name}:${candidate.metadata.id}'
                '@${candidate.score.toStringAsFixed(3)}',
          )
          .toList(growable: false);
      AppLogger().i(
        'TMDB: 候选 query=${_safeQueryForLog(query)} '
        'candidates=$candidateSummary auto=${ranked.shouldAutoMatch}',
      );
      if (ranked.shouldAutoMatch) {
        final selected = ranked.best;
        AppLogger().i(
          'TMDB: 自动匹配 '
          '${selected?.metadata.mediaType.name ?? "unknown"}:'
          '${selected?.metadata.id ?? 0} '
          'score=${selected?.score.toStringAsFixed(3) ?? "0.000"}',
        );
        return current;
      }
      final currentScore = ranked.best?.score ?? 0;
      final fallbackScore = fallback?.ranked.best?.score ?? -1;
      if (fallback == null || currentScore > fallbackScore) {
        fallback = current;
      }
    }
    final outcome = fallback ??
        const TmdbScrapeSearchOutcome(
          queryTitle: null,
          ranked: TmdbRankedResult(
            candidates: <TmdbRankedCandidate>[],
            shouldAutoMatch: false,
          ),
        );
    final best = outcome.ranked.best;
    AppLogger().i(
      best == null
          ? 'TMDB: 搜索完成 status=no-candidate'
          : 'TMDB: 搜索完成 status=pending '
              'best=${best.metadata.mediaType.name}:${best.metadata.id} '
              'score=${best.score.toStringAsFixed(3)}',
    );
    final assist = identify ?? identifyFallback;
    if (assist == null ||
        subject.manualSearchTitle != null ||
        subject.matchOrigin == TmdbMatchOrigin.manual) {
      return outcome;
    }
    try {
      final suggestion = await assist(subject).timeout(tmdbVisionAssistTimeout);
      if (suggestion == null || suggestion.title.trim().isEmpty) return outcome;
      return await _searchWithAi(subject, options, plan, outcome, suggestion,
          minimumScore: minimumScore, minimumLead: minimumLead);
    } on TmdbVisionNotConfigured {
      return outcome;
    } on Object catch (error) {
      TmdbVisionModelClient.report(error is TimeoutException
          ? 'AI 识别超时，已保留普通搜索结果'
          : 'AI 辅助识别暂不可用，已保留普通搜索结果');
      return TmdbScrapeSearchOutcome(
        queryTitle: outcome.queryTitle,
        ranked: outcome.ranked,
        assistFailed: true,
      );
    }
  }

  Future<TmdbScrapeSearchOutcome> _searchWithAi(
      TmdbScrapeSubject subject,
      TmdbScrapeOptions options,
      TmdbSearchPlan plan,
      TmdbScrapeSearchOutcome original,
      TmdbVisionSuggestion suggestion,
      {double? minimumScore,
      double? minimumLead}) async {
    final allowed = plan.mediaTypes;
    final types = allowed.length == 1
        ? allowed
        : switch (suggestion.mediaType) {
            'movie' => <TmdbMediaType>[TmdbMediaType.movie],
            'tv' => <TmdbMediaType>[TmdbMediaType.tv],
            _ => <TmdbMediaType>[TmdbMediaType.movie, TmdbMediaType.tv],
          };
    final found = await _searchCandidates(suggestion.title, types, options);
    if (found.isEmpty) return original;
    final candidates = <String, TmdbMetadata>{
      for (final item in original.ranked.candidates)
        '${item.metadata.mediaType.name}:${item.metadata.id}': item.metadata,
      for (final item in await _enrichAliases(found, options))
        '${item.mediaType.name}:${item.id}': item,
    }.values.toList();
    if (candidates.isEmpty) return original;
    final evidence = _policy.build(
        TmdbScrapeSubject(
          stableKey: subject.stableKey,
          titleCandidates: subject.sourceNames.isEmpty
              ? subject.titleCandidates
              : subject.sourceNames,
          seasonNumbers: {
            ...subject.seasonNumbers,
            if (subject.hasSpecialEvidence) 0,
          },
          episodeNumbers: subject.episodeNumbers,
          mediaEvidence: subject.mediaEvidence,
        ),
        options);
    final sourceYear = evidence.year;
    final plannedYear = plan.year;
    final year = sourceYear ?? plannedYear;
    final conflictingYears = sourceYear != null &&
        plannedYear != null &&
        (sourceYear - plannedYear).abs() > 1;
    final verified = <String, TmdbRankedResult>{};
    for (final query in evidence.queries) {
      final ranked = _matcher.rank(
          queryTitle: query,
          queryYear: year,
          expectedTypes: evidence.mediaTypes.toSet(),
          seasonEvidence: subject.hasEpisodeEvidence,
          candidates: candidates,
          minimumScore: minimumScore ?? options.minimumScore,
          minimumLead: minimumLead ?? options.minimumLead);
      if (!conflictingYears &&
          ranked.shouldAutoMatch &&
          ranked.best!.titleMatched &&
          (year == null || ranked.best!.yearMatched)) {
        verified[
                '${ranked.best!.metadata.mediaType.name}:${ranked.best!.metadata.id}'] =
            ranked;
      }
    }
    // AI 片名只扩大检索范围，自动落库必须由原始资料独立验证。
    var automatic = false;
    var verificationFailed = false;
    if (suggestion.confidence >= .8 &&
        suggestion.confidence <= 1 &&
        verified.length == 1) {
      try {
        automatic = await _verifyEpisodeEvidence(
            subject, verified.values.single.best!.metadata, options.language);
      } on Object {
        // 自动复核失败时保留已找到的候选，供用户重试或手动核对。
        verificationFailed = true;
      }
    }
    final ranked = automatic
        ? verified.values.single
        : _matcher.rank(
            queryTitle: suggestion.title,
            queryYear: suggestion.year,
            expectedTypes: types.toSet(),
            candidates: candidates,
          );
    TmdbVisionModelClient.report(
        automatic ? 'AI 候选已通过原始资料校验' : 'AI 已找到候选，身份依据不足，请手动确认');
    return TmdbScrapeSearchOutcome(
        queryTitle: suggestion.title,
        assistFailed: verificationFailed,
        ranked: TmdbRankedResult(
            candidates: ranked.candidates, shouldAutoMatch: automatic));
  }

  /// 原始文件带有季集编号时，额外核对剧目目录。详情请求与后续落库共用缓存。
  Future<bool> _verifyEpisodeEvidence(TmdbScrapeSubject subject,
      TmdbMetadata candidate, String language) async {
    if (!subject.hasEpisodeEvidence) return true;
    if (candidate.mediaType != TmdbMediaType.tv) return false;
    final catalog = candidate.seasons.isNotEmpty
        ? candidate
        : await details(candidate.id, candidate.mediaType, language: language);
    if (catalog.id != candidate.id ||
        catalog.mediaType != candidate.mediaType) {
      return false;
    }
    final seasons = {
      for (final season in catalog.seasons)
        if (!season.needsRetry && season.episodeCount > 0)
          season.seasonNumber: season.episodeCount,
    };
    final requested = {
      ...subject.seasonNumbers.where((number) => number >= 0),
      if (subject.hasSpecialEvidence) 0,
    };
    if (!requested.every(seasons.containsKey)) return false;
    if (requested.isNotEmpty) {
      return subject.episodeNumbers.every(
          (episode) => requested.any((season) => episode <= seasons[season]!));
    }
    // 没有显式季号时仅使用从第一季开始的连续正季总集数，不把特别篇算入。
    var total = 0;
    for (var number = 1; seasons.containsKey(number); number++) {
      total += seasons[number]!;
    }
    return subject.episodeNumbers.every((episode) => episode <= total);
  }

  String _safeQueryForLog(String value) {
    final normalized = value
        .replaceAll(RegExp(r'[\\/]+'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return normalized.length <= 80 ? normalized : normalized.substring(0, 80);
  }

  Future<List<TmdbMetadata>> _searchCandidates(
    String query,
    List<TmdbMediaType> mediaTypes,
    TmdbScrapeOptions options,
  ) async {
    final candidates = <TmdbMetadata>[];
    final seen = <String>{};
    final capabilities = _client is ITmdbClientCapabilities
        ? _client as ITmdbClientCapabilities
        : null;
    for (final mediaType in mediaTypes) {
      if (capabilities == null) {
        final found = await _cache.getOrLoad<List<TmdbMetadata>>(
          _searchCacheKey(query, mediaType, options.language, 1),
          () => _client.search(
            query,
            mediaType,
            language: options.language,
          ),
          kind: TmdbScrapeCacheKind.search,
        );
        _appendUnique(candidates, seen, found);
        continue;
      }

      final first = await _cache.getOrLoad<TmdbSearchPage>(
        _searchCacheKey(query, mediaType, options.language, 1),
        () => capabilities.searchPage(
          query,
          mediaType,
          language: options.language,
          page: 1,
        ),
        kind: TmdbScrapeCacheKind.search,
      );
      _appendUnique(candidates, seen, first.results);
      final lastPage = first.totalPages < options.maximumSearchPages
          ? first.totalPages
          : options.maximumSearchPages;
      final remainingPages = <int, TmdbSearchPage>{};
      await _forEachWithLimit(
        <int>[for (var page = 2; page <= lastPage; page++) page],
        4,
        (page) async {
          remainingPages[page] = await _cache.getOrLoad<TmdbSearchPage>(
            _searchCacheKey(query, mediaType, options.language, page),
            () => capabilities.searchPage(
              query,
              mediaType,
              language: options.language,
              page: page,
            ),
            kind: TmdbScrapeCacheKind.search,
          );
        },
      );
      for (var page = 2; page <= lastPage; page += 1) {
        _appendUnique(candidates, seen, remainingPages[page]!.results);
      }
    }
    return candidates;
  }

  void _appendUnique(
    List<TmdbMetadata> target,
    Set<String> seen,
    Iterable<TmdbMetadata> values,
  ) {
    for (final candidate in values) {
      final key = '${candidate.mediaType.name}:${candidate.id}';
      if (seen.add(key)) target.add(candidate);
    }
  }

  Future<List<TmdbMetadata>> _enrichAliases(
    List<TmdbMetadata> candidates,
    TmdbScrapeOptions options,
  ) async {
    final capabilities = _client is ITmdbClientCapabilities
        ? _client as ITmdbClientCapabilities
        : null;
    if (capabilities == null || options.maximumAliasCandidates <= 0) {
      return candidates;
    }
    final limit = candidates.length < options.maximumAliasCandidates
        ? candidates.length
        : options.maximumAliasCandidates;
    final enriched = List<TmdbMetadata>.from(candidates);
    await _forEachWithLimit(
      Iterable<int>.generate(limit),
      4,
      (index) async {
        final candidate = candidates[index];
        try {
          final aliases = await _cache.getOrLoad<List<String>>(
            _aliasCacheKey(candidate.id, candidate.mediaType, options.language),
            () => capabilities.alternativeTitles(
              candidate.id,
              candidate.mediaType,
              language: options.language,
            ),
            kind: TmdbScrapeCacheKind.aliases,
          );
          if (aliases.isEmpty) return;
          final merged = <String>[];
          for (final value in <String>[...candidate.aliases, ...aliases]) {
            final title = value.trim();
            if (title.isNotEmpty && !merged.contains(title)) merged.add(title);
          }
          enriched[index] = candidate.copyWith(aliases: merged);
        } on Object {
          // 别名只是评分补充，失败时保留主搜索结果。
        }
      },
    );
    return List<TmdbMetadata>.unmodifiable(enriched);
  }

  Future<void> _forEachWithLimit<T>(
    Iterable<T> values,
    int poolSize,
    Future<void> Function(T value) action,
  ) async {
    final list = values.toList(growable: false);
    if (list.isEmpty) return;
    var cursor = 0;
    Future<void> worker() async {
      while (true) {
        final index = cursor;
        cursor += 1;
        if (index >= list.length) return;
        await action(list[index]);
      }
    }

    final workers = <Future<void>>[
      for (var index = 0; index < poolSize && index < list.length; index += 1)
        worker(),
    ];
    await Future.wait(workers);
  }

  static String _searchCacheKey(
    String query,
    TmdbMediaType mediaType,
    String language,
    int page,
  ) {
    return 'search|${mediaType.name}|$language|${_normalizeQuery(query)}|page:$page';
  }

  static String _aliasCacheKey(
    int id,
    TmdbMediaType mediaType,
    String language,
  ) {
    return 'alias|${mediaType.name}|$language|$id';
  }

  static String _detailsCacheKey(
    int id,
    TmdbMediaType mediaType,
    String language,
  ) {
    return 'details|${mediaType.name}|$language|$id';
  }

  static String _normalizeQuery(String value) =>
      value.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
}

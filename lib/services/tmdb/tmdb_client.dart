import 'package:dio/dio.dart';
import 'package:kanyingyin/core/network/dio_factory.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/modules/local/tmdb_image_metadata.dart';
import 'package:kanyingyin/services/tmdb/tmdb_client_capabilities.dart';
import 'package:kanyingyin/services/tmdb/tmdb_endpoint_policy.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_cache.dart';
import 'package:kanyingyin/utils/logger.dart';
import 'package:kanyingyin/utils/network_settings_config_factory.dart';
import 'package:kanyingyin/utils/proxy_manager.dart';

typedef TmdbDioFactory = Dio Function();
typedef TmdbProxyRecovery = Future<bool> Function();

abstract class ITmdbClient {
  Future<List<TmdbMetadata>> search(
    String query,
    TmdbMediaType mediaType, {
    String language = 'zh-CN',
  });

  Future<TmdbMetadata> details(
    int id,
    TmdbMediaType mediaType, {
    String language = 'zh-CN',
  });
}

typedef TmdbClientFactory = ITmdbClient Function(String apiKey);
typedef TmdbScrapeCacheFactory = TmdbScrapeCache Function(String apiKey);

/// 同一 API Key 对应的客户端和请求缓存上下文。
class TmdbClientContext {
  const TmdbClientContext({required this.client, required this.cache});

  final ITmdbClient client;
  final TmdbScrapeCache cache;
}

/// 按 API Key 复用 TMDB 客户端和缓存，避免不同凭据之间共享响应。
class TmdbClientContextRegistry {
  TmdbClientContextRegistry({
    TmdbClientFactory? clientFactory,
    TmdbScrapeCacheFactory? cacheFactory,
  })  : _clientFactory = clientFactory,
        _cacheFactory = cacheFactory;

  final TmdbClientFactory? _clientFactory;
  final TmdbScrapeCacheFactory? _cacheFactory;
  final Map<String, TmdbClientContext> _contexts =
      <String, TmdbClientContext>{};

  TmdbClientContext contextFor(String apiKey) {
    final normalized = apiKey.trim();
    if (normalized.isEmpty) {
      throw ArgumentError.value(apiKey, 'apiKey', 'API Key 不能为空');
    }
    final existing = _contexts[normalized];
    if (existing != null) return existing;
    final cache = _cacheFactory?.call(normalized) ?? TmdbScrapeCache();
    final client = _clientFactory?.call(normalized) ??
        TmdbClient(apiKey: normalized, cache: cache);
    final context = TmdbClientContext(client: client, cache: cache);
    _contexts[normalized] = context;
    return context;
  }

  ITmdbClient clientFor(String apiKey) => contextFor(apiKey).client;

  TmdbScrapeCache cacheFor(String apiKey) => contextFor(apiKey).cache;

  /// 清理所有响应并丢弃客户端上下文；不会触碰用户凭据存储。
  void clear() {
    for (final context in _contexts.values) {
      context.cache.clear();
    }
    _contexts.clear();
  }
}

class TmdbClient
    implements
        ITmdbClient,
        ITmdbClientCapabilities,
        ITmdbSeasonCatalogCapabilities,
        ITmdbEpisodeGroupCapabilities,
        ITmdbImageCapabilities {
  final String apiKey;
  Dio _dio;
  final TmdbDioFactory? _dioFactory;
  final TmdbProxyRecovery? _recoverProxy;
  final TmdbScrapeCache? _cache;
  Future<bool>? _rebuildingDio;
  String _preferredBaseUrl = TmdbEndpointPolicy.primaryApiBaseUrl;

  TmdbClient({
    required this.apiKey,
    Dio? dio,
    TmdbDioFactory? dioFactory,
    TmdbProxyRecovery? recoverProxy,
    TmdbScrapeCache? cache,
  })  : _dioFactory = dioFactory ?? (dio == null ? _createDefaultDio : null),
        _recoverProxy = recoverProxy ??
            (dio == null ? ProxyManager.recoverOnlineResourceProxy : null),
        _cache = cache,
        _dio = dio ?? (dioFactory ?? _createDefaultDio)();

  static Dio _createDefaultDio() {
    final config = NetworkSettingsConfigFactory.create(
      connectTimeout: const Duration(seconds: 10),
      receiveTimeout: const Duration(seconds: 15),
    );
    final dio = DioFactory.createForConfig(
      config,
      interceptors: const [],
    );
    dio.options.baseUrl = TmdbEndpointPolicy.primaryApiBaseUrl;
    return dio;
  }

  @override
  Future<List<TmdbMetadata>> search(
    String query,
    TmdbMediaType mediaType, {
    String language = 'zh-CN',
  }) async {
    final result = await searchPage(
      query,
      mediaType,
      language: language,
      page: 1,
    );
    return result.results;
  }

  @override
  Future<TmdbSearchPage> searchPage(
    String query,
    TmdbMediaType mediaType, {
    String language = 'zh-CN',
    required int page,
  }) async {
    _validateKey();
    if (page < 1) throw ArgumentError.value(page, 'page', '页码必须大于 0');
    final cache = _cache;
    if (cache != null) {
      return cache.getOrLoad<TmdbSearchPage>(
        _searchCacheKey(query, mediaType, language, page),
        () => _searchPageUncached(
          query,
          mediaType,
          language: language,
          page: page,
        ),
        kind: TmdbScrapeCacheKind.search,
      );
    }
    return _searchPageUncached(
      query,
      mediaType,
      language: language,
      page: page,
    );
  }

  Future<TmdbSearchPage> _searchPageUncached(
    String query,
    TmdbMediaType mediaType, {
    required String language,
    required int page,
  }) async {
    final response = await _withEndpointRecovery(
      (dio, baseUrl) => dio.get<Map<String, dynamic>>(
        '$baseUrl/search/${mediaType == TmdbMediaType.movie ? 'movie' : 'tv'}',
        queryParameters: {
          ..._authenticationQuery,
          'query': query,
          'language': language,
          'include_adult': false,
          'page': page,
        },
        options: _authenticationOptions,
      ),
    );
    final results = response.data?['results'];
    final parsedPage = _asInt(response.data?['page']);
    final parsedTotalPages = _asInt(response.data?['total_pages']);
    return TmdbSearchPage(
      page: parsedPage > 0 ? parsedPage : page,
      totalPages: parsedTotalPages > 0 ? parsedTotalPages : page,
      results: results is! List
          ? const <TmdbMetadata>[]
          : results
              .whereType<Map<Object?, Object?>>()
              .map(
                (item) => _fromJson(
                  Map<String, dynamic>.from(item),
                  mediaType,
                  language,
                ),
              )
              .toList(growable: false),
    );
  }

  @override
  Future<List<String>> alternativeTitles(
    int id,
    TmdbMediaType mediaType, {
    String language = 'zh-CN',
  }) async {
    _validateKey();
    final cache = _cache;
    if (cache != null) {
      return cache.getOrLoad<List<String>>(
        _aliasCacheKey(id, mediaType, language),
        () => _alternativeTitlesUncached(id, mediaType, language: language),
        kind: TmdbScrapeCacheKind.aliases,
      );
    }
    return _alternativeTitlesUncached(id, mediaType, language: language);
  }

  Future<List<String>> _alternativeTitlesUncached(
    int id,
    TmdbMediaType mediaType, {
    required String language,
  }) async {
    final response = await _withEndpointRecovery(
      (dio, baseUrl) => dio.get<Map<String, dynamic>>(
        '$baseUrl/${mediaType == TmdbMediaType.movie ? 'movie' : 'tv'}/$id/alternative_titles',
        queryParameters: <String, dynamic>{
          ..._authenticationQuery,
          'language': language,
        },
        options: _authenticationOptions,
      ),
    );
    final data = response.data;
    final rawTitles = data?['titles'] ?? data?['results'];
    if (rawTitles is! List) return const <String>[];
    final aliases = <String>[];
    for (final item in rawTitles.whereType<Map<Object?, Object?>>()) {
      final title = _asString(item['title']);
      if (title != null && !aliases.contains(title)) aliases.add(title);
    }
    return List<String>.unmodifiable(aliases);
  }

  @override
  Future<TmdbSeasonMetadata> seasonDetails(
    int id,
    int seasonNumber, {
    String language = 'zh-CN',
  }) async {
    _validateKey();
    final cache = _cache;
    if (cache != null) {
      return cache.getOrLoad<TmdbSeasonMetadata>(
        _seasonCacheKey(id, seasonNumber, language),
        () => seasonCatalog(id, seasonNumber, language: language),
        kind: TmdbScrapeCacheKind.details,
        cacheIf: (season) =>
            !season.needsRetry &&
            season.episodes.isNotEmpty &&
            season.episodes.length >= season.episodeCount,
      );
    }
    return seasonCatalog(id, seasonNumber, language: language);
  }

  @override
  Future<TmdbSeasonMetadata> seasonCatalog(
    int id,
    int seasonNumber, {
    String language = 'zh-CN',
    String? originalLanguage,
  }) async {
    if (id <= 0 || seasonNumber < 0) {
      throw ArgumentError('TMDB 剧目或季度号无效');
    }
    var season = await _seasonDetailsForLanguage(
      id,
      seasonNumber,
      language,
    );
    final primaryLanguage = language.split('-').first.toLowerCase();
    final original = originalLanguage?.trim().toLowerCase();
    final fallbacks = [
      if (primaryLanguage != 'en') 'en-US',
      if (original != null &&
          RegExp(r'^[a-z]{2}$').hasMatch(original) &&
          original != primaryLanguage &&
          original != 'en')
        original,
    ];
    for (final fallbackLanguage in fallbacks) {
      try {
        final fallback = await _seasonDetailsForLanguage(
          id,
          seasonNumber,
          fallbackLanguage,
        );
        season = _mergeSeasons([season], [fallback]).single;
      } on Object {
        // 辅助语言仅用于补全资料，保留主语言结果。
      }
    }
    return season;
  }

  @override
  Future<List<TmdbEpisodeGroup>> episodeGroups(int seriesId) async {
    final data = await _episodeGroupRequest('tv/$seriesId/episode_groups');
    final results = data['results'];
    if (_asInt(data['id']) != seriesId || results is! List) {
      throw const FormatException('TMDB 分组目录与剧目不符');
    }
    final seen = <String>{};
    return results
        .whereType<Map<Object?, Object?>>()
        .map(TmdbEpisodeGroup.fromJson)
        .where((group) =>
            group.id.isNotEmpty && group.type > 0 && seen.add(group.id))
        .toList(growable: false);
  }

  @override
  Future<TmdbEpisodeGroup> episodeGroupDetails(
    int seriesId,
    TmdbEpisodeGroup group,
  ) async {
    final data = await _episodeGroupRequest(
      'tv/episode_group/${Uri.encodeComponent(group.id)}',
    );
    final groups = data['groups'];
    if (_asString(data['id']) != group.id ||
        (data['type'] != null && _asInt(data['type']) != group.type) ||
        groups is! List) {
      throw const FormatException('TMDB 分组详情与目录不符');
    }
    final entries = <TmdbEpisodeGroupEntry>[];
    for (final section in groups.whereType<Map<Object?, Object?>>()) {
      final episodes = section['episodes'];
      if (episodes is! List) continue;
      for (final episode in episodes.whereType<Map<Object?, Object?>>()) {
        if (episode['show_id'] != null &&
            _asInt(episode['show_id']) != seriesId) {
          continue;
        }
        final entry = TmdbEpisodeGroupEntry.tryParse({
          'episodeId': episode['id'],
          'seasonNumber': episode['season_number'],
          'episodeNumber': episode['episode_number'],
          'groupOrder': section['order'],
          'groupName': section['name'],
          'order': episode['order'],
        });
        if (entry != null) entries.add(entry);
      }
    }
    final episodeCount =
        TmdbSeasonMetadata.parseNumber(data['episode_count']) ??
            group.episodeCount;
    final groupCount =
        TmdbSeasonMetadata.parseNumber(data['group_count']) ?? group.groupCount;
    if (entries.isEmpty ||
        entries.length < (episodeCount ?? 0) ||
        groups.length < (groupCount ?? 0)) {
      throw const FormatException('TMDB 返回的分组剧集不完整');
    }
    return TmdbEpisodeGroup(
      id: group.id,
      name: _asString(data['name']) ?? group.name,
      type: group.type,
      episodeCount: episodeCount,
      groupCount: groupCount,
      entries: entries,
    );
  }

  Future<Map<String, dynamic>> _episodeGroupRequest(String path) async {
    _validateKey();
    final response = await _withEndpointRecovery(
      (dio, baseUrl) => dio.get<Map<String, dynamic>>(
        '$baseUrl/$path',
        queryParameters: _authenticationQuery,
        options: _authenticationOptions,
      ),
    );
    return response.data ?? const {};
  }

  List<String> _titleAliases(
    String primary,
    String other,
    List<String> existing,
    List<String> additional,
  ) {
    final resolved = _hasText(primary) ? primary : other;
    return _mergeStrings(existing, [...additional, other])
        .where((value) => value != resolved)
        .toList(growable: false);
  }

  bool _conflictingIds(int primary, int fallback) {
    return primary > 0 && fallback > 0 && primary != fallback;
  }

  @override
  Future<TmdbMetadata> details(
    int id,
    TmdbMediaType mediaType, {
    String language = 'zh-CN',
  }) async {
    _validateKey();
    final cache = _cache;
    if (cache != null) {
      return cache.getOrLoad<TmdbMetadata>(
        _detailsCacheKey(id, mediaType, language),
        () => _detailsUncached(id, mediaType, language: language),
        kind: TmdbScrapeCacheKind.details,
      );
    }
    return _detailsUncached(id, mediaType, language: language);
  }

  @override
  Future<TmdbImageSet> images(
    int id,
    TmdbMediaType mediaType, {
    int? seasonNumber,
    int? episodeNumber,
    String language = 'zh-CN',
  }) async {
    _validateKey();
    if (id <= 0) throw ArgumentError.value(id, 'id', 'TMDB ID 必须大于 0');
    if (episodeNumber != null && seasonNumber == null) {
      throw ArgumentError('查询单集图片时必须同时提供季度号');
    }
    final cache = _cache;
    final key = _imagesCacheKey(
      id,
      mediaType,
      language,
      seasonNumber: seasonNumber,
      episodeNumber: episodeNumber,
    );
    if (cache != null) {
      return cache.getOrLoad<TmdbImageSet>(
        key,
        () => _imagesUncached(
          id,
          mediaType,
          seasonNumber: seasonNumber,
          episodeNumber: episodeNumber,
          language: language,
        ),
        kind: TmdbScrapeCacheKind.images,
      );
    }
    return _imagesUncached(
      id,
      mediaType,
      seasonNumber: seasonNumber,
      episodeNumber: episodeNumber,
      language: language,
    );
  }

  Future<TmdbImageSet> _imagesUncached(
    int id,
    TmdbMediaType mediaType, {
    int? seasonNumber,
    int? episodeNumber,
    required String language,
  }) async {
    final mediaPath = mediaType == TmdbMediaType.movie ? 'movie' : 'tv';
    final path = episodeNumber != null
        ? '$mediaPath/$id/season/$seasonNumber/episode/$episodeNumber/images'
        : seasonNumber != null
            ? '$mediaPath/$id/season/$seasonNumber/images'
            : '$mediaPath/$id/images';
    final response = await _withEndpointRecovery(
      (dio, baseUrl) => dio.get<Map<String, dynamic>>(
        '$baseUrl/$path',
        queryParameters: <String, dynamic>{
          ..._authenticationQuery,
          'language': language,
          'include_image_language': '$language,en-US,null',
        },
        options: _authenticationOptions,
      ),
    );
    return TmdbImageSet.fromJson(response.data ?? const <String, dynamic>{});
  }

  Future<TmdbMetadata> _detailsUncached(
    int id,
    TmdbMediaType mediaType, {
    required String language,
  }) async {
    final primary = await _detailsForLanguage(id, mediaType, language);
    if (language == 'en-US') {
      return _completeOriginalLanguagePoster(primary, language);
    }
    TmdbMetadata fallback;
    try {
      // 中文详情可能缺少类型或季度字段，英文详情只作为补充来源。
      fallback = await _detailsForLanguage(id, mediaType, 'en-US');
    } on Object {
      // 中文详情已经可用时，英文补充失败不能阻断本地播放和刮削。
      return _completeOriginalLanguagePoster(primary, language);
    }
    final merged = primary.copyWith(
      title: _hasText(primary.title) ? primary.title : fallback.title,
      aliases: _titleAliases(
          primary.title, fallback.title, primary.aliases, fallback.aliases),
      overview:
          _hasText(primary.overview) ? primary.overview : fallback.overview,
      posterUrl:
          _hasText(primary.posterUrl) ? primary.posterUrl : fallback.posterUrl,
      backdropUrl: _hasText(primary.backdropUrl)
          ? primary.backdropUrl
          : fallback.backdropUrl,
      genres: _mergeGenres(primary.genres, fallback.genres),
      seasons: _mergeSeasons(primary.seasons, fallback.seasons),
      cast: _mergePeople(primary.cast, fallback.cast),
      directors: _mergePeople(primary.directors, fallback.directors),
      similar: _mergeSimilar(primary.similar, fallback.similar),
      popularity: primary.popularity ?? fallback.popularity,
      voteCount: primary.voteCount ?? fallback.voteCount,
    );
    return _completeOriginalLanguagePoster(merged, language);
  }

  Future<TmdbMetadata> _completeOriginalLanguagePoster(
    TmdbMetadata metadata,
    String requestedLanguage,
  ) async {
    if (_hasText(metadata.posterUrl)) return metadata;
    final originalLanguage = metadata.originalLanguage?.trim();
    if (!_hasText(originalLanguage) ||
        originalLanguage!.toLowerCase() ==
            requestedLanguage.split('-').first.toLowerCase()) {
      return metadata;
    }
    try {
      final original = await _detailsForLanguage(
        metadata.id,
        metadata.mediaType,
        originalLanguage,
      );
      if (_hasText(original.posterUrl)) {
        return metadata.copyWith(posterUrl: original.posterUrl);
      }
    } on Object catch (error) {
      // 原语言海报是可选补充，查询失败不应中断已经读取成功的详情。
      AppLogger().w(
        'TMDB: 原语言海报补充失败 id=${metadata.id} '
        'errorType=${error.runtimeType}',
      );
    }
    return metadata;
  }

  Future<TmdbSeasonMetadata> _seasonDetailsForLanguage(
    int id,
    int seasonNumber,
    String language,
  ) async {
    _validateKey();
    final response = await _withEndpointRecovery(
      (dio, baseUrl) => dio.get<Map<String, dynamic>>(
        '$baseUrl/tv/$id/season/$seasonNumber',
        queryParameters: <String, dynamic>{
          ..._authenticationQuery,
          'language': language,
        },
        options: _authenticationOptions,
      ),
    );
    final data = response.data;
    if (data == null ||
        TmdbSeasonMetadata.parseNumber(data['season_number']) != seasonNumber ||
        data['episodes'] is! List) {
      throw const FormatException('TMDB 返回的季度或逐集资料无效');
    }
    return _seasonFromJson(data, seriesId: id);
  }

  Future<TmdbMetadata> _detailsForLanguage(
    int id,
    TmdbMediaType mediaType,
    String language,
  ) async {
    _validateKey();
    final response = await _withEndpointRecovery(
      (dio, baseUrl) => dio.get<Map<String, dynamic>>(
        '$baseUrl/${mediaType == TmdbMediaType.movie ? 'movie' : 'tv'}/$id',
        queryParameters: {
          ..._authenticationQuery,
          'language': language,
          'append_to_response': 'credits,similar',
        },
        options: _authenticationOptions,
      ),
    );
    final data = response.data;
    if (data == null || _asInt(data['id']) != id) {
      throw const FormatException('TMDB 详情与所选作品不符');
    }
    return _fromJson(data, mediaType, language);
  }

  TmdbMetadata _fromJson(
    Map<String, dynamic> json,
    TmdbMediaType mediaType,
    String language,
  ) {
    return TmdbMetadata(
      id: _asInt(json['id']),
      mediaType: mediaType,
      title: _asString(
              json[mediaType == TmdbMediaType.movie ? 'title' : 'name']) ??
          '',
      originalTitle: _asString(json[mediaType == TmdbMediaType.movie
          ? 'original_title'
          : 'original_name']),
      originalLanguage: _asString(json['original_language']),
      overview: _asString(json['overview']),
      releaseDate: _asString(json[mediaType == TmdbMediaType.movie
          ? 'release_date'
          : 'first_air_date']),
      rating: _asDouble(json['vote_average']),
      popularity: _asDouble(json['popularity']),
      voteCount: _asNullableInt(json['vote_count']),
      posterUrl: _asString(json['poster_path']),
      backdropUrl: _asString(json['backdrop_path']),
      language: language,
      matchedAt: DateTime.now(),
      matchConfidence: 0,
      genres: _genreNames(json['genres']),
      seasons: _seasonsFromJson(json, mediaType),
      cast: _castFromJson(json['credits']),
      directors: _directorsFromJson(json['credits']),
      similar: _similarFromJson(json['similar'], mediaType),
    );
  }

  List<TmdbPersonMetadata> _castFromJson(Object? value) {
    if (value is! Map) return const <TmdbPersonMetadata>[];
    final cast = value['cast'];
    if (cast is! List) return const <TmdbPersonMetadata>[];
    return cast
        .whereType<Map<Object?, Object?>>()
        .map(TmdbPersonMetadata.fromJson)
        .where((person) => person.id > 0 && person.name.isNotEmpty)
        .take(20)
        .toList(growable: false);
  }

  List<TmdbPersonMetadata> _directorsFromJson(Object? value) {
    if (value is! Map) return const <TmdbPersonMetadata>[];
    final crew = value['crew'];
    if (crew is! List) return const <TmdbPersonMetadata>[];
    return crew
        .whereType<Map<Object?, Object?>>()
        .where((item) => _asString(item['job']) == 'Director')
        .map(TmdbPersonMetadata.fromJson)
        .where((person) => person.id > 0 && person.name.isNotEmpty)
        .take(10)
        .toList(growable: false);
  }

  List<TmdbSimilarMetadata> _similarFromJson(
    Object? value,
    TmdbMediaType fallbackMediaType,
  ) {
    if (value is! Map) return const <TmdbSimilarMetadata>[];
    final results = value['results'];
    if (results is! List) return const <TmdbSimilarMetadata>[];
    return results
        .whereType<Map<Object?, Object?>>()
        .map(
          (item) => TmdbSimilarMetadata.fromJson(
            item,
            fallbackMediaType: fallbackMediaType,
          ),
        )
        .where((item) => item.id > 0 && item.title.isNotEmpty)
        .take(20)
        .toList(growable: false);
  }

  List<String> _genreNames(Object? value) {
    if (value is! List) return const <String>[];
    final result = <String>[];
    for (final raw in value.whereType<Map<Object?, Object?>>()) {
      final name = _asString(raw['name']);
      if (name != null && !result.contains(name)) result.add(name);
    }
    return List<String>.unmodifiable(result);
  }

  List<TmdbSeasonMetadata> _seasonsFromJson(
    Map<String, dynamic> json,
    TmdbMediaType mediaType,
  ) {
    final rawSeasons = json['seasons'];
    if (mediaType != TmdbMediaType.tv || rawSeasons is! List) {
      return const <TmdbSeasonMetadata>[];
    }
    final seasons = rawSeasons
        .whereType<Map<Object?, Object?>>()
        .map(
          (value) => _seasonFromJson(
            Map<String, dynamic>.from(value),
            seriesId: _asInt(json['id']),
          ),
        )
        .where((value) => value.seasonNumber >= 0)
        .toList(growable: false)
      ..sort(
        (first, second) => first.seasonNumber.compareTo(second.seasonNumber),
      );
    return seasons;
  }

  TmdbSeasonMetadata _seasonFromJson(
    Map<String, dynamic> json, {
    required int seriesId,
  }) {
    final seasonNumber =
        TmdbSeasonMetadata.parseNumber(json['season_number']) ?? -1;
    final episodes =
        _episodesFromJson(json['episodes'], seriesId, seasonNumber);
    final parsedEpisodeCount = _asInt(json['episode_count']);
    return TmdbSeasonMetadata(
      id: _asInt(json['id']),
      seasonNumber: seasonNumber,
      name: _asString(json['name']) ?? '',
      episodeCount:
          parsedEpisodeCount > 0 ? parsedEpisodeCount : episodes.length,
      overview: _asString(json['overview']),
      airDate: _asString(json['air_date']),
      posterUrl: _asString(json['poster_path']),
      episodes: episodes,
    );
  }

  List<TmdbEpisodeMetadata> _episodesFromJson(
      Object? value, int seriesId, int seasonNumber) {
    if (value is! List) return const <TmdbEpisodeMetadata>[];
    final episodes = value
        .whereType<Map<Object?, Object?>>()
        .where((raw) =>
            (raw['show_id'] == null || _asInt(raw['show_id']) == seriesId) &&
            (raw['season_number'] == null ||
                TmdbSeasonMetadata.parseNumber(raw['season_number']) ==
                    seasonNumber))
        .map((raw) {
          final json = Map<String, dynamic>.from(raw);
          return TmdbEpisodeMetadata(
            id: _asInt(json['id']),
            episodeNumber: _asInt(json['episode_number']),
            name: _asString(json['name']) ?? '',
            runtime:
                _asInt(json['runtime']) > 0 ? _asInt(json['runtime']) : null,
            overview: _asString(json['overview']),
            airDate: _asString(json['air_date']),
            stillUrl: _asString(json['still_path']),
            rating: _asDouble(json['vote_average']),
          );
        })
        .where((episode) => episode.episodeNumber > 0)
        .toList(growable: false)
      ..sort(
        (first, second) => first.episodeNumber.compareTo(second.episodeNumber),
      );
    return episodes;
  }

  List<TmdbSeasonMetadata> _mergeSeasons(
    List<TmdbSeasonMetadata> primary,
    List<TmdbSeasonMetadata> fallback,
  ) {
    final mergedByNumber = <int, TmdbSeasonMetadata>{
      for (final season in primary) season.seasonNumber: season,
    };
    for (final fallbackSeason in fallback) {
      final season = mergedByNumber[fallbackSeason.seasonNumber];
      if (season == null) {
        mergedByNumber[fallbackSeason.seasonNumber] = fallbackSeason;
        continue;
      }
      if (_conflictingIds(season.id, fallbackSeason.id)) continue;
      mergedByNumber[fallbackSeason.seasonNumber] = season.copyWith(
        id: season.id > 0 ? season.id : fallbackSeason.id,
        name: _hasText(season.name) ? season.name : fallbackSeason.name,
        aliases: _titleAliases(season.name, fallbackSeason.name, season.aliases,
            fallbackSeason.aliases),
        episodeCount: season.episodeCount > 0
            ? season.episodeCount
            : fallbackSeason.episodeCount,
        overview: _hasText(season.overview)
            ? season.overview
            : fallbackSeason.overview,
        airDate:
            _hasText(season.airDate) ? season.airDate : fallbackSeason.airDate,
        posterUrl: _hasText(season.posterUrl)
            ? season.posterUrl
            : fallbackSeason.posterUrl,
        episodes: _mergeEpisodes(
          season.episodes,
          fallbackSeason.episodes,
        ),
      );
    }
    final seasons = mergedByNumber.values.toList(growable: false)
      ..sort(
        (first, second) => first.seasonNumber.compareTo(second.seasonNumber),
      );
    return seasons;
  }

  List<TmdbEpisodeMetadata> _mergeEpisodes(
    List<TmdbEpisodeMetadata> primary,
    List<TmdbEpisodeMetadata> fallback,
  ) {
    final mergedByNumber = <int, TmdbEpisodeMetadata>{
      for (final episode in primary) episode.episodeNumber: episode,
    };
    for (final fallbackEpisode in fallback) {
      final episode = mergedByNumber[fallbackEpisode.episodeNumber];
      if (episode == null) {
        mergedByNumber[fallbackEpisode.episodeNumber] = fallbackEpisode;
        continue;
      }
      if (_conflictingIds(episode.id, fallbackEpisode.id)) continue;
      mergedByNumber[fallbackEpisode.episodeNumber] = episode.copyWith(
        id: episode.id > 0 ? episode.id : fallbackEpisode.id,
        name: _hasText(episode.name) ? episode.name : fallbackEpisode.name,
        aliases: _titleAliases(episode.name, fallbackEpisode.name,
            episode.aliases, fallbackEpisode.aliases),
        runtime: episode.runtime ?? fallbackEpisode.runtime,
        overview: _hasText(episode.overview)
            ? episode.overview
            : fallbackEpisode.overview,
        airDate: _hasText(episode.airDate)
            ? episode.airDate
            : fallbackEpisode.airDate,
        stillUrl: _hasText(episode.stillUrl)
            ? episode.stillUrl
            : fallbackEpisode.stillUrl,
        rating: episode.rating ?? fallbackEpisode.rating,
      );
    }
    final episodes = mergedByNumber.values.toList(growable: false)
      ..sort(
        (first, second) => first.episodeNumber.compareTo(second.episodeNumber),
      );
    return episodes;
  }

  List<String> _mergeGenres(
    List<String> primary,
    List<String> fallback,
  ) {
    final result = <String>[];
    for (final genre in <String>[...primary, ...fallback]) {
      final normalized = genre.trim();
      if (normalized.isEmpty || result.contains(normalized)) continue;
      result.add(normalized);
    }
    return List<String>.unmodifiable(result);
  }

  List<String> _mergeStrings(List<String> primary, List<String> fallback) {
    final result = <String>[];
    for (final value in <String>[...primary, ...fallback]) {
      final normalized = value.trim();
      if (normalized.isEmpty || result.contains(normalized)) continue;
      result.add(normalized);
    }
    return List<String>.unmodifiable(result);
  }

  List<TmdbPersonMetadata> _mergePeople(
    List<TmdbPersonMetadata> primary,
    List<TmdbPersonMetadata> fallback,
  ) {
    final result = <TmdbPersonMetadata>[];
    final seen = <int>{};
    for (final person in <TmdbPersonMetadata>[...primary, ...fallback]) {
      if (person.id <= 0 || !seen.add(person.id)) continue;
      if (person.name.trim().isEmpty) continue;
      result.add(person);
    }
    return List<TmdbPersonMetadata>.unmodifiable(result.take(20));
  }

  List<TmdbSimilarMetadata> _mergeSimilar(
    List<TmdbSimilarMetadata> primary,
    List<TmdbSimilarMetadata> fallback,
  ) {
    final result = <TmdbSimilarMetadata>[];
    final seen = <String>{};
    for (final item in <TmdbSimilarMetadata>[...primary, ...fallback]) {
      final key = '${item.mediaType.name}:${item.id}';
      if (item.id <= 0 || item.title.trim().isEmpty || !seen.add(key)) {
        continue;
      }
      result.add(item);
    }
    return List<TmdbSimilarMetadata>.unmodifiable(result.take(20));
  }

  Future<T> _withEndpointRecovery<T>(
    Future<T> Function(Dio dio, String baseUrl) request,
  ) async {
    final firstBaseUrl = _preferredBaseUrl;
    try {
      return await request(_dio, firstBaseUrl);
    } on DioException catch (firstError) {
      if (!TmdbEndpointPolicy.canTryAnotherEndpoint(firstError)) rethrow;

      final secondBaseUrl = firstBaseUrl == TmdbEndpointPolicy.primaryApiBaseUrl
          ? TmdbEndpointPolicy.fallbackApiBaseUrl
          : TmdbEndpointPolicy.primaryApiBaseUrl;
      try {
        final result = await request(_dio, secondBaseUrl);
        _preferredBaseUrl = secondBaseUrl;
        AppLogger().i(
          'TMDB: 已切换官方端点 ${Uri.parse(secondBaseUrl).host}',
        );
        return result;
      } on DioException catch (secondError, secondStackTrace) {
        if (!TmdbEndpointPolicy.canTryAnotherEndpoint(secondError)) rethrow;

        final recoverProxy = _recoverProxy;
        final dioFactory = _dioFactory;
        if (recoverProxy == null || dioFactory == null) {
          Error.throwWithStackTrace(secondError, secondStackTrace);
        }

        bool recovered;
        try {
          recovered = await _recoverAndRebuild(recoverProxy, dioFactory);
        } catch (recoveryError, recoveryStackTrace) {
          AppLogger().w(
            'TMDB: 代理恢复失败',
            error: recoveryError,
            stackTrace: recoveryStackTrace,
          );
          Error.throwWithStackTrace(secondError, secondStackTrace);
        }
        if (!recovered) {
          Error.throwWithStackTrace(secondError, secondStackTrace);
        }
        _preferredBaseUrl = TmdbEndpointPolicy.primaryApiBaseUrl;
        return request(_dio, _preferredBaseUrl);
      }
    }
  }

  Future<bool> _recoverAndRebuild(
    TmdbProxyRecovery recoverProxy,
    TmdbDioFactory dioFactory,
  ) {
    final rebuildingDio = _rebuildingDio;
    if (rebuildingDio != null) return rebuildingDio;

    final task = _recoverAndRebuildOnce(recoverProxy, dioFactory);
    _rebuildingDio = task;
    return task.whenComplete(() {
      if (identical(_rebuildingDio, task)) {
        _rebuildingDio = null;
      }
    });
  }

  Future<bool> _recoverAndRebuildOnce(
    TmdbProxyRecovery recoverProxy,
    TmdbDioFactory dioFactory,
  ) async {
    if (!await recoverProxy()) return false;

    final previousDio = _dio;
    final replacementDio = dioFactory();
    _dio = replacementDio;
    if (!identical(previousDio, replacementDio)) {
      previousDio.close(force: true);
    }
    return true;
  }

  void _validateKey() {
    if (apiKey.trim().isEmpty) {
      throw StateError('请先在设置中填写 TMDB API Key');
    }
  }

  bool get _usesBearerToken =>
      apiKey.trim().startsWith('eyJ') || apiKey.trim().length > 64;

  Map<String, dynamic> get _authenticationQuery =>
      _usesBearerToken ? const {} : {'api_key': apiKey.trim()};

  Options? get _authenticationOptions => _usesBearerToken
      ? Options(headers: {'Authorization': 'Bearer ${apiKey.trim()}'})
      : null;

  bool _hasText(String? value) => value != null && value.trim().isNotEmpty;

  int _asInt(Object? value) => value is num ? value.toInt() : 0;
  int? _asNullableInt(Object? value) => value is num ? value.toInt() : null;
  double? _asDouble(Object? value) => value is num ? value.toDouble() : null;
  String? _asString(Object? value) {
    final text = value?.toString().trim();
    return text == null || text.isEmpty ? null : text;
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

  static String _seasonCacheKey(int id, int seasonNumber, String language) {
    return 'details|season|$language|$id|$seasonNumber';
  }

  static String _detailsCacheKey(
    int id,
    TmdbMediaType mediaType,
    String language,
  ) {
    return 'details|${mediaType.name}|$language|$id';
  }

  static String _imagesCacheKey(
    int id,
    TmdbMediaType mediaType,
    String language, {
    int? seasonNumber,
    int? episodeNumber,
  }) {
    return 'images|${mediaType.name}|$language|$id|'
        'season:${seasonNumber ?? ""}|episode:${episodeNumber ?? ""}';
  }

  static String _normalizeQuery(String value) =>
      value.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
}

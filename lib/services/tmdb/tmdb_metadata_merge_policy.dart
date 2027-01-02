import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_options.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_subject.dart';

class TmdbMetadataMergePolicy {
  const TmdbMetadataMergePolicy();

  TmdbMetadata merge({
    TmdbMetadata? existing,
    required TmdbMetadata fetched,
    required TmdbScrapeOptions options,
    TmdbFieldLocks locks = const TmdbFieldLocks(),
    required double matchConfidence,
    Set<int> existingSeasons = const <int>{},
  }) {
    if (existing?.id != fetched.id ||
        existing?.mediaType != fetched.mediaType) {
      existing = null;
    }
    final preserveTitle =
        existing != null && (locks.title || !options.overwriteTitle);
    final preserveOverview =
        existing != null && (locks.overview || !options.overwriteOverview);
    final preservePoster =
        existing != null && (locks.poster || !options.overwritePoster);
    // existingSeasons 表示用户拥有的季，不能裁剪用于匹配的 TMDB 参考目录。
    final previous = <int, TmdbSeasonMetadata>{
      for (final season in existing?.seasons ?? const <TmdbSeasonMetadata>[])
        season.seasonNumber: season,
    };
    // 目录为空时保留真实的旧资料，但不复活已经从新目录移除的空白重试占位季。
    final catalog = fetched.seasons.isEmpty
        ? previous.values.where((season) =>
            !season.needsRetry ||
            season.id > 0 ||
            season.episodeCount > 0 ||
            season.episodes.isNotEmpty)
        : fetched.seasons;
    final resolvedSeasons = <TmdbSeasonMetadata>[
      if (fetched.mediaType == TmdbMediaType.tv)
        for (final season in catalog)
          if (season.seasonNumber >= 0)
            mergeSeason(
              season,
              previous[season.seasonNumber],
              preservePosters: !options.fetchPoster || preservePoster,
              scrapeEpisodeNames: options.scrapeEpisodeNames,
            ),
    ]..sort((a, b) => a.seasonNumber.compareTo(b.seasonNumber));

    return TmdbMetadata(
      id: fetched.id,
      mediaType: fetched.mediaType,
      title: preserveTitle ? existing.title : fetched.title,
      originalTitle:
          preserveTitle ? existing.originalTitle : fetched.originalTitle,
      overview: preserveOverview ? existing.overview : fetched.overview,
      releaseDate: fetched.releaseDate,
      originalLanguage: fetched.originalLanguage ?? existing?.originalLanguage,
      rating: fetched.rating ?? existing?.rating,
      aliases:
          _mergeStrings(existing?.aliases ?? const <String>[], fetched.aliases),
      popularity: fetched.popularity ?? existing?.popularity,
      voteCount: fetched.voteCount ?? existing?.voteCount,
      posterUrl: options.fetchPoster
          ? (preservePoster ? existing.posterUrl : fetched.posterUrl)
          : existing?.posterUrl,
      backdropUrl:
          options.fetchBackdrop ? fetched.backdropUrl : existing?.backdropUrl,
      language: fetched.language,
      matchedAt: fetched.matchedAt,
      matchConfidence: matchConfidence,
      genres: fetched.genres,
      seasons: resolvedSeasons,
      episodeGroups: fetched.episodeGroups.isNotEmpty
          ? fetched.episodeGroups
          : existing?.episodeGroups ?? const [],
      cast: fetched.cast.isEmpty ? existing?.cast ?? const [] : fetched.cast,
      directors: fetched.directors.isEmpty
          ? existing?.directors ?? const []
          : fetched.directors,
      similar: fetched.similar.isEmpty
          ? existing?.similar ?? const []
          : fetched.similar,
      imageOverride: existing?.imageOverride ?? fetched.imageOverride,
    );
  }

  TmdbSeasonMetadata mergeSeason(
    TmdbSeasonMetadata fetched,
    TmdbSeasonMetadata? existing, {
    bool preservePosters = false,
    bool scrapeEpisodeNames = true,
  }) {
    if (existing != null &&
        (existing.seasonNumber != fetched.seasonNumber ||
            _differentIds(existing.id, fetched.id))) {
      existing = null;
    }
    if (existing == null && !preservePosters && scrapeEpisodeNames) {
      return fetched;
    }
    final previousEpisodes =
        existing?.episodes ?? const <TmdbEpisodeMetadata>[];
    final posterUrl = preservePosters
        ? existing?.posterUrl
        : fetched.posterUrl ?? existing?.posterUrl;
    return TmdbSeasonMetadata(
      id: fetched.id > 0 ? fetched.id : existing?.id ?? 0,
      seasonNumber: fetched.seasonNumber,
      name:
          fetched.name.trim().isNotEmpty ? fetched.name : existing?.name ?? '',
      aliases: _mergeStrings(fetched.aliases, existing?.aliases ?? const []),
      needsRetry: fetched.needsRetry,
      episodeCount: fetched.episodeCount > 0 || !fetched.needsRetry
          ? fetched.episodeCount
          : existing?.episodeCount ?? 0,
      overview: fetched.overview ?? existing?.overview,
      airDate: fetched.airDate ?? existing?.airDate,
      posterUrl: posterUrl,
      posterCachePath: preservePosters
          ? existing?.posterCachePath
          : fetched.posterCachePath ??
              (existing?.posterUrl == posterUrl
                  ? existing?.posterCachePath
                  : null),
      episodes: _mergeEpisodes(
        fetched,
        previousEpisodes,
        scrapeEpisodeNames: scrapeEpisodeNames,
      ),
      imageOverride: existing != null && !existing.imageOverride.isEmpty
          ? existing.imageOverride
          : fetched.imageOverride,
    );
  }

  List<TmdbEpisodeMetadata> _mergeEpisodes(
    TmdbSeasonMetadata season,
    List<TmdbEpisodeMetadata> existing, {
    required bool scrapeEpisodeNames,
  }) {
    final byNumber = {for (final item in existing) item.episodeNumber: item};
    // 完整响应可以删除 TMDB 已撤销的集，失败或摘要响应继续沿用旧资料。
    final merged = <int, TmdbEpisodeMetadata>{
      if (season.needsRetry || season.episodes.length < season.episodeCount)
        ...byNumber,
    };
    for (final episode in season.episodes) {
      final previous = byNumber[episode.episodeNumber];
      if (previous == null || _differentIds(previous.id, episode.id)) {
        merged[episode.episodeNumber] = episode;
        continue;
      }
      merged[episode.episodeNumber] = episode.copyWith(
        id: episode.id > 0 ? episode.id : previous.id,
        name: episode.name.trim().isEmpty ? previous.name : episode.name,
        aliases: _mergeStrings(episode.aliases, previous.aliases),
        runtime: episode.runtime ?? previous.runtime,
        overview: episode.overview ?? previous.overview,
        airDate: episode.airDate ?? previous.airDate,
        stillUrl: episode.stillUrl ?? previous.stillUrl,
        rating: episode.rating ?? previous.rating,
        imageOverride: previous.imageOverride.isEmpty
            ? episode.imageOverride
            : previous.imageOverride,
      );
    }
    final result = merged.values.toList(growable: false)
      ..sort((a, b) => a.episodeNumber.compareTo(b.episodeNumber));
    if (scrapeEpisodeNames) return result;
    // 设置只控制展示，匹配仍可使用别名核实原始文件。
    return [
      for (final episode in result)
        episode.copyWith(
          name: '',
          aliases: _mergeStrings(episode.aliases, [episode.name]),
        ),
    ];
  }

  bool _differentIds(int a, int b) => a > 0 && b > 0 && a != b;

  List<String> _mergeStrings(List<String> first, List<String> second) {
    final result = <String>[];
    for (final value in <String>[...first, ...second]) {
      final normalized = value.trim();
      if (normalized.isNotEmpty && !result.contains(normalized)) {
        result.add(normalized);
      }
    }
    return List<String>.unmodifiable(result);
  }
}

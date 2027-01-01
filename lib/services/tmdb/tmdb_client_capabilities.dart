import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/modules/local/tmdb_image_metadata.dart';

abstract interface class ITmdbClientCapabilities {
  Future<TmdbSearchPage> searchPage(
    String query,
    TmdbMediaType mediaType, {
    String language = 'zh-CN',
    required int page,
  });

  Future<List<String>> alternativeTitles(
    int id,
    TmdbMediaType mediaType, {
    String language = 'zh-CN',
  });

  Future<TmdbSeasonMetadata> seasonDetails(
    int id,
    int seasonNumber, {
    String language = 'zh-CN',
  });
}

/// 直接获取指定语言、英文和原语言的资料，缓存由全季刮削入口管理。
abstract interface class ITmdbSeasonCatalogCapabilities {
  Future<TmdbSeasonMetadata> seasonCatalog(
    int id,
    int seasonNumber, {
    String language = 'zh-CN',
    String? originalLanguage,
  });
}

/// 分组接口独立于普通剧集接口，缺少该能力时仍可使用标准季集号。
abstract interface class ITmdbEpisodeGroupCapabilities {
  Future<List<TmdbEpisodeGroup>> episodeGroups(int seriesId);

  Future<TmdbEpisodeGroup> episodeGroupDetails(
    int seriesId,
    TmdbEpisodeGroup group,
  );
}

/// TMDB 图片接口的可选能力，独立于基础客户端接口，避免破坏现有测试客户端。
abstract interface class ITmdbImageCapabilities {
  Future<TmdbImageSet> images(
    int id,
    TmdbMediaType mediaType, {
    int? seasonNumber,
    int? episodeNumber,
    String language = 'zh-CN',
  });
}

class TmdbSearchPage {
  const TmdbSearchPage({
    required this.page,
    required this.totalPages,
    required this.results,
  });

  final int page;
  final int totalPages;
  final List<TmdbMetadata> results;
}

export 'package:kanyingyin/services/tmdb/tmdb_prepared_search.dart'
    show TmdbMatchDraft;

import 'package:kanyingyin/services/tmdb/tmdb_prepared_search.dart';
import 'package:kanyingyin/services/tmdb/tmdb_resource_name_cleaner.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_options.dart';
import 'package:kanyingyin/services/media_name_analyzer.dart';
import 'package:kanyingyin/modules/media/media_name_analysis.dart';

class CloudMediaNameParser {
  const CloudMediaNameParser({
    TmdbResourceNameCleaner cleaner = const TmdbResourceNameCleaner(),
  }) : _cleaner = cleaner;

  final TmdbResourceNameCleaner _cleaner;
  static const _nameAnalyzer = MediaNameAnalyzer();

  static final RegExp _seasonEpisodePattern = RegExp(
    r'\bS(\d{1,2})(?:E(\d{1,3}))?\b',
    caseSensitive: false,
  );
  static final RegExp _chineseSeasonPattern = RegExp(r'第\s*(\d{1,2})\s*季');
  static final RegExp _chineseNamedSeasonPattern = RegExp(
    r'第\s*([零〇一二两三四五六七八九十]{1,3})\s*季',
    unicode: true,
  );
  static final RegExp _englishSeasonPattern = RegExp(
    r'\bSeason\s*(\d{1,2})\b',
    caseSensitive: false,
  );
  static final RegExp _chineseEpisodePattern = RegExp(r'第\s*(\d{1,3})\s*集');
  TmdbMatchDraft parse({
    required String originalName,
    required bool isDirectory,
    String? preferredTitle,
  }) {
    final source = originalName.trim();
    final preferred = preferredTitle?.trim();
    final analysis = _nameAnalyzer.analyze(source, isDirectory: isDirectory);
    // 站点前缀只用于过滤广告资源。用于搜索的目录名仍可从清理后的正文提取季度和年份。
    final parsed = analysis.role == MediaNodeRole.advertisement
        ? _nameAnalyzer.analyze(_cleaner.clean(source),
            isDirectory: isDirectory)
        : analysis;
    final episodeNumber = parsed.isCandidate ? null : parsed.episodeNumber;
    final seasonNumber = parsed.seasonNumber;
    final custom = preferred != null && preferred.isNotEmpty;
    final titleSource = custom
        ? preferred
        : !isDirectory && episodeNumber != null
            ? parsed.titleCandidates.firstOrNull ?? source
            : source;
    final year = (custom
            ? _nameAnalyzer.analyze(preferred, isDirectory: true).year
            : null) ??
        parsed.year;
    final searchTitle =
        _removeYearWhenTitleRemains(_cleanTitle(titleSource), year);
    return TmdbMatchDraft(
      originalName: originalName,
      searchTitle: searchTitle.isEmpty ? source : searchTitle,
      mediaTypeMode: seasonNumber == null && episodeNumber == null
          ? TmdbMediaTypeMode.auto
          : TmdbMediaTypeMode.tv,
      year: year,
      seasonNumber: seasonNumber,
      episodeNumber: episodeNumber,
    );
  }

  String _cleanTitle(String value) {
    return MediaNameAnalyzer.removeEmptyWrappers(_cleaner.clean(value))
        .replaceAll(_seasonEpisodePattern, ' ')
        .replaceAll(_chineseSeasonPattern, ' ')
        .replaceAll(_chineseNamedSeasonPattern, ' ')
        .replaceAll(_englishSeasonPattern, ' ')
        .replaceAll(_chineseEpisodePattern, ' ')
        .replaceAll(
          RegExp(
            r'第\s*[零〇一二两三四五六七八九十\d]{1,4}\s*[话話集幕]',
            unicode: true,
          ),
          ' ',
        )
        .replaceAll(RegExp(r'その\s*\d{1,2}', unicode: true), ' ')
        .replaceAll(RegExp(r'[（(](?:19|20)\d{2}[)）]'), ' ')
        .replaceAll(RegExp(r'全\s*\d+\s*集|全集|完结'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  String _removeYearWhenTitleRemains(String value, int? year) {
    if (year == null) return value;
    final withoutYear = value
        .replaceAll(RegExp('(?<!\\d)$year(?!\\d)'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return withoutYear.isEmpty ? value : withoutYear;
  }
}

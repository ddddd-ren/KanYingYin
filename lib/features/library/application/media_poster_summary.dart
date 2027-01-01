import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/services/cloud/cloud_media_library.dart';
import 'package:path/path.dart' as p;

/// 海报只展示浏览时需要的信息，文件详情和原始片名仍由原有数据提供。
class MediaPosterSummary {
  const MediaPosterSummary({
    this.seasonNumber,
    this.description = '',
    this.rating,
    this.format,
  });

  final int? seasonNumber;
  final String description;
  final double? rating;
  final String? format;

  factory MediaPosterSummary.forSeries(MediaLibrarySeries series) {
    final episodes = series.episodes;
    final movie = (series.mediaType ?? series.tmdbMetadata?.mediaType) ==
        TmdbMediaType.movie;
    final seasons = episodes.map((e) => e.displaySeasonNumber).toSet();
    final season = !movie && seasons.length == 1 ? seasons.single : null;
    final number =
        episodes.length == 1 ? episodes.first.displayEpisodeNumber : null;
    final release = series.tmdbReleaseDate ?? series.tmdbMetadata?.releaseDate;
    final year = RegExp(r'^\d{4}').firstMatch(release ?? '')?.group(0);
    final description = movie
        ? [
            if (year != null) year,
            '电影',
            if (episodes.length > 1) '${episodes.length} 个版本',
          ].join(' · ')
        : [
            if (seasons.nonNulls.length > 1) '${seasons.nonNulls.length} 季',
            if (number != null && number > 0)
              '第 $number 集'
            else if (episodes.isNotEmpty)
              '${episodes.length} 集',
          ].join(' · ');
    return MediaPosterSummary(
      seasonNumber: season,
      description: description,
      rating: series.tmdbRating ?? series.tmdbMetadata?.rating,
      format: _commonFormat(episodes.map((e) => e.name)),
    );
  }

  static String? _commonFormat(Iterable<String> names) {
    String? format;
    for (final name in names) {
      final extension = p.extension(name).replaceFirst('.', '').toUpperCase();
      if (extension.isEmpty || extension.length > 5) return null;
      if (format != null && format != extension) return null;
      format = extension;
    }
    return format;
  }

  List<String> get metadataParts => [
        if (seasonNumber == 0)
          '特别篇'
        else if (seasonNumber != null && seasonNumber! > 0)
          '第 $seasonNumber 季',
        if (description.isNotEmpty) ...description.split(' · '),
        if (rating != null && rating! > 0) '${rating!.toStringAsFixed(1)} ★',
      ];

  // 只移动与已知季号一致的末尾标记，保留用户改名及片名正文中的数字。
  String titleFor(String title) {
    final season = seasonNumber;
    if (season == null || season < 0) return title;
    final suffix =
        RegExp(r'\s+(?:第\s*(\d+)\s*季|[sS](\d+)|特别篇)$').firstMatch(title);
    if (suffix == null || suffix.start == 0) return title;
    final number = int.tryParse(suffix[1] ?? suffix[2] ?? '0');
    return number == season ? title.substring(0, suffix.start) : title;
  }
}

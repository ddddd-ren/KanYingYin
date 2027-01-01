import 'dart:async';

import 'package:flutter/painting.dart';
import 'package:kanyingyin/features/library/application/media_library_category.dart';
import 'package:kanyingyin/features/resource_search/seedhub.dart';
import 'package:kanyingyin/modules/local/tmdb_image_metadata.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/services/tmdb/tmdb_client.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_options.dart';

typedef SeedImageReader = Future<ImageProvider?> Function(Uri uri);

/// 海报墙和详情共享同一次搜索中的图片、匹配请求。新搜索可重新尝试失败的图片。
final class SeedArtwork {
  SeedArtwork({required this.readImage, this.client, this.options});

  final SeedImageReader readImage;
  final ITmdbClient? Function()? client;
  final TmdbScrapeOptions Function()? options;
  final _posters = Expando<Future<ImageProvider?>>();
  final _matches = Expando<Future<TmdbMetadata?>>();

  Future<ImageProvider?> poster(SeedMovie movie) =>
      _posters[movie] ??= _poster(movie);

  Future<ImageProvider?> _poster(SeedMovie movie) async {
    for (final uri in movie.posters) {
      try {
        final image = await readImage(uri);
        if (image != null) return image;
      } on Object {
        // 单张图片失败时仍继续尝试其余候选。
      }
    }
    return _tmdbImage(movie, TmdbImageKind.poster);
  }

  Future<ImageProvider?> backdrop(SeedMovie movie) =>
      _tmdbImage(movie, TmdbImageKind.backdrop);

  Future<ImageProvider?> _tmdbImage(SeedMovie movie, TmdbImageKind kind) async {
    if (client == null || movie.year.isEmpty) return null;
    try {
      final config = options?.call() ?? const TmdbScrapeOptions.defaults();
      final wide = kind == TmdbImageKind.backdrop;
      if (wide ? !config.fetchBackdrop : !config.fetchPoster) return null;
      final result = await (_matches[movie] ??=
          _match(movie, config.language).timeout(const Duration(seconds: 10)));
      final path = normalizeTmdbImagePath(
          wide ? result?.backdropUrl : result?.posterUrl);
      if (path == null || !RegExp(r'^/[\w-]+\.[a-zA-Z0-9]+$').hasMatch(path)) {
        return null;
      }
      final image = TmdbImageCandidate(filePath: path, kind: kind);
      return await readImage(
          Uri.parse(image.url(size: wide ? 'w780' : 'w500')));
    } on Object {
      // 网络、配置或图片不可用时保留原海报和文字，搜索与转存照常进行。
      return null;
    }
  }

  static String _title(String text) => text
      .toLowerCase()
      .replaceAll(RegExp(r'[^\p{L}\p{N}]', unicode: true), '');

  Future<TmdbMetadata?> _match(SeedMovie movie, String language) async {
    final tmdb = client?.call();
    if (tmdb == null) return null;
    final names = {movie.title, movie.original}..remove('');
    final titles = names.map(_title).toSet()..remove('');
    if (titles.isEmpty) return null;
    final film = RegExp(r'剧场版|劇場版|电影版|電影版|\bthe movie\b', caseSensitive: false)
        .hasMatch(names.join(' '));
    final types = switch (movie.category) {
      MediaLibraryCategory.movie => [TmdbMediaType.movie],
      MediaLibraryCategory.tvSeries || MediaLibraryCategory.variety => [
          TmdbMediaType.tv
        ],
      MediaLibraryCategory.anime =>
        film ? [TmdbMediaType.movie] : [TmdbMediaType.tv, TmdbMediaType.movie],
    };
    for (final type in types) {
      for (final query in names) {
        final rows = await tmdb.search(query, type, language: language);
        final matches = <int, TmdbMetadata>{};
        for (final row in rows) {
          if (row.mediaType != type ||
              row.id <= 0 ||
              row.releaseDate?.split('-').first != movie.year) {
            continue;
          }
          final aliases = [row.title, row.originalTitle ?? '', ...row.aliases];
          if (aliases.map(_title).any(titles.contains)) matches[row.id] = row;
        }
        if (matches.length > 1) return null;
        if (matches.isNotEmpty) return matches.values.single;
      }
    }
    return null;
  }
}

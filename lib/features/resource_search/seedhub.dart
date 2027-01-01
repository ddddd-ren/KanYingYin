import 'package:kanyingyin/features/library/application/media_library_category.dart';
import 'package:kanyingyin/modules/cloud/quark/quark_magnet.dart';

enum SeedPage { search, movie, relay }

abstract final class SeedHub {
  static Uri search(String input, {int page = 1}) {
    final query = input.trim();
    if (query.isEmpty ||
        query.length > 120 ||
        query == '.' ||
        query == '..' ||
        query.contains(RegExp(r'[\x00-\x1f/\\]')) ||
        page < 1) {
      throw const FormatException('请输入有效的片名');
    }
    return Uri(
      scheme: 'https',
      host: 'sidhub.cc',
      pathSegments: ['s', query, ''],
      queryParameters: page == 1 ? null : {'page': '$page'},
    );
  }

  static bool trusted(Uri uri) =>
      uri.scheme == 'https' &&
      uri.port == 443 &&
      uri.userInfo.isEmpty &&
      const {'sidhub.cc', 'www.sidhub.cc'}.contains(uri.host);

  static SeedPage? page(Uri uri) {
    if (!trusted(uri)) return null;
    if (RegExp(r'^/s/[^/]+/?$').hasMatch(uri.path)) return SeedPage.search;
    if (RegExp(r'^/movies/\d+/?$').hasMatch(uri.path)) return SeedPage.movie;
    return _relayKey(uri) == null ? null : SeedPage.relay;
  }

  // 片名只是显示信息。识别、去重和跳转核对都使用同一个磁力编号。
  static String? _relayKey(Uri uri) {
    if (uri.path != '/link_start/' && uri.path != '/link_start') return null;
    try {
      final params = uri.queryParametersAll;
      final seeds = params['seed_id'];
      final redirects = params['redirect_to'];
      if (params.containsKey('pan_id')) return null;
      if (seeds != null) {
        if (redirects != null ||
            seeds.length != 1 ||
            !RegExp(r'^[1-9]\d{0,18}$').hasMatch(seeds.single)) {
          return null;
        }
        return 'seed:${seeds.single}';
      }
      if (redirects != null &&
          redirects.length == 1 &&
          RegExp(r'^bt_id_[1-9]\d{0,18}$').hasMatch(redirects.single)) {
        return redirects.single;
      }
    } on FormatException {
      return null;
    }
    return null;
  }

  static bool matchesPage(Uri requested, Uri actual) {
    final kind = page(requested);
    if (kind == null) return false;
    if (kind == SeedPage.relay) {
      final key = _relayKey(requested)!;
      // 仅允许所选 seed_id 的站点中转，不把中转域名用作搜索或详情来源。
      final relayHost = key.startsWith('seed:') &&
          actual.scheme == 'https' &&
          actual.host == 'seedog.cc' &&
          actual.port == 443 &&
          actual.userInfo.isEmpty;
      return (trusted(actual) || relayHost) && _relayKey(actual) == key;
    }
    return trusted(actual) &&
        requested.path == actual.path &&
        requested.queryParameters['page'] == actual.queryParameters['page'];
  }

  static bool allowsNavigation(Uri requested, Uri actual) =>
      switch (page(requested)) {
        SeedPage.relay => matchesPage(requested, actual),
        SeedPage.movie || SeedPage.search => trusted(actual),
        null => false,
      };

  static MagnetLink? relayMagnet(Map<String, Object?> data) {
    final values = switch (data['state']) {
      'magnet' => [data['link']],
      'copy' || 'wait' => data['candidates'],
      _ => null,
    };
    if (values is! List || values.length > 8) return null;
    // 复制按钮和正文可能列出同一磁力的不同写法，多个不同文件不能代选。
    MagnetLink? selected;
    for (final value in values) {
      if (value is! String) return null;
      final link = MagnetLink.tryParse(value);
      if (link == null || selected != null && selected.hash != link.hash) {
        return null;
      }
      selected = link;
    }
    return selected;
  }

  static Uri? poster(String text) {
    if (text.isEmpty || text.length > 2048) return null;
    final uri = Uri.tryParse(text);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.port != 443 ||
        uri.userInfo.isNotEmpty) {
      return null;
    }
    final host = uri.host;
    // 该域名只用于加载站点的静态封面，不放宽页面或磁力中转的来源限制。
    if (host == 'sh1.pcie.pppoe.top') {
      return RegExp(r'^/static/pics/[\w-]+\.(?:jpe?g|webp|png|avif)$',
                  caseSensitive: false)
              .hasMatch(uri.path)
          ? uri
          : null;
    }
    return trusted(uri) ||
            host.endsWith('.sidhub.cc') ||
            host.endsWith('.doubanio.com') ||
            host == 'image.tmdb.org' ||
            host.endsWith('.seedog.cc') ||
            host == 'seedog.cc'
        ? uri
        : null;
  }
}

String _text(Object? value, [int max = 320]) {
  if (value is! String) return '';
  final text = value.replaceAll(RegExp(r'\s+'), ' ').trim();
  return text.length > max ? text.substring(0, max) : text;
}

final class SeedMovie {
  const SeedMovie({
    required this.uri,
    required this.title,
    this.original = '',
    this.year = '',
    this.genres = '',
    this.rating = '',
    this.posters = const [],
    this.category = MediaLibraryCategory.movie,
  });

  final Uri uri;
  final String title;
  final String original;
  final String year;
  final String genres;
  final String rating;
  final List<Uri> posters;
  Uri? get poster => posters.firstOrNull;
  final MediaLibraryCategory category;

  static List<SeedMovie> read(Object? rows) {
    final result = <String, SeedMovie>{};
    if (rows is! List) return [];
    for (final row in rows.whereType<Map<Object?, Object?>>().take(100)) {
      final uri = Uri.tryParse(_text(row['url'], 2048));
      final title = _text(row['title'], 160);
      if (uri == null || SeedHub.page(uri) != SeedPage.movie || title.isEmpty) {
        continue;
      }
      final info = _text(row['info'], 600);
      final original = _text(row['original']);
      final candidates = row['posters'];
      final posters = <Uri>{};
      for (final source in [
        row['poster'],
        if (candidates is List) ...candidates.take(6),
      ]) {
        if (source is! String) continue;
        final poster = SeedHub.poster(source.trim());
        if (poster != null) posters.add(poster);
      }
      final rating =
          RegExp(r'豆瓣评分\s*[:：]\s*(\d+(?:\.\d+)?)').firstMatch(info)?.group(1);
      result[uri.path] = SeedMovie(
        uri: uri,
        title: title,
        original: original.startsWith(title)
            ? original.substring(title.length).trim()
            : original,
        year: RegExp(r'(?:18|19|20)\d{2}\s*/')
                .firstMatch(info)
                ?.group(0)
                ?.substring(0, 4) ??
            '',
        genres: _text(row['genres'], 70),
        rating: (double.tryParse(rating ?? '') ?? 0) > 0 ? rating! : '',
        posters: List.unmodifiable(posters),
        category: _categoryForInfo(info),
      );
    }
    return result.values.toList();
  }

  static MediaLibraryCategory _categoryForInfo(String info) {
    if (info.contains('动漫')) return MediaLibraryCategory.anime;
    if (!info.contains('电影') &&
        info.split('/').any(MediaLibraryCategory.isVarietyGenre)) {
      return MediaLibraryCategory.variety;
    }
    return RegExp('剧集|电视剧').hasMatch(info)
        ? MediaLibraryCategory.tvSeries
        : MediaLibraryCategory.movie;
  }
}

enum MagnetSort {
  size('大小'),
  quality('清晰度'),
  updated('更新时间');

  const MagnetSort(this.label);
  final String label;
}

enum SizeFilter {
  any('全部大小'),
  small('小于 5 GB'),
  medium('5–20 GB'),
  large('20 GB 以上');

  const SizeFilter(this.label);
  final String label;
}

enum UpdateFilter {
  any('全部时间'),
  year('今年'),
  recent('近一年');

  const UpdateFilter(this.label);
  final String label;
}

final class SeedRelease {
  const SeedRelease({
    required this.name,
    this.uri,
    this.link,
    this.bytes = 0,
    this.updated = '',
    this.quality = 0,
    this.position = 0,
  });
  final String name;
  final Uri? uri;
  final MagnetLink? link;
  final int bytes;
  final String updated;
  final int quality;
  final int position;

  String get qualityLabel => quality == 2160
      ? '4K'
      : quality == 0
          ? '未标注'
          : '${quality}P';

  static List<SeedRelease> read(Object? rows) {
    if (rows is! List) return [];
    final result = <String, SeedRelease>{};
    for (final row in rows.whereType<Map<Object?, Object?>>().take(500)) {
      final name = _text(row['name']);
      if (name.isEmpty) continue;
      final url = _text(row['url'], 16384);
      final link = MagnetLink.tryParse(url);
      final uri = link == null ? Uri.tryParse(url) : null;
      final key = link != null
          ? 'magnet:${link.hash}'
          : uri != null && SeedHub.trusted(uri)
              ? SeedHub._relayKey(uri)
              : null;
      if (key == null) continue;
      final info = _text(row['info'], 800);
      final listedSize = _text(row['size'], 40);
      final sizes = RegExp(
              r'(?:^|[^\d.])(\d{1,6}(?:\.\d{1,5})?)\s*([KMGT])(?:i?B)?\b',
              caseSensitive: false)
          .allMatches('$name $info $listedSize');
      final size = sizes.lastOrNull;
      final power = 'KMGT'.indexOf(size?.group(2)?.toUpperCase() ?? 'B') + 1;
      final bytes = size == null
          ? 0
          : (double.parse(size.group(1)!) * (1 << (10 * power))).round();
      final label = '$name $info'.toLowerCase();
      final quality = RegExp(r'2160|(?:^|[^a-z0-9])4k\b|uhd').hasMatch(label)
          ? 2160
          : label.contains('1080')
              ? 1080
              : label.contains('720')
                  ? 720
                  : label.contains('480')
                      ? 480
                      : 0;
      final updated = _text(row['date'], 30);
      result.putIfAbsent(
          key,
          () => SeedRelease(
                name: name,
                uri: uri,
                link: link,
                bytes: bytes,
                quality: quality,
                updated: updated.isNotEmpty
                    ? updated
                    : RegExp(r'(\d{4}年|\d{1,2}月(?:\d{1,2}日)?|\d+天前|昨天|今天|刚刚|\d+小时前)$')
                            .firstMatch(info)
                            ?.group(1) ??
                        '',
                position: result.length,
              ));
    }
    return result.values.toList();
  }

  DateTime? date(DateTime now) {
    final iso = DateTime.tryParse(updated);
    if (iso != null) return iso;
    final number =
        int.tryParse(RegExp(r'^\d+').firstMatch(updated)?.group(0) ?? '');
    if (updated.startsWith('昨天')) return now.subtract(const Duration(days: 1));
    if (RegExp('刚刚|今天|小时前|分钟前').hasMatch(updated)) return now;
    if (number == null) return null;
    if (updated.contains('天前') && number <= 36500) {
      return now.subtract(Duration(days: number));
    }
    if (updated.contains('年') && number >= 1800 && number <= now.year) {
      return DateTime(number);
    }
    if (updated.contains('月') && number >= 1 && number <= 12) {
      final day =
          int.tryParse(RegExp(r'月(\d+)日').firstMatch(updated)?.group(1) ?? '');
      if (day != null && (day < 1 || day > 31)) return null;
      final lastYear = number > now.month ||
          number == now.month && day != null && day > now.day;
      final parsed =
          DateTime(lastYear ? now.year - 1 : now.year, number, day ?? 1);
      return parsed.month == number ? parsed : null;
    }
    return null;
  }

  static List<SeedRelease> filter(
    List<SeedRelease> releases, {
    int? quality,
    SizeFilter size = SizeFilter.any,
    UpdateFilter update = UpdateFilter.any,
    MagnetSort sort = MagnetSort.size,
    bool descending = true,
    DateTime? today,
  }) {
    final now = today ?? DateTime.now();
    final result = releases.where((item) {
      if (quality != null && item.quality != quality) return false;
      final gb = item.bytes / (1 << 30);
      if (!(switch (size) {
        SizeFilter.any => true,
        SizeFilter.small => gb > 0 && gb < 5,
        SizeFilter.medium => gb >= 5 && gb < 20,
        SizeFilter.large => gb >= 20,
      })) {
        return false;
      }
      if (update == UpdateFilter.any) return true;
      final date = item.date(now);
      return date != null &&
          !date.isAfter(now) &&
          (update == UpdateFilter.year
              ? date.year == now.year
              : now.difference(date).inDays <= 365);
    }).toList();
    int value(SeedRelease r) => switch (sort) {
          MagnetSort.size => r.bytes,
          MagnetSort.quality => r.quality,
          MagnetSort.updated => r.date(now)?.millisecondsSinceEpoch ?? 0,
        };
    return result
      ..sort((a, b) {
        final left = value(a);
        final right = value(b);
        if (left == right) return a.position.compareTo(b.position);
        if (left == 0 || right == 0) return left == 0 ? 1 : -1;
        return descending ? right.compareTo(left) : left.compareTo(right);
      });
  }
}

String mediaSize(int bytes) {
  if (bytes <= 0) return '大小未知';
  const labels = ['B', 'KB', 'MB', 'GB', 'TB'];
  var value = bytes.toDouble();
  var unit = 0;
  while (value >= 1024 && unit < labels.length - 1) {
    value /= 1024;
    unit++;
  }
  return '${value.toStringAsFixed(unit == 0 ? 0 : 2)} ${labels[unit]}';
}

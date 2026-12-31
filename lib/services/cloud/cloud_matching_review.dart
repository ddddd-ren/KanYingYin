import 'package:kanyingyin/modules/cloud/cloud_media_index_item.dart';
import 'package:kanyingyin/modules/cloud/cloud_work_tmdb_record.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/services/cloud/cloud_episode_binding.dart';
import 'package:kanyingyin/services/cloud/cloud_series_identity_resolver.dart';
import 'package:kanyingyin/services/episode_name_parser.dart';
import 'package:kanyingyin/services/local_episode_parser.dart';
import 'package:kanyingyin/services/media_name_analyzer.dart';
import 'package:kanyingyin/services/tmdb/tmdb_episode_matcher.dart';
import 'package:path/path.dart' as p;

final class CloudMatchingIssue {
  const CloudMatchingIssue({
    required this.file,
    required this.reason,
    required this.suggestion,
  });

  final CloudMediaIndexItem file;
  final String reason;
  final String suggestion;
}

typedef _EpisodeKey = (String, String, String, int, int);

/// 只比较一次索引快照。缓存是否已丢失由调用方单独核实，检查本身不访问磁盘或网络。
abstract final class CloudMatchingReview {
  static List<CloudMatchingIssue> inspect(
    List<CloudMediaIndexItem> items,
    Map<String, CloudWorkTmdbRecord> records, {
    Set<String> missingPosterPaths = const {},
  }) {
    final seen = <(String, String, String)>{};
    final files = <_ReviewFile>[];
    final duplicates = <_EpisodeKey, List<_ReviewFile>>{};
    final movieFiles = <(String, String), List<_ReviewFile>>{};
    for (final item in items) {
      final path =
          CloudSeriesIdentityResolver.normalizeRemotePath(item.remotePath);
      if (!seen.add((item.sourceId, item.remoteId, path))) continue;
      final record = records[item.workKey];
      final file = _ReviewFile(
        item,
        path,
        record?.sourceId == item.sourceId && record?.workKey == item.workKey
            ? record
            : null,
      );
      files.add(file);
      final key = file.episodeKey;
      if (key != null) (duplicates[key] ??= []).add(file);
      if (file.metadata?.mediaType == TmdbMediaType.movie &&
          !item.hasIndependentBinding) {
        (movieFiles[(item.sourceId, item.workKey!)] ??= []).add(file);
      }
    }

    for (final group in movieFiles.values) {
      if (group.length < 2) continue;
      final numbers = {
        for (final file in group)
          if (file.originalNumber != null)
            (file.originalSeason, file.originalNumber),
      };
      if (numbers.length < 2) continue;
      for (final file in group) {
        if (file.originalNumber != null) {
          file.movieEpisodeCount = numbers.length;
        }
      }
    }

    for (final group in duplicates.values) {
      // 同一集的多个压制版有相同原始集号。只提示不同原始集号撞到了同一位置的文件。
      if (group.length < 2 ||
          group.map((f) => f.originalNumber).nonNulls.toSet().length < 2) {
        continue;
      }
      for (final file in group) {
        final number = file.originalNumber;
        final item = file.item;
        if (number == null || number == item.episodeNumber) continue;
        file.add(
          '第 ${item.seasonNumber} 季第 ${item.episodeNumber} 集重复，原文件名标为第 $number 集',
          '核对后可改为第 ${file.originalSeason ?? item.seasonNumber} 季第 $number 集',
        );
      }
    }
    final result = <CloudMatchingIssue>[];
    for (final file in files) {
      final item = file.item;
      file.checkWork();
      file.checkEpisode();
      file.checkPoster(missingPosterPaths);
      if (file.reasons.isEmpty) continue;
      if (item.manualEpisodeOverride) {
        file.suggestions.add('已有人工匹配，请确认后再改动');
      }
      result.add(CloudMatchingIssue(
        file: item,
        reason: file.reasons.join('。'),
        suggestion: file.suggestions.join('。'),
      ));
    }
    return List.unmodifiable(result);
  }
}

final class _ReviewFile {
  _ReviewFile(this.item, this.path, this.record);

  static final _parser = LocalEpisodeParser();
  final CloudMediaIndexItem item;
  final String path;
  final CloudWorkTmdbRecord? record;
  final reasons = <String>{};
  final suggestions = <String>{};
  int movieEpisodeCount = 0;
  late final metadata =
      record?.status == CloudWorkTmdbStatus.matched ? record?.metadata : null;
  late final _original = const EpisodeNameParser().parse(item.remoteName);
  late final originalSeason = _original?.seasonNumber;
  late final originalNumber =
      _original?.episodeNumber ?? _parser.parse(path)?.episodeNumber;

  void add(String reason, String suggestion) {
    reasons.add(reason);
    suggestions.add(suggestion);
  }

  _EpisodeKey? get episodeKey {
    final season = item.seasonNumber;
    final episode = item.episodeNumber;
    final identity = item.tmdbId == null ? item.workKey : 'tv:${item.tmdbId}';
    if (identity == null ||
        identity.isEmpty ||
        season == null ||
        season < 0 ||
        episode == null ||
        episode <= 0 ||
        item.mediaType == CloudMediaType.movie ||
        item.absoluteEpisodeNumber != null) {
      return null;
    }
    return (item.sourceId, p.posix.dirname(path), identity, season, episode);
  }

  void checkWork() {
    final work = metadata;
    final id = item.tmdbId;
    if (work == null) {
      if (record?.status == CloudWorkTmdbStatus.conflict) {
        add('作品资料存在匹配冲突', '请核对原始文件与作品，再选择刮削范围');
      }
      return;
    }
    final movie = work.mediaType == TmdbMediaType.movie;
    final label = '${movie ? '电影' : '剧集'} TMDB ${work.id}';
    if (id != null && id != work.id) {
      add('文件的 TMDB $id 与作品记录的$label 不一致', '核对两个作品编号，独立作品请拆分后单独刮削');
    }
    if (movie && movieEpisodeCount > 1) {
      add('同一$label 关联了 $movieEpisodeCount 个不同集号', '请核对正剧的剧集编号，将独立演出或电影单独刮削');
    } else if (id == work.id && !CloudEpisodeBinding.sameWork(item, work)) {
      add('文件按${movie ? '剧集' : '电影'}保存，作品记录却是$label', '核对作品类型，选择正确的电影或剧集');
    }
  }

  void checkEpisode() {
    final episode = item.episodeNumber;
    if (episode != null && episode >= 100) {
      final dimension =
          MediaNameAnalyzer.dimensionForNumber(item.remoteName, episode);
      if (dimension != null && originalNumber != episode) {
        add(
            '当前第 $episode 集疑似来自画质标记 $dimension',
            originalNumber == null
                ? '原名没有集号，若为独立演出或电影请只刮削当前文件'
                : '请核对原名中的第 $originalNumber 集');
      }
    }
    if ((item.seasonNumber == 0 || item.mediaType == CloudMediaType.special) &&
        TmdbEpisodeMatcher.isMixedCollection(
            p.posix.basename(p.posix.dirname(path))) &&
        !TmdbEpisodeMatcher.isSpecial(path) &&
        originalNumber != null) {
      add('当前为第 0 季，合集中的文件名没有特别篇标记',
          '按原名核对正剧${originalSeason == null ? '季度和' : '第 $originalSeason 季'}第 $originalNumber 集');
    }
  }

  void checkPoster(Set<String> missingPaths) {
    final work = metadata;
    final same = work != null && CloudEpisodeBinding.sameWork(item, work);
    final expected = same
        ? CloudEpisodeBinding.posterFor(
            work, item.seasonNumber, record?.posterCachePath)
        : null;
    final cache = item.posterCachePath?.trim();
    final url = item.tmdbPosterUrl?.trim();
    const refresh = '核对作品后重新获取海报';
    if (work != null &&
        item.tmdbId != null &&
        cache != null &&
        cache.isNotEmpty) {
      final mainCache = cache == record?.posterCachePath;
      final season = mainCache
          ? null
          : work.seasons.where((s) => cache == s.posterCachePath).firstOrNull;
      if (item.tmdbId != work.id && (mainCache || season != null)) {
        add('文件仍引用作品 TMDB ${work.id} 的海报缓存', refresh);
      } else if (same && url != null && url.isNotEmpty) {
        // 旧版存的是整剧海报。只要地址与该缓存本身配对，存在更优的季海报也不算异常。
        final cachedUrl = mainCache ? work.posterUrl : season?.posterUrl;
        if (cachedUrl != null && _posterKey(cachedUrl) != _posterKey(url)) {
          add('文件海报地址与当前作品或季度的缓存不一致', refresh);
        }
      }
    }
    for (final path in {cache, expected?.cachePath}.nonNulls) {
      if (missingPaths.contains(path)) {
        add('原海报缓存文件已不存在', refresh);
      } else if (path.isEmpty ||
          path.contains('://') ||
          path.contains('\x00')) {
        add('海报缓存路径无效', refresh);
      }
    }
    for (final value in {url, expected?.url}.nonNulls) {
      if (!_validPosterUrl(value)) add('海报地址无效', refresh);
    }
  }

  static String _posterKey(String value) {
    final uri = Uri.tryParse(value);
    if (uri == null || uri.pathSegments.isEmpty) return value;
    return uri.path.startsWith('/t/p/') || uri.pathSegments.length == 1
        ? uri.pathSegments.last
        : value;
  }

  static bool _validPosterUrl(String value) {
    final uri = Uri.tryParse(value);
    if (uri == null ||
        uri.pathSegments.isEmpty ||
        uri.pathSegments.last.isEmpty ||
        value.contains(RegExp(r'\s'))) {
      return false;
    }
    if (!uri.hasScheme) return !uri.hasAuthority && value.startsWith('/');
    return (uri.scheme == 'http' || uri.scheme == 'https') &&
        uri.host.isNotEmpty;
  }
}

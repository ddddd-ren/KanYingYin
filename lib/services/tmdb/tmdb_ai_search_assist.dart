import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:kanyingyin/modules/local/local_media_index_item.dart';
import 'package:kanyingyin/services/tmdb/local_tmdb_subject_builder.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_cache.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_subject.dart';
import 'package:kanyingyin/services/tmdb/tmdb_vision_model_client.dart';
import 'package:path/path.dart' as p;

class TmdbAiSearchAssist {
  TmdbAiSearchAssist(
      {required this.config, required this.readKey, required this.client});

  final TmdbVisionModelConfig Function() config;
  final Future<String> Function() readKey;
  final TmdbVisionModelClient client;
  final _cache = TmdbScrapeCache(maximumEntries: 100);
  int _generation = 0;

  void clearCache() {
    _generation++;
    _cache.clear();
  }

  Future<String> _readKey() async {
    try {
      return await readKey().timeout(const Duration(seconds: 2));
    } on TimeoutException {
      throw const TmdbVisionException('AI 密钥读取超时，请稍后重试');
    } on Object {
      throw const TmdbVisionException('AI 密钥读取失败，请重新保存模型密钥');
    }
  }

  String _seasonEpisodeInfo(TmdbScrapeSubject subject) {
    final seasons = {
      ...subject.seasonNumbers.where((number) => number >= 0),
      if (subject.hasSpecialEvidence) 0,
    }.toList()
      ..sort();
    final episodes =
        subject.episodeNumbers.where((number) => number > 0).toList()..sort();
    return '季：${seasons.isEmpty ? "未知" : seasons.join(",")}，'
        '集：${episodes.isEmpty ? "未知" : episodes.join(",")}'
        '${seasons.contains(0) ? "，含特别篇，篇内编号待核对" : ""}';
  }

  /// 本地和网盘共用配置失效机制，取帧和模型响应均须重新核对当前配置。
  Future<TmdbVisionSuggestion?> identifyLocal(
    String seriesName,
    List<LocalMediaIndexItem> items, {
    required Future<List<Uint8List>> Function(LocalMediaIndexItem)
        extractFrames,
  }) async {
    final settings = config();
    if (!settings.enabled || !settings.isConfigured) {
      throw const TmdbVisionNotConfigured();
    }
    final item = items.where((value) => value.location.isFile).firstOrNull;
    if (item == null) return null;
    final generation = _generation;
    final stamp = jsonEncode(settings.toMap());
    void checkCurrent() {
      if (generation != _generation || jsonEncode(config().toMap()) != stamp) {
        throw const TmdbVisionException('AI 配置已变化，请重试');
      }
    }

    final key = await _readKey();
    checkCurrent();
    if (key.trim().isEmpty) {
      throw const TmdbVisionNotConfigured(missingKey: true);
    }
    final frames = await extractFrames(item).timeout(
      const Duration(seconds: 4),
      onTimeout: () => const <Uint8List>[],
    );
    checkCurrent();
    final subject = const LocalTmdbSubjectBuilder()
        .build(seriesName: seriesName, items: items);
    final result = await client.identify(
      config: settings,
      apiKey: key,
      fileName: item.name,
      directoryName: p.basename(item.parentPath),
      sourceNames: subject.sourceNames,
      seasonEpisodeInfo: _seasonEpisodeInfo(subject),
      existingTmdbInfo: {
        if (item.tmdb != null) ...{
          'title': item.tmdb!.title,
          'overview': item.tmdb!.overview,
          'genres': item.tmdb!.genres,
        },
        'seriesName': seriesName,
      },
      frames: frames,
    );
    checkCurrent();
    return result;
  }

  Future<TmdbVisionSuggestion?> identify(TmdbScrapeSubject subject) async {
    final settings = config();
    final generation = _generation;
    if (!settings.enabled || !settings.isConfigured) return null;
    final stamp = jsonEncode(settings.toMap());
    bool isCurrent() =>
        generation == _generation && jsonEncode(config().toMap()) == stamp;
    final key = await _readKey();
    if (!isCurrent()) return null;
    final names = subject.sourceNames.isEmpty
        ? subject.titleCandidates
        : subject.sourceNames;
    final evidence = _seasonEpisodeInfo(subject);
    final result = await _cache.getOrLoad<TmdbVisionSuggestion?>(
      'ai:$stamp:${key.hashCode}:${jsonEncode(names)}:$evidence',
      () => client.identify(
          config: settings,
          apiKey: key,
          fileName: names.firstOrNull ?? '',
          sourceNames: names,
          seasonEpisodeInfo: evidence,
          frames: const []).timeout(tmdbVisionAssistTimeout, onTimeout: () {
        throw const TmdbVisionException('AI 请求超时，请稍后重试');
      }),
      kind: TmdbScrapeCacheKind.search,
      cacheIf: (suggestion) => suggestion != null && isCurrent(),
    );
    return isCurrent() ? result : null;
  }
}

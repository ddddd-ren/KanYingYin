import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:hive_ce/hive.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_cache.dart';
import 'package:path/path.dart' as path;

/// 仅保存 TMDB 返回的公开季集资料。按作品、语言和季度单独读写，
/// 避免每次更新一季都重写整部剧，也避免把本地路径或手工修改带到其他来源。
class TmdbCatalogCache {
  TmdbCatalogCache({
    TmdbScrapeCache? memory,
    this.directory,
    DateTime Function()? now,
  })  : _memory = memory ?? TmdbScrapeCache(maximumEntries: 256, now: now),
        _now = now ?? DateTime.now;

  static const boxName = 'tmdb_episode_catalog_v1';
  static final _applications = Expando<TmdbCatalogCache>();

  /// 只使用应用已经初始化的存储目录；独立客户端和无 Hive 环境使用内存。
  factory TmdbCatalogCache.forRequests(TmdbScrapeCache requests) {
    return _application() ?? TmdbCatalogCache(memory: requests);
  }

  static TmdbCatalogCache? _application() {
    if (!Hive.isBoxOpen('setting')) return null;
    final settings = Hive.box<Object?>('setting');
    final file = settings.path;
    if (file == null || file.isEmpty) return null;
    return _applications[settings] ??=
        TmdbCatalogCache(directory: path.dirname(file));
  }

  static Future<void> clearApplication() async {
    final cache = _application();
    if (cache == null) return;
    cache._generation++;
    cache._memory.clear();
    cache._pendingWrites.clear();
    final box = await cache._box();
    await box.clear();
  }

  final String? directory;
  final TmdbScrapeCache _memory;
  final DateTime Function() _now;
  final _waiting = Queue<Completer<void>>();
  final _pendingWrites = <String, Object>{};
  int _active = 0;
  int _generation = 0;

  int get generation => _generation;

  Future<T> getOrLoad<T extends Object>({
    required String key,
    required String revision,
    int? batchGeneration,
    required Future<T> Function() load,
    required T Function(Map<String, dynamic>) decode,
    required Map<String, Object?> Function(T) encode,
    bool Function(T)? cacheIf,
    T? Function(T, Object)? onFailure,
    bool Function(Object)? invalidateOnFailure,
  }) async {
    // 清理时批次可能还有未开始的季度或分组。允许本轮完成，但不再回填缓存。
    if (batchGeneration != null && batchGeneration != _generation) {
      return _loadLimited(load);
    }
    final entry = await _memory.getOrLoad<({T data, DateTime expiresAt})>(
      'catalog|$key|$revision',
      () async {
        // 同一季的旧请求不得覆盖更新后或用户已清理的目录。
        final ticket = Object();
        _pendingWrites[key] = ticket;
        try {
          final saved = await _read(key, decode);
          if (saved != null &&
              saved.revision == revision &&
              _now().isBefore(saved.expiresAt) &&
              (cacheIf?.call(saved.data) ?? true)) {
            // 从磁盘恢复时沿用原到期时间，避免每次启动都延长有效期。
            return (data: saved.data, expiresAt: saved.expiresAt);
          }
          T result;
          try {
            result = await _loadLimited(load);
          } on Object catch (error) {
            if (saved != null && (invalidateOnFailure?.call(error) ?? false)) {
              // 服务端已确认撤销的季度，之后断网也不能用过期数据重新补回。
              try {
                final box = await _box();
                if (_pendingWrites[key] == ticket) await box.delete(key);
              } on Object {
                // 缓存不可写时仍将原始请求结果交给调用方处理。
              }
              rethrow;
            }
            final fallback =
                saved == null ? null : onFailure?.call(saved.data, error);
            if (fallback != null) return (data: fallback, expiresAt: _now());
            rethrow;
          }
          final expiresAt = _now().add(_memory.detailsTtl);
          if (directory != null && (cacheIf?.call(result) ?? true)) {
            await _write(key, revision, encode(result), expiresAt, ticket);
          }
          return (data: result, expiresAt: expiresAt);
        } finally {
          if (_pendingWrites[key] == ticket) _pendingWrites.remove(key);
        }
      },
      kind: TmdbScrapeCacheKind.details,
      cacheIf: (entry) =>
          _now().isBefore(entry.expiresAt) &&
          (cacheIf?.call(entry.data) ?? true),
    );
    return entry.data;
  }

  // 本地库和网盘同时补抓时共用四个网络请求名额。
  Future<T> _loadLimited<T>(Future<T> Function() load) async {
    if (_active >= 4) {
      final ready = Completer<void>();
      _waiting.add(ready);
      await ready.future;
    } else {
      _active += 1;
    }
    try {
      return await load();
    } finally {
      if (_waiting.isEmpty) {
        _active -= 1;
      } else {
        _waiting.removeFirst().complete();
      }
    }
  }

  Future<LazyBox<String>> _box() => Hive.openLazyBox<String>(
        boxName,
        path: directory,
        crashRecovery: false,
      );

  Future<({T data, String revision, DateTime expiresAt})?> _read<T>(
    String key,
    T Function(Map<String, dynamic>) decode,
  ) async {
    if (directory == null) return null;
    try {
      final raw = await (await _box()).get(key);
      if (raw == null) return null;
      final json = jsonDecode(raw) as Map<String, dynamic>;
      return (
        data: decode(json['data'] as Map<String, dynamic>),
        revision: json['revision'] as String,
        expiresAt:
            DateTime.fromMillisecondsSinceEpoch(json['expiresAt'] as int),
      );
    } on Object {
      // 缓存不可用或旧数据格式异常时直接重新请求。
      return null;
    }
  }

  Future<void> _write(
    String key,
    String revision,
    Map<String, Object?> data,
    DateTime expiresAt,
    Object ticket,
  ) async {
    try {
      final box = await _box();
      if (_pendingWrites[key] != ticket) return;
      await box.put(
          key,
          jsonEncode({
            'revision': revision,
            'expiresAt': expiresAt.millisecondsSinceEpoch,
            'data': data,
          }));
    } on Object {
      // 磁盘写入失败时本轮仍可使用网络结果和内存缓存。
    }
  }
}

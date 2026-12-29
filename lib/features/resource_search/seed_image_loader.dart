import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:kanyingyin/core/network/dio_factory.dart';
import 'package:kanyingyin/features/resource_search/seedhub.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_cache.dart';
import 'package:kanyingyin/utils/network_settings_config_factory.dart';

/// 仅请求公开图片，不共享 WebView 或网盘会话，不跟随到未知来源。
final class SeedImageLoader {
  SeedImageLoader({Dio? dio, this.disk}) : _dio = dio;

  Dio? _dio;
  final BaseCacheManager? disk;
  static const _maxBytes = 4 * 1024 * 1024;
  static const _timeout = Duration(seconds: 5);
  final _cache = TmdbScrapeCache(
      maximumEntries: 48, detailsTtl: const Duration(minutes: 30));

  Future<ImageProvider?> load(Uri uri) async {
    if (SeedHub.poster(uri.toString()) == null) return null;
    final key = 'seedhub-${sha256.convert(utf8.encode(uri.toString()))}';
    try {
      return await _cache.getOrLoad<ImageProvider>(key, () => _load(uri, key),
          kind: TmdbScrapeCacheKind.images);
    } on Object {
      return null;
    }
  }

  Future<ImageProvider> _load(Uri uri, String key) async {
    final cache = disk;
    if (cache != null) {
      try {
        final hit = await cache
            .getFileFromCache(key)
            .timeout(const Duration(seconds: 1));
        if (hit != null &&
            hit.validTill.isAfter(DateTime.now()) &&
            await hit.file.length() <= _maxBytes) {
          return await _decode(await hit.file.readAsBytes());
        }
      } on Object {
        // 缓存不完整或不可读时重新加载。
      }
    }
    for (var attempt = 0;; attempt++) {
      try {
        final cancel = CancelToken();
        final bytes =
            await _download(uri, cancel).timeout(_timeout, onTimeout: () {
          cancel.cancel();
          throw TimeoutException('加载图片超时');
        });
        final image = await _decode(bytes);
        if (cache != null) unawaited(_store(cache, key, bytes));
        return image;
      } on Object catch (error) {
        final status =
            error is DioException ? error.response?.statusCode : null;
        if (attempt > 0 || (status != null && status < 500 && status != 408)) {
          rethrow;
        }
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
    }
  }

  Future<void> _store(
      BaseCacheManager cache, String key, Uint8List bytes) async {
    try {
      await cache.putFile(key, bytes,
          key: key, fileExtension: 'img', maxAge: const Duration(days: 7));
    } on Object {
      // 磁盘缓存不可写时仍可使用本次加载的图片。
    }
  }

  Future<Uint8List> _download(Uri uri, CancelToken cancel) async {
    final dio = _dio ??= DioFactory.createForConfig(
        NetworkSettingsConfigFactory.create(
            connectTimeout: _timeout, receiveTimeout: _timeout));
    final response = await dio.getUri<ResponseBody>(uri,
        cancelToken: cancel,
        options: Options(
          responseType: ResponseType.stream,
          followRedirects: false,
          receiveDataWhenStatusError: false,
          validateStatus: (status) => status == 200,
          headers: {
            if (uri.host != 'image.tmdb.org') 'Referer': 'https://sidhub.cc/',
          },
        ));
    final body = response.data!;
    final mime = response.headers.value('content-type')?.toLowerCase();
    final size = int.tryParse(response.headers.value('content-length') ?? '');
    if ((size ?? 0) > _maxBytes ||
        (mime != null &&
            !mime.startsWith('image/') &&
            !mime.startsWith('application/octet-stream'))) {
      await body.stream.listen(null).cancel();
      throw const FormatException('无效的图片响应');
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in body.stream.timeout(_timeout)) {
      if (bytes.length + chunk.length > _maxBytes) {
        throw const FormatException('封面过大');
      }
      bytes.add(chunk);
    }
    return bytes.takeBytes();
  }

  // 由 Flutter 实际解码首帧。损坏的图片不能进入缓存，也不能挡住下一张候选图。
  Future<ImageProvider> _decode(Uint8List bytes) async {
    final provider = ResizeImage(MemoryImage(bytes),
        width: 780, height: 1170, policy: ResizeImagePolicy.fit);
    final stream = provider.resolve(ImageConfiguration.empty);
    final ready = Completer<void>();
    final listener = ImageStreamListener((info, _) {
      final valid = info.image.width > 1 && info.image.height > 1;
      info.dispose();
      if (ready.isCompleted) return;
      if (valid) {
        ready.complete();
      } else {
        ready.completeError(const FormatException('空白占位图'));
      }
    }, onError: (error, stack) {
      if (!ready.isCompleted) ready.completeError(error, stack);
    });
    stream.addListener(listener);
    try {
      await ready.future.timeout(_timeout);
      return provider;
    } finally {
      stream.removeListener(listener);
    }
  }

  void dispose() {
    _cache.clear();
    _dio?.close(force: true);
  }
}

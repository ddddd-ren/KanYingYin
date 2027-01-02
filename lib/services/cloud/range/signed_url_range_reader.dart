import 'dart:async';
import 'dart:io';

import 'package:kanyingyin/services/cloud/cloud_drive_client.dart';
import 'package:kanyingyin/services/cloud/range/cloud_range_relay_protocol.dart';
import 'package:kanyingyin/services/cloud/range/cloud_range_remote_reader.dart';

typedef SignedUrlRemoteResourceRefresher = Future<CloudRangeRemoteResource>
    Function();
typedef SignedUrlRemoteUriValidator = bool Function(Uri uri);
typedef SignedUrlHttpClientFactory = HttpClient Function();
typedef SignedUrlRetryDelay = Future<void> Function(Duration duration);

/// 读取临时直链。全程校验跳转目标，只向下载服务器发送播放所需的 UA 和 Range。
class SignedUrlRangeRemoteReader
    implements CloudRangeRemoteReader, CloudRangeAdaptiveRemoteReader {
  SignedUrlRangeRemoteReader({
    required CloudRangeRemoteResource resource,
    required SignedUrlRemoteResourceRefresher refreshResource,
    required SignedUrlRemoteUriValidator uriValidator,
    SignedUrlHttpClientFactory? httpClientFactory,
    SignedUrlRetryDelay? delay,
    this.requireRanges = false,
    this.requestTimeout = const Duration(seconds: 15),
  })  : _resource = resource,
        _refreshResource = refreshResource,
        _uriValidator = uriValidator,
        _httpClientFactory = httpClientFactory ?? HttpClient.new,
        _delay = delay ?? Future<void>.delayed {
    if (!_uriValidator(resource.uri)) {
      throw const CloudRangeRemoteProtocolException('网盘下载地址不在可信范围内',
          untrustedAddress: true);
    }
    _totalLength = resource.totalLength;
    _contentType = resource.contentType ?? 'application/octet-stream';
  }

  static const List<Duration> _retryDelays = <Duration>[
    Duration(milliseconds: 500),
    Duration(seconds: 1),
    Duration(seconds: 2),
  ];

  CloudRangeRemoteResource _resource;
  final SignedUrlRemoteResourceRefresher _refreshResource;
  final SignedUrlRemoteUriValidator _uriValidator;
  final SignedUrlHttpClientFactory _httpClientFactory;
  final SignedUrlRetryDelay _delay;
  final Duration requestTimeout;
  final bool requireRanges;
  HttpClient? _client;
  final StreamController<CloudRangeReaderEvent> _events =
      StreamController<CloudRangeReaderEvent>.broadcast(sync: true);

  int? _totalLength;
  String _contentType = 'application/octet-stream';
  Uri? _resolvedUri;
  int _generation = 0;
  final _clock = Stopwatch()..start();
  Duration? _lastRefresh;
  int? _readSize;
  int _minimum = 0;
  int _maximum = 0;
  int _successes = 0;
  Duration? _limitedUntil;
  void Function(int)? onBytes;
  void Function(int offset, List<int> bytes)? onValidatedData;
  ByteRange? recoveryRange;
  bool Function(ByteRange)? isForeground;
  void Function(int status, bool foreground, Duration? hold)? onRejected;
  void Function(String event, int elapsedMs, bool foreground)? onRecovery;
  void Function(double milliseconds)? onLatency;
  String? peerAddress;
  int refreshCount = 0;
  Duration recoveryBudget = const Duration(seconds: 8);
  final _reads = <_SegmentRead>{};

  void cancelBackground() {
    for (final read in _reads.toList()) {
      if (!read.foreground) read.cancel();
    }
  }

  Duration get remainingLimit {
    final remaining = (_limitedUntil ?? Duration.zero) - _clock.elapsed;
    return remaining.isNegative ? Duration.zero : remaining;
  }

  @override
  void configureAdaptiveReads(
      {required int minReadSize,
      required int initialReadSize,
      required int maxReadSize}) {
    if (minReadSize < 1 ||
        minReadSize > initialReadSize ||
        initialReadSize > maxReadSize) {
      throw ArgumentError('分段大小无效');
    }
    _minimum = minReadSize;
    _maximum = maxReadSize;
    _readSize = initialReadSize;
  }

  void _decrease() {
    _successes = 0;
    if (_readSize != null) {
      _readSize = (_readSize! ~/ 2).clamp(_minimum, _maximum);
    }
  }

  void _recovering(ByteRange range, CloudRangeReaderEvent event) {
    _decrease();
    recoveryRange = range;
    _emit(event);
    recoveryRange = null;
  }

  Future<void>? _refreshing;
  bool _closed = false;
  Future<void>? _closeFuture;

  @override
  int? get totalLength => _totalLength;

  @override
  String get contentType => _contentType;

  @override
  Stream<CloudRangeReaderEvent> get events => _events.stream;

  @override
  Future<CloudRangeRemoteMetadata> probe() =>
      _readWithRecovery(const ByteRange(0, 0), null);

  @override
  Future<void> readTo(ByteRange range, File destination) async {
    try {
      await _readWithRecovery(range, destination);
    } on Object {
      if (await destination.exists()) await destination.delete();
      rethrow;
    }
  }

  Future<CloudRangeRemoteMetadata> _readWithRecovery(
    ByteRange range,
    File? destination,
  ) async {
    if (isForeground != null) return _readAdaptive(range, destination);
    var attempt = 0;
    var next = range.start;
    var refreshed = false;
    final sink = destination?.openWrite();
    try {
      while (true) {
        _ensureOpen();
        final generation = _generation;
        final size = _readSize ?? range.length;
        final part =
            ByteRange(next, (next + size - 1).clamp(next, range.endInclusive));
        final watch = Stopwatch()..start();
        try {
          final metadata = await _readRangeOnce(part, sink, (count) {
            next += count;
            if (destination != null) onBytes?.call(count);
          });
          if (_readSize != null && part.length >= _minimum) {
            if (watch.elapsedMilliseconds > 3500) {
              _decrease();
              _emit(CloudRangeReaderEvent.slow);
            } else if (++_successes >= 3) {
              _successes = 0;
              _readSize = (_readSize! * 2).clamp(_minimum, _maximum);
              _emit(CloudRangeReaderEvent.healthy);
            }
          }
          if (next > range.endInclusive || !metadata.supportsRanges) {
            return metadata;
          }
        } on _SignedUrlAuthenticationStatusException {
          if (refreshed) {
            throw const CloudRangeRemoteAuthenticationException('网盘播放地址再次失效');
          }
          refreshed = true;
          _recovering(range, CloudRangeReaderEvent.refreshing);
          await _refreshAfterAuthenticationFailure(generation);
        } on Object catch (error) {
          if (_closed) throw StateError('网盘远程读取器已关闭');
          if (!_isTransportError(error)) rethrow;
          // 只补已经通过 Content-Range 和总长检查的响应缺口，不重复拼接。
          await sink?.flush();
          if (next > range.endInclusive || attempt >= _retryDelays.length) {
            throw CloudRangeRemoteTransportException('网盘远程连接重试后仍失败',
                timedOut: error is TimeoutException);
          }
          _recovering(range, CloudRangeReaderEvent.reconnecting);
          await _delay(_retryDelays[attempt++]);
        }
      }
    } finally {
      await sink?.close();
    }
  }

  // 一个缓存段共用一个恢复预算，已校验的前缀保留在同一个文件流内。
  Future<CloudRangeRemoteMetadata> _readAdaptive(
      ByteRange range, File? destination) async {
    final read = _SegmentRead(
        () => destination == null || isForeground!(range), recoveryBudget);
    _reads.add(read);
    final sink = destination?.openWrite();
    var next = range.start;
    var retries = 0;
    var authRetries = 0;
    var completed = false;
    try {
      while (true) {
        _ensureOpen();
        read.check();
        final generation = _generation;
        final part = ByteRange(
            next,
            (next + (_readSize ?? range.length) - 1)
                .clamp(next, range.endInclusive));
        try {
          final limit = remainingLimit;
          if (limit > Duration.zero) {
            if (!read.foreground || limit >= read.remaining) {
              throw const CloudDriveException(CloudDriveErrorType.rateLimited);
            }
            read.start();
            await read.wait(_delay(limit));
            continue;
          }
          final metadata = await _readRangeOnce(part, sink, (count) {
            next += count;
            if (destination != null) onBytes?.call(count);
          }, read: read);
          if (part.length >= _minimum &&
              _readSize != null &&
              ++_successes >= 3) {
            _successes = 0;
            _readSize = (_readSize! * 2).clamp(_minimum, _maximum);
          }
          if (next > range.endInclusive || !metadata.supportsRanges) {
            completed = true;
            return metadata;
          }
        } on _SignedUrlAuthenticationStatusException catch (error) {
          read.start();
          final foreground = read.foreground;
          onRejected?.call(error.statusCode, foreground, null);
          if (!foreground) {
            throw const CloudRangeRemoteTransportException('后台直链暂不可用');
          }
          if (++authRetries > 2) {
            throw const CloudRangeRemoteAuthenticationException('网盘播放地址再次失效');
          }
          _recovering(range, CloudRangeReaderEvent.refreshing);
          await read
              .wait(_refreshAfterAuthenticationFailure(generation, read: read));
        } on CloudDriveException catch (error) {
          if (error.type != CloudDriveErrorType.rateLimited ||
              !read.foreground) {
            rethrow;
          }
          read.start();
          if (remainingLimit <= Duration.zero ||
              remainingLimit >= read.remaining ||
              ++retries > 3) {
            rethrow;
          }
          _recovering(range, CloudRangeReaderEvent.reconnecting);
          await read.wait(_delay(remainingLimit));
        } on Object catch (error) {
          read.check();
          if (_closed || !_isTransportError(error)) rethrow;
          read.start();
          onRecovery?.call(error is TimeoutException ? 'timeout' : 'transport',
              read.elapsedMs, read.foreground);
          if (!read.foreground ||
              next > range.endInclusive ||
              retries >= _retryDelays.length) {
            throw CloudRangeRemoteTransportException('网盘分段连接失败',
                timedOut: error is TimeoutException);
          }
          _recovering(range, CloudRangeReaderEvent.reconnecting);
          await read.wait(_delay(_retryDelays[retries++]));
        }
      }
    } finally {
      _reads.remove(read);
      read.finish();
      if (read.started) {
        onRecovery?.call(completed ? 'recovered' : 'failed', read.elapsedMs,
            read.foreground);
      }
      await sink?.close();
    }
  }

  Future<CloudRangeRemoteMetadata> _readRangeOnce(
    ByteRange range,
    IOSink? destination,
    void Function(int) receivedBytes, {
    _SegmentRead? read,
  }) async {
    final client = _newClient();
    final response = await _openResponse(
      client,
      rangeHeader: 'bytes=${range.start}-${range.endInclusive}',
      read: read,
    );
    if (response.statusCode == HttpStatus.ok &&
        destination == null &&
        range == const ByteRange(0, 0)) {
      if (requireRanges) {
        await _closeResponseConnection(response);
        throw const CloudRangeRemoteProtocolException(
            '服务器线路不支持分段读取，请切换本机来源或检查代理设置');
      }
      final metadata = _metadataFromFullResponse(response);
      _rememberMetadata(metadata);
      await _closeResponseConnection(response);
      return metadata;
    }
    if (response.statusCode != HttpStatus.partialContent) {
      // 原画可能超过百 GB，服务端忽略 Range 时不可读完整部影片再报错。
      await _closeResponseConnection(response);
      throw CloudRangeRemoteProtocolException(
        '网盘远程 Range 响应状态无效：${response.statusCode}',
      );
    }
    late final CloudRangeRemoteMetadata metadata;
    try {
      metadata = _validateRangeResponse(response, range);
      _rememberMetadata(metadata);
    } on Object {
      await _closeResponseConnection(response);
      rethrow;
    }
    var received = 0;
    final stream = response.timeout(requestTimeout);
    await for (final chunk in read == null ? stream : read.watch(stream)) {
      read?.check();
      received += chunk.length;
      if (received > range.length) {
        throw const CloudRangeRemoteProtocolException('网盘远程分段超长');
      }
      destination?.add(chunk);
      if (destination != null && read != null) {
        onValidatedData?.call(range.start + received - chunk.length, chunk);
      }
      receivedBytes(chunk.length);
    }
    await destination?.flush();
    if (received != range.length) throw const HttpException('网盘远程分段提前结束');
    return metadata;
  }

  @override
  Future<void> streamAll(IOSink destination) async {
    var transportAttempt = 0;
    var started = false;
    while (true) {
      _ensureOpen();
      try {
        await _streamAllOnce(destination, () => started = true);
        return;
      } on _SignedUrlAuthenticationStatusException {
        _emit(CloudRangeReaderEvent.refreshing);
        await _refreshAfterAuthenticationFailure(_generation);
      } on Object catch (error) {
        if (_closed) throw StateError('网盘远程读取器已关闭');
        if (started || !_isTransportError(error)) rethrow;
        if (transportAttempt >= _retryDelays.length) {
          throw CloudRangeRemoteTransportException('网盘远程连接重试后仍失败',
              timedOut: error is TimeoutException);
        }
        _emit(CloudRangeReaderEvent.reconnecting);
        await _delay(_retryDelays[transportAttempt]);
        transportAttempt++;
      }
    }
  }

  Future<void> _streamAllOnce(
      IOSink destination, void Function() onStart) async {
    final client = _newClient();
    final response = await _openResponse(client);
    if (response.statusCode != HttpStatus.ok) {
      await response.drain<void>();
      throw CloudRangeRemoteProtocolException(
        '网盘远程完整响应状态无效：${response.statusCode}',
      );
    }
    final metadata = _metadataFromFullResponse(response);
    var received = 0;
    await for (final chunk in response.timeout(requestTimeout)) {
      received += chunk.length;
      onStart();
      onBytes?.call(chunk.length);
      destination.add(chunk);
    }
    if (received != metadata.totalLength) {
      throw CloudRangeRemoteProtocolException(
        '网盘远程完整响应长度不符：期望 ${metadata.totalLength}，实际 $received',
      );
    }
    _rememberMetadata(metadata);
  }

  Future<HttpClientResponse> _openResponse(
    HttpClient client, {
    String? rangeHeader,
    _SegmentRead? read,
  }) async {
    if (!_uriValidator(_resource.uri)) {
      throw const CloudRangeRemoteProtocolException('网盘下载地址不在可信范围内',
          untrustedAddress: true);
    }
    if (_limitedUntil != null && _clock.elapsed < _limitedUntil!) {
      throw const CloudDriveException(CloudDriveErrorType.rateLimited);
    }
    final generation = _generation;
    var uri = _resolvedUri ?? _resource.uri;
    if (!_uriValidator(uri)) {
      _resolvedUri = null;
      throw const CloudRangeRemoteProtocolException('网盘缓存下载地址不安全',
          untrustedAddress: true);
    }
    for (var redirectCount = 0; redirectCount <= 5; redirectCount++) {
      read?.check();
      final latency = Stopwatch()..start();
      final pending = client.getUrl(uri).timeout(requestTimeout);
      final request = read == null ? await pending : await read.open(pending);
      read?.check();
      request.followRedirects = false;
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      final userAgent = _resourceUserAgent();
      if (userAgent != null) {
        request.headers.set(HttpHeaders.userAgentHeader, userAgent);
      }
      if (rangeHeader != null) {
        request.headers.set(HttpHeaders.rangeHeader, rangeHeader);
      }
      final opening = request.close().timeout(requestTimeout);
      final response = read == null ? await opening : await read.wait(opening);
      if (read != null) {
        peerAddress =
            response.connectionInfo?.remoteAddress.address ?? peerAddress;
        onLatency?.call(latency.elapsedMicroseconds / 1000);
      }
      if (response.statusCode == HttpStatus.tooManyRequests) {
        final retry = response.headers.value(HttpHeaders.retryAfterHeader);
        var seconds = int.tryParse(retry ?? '') ?? 30;
        if (retry != null && int.tryParse(retry) == null) {
          try {
            seconds =
                HttpDate.parse(retry).difference(DateTime.now()).inSeconds + 1;
          } on Object {
            // Retry-After 格式异常时仍要遵守默认冷却期。
          }
        }
        final until =
            _clock.elapsed + Duration(seconds: seconds.clamp(1, 86400));
        if (_limitedUntil == null || until > _limitedUntil!) {
          _limitedUntil = until;
        }
        final foreground = read?.foreground;
        _decrease();
        _emit(CloudRangeReaderEvent.slow);
        await _closeResponseConnection(response);
        if (foreground != null) {
          onRejected?.call(429, foreground, remainingLimit);
        }
        throw const CloudDriveException(CloudDriveErrorType.rateLimited);
      }
      if (response.statusCode >= 500 ||
          response.statusCode == HttpStatus.requestTimeout) {
        await _closeResponseConnection(response);
        throw HttpException('网盘临时不可用 HTTP ${response.statusCode}');
      }
      if (_isAuthenticationStatus(response.statusCode)) {
        await _closeResponseConnection(response);
        throw _SignedUrlAuthenticationStatusException(response.statusCode);
      }
      if (!_isRedirect(response.statusCode)) {
        if (generation == _generation) _resolvedUri = uri;
        return response;
      }

      final location = response.headers.value(HttpHeaders.locationHeader);
      await _closeResponseConnection(response);
      if (location == null || redirectCount == 5) {
        throw const CloudRangeRemoteProtocolException('网盘下载重定向响应无效');
      }
      final redirected = uri.resolve(location);
      if (!_uriValidator(redirected)) {
        throw const CloudRangeRemoteProtocolException('网盘下载重定向地址不安全',
            untrustedAddress: true);
      }
      uri = redirected;
    }
    throw const CloudRangeRemoteProtocolException('网盘下载重定向次数过多');
  }

  CloudRangeRemoteMetadata _validateRangeResponse(
    HttpClientResponse response,
    ByteRange requested,
  ) {
    final value = response.headers.value(HttpHeaders.contentRangeHeader);
    final match = value == null
        ? null
        : RegExp(r'^bytes (\d+)-(\d+)/(\d+)$').firstMatch(value.trim());
    if (match == null) {
      throw const CloudRangeRemoteProtocolException(
        '网盘远程 Content-Range 缺失或无效',
      );
    }
    final start = int.tryParse(match.group(1)!);
    final end = int.tryParse(match.group(2)!);
    final total = int.tryParse(match.group(3)!);
    if (start != requested.start ||
        end != requested.endInclusive ||
        total == null ||
        total <= requested.endInclusive) {
      throw const CloudRangeRemoteProtocolException(
        '网盘远程 Content-Range 与请求不一致',
      );
    }
    if (_totalLength != null && _totalLength != total) {
      throw const CloudRangeRemoteProtocolException('网盘远程文件总长度发生变化');
    }
    if (response.contentLength >= 0 &&
        response.contentLength != requested.length) {
      throw const CloudRangeRemoteProtocolException(
        '网盘远程 Content-Length 与请求不一致',
      );
    }
    return CloudRangeRemoteMetadata(
      totalLength: total,
      contentType: _responseContentType(response),
      supportsRanges: true,
    );
  }

  CloudRangeRemoteMetadata _metadataFromFullResponse(
    HttpClientResponse response,
  ) {
    final total = response.contentLength >= 0
        ? response.contentLength
        : _resource.totalLength;
    if (total == null || total <= 0) {
      throw const CloudRangeRemoteProtocolException('网盘远程完整响应缺少文件长度');
    }
    if (_totalLength != null && _totalLength != total) {
      throw const CloudRangeRemoteProtocolException('网盘远程文件总长度发生变化');
    }
    return CloudRangeRemoteMetadata(
      totalLength: total,
      contentType: _responseContentType(response),
      supportsRanges: false,
    );
  }

  String _responseContentType(HttpClientResponse response) {
    final mimeType = response.headers.contentType?.mimeType;
    return mimeType == null || mimeType.isEmpty
        ? _contentType
        : mimeType.toLowerCase();
  }

  String? _resourceUserAgent() {
    for (final entry in _resource.headers.entries) {
      if (entry.key.toLowerCase() == HttpHeaders.userAgentHeader) {
        final value = entry.value.trim();
        return value.isEmpty ? null : value;
      }
    }
    return null;
  }

  void _rememberMetadata(CloudRangeRemoteMetadata metadata) {
    _totalLength = metadata.totalLength;
    _contentType = metadata.contentType;
    _resource = _resource.copyWith(
      totalLength: metadata.totalLength,
      contentType: metadata.contentType,
    );
  }

  Future<void> _refreshAfterAuthenticationFailure(int generation,
      {_SegmentRead? read}) async {
    _ensureOpen();
    read?.check();
    if (generation != _generation) return;
    final existing = _refreshing;
    if (existing != null) return existing;
    if (_lastRefresh != null &&
        _clock.elapsed - _lastRefresh! < const Duration(seconds: 5)) {
      if (read == null) {
        throw const CloudRangeRemoteAuthenticationException('网盘播放地址再次失效');
      }
      final wait =
          const Duration(seconds: 5) - (_clock.elapsed - _lastRefresh!);
      if (wait >= read.remaining) {
        throw const CloudRangeRemoteAuthenticationException('直链刷新超出恢复时限');
      }
      await read.wait(_delay(wait));
      read.check();
      _ensureOpen();
      // 等待时其他分段可能已经更新直链或开始共享刷新。
      if (generation != _generation) return;
      if (_refreshing != null) return _refreshing!;
      if (_clock.elapsed - _lastRefresh! < const Duration(seconds: 5)) {
        throw const CloudRangeRemoteAuthenticationException('直链刷新尚在冷却');
      }
    }
    if (read != null && remainingLimit > Duration.zero) {
      throw const CloudDriveException(CloudDriveErrorType.rateLimited);
    }
    _lastRefresh = _clock.elapsed;
    refreshCount++;
    if (read != null) onRecovery?.call('refresh', read.elapsedMs, true);
    final operation = _performRefresh();
    _refreshing = operation;
    try {
      await operation;
    } finally {
      if (identical(_refreshing, operation)) _refreshing = null;
    }
  }

  Future<void> _performRefresh() async {
    try {
      final refreshed = await _refreshResource();
      if (!_uriValidator(refreshed.uri)) {
        throw const CloudRangeRemoteProtocolException('刷新后的网盘地址不在可信范围内',
            untrustedAddress: true);
      }
      if (refreshed.totalLength != null &&
          _totalLength != null &&
          refreshed.totalLength != _totalLength) {
        throw const CloudRangeRemoteProtocolException('刷新后的网盘文件长度发生变化');
      }
      _ensureOpen();
      _generation++;
      _resource = refreshed;
      _resolvedUri = null;
    } on CloudRangeRemoteProtocolException {
      rethrow;
    } on CloudDriveException {
      rethrow;
    } on Object {
      throw const CloudRangeRemoteAuthenticationException('网盘播放会话刷新失败');
    }
  }

  HttpClient _newClient() {
    return _client ??= (_httpClientFactory()
      ..connectionTimeout = requestTimeout
      ..idleTimeout = const Duration(seconds: 30)
      ..maxConnectionsPerHost = 6
      ..autoUncompress = false
      ..findProxy = (_) => 'DIRECT');
  }

  Future<void> _closeResponseConnection(HttpClientResponse response) async {
    final socket = await response.detachSocket();
    socket.destroy();
  }

  void _ensureOpen() {
    if (_closed) throw StateError('网盘远程读取器已关闭');
  }

  bool _isTransportError(Object error) =>
      error is SocketException ||
      error is HandshakeException ||
      error is TimeoutException ||
      error is HttpException;

  bool _isAuthenticationStatus(int statusCode) =>
      statusCode == HttpStatus.unauthorized ||
      statusCode == HttpStatus.forbidden ||
      statusCode == HttpStatus.preconditionFailed;

  bool _isRedirect(int statusCode) =>
      statusCode == HttpStatus.movedPermanently ||
      statusCode == HttpStatus.found ||
      statusCode == HttpStatus.seeOther ||
      statusCode == HttpStatus.temporaryRedirect ||
      statusCode == HttpStatus.permanentRedirect;

  void _emit(CloudRangeReaderEvent event) {
    if (!_closed && !_events.isClosed) _events.add(event);
  }

  @override
  Future<void> close() => _closeFuture ??= _close();

  Future<void> _close() async {
    _closed = true;
    for (final read in _reads.toList()) {
      read.cancel();
    }
    _client?.close(force: true);
    _client = null;
    await _events.close();
  }
}

class _SignedUrlAuthenticationStatusException implements Exception {
  const _SignedUrlAuthenticationStatusException(this.statusCode);

  final int statusCode;
}

// 取消只作用于当前分段，其他分段可继续复用连接池及取链任务。
class _SegmentRead {
  _SegmentRead(this._foreground, this.budget);
  final bool Function() _foreground;
  final Duration budget;
  final _elapsed = Stopwatch();
  final _cancelled = Completer<void>();
  Timer? _timer;
  HttpClientRequest? _request;
  void Function()? _stopBody;
  bool _expired = false;
  bool get foreground => _foreground();
  bool get started => _elapsed.isRunning;
  int get elapsedMs => _elapsed.elapsedMilliseconds;
  Duration get remaining => budget - _elapsed.elapsed;

  void start() {
    if (started) return;
    _elapsed.start();
    _timer = Timer(budget, () {
      _expired = true;
      cancel();
    });
  }

  void check() {
    if (_cancelled.isCompleted || remaining <= Duration.zero) {
      throw CloudRangeRemoteTransportException('分段恢复已停止',
          timedOut: _expired || remaining <= Duration.zero);
    }
  }

  Future<T> wait<T>(Future<T> task) => Future.any<T>([
        task,
        _cancelled.future.then<T>((_) =>
            throw CloudRangeRemoteTransportException('分段恢复已停止',
                timedOut: _expired)),
      ]);

  Future<HttpClientRequest> open(Future<HttpClientRequest> pending) =>
      wait(pending.then((request) {
        if (_cancelled.isCompleted) {
          request.abort();
          check();
        }
        _request = request;
        return request;
      }));

  Stream<List<int>> watch(Stream<List<int>> input) async* {
    final iterator = StreamIterator(input);
    _stopBody = () => unawaited(iterator.cancel());
    try {
      while (await iterator.moveNext()) {
        check();
        yield iterator.current;
      }
      check();
    } finally {
      _stopBody = null;
      await iterator.cancel();
    }
  }

  void cancel() {
    if (_cancelled.isCompleted) return;
    _cancelled.complete();
    _request?.abort();
    _stopBody?.call();
  }

  void finish() {
    _timer?.cancel();
    _request = null;
    _stopBody = null;
  }
}

import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:kanyingyin/services/cloud/range/openlist_stream_policy.dart';

import 'package:kanyingyin/platform/app_platform.dart';
import 'package:kanyingyin/services/cloud/cloud_background_work.dart';
import 'package:kanyingyin/services/cloud/cloud_playback_transport.dart';
import 'package:kanyingyin/services/cloud/range/cloud_range_chunk_cache.dart';
import 'package:kanyingyin/services/cloud/range/cloud_range_relay_protocol.dart';
import 'package:kanyingyin/services/cloud/range/cloud_range_remote_reader.dart';
import 'package:kanyingyin/services/cloud/range/signed_url_range_reader.dart';
import 'package:kanyingyin/utils/logger.dart';

enum CloudRangeRelayAdaptiveMode { base, boosted }

typedef CloudRangeRelayLog = void Function(String message);

class CloudRangeRelayAdaptivePolicy {
  const CloudRangeRelayAdaptivePolicy({
    required this.maxConcurrentReads,
    required this.maxConcurrentPrefetch,
    required this.prefetchAheadChunks,
    this.boostOnForegroundPressure = true,
    this.boostOnHealthyTransfer = false,
  })  : assert(maxConcurrentReads > 0),
        assert(maxConcurrentPrefetch > 0),
        assert(maxConcurrentPrefetch < maxConcurrentReads),
        assert(prefetchAheadChunks >= maxConcurrentPrefetch);

  final int maxConcurrentReads;
  final int maxConcurrentPrefetch;
  final int prefetchAheadChunks;
  final bool boostOnForegroundPressure;
  final bool boostOnHealthyTransfer;
}

class CloudRangeRelayTuning {
  const CloudRangeRelayTuning({
    required this.chunkSize,
    required this.maxChunks,
    required this.maxConcurrentReads,
    required this.maxConcurrentPrefetch,
    required this.prefetchAheadChunks,
    this.prefetchTailOnStart = true,
    this.minRemoteReadSize,
    this.initialRemoteReadSize,
    this.adaptivePolicy,
  })  : assert(chunkSize > 0),
        assert(maxChunks > 0),
        assert(maxConcurrentReads > 0),
        assert(maxConcurrentPrefetch > 0),
        assert(maxConcurrentPrefetch < maxConcurrentReads),
        assert(prefetchAheadChunks >= maxConcurrentPrefetch),
        assert(minRemoteReadSize == null || minRemoteReadSize > 0),
        assert(minRemoteReadSize == null || minRemoteReadSize <= chunkSize),
        assert(initialRemoteReadSize == null || initialRemoteReadSize > 0),
        assert(
          initialRemoteReadSize == null || minRemoteReadSize != null,
        ),
        assert(
          initialRemoteReadSize == null ||
              minRemoteReadSize == null ||
              initialRemoteReadSize >= minRemoteReadSize,
        ),
        assert(
          initialRemoteReadSize == null || initialRemoteReadSize <= chunkSize,
        );

  static const windows = CloudRangeRelayTuning(
    chunkSize: 4 * 1024 * 1024,
    maxChunks: 64,
    maxConcurrentReads: 5,
    maxConcurrentPrefetch: 4,
    prefetchAheadChunks: 8,
  );

  static const windowsQuarkAdaptive = CloudRangeRelayTuning(
    chunkSize: 4 * 1024 * 1024,
    maxChunks: 64,
    maxConcurrentReads: 2,
    maxConcurrentPrefetch: 1,
    prefetchAheadChunks: 2,
    minRemoteReadSize: 512 * 1024,
    initialRemoteReadSize: 1024 * 1024,
    adaptivePolicy: CloudRangeRelayAdaptivePolicy(
      maxConcurrentReads: 5,
      maxConcurrentPrefetch: 4,
      prefetchAheadChunks: 8,
      boostOnForegroundPressure: false,
      boostOnHealthyTransfer: true,
    ),
  );

  static const windows115 = CloudRangeRelayTuning(
    chunkSize: 16 << 20,
    maxChunks: 128,
    maxConcurrentReads: 2,
    maxConcurrentPrefetch: 1,
    prefetchAheadChunks: 2,
    minRemoteReadSize: 2 << 20,
    initialRemoteReadSize: 4 << 20,
    adaptivePolicy: CloudRangeRelayAdaptivePolicy(
      maxConcurrentReads: 5,
      maxConcurrentPrefetch: 4,
      prefetchAheadChunks: 6,
      boostOnForegroundPressure: false,
    ),
  );

  static const android = CloudRangeRelayTuning(
    chunkSize: 4 * 1024 * 1024,
    maxChunks: 32,
    maxConcurrentReads: 4,
    maxConcurrentPrefetch: 3,
    prefetchAheadChunks: 6,
  );

  static const androidTv = CloudRangeRelayTuning(
    chunkSize: 2 * 1024 * 1024,
    maxChunks: 16,
    maxConcurrentReads: 3,
    maxConcurrentPrefetch: 1,
    prefetchAheadChunks: 2,
    prefetchTailOnStart: false,
  );

  static const androidHighThroughput = CloudRangeRelayTuning(
    chunkSize: 4 * 1024 * 1024,
    maxChunks: 32,
    maxConcurrentReads: 6,
    maxConcurrentPrefetch: 5,
    prefetchAheadChunks: 10,
  );

  static const androidQuarkAdaptive = CloudRangeRelayTuning(
    chunkSize: 4 * 1024 * 1024,
    maxChunks: 48,
    maxConcurrentReads: 6,
    maxConcurrentPrefetch: 5,
    prefetchAheadChunks: 10,
    adaptivePolicy: CloudRangeRelayAdaptivePolicy(
      maxConcurrentReads: 8,
      maxConcurrentPrefetch: 7,
      prefetchAheadChunks: 14,
    ),
  );

  static const androidQuarkMt6877 = CloudRangeRelayTuning(
    chunkSize: 2 * 1024 * 1024,
    maxChunks: 64,
    maxConcurrentReads: 8,
    maxConcurrentPrefetch: 7,
    prefetchAheadChunks: 14,
    adaptivePolicy: CloudRangeRelayAdaptivePolicy(
      maxConcurrentReads: 10,
      maxConcurrentPrefetch: 9,
      prefetchAheadChunks: 18,
    ),
  );

  final int chunkSize;
  final int maxChunks;
  final int maxConcurrentReads;
  final int maxConcurrentPrefetch;
  final int prefetchAheadChunks;
  final bool prefetchTailOnStart;
  final int? minRemoteReadSize;
  final int? initialRemoteReadSize;
  final CloudRangeRelayAdaptivePolicy? adaptivePolicy;

  static CloudRangeRelayTuning forPlatform(
    AppPlatformCapabilities capabilities,
  ) {
    if (!capabilities.isAndroid) return windows;
    return capabilities.isAndroidTv ? androidTv : android;
  }
}

class CloudRangeRelaySession implements CloudPlaybackLease, PlaybackDemandSink {
  CloudRangeRelaySession._({
    required CloudRangeRemoteReader reader,
    required this.directory,
    required this.providerName,
    required this.tuning,
    required this.chunkSize,
    required this.maxChunks,
    required CloudRangeRelayLog log,
    required bool adaptiveOpenList,
  })  : _reader = reader,
        _log = log,
        _policy = adaptiveOpenList ? OpenListStreamPolicy() : null,
        _scheduler = _ReadScheduler(
          maxConcurrent: tuning.maxConcurrentReads,
          maxConcurrentPrefetch: tuning.maxConcurrentPrefetch,
          strictPrefetch: adaptiveOpenList,
        );

  static Future<CloudRangeRelaySession> start({
    required CloudRangeRemoteReader reader,
    required Directory directory,
    required String providerName,
    CloudRangeRelayTuning tuning = CloudRangeRelayTuning.windows,
    int? chunkSize,
    int? maxChunks,
    CloudRangeRelayLog? log,
    bool adaptiveOpenList = false,
  }) async {
    final session = CloudRangeRelaySession._(
      reader: reader,
      directory: directory,
      providerName: providerName,
      tuning: tuning,
      chunkSize: chunkSize ?? tuning.chunkSize,
      maxChunks: maxChunks ?? tuning.maxChunks,
      adaptiveOpenList: adaptiveOpenList &&
          identical(tuning, CloudRangeRelayTuning.windows115),
      log: log ?? ((message) => AppLogger().i(message)),
    );
    try {
      await session._start();
      return session;
    } on Object {
      await session.close();
      rethrow;
    }
  }

  final CloudRangeRemoteReader _reader;
  final Directory directory;
  final String providerName;
  final CloudRangeRelayTuning tuning;
  final int chunkSize;
  final int maxChunks;
  final CloudRangeRelayLog _log;
  final _ReadScheduler _scheduler;
  final OpenListStreamPolicy? _policy;
  final _sessionClock = Stopwatch()..start();
  PlaybackDemand? _demand;
  int _playerReconnects = 0;
  int? _deliveredEnd;
  double _latency = 0;
  bool _sampling = false;
  int _foregroundSerial = 0;
  int _lastStart = -1;
  final _prefetching = <int>{};
  final _streaming = <_ForegroundDelivery>{};

  @override
  void updateDemand(PlaybackDemand demand) {
    if (!_closed && _policy != null) _demand = demand;
  }

  @override
  void recordPlayerReconnect() {
    if (_closed || _policy == null) return;
    _log('OpenList115 event=player_reconnect count=${++_playerReconnects}');
  }

  StreamDiagnostics? get _diagnostics {
    final policy = _policy;
    if (policy == null) return null;
    return StreamDiagnostics(
        download: policy.down,
        upload: policy.up,
        bitrate: policy.bitrate,
        responseMs: policy.latencyMs,
        supplyLimited: policy.supplyLimited,
        estimated: policy.estimated,
        reads: policy.reads,
        active: _scheduler.active,
        buffer: policy.available,
        target: policy.target,
        strategy: policy.strategy,
        refreshes:
            _reader is SignedUrlRangeRemoteReader ? _reader.refreshCount : 0,
        reconnects: _playerReconnects);
  }

  void _cancelOldPrefetch() {
    _prefetchGeneration++;
    _scheduler.cancelQueuedPrefetch();
    if (_reader case SignedUrlRangeRemoteReader reader) {
      reader.cancelBackground();
    }
  }

  void _applyPolicy() {
    final policy = _policy!;
    if (currentMaxConcurrentReads == policy.reads &&
        currentMaxConcurrentPrefetch == policy.background) {
      return;
    }
    _adaptiveMode = policy.reads > 2
        ? CloudRangeRelayAdaptiveMode.boosted
        : CloudRangeRelayAdaptiveMode.base;
    if (policy.background == 0) _cancelOldPrefetch();
    _scheduler.updateLimits(
        maxConcurrent: policy.reads, maxConcurrentPrefetch: policy.background);
    _log(
        'OpenList115 event=limits strategy=${policy.strategy} active=${_scheduler.active} maxReads=${policy.reads} ahead=${policy.ahead} buffer=${policy.available} target=${policy.target}');
  }

  void _observeReader(SignedUrlRangeRemoteReader reader) {
    reader.onValidatedData = (offset, bytes) {
      final cache = _cache;
      if (cache != null) {
        _prefixes[cache.indexOf(offset)]?.accept(offset, bytes);
      }
      for (final delivery in _streaming) {
        delivery.accept(offset, bytes);
      }
    };
    reader.isForeground = (range) =>
        _cache == null || _waitingFor.containsKey(_cache!.indexOf(range.start));
    reader.onLatency =
        (value) => _latency = _latency == 0 ? value : (_latency + value) / 2;
    reader.onRejected = (status, foreground, hold) {
      if (_closed) return;
      _log(
          'OpenList115 event=reject status=$status foreground=$foreground active=${_scheduler.active} maxReads=$currentMaxConcurrentReads holdMs=${hold?.inMilliseconds ?? 0}');
      _policy!.reject(_sessionClock.elapsed,
          denied: status != 429, retryAfter: hold);
      _applyPolicy();
    };
    reader.onRecovery = (event, elapsed, foreground) {
      if (_closed) return;
      if (event == 'timeout') _policy!.timeout(_sessionClock.elapsed);
      if (event == 'transport' && !foreground) {
        _policy!.reject(_sessionClock.elapsed);
      }
      _applyPolicy();
      _log(
          'OpenList115 event=$event foreground=$foreground active=${_scheduler.active} refreshes=${reader.refreshCount} elapsedMs=$elapsed');
    };
  }

  Future<void> _sampleAdaptive(SignedUrlRangeRemoteReader reader) async {
    if (_closed || _sampling) return;
    _sampling = true;
    try {
      final peer = reader.peerAddress;
      final counters = peer == null
          ? null
          : await InterfaceCounters.read(peer).timeout(
              const Duration(milliseconds: 500),
              onTimeout: () => null);
      if (_closed) return;
      final elapsed = _sampleWatch.elapsed;
      final bytes = _sampleBytes;
      _sampleBytes = 0;
      _sampleWatch.reset();
      _recordTransfer(bytes, elapsed);
      final end = _deliveredEnd;
      final extra = end == null ? 0 : (_cache?.contiguousBytesFrom(end) ?? 0);
      _policy!.tick(
          now: _sessionClock.elapsed,
          transfer: bytes * 1e6 / max(1, elapsed.inMicroseconds),
          counters: counters,
          responseMs: _latency,
          demand: _demand,
          totalBytes: _totalLength,
          extraBytes: extra,
          chunkSize: chunkSize,
          maxChunks: maxChunks,
          busy: _scheduler.active > 0);
      _latency = 0;
      _applyPolicy();
      final demand = _demand;
      final now = _sessionClock.elapsed;
      final buffering = demand?.buffering ?? false;
      if (demand != null &&
          (_loggedBuffering != buffering ||
              now - _lastSampleLog >= const Duration(seconds: 5))) {
        _lastSampleLog = now;
        _loggedBuffering = buffering;
        _log('Stream115 event=sample '
            'buffering=$buffering seeking=${demand.seeking} '
            'cacheSec=${demand.bufferSeconds.toStringAsFixed(2)} '
            'contiguousBytes=$extra cachedBytes=${_cache?.cachedBytes ?? 0} '
            'downloadBps=${_bytesPerSecond.round()} '
            'bitrateBps=${_policy.bitrate?.round() ?? "unknown"} '
            'estimated=${_policy.estimated} speed=${demand.speed} '
            'responseMs=${_policy.latencyMs?.round() ?? "unknown"} '
            'active=${_scheduler.active} maxReads=${_policy.reads} '
            'strategy=${_policy.strategy} limited=${_policy.supplyLimited}');
      }
      if (end != null && end < totalLength && _policy.background > 0) {
        _fillAhead(end + extra, _prefetchGeneration);
      }
      _publish(phase: _status.phase, message: _status.message);
    } finally {
      _sampling = false;
    }
  }

  void _fillAhead(int offset, int generation) {
    final cache = _cache!;
    final policy = _policy!;
    if (generation != _prefetchGeneration ||
        policy.background == 0 ||
        _closed) {
      return;
    }
    var remaining = policy.ahead;
    while (offset < totalLength &&
        remaining-- > 0 &&
        _prefetching.length < policy.ahead) {
      final index = cache.indexOf(offset);
      if (!cache.hasOrLoading(index) && !_prefetching.contains(index)) {
        _launchPrefetch(offset, generation);
      }
      offset = cache.rangeAt(index).endInclusive + 1;
    }
  }

  final StreamController<CloudRangeRelayStatus> _statuses =
      StreamController<CloudRangeRelayStatus>.broadcast(sync: true);
  final Queue<_TransferSample> _transferSamples = Queue<_TransferSample>();
  final Set<Future<void>> _prefetchTasks = <Future<void>>{};
  final Set<Future<void>> _requestTasks = <Future<void>>{};
  final Set<Socket> _responses = <Socket>{};
  final Set<Socket> _disconnectedResponses = <Socket>{};

  CloudRangeChunkCache? _cache;
  HttpServer? _server;
  StreamSubscription<CloudRangeReaderEvent>? _readerEvents;
  late Uri _uri;
  late var _status = CloudRangeRelayStatus(
    providerName: providerName,
    phase: CloudRangeRelayPhase.connecting,
  );
  late int _totalLength;
  var _supportsRanges = false;
  var _receivedBytes = 0;
  bool get _is115 => identical(tuning, CloudRangeRelayTuning.windows115);
  final _waitingFor = <int, int>{};
  final _prefixes = <int, _ValidatedChunkPrefix>{};
  Timer? _sampleTimer;
  void Function()? _releaseStream;
  int _sampleBytes = 0;
  Duration _lastSampleLog = Duration.zero;
  bool? _loggedBuffering;
  int _idleSamples = 0;
  final _sampleWatch = Stopwatch();
  var _prefetchGeneration = 0;
  var _adaptiveMode = CloudRangeRelayAdaptiveMode.base;
  int? _lastForegroundChunk;
  var _closed = false;
  Future<void>? _closeFuture;

  Uri get uri => _uri;
  int get totalLength => _totalLength;
  String get contentType => _reader.contentType;
  CloudRangeRelayAdaptiveMode get adaptiveMode => _adaptiveMode;
  int get currentMaxConcurrentReads => _scheduler.maxConcurrent;
  int get currentMaxConcurrentPrefetch => _scheduler.maxConcurrentPrefetch;

  @override
  CloudRangeRelayStatus get currentStatus => _status;

  @override
  Stream<CloudRangeRelayStatus> get statuses => _statuses.stream;

  Future<void> _start() async {
    final minRemoteReadSize = tuning.minRemoteReadSize;
    if (minRemoteReadSize != null &&
        _reader is CloudRangeAdaptiveRemoteReader) {
      final adaptiveReader = _reader as CloudRangeAdaptiveRemoteReader;
      adaptiveReader.configureAdaptiveReads(
        minReadSize: minRemoteReadSize,
        initialReadSize: tuning.initialRemoteReadSize ?? chunkSize,
        maxReadSize: chunkSize,
      );
    }
    if (_policy != null && _reader is SignedUrlRangeRemoteReader) {
      _observeReader(_reader);
    }
    _readerEvents = _reader.events.listen((event) {
      if (_is115) {
        _adjust115(event);
        return;
      }
      switch (event) {
        case CloudRangeReaderEvent.reconnecting:
        case CloudRangeReaderEvent.refreshing:
          _returnToBase(event.name);
          _publish(
            phase: CloudRangeRelayPhase.reconnecting,
            message: '$providerName正在重新连接',
          );
        case CloudRangeReaderEvent.healthy:
          _logTransferEvent('healthy');
          if (tuning.adaptivePolicy?.boostOnHealthyTransfer ?? false) {
            _boost('healthy_transfer');
          }
        case CloudRangeReaderEvent.slow:
          _logTransferEvent('slow');
          _returnToBase('slow_transfer');
      }
    });
    final metadata = await _reader.probe();
    if (_closed) throw StateError('中转会话已关闭');
    _totalLength = metadata.totalLength;
    _supportsRanges = metadata.supportsRanges;
    if (_is115) {
      _releaseStream = CloudBackgroundWork.shared.beginStream();
      if (_reader case SignedUrlRangeRemoteReader reader) {
        reader.onBytes = (count) => _sampleBytes += count;
        _sampleWatch.start();
        _sampleTimer = Timer.periodic(const Duration(seconds: 1), (_) {
          if (_policy != null) {
            unawaited(_sampleAdaptive(reader));
            return;
          }
          if (_sampleBytes == 0) {
            _idleSamples++;
          } else {
            _idleSamples = 0;
          }
          if (_idleSamples <= 5) {
            _recordTransfer(_sampleBytes, _sampleWatch.elapsed);
            if (_idleSamples == 5) _transferSamples.clear();
            _publish(phase: _status.phase, message: _status.message);
          }
          _sampleWatch.reset();
          _sampleBytes = 0;
        });
      }
    }
    if (_supportsRanges) {
      _cache = CloudRangeChunkCache(
        directory: directory,
        totalLength: metadata.totalLength,
        chunkSize: chunkSize,
        edgeSize: _is115 ? tuning.minRemoteReadSize : null,
        maxChunks: maxChunks,
      );
    }
    final server = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
      shared: false,
    );
    _server = server;
    final token = _createToken();
    _uri = Uri(
      scheme: 'http',
      host: InternetAddress.loopbackIPv4.address,
      port: server.port,
      path: '/$token',
    );
    server.listen((request) {
      late final Future<void> task;
      task = _handleRequest(request).whenComplete(() {
        _requestTasks.remove(task);
      });
      _requestTasks.add(task);
    });
    if (_supportsRanges) {
      _publish(
        phase: CloudRangeRelayPhase.prefetching,
        message: '$providerName预缓冲中',
      );
      _launchPrefetch(0, _prefetchGeneration);
      if (tuning.prefetchTailOnStart && metadata.totalLength > chunkSize) {
        final tailOffset = metadata.totalLength - 1;
        _launchPrefetch(tailOffset, _prefetchGeneration);
      }
    } else {
      _publish(
        phase: CloudRangeRelayPhase.ready,
        message: '$providerName仅支持顺序播放，拖动不可用',
      );
    }
  }

  String _createToken() {
    final random = Random.secure();
    return <int>[for (var index = 0; index < 16; index++) random.nextInt(256)]
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join();
  }

  Future<void> _handleRequest(HttpRequest request) async {
    final response = request.response..bufferOutput = false;
    Socket? responseSocket;
    try {
      if (!_isAuthorizedLocalRequest(request)) {
        await _emptyResponse(response, HttpStatus.notFound);
        return;
      }
      if (request.method != 'GET' && request.method != 'HEAD') {
        response.headers.set(HttpHeaders.allowHeader, 'GET, HEAD');
        await _emptyResponse(response, HttpStatus.methodNotAllowed);
        return;
      }

      _setCommonHeaders(response);
      if (request.method == 'HEAD') {
        response
          ..statusCode = HttpStatus.ok
          ..contentLength = totalLength;
        await response.close();
        return;
      }

      final rangeHeader = request.headers.value(HttpHeaders.rangeHeader);
      if (!_supportsRanges) {
        if (rangeHeader != null) {
          try {
            final requested = parseSingleHttpRange(rangeHeader, totalLength);
            if (requested.start != 0 ||
                requested.endInclusive != totalLength - 1) {
              throw RangeNotSatisfiable(totalLength);
            }
          } on RangeNotSatisfiable catch (error) {
            response.headers.set(
              HttpHeaders.contentRangeHeader,
              error.contentRange,
            );
            await _emptyResponse(
              response,
              HttpStatus.requestedRangeNotSatisfiable,
            );
            return;
          }
        }
        response
          ..statusCode = HttpStatus.ok
          ..contentLength = totalLength
          ..persistentConnection = false;
        responseSocket = await _detach(response);
        await _reader.streamAll(responseSocket);
        await responseSocket.close();
        _publish(phase: CloudRangeRelayPhase.ready);
        return;
      }
      late final ByteRange range;
      if (rangeHeader == null) {
        range = ByteRange(0, totalLength - 1);
        response.statusCode = HttpStatus.ok;
      } else {
        try {
          range = parseSingleHttpRange(rangeHeader, totalLength);
        } on RangeNotSatisfiable catch (error) {
          response.headers.set(
            HttpHeaders.contentRangeHeader,
            error.contentRange,
          );
          await _emptyResponse(
            response,
            HttpStatus.requestedRangeNotSatisfiable,
          );
          return;
        }
        response
          ..statusCode = HttpStatus.partialContent
          ..headers.set(
            HttpHeaders.contentRangeHeader,
            range.contentRange(totalLength),
          );
      }
      response
        ..contentLength = range.length
        ..persistentConnection = false;
      responseSocket = await _detach(response);
      await _serveRange(responseSocket, range);
      await responseSocket.close();
    } on Object catch (error) {
      if (error is CloudRangeRemoteProtocolException ||
          error is CloudRangeRemoteAuthenticationException ||
          error is CloudRangeRemoteTransportException ||
          error is CloudChunkLoadException) {
        _publish(
          phase: CloudRangeRelayPhase.failed,
          message: '$providerName分段读取失败',
        );
      }
      try {
        response
          ..statusCode = HttpStatus.badGateway
          ..contentLength = 0;
      } on Object {
        // 响应已经开始时只能关闭连接，不能再修改状态码。
      }
      try {
        if (responseSocket != null) {
          responseSocket.destroy();
        } else {
          await response.close();
        }
      } on Object {
        // 客户端主动断开不影响中转会话继续服务其他请求。
      }
    } finally {
      _responses.remove(responseSocket);
      _disconnectedResponses.remove(responseSocket);
    }
  }

  Future<Socket> _detach(HttpResponse response) async {
    final socket = await response.detachSocket(writeHeaders: true);
    if (_closed) {
      socket.destroy();
      throw StateError('中转会话已关闭');
    }
    _responses.add(socket);
    // 旁路写入不等待整段结束。必须立即订阅异步错误，旧连接失败不影响共享下载。
    unawaited(
        socket.done.then<void>((_) {}, onError: (Object _, StackTrace __) {
      if (_responses.contains(socket)) _disconnectedResponses.add(socket);
      for (final delivery in _streaming) {
        if (identical(delivery.sink, socket)) delivery.disconnect();
      }
      socket.destroy();
    }));
    return socket;
  }

  bool _isAuthorizedLocalRequest(HttpRequest request) {
    if (request.connectionInfo?.remoteAddress.address !=
        InternetAddress.loopbackIPv4.address) {
      return false;
    }
    final host = request.headers.host?.toLowerCase();
    return host == InternetAddress.loopbackIPv4.address &&
        request.uri.path == _uri.path;
  }

  void _setCommonHeaders(HttpResponse response) {
    if (_supportsRanges) {
      response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
    }
    response.headers
      ..set(HttpHeaders.contentTypeHeader, contentType)
      ..set(HttpHeaders.cacheControlHeader, 'no-store');
  }

  Future<void> _emptyResponse(HttpResponse response, int statusCode) async {
    response
      ..statusCode = statusCode
      ..contentLength = 0;
    await response.close();
  }

  Future<void> _serveRange(IOSink response, ByteRange requested) async {
    if (_policy != null) {
      _log('Stream115 event=range start=${requested.start} '
          'length=${requested.length}');
    }
    // 文件尾的索引探测可与正片并行，不应覆盖当前播放位置或取消正在预读的正片。
    final tailProbe = _policy != null &&
        totalLength > 2 * chunkSize &&
        requested.start >= totalLength - tuning.minRemoteReadSize!;
    final generation = tailProbe
        ? _prefetchGeneration
        : _noteForegroundRequest(requested.start);
    final serial = tailProbe ? null : ++_foregroundSerial;
    var current = requested.start;
    while (current <= requested.endInclusive && !_closed) {
      final segment = _cache!.rangeAt(_cache!.indexOf(current));
      final delivery = _policy == null
          ? null
          : _ForegroundDelivery(response, current,
              min(segment.endInclusive, requested.endInclusive));
      if (delivery != null) _streaming.add(delivery);
      late final CloudRangeChunkHandle handle;
      try {
        final pending =
            _acquireChunk(current, priority: _ReadPriority.foreground);
        if (delivery != null) {
          // 进入相邻预读段时，先追赶已下载前缀，再接收后续实时字节。
          _prefixes[_cache!.indexOf(current)]?.replay(delivery);
        }
        if (serial == _foregroundSerial && _policy != null) {
          _fillAhead(segment.endInclusive + 1, generation);
        }
        handle = await pending;
      } finally {
        if (delivery != null) _streaming.remove(delivery);
      }
      try {
        if (_closed || _disconnectedResponses.contains(response)) return;
        final end = handle.range.endInclusive < requested.endInclusive
            ? handle.range.endInclusive
            : requested.endInclusive;
        if (delivery != null && delivery.next > current) {
          // 每段最多排队一段数据。下游慢时等待当前前缀送达后再读文件。
          await response.flush();
          current = delivery.next;
        }
        // 播放器跳转会随时断开旧连接。由本层持有文件流，写入失败时
        // await for 会先取消读取、等待文件关闭，再释放缓存分段。
        if (current <= end) {
          await for (final bytes
              in handle.openRead(start: current, endInclusive: end)) {
            if (_closed) return;
            await response.addStream(Stream<List<int>>.value(bytes));
          }
        }
        current = end + 1;
        if (_policy == null) {
          _launchSequentialPrefetch(handle.range, generation);
        } else if (serial == _foregroundSerial) {
          _deliveredEnd = current;
          _lastForegroundChunk = _cache!.indexOf(current - 1);
          _fillAhead(current, _prefetchGeneration);
        }
      } finally {
        await handle.release();
      }
    }
  }

  int _noteForegroundRequest(int offset) {
    final chunkIndex = _cache!.indexOf(offset);
    final previous = _lastForegroundChunk;
    if (previous != null && (chunkIndex - previous).abs() > 1) {
      if (_policy == null) {
        _prefetchGeneration++;
      } else if (offset != _lastStart) {
        _deliveredEnd = null;
        _policy.seek(_sessionClock.elapsed);
        // 前台即将接管的目标段不能随旧预读一起被取消。
        _waitingFor[chunkIndex] = (_waitingFor[chunkIndex] ?? 0) + 1;
        _scheduler.promote(chunkIndex);
        _cancelOldPrefetch();
        if ((_waitingFor[chunkIndex] = _waitingFor[chunkIndex]! - 1) == 0) {
          _waitingFor.remove(chunkIndex);
        }
      }
    }
    _lastStart = offset;
    _lastForegroundChunk = chunkIndex;
    return _prefetchGeneration;
  }

  Future<CloudRangeChunkHandle> _acquireChunk(
    int offset, {
    required _ReadPriority priority,
    int? prefetchGeneration,
  }) async {
    final cache = _cache!;
    final index = cache.indexOf(offset);
    final foreground = priority == _ReadPriority.foreground;
    if (_is115 && foreground) {
      _waitingFor[index] = (_waitingFor[index] ?? 0) + 1;
      _scheduler.promote(index);
    }
    var shared = false;
    var sharedPrefetch = false;
    _ValidatedChunkPrefix? ownedPrefix;
    Future<CloudRangeChunkHandle> acquire() => cache.acquire(
          offset,
          (range, destination) async {
            if (_policy != null &&
                !foreground &&
                !_waitingFor.containsKey(index) &&
                (prefetchGeneration != _prefetchGeneration ||
                    _policy.background == 0)) {
              throw const CloudRangeRemoteTransportException('预读已取消');
            }
            await _scheduler.run(
                _waitingFor.containsKey(index)
                    ? _ReadPriority.foreground
                    : priority,
                index, () async {
              // 跳转后取消尚未开始的旧预取，保留前台正在共享的分段。
              if (_is115 &&
                  prefetchGeneration != null &&
                  prefetchGeneration != _prefetchGeneration &&
                  !_waitingFor.containsKey(index)) {
                throw const CloudRangeRemoteTransportException('已取消上次位置的预取');
              }
              final stopwatch = Stopwatch()..start();
              if (_policy != null) {
                _prefixes[index] = ownedPrefix = _ValidatedChunkPrefix(range);
              }
              await _reader.readTo(range, destination);
              _policy?.success();
              stopwatch.stop();
              if (_sampleTimer == null) {
                _recordTransfer(range.length, stopwatch.elapsed);
              }
            });
          },
          onAccess: (access) {
            shared = access == CloudRangeChunkAccess.inFlight;
            sharedPrefetch = shared && _prefetching.contains(index);
            if (priority == _ReadPriority.foreground &&
                access != CloudRangeChunkAccess.cached) {
              _boostForForegroundPressure();
            }
          },
        );
    try {
      late final CloudRangeChunkHandle handle;
      try {
        handle = await acquire();
      } on CloudRangeRemoteTransportException {
        if (!_is115 || !foreground || !shared || _closed) rethrow;
        if (_policy != null && !sharedPrefetch) rethrow;
        handle = await acquire();
      }
      if (!_is115 ||
          foreground ||
          _status.phase == CloudRangeRelayPhase.prefetching) {
        _publish(phase: CloudRangeRelayPhase.ready);
      }
      return handle;
    } finally {
      // 缓存发布完成后才释放前缀，共享读者和旧任务不能清理新一轮下载。
      if (ownedPrefix != null && identical(_prefixes[index], ownedPrefix)) {
        _prefixes.remove(index);
      }
      if (_is115 &&
          foreground &&
          (_waitingFor[index] = _waitingFor[index]! - 1) == 0) {
        _waitingFor.remove(index);
      }
    }
  }

  void _adjust115(CloudRangeReaderEvent event) {
    if (_policy != null) {
      if (event == CloudRangeReaderEvent.slow ||
          event == CloudRangeReaderEvent.healthy) {
        return;
      }
      final range =
          _reader is SignedUrlRangeRemoteReader ? _reader.recoveryRange : null;
      final waiting = range != null &&
          _cache != null &&
          _waitingFor.containsKey(_cache!.indexOf(range.start));
      if (waiting &&
          (_demand == null ||
              _demand!.buffering ||
              _demand!.bufferSeconds < 1)) {
        _publish(
            phase: CloudRangeRelayPhase.reconnecting,
            message: '$providerName正在重新连接');
      }
      return;
    }
    final healthy = event == CloudRangeReaderEvent.healthy;
    final limit = (currentMaxConcurrentReads + (healthy ? 1 : -1))
        .clamp(1, tuning.adaptivePolicy!.maxConcurrentReads);
    if (limit != currentMaxConcurrentReads) {
      _adaptiveMode = limit > tuning.maxConcurrentReads
          ? CloudRangeRelayAdaptiveMode.boosted
          : CloudRangeRelayAdaptiveMode.base;
      _scheduler.updateLimits(
          maxConcurrent: limit, maxConcurrentPrefetch: limit - 1);
      _logAdaptiveTransition(event.name);
    }
    if (healthy || event == CloudRangeReaderEvent.slow) return;
    final range =
        _reader is SignedUrlRangeRemoteReader ? _reader.recoveryRange : null;
    final waiting = range != null &&
        _cache != null &&
        _waitingFor.containsKey(_cache!.indexOf(range.start));
    _log(
        'CloudRangeRelaySession: provider=115 event=${event.name} foreground=$waiting');
    if (waiting) {
      _publish(
          phase: CloudRangeRelayPhase.reconnecting,
          message: '$providerName正在重新连接');
    }
  }

  void _launchSequentialPrefetch(ByteRange current, int generation) {
    if (generation != _prefetchGeneration ||
        (_is115 && currentMaxConcurrentReads == 1)) {
      return;
    }
    var offset = current.endInclusive + 1;
    for (var distance = 1; distance <= _prefetchAheadChunks; distance++) {
      if (offset >= totalLength) break;
      _launchPrefetch(offset, generation);
      offset = _cache!.rangeAt(_cache!.indexOf(offset)).endInclusive + 1;
    }
  }

  int get _prefetchAheadChunks =>
      _adaptiveMode == CloudRangeRelayAdaptiveMode.boosted
          ? tuning.adaptivePolicy!.prefetchAheadChunks
          : tuning.prefetchAheadChunks;

  void _boostForForegroundPressure() {
    final policy = tuning.adaptivePolicy;
    if (_closed ||
        policy == null ||
        !policy.boostOnForegroundPressure ||
        _adaptiveMode == CloudRangeRelayAdaptiveMode.boosted) {
      return;
    }
    _boost('foreground_cache_pressure');
  }

  void _boost(String reason) {
    final policy = tuning.adaptivePolicy;
    if (_closed ||
        policy == null ||
        _adaptiveMode == CloudRangeRelayAdaptiveMode.boosted) {
      return;
    }
    _adaptiveMode = CloudRangeRelayAdaptiveMode.boosted;
    _scheduler.updateLimits(
      maxConcurrent: policy.maxConcurrentReads,
      maxConcurrentPrefetch: policy.maxConcurrentPrefetch,
    );
    _logAdaptiveTransition(reason);
  }

  void _returnToBase(String reason) {
    if (_closed || _adaptiveMode == CloudRangeRelayAdaptiveMode.base) return;
    _adaptiveMode = CloudRangeRelayAdaptiveMode.base;
    _scheduler.updateLimits(
      maxConcurrent: tuning.maxConcurrentReads,
      maxConcurrentPrefetch: tuning.maxConcurrentPrefetch,
    );
    _logAdaptiveTransition(reason);
  }

  void _logAdaptiveTransition(String reason) {
    _log(
      'CloudRangeRelaySession: provider=$providerName '
      'mode=${_adaptiveMode.name} '
      'maxReads=$currentMaxConcurrentReads '
      'maxPrefetch=$currentMaxConcurrentPrefetch reason=$reason',
    );
  }

  void _logTransferEvent(String event) {
    _log(
      'CloudRangeRelaySession: provider=$providerName event=$event '
      'throughputKiBps=${(_bytesPerSecond / 1024).round()} '
      'cachedBytes=${_cache?.cachedBytes ?? 0} '
      'mode=${_adaptiveMode.name}',
    );
  }

  void _launchPrefetch(int offset, int generation) {
    if (_closed || offset < 0 || offset >= totalLength) return;
    final index = _cache!.indexOf(offset);
    if (_policy != null &&
        (_policy.background == 0 || !_prefetching.add(index))) {
      return;
    }
    late final Future<void> task;
    task = _prefetch(offset, generation)
        .catchError((Object _) {})
        .whenComplete(() {
      _prefetchTasks.remove(task);
      _prefetching.remove(index);
    });
    _prefetchTasks.add(task);
  }

  Future<void> _prefetch(int offset, int generation) async {
    if (_closed || generation != _prefetchGeneration) return;
    final handle = await _acquireChunk(
      offset,
      priority: _ReadPriority.prefetch,
      prefetchGeneration: generation,
    );
    await handle.release();
  }

  void _recordTransfer(int bytes, Duration elapsed) {
    final completedAt = DateTime.now();
    _receivedBytes += bytes;
    _transferSamples.add(
      _TransferSample(
        startedAt: completedAt.subtract(elapsed),
        completedAt: completedAt,
        bytes: bytes,
      ),
    );
    final cutoff = completedAt.subtract(const Duration(seconds: 5));
    while (_transferSamples.isNotEmpty &&
        _transferSamples.first.completedAt.isBefore(cutoff)) {
      _transferSamples.removeFirst();
    }
  }

  double get _bytesPerSecond {
    if (_transferSamples.isEmpty) return 0;
    var bytes = 0;
    var startedAt = _transferSamples.first.startedAt;
    var completedAt = _transferSamples.first.completedAt;
    for (final sample in _transferSamples) {
      bytes += sample.bytes;
      if (sample.startedAt.isBefore(startedAt)) startedAt = sample.startedAt;
      if (sample.completedAt.isAfter(completedAt)) {
        completedAt = sample.completedAt;
      }
    }
    final microseconds = completedAt.difference(startedAt).inMicroseconds;
    if (bytes == 0 || microseconds <= 0) return 0;
    return bytes * Duration.microsecondsPerSecond / microseconds;
  }

  void _publish({
    required CloudRangeRelayPhase phase,
    String? message,
  }) {
    if (_closed || _statuses.isClosed) return;
    final status = CloudRangeRelayStatus(
      providerName: providerName,
      phase: phase,
      bytesPerSecond: _bytesPerSecond,
      receivedBytes: _receivedBytes,
      cachedBytes: _cache?.cachedBytes ?? 0,
      diagnostics: _diagnostics,
      message: message,
    );
    _status = status;
    _statuses.add(status);
  }

  @override
  Future<void> close() => _closeFuture ??= _close();

  Future<void> _close() async {
    _closed = true;
    _sampleTimer?.cancel();
    _releaseStream?.call();
    if (_reader case SignedUrlRangeRemoteReader reader) {
      reader.onBytes = null;
      reader.onValidatedData = null;
      reader.onLatency = null;
      reader.onRejected = null;
      reader.onRecovery = null;
    }
    _prefixes.clear();
    if (tuning.adaptivePolicy != null) {
      _log(
        'CloudRangeRelaySession: provider=$providerName '
        'event=session_closed receivedBytes=$_receivedBytes '
        'mode=${_adaptiveMode.name}',
      );
    }
    _prefetchGeneration++;
    await _server?.close(force: true);
    for (final socket in _responses.toList()) {
      socket.destroy();
    }
    _scheduler.close();
    await _readerEvents?.cancel();
    await _reader.close();
    for (final task in _requestTasks.toList()) {
      try {
        await task;
      } on Object {
        // 关闭中被取消的本机请求无需继续传播。
      }
    }
    for (final task in _prefetchTasks.toList()) {
      try {
        await task;
      } on Object {
        // 关闭中被取消的预取无需继续传播。
      }
    }
    await _cache?.close();
    if (_cache == null && await directory.exists()) {
      await directory.delete(recursive: true);
    }
    await _statuses.close();
  }
}

// 仅在段正在下载时保存已校验的连续前缀，不读取尚未刷盘的 .part 文件。
class _ValidatedChunkPrefix {
  _ValidatedChunkPrefix(this.range) : _end = range.start;
  final ByteRange range;
  final _parts = <(int, Uint8List)>[];
  int _end;

  void accept(int offset, List<int> bytes) {
    if (offset > _end || _end > range.endInclusive) return;
    final start = _end - offset;
    final end = min(bytes.length, range.endInclusive - offset + 1);
    if (start >= end) return;
    final data = Uint8List(end - start)..setRange(0, end - start, bytes, start);
    _parts.add((_end, data));
    _end += data.length;
  }

  void replay(_ForegroundDelivery delivery) {
    for (final (offset, bytes) in _parts) {
      delivery.accept(offset, bytes);
      if (delivery.next > delivery.endInclusive) break;
    }
  }
}

// 仅旁路交付已通过 Range 校验且紧邻当前读指针的字节。
// 重试、并行探测和相邻段均不能插入重复或错位数据。
class _ForegroundDelivery {
  _ForegroundDelivery(this.sink, this.next, this.endInclusive);
  final IOSink sink;
  int next;
  final int endInclusive;
  bool _disconnected = false;

  void disconnect() => _disconnected = true;

  void accept(int offset, List<int> bytes) {
    if (_disconnected || next > endInclusive || offset > next) return;
    final start = next - offset;
    final end = min(bytes.length, endInclusive - offset + 1);
    if (start >= end) return;
    try {
      sink.add(start == 0 && end == bytes.length
          ? bytes
          : bytes.sublist(start, end));
      next = offset + end;
    } on Object {
      // 本机播放器断开不能让其他读者共用的上游下载失败。
      _disconnected = true;
    }
  }
}

enum _ReadPriority { foreground, prefetch }

class _ReadScheduler {
  _ReadScheduler({
    required this.strictPrefetch,
    required int maxConcurrent,
    required int maxConcurrentPrefetch,
  })  : assert(maxConcurrent > 0),
        assert(maxConcurrentPrefetch >= 0),
        assert(maxConcurrentPrefetch < maxConcurrent),
        _maxConcurrent = maxConcurrent,
        _maxConcurrentPrefetch = maxConcurrentPrefetch;

  final bool strictPrefetch;
  int _maxConcurrent;
  int _maxConcurrentPrefetch;
  final Queue<_ScheduledRead> _foreground = Queue<_ScheduledRead>();
  final Queue<_ScheduledRead> _prefetch = Queue<_ScheduledRead>();
  final _runningPrefetch = <int, _ScheduledRead>{};
  var _active = 0;
  var _activePrefetch = 0;
  var _closed = false;

  int get active => _active;
  void cancelQueuedPrefetch() {
    while (_prefetch.isNotEmpty) {
      _prefetch
          .removeFirst()
          .completer
          .completeError(const CloudRangeRemoteTransportException('取消旧预读'));
    }
  }

  int get maxConcurrent => _maxConcurrent;
  int get maxConcurrentPrefetch => _maxConcurrentPrefetch;

  void updateLimits({
    required int maxConcurrent,
    required int maxConcurrentPrefetch,
  }) {
    if (_closed) return;
    if (maxConcurrent <= 0 ||
        maxConcurrentPrefetch < 0 ||
        maxConcurrentPrefetch >= maxConcurrent) {
      throw ArgumentError('读取并发参数无效');
    }
    _maxConcurrent = maxConcurrent;
    _maxConcurrentPrefetch = maxConcurrentPrefetch;
    _drain();
  }

  void promote(int index) {
    final active = _runningPrefetch.remove(index);
    if (active != null) {
      active.priority = _ReadPriority.foreground;
      _activePrefetch--;
      _drain();
      return;
    }
    final task = _prefetch.where((item) => item.index == index).firstOrNull;
    if (task == null) return;
    _prefetch.remove(task);
    task.priority = _ReadPriority.foreground;
    _foreground.addFirst(task);
    _drain();
  }

  Future<void> run(
      _ReadPriority priority, int index, Future<void> Function() action) {
    if (_closed) return Future<void>.error(StateError('远程读取调度器已关闭'));
    final scheduled = _ScheduledRead(priority, index, action);
    switch (priority) {
      case _ReadPriority.foreground:
        _foreground.add(scheduled);
      case _ReadPriority.prefetch:
        _prefetch.add(scheduled);
    }
    _drain();
    return scheduled.completer.future;
  }

  void _drain() {
    while (!_closed && _active < maxConcurrent) {
      final scheduled = _foreground.isNotEmpty
          ? _foreground.removeFirst()
          : _prefetch.isNotEmpty &&
                  (_activePrefetch < maxConcurrentPrefetch ||
                      (!strictPrefetch && maxConcurrent == 1))
              ? _prefetch.removeFirst()
              : null;
      if (scheduled == null) return;
      _active++;
      if (scheduled.priority == _ReadPriority.prefetch) {
        _activePrefetch++;
        _runningPrefetch[scheduled.index] = scheduled;
      }
      scheduled.action().then(
        (_) => scheduled.completer.complete(),
        onError: (Object error, StackTrace stackTrace) {
          scheduled.completer.completeError(error, stackTrace);
        },
      ).whenComplete(() {
        _active--;
        if (scheduled.priority == _ReadPriority.prefetch) {
          _activePrefetch--;
          _runningPrefetch.remove(scheduled.index);
        }
        _drain();
      });
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    final error = StateError('远程读取调度器已关闭');
    for (final queue in <Queue<_ScheduledRead>>[_foreground, _prefetch]) {
      while (queue.isNotEmpty) {
        queue.removeFirst().completer.completeError(error);
      }
    }
  }
}

class _ScheduledRead {
  _ScheduledRead(this.priority, this.index, this.action);

  _ReadPriority priority;
  final int index;
  final Future<void> Function() action;
  final Completer<void> completer = Completer<void>();
}

class _TransferSample {
  const _TransferSample({
    required this.startedAt,
    required this.completedAt,
    required this.bytes,
  });

  final DateTime startedAt;
  final DateTime completedAt;
  final int bytes;
}

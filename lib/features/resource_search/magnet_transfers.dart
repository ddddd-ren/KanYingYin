import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:kanyingyin/features/library/application/media_library_category.dart';
import 'package:kanyingyin/features/settings/application/typed_settings.dart';
import 'package:kanyingyin/modules/cloud/cloud_source.dart';
import 'package:kanyingyin/modules/cloud/quark/quark_magnet.dart';
import 'package:kanyingyin/repositories/cloud_source_repository.dart';
import 'package:kanyingyin/services/cloud/core/cloud_core.dart';
import 'package:kanyingyin/services/cloud/cloud_source_badge.dart';
import 'package:kanyingyin/services/cloud/openlist/openlist_client.dart';
import 'package:kanyingyin/services/cloud/p115/p115_api.dart';
import 'package:kanyingyin/services/cloud/p115/p115_drive_client.dart';
import 'package:kanyingyin/services/cloud/p115/p115_offline.dart';
import 'package:kanyingyin/services/cloud/quark/quark_api_client.dart';
import 'package:synchronized/synchronized.dart';

enum MagnetStage {
  submitting('提交中'),
  queued('等待下载'),
  running('下载中'),
  checking('核对网盘文件'),
  paused('等待核实'),
  uncertain('提交结果待确认'),
  failed('下载失败'),
  saved('已保存'),
  indexing('正在更新媒体库'),
  indexFailed('已保存，入库失败'),
  indexed('已保存，媒体库已更新');

  const MagnetStage(this.label);
  final String label;

  bool get poll => this == queued || this == running || this == checking;
  bool get canRetry => this == failed || this == uncertain;
}

final class MagnetJob {
  MagnetJob({
    required this.link,
    required this.sourceId,
    required this.sourceName,
    required this.directory,
    required this.files,
    required this.title,
    required this.autoIndex,
    required this.created,
    this.provider = CloudSourceType.quark,
    this.percent,
    this.fileId,
    this.stage = MagnetStage.submitting,
    this.taskId = '',
    this.endpoint,
    this.serverOpenList = false,
    this.receipt,
  });

  final MagnetLink link;
  final CloudSourceType provider;
  final String sourceId;
  final String sourceName;
  final CloudRemoteRef directory;
  final List<MagnetFile> files;
  final String title;
  final bool autoIndex;
  final DateTime created;
  MagnetStage stage;
  String taskId;
  final String? endpoint;
  final bool serverOpenList;
  OpenListReceipt? receipt;
  int? percent;
  String? fileId;
  String? notice;
  int missed = 0;

  bool get wholePackage =>
      provider == CloudSourceType.p115 || provider == CloudSourceType.openList;
  String get providerLabel => provider == CloudSourceType.openList
      ? (serverOpenList ? '115 · 服务器 OpenList' : '115 · 本机 OpenList')
      : wholePackage
          ? '115'
          : '夸克';
  String get destinationLabel {
    if (provider != CloudSourceType.openList) return sourceName;
    if (sourceName == '115 · OpenList' ||
        sourceName == 'OpenList' ||
        sourceName.contains(serverOpenList ? '服务器 OpenList' : '本机 OpenList')) {
      return sourceName.contains('115') && sourceName != '115 · OpenList'
          ? sourceName
          : providerLabel;
    }
    return '$providerLabel · $sourceName';
  }

  String get displayTitle => title.trim().isNotEmpty
      ? title
      : files.firstOrNull?.name ?? '磁力链接 · ${link.hash.substring(0, 8)}';
  bool overlaps(MagnetJob other) =>
      link.hash == other.link.hash &&
      provider == other.provider &&
      endpoint == other.endpoint &&
      sourceId == other.sourceId &&
      directory.id == other.directory.id &&
      (wholePackage ||
          files.any((file) => other.files.any((f) => f.number == file.number)));

  // 不保存解析令牌、原始磁力参数、网盘凭据、网页地址或服务端错误正文。
  Map<String, Object> toJson() => {
        'hash': link.hash,
        'provider': provider.name,
        if (endpoint != null) 'endpoint': endpoint!,
        if (serverOpenList) 'serverOpenList': true,
        if (receipt != null) 'receipt': receipt!.toJson(),
        if (percent != null) 'percent': percent!,
        if (fileId != null) 'fileId': fileId!,
        'source': sourceId,
        'sourceName': sourceName,
        'directory': directory.toJson(),
        'files': files.map((file) => file.toJson()).toList(),
        'title': title,
        'auto': autoIndex,
        'created': created.millisecondsSinceEpoch,
        'stage': stage.name,
        'task': taskId,
      };

  factory MagnetJob.restore(Map<Object?, Object?> map) {
    final link = MagnetLink.tryParse('magnet:?xt=urn:btih:${map['hash']}');
    final provider = switch (map['provider']) {
      null || 'quark' => CloudSourceType.quark,
      'p115' => CloudSourceType.p115,
      'openList' => CloudSourceType.openList,
      _ => throw const FormatException('未知转存来源'),
    };
    final directory = CloudRemoteRef.fromJson(
        Map<String, Object?>.from(map['directory'] as Map));
    final files = (map['files'] as List)
        .map((e) => MagnetFile.fromJson(e as Map<Object?, Object?>))
        .toList();
    if (link == null ||
        directory.id.isEmpty ||
        directory.path.isEmpty ||
        (provider == CloudSourceType.quark
            ? files.isEmpty
            : files.isNotEmpty) ||
        files.any((file) => !file.isMedia || file.number < 0)) {
      throw const FormatException('磁力转存记录无效');
    }
    var stage = MagnetStage.values.byName(map['stage'] as String);
    final task = map['task'] as String;
    final fileId = map['fileId'] as String?;
    final percent = map['percent'] as int?;
    final endpoint = map['endpoint'] as String?;
    final receipt = map['receipt'] == null
        ? null
        : OpenListReceipt.restore(map['receipt'] as Map<Object?, Object?>);
    if (provider == CloudSourceType.openList &&
        (!OpenListReceipt.validDirectory(directory) ||
            endpoint == null ||
            !RegExp(r'^[0-9a-f]{64}$').hasMatch(endpoint) ||
            task.isNotEmpty && !OpenListReceipt.validId(task) ||
            (stage.poll ||
                    stage == MagnetStage.indexing ||
                    stage == MagnetStage.paused ||
                    stage == MagnetStage.indexFailed) &&
                receipt == null ||
            percent != null && (percent < 0 || percent > 100))) {
      throw const FormatException('OpenList 任务记录无效');
    }
    if (provider == CloudSourceType.p115 &&
        (!_valid115Directory(directory) ||
            task.isNotEmpty && !RegExp(r'^[a-f0-9]{40}$').hasMatch(task) ||
            fileId != null && !RegExp(r'^[1-9]\d*$').hasMatch(fileId) ||
            percent != null && (percent < 0 || percent > 100))) {
      throw const FormatException('115 任务记录无效');
    }
    if (stage == MagnetStage.submitting || stage.poll && task.isEmpty) {
      stage = MagnetStage.uncertain;
    } else if (stage == MagnetStage.indexing) {
      stage = MagnetStage.checking;
    }
    return MagnetJob(
      link: link,
      provider: provider,
      endpoint: endpoint,
      serverOpenList: map['serverOpenList'] == true,
      receipt: receipt,
      percent: percent,
      fileId: fileId,
      sourceId: map['source'] as String,
      sourceName: map['sourceName'] as String,
      directory: directory,
      files: files,
      title: map['title'] as String,
      autoIndex: map['auto'] == true,
      created: DateTime.fromMillisecondsSinceEpoch(map['created'] as int),
      stage: stage,
      taskId: task,
    );
  }
}

bool _valid115Directory(CloudRemoteRef directory) =>
    RegExp(r'^(0|[1-9]\d*)$').hasMatch(directory.id) &&
    directory.path.startsWith('/') &&
    (directory.id == '0') ==
        (CloudSourcePathScope.normalizePath(directory.path) == '/');

String magnetError(Object error,
    [CloudSourceType provider = CloudSourceType.quark]) {
  if (provider == CloudSourceType.openList) {
    if (error is! CloudDriveException) return '请检查 OpenList 服务和 115 挂载';
    return switch (error.type) {
      CloudDriveErrorType.authentication => '请在网盘设置中重新登录 OpenList',
      CloudDriveErrorType.permission =>
        error.message ?? '请检查 OpenList 写入和离线下载权限',
      CloudDriveErrorType.notFound => error.message ?? '请核对 OpenList 的来源、目录和任务',
      CloudDriveErrorType.rateLimited => '请求过于频繁，已暂停查询，请稍后重试',
      CloudDriveErrorType.incompatible => '无法核对 OpenList 返回的任务，请在 OpenList 查看',
      _ => '无法连接 OpenList，请检查服务是否已启动',
    };
  }
  if (provider == CloudSourceType.p115) {
    if (error is! CloudDriveException) return '操作失败，请检查网络和 115 网盘设置';
    return switch (error.type) {
      CloudDriveErrorType.authentication => '请在网盘设置中重新扫码授权 115',
      CloudDriveErrorType.insufficientSpace => '115 网盘空间不足',
      CloudDriveErrorType.rateLimited => '115 请求过于频繁，请稍后重试',
      CloudDriveErrorType.permission => error.message ?? '请检查 115 云下载权限和配额',
      CloudDriveErrorType.notFound => error.message ?? '请检查 115 来源和保存目录',
      CloudDriveErrorType.taskFailed => '115 未接受任务，请检查磁力链接和目录',
      CloudDriveErrorType.incompatible => '115 未返回可用的云下载结果',
      _ => '无法连接 115，请稍后重试',
    };
  }
  if (error is! CloudDriveException) return '操作失败，请检查网络和夸克网盘设置后重试';
  return switch (error.type) {
    CloudDriveErrorType.authentication => '请在网盘设置中重新登录夸克',
    CloudDriveErrorType.permission => '夸克拒绝了请求，请检查账号的云下载权限和配额',
    CloudDriveErrorType.insufficientSpace => '夸克网盘空间不足',
    CloudDriveErrorType.rateLimited => '夸克请求过于频繁，请稍后重试',
    CloudDriveErrorType.notFound => error.message ?? '未找到网盘目录或资源，请重新选择',
    CloudDriveErrorType.timeout ||
    CloudDriveErrorType.taskTimeout =>
      '请求超时，请稍后重试',
    CloudDriveErrorType.incompatible => '夸克未返回可用结果，请检查云下载权限或更换磁力版本',
    CloudDriveErrorType.cancelled => '已取消解析',
    _ => '无法连接夸克，请检查网络后重试',
  };
}

/// 任务独立于页面存活。只有用户确认的任务才会在下次启动时继续查询。
final class MagnetTransfers extends ChangeNotifier {
  MagnetTransfers({
    required this.settings,
    required this.sources,
    required this.credentials,
    required this.refreshSource,
    this.refreshDirectory,
    this.clientFactory = _client,
    this.p115ApiFactory = P115Api.new,
    this.openListFactory = _openList,
    this.interval = const Duration(seconds: 12),
  }) {
    final history = settings.readRaw(SettingBoxKey.quarkMagnetHistory);
    if (history is List) {
      for (final item in history.whereType<Map<Object?, Object?>>()) {
        try {
          _jobs.add(MagnetJob.restore(item));
        } on Object {
          // 单条损坏的本地记录不影响其他任务或媒体库启动。
        }
      }
    }
    _schedule();
  }

  static QuarkMagnetApi _client(String cookie) =>
      QuarkMagnetClient(cookie: cookie);
  final TypedSettings settings;
  final CloudSourceRepository sources;
  final CloudCredentialStore credentials;
  final Future<void> Function(String sourceId) refreshSource;
  final Future<void> Function(String, CloudRemoteRef)? refreshDirectory;
  final QuarkMagnetApi Function(String cookie) clientFactory;
  final P115Api Function() p115ApiFactory;
  final OpenListClient Function(CloudSource, CloudCredentialStore)
      openListFactory;
  final Duration interval;
  final _jobs = <MagnetJob>[];
  final _busy = <MagnetJob>{};
  final _writeLock = Lock();
  final _indexLock = Lock();
  Timer? _timer;
  bool _closed = false;
  bool storageError = false;
  List<MagnetJob> get jobs => List.unmodifiable(_jobs);
  bool busy(MagnetJob job) => _busy.contains(job);

  Map<Object?, Object?> get _defaults {
    final raw = settings.readRaw(SettingBoxKey.quarkMagnetDirectories);
    return raw is Map ? Map<Object?, Object?>.from(raw) : {};
  }

  // 保留旧目录键，同一 OpenList 来源更换服务地址后需重新选择。
  String _key(CloudSource source, MediaLibraryCategory category) => source
              .type ==
          CloudSourceType.openList
      ? 'openlist/${OpenListReceipt.endpoint(source)}/${source.id}/${category.name}'
      : '${source.type == CloudSourceType.p115 ? '115/' : ''}${source.id}/${category.name}';

  CloudRemoteRef? directoryFor(
      CloudSource source, MediaLibraryCategory category) {
    final raw = _defaults[_key(source, category)];
    if (raw is Map && raw['id'] is String && raw['path'] is String) {
      return CloudRemoteRef.fromJson(Map<String, Object?>.from(raw));
    }
    return source.defaultTransferDirectory;
  }

  Future<void> remember(CloudSource source, MediaLibraryCategory category,
          CloudRemoteRef directory) =>
      settings.put(SettingBoxKey.quarkMagnetDirectories,
          _defaults..[_key(source, category)] = directory.toJson());

  static OpenListClient _openList(
          CloudSource source, CloudCredentialStore store) =>
      OpenListClient(
          source: source,
          credentialStore: store,
          allowSelfSignedCertificate: source.allowSelfSignedCertificate);

  Future<OpenListClient> _connectOpenList(String id, String? endpoint) async {
    final source = await sources.getById(id);
    if (source == null ||
        !source.enabled ||
        source.type != CloudSourceType.openList ||
        !OpenListAddress.supports115(source.baseUrl) ||
        endpoint != OpenListReceipt.endpoint(source)) {
      throw const CloudDriveException(CloudDriveErrorType.notFound,
          message: 'OpenList 来源已变更，请重新选择');
    }
    return openListFactory(source, credentials);
  }

  Future<void> checkOpenList115(
      CloudSource source, CloudRemoteRef directory) async {
    final client =
        await _connectOpenList(source.id, OpenListReceipt.endpoint(source));
    try {
      await client.check115(directory);
    } finally {
      await client.close();
    }
  }

  Future<P115Offline> _connect115(String sourceId) async {
    final source = await sources.getById(sourceId);
    if (source == null ||
        !source.enabled ||
        source.type != CloudSourceType.p115) {
      throw const CloudDriveException(CloudDriveErrorType.notFound,
          message: '请先添加或启用 115 网盘来源');
    }
    if (!hasP115Credential(await credentials.read(sourceId))) throw p115Login;
    return P115Offline(P115DriveClient(
        P115Session(sourceId, credentials, api: p115ApiFactory())));
  }

  Future<int> quota115(String sourceId) async {
    final client = await _connect115(sourceId);
    try {
      return await client.quota();
    } finally {
      await client.close();
    }
  }

  Future<QuarkMagnetApi> connect(String sourceId) async {
    final source = await sources.getById(sourceId);
    if (source == null ||
        !source.enabled ||
        source.type != CloudSourceType.quark) {
      throw const CloudDriveException(CloudDriveErrorType.notFound,
          message: '请先添加或启用夸克网盘来源');
    }
    final cookie = (await credentials.read(sourceId))?.cookie?.trim();
    if (cookie == null || cookie.isEmpty) {
      throw const CloudDriveException(CloudDriveErrorType.authentication);
    }
    return clientFactory(cookie);
  }

  void _changed() {
    if (!_closed) notifyListeners();
  }

  Future<bool> _save() => _writeLock.synchronized(() async {
        try {
          await settings.put(SettingBoxKey.quarkMagnetHistory,
              _jobs.map((job) => job.toJson()).toList());
          storageError = false;
        } on Object {
          storageError = true;
        }
        _changed();
        return !storageError;
      });

  Future<MagnetJob> submit({
    required CloudSource source,
    required CloudRemoteRef directory,
    required MagnetPreview preview,
    required Set<int> numbers,
    required bool autoIndex,
    MagnetJob? retry,
  }) async {
    if (source.type != CloudSourceType.quark) {
      throw const CloudDriveException(CloudDriveErrorType.notFound);
    }
    return _enqueue(
        source: source,
        directory: directory,
        link: preview.link,
        title: preview.title,
        files: preview.selected(numbers),
        preview: preview,
        autoIndex: autoIndex,
        retry: retry);
  }

  Future<MagnetJob> submit115({
    required CloudSource source,
    required CloudRemoteRef directory,
    required MagnetLink link,
    required String title,
    required bool autoIndex,
    MagnetJob? retry,
  }) async {
    if (source.type == CloudSourceType.openList
        ? !OpenListAddress.supports115(source.baseUrl) ||
            !OpenListReceipt.validDirectory(directory)
        : source.type != CloudSourceType.p115 ||
            !_valid115Directory(directory)) {
      throw const CloudDriveException(CloudDriveErrorType.notFound);
    }
    return _enqueue(
        source: source,
        directory: directory,
        link: link,
        title: title,
        files: const [],
        autoIndex: autoIndex,
        retry: retry);
  }

  Future<MagnetJob> _enqueue({
    required CloudSource source,
    required CloudRemoteRef directory,
    required MagnetLink link,
    required String title,
    required List<MagnetFile> files,
    required bool autoIndex,
    MagnetPreview? preview,
    MagnetJob? retry,
  }) async {
    if (directory.id.trim().isEmpty ||
        directory.path.trim().isEmpty ||
        !source.enabled) {
      throw const CloudDriveException(CloudDriveErrorType.notFound);
    }
    final job = MagnetJob(
      link: link,
      provider: source.type,
      serverOpenList: source.connection == CloudConnection.server,
      endpoint: source.type == CloudSourceType.openList
          ? OpenListReceipt.endpoint(source)
          : null,
      sourceId: source.id,
      sourceName: source.name,
      directory: directory,
      files: files,
      title: title,
      autoIndex: autoIndex,
      created: DateTime.now(),
    );
    if (retry != null &&
        (!retry.stage.canRetry ||
            !_jobs.contains(retry) ||
            retry.provider != job.provider ||
            retry.endpoint != job.endpoint ||
            retry.link.hash != job.link.hash ||
            retry.sourceId != source.id ||
            retry.directory != directory)) {
      throw const FormatException('任务已发生变化，请刷新后重试');
    }
    if (_jobs.any((old) =>
        old != retry && old.stage != MagnetStage.failed && old.overlaps(job))) {
      throw const FormatException('同一目录已有相同文件的任务，请查看转存任务');
    }
    // 在首个异步操作之前占位，连续点击也只能提交一次。
    _jobs.insert(0, job);
    if (retry != null) _jobs.remove(retry);
    if (!await _save()) {
      _jobs.remove(job);
      if (retry != null) _jobs.insert(0, retry);
      _changed();
      throw const FormatException('无法保存任务记录，未提交到网盘');
    }
    QuarkMagnetApi? client;
    P115Offline? offline;
    OpenListClient? openList;
    var sent = false;
    try {
      if (job.provider == CloudSourceType.openList) {
        openList = await _connectOpenList(source.id, job.endpoint);
        final receipt = await openList.prepare115(directory);
        if (retry?.receipt != null &&
            (retry!.receipt!.account != receipt.account ||
                retry.receipt!.tool != receipt.tool)) {
          throw const CloudDriveException(CloudDriveErrorType.notFound);
        }
        job.receipt = receipt;
        if (!await _save()) {
          throw const CloudDriveException(CloudDriveErrorType.taskFailed);
        }
        sent = true;
        job.taskId = await openList.add115(directory, link, receipt);
      } else if (job.wholePackage) {
        offline = await _connect115(source.id);
        job.taskId = await offline.submit(link, directory.id);
      } else {
        client = await connect(source.id);
        job.taskId = await client.submit(
          preview: preview!,
          numbers: job.files.map((f) => f.number).toSet(),
          directoryId: directory.id,
        );
      }
      job.stage = MagnetStage.queued;
    } on Object catch (error) {
      final rejected = client == null && offline == null && !sent ||
          error is CloudDriveException &&
              const {
                CloudDriveErrorType.taskFailed,
                CloudDriveErrorType.permission,
                CloudDriveErrorType.authentication,
                CloudDriveErrorType.insufficientSpace,
                CloudDriveErrorType.rateLimited,
                CloudDriveErrorType.notFound
              }.contains(error.type);
      job.stage = rejected ? MagnetStage.failed : MagnetStage.uncertain;
      job.notice = rejected
          ? magnetError(error, job.provider)
          : '请先在${job.providerLabel}核对是否已创建任务，避免重复下载';
    } finally {
      await client?.close();
      await offline?.close();
      await openList?.close();
      await _save();
      _schedule();
    }
    return job;
  }

  void _schedule() {
    if (_closed || _timer != null || !_jobs.any((job) => job.stage.poll)) {
      return;
    }
    _timer = Timer(interval, () async {
      final groups = <String, List<MagnetJob>>{};
      for (final job in jobs.where((job) => job.stage.poll)) {
        (groups[job.endpoint ?? job.sourceId] ??= []).add(job);
      }
      await Future.wait(groups.values.map((group) async {
        for (final job in group) {
          if (_closed) break;
          await refresh(job);
        }
      }));
      _timer = null;
      _schedule();
    });
  }

  Future<void> refresh(MagnetJob job) async {
    if (_closed ||
        !_jobs.contains(job) ||
        job.taskId.isEmpty ||
        !(job.stage.poll ||
            job.stage == MagnetStage.paused ||
            job.stage == MagnetStage.indexFailed) ||
        !_busy.add(job)) {
      return;
    }
    _changed();
    final previous = job.stage;
    final retryIndex = previous == MagnetStage.indexFailed;
    QuarkMagnetApi? api;
    P115Offline? offline;
    OpenListClient? openList;
    var packageBytes = 0;
    final oldPercent = job.percent;
    final oldFile = job.fileId;
    try {
      job.notice = null;
      var state = MagnetRemoteState.completed;
      if (job.provider == CloudSourceType.openList) {
        openList = await _connectOpenList(job.sourceId, job.endpoint);
        final task = await openList.status115(
            job.taskId, job.directory, job.link, job.receipt!);
        state = task.state;
        job.percent = task.percent;
        packageBytes = task.bytes;
      } else if (job.wholePackage) {
        offline = await _connect115(job.sourceId);
        if (job.fileId == null) {
          final task = await offline.status(job.taskId, job.directory.id);
          state = task.state;
          job.percent = task.percent;
          if (state == MagnetRemoteState.completed) job.fileId = task.fileId;
        }
      } else {
        api = await connect(job.sourceId);
        if (!retryIndex && previous != MagnetStage.checking) {
          state = await api.status(job.taskId);
        }
      }
      switch (state) {
        case MagnetRemoteState.queued:
        case MagnetRemoteState.running:
          job.missed = 0;
          job.stage = state == MagnetRemoteState.queued
              ? MagnetStage.queued
              : MagnetStage.running;
        case MagnetRemoteState.failed:
        case MagnetRemoteState.cancelled:
          job.stage = MagnetStage.failed;
          job.notice = state == MagnetRemoteState.cancelled
              ? '${job.providerLabel}任务已取消'
              : '${job.providerLabel}未能完成下载';
        case MagnetRemoteState.completed:
          job.stage = MagnetStage.checking;
          final saved = openList != null
              ? await openList.saved115(
                  job.directory, job.receipt!, packageBytes)
              : offline != null
                  ? await offline.saved(job.directory, job.fileId)
                  : await api!.saved(
                      directoryId: job.directory.id,
                      title: job.title,
                      files: job.files);
          if (!saved) {
            if (++job.missed >= (openList != null ? 2 : 5)) {
              job.stage = MagnetStage.paused;
            }
            job.notice = '${job.providerLabel}已报告完成，尚未在目标目录核对到文件';
          } else if (!job.autoIndex) {
            job.stage = MagnetStage.saved;
          } else {
            job.stage = MagnetStage.indexing;
            await _save();
            await _indexLock.synchronized(() => _addToLibrary(job));
            job.stage = MagnetStage.indexed;
          }
      }
    } on Object catch (error) {
      if (job.stage == MagnetStage.indexing || retryIndex) {
        job.stage = MagnetStage.indexFailed;
        job.notice = '文件已保存，重试只会更新媒体库';
      } else {
        if (++job.missed >= 3 ||
            error is CloudDriveException &&
                (error.type == CloudDriveErrorType.authentication ||
                    error.type == CloudDriveErrorType.rateLimited)) {
          job.stage = MagnetStage.paused;
        }
        job.notice = magnetError(error, job.provider);
      }
    } finally {
      await api?.close();
      await offline?.close();
      await openList?.close();
      if (job.stage == MagnetStage.saved || job.stage == MagnetStage.indexed) {
        job.receipt = null;
      }
      _busy.remove(job);
      if (previous != job.stage ||
          oldPercent != job.percent ||
          oldFile != job.fileId ||
          storageError) {
        await _save();
      } else {
        _changed();
      }
      _schedule();
    }
  }

  Future<void> _addToLibrary(MagnetJob job) async {
    final source = await sources.updateSource(job.sourceId, (current) {
      if (!current.enabled ||
          current.type != job.provider ||
          current.type == CloudSourceType.openList &&
              job.endpoint != OpenListReceipt.endpoint(current)) {
        throw const CloudDriveException(CloudDriveErrorType.notFound);
      }
      if (current.type == CloudSourceType.openList) {
        return CloudSourcePathScope.includeVerified115(
            current, [job.directory]);
      }
      return CloudSourcePathScope.includeDirectory(current, job.directory);
    });
    if (source == null) {
      throw const CloudDriveException(CloudDriveErrorType.notFound);
    }
    if (job.provider == CloudSourceType.openList && refreshDirectory != null) {
      await refreshDirectory!(job.sourceId, job.directory);
    } else {
      await refreshSource(job.sourceId);
    }
  }

  @override
  void dispose() {
    _closed = true;
    _timer?.cancel();
    super.dispose();
  }
}

part of 'openlist_client.dart';

const _invalidTask = CloudDriveException(CloudDriveErrorType.incompatible);
const _missingDirectory = CloudDriveException(CloudDriveErrorType.notFound,
    message: '请选择 OpenList 中挂载的 115 目录');

String _digest(String value) => sha256.convert(utf8.encode(value)).toString();

/// 仅保存核对任务需要的摘要，不保存 OpenList 账号、服务器返回的任务名或目录清单。
final class OpenListReceipt {
  const OpenListReceipt(this.tool, this.account, this.destination, this.before);
  final String tool;
  final String account;
  final String destination;
  final Set<String> before;

  static String endpoint(CloudSource source) =>
      _digest(OpenListAddress.normalize(source.baseUrl));

  static bool validDirectory(CloudRemoteRef directory) =>
      directory.id == directory.path &&
      CloudSourcePathScope.normalizePath(directory.path) == directory.path &&
      !directory.path.split('/').any((part) => part == '..' || part == '.') &&
      !RegExp(r'[\x00-\x1f]').hasMatch(directory.path);

  static bool validId(String value) =>
      RegExp(r'^[\w-]{1,128}$').hasMatch(value);

  Map<String, Object> toJson() => {
        'tool': tool,
        'account': account,
        'destination': destination,
        'before': before.toList(),
      };

  factory OpenListReceipt.restore(Map<Object?, Object?> data) {
    final receipt = OpenListReceipt(
        data['tool'] as String,
        data['account'] as String,
        data['destination'] as String,
        (data['before'] as List).cast<String>().toSet());
    if (!OpenListClient._providers115.contains(receipt.tool) ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(receipt.account) ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(receipt.destination) ||
        receipt.before.any((s) => !RegExp(r'^[0-9a-f]{16}$').hasMatch(s))) {
      throw const FormatException('无效的 OpenList 任务记录');
    }
    return receipt;
  }
}

extension OpenListOffline on OpenListClient {
  Future<Set<String>> _tools() async {
    try {
      final response =
          await _dio.get<Object?>('/api/public/offline_download_tools');
      final body = response.data;
      if (body is! Map || body['code'] != 200 || body['data'] is! List) {
        if (body is Map && body['code'] == 429) {
          throw const CloudDriveException(CloudDriveErrorType.rateLimited);
        }
        throw _invalidTask;
      }
      return (body['data'] as List).whereType<String>().toSet();
    } on DioException catch (error) {
      throw OpenListClient._mapDioError(error);
    }
  }

  Future<({String account, int permission, String destination})> _user(
      CloudRemoteRef directory) async {
    final me = await _post('/api/me', const {}, get: true);
    final id = me['id'];
    final permission = me['permission'];
    final base = me['base_path'];
    if (id is! int || permission is! int || base is! String) throw _invalidTask;
    // OpenList 返回的任务路径包含用户主目录，须按完整路径核对。
    final path = CloudSourcePathScope.normalizePath('$base/${directory.path}');
    return (
      account: _digest(jsonEncode([id, base])),
      destination: _digest(path),
      permission: permission
    );
  }

  void _checkDirectory(CloudRemoteRef directory) {
    if (_source.type != CloudSourceType.openList ||
        !OpenListAddress.supports115(_source.baseUrl) ||
        !OpenListReceipt.validDirectory(directory)) {
      throw _missingDirectory;
    }
  }

  Future<String> require115Directory(CloudRemoteRef directory) async {
    final tool = await directory115Provider(directory);
    if (tool == null) throw _missingDirectory;
    return tool;
  }

  Future<String?> directory115Provider(CloudRemoteRef directory) async {
    _checkDirectory(directory);
    // 4.2.4 的 fs/list 固定返回 unknown，必须读取目录本身。
    final data =
        await _post('/api/fs/get', {'path': directory.path, 'password': ''});
    final tool = data['provider'];
    if (data['is_dir'] != true ||
        !OpenListClient._providers115.contains(tool)) {
      return null;
    }
    return tool as String;
  }

  Future<({String tool, String account, String destination})> check115(
      CloudRemoteRef directory) async {
    _checkDirectory(directory);
    final tools = await _tools();
    const unavailable = CloudDriveException(CloudDriveErrorType.permission,
        message: '未启用对应的 115 云下载工具。请在 OpenList 的离线下载设置中配置 115 临时目录，或复制磁力链接。');
    if (!tools.any(OpenListClient._providers115.contains)) throw unavailable;
    final tool = await require115Directory(directory);
    if (!tools.contains(tool)) throw unavailable;
    final user = await _user(directory);
    // OpenList 权限的第 2、3 位分别为添加离线任务和写入内容。
    if (user.permission & 4 == 0) {
      throw const CloudDriveException(CloudDriveErrorType.permission,
          message: '当前 OpenList 账号没有添加离线下载任务的权限');
    }
    final data = await _post('/api/fs/list', {
      'path': directory.path,
      'password': '',
      'page': 1,
      'per_page': 1,
      'refresh': false,
    });
    if (data['write'] != true ||
        user.permission & 8 == 0 && data['write_content_bypass'] != true) {
      throw const CloudDriveException(CloudDriveErrorType.permission,
          message: '该目录无写入或刷新权限，请检查 OpenList 设置');
    }
    if (_source.openListViaTunnel ||
        !OpenListAddress.isLocal(_source.baseUrl)) {
      // 只确认能查询任务，不保存或展示服务器的其他任务。
      final credential = await _authenticated(null);
      try {
        final response =
            await _dio.get<Object?>('/api/task/offline_download/undone',
                options: Options(headers: {
                  if (credential?.token?.isNotEmpty == true)
                    'Authorization': credential!.token,
                }));
        final data = response.data;
        if (data is! Map || data['code'] != 200 || data['data'] is! List) {
          if (data is Map && data['code'] == 429) {
            throw const CloudDriveException(CloudDriveErrorType.rateLimited);
          }
          throw const CloudDriveException(CloudDriveErrorType.permission,
              message: '服务器未开放任务查询，未提交下载。可以复制磁力链接。');
        }
      } on DioException catch (error) {
        throw OpenListClient._mapDioError(error);
      }
    }
    return (tool: tool, account: user.account, destination: user.destination);
  }

  Future<OpenListReceipt> prepare115(CloudRemoteRef directory) async {
    final target = await check115(directory);
    final entries =
        await _listing(directory.path, refresh: true, requireWrite: true);
    return OpenListReceipt(target.tool, target.account, target.destination,
        entries.map((entry) => _digest(entry.name).substring(0, 16)).toSet());
  }

  Future<String> add115(CloudRemoteRef directory, MagnetLink link,
      OpenListReceipt receipt) async {
    _checkDirectory(directory);
    final result = await _post(
        '/api/fs/add_offline_download',
        {
          'urls': [link.url],
          'path': directory.path,
          'tool': receipt.tool,
          'delete_policy': 'delete_never',
        },
        retryLogin: false);
    final tasks = result['tasks'];
    if (tasks is! List || tasks.length != 1 || tasks.single is! Map) {
      throw _invalidTask;
    }
    final task = tasks.single as Map<Object?, Object?>;
    final id = task['id'];
    if (id is! String ||
        !OpenListReceipt.validId(id) ||
        !_matches(task, link, receipt)) {
      throw _invalidTask;
    }
    return id;
  }

  bool _matches(
      Map<Object?, Object?> task, MagnetLink link, OpenListReceipt receipt) {
    final name = task['name'];
    final prefix = 'download ${link.url} to (';
    if (name is! String || !name.startsWith(prefix) || !name.endsWith(')')) {
      return false;
    }
    final path = name.substring(prefix.length, name.length - 1);
    return path.startsWith('/') &&
        _digest(CloudSourcePathScope.normalizePath(path)) ==
            receipt.destination;
  }

  Future<({MagnetRemoteState state, int? percent, int bytes})> status115(
      String id,
      CloudRemoteRef directory,
      MagnetLink link,
      OpenListReceipt receipt) async {
    _checkDirectory(directory);
    final user = await _user(directory);
    if (!OpenListReceipt.validId(id) ||
        user.account != receipt.account ||
        user.destination != receipt.destination) {
      throw _missingDirectory;
    }
    final task =
        await _post('/api/task/offline_download/info?tid=$id', const {});
    if (task['id'] != id || !_matches(task, link, receipt)) {
      throw _invalidTask;
    }
    final state = switch (task['state']) {
      0 || 5 || 8 || 9 => MagnetRemoteState.queued,
      1 || 3 || 6 => MagnetRemoteState.running,
      2 => MagnetRemoteState.completed,
      4 => MagnetRemoteState.cancelled,
      7 => MagnetRemoteState.failed,
      _ => throw _invalidTask,
    };
    final progress = task['progress'];
    final bytes = task['total_bytes'];
    return (
      state: state,
      percent: progress is num && progress.isFinite
          ? progress.clamp(0, 100).floor()
          : null,
      bytes: bytes is int ? bytes : 0
    );
  }

  Future<bool> saved115(
      CloudRemoteRef directory, OpenListReceipt receipt, int bytes) async {
    _checkDirectory(directory);
    if (bytes <= 0 || await require115Directory(directory) != receipt.tool) {
      return false;
    }
    final entries = await _listing(directory.path, refresh: true);
    final added = entries
        .where(
            (e) => !receipt.before.contains(_digest(e.name).substring(0, 16)))
        .toList();
    // 缺少文件 ID 时仅接受唯一新增项，整包大小必须和任务一致，歧义时留待核实。
    if (added.length != 1) return false;
    final entry = added.single;
    if (!entry.isDirectory) {
      return entry.size == bytes && LocalVideoFileTypes.isVideoPath(entry.name);
    }
    final pending = [entry.remotePath];
    var total = 0;
    var hasVideo = false;
    for (var count = 0; pending.isNotEmpty; count++) {
      if (count >= 24) return false;
      await Future<void>.delayed(const Duration(milliseconds: 250));
      for (final item in await _listing(pending.removeLast())) {
        if (item.isDirectory) {
          pending.add(item.remotePath);
        } else {
          total += item.size;
          if (total > bytes) return false;
          if (item.size > 0 && LocalVideoFileTypes.isVideoPath(item.name)) {
            hasVideo = true;
          }
        }
      }
    }
    return hasVideo && total == bytes;
  }
}

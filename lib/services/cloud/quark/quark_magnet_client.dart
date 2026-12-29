part of 'quark_api_client.dart';

/// 和分享转存共用夸克的请求策略。解析只取清单，提交始终由用户确认。
final class QuarkMagnetClient extends QuarkApiClient implements QuarkMagnetApi {
  QuarkMagnetClient({required super.cookie, super.dio, super.delay});

  static const _incompatible =
      CloudDriveException(CloudDriveErrorType.incompatible);
  static const _params = {'pr': 'ucpro', 'fr': 'pc'};

  Future<Map<String, Object?>> _post(
    String action,
    Map<String, Object?> data,
  ) async {
    final result = await _request(
      'POST',
      Uri.https('drive.quark.cn', '/1/clouddrive/offline/download/$action'),
      queryParameters: {..._params, 'api_ver': '2'},
      data: data,
      offline: true,
      // 提交超时不能判断服务端是否受理，禁止自动重发。
      retry: action == 'parse',
    );
    return _data(result);
  }

  static Map<String, Object?> _data(Object? result) {
    if (result is! Map<String, Object?>) throw _incompatible;
    final data = result['data'] ?? result;
    if (data is! Map<String, Object?>) throw _incompatible;
    return data;
  }

  @override
  Future<MagnetPreview> preview(MagnetLink link,
      {bool Function()? cancelled}) async {
    for (var attempt = 0; attempt < 15; attempt++) {
      if (attempt > 0) await _delay(const Duration(seconds: 2));
      if (cancelled?.call() == true) {
        throw const CloudDriveException(CloudDriveErrorType.cancelled);
      }
      final data = await _post('parse', {
        'url': link.url,
        'fid': '',
        'title': '',
        'parse_mode': 0,
        'cookie': '',
        'referer': '',
        'page_url': '',
        'entry': 'download',
        'req_info': {'method': '', 'body': '', 'is_multipart': false},
        'conflict_mode': 4,
        'save_path': '',
        'auto_download': false,
        'support_v2_play': true,
      });
      if (data['finished'] == false) continue;
      final token = data['token'];
      final files = data['files'];
      if (data['finished'] != true ||
          token is! String ||
          token.isEmpty ||
          files is! List ||
          files.isEmpty) {
        throw _incompatible;
      }
      final media = <int, MagnetFile>{};
      void readFiles(List<Object?> items, int depth) {
        if (depth > 24) throw _incompatible;
        for (final item in items) {
          if (item is! Map) throw _incompatible;
          final children = item['files'] ?? item['children'];
          if (children is List && children.isNotEmpty) {
            readFiles(children, depth + 1);
            continue;
          }
          final name = item['file_name'];
          final number = int.tryParse('${item['file_no']}');
          // 合并文件夹会返回逗号分隔的编号，不能把未知内容当成可选视频。
          if (item['dir'] == true ||
              number == null ||
              number < 0 ||
              name is! String ||
              name.isEmpty) {
            continue;
          }
          final file = MagnetFile(
            number: number,
            name: name,
            size: int.tryParse('${item['size']}') ?? 0,
            path: item['path'] is String ? item['path'] as String : '',
          );
          if (file.isMedia) {
            if (media.containsKey(number)) throw _incompatible;
            media[number] = file;
          }
        }
      }

      readFiles(files, 0);
      if (media.isEmpty) {
        throw const CloudDriveException(CloudDriveErrorType.notFound,
            message: '夸克未返回可单独选择的视频或字幕，请更换磁力版本');
      }
      return MagnetPreview(
        link: link,
        token: token,
        title: data['title'] is String ? data['title'] as String : '',
        files: List.unmodifiable(media.values),
      );
    }
    throw const CloudDriveException(CloudDriveErrorType.taskTimeout);
  }

  @override
  Future<String> submit({
    required MagnetPreview preview,
    required Set<int> numbers,
    required String directoryId,
  }) async {
    final files = preview.selected(numbers);
    if (directoryId.trim().isEmpty || preview.token.isEmpty) {
      throw _incompatible;
    }
    final data = await _post('submit', {
      'token': preview.token,
      'entry': 'download',
      'parse_mode': 0,
      'pdir_fid': directoryId,
      'auto_select': false,
      'selected_files': files.map((file) => file.number).toList(),
      'title': preview.title,
    });
    final id = data['task_id'];
    if (id is! String && id is! int || '$id'.trim().isEmpty) {
      throw _incompatible;
    }
    return '$id';
  }

  @override
  Future<MagnetRemoteState> status(String taskId) async {
    final data = _data(await _request(
      'GET',
      Uri.https('drive.quark.cn', '/1/clouddrive/task'),
      queryParameters: {..._params, 'task_id': taskId},
      offline: true,
    ));
    if (data['task_id'] != null && '${data['task_id']}' != taskId) {
      throw _incompatible;
    }
    return switch ('${data['status']}') {
      '0' => MagnetRemoteState.queued,
      '1' => MagnetRemoteState.running,
      '2' => MagnetRemoteState.completed,
      '3' => MagnetRemoteState.failed,
      '4' => MagnetRemoteState.cancelled,
      _ => throw _incompatible,
    };
  }

  @override
  Future<bool> saved({
    required String directoryId,
    required String title,
    required List<MagnetFile> files,
  }) async {
    // 只在目标目录和解析清单中声明的子目录内核对文件，避免扫描无关目录。
    if (files.isEmpty || directoryId.isEmpty) return false;
    final missing = files.toList();
    final folders = <String>{
      if (title.isNotEmpty) title,
      for (final file in files)
        ...file.path.split(RegExp(r'[/\\]')).where((part) => part.isNotEmpty),
    };
    final pending = [directoryId];
    final seen = <String>{};
    var budget = 40;
    while (pending.isNotEmpty && budget > 0) {
      final folder = pending.removeLast();
      if (!seen.add(folder)) continue;
      for (var page = 1; budget > 0; page++) {
        budget--;
        final result =
            await listDirectoryPage(directoryId: folder, page: page, size: 100);
        for (final item in result.items) {
          if (item.isDirectory) {
            if (folders.contains(item.name)) pending.add(item.id);
            continue;
          }
          final index = missing.indexWhere((file) =>
              file.name == item.name &&
              (file.size <= 0 || file.size == item.size));
          if (index >= 0) missing.removeAt(index);
          if (missing.isEmpty) return true;
        }
        if (result.items.isEmpty || page * result.size >= result.total) break;
      }
    }
    return false;
  }
}

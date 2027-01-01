import 'package:kanyingyin/modules/cloud/magnet_link.dart';
import 'package:kanyingyin/services/cloud/core/cloud_core.dart';
import 'package:kanyingyin/services/cloud/p115/p115_api.dart';
import 'package:kanyingyin/services/cloud/p115/p115_drive_client.dart';

typedef P115Task = ({MagnetRemoteState state, int? percent, String? fileId});

final class P115Offline {
  P115Offline(this.drive);
  final P115DriveClient drive;

  Future<int> quota() async {
    final result = await drive.session.request('offline/get_quota_info');
    final remaining = int.tryParse('${p115Map(result['data'])['surplus']}');
    if (remaining == null || remaining < 0) throw p115Invalid;
    return remaining;
  }

  Future<String> submit(MagnetLink link, String directoryId) async {
    final result = await drive.session.request('offline/add_task_urls', form: {
      'urls': link.url,
      'wp_path_id': p115Id(directoryId),
    });
    final rows = result['data'];
    if (rows is! List || rows.length != 1) throw p115Invalid;
    final task = p115Map(rows.single);
    // 外层成功不代表单条链接已受理。
    try {
      P115Error.check(task);
    } on P115Error catch (error) {
      if (error.type == CloudDriveErrorType.incompatible &&
          (task['state'] == false || task['state'] == 0)) {
        throw const CloudDriveException(CloudDriveErrorType.taskFailed);
      }
      rethrow;
    }
    final hash = p115Text(task['info_hash']).toLowerCase();
    if (!RegExp(r'^[0-9a-f]{40}$').hasMatch(hash)) throw p115Invalid;
    final echoed = task['url'];
    if (echoed is String &&
        echoed.isNotEmpty &&
        MagnetLink.tryParse(echoed)?.hash != link.hash) {
      throw p115Invalid;
    }
    return hash;
  }

  Future<P115Task> status(String taskId, String directoryId) async {
    for (var page = 1;; page++) {
      final result = await drive.session
          .request('offline/get_task_list', query: {'page': '$page'});
      final data = p115Map(result['data']);
      final pages = int.tryParse('${data['page_count']}');
      final rows = data['tasks'];
      if (pages == null ||
          pages < 0 ||
          rows is! List ||
          '${data['page']}' != '$page') {
        throw p115Invalid;
      }
      for (final raw in rows) {
        final item = p115Map(raw);
        if ('${item['info_hash']}'.toLowerCase() != taskId.toLowerCase() ||
            '${item['wp_path_id']}' != directoryId) {
          continue;
        }
        final state = switch ('${item['status']}') {
          '-1' => MagnetRemoteState.failed,
          '0' => MagnetRemoteState.queued,
          '1' => MagnetRemoteState.running,
          '2' => MagnetRemoteState.completed,
          _ => throw p115Invalid,
        };
        final progress = double.tryParse('${item['percentDone']}');
        final file = '${item['file_id']}';
        return (
          state: state,
          percent: state == MagnetRemoteState.completed
              ? 100
              : progress != null && progress.isFinite
                  ? progress.clamp(0, 100).floor()
                  : null,
          fileId: RegExp(r'^[1-9]\d*$').hasMatch(file) ? file : null,
        );
      }
      if (page >= pages || rows.isEmpty) break;
    }
    throw const CloudDriveException(CloudDriveErrorType.notFound,
        message: '尚未在 115 找到目标目录对应的云下载任务');
  }

  Future<bool> saved(CloudRemoteRef directory, String? fileId) async {
    if (fileId == null || fileId == directory.id) return false;
    // 整包没有预览清单。只认任务返回的文件 ID，并验证目标目录下确有内容。
    final entries = await drive.listDirectory(directory);
    final entry = entries.where((e) => e.id == fileId).firstOrNull;
    if (entry == null) return false;
    if (!entry.isDirectory) return entry.size > 0;
    final info = await drive.details(fileId);
    return '${info['file_category']}' == '0' &&
        (int.tryParse('${info['count']}') ?? 0) > 0 &&
        (int.tryParse('${info['size_byte']}') ?? 0) > 0;
  }

  Future<void> close() => drive.close();
}

import 'package:kanyingyin/modules/cloud/cloud_file_entry.dart';
import 'package:kanyingyin/modules/cloud/cloud_source.dart';
import 'package:kanyingyin/services/cloud/core/cloud_core.dart';
import 'package:kanyingyin/services/cloud/p115/p115_api.dart';

final class P115DriveClient implements CloudDriveClient {
  P115DriveClient(this.session);

  final P115Session session;

  @override
  Future<void> authenticate(
      CloudSource source, CloudCredential credential) async {
    if (source.id != session.sourceId || source.type != CloudSourceType.p115) {
      throw p115Login;
    }
    await session.authenticate(credential);
  }

  @override
  Future<List<CloudFileEntry>> listDirectory(CloudRemoteRef directory) async {
    final cid = directory.id == '/' ? '0' : p115Id(directory.id);
    final path = CloudSourcePathScope.normalizePath(directory.path);
    final result = <CloudFileEntry>[];
    final seen = <String>{};
    var offset = 0;
    const limit = 1000;
    while (true) {
      final page = await session.request('ufile/files', query: {
        'cid': cid,
        'offset': '$offset',
        'limit': '$limit',
        'show_dir': '1',
        'cur': '1',
        'stdir': '1',
        'o': 'file_name',
        'asc': '1',
      });
      final rows = page['data'];
      final total = int.tryParse('${page['count']}');
      if (rows is! List ||
          total == null ||
          total < 0 ||
          page['cid'] != null && p115Id(page['cid']) != cid ||
          page['offset'] != null && '${page['offset']}' != '$offset' ||
          rows.isEmpty && offset < total) {
        throw p115Invalid;
      }
      for (final raw in rows) {
        final row = p115Map(raw);
        final id = p115Id(row['fid']);
        if (!seen.add(id) ||
            id == cid ||
            row['pid'] != null && p115Id(row['pid']) != cid) {
          // 分页期间列表变化或返回了父目录，不能把不完整结果当作新索引。
          throw p115Invalid;
        }
        final isDirectory = _folder(row['fc']);
        if (row['aid'] != null && '${row['aid']}' != '1' ||
            !isDirectory && row['fta'] != null && '${row['fta']}' != '1') {
          continue;
        }
        final name = _name(row['fn']);
        result.add(CloudFileEntry(
          id: id,
          name: name,
          remotePath: path == '/' ? '/$name' : '$path/$name',
          size: int.tryParse('${row['fs']}') ?? 0,
          modifiedAt: _date(row['upt'] ?? row['uet']),
          isDirectory: isDirectory,
        ));
      }
      offset += rows.length;
      if (offset >= total) return result;
    }
  }

  static bool _folder(Object? value) => switch ('$value') {
        '0' => true,
        '1' => false,
        _ => throw p115Invalid,
      };

  static String _name(Object? value) {
    final name = p115Text(value);
    if (name == '.' || name == '..' || name.contains(RegExp(r'[/\\\x00]'))) {
      throw p115Invalid;
    }
    return name;
  }

  static DateTime? _date(Object? value) {
    final seconds = int.tryParse('$value');
    if (seconds == null) return DateTime.tryParse('$value')?.toUtc();
    if (seconds <= 0 || seconds > 8640000000000) return null;
    return DateTime.fromMillisecondsSinceEpoch(seconds * 1000, isUtc: true);
  }

  Future<P115Map> details(String id) async {
    final response = await session
        .request('folder/get_info', query: {'file_id': p115Id(id)});
    final data = p115Map(response['data']);
    if (p115Id(data['file_id']) != id) throw p115Invalid;
    return data;
  }

  @override
  Future<CloudFileEntry> getFile(CloudRemoteRef file) async {
    final data = await details(file.id);
    return CloudFileEntry(
      id: file.id,
      name: _name(data['file_name']),
      remotePath: file.path,
      size: int.tryParse('${data['size_byte']}') ?? 0,
      modifiedAt: _date(data['utime']),
      isDirectory: _folder(data['file_category']),
    );
  }

  static bool trustedDownload(Uri uri) =>
      uri.scheme == 'https' &&
      uri.port == 443 &&
      uri.userInfo.isEmpty &&
      !uri.hasFragment &&
      const ['115.com', '115cdn.com', 'anxia.com']
          .any((domain) => uri.host == domain || uri.host.endsWith('.$domain'));

  @override
  Future<CloudPlaybackResource> resolvePlayback(CloudRemoteRef file) async {
    final data = await details(file.id);
    if (_folder(data['file_category'])) throw p115Invalid;
    final code = p115Text(data['pick_code']);
    final result =
        await session.request('ufile/downurl', form: {'pick_code': code});
    final download = p115Map(p115Map(result['data'])[file.id]);
    if (download['pick_code'] != null && download['pick_code'] != code) {
      throw p115Invalid;
    }
    var uri = Uri.tryParse(p115Text(p115Map(download['url'])['url']));
    if (uri != null && uri.scheme == 'http' && uri.port == 80) {
      uri = uri.replace(scheme: 'https', port: 443);
    }
    if (uri == null || !trustedDownload(uri)) throw p115Invalid;
    return CloudPlaybackResource(
      uri: uri,
      headers: const {'User-Agent': P115Api.userAgent},
      networkRoute: PlaybackNetworkRoute.direct,
      transport: CloudPlaybackTransport.rangeRelay,
    );
  }

  @override
  Future<void> close() async => session.close();
}

import 'dart:io';

import 'package:kanyingyin/modules/local/media_location.dart';
import 'package:kanyingyin/services/local_media_entry_provider.dart';
import 'package:path/path.dart' as p;

class FileSystemMediaEntryProvider implements LocalMediaEntryProvider {
  const FileSystemMediaEntryProvider();

  @override
  bool supports(MediaLocation location) => location.isFile;

  @override
  Future<bool> canAccess(MediaLocation location) async {
    if (!supports(location)) return false;
    return Directory(location.value).exists();
  }

  @override
  Future<List<LocalMediaEntry>> listChildren(
    MediaLocation directory, {
    bool Function()? isCancelled,
  }) =>
      streamChildren(directory, isCancelled: isCancelled).toList();

  Stream<LocalMediaEntry> streamChildren(
    MediaLocation directory, {
    bool Function()? isCancelled,
  }) async* {
    if (!supports(directory)) {
      throw const FileSystemException('不支持该媒体位置');
    }
    await for (final entity in Directory(directory.value).list(
      followLinks: false,
    )) {
      if (isCancelled?.call() == true) break;
      if (entity is Link) continue;
      final stat = await entity.stat();
      yield LocalMediaEntry(
        location: MediaLocation.file(entity.path),
        name: p.basename(entity.path),
        isDirectory: entity is Directory,
        size: entity is File ? stat.size : 0,
        modified: stat.modified,
      );
    }
  }
}

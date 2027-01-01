import 'package:kanyingyin/modules/cloud/magnet_link.dart';
import 'package:kanyingyin/services/local_subtitle_matcher.dart';
import 'package:kanyingyin/services/local_video_file_types.dart';

export 'package:kanyingyin/modules/cloud/magnet_link.dart';

final class MagnetFile {
  const MagnetFile({
    required this.number,
    required this.name,
    required this.size,
    this.path = '',
  });

  final int number;
  final String name;
  final int size;
  final String path;
  bool get isVideo => LocalVideoFileTypes.isVideoPath(name);
  bool get isMedia =>
      isVideo || LocalSubtitleMatcher.isSupportedSubtitlePath(name);

  Map<String, Object> toJson() => {
        'number': number,
        'name': name,
        'size': size,
        'path': path,
      };

  factory MagnetFile.fromJson(Map<Object?, Object?> map) => MagnetFile(
        number: map['number'] as int,
        name: map['name'] as String,
        size: map['size'] as int,
        path: map['path'] as String? ?? '',
      );
}

final class MagnetPreview {
  const MagnetPreview({
    required this.link,
    required this.token,
    required this.title,
    required this.files,
  });

  final MagnetLink link;
  final String token;
  final String title;
  final List<MagnetFile> files;

  List<MagnetFile> selected(Set<int> numbers) {
    final result = files
        .where((file) => file.isMedia && numbers.contains(file.number))
        .toList();
    if (numbers.isEmpty || result.length != numbers.length) {
      throw const FormatException('请选择有效的视频或字幕');
    }
    return result..sort((a, b) => a.number.compareTo(b.number));
  }

  @override
  String toString() => 'MagnetPreview(<redacted>)';
}

abstract interface class QuarkMagnetApi {
  Future<MagnetPreview> preview(MagnetLink link, {bool Function()? cancelled});

  Future<String> submit({
    required MagnetPreview preview,
    required Set<int> numbers,
    required String directoryId,
  });

  Future<MagnetRemoteState> status(String taskId);

  Future<bool> saved({
    required String directoryId,
    required String title,
    required List<MagnetFile> files,
  });

  Future<void> close();
}

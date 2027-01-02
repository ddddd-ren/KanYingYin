import 'package:kanyingyin/modules/media/media_name_analysis.dart';
import 'package:kanyingyin/services/media_directory_analyzer.dart';
import 'package:kanyingyin/services/media_name_analyzer.dart';
import 'package:path/path.dart' as p;

/// 只向上查一层。原盘可沿已知结构回到作品目录，不能越过来源根目录。
final class SubtitleSearchScope {
  SubtitleSearchScope(
    String videoDirectory, {
    required p.Context paths,
    required bool Function(String) allows,
    bool allowRoot = true,
  }) {
    var current = paths.normalize(videoDirectory);
    if (!allows(current)) return;
    directories.add(current);
    String name() => paths.basename(current).toLowerCase();
    bool ascend() {
      final parent = paths.dirname(current);
      if (parent == current ||
          !allowRoot && paths.equals(parent, paths.rootPrefix(parent)) ||
          !allows(parent)) {
        return false;
      }
      directories.add(current = parent);
      return true;
    }

    if (name() == 'stream' &&
        paths.basename(paths.dirname(current)).toLowerCase() == 'bdmv') {
      isDisc = true;
      if (!ascend()) return;
    }
    if (name() != 'bdmv') {
      ascend();
      return;
    }
    isDisc = true;
    if (!ascend()) return;
    if (_discFolder.hasMatch(name()) && !ascend()) return;
    if (!MediaDirectoryAnalyzer.isGenericDirectory(name())) {
      _workDirectory = paths.basename(current);
    }
  }

  final directories = <String>[];
  bool isDisc = false;
  String? _workDirectory;

  static final _discFolder = RegExp(
    r'^(?:(?:uhd[ ._-]*)?(?:bd|disc|disk|cd)[ ._-]*\d{1,2}|蓝光原盘|原盘)$',
  );
  static final _languageSuffix = RegExp(
    r'(?:[\s._\-\[【(]+(?:ch[st]|chi|zho?|zh[-_ ]?(?:hans|hant|cn|tw|hk)|'
    r'sc|tc|gb|big5|eng?|ja|jpn|ko|kor|forced|default|sdh|'
    r'[简繁体中英日国粤双语字文幕特效]+)[\]】)]*)+$',
    caseSensitive: false,
  );
  static final _separators = RegExp(r'[\s._\-–—]+');
  static String nameKey(String base) =>
      base.trim().toLowerCase().replaceAll(_separators, ' ');

  static String subtitleKey(String base) =>
      nameKey(base.replaceFirst(_languageSuffix, ''));

  final _workKeys = <String, Set<String>>{};

  Set<String> workKeys(String fileName) {
    final name = isDisc ? _workDirectory : fileName;
    if (name == null) return const {};
    return _workKeys.putIfAbsent(name, () {
      final parsed =
          const MediaNameAnalyzer().analyze(name, isDirectory: isDisc);
      // 不把剧集名缩减成剧名，避免把同一份字幕关联到整季。
      if (!isDisc &&
          (parsed.role != MediaNodeRole.work ||
              parsed.episodeNumber != null ||
              parsed.seasonNumber != null ||
              parsed.contentHint != MediaContentHint.movie &&
                  parsed.contentHint != MediaContentHint.unknown)) {
        return const {};
      }
      return {
        if (isDisc) nameKey(name),
        for (final title in parsed.titleCandidates) ...[
          nameKey(title),
          if (parsed.year != null) nameKey('$title ${parsed.year}'),
        ],
      };
    });
  }

  static bool isSubtitleFolder(String name) => const {
        'subs',
        'sub',
        'subtitle',
        'subtitles',
        '字幕',
        '字幕文件',
        '外挂字幕',
        '中文字幕',
        '字幕组',
        '外挂',
        'ass',
        'srt',
        'sup',
      }.contains(name.trim().toLowerCase());
}

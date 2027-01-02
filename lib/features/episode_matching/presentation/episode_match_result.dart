import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:kanyingyin/features/episode_matching/application/manual_episode_match_controller.dart';
import 'package:kanyingyin/features/episode_matching/domain/manual_episode_match.dart';
import 'package:kanyingyin/services/tmdb/tmdb_error.dart';

/// 保存后仅保留本次涉及的文件。撤销由仓储核对保存后的快照，避免覆盖后续编辑。
void showEpisodeMatchResult(
  BuildContext context,
  ManualEpisodeMatchController controller, {
  required Future<void> Function()? undoAutomatic,
  String? warning,
}) {
  final assignments = controller.assignments;
  final automatic = controller.automaticIds;
  final messenger = ScaffoldMessenger.of(context);
  if (automatic.isEmpty || undoAutomatic == null) {
    messenger.showSnackBar(SnackBar(content: Text(warning ?? '剧集匹配已保存')));
    return;
  }
  final title = controller.metadata.title;
  final names = {
    for (final item in controller.items) item.resourceId: item.originalName
  };
  final mapped = assignments
      .where((a) => a.mode == ManualEpisodeAssignmentMode.mapped)
      .toList();
  final unique = mapped.map((a) => (a.seasonNumber, a.episodeNumber)).toSet();
  final manual = mapped
      .where((a) => !automatic.contains(a.resourceId))
      .map((a) => (a.seasonNumber, a.episodeNumber))
      .toSet();
  final count = unique.length - manual.length;
  final description = '自动关联另外 $count 集，共 ${unique.length} 集'
      '${mapped.length == unique.length ? '' : '（${mapped.length} 个视频）'}。';
  var busy = false;
  Future<void> undo() async {
    if (busy) return;
    busy = true;
    messenger.hideCurrentSnackBar();
    String message;
    try {
      await undoAutomatic();
      message = '已撤销自动匹配，保留本次人工确认的结果';
    } on Object catch (error) {
      message = tmdbErrorMessage(error, fallback: '无法撤销，请刷新后核对匹配结果');
    }
    if (messenger.mounted) {
      messenger.showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> review() async {
    if (!context.mounted || busy) return;
    final shouldUndo = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('《$title》匹配结果'),
        content: SizedBox(
          width: 560,
          child: ListView.builder(
            shrinkWrap: true,
            itemCount: mapped.length,
            itemBuilder: (_, index) {
              final a = mapped[index];
              final mode = automatic.contains(a.resourceId) ? '自动匹配' : '人工确认';
              return ListTile(
                title: Text(names[a.resourceId] ?? '视频文件'),
                subtitle:
                    Text('第 ${a.seasonNumber} 季第 ${a.episodeNumber} 集 · $mode'),
              );
            },
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('撤销自动匹配')),
          FilledButton(
              onPressed: () => Navigator.pop(context), child: const Text('关闭')),
        ],
      ),
    );
    if (shouldUndo == true) await undo();
  }

  messenger.showSnackBar(SnackBar(
    duration: const Duration(seconds: 15),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('已匹配《$title》\n$description${warning == null ? '' : '\n$warning'}'),
        TextButtonTheme(
          data: TextButtonThemeData(
              style: TextButton.styleFrom(
                  foregroundColor:
                      Theme.of(context).colorScheme.inversePrimary)),
          child: Wrap(children: [
            TextButton(onPressed: review, child: const Text('查看匹配结果')),
            TextButton(onPressed: undo, child: const Text('撤销自动匹配')),
          ]),
        ),
      ],
    ),
  ));
}

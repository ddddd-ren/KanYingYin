import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:kanyingyin/modules/cloud/cloud_media_index_item.dart';
import 'package:kanyingyin/services/cloud/cloud_matching_review.dart';
import 'package:kanyingyin/services/cloud/cloud_work_selection.dart';

/// 以原始文件名核对范围，避免被已经错配的虚拟集名误导。
Future<CloudWorkSelection?> showCloudScrapeScope(
  BuildContext context, {
  required List<CloudMediaIndexItem> season,
  required List<CloudMediaIndexItem> work,
  required int? seasonNumber,
}) {
  final selected = <CloudMediaIndexItem>{};
  if (season.length == 1) selected.add(season.single);
  return showDialog<CloudWorkSelection>(
    context: context,
    builder: (context) => StatefulBuilder(builder: (context, setState) {
      void choose(Iterable<CloudMediaIndexItem> files) {
        setState(() {
          selected
            ..clear()
            ..addAll(files);
        });
      }

      return AlertDialog(
        title: const Text('选择刮削范围'),
        content: SizedBox(
          width: 580,
          height: 440,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('勾选原始文件可拆分为独立作品。仅更新选中视频的资料，不移动网盘文件。'),
              const SizedBox(height: 8),
              Wrap(spacing: 8, children: [
                if (seasonNumber != null)
                  ActionChip(
                    label: Text('当前季度 · ${season.length} 个文件'),
                    onPressed: () => choose(season),
                  ),
                if (work.isNotEmpty)
                  ActionChip(
                    label: Text('当前作品 · ${work.length} 个文件'),
                    onPressed: () => choose(work),
                  ),
                TextButton(
                    onPressed: () => choose(const []), child: const Text('清空')),
              ]),
              const Divider(),
              Expanded(
                child: ListView.builder(
                  itemCount: work.length,
                  itemBuilder: (context, index) {
                    final file = work[index];
                    return CheckboxListTile(
                      value: selected.contains(file),
                      title: Text(file.remoteName,
                          maxLines: 2, overflow: TextOverflow.ellipsis),
                      subtitle: Text(
                          [
                            if (file.manualEpisodeOverride) '人工匹配',
                            if (file.seasonNumber != null)
                              '第 ${file.seasonNumber} 季',
                            file.remotePath,
                          ].join(' · '),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis),
                      controlAffinity: ListTileControlAffinity.leading,
                      onChanged: (checked) => setState(() {
                        if (checked == true) {
                          selected.add(file);
                        } else {
                          selected.remove(file);
                        }
                      }),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context), child: const Text('取消')),
          FilledButton(
            onPressed: selected.isEmpty
                ? null
                : () => Navigator.pop(context, CloudWorkSelection(selected)),
            child: Text(selected.length == 1
                ? '只刮削当前文件 · 1 个'
                : '刮削所选 · ${selected.length} 个文件'),
          ),
        ],
      );
    }),
  );
}

enum CloudRepairAction { rematch, episodes }

Future<({CloudMatchingIssue issue, CloudRepairAction action})?>
    showCloudMatchingReview(
        BuildContext context, List<CloudMatchingIssue> issues) {
  return showDialog<({CloudMatchingIssue issue, CloudRepairAction action})>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text('检查匹配异常 · ${issues.length} 个文件'),
      content: SizedBox(
        width: 630,
        height: 465,
        child: issues.isEmpty
            ? const Center(child: Text('当前网盘没有发现需要核对的匹配异常'))
            : ListView.separated(
                itemCount: issues.length,
                separatorBuilder: (_, __) => const Divider(),
                itemBuilder: (context, index) {
                  final issue = issues[index];
                  final file = issue.file;
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(file.remoteName,
                          style: Theme.of(context).textTheme.titleSmall),
                      SelectableText(file.remotePath,
                          style: Theme.of(context).textTheme.bodySmall),
                      const SizedBox(height: 5),
                      Text([
                        if (file.tmdbTitle != null) file.tmdbTitle!,
                        if (file.tmdbId != null) 'TMDB ${file.tmdbId}',
                        if (file.manualEpisodeOverride) '已人工匹配',
                      ].join(' · ')),
                      Text(issue.reason,
                          style: TextStyle(
                              color: Theme.of(context).colorScheme.error)),
                      Text(issue.suggestion),
                      Wrap(children: [
                        for (final action in CloudRepairAction.values)
                          TextButton(
                            onPressed: () => Navigator.pop(
                                context, (issue: issue, action: action)),
                            child: Text(action == CloudRepairAction.rematch
                                ? '单独匹配作品'
                                : '核对季集'),
                          ),
                      ]),
                    ],
                  );
                },
              ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context), child: const Text('关闭')),
      ],
    ),
  );
}

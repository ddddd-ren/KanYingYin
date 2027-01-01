import 'package:kanyingyin/services/cloud/cloud_media_indexer.dart';

/// 只汇总本次已完成的扫描，目录错误由对应来源保留重试入口。
String? cloudRefreshSummary(
  String label,
  List<CloudMediaScanResult?> results,
) {
  var added = 0;
  var updated = 0;
  var removed = 0;
  var completed = 0;
  var failures = 0;
  for (final result in results) {
    if (result == null || result.cancelled) continue;
    failures += result.failures;
    if (result.scanned == 0 && result.failures > 0) continue;
    completed++;
    for (final change in result.changes) {
      switch (change.kind) {
        case CloudMediaIndexChangeKind.added:
          added++;
        case CloudMediaIndexChangeKind.updated:
        case CloudMediaIndexChangeKind.rematched:
          updated++;
        case CloudMediaIndexChangeKind.removed:
          removed++;
        case CloudMediaIndexChangeKind.failed:
          break;
      }
    }
  }
  if (completed == 0) return null;
  final status = results.length == 1 ? label : '已刷新 $completed 个网盘';
  return [
    status,
    if (added + updated + removed == 0)
      '视频无变化'
    else
      '新增 $added 个，更新 $updated 个，移出媒体库 $removed 个',
    if (failures > 0) '$failures 个目录读取失败，已保留原有资料',
    if (completed < results.length) '${results.length - completed} 个网盘未完成刷新',
  ].join(' · ');
}

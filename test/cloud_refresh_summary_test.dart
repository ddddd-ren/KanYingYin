import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/features/cloud/application/cloud_refresh_summary.dart';
import 'package:kanyingyin/services/cloud/cloud_media_indexer.dart';

void main() {
  CloudMediaScanResult scan({
    int scanned = 1,
    int failures = 0,
    bool cancelled = false,
    List<CloudMediaIndexChangeKind> changes = const [],
  }) =>
      CloudMediaScanResult(
        scanned: scanned,
        skipped: 0,
        failures: failures,
        failedPaths: const [],
        cancelled: cancelled,
        changes: [
          for (final kind in changes)
            CloudMediaIndexChange(kind: kind, path: '/电影'),
        ],
      );

  test('单盘统计本轮文件变化，重新匹配计入更新，目录失败单列', () {
    final result = scan(failures: 1, changes: CloudMediaIndexChangeKind.values);
    expect(cloudRefreshSummary('家庭账号', [result]),
        '家庭账号 · 新增 1 个，更新 2 个，移出媒体库 1 个 · 1 个目录读取失败，已保留原有资料');
    expect(cloudRefreshSummary('家庭账号', [scan()]), '家庭账号 · 视频无变化');
  });

  test('全盘汇总区分成功、停止和未能读取的来源', () {
    final added = scan(changes: [CloudMediaIndexChangeKind.added]);
    final failed = scan(scanned: 0, failures: 1);
    final stopped = scan(cancelled: true);
    expect(cloudRefreshSummary('', [added, added, failed, stopped, null]),
        '已刷新 2 个网盘 · 新增 2 个，更新 0 个，移出媒体库 0 个 · 1 个目录读取失败，已保留原有资料 · 3 个网盘未完成刷新');
    expect(cloudRefreshSummary('', [failed, stopped, null]), isNull);
  });
}

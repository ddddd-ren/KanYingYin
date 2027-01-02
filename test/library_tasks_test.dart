import 'dart:async';

import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/features/library/presentation/library_toolbar.dart';
import 'package:kanyingyin/features/library_tasks/library_task_center.dart';
import 'package:kanyingyin/features/library_tasks/library_tasks_page.dart';

void main() {
  test('暂停阻止下一步，继续恢复，取消可唤醒暂停中的工作', () async {
    final center = LibraryTaskCenter();
    var cancelled = 0;
    final task = center.start(LibraryTaskKind.localScan, '本地',
        onCancel: () => cancelled++);
    task.pause();
    var progressed = false;
    final work = task.checkpoint().then((allowed) => progressed = allowed);
    await Future<void>.delayed(Duration.zero);
    expect(progressed, isFalse);
    task.resume();
    await work;
    expect(progressed, isTrue);
    task.pause();
    final waiting = task.checkpoint();
    task.cancel();
    task.cancel();
    expect(await waiting, isFalse);
    task.finish();
    expect(cancelled, 1);
    expect(task.status, LibraryTaskStatus.cancelled);
    expect(center.active, isEmpty);
  });

  test('批量重试只含失败目标，屏蔽并发点击及被更新任务取代的旧目标', () async {
    final center = LibraryTaskCenter();
    final calls = <Set<String>>[];
    final gate = Completer<void>();
    final task = center.start(LibraryTaskKind.cloudTmdb, '网盘', scope: '源一',
        retry: (keys) async {
      calls.add(keys);
      await gate.future;
    });
    task.success('成功');
    task.pending('候选', '需要选择');
    task.failure('失败', '网络超时', key: 'a');
    task.failure('失败的另一个文件', '网络超时', key: 'a');
    task.failure('失败二', '网络超时', key: 'b');
    task.finish();
    final first = center.retryAll();
    await center.retryAll();
    await center.retry(task);
    expect(calls, [
      {'a', 'b'}
    ]);
    gate.complete();
    await first;
    center.start(LibraryTaskKind.cloudTmdb, '网盘', scope: '源一').finish();
    expect(task.canRetry, isFalse);
  });

  test('序列化保存只保留有限历史及脱敏摘要，重新启动后标出中断的任务', () async {
    Object? saved;
    final center = LibraryTaskCenter(
        historyLimit: 2, detailLimit: 2, write: (value) async => saved = value);
    center.start(LibraryTaskKind.localScan, '旧任务').finish();
    final task = center.start(LibraryTaskKind.localTmdb, '新任务');
    task.change(LibraryChangeKind.rematched, '片名',
        before: '原片名 #1', after: '新片名 #2');
    task.failure(r'D:\私密目录\视频.mkv', '请求失败', key: '不应落盘的内部标识');
    task.pending('视频二', '需要确认');
    task.pending('视频三', '需要确认');
    task.finish();
    center.start(LibraryTaskKind.ai, '正在执行');
    await center.flush();
    expect(saved.toString(), isNot(contains('私密目录')));
    expect(saved.toString(), isNot(contains('不应落盘的内部标识')));
    final restored = LibraryTaskCenter(read: () => saved, historyLimit: 2);
    expect(restored.tasks.length, 2);
    expect(restored.tasks.first.status, LibraryTaskStatus.interrupted);
    expect(restored.tasks.last.changes.single.before, '原片名 #1');
    expect(restored.tasks.last.changes.single.after, '新片名 #2');
    expect(restored.tasks.last.pendingCount, 2);
    expect(restored.tasks.last.issues.length, 2);
    expect(restored.tasks.last.canRetry, isFalse);
  });

  test('历史损坏或保存失败不会中断业务和后续保存', () async {
    var writes = 0;
    final center = LibraryTaskCenter(
      read: () => [
        null,
        {'kind': 'unknown'}
      ],
      write: (_) async {
        if (++writes == 1) throw StateError('写入失败');
      },
    );
    expect(center.tasks, isEmpty);
    final task = center.start(LibraryTaskKind.cloudScan, '网盘');
    await center.flush();
    expect(center.storageError, isTrue);
    task.finish();
    await center.flush();
    expect(center.storageError, isFalse);
  });

  testWidgets('工具栏能进入任务中心', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: LibraryToolbar(title: '我的片库', icon: Icons.movie),
      ),
    ));
    await tester.tap(find.byTooltip('识别任务与变动记录'));
    await tester.pumpAndSettle();
    expect(find.byType(LibraryTasksPage), findsOneWidget);
    expect(find.text('变动记录'), findsOneWidget);
  });

  testWidgets('执行中的任务可操作，记录页显示变动前后', (tester) async {
    final center = LibraryTaskCenter();
    final task = center.start(LibraryTaskKind.localScan, '本地视频');
    await tester
        .pumpWidget(MaterialApp(home: LibraryTasksPage(center: center)));
    await tester.tap(find.text('暂停'));
    await tester.pump();
    expect(task.status, LibraryTaskStatus.paused);
    await tester.tap(find.text('继续'));
    await tester.pump();
    expect(task.status, LibraryTaskStatus.running);
    task.change(LibraryChangeKind.updated, '片名',
        before: '第 1 集', after: '第 2 集');
    task.finish();
    await tester.pump();
    await tester.tap(find.text('变动记录'));
    await tester.pumpAndSettle();
    expect(find.textContaining('第 1 集'), findsOneWidget);
    expect(find.textContaining('第 2 集'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

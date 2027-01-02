import 'package:flutter/material.dart'; // ignore: deprecated_member_use

import 'library_task_center.dart';

class LibraryTasksPage extends StatelessWidget {
  const LibraryTasksPage({super.key, this.center});

  final LibraryTaskCenter? center;

  @override
  Widget build(BuildContext context) {
    final taskCenter = center ?? LibraryTaskCenter.instance;
    return AnimatedBuilder(
      animation: taskCenter,
      builder: (context, _) => DefaultTabController(
        length: 2,
        child: Scaffold(
          appBar: AppBar(
            title: const Text('识别任务与变动记录'),
            bottom: const TabBar(
              tabs: [
                Tab(text: '任务'),
                Tab(text: '变动记录'),
              ],
            ),
            actions: [
              IconButton(
                tooltip: '重试全部失败',
                icon: const Icon(Icons.refresh),
                onPressed: taskCenter.tasks.any((task) => task.canRetry)
                    ? taskCenter.retryAll
                    : null,
              ),
            ],
          ),
          body: TabBarView(
            children: [
              _TaskList(center: taskCenter),
              _ChangeList(center: taskCenter),
            ],
          ),
        ),
      ),
    );
  }
}

class _TaskList extends StatelessWidget {
  const _TaskList({required this.center});

  final LibraryTaskCenter center;

  @override
  Widget build(BuildContext context) {
    if (center.tasks.isEmpty) {
      return const Center(child: Text('还没有扫描或识别任务'));
    }
    return ListView.builder(
      padding: const EdgeInsets.all(12),
      itemCount: center.tasks.length,
      itemBuilder: (context, index) {
        final task = center.tasks[index];
        return Card(
          child: ListTile(
            title: Text(task.label),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text([
                  task.kind.label,
                  if (task.scope case final scope? when scope.isNotEmpty) scope,
                  task.status.label,
                ].join(' · ')),
                if (task.totalCount > 0)
                  LinearProgressIndicator(value: task.progress),
                if (task.current.isNotEmpty)
                  Text(
                    task.current,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                if (task.failureCount > 0 || task.pendingCount > 0)
                  Text(
                    '失败 ${task.failureCount} · 待确认 ${task.pendingCount}',
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
              ],
            ),
            isThreeLine: true,
            trailing: Wrap(
              spacing: 2,
              children: [
                if (task.status == LibraryTaskStatus.running)
                  TextButton(
                    onPressed: task.pause,
                    child: const Text('暂停'),
                  ),
                if (task.status == LibraryTaskStatus.paused)
                  TextButton(
                    onPressed: task.resume,
                    child: const Text('继续'),
                  ),
                if (task.isActive)
                  IconButton(
                    tooltip: '取消',
                    onPressed: task.cancel,
                    icon: const Icon(Icons.close),
                  ),
                if (task.canRetry)
                  TextButton(
                    onPressed: () => center.retry(task),
                    child: const Text('重试失败'),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _ChangeList extends StatelessWidget {
  const _ChangeList({required this.center});

  final LibraryTaskCenter center;

  @override
  Widget build(BuildContext context) {
    final changes = [
      for (final task in center.tasks)
        for (final change in task.changes) (task: task, change: change),
    ];
    if (changes.isEmpty) {
      return const Center(child: Text('还没有媒体库变动记录'));
    }
    return ListView.builder(
      padding: const EdgeInsets.all(12),
      itemCount: changes.length,
      itemBuilder: (context, index) {
        final item = changes[index];
        final change = item.change;
        return ListTile(
          leading: Icon(_iconFor(change.kind)),
          title: Text(change.label),
          subtitle: Text([
            item.task.label,
            if (change.before case final before? when before.isNotEmpty)
              '之前：$before',
            if (change.after case final after? when after.isNotEmpty)
              '之后：$after',
          ].join('\n')),
          isThreeLine: change.before != null || change.after != null,
        );
      },
    );
  }

  IconData _iconFor(LibraryChangeKind kind) => switch (kind) {
        LibraryChangeKind.added => Icons.add_circle_outline,
        LibraryChangeKind.removed => Icons.remove_circle_outline,
        LibraryChangeKind.updated => Icons.edit_outlined,
        LibraryChangeKind.rematched => Icons.auto_fix_high_outlined,
        LibraryChangeKind.failed => Icons.error_outline,
      };
}

import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:kanyingyin/utils/storage.dart';

enum LibraryTaskKind {
  localScan,
  cloudScan,
  localTmdb,
  cloudTmdb,
  ai;

  String get label => switch (this) {
        localScan => '本地扫描',
        cloudScan => '网盘扫描',
        localTmdb => '本地 TMDB 刮削',
        cloudTmdb => '网盘 TMDB 识别',
        ai => 'AI 识别与分类',
      };
}

enum LibraryTaskStatus {
  running,
  paused,
  completed,
  failed,
  cancelled,
  interrupted;

  String get label => switch (this) {
        running => '执行中',
        paused => '已暂停',
        completed => '已完成',
        failed => '失败',
        cancelled => '已取消',
        interrupted => '上次中断',
      };
}

enum LibraryIssueKind { failed, pending }

enum LibraryChangeKind { added, removed, updated, rematched, failed }

class LibraryTaskIssue {
  const LibraryTaskIssue({
    required this.kind,
    required this.label,
    required this.reason,
    this.key,
  });

  final LibraryIssueKind kind;
  final String label;
  final String reason;
  final String? key;

  Map<String, Object?> toJson() => <String, Object?>{
        'kind': kind.name,
        'label': label,
        'reason': reason,
      };

  static LibraryTaskIssue? fromJson(Object? value) {
    if (value is! Map) return null;
    final kindName = value['kind']?.toString();
    final kind = LibraryIssueKind.values.where((item) => item.name == kindName);
    if (kind.isEmpty) return null;
    final label = value['label']?.toString().trim() ?? '';
    final reason = value['reason']?.toString().trim() ?? '';
    if (label.isEmpty) return null;
    return LibraryTaskIssue(
      kind: kind.first,
      label: label,
      reason: reason,
    );
  }
}

class LibraryTaskChange {
  const LibraryTaskChange({
    required this.kind,
    required this.label,
    this.before,
    this.after,
    this.at,
  });

  final LibraryChangeKind kind;
  final String label;
  final String? before;
  final String? after;
  final DateTime? at;

  Map<String, Object?> toJson() => <String, Object?>{
        'kind': kind.name,
        'label': label,
        if (before != null) 'before': before,
        if (after != null) 'after': after,
        if (at != null) 'at': at!.toIso8601String(),
      };

  static LibraryTaskChange? fromJson(Object? value) {
    if (value is! Map) return null;
    final kindName = value['kind']?.toString();
    final kind =
        LibraryChangeKind.values.where((item) => item.name == kindName);
    final label = value['label']?.toString().trim() ?? '';
    if (kind.isEmpty || label.isEmpty) return null;
    return LibraryTaskChange(
      kind: kind.first,
      label: label,
      before: value['before']?.toString(),
      after: value['after']?.toString(),
      at: DateTime.tryParse(value['at']?.toString() ?? ''),
    );
  }
}

typedef LibraryTaskRetry = Future<void> Function(Set<String> keys);

class LibraryTask extends ChangeNotifier {
  LibraryTask({
    required this.id,
    required this.kind,
    required this.label,
    required this.createdAt,
    required VoidCallback onChanged,
    this.scope,
    LibraryTaskRetry? retry,
    VoidCallback? onCancel,
    LibraryTaskStatus status = LibraryTaskStatus.running,
    int completedCount = 0,
    int totalCount = 0,
    double progress = 0,
    String current = '',
    List<LibraryTaskIssue> issues = const [],
    List<LibraryTaskChange> changes = const [],
    bool retryUsed = false,
  })  : _onChanged = onChanged,
        _retry = retry,
        _onCancel = onCancel,
        _status = status,
        _completedCount = completedCount,
        _totalCount = totalCount,
        _progress = progress,
        _current = current,
        _issues = List<LibraryTaskIssue>.from(issues),
        _changes = List<LibraryTaskChange>.from(changes),
        _retryUsed = retryUsed;

  final String id;
  final LibraryTaskKind kind;
  final String label;
  final String? scope;
  final DateTime createdAt;
  final VoidCallback _onChanged;
  final LibraryTaskRetry? _retry;
  final VoidCallback? _onCancel;
  final List<LibraryTaskIssue> _issues;
  final List<LibraryTaskChange> _changes;
  Completer<void>? _resumeSignal;
  LibraryTaskStatus _status;
  int _completedCount;
  int _totalCount;
  double _progress;
  String _current;
  bool _cancelCallbackCalled = false;
  bool _retryUsed;
  bool _retrying = false;

  LibraryTaskStatus get status => _status;
  int get completedCount => _completedCount;
  int get totalCount => _totalCount;
  double get progress => _progress;
  String get current => _current;
  List<LibraryTaskIssue> get issues =>
      UnmodifiableListView<LibraryTaskIssue>(_issues);
  List<LibraryTaskChange> get changes =>
      UnmodifiableListView<LibraryTaskChange>(_changes);
  int get pendingCount =>
      _issues.where((issue) => issue.kind == LibraryIssueKind.pending).length;
  int get failureCount =>
      _issues.where((issue) => issue.kind == LibraryIssueKind.failed).length;
  bool get canRetry =>
      !_retryUsed &&
      !_retrying &&
      _retry != null &&
      failureCount > 0 &&
      _status != LibraryTaskStatus.running &&
      _status != LibraryTaskStatus.paused &&
      _status != LibraryTaskStatus.interrupted;
  bool get isActive =>
      _status == LibraryTaskStatus.running ||
      _status == LibraryTaskStatus.paused;

  void updateProgress({
    double? value,
    int? completed,
    int? total,
    String? current,
  }) {
    _progress = (value ?? _progress).clamp(0, 1).toDouble();
    if (completed != null) _completedCount = completed;
    if (total != null) _totalCount = total;
    if (current != null) _current = current;
    _changed();
  }

  void pause() {
    if (_status != LibraryTaskStatus.running) return;
    _status = LibraryTaskStatus.paused;
    _resumeSignal ??= Completer<void>();
    _changed();
  }

  void resume() {
    if (_status != LibraryTaskStatus.paused) return;
    _status = LibraryTaskStatus.running;
    final signal = _resumeSignal;
    _resumeSignal = null;
    if (signal != null && !signal.isCompleted) signal.complete();
    _changed();
  }

  Future<bool> checkpoint() async {
    while (_status == LibraryTaskStatus.paused) {
      final signal = _resumeSignal ??= Completer<void>();
      await signal.future;
    }
    return _status != LibraryTaskStatus.cancelled &&
        _status != LibraryTaskStatus.interrupted;
  }

  void cancel() {
    if (_status == LibraryTaskStatus.cancelled ||
        _status == LibraryTaskStatus.completed) {
      return;
    }
    _status = LibraryTaskStatus.cancelled;
    if (!_cancelCallbackCalled) {
      _cancelCallbackCalled = true;
      _onCancel?.call();
    }
    final signal = _resumeSignal;
    _resumeSignal = null;
    if (signal != null && !signal.isCompleted) signal.complete();
    _changed();
  }

  void finish() {
    if (_status == LibraryTaskStatus.running ||
        _status == LibraryTaskStatus.paused) {
      _status = LibraryTaskStatus.completed;
      _changed();
    }
  }

  void fail(String reason) {
    _status = LibraryTaskStatus.failed;
    _current = reason;
    _changed();
  }

  void success(String message) {
    _current = message;
    _changed();
  }

  void pending(String value, String reason, {String? key}) {
    _addIssue(LibraryTaskIssue(
      kind: LibraryIssueKind.pending,
      label: value,
      reason: reason,
      key: key,
    ));
  }

  void failure(String value, String reason, {String? key}) {
    _addIssue(LibraryTaskIssue(
      kind: LibraryIssueKind.failed,
      label: value,
      reason: reason,
      key: key,
    ));
  }

  void change(
    LibraryChangeKind kind,
    String label, {
    String? before,
    String? after,
    DateTime? at,
  }) {
    _changes.add(LibraryTaskChange(
      kind: kind,
      label: label,
      before: before,
      after: after,
      at: at ?? DateTime.now(),
    ));
    _changed();
  }

  Future<void> retry() async {
    if (!canRetry) return;
    _retryUsed = true;
    _retrying = true;
    _status = LibraryTaskStatus.running;
    _changed();
    try {
      final keys = _issues
          .where((issue) => issue.kind == LibraryIssueKind.failed)
          .map((issue) => issue.key)
          .whereType<String>()
          .where((key) => key.trim().isNotEmpty)
          .toSet();
      await _retry!(keys);
    } catch (error) {
      fail('重试失败（${error.runtimeType}）');
      rethrow;
    } finally {
      _retrying = false;
      if (_status == LibraryTaskStatus.running) {
        _status = LibraryTaskStatus.completed;
      }
      _changed();
    }
  }

  Map<String, Object?> toJson({int detailLimit = 50}) {
    final safeIssues = _issues
        .skip((_issues.length - detailLimit).clamp(0, _issues.length))
        .map(_issueToJson)
        .toList();
    final safeChanges = _changes
        .skip((_changes.length - detailLimit).clamp(0, _changes.length))
        .map(_changeToJson)
        .toList();
    return <String, Object?>{
      'id': id,
      'kind': kind.name,
      'label': _safeText(label),
      if (scope != null) 'scope': _safeText(scope!),
      'createdAt': createdAt.toIso8601String(),
      'status': _status.name,
      'completedCount': _completedCount,
      'totalCount': _totalCount,
      'progress': _progress,
      'current': _safeText(_current),
      'issues': safeIssues,
      'changes': safeChanges,
      'retryUsed': _retryUsed,
    };
  }

  static Map<String, Object?> _issueToJson(LibraryTaskIssue issue) {
    return <String, Object?>{
      'kind': issue.kind.name,
      'label': _safeText(issue.label),
      'reason': _safeText(issue.reason),
    };
  }

  static Map<String, Object?> _changeToJson(LibraryTaskChange change) {
    final json = change.toJson();
    return <String, Object?>{
      ...json,
      'label': _safeText(change.label),
      if (change.before != null) 'before': _safeText(change.before!),
      if (change.after != null) 'after': _safeText(change.after!),
    };
  }

  void _addIssue(LibraryTaskIssue issue) {
    final index = issue.key == null
        ? -1
        : _issues.indexWhere(
            (old) => old.kind == issue.kind && old.key == issue.key,
          );
    if (index >= 0) {
      _issues[index] = issue;
    } else {
      _issues.add(issue);
    }
    _changed();
  }

  void _changed() {
    notifyListeners();
    _onChanged();
  }

  static LibraryTask? fromJson(
    Object? value, {
    required VoidCallback onChanged,
    LibraryTaskRetry? retry,
    VoidCallback? onCancel,
  }) {
    if (value is! Map) return null;
    final kindName = value['kind']?.toString();
    final kindValues =
        LibraryTaskKind.values.where((item) => item.name == kindName);
    if (kindValues.isEmpty) return null;
    final statusName = value['status']?.toString();
    var status = LibraryTaskStatus.values.firstWhere(
      (item) => item.name == statusName,
      orElse: () => LibraryTaskStatus.completed,
    );
    if (status == LibraryTaskStatus.running ||
        status == LibraryTaskStatus.paused) {
      status = LibraryTaskStatus.interrupted;
    }
    final issues = (value['issues'] is Iterable
            ? (value['issues'] as Iterable)
                .map(LibraryTaskIssue.fromJson)
                .whereType<LibraryTaskIssue>()
            : const <LibraryTaskIssue>[])
        .toList(growable: false);
    final changes = (value['changes'] is Iterable
            ? (value['changes'] as Iterable)
                .map(LibraryTaskChange.fromJson)
                .whereType<LibraryTaskChange>()
            : const <LibraryTaskChange>[])
        .toList(growable: false);
    return LibraryTask(
      id: value['id']?.toString() ?? '',
      kind: kindValues.first,
      label: value['label']?.toString() ?? kindValues.first.label,
      scope: value['scope']?.toString(),
      createdAt: DateTime.tryParse(value['createdAt']?.toString() ?? '') ??
          DateTime.now(),
      status: status,
      completedCount: _intValue(value['completedCount']),
      totalCount: _intValue(value['totalCount']),
      progress: _doubleValue(value['progress']),
      current: value['current']?.toString() ?? '',
      issues: issues,
      changes: changes,
      retryUsed: value['retryUsed'] == true,
      onChanged: onChanged,
      retry: retry,
      onCancel: onCancel,
    );
  }

  static int _intValue(Object? value) => value is num ? value.toInt() : 0;
  static double _doubleValue(Object? value) =>
      value is num && value.isFinite ? value.toDouble() : 0;

  static String _safeText(String value) {
    var normalized = value.replaceAll(RegExp(r'[A-Za-z]:\\[^,\n]*'), '文件');
    normalized =
        normalized.replaceAll(RegExp(r'/(?:[^/\s]+/){2,}[^/\s]*'), '文件');
    return normalized.length > 240 ? normalized.substring(0, 240) : normalized;
  }
}

class LibraryTaskCenter extends ChangeNotifier {
  LibraryTaskCenter({
    FutureOr<Object?> Function()? read,
    FutureOr<void> Function(Object? value)? write,
    this.historyLimit = 40,
    this.detailLimit = 50,
  })  : assert(historyLimit > 0),
        assert(detailLimit > 0),
        _read = read ?? _defaultRead,
        _write = write ?? _defaultWrite {
    _restore();
  }

  static final LibraryTaskCenter instance = LibraryTaskCenter();
  static const String storageKey = 'libraryTaskHistory';

  final FutureOr<Object?> Function() _read;
  final FutureOr<void> Function(Object? value) _write;
  final int historyLimit;
  final int detailLimit;
  final List<LibraryTask> _tasks = <LibraryTask>[];
  Future<void>? _restoreFuture;
  Future<void>? _writeFuture;
  bool _storageError = false;
  int _sequence = 0;

  List<LibraryTask> get tasks => UnmodifiableListView<LibraryTask>(_tasks);
  List<LibraryTask> get active =>
      UnmodifiableListView<LibraryTask>(_tasks.where((task) => task.isActive));
  bool get storageError => _storageError;

  LibraryTask start(
    LibraryTaskKind kind,
    String label, {
    String? scope,
    LibraryTaskRetry? retry,
    VoidCallback? onCancel,
  }) {
    final task = LibraryTask(
      id: '${DateTime.now().microsecondsSinceEpoch}-${_sequence++}',
      kind: kind,
      label: label,
      scope: scope,
      createdAt: DateTime.now(),
      onChanged: _changed,
      retry: retry,
      onCancel: onCancel,
    );
    _tasks.insert(0, task);
    _trim();
    _changed();
    return task;
  }

  Future<void> retryAll() async {
    final pending =
        _tasks.where((task) => task.canRetry).toList(growable: false);
    await Future.wait(pending.map((task) => task.retry()));
  }

  Future<void> retry(LibraryTask task) => task.retry();

  Future<void> flush() async {
    await _restoreFuture;
    await _writeFuture;
  }

  void _restore() {
    try {
      final value = _read();
      if (value is Future) {
        _restoreFuture = Future<Object?>.value(value)
            .then<void>(_restoreTasks)
            .catchError((_) {
          _storageError = true;
        });
      } else {
        _restoreTasks(value);
        _restoreFuture = Future<void>.value();
      }
    } on Object {
      _storageError = true;
      _restoreFuture = Future<void>.value();
    }
  }

  void _restoreTasks(Object? value) {
    if (value is! Iterable) return;
    final restored = <LibraryTask>[];
    for (final raw in value.take(historyLimit)) {
      final task = LibraryTask.fromJson(raw, onChanged: _changed);
      if (task != null) restored.add(task);
    }
    final current = List<LibraryTask>.from(_tasks);
    _tasks
      ..clear()
      ..addAll(current)
      ..addAll(restored);
    _trim();
    notifyListeners();
  }

  void _changed() {
    notifyListeners();
    _scheduleWrite();
  }

  void _scheduleWrite() {
    _writeFuture = (_writeFuture ?? Future<void>.value()).then((_) async {
      await _restoreFuture;
      try {
        await _write(_tasks.take(historyLimit).map((task) {
          return task.toJson(detailLimit: detailLimit);
        }).toList(growable: false));
        _storageError = false;
      } on Object {
        _storageError = true;
      }
    });
  }

  void _trim() {
    if (_tasks.length > historyLimit) {
      _tasks.removeRange(historyLimit, _tasks.length);
    }
  }

  static Object? _defaultRead() {
    try {
      return GStorage.setting.get(storageKey);
    } on Object {
      return null;
    }
  }

  static Future<void> _defaultWrite(Object? value) async {
    try {
      await GStorage.setting.put(storageKey, value);
    } on Object {
      // 设置盒尚未初始化时仅保留内存状态，后续写入会继续尝试。
    }
  }
}

/// 调用方持有对应存储的写锁。嵌套写入按索引、规则、作品的顺序加锁，
/// 由内向外回滚，避免恢复期间覆盖另一个窗口的人工选择。
Future<void> writeCloudMatch<T>({
  required Future<T> Function() read,
  required Future<void> Function(T) write,
  required T original,
  required T updated,
  Future<void> Function()? commit,
}) async {
  if (commit == null) return write(updated);
  try {
    await write(updated);
    await commit();
  } on Object {
    // 某些存储在数据写入后才报告失败，先核实磁盘值再决定是否需要恢复。
    final current = await read();
    if (!sameCloudValue(current, original)) {
      if (!sameCloudValue(current, updated)) {
        throw StateError('网盘匹配记录在保存时已变化，已停止覆盖，请刷新后核对');
      }
      await write(original);
    }
    rethrow;
  }
}

// Hive 读出的嵌套列表和映射不保证与新对象同一实例。
bool sameCloudValue(Object? left, Object? right) {
  if (left == right) return true;
  if (left is List && right is List && left.length == right.length) {
    for (var i = 0; i < left.length; i++) {
      if (!sameCloudValue(left[i], right[i])) return false;
    }
    return true;
  }
  if (left is Map && right is Map && left.length == right.length) {
    return right.keys.every((key) =>
        left.containsKey(key) && sameCloudValue(left[key], right[key]));
  }
  return false;
}

import 'package:kanyingyin/modules/cloud/cloud_source.dart';
import 'package:kanyingyin/services/cloud/cloud_remote_ref.dart';

abstract final class CloudSourcePathScope {
  static String normalizePath(String path) {
    var normalized = path.trim().replaceAll('\\', '/');
    normalized = normalized.replaceAll(RegExp(r'/+'), '/');
    if (normalized.isEmpty) return '/';
    if (!normalized.startsWith('/')) normalized = '/$normalized';
    while (normalized.length > 1 && normalized.endsWith('/')) {
      normalized = normalized.substring(0, normalized.length - 1);
    }
    return normalized;
  }

  static bool containsPath({
    required Iterable<String> roots,
    required String path,
  }) =>
      _matcher(roots)(path);

  /// 恢复快照时每个来源只构建一次目录集合，避免逐视频重复规范化所有根目录。
  static bool Function(String) matcherFor(CloudSource source) =>
      _matcher(source.remoteRoots.map((root) => root.path));

  static bool Function(String) _matcher(Iterable<String> roots) {
    final normalizedRoots = roots
        .where((root) => root.trim().isNotEmpty)
        .map(normalizePath)
        .toSet();
    return (path) {
      if (normalizedRoots.isEmpty || path.trim().isEmpty) return false;
      if (normalizedRoots.contains('/')) return true;
      final normalized = normalizePath(path);
      if (normalizedRoots.contains(normalized)) return true;
      for (var i = normalized.lastIndexOf('/');
          i > 0;
          i = normalized.lastIndexOf('/', i - 1)) {
        if (normalizedRoots.contains(normalized.substring(0, i))) return true;
      }
      return false;
    };
  }

  static bool containsSourcePath(CloudSource source, String path) =>
      containsPath(
        roots: source.remoteRoots.map((root) => root.path),
        path: path,
      );

  /// 将已核对的转存目录纳入扫描范围，不改变任何网盘的默认保存位置。
  static CloudSource includeDirectory(
      CloudSource source, CloudRemoteRef target) {
    final path = normalizePath(target.path);
    final roots = source.remoteRoots.toList();
    final index = roots.indexWhere((root) => normalizePath(root.path) == path);
    if (index >= 0) {
      roots[index] = target;
    } else if (!containsSourcePath(source, path)) {
      roots.add(target);
    }
    return source.copyWith(
      rootRefs: List<CloudRemoteRef>.unmodifiable(roots),
      rootPaths: List<String>.unmodifiable(roots.map((root) => root.path)),
    );
  }

  // 混合盘的父目录已在扫描范围时，仍保留核验过的子目录用于判断网盘归属。
  static CloudSource includeVerified115(
      CloudSource source, Iterable<CloudRemoteRef> targets) {
    final roots = {for (final root in source.remoteRoots) root.path: root};
    final verified = source.openList115Roots.toSet();
    for (final target in targets) {
      roots.putIfAbsent(target.path, () => target);
      verified.add(target.path);
    }
    return source.copyWith(
        rootRefs: roots.values.toList(),
        rootPaths: roots.keys.toList(),
        openList115Roots: verified.toList());
  }

  static bool hasRootSelectionChanged(
    CloudSource? previous,
    CloudSource current,
  ) {
    if (previous == null) return current.remoteRoots.isNotEmpty;
    if (previous.type != current.type) return true;
    final previousRoots = _rootIdentities(previous);
    final currentRoots = _rootIdentities(current);
    return previousRoots.length != currentRoots.length ||
        !previousRoots.containsAll(currentRoots);
  }

  static Set<(String, String?)> _rootIdentities(CloudSource source) =>
      source.remoteRoots.map((root) {
        final path = normalizePath(root.path);
        if (source.type == CloudSourceType.openList) return (path, null);
        final id = root.id.trim();
        return (path, id.isEmpty ? null : id);
      }).toSet();
}

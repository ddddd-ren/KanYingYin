import 'package:kanyingyin/modules/cloud/cloud_source.dart';
import 'package:kanyingyin/services/cloud/cloud_source_path_scope.dart';
import 'package:kanyingyin/services/cloud/openlist_address.dart';

enum CloudConnection {
  local('本机 OpenList'),
  server('服务器 OpenList'),
  official('官方直连');

  const CloudConnection(this.label);
  final String label;
}

extension CloudSourceBadge on CloudSource {
  // 回环地址也可能指向转发隧道，只有用户明确标记才按服务器处理。
  CloudConnection get connection => type != CloudSourceType.openList
      ? CloudConnection.official
      : !openListViaTunnel && OpenListAddress.isLocal(baseUrl)
          ? CloudConnection.local
          : CloudConnection.server;

  String get connectionName {
    final label = connection.label;
    if (type != CloudSourceType.openList) return name;
    if (name == '115 网盘 · $label' || name == '115 · OpenList') return label;
    if (name.contains(label)) return name;
    return name == 'OpenList' || name.isEmpty ? label : '$label · $name';
  }

  String get openList115Label {
    final title = connectionName;
    return title.startsWith('115 · ') ? title : '115 · $title';
  }

  bool matchesConnection(String? filter) =>
      filter == null || filter == connection.name || filter == 'source/$id';

  String badgeDescription(String badge) => [
        badge == 'OpenList'
            ? connection.label
            : '$badge 网盘 · ${connection.label}',
        if (!name.contains(connection.label) &&
            name != badge &&
            name != 'OpenList' &&
            name != '115 · OpenList')
          name,
      ].join(' · ');

  String badgeForPath(String path) => switch (type) {
        CloudSourceType.quark => '夸克',
        CloudSourceType.baidu => '百度',
        CloudSourceType.xunlei => '迅雷',
        CloudSourceType.p115 => '115',
        CloudSourceType.openList => _is115Path(path) ? '115' : 'OpenList',
      };

  bool _is115Path(String path) {
    if (openList115Roots.isEmpty || !OpenListAddress.supports115(baseUrl)) {
      return false;
    }
    // 嵌套挂载按最具体的已配置根目录判断，名称与路径里的数字不作为证据。
    String? match;
    for (final root in remoteRoots) {
      if (CloudSourcePathScope.containsPath(roots: [root.path], path: path) &&
          (match == null || root.path.length > match.length)) {
        match = root.path;
      }
    }
    return match != null && openList115Roots.contains(match);
  }

  Set<String> get providerBadges => remoteRoots.isEmpty
      ? {badgeForPath('/')}
      : {for (final root in remoteRoots) badgeForPath(root.path)};

  /// 扫描和后续刮削共用挂载边界。预先确定各根目录的归属，嵌套时优先匹配子挂载。
  bool Function(String) providerPathMatcher(String provider) {
    final roots = [
      for (final root in remoteRoots)
        (
          path: CloudSourcePathScope.normalizePath(root.path),
          selected: badgeForPath(root.path) == provider,
        ),
    ]..sort((a, b) => b.path.length.compareTo(a.path.length));
    return (path) {
      for (final root in roots) {
        if (root.path == '/' ||
            root.path == path ||
            path.startsWith('${root.path}/')) {
          return root.selected;
        }
      }
      return false;
    };
  }
}

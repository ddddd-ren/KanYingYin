import 'package:kanyingyin/modules/cloud/cloud_source.dart';
import 'package:kanyingyin/services/cloud/cloud_source_badge.dart';

/// 按已配置的来源确定刷新范围，海报数量和扫描状态不改变用户的选择。
final class CloudRefreshScope {
  const CloudRefreshScope._(this.targets, this.provider, this._filtered);

  factory CloudRefreshScope.resolve(
    List<CloudSource> sources, {
    String? provider,
    String? connection,
  }) {
    final byId = <String, CloudSource>{};
    for (final source in sources) {
      if (!source.enabled || !source.matchesConnection(connection)) continue;
      if (provider != null && !source.providerBadges.contains(provider)) {
        continue;
      }
      // 保留完整来源配置，混合挂载在扫描时按服务商限定目录。
      byId.putIfAbsent(source.id, () => source);
    }
    return CloudRefreshScope._(
      List<CloudSource>.unmodifiable(byId.values),
      provider,
      provider != null || connection != null,
    );
  }

  final List<CloudSource> targets;
  final String? provider;
  final bool _filtered;

  bool get refreshAll => !_filtered && targets.length > 1;
  bool get needsChoice => _filtered && targets.length > 1;
}

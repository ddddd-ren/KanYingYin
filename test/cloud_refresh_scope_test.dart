import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/features/cloud/application/cloud_refresh_scope.dart';
import 'package:kanyingyin/modules/cloud/cloud_source.dart';

void main() {
  const direct = CloudSource(
    id: 'direct',
    type: CloudSourceType.p115,
    name: '115',
    baseUrl: '',
    rootPaths: ['/电影'],
  );
  const local = CloudSource(
    id: 'local-list',
    type: CloudSourceType.openList,
    name: 'OpenList',
    baseUrl: 'http://127.0.0.1:5244',
    rootPaths: ['/电影', '/剧集'],
    openList115Roots: ['/电影'],
  );
  const server = CloudSource(
    id: 'server-list',
    type: CloudSourceType.openList,
    name: 'OpenList',
    baseUrl: 'https://cloud.example.com',
    rootPaths: ['/剧集'],
    openList115Roots: ['/剧集'],
  );
  const sources = [direct, local, server];

  test('未筛选时仅多个不同来源刷新全部，空列表和单来源均不弹选择框', () {
    final empty = CloudRefreshScope.resolve([]);
    expect(empty.targets, isEmpty);
    expect(empty.refreshAll, isFalse);
    expect(empty.needsChoice, isFalse);

    final single = CloudRefreshScope.resolve([
      direct,
      direct.copyWith(name: '新名称'),
    ]);
    expect(single.targets, [direct]);
    expect(single.refreshAll, isFalse);
    expect(single.needsChoice, isFalse);

    final all = CloudRefreshScope.resolve([
      ...sources,
      const CloudSource(
        id: 'disabled',
        type: CloudSourceType.quark,
        name: '已停用',
        baseUrl: '',
        rootPaths: ['/'],
        enabled: false,
      ),
    ]);
    expect(all.targets, sources);
    expect(all.refreshAll, isTrue);
    expect(all.needsChoice, isFalse);
  });

  test('同名同服务的多个账号按 ID 区分，扫描中或尚无海报也保留选择', () {
    const first = CloudSource(
      id: 'a',
      type: CloudSourceType.quark,
      name: '夸克',
      baseUrl: '',
      rootPaths: ['/'],
      scanStatus: CloudScanStatus.scanning,
    );
    const second = CloudSource(
      id: 'b',
      type: CloudSourceType.quark,
      name: '夸克',
      baseUrl: '',
      rootPaths: ['/'],
    );
    final scope = CloudRefreshScope.resolve(
      [first, direct, second, first],
      provider: '夸克',
    );
    expect(scope.targets, [first, second]);
    expect(scope.refreshAll, isFalse);
    expect(scope.needsChoice, isTrue);
  });

  test('115 筛选即使覆盖全部来源也需选择，连接类型可定位到单盘', () {
    final all115 = CloudRefreshScope.resolve(sources, provider: '115');
    expect(all115.targets, sources);
    expect(all115.refreshAll, isFalse);
    expect(all115.needsChoice, isTrue);

    for (final entry in {
      'official': direct,
      'local': local,
      'server': server,
    }.entries) {
      final scope = CloudRefreshScope.resolve(
        sources,
        provider: '115',
        connection: entry.key,
      );
      expect(scope.targets.single, same(entry.value));
      expect(scope.refreshAll, isFalse);
      expect(scope.needsChoice, isFalse);
    }
  });

  test('同类连接需选择，指定来源后保留混合挂载配置和选中的服务商', () {
    final tunnel = local.copyWith(openListViaTunnel: true);
    final lists = [tunnel, server];
    final group = CloudRefreshScope.resolve(lists, connection: 'server');
    expect(group.targets, lists);
    expect(group.refreshAll, isFalse);
    expect(group.needsChoice, isTrue);

    final exact = CloudRefreshScope.resolve(
      lists,
      connection: 'source/local-list',
      provider: 'OpenList',
    );
    expect(exact.targets.single, same(tunnel));
    expect(exact.provider, 'OpenList');
    expect(exact.targets.single.rootPaths, ['/电影', '/剧集']);
    expect(exact.refreshAll, isFalse);
    expect(exact.needsChoice, isFalse);
  });

  test('来源失效、服务商不存在或两个筛选无交集时均不回退到全盘', () {
    for (final scope in [
      CloudRefreshScope.resolve(sources, connection: 'source/missing'),
      CloudRefreshScope.resolve(sources, provider: '百度'),
      CloudRefreshScope.resolve(
        sources,
        provider: 'OpenList',
        connection: 'source/server-list',
      ),
    ]) {
      expect(scope.targets, isEmpty);
      expect(scope.refreshAll, isFalse);
      expect(scope.needsChoice, isFalse);
    }
  });
}

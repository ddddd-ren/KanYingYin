import 'package:flutter/material.dart';
import 'package:kanyingyin/features/library/application/library_versions.dart';
import 'package:kanyingyin/features/library/application/media_library_category.dart';
import 'package:kanyingyin/features/library/presentation/immersive_media_card.dart';
import 'package:kanyingyin/modules/cloud/cloud_source.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_version_info.dart';
import 'package:kanyingyin/repositories/cloud_video_info_repository.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resources_controller.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_unified_collection.dart';
import 'package:kanyingyin/services/cloud/cloud_source_badge.dart';

class CloudWallFilters extends StatelessWidget {
  const CloudWallFilters(
      {super.key,
      required this.display,
      required this.onDisplay,
      required this.available,
      required this.connections,
      required this.connection,
      required this.onConnection,
      required this.provider,
      required this.category,
      required this.onProvider,
      required this.onCategory});
  final CloudWallDisplay display;
  final ValueChanged<CloudWallDisplay> onDisplay;
  final Set<String> available;
  final Map<String, String> connections;
  final String? connection;
  final ValueChanged<String?> onConnection;
  final String? provider;
  final String? category;
  final ValueChanged<String?> onProvider;
  final ValueChanged<String?> onCategory;

  @override
  Widget build(BuildContext context) {
    Widget option(String label, String? value, String? current,
            ValueChanged<String?> change) =>
        ChoiceChip(
          key: ValueKey('cloud-quick-$label'),
          label: Text(label),
          selected: current == value,
          showCheckmark: false,
          visualDensity: VisualDensity.compact,
          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          onSelected: (_) => change(value),
        );
    final providers =
        ['夸克', '115', '百度', '迅雷', 'OpenList'].where(available.contains);
    return Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 12, 6),
        child: Align(
            alignment: Alignment.centerLeft,
            child: Wrap(spacing: 20, runSpacing: 5, children: [
              Wrap(spacing: 6, runSpacing: 5, children: [
                option('全部网盘', null, provider, onProvider),
                for (final label in providers)
                  option(label, label, provider, onProvider),
              ]),
              if (connections.isNotEmpty)
                DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    key: const ValueKey('cloud-connection-filter'),
                    value: connection ?? '',
                    isDense: true,
                    borderRadius: BorderRadius.circular(12),
                    items: [
                      const DropdownMenuItem(value: '', child: Text('全部来源')),
                      for (final option in connections.entries)
                        DropdownMenuItem(
                            value: option.key,
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 180),
                              child: Text(option.value,
                                  overflow: TextOverflow.ellipsis),
                            )),
                    ],
                    onChanged: (value) =>
                        onConnection(value == '' ? null : value),
                  ),
                ),
              MenuAnchor(
                menuChildren: [
                  for (final mode in CloudWallDisplay.values)
                    MenuItemButton(
                      key: ValueKey('cloud-display-${mode.name}'),
                      leadingIcon:
                          Icon(display == mode ? Icons.check : null, size: 18),
                      onPressed: () => onDisplay(mode),
                      child: Text('${mode.label}显示'),
                    ),
                ],
                builder: (context, controller, _) => OutlinedButton.icon(
                  key: const ValueKey('cloud-display-mode'),
                  style: OutlinedButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap),
                  onPressed: () => controller.isOpen
                      ? controller.close()
                      : controller.open(),
                  icon: const Icon(Icons.view_module_outlined, size: 18),
                  label: Row(mainAxisSize: MainAxisSize.min, children: [
                    Text('${display.label}显示'),
                    const Icon(Icons.arrow_drop_down, size: 18),
                  ]),
                ),
              ),
              Wrap(spacing: 6, runSpacing: 5, children: [
                option('全部类型', null, category, onCategory),
                for (final label in MediaLibraryCategory.labels)
                  option(label, label, category, onCategory),
              ]),
            ])));
  }
}

/// 同名账号按来源列表中的固定顺序区分，不显示账号标识或登录信息。
String cloudRefreshSourceLabel(CloudSource source, List<CloudSource> sources) {
  final name = source.connectionName;
  final sameName = sources.where((s) => s.connectionName == name).toList();
  if (sameName.length < 2) return name;
  return '$name（${sameName.indexWhere((s) => s.id == source.id) + 1}）';
}

class CloudRefreshMenu extends StatelessWidget {
  const CloudRefreshMenu({
    super.key,
    required this.sources,
    required this.canRefresh,
    required this.onSelected,
  });

  final List<CloudSource> sources;
  final bool Function(CloudSource) canRefresh;
  final ValueChanged<List<CloudSource>> onSelected;

  @override
  Widget build(BuildContext context) {
    final available = sources.any(canRefresh);
    return PopupMenuButton<List<CloudSource>>(
      key: const ValueKey('cloud-refresh-menu'),
      tooltip: '选择刷新范围',
      position: PopupMenuPosition.under,
      enabled: available,
      onSelected: onSelected,
      itemBuilder: (context) => [
        PopupMenuItem(
          key: const ValueKey('cloud-refresh-all'),
          value: sources,
          child: const Row(children: [
            Icon(Icons.refresh, size: 18),
            SizedBox(width: 10),
            Flexible(child: Text('刷新全部网盘')),
          ]),
        ),
        const PopupMenuDivider(),
        for (final source in sources)
          PopupMenuItem(
            key: ValueKey('cloud-refresh-source-${source.id}'),
            enabled: canRefresh(source),
            value: [source],
            child: Row(children: [
              const Icon(Icons.cloud_outlined, size: 18),
              const SizedBox(width: 10),
              Flexible(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(cloudRefreshSourceLabel(source, sources),
                        maxLines: 2, overflow: TextOverflow.ellipsis),
                    Text(
                      [
                        source.providerBadges.join('、'),
                        if (source.remoteRoots.isEmpty)
                          '未设置目录'
                        else if (!canRefresh(source))
                          '处理中',
                      ].join(' · '),
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            ]),
          ),
      ],
      child: SizedBox(
        width: 30,
        height: 40,
        child: Icon(Icons.arrow_drop_down,
            color: available ? null : Theme.of(context).disabledColor),
      ),
    );
  }
}

class CloudSourceActivities extends StatelessWidget {
  const CloudSourceActivities(
      {super.key, required this.owners, required this.onRecover});
  final List<CloudResourcesController> owners;
  final ValueChanged<CloudResourcesController> onRecover;

  @override
  Widget build(BuildContext context) {
    final active = owners
        .where((owner) => owner.scanning || owner.errorMessage != null)
        .toList();
    if (active.isEmpty) return const SizedBox.shrink();
    return ConstrainedBox(
        constraints:
            BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * .18),
        child: ListView.builder(
            shrinkWrap: true,
            primary: false,
            itemCount: active.length,
            itemBuilder: (_, index) {
              final owner = active[index];
              final source = owner.selectedSource!;
              final status = owner.scanning
                  ? '正在后台扫描 ${owner.scannedDirectories} 个目录'
                  : owner.errorMessage!;
              return Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Row(
                      key: ValueKey('cloud-activity-${source.id}'),
                      children: [
                        if (owner.scanning)
                          const SizedBox.square(
                              dimension: 14,
                              child: CircularProgressIndicator(strokeWidth: 2))
                        else
                          Icon(Icons.cloud_off_outlined,
                              size: 18,
                              color: Theme.of(context).colorScheme.error),
                        const SizedBox(width: 8),
                        Expanded(
                            child: Tooltip(
                                message: '${source.connectionName} · $status',
                                child: Text(
                                    '${source.connectionName} · $status',
                                    overflow: TextOverflow.ellipsis,
                                    maxLines: 1))),
                        if (owner.scanning)
                          TextButton(
                              onPressed: owner.stopping ? null : owner.stopScan,
                              child: Text(owner.stopping ? '正在停止' : '停止'))
                        else ...[
                          TextButton(
                              onPressed:
                                  owner.loading ? null : () => owner.retry(),
                              child: const Text('重试')),
                          if (owner.scanRecoveryLabel case final label?)
                            TextButton(
                                onPressed: () => onRecover(owner),
                                child: Text(label)),
                        ],
                      ]));
            }));
  }
}

Future<T?> chooseCloudTarget<T>(BuildContext context, String title,
        List<T> items, String Function(T) label, String Function(T) detail,
        {bool Function(T)? enabled}) =>
    showDialog<T>(
        context: context,
        builder: (context) => SimpleDialog(title: Text(title), children: [
              for (final item in items)
                ListTile(
                    title: Text(label(item)),
                    subtitle: Text(detail(item)),
                    leading: const Icon(Icons.cloud_outlined),
                    enabled: enabled?.call(item) ?? true,
                    onTap: () => Navigator.pop(context, item)),
              Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('取消'))),
            ]));

Future<CloudResourcesController?> chooseCloudSource(
    BuildContext context, List<CloudResourcesController> owners, String title,
    {bool Function(CloudResourcesController)? enabled}) {
  if (owners.length == 1 && (enabled?.call(owners.single) ?? true)) {
    return Future.value(owners.single);
  }
  return chooseCloudTarget(
      context,
      title,
      owners,
      (owner) => owner.selectedSource!.connectionName,
      (owner) => [
            owner.selectedSource!.providerBadges.join('、'),
            if (owner.scanning)
              '扫描中'
            else if (owner.unavailable)
              '来源不可用'
            else
              '${owner.collection.groups.length} 部'
          ].join(' · '),
      enabled: enabled);
}

Map<String, String> cloudConnectionOptions(List<CloudSource> sources) {
  final kinds = sources.map((s) => s.connection).toSet();
  if (kinds.every((kind) => kind == CloudConnection.official)) return {};
  return {
    for (final kind in CloudConnection.values)
      if (kinds.contains(kind)) kind.name: kind.label,
    for (final s in sources)
      if (s.type == CloudSourceType.openList &&
          sources.where((o) => o.connection == s.connection).length > 1)
        'source/${s.id}': '${s.name} · ${Uri.tryParse(s.baseUrl)?.host ?? ''}',
  };
}

typedef CloudVersionChoice = ({
  CloudWallResource resource,
  LibraryVersion version,
  bool remember,
});

Future<CloudVersionChoice?> chooseCloudVersion(
  BuildContext context,
  CloudWallCard card,
  String? preferred, {
  CloudVideoInfoRepository? cache,
  Future<String> Function(CloudWallResource, LibraryVersion)? onRead,
}) {
  var remember = true;
  final options = [
    for (final resource in card.members)
      for (final version in resource.versions)
        (resource: resource, version: version)
  ];
  final hasBoth = card.members
          .any((m) => m.source.connection == CloudConnection.local) &&
      card.members.any((m) => m.source.connection == CloudConnection.server);
  if (hasBoth) {
    int rank(CloudWallResource r) => r.owner.unavailable
        ? 2
        : r.source.connection == CloudConnection.local
            ? 0
            : 1;
    options.sort((a, b) => rank(a.resource).compareTo(rank(b.resource)));
  }
  bool isPreferred(CloudWallResource resource, LibraryVersion version) =>
      preferred != null &&
      (version.key == preferred || resource.preferenceKey(version) == preferred);
  final index = options.indexWhere((item) =>
      isPreferred(item.resource, item.version) &&
      !item.resource.owner.unavailable);
  if (index > 0) options.insert(0, options.removeAt(index));
  bool available(int i) =>
      !options[i].resource.owner.unavailable && options[i].version.available;
  int? selected = [
    for (var i = 0; i < options.length; i++)
      if (available(i)) i
  ].firstOrNull;
  int? reading;
  final results = <int, String>{};
  return showDialog<CloudVersionChoice>(
    context: context,
    builder: (context) => StatefulBuilder(builder: (context, change) {
      Widget option(int i) {
        final item = options[i];
        final resource = item.resource;
        final info = CloudVersionInfo(item.version, cache);
        final enabled = available(i);
        final isSelected = selected == i;
        final colors = Theme.of(context).colorScheme;
        return Card(
          margin: const EdgeInsets.only(bottom: 8),
          elevation: 0,
          clipBehavior: Clip.antiAlias,
          color: isSelected
              ? colors.secondaryContainer.withValues(alpha: .55)
              : colors.surfaceContainerLow,
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(
                  color: isSelected ? colors.primary : colors.outlineVariant)),
          child: ListTile(
            enabled: enabled,
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            leading: Icon(
                isSelected
                    ? Icons.radio_button_checked
                    : Icons.radio_button_off,
                color: isSelected ? colors.primary : null),
            title: Text([
              resource.label,
              if (resource.label != resource.source.connectionName)
                resource.source.connectionName,
              if (isPreferred(resource, item.version)) '上次选择',
              if (!enabled)
                '来源不可用'
              else if (hasBoth &&
                  resource.source.connection == CloudConnection.local)
                '推荐',
            ].join(' · ')),
            subtitle:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const SizedBox(height: 5),
              if (resource.versions.length > 1 &&
                  item.version.label != resource.source.name)
                Text(item.version.label,
                    maxLines: 2, overflow: TextOverflow.ellipsis),
              Text(info.summary),
              if (info.sample != null) Text(info.sampleLabel),
              const SizedBox(height: 6),
              MediaTechnicalBadgeRow(badges: info.badges),
              if (onRead != null && enabled && info.representative != null)
                TextButton.icon(
                  style: TextButton.styleFrom(
                      padding: EdgeInsets.zero, minimumSize: const Size(0, 34)),
                  icon: reading == i
                      ? const SizedBox.square(
                          dimension: 14,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.info_outline, size: 16),
                  label: Text(reading == i ? '正在读取…' : '读取媒体信息'),
                  onPressed: reading != null
                      ? null
                      : () async {
                          change(() {
                            reading = i;
                            results.remove(i);
                          });
                          final message = await onRead(resource, item.version);
                          if (context.mounted) {
                            change(() {
                              reading = null;
                              results[i] = message;
                            });
                          }
                        },
                ),
              if (results[i]?.isNotEmpty == true) Text(results[i]!),
            ]),
            onTap: () => change(() => selected = i),
          ),
        );
      }

      final choice =
          selected == null || !available(selected!) ? null : options[selected!];
      return AlertDialog(
        title: const Text('选择播放版本'),
        content: SizedBox(
            width: 520,
            child: SingleChildScrollView(
                child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < options.length; i++) option(i),
                if (onRead != null && card.first.group.isSeries)
                  const Text('读取时只打开所选版本的一集，其他集的画质可能不同。'),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: const Text('记住此影片的播放来源'),
                  value: remember,
                  onChanged: (value) => change(() => remember = value == true),
                ),
              ],
            ))),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context), child: const Text('取消')),
          FilledButton(
              onPressed: choice == null || reading != null
                  ? null
                  : () => Navigator.pop(context, (
                        resource: choice.resource,
                        version: choice.version,
                        remember: remember,
                      )),
              child: const Text('确认播放')),
        ],
      );
    }),
  );
}

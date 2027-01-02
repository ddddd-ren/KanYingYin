import 'dart:async';

import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter/services.dart';
import 'package:kanyingyin/features/library/presentation/directory_address_dropdown.dart';
import 'package:kanyingyin/features/library/presentation/library_search_field.dart';
import 'package:kanyingyin/features/library/presentation/library_toolbar.dart';
import 'package:kanyingyin/features/library/presentation/library_toolbar_controls.dart';
import 'package:kanyingyin/features/library_tasks/library_tasks_page.dart';
import 'package:kanyingyin/platform/app_platform_io.dart';
import 'package:kanyingyin/theme/desktop_controls.dart';
import 'package:kanyingyin/features/library/presentation/library_source_menu.dart';

typedef LibraryPathSubmit = Future<String?> Function(String path);

String normalizeLibraryPathAddress(String value) {
  return normalizeDirectoryAddress(value);
}

class LibraryBreadcrumbViewData {
  const LibraryBreadcrumbViewData({
    required this.label,
    required this.path,
    this.isCurrent = false,
  });
  final String label;
  final String path;
  final bool isCurrent;
}

class LibraryRecentPathViewData {
  const LibraryRecentPathViewData({required this.label, required this.path});
  final String label;
  final String path;
}

enum LibraryDirectoryFilter {
  all('全部作品'),
  single('单个视频'),
  multiple('多集作品'),
  unmatched('未匹配');

  const LibraryDirectoryFilter(this.label);
  final String label;
}

enum LibraryDirectoryStatusKind {
  idle,
  indexing,
  indexFailures,
  matchingMetadata,
  fetchingPosters,
  fetchingMediaInfo,
  fetchingThumbnails,
  loading,
}

class LibraryDirectoryStatusViewData {
  const LibraryDirectoryStatusViewData({
    required this.kind,
    required this.label,
    this.currentFile = '',
    this.progress,
    this.progressLabel = '',
    this.showInline = true,
  });
  final LibraryDirectoryStatusKind kind;
  final String label;
  final String currentFile;
  final double? progress;
  final String progressLabel;
  final bool showInline;

  factory LibraryDirectoryStatusViewData.matchingMetadata({
    required String label,
    required int current,
    required int total,
  }) {
    return LibraryDirectoryStatusViewData(
      kind: LibraryDirectoryStatusKind.matchingMetadata,
      label: label,
      progressLabel: total > 0 ? '$current/$total' : '',
    );
  }
}

class LibraryPathBarViewData {
  LibraryPathBarViewData({
    this.currentPath = '',
    required List<LibraryBreadcrumbViewData> breadcrumbs,
    required List<LibraryRecentPathViewData> recentPaths,
    required this.sortBy,
    required this.sortAscending,
    required this.status,
    this.searchKeyword = '',
    this.filter = LibraryDirectoryFilter.all,
    this.mediaCount = 0,
    this.isLoading = false,
    this.isIndexing = false,
    this.isFetchingPosters = false,
    this.isFetchingMediaInfo = false,
    this.isFetchingThumbnails = false,
    this.isMatchingMetadata = false,
    this.canScanLibrary = false,
    this.canOpenLibrary = false,
    this.canNavigateUp = false,
    this.canReadMediaInfo = false,
    this.canGenerateThumbnails = false,
    this.canMatchMetadata = false,
  })  : breadcrumbs = List<LibraryBreadcrumbViewData>.unmodifiable(breadcrumbs),
        recentPaths = List<LibraryRecentPathViewData>.unmodifiable(recentPaths);
  final String currentPath;
  final List<LibraryBreadcrumbViewData> breadcrumbs;
  final List<LibraryRecentPathViewData> recentPaths;
  final String sortBy;
  final bool sortAscending;
  final LibraryDirectoryStatusViewData status;
  final String searchKeyword;
  final LibraryDirectoryFilter filter;
  final int mediaCount;
  final bool isLoading;
  final bool isIndexing;
  final bool isFetchingPosters;
  final bool isFetchingMediaInfo;
  final bool isFetchingThumbnails;
  final bool isMatchingMetadata;
  final bool canScanLibrary;
  final bool canOpenLibrary;
  final bool canNavigateUp;
  final bool canReadMediaInfo;
  final bool canGenerateThumbnails;
  final bool canMatchMetadata;
}

class LibraryPathBar extends StatelessWidget {
  const LibraryPathBar({
    super.key,
    required this.data,
    required this.sourceMenu,
    required this.searchController,
    this.addressController,
    required this.onPickDirectory,
    required this.onRefresh,
    this.onCancelDirectoryScan,
    required this.onSort,
    this.onFilterChanged,
    required this.onSearchChanged,
    required this.onClearSearch,
    required this.onBreadcrumbSelected,
    this.onScanLibrary,
    this.onOpenLibrary,
    this.onOpenMyLibrary,
    this.onOpenRecentPath,
    this.onNavigateUp,
    required this.onPathSubmitted,
    this.onLoadChildDirectories,
    this.onChildDirectorySelected,
    this.onFetchMediaInfo,
    this.onGenerateThumbnails,
    this.onMatchMetadata,
    this.onCancelScan,
    this.onShowFailures,
    this.classificationControl,
  });

  final LibraryPathBarViewData data;
  final LibrarySourceMenu sourceMenu;
  final TextEditingController searchController;
  final TextEditingController? addressController;
  final FutureOr<void> Function() onPickDirectory;
  final FutureOr<void> Function() onRefresh;
  final VoidCallback? onCancelDirectoryScan;
  final FutureOr<void> Function(String field) onSort;
  final ValueChanged<LibraryDirectoryFilter>? onFilterChanged;
  final ValueChanged<String> onSearchChanged;
  final VoidCallback onClearSearch;
  final FutureOr<void> Function(String path) onBreadcrumbSelected;
  final FutureOr<void> Function()? onScanLibrary;
  final FutureOr<void> Function()? onOpenLibrary;
  final VoidCallback? onOpenMyLibrary;
  final FutureOr<void> Function(String path)? onOpenRecentPath;
  final FutureOr<void> Function()? onNavigateUp;
  final LibraryPathSubmit onPathSubmitted;
  final DirectoryChildrenLoader? onLoadChildDirectories;
  final DirectoryChildSelected? onChildDirectorySelected;
  final FutureOr<void> Function()? onFetchMediaInfo;
  final FutureOr<void> Function()? onGenerateThumbnails;
  final FutureOr<void> Function()? onMatchMetadata;
  final FutureOr<void> Function()? onCancelScan;
  final FutureOr<void> Function()? onShowFailures;
  final Widget? classificationControl;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final extent = DesktopControls.extent(context);
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    final address = DirectoryAddressDropdown(
      key: const ValueKey('library-path-breadcrumb-surface'),
      addressKey: const ValueKey<String>('library-path-address'),
      addressController: addressController,
      currentPath: data.currentPath,
      enabled: true,
      hintText: '粘贴路径，按回车打开',
      breadcrumbs: [
        for (final part in data.breadcrumbs)
          DirectoryNavigationItem(label: part.label, path: part.path),
      ],
      onBreadcrumbSelected: (item) => onBreadcrumbSelected(item.path),
      savedDirectories: [
        for (final source in sourceMenu.data.sources)
          if (source.isAvailable)
            DirectoryNavigationItem(
                label: source.name, path: source.path, subtitle: source.path),
      ],
      recentDirectories: [
        for (final path in data.recentPaths)
          DirectoryNavigationItem(
              label: path.label, path: path.path, subtitle: path.path),
      ],
      loadChildren: onLoadChildDirectories ?? (_) async => const [],
      onChildSelected: onChildDirectorySelected ??
          (item) => (onOpenRecentPath ?? onBreadcrumbSelected)(item.path),
      onSubmitted: onPathSubmitted,
    );
    final search = Focus(
      key: const ValueKey('library-path-search-surface'),
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent:
          detectAppPlatform().isAndroidTv ? _handleTvSearchKeyEvent : null,
      child: LibrarySearchField(
        controller: searchController,
        onClear: onClearSearch,
        decoration: const InputDecoration(hintText: '搜索当前目录'),
        onChanged: onSearchChanged,
      ),
    );
    return Padding(
      key: const ValueKey('library-path-command-surface'),
      padding: libraryToolbarInsets(context),
      child: LayoutBuilder(builder: (context, constraints) {
        final width = constraints.maxWidth;
        final compact = width < 470 * scale;
        final split = width < 480 || width < 340 * scale;
        final labels = width >= 640 * scale;
        final filtered = data.filter != LibraryDirectoryFilter.all;
        final actions = [
          if (onFilterChanged != null)
            LibraryMenuButton<LibraryDirectoryFilter>(
              tooltip: filtered ? '筛选：${data.filter.label}' : '筛选',
              active: filtered,
              icon: const Icon(Icons.filter_list_rounded),
              label: labels ? (filtered ? data.filter.label : '筛选') : null,
              onSelected: onFilterChanged!,
              itemBuilder: (_) => [
                for (final filter in LibraryDirectoryFilter.values)
                  CheckedPopupMenuItem(
                    value: filter,
                    height: extent,
                    checked: data.filter == filter,
                    child: Text(filter.label),
                  ),
              ],
            ),
          _sortButton(context, labels),
          if (classificationControl != null) classificationControl!,
          if (data.isLoading)
            _button(context, Icons.stop_circle_outlined, '停止当前目录扫描',
                onCancelDirectoryScan)
          else
            _button(context, Icons.refresh_rounded, '刷新当前目录', onRefresh),
          _moreButton(context),
        ];
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            LibraryToolbarHeading(
              title: '媒体库',
              titleKey: const ValueKey<String>('local-media-library-title'),
              count: data.mediaCount,
              countHint: !data.status.showInline ? data.status.label : null,
              search: search,
              trailingWidth: (compact ? extent : 80 + 76 * scale) +
                  (onOpenMyLibrary == null ? 0 : extent + 8),
              trailing:
                  Row(mainAxisSize: MainAxisSize.min, spacing: 8, children: [
                if (onOpenMyLibrary != null)
                  _button(context, Icons.collections_bookmark_outlined, '我的片库',
                      onOpenMyLibrary),
                Tooltip(
                  message: '添加文件夹',
                  child: compact
                      ? IconButton.filled(
                          style: DesktopControls.buttonStyle(context,
                                  primary: true)
                              .copyWith(
                            padding:
                                const WidgetStatePropertyAll(EdgeInsets.zero),
                            fixedSize:
                                WidgetStatePropertyAll(Size.square(extent)),
                          ),
                          onPressed: onPickDirectory,
                          icon: const Icon(Icons.create_new_folder_outlined),
                        )
                      : FilledButton.icon(
                          style: DesktopControls.buttonStyle(context,
                              primary: true),
                          onPressed: onPickDirectory,
                          icon: const Icon(Icons.create_new_folder_outlined),
                          label: const Text('添加文件夹'),
                        ),
                ),
              ]),
            ),
            const SizedBox(height: 8),
            Row(spacing: 4, children: [
              _button(context, Icons.keyboard_arrow_up_rounded, '上级目录',
                  data.canNavigateUp ? onNavigateUp : null),
              Expanded(child: address),
              if (!split) ...actions,
            ]),
            if (split)
              Wrap(alignment: WrapAlignment.end, spacing: 4, children: actions),
            if (data.status.showInline && data.status.label.isNotEmpty)
              Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: _status(context, colors)),
            const SizedBox(height: 4),
            const Divider(height: 1, thickness: 1),
          ],
        );
      }),
    );
  }

  Widget _sortButton(BuildContext context, bool labels) {
    const fields = {'name': '名称', 'size': '大小', 'modified': '日期'};
    return LibraryMenuButton<String>(
      tooltip: '排序',
      icon: Icon(data.sortAscending
          ? Icons.arrow_upward_rounded
          : Icons.arrow_downward_rounded),
      label: labels ? '排序：${fields[data.sortBy] ?? '名称'}' : null,
      onSelected: onSort,
      itemBuilder: (_) => [
        for (final field in fields.entries)
          CheckedPopupMenuItem(
            value: field.key,
            checked: data.sortBy == field.key,
            height: DesktopControls.extent(context),
            child: Text(field.value),
          ),
      ],
    );
  }

  Widget _moreButton(BuildContext context) =>
      LibraryMenuButton<LibraryMenuAction>(
        tooltip: '更多媒体库操作',
        icon: const Icon(Icons.more_horiz_rounded),
        onSelected: (action) => action(),
        itemBuilder: (context) => [
          _menuAction(context, Icons.folder_open_outlined, '扫描所有媒体源',
              data.canScanLibrary ? onScanLibrary : null,
              busy: data.isIndexing,
              unavailable:
                  sourceMenu.data.sources.isEmpty ? '请先添加文件夹' : '请等待当前扫描完成'),
          _menuAction(context, Icons.video_library_outlined, '查看全部已索引作品',
              data.canOpenLibrary ? onOpenLibrary : null,
              unavailable: '请先扫描媒体源'),
          _menuAction(context, Icons.movie_filter_outlined, '匹配媒体库影片信息',
              data.canMatchMetadata ? onMatchMetadata : null,
              busy: data.isMatchingMetadata,
              unavailable: data.isLoading ? '请等待当前扫描完成' : '请先扫描媒体源'),
          const PopupMenuDivider(),
          _menuAction(context, Icons.info_outline_rounded, '读取当前目录媒体信息',
              data.canReadMediaInfo ? onFetchMediaInfo : null,
              busy: data.isFetchingMediaInfo),
          _menuAction(context, Icons.image_outlined, '生成当前目录缩略图',
              data.canGenerateThumbnails ? onGenerateThumbnails : null,
              busy: data.isFetchingThumbnails),
          const PopupMenuDivider(),
          _menuAction(
              context,
              Icons.checklist_rounded,
              '识别任务与变动记录',
              () => Navigator.of(context).push(MaterialPageRoute<void>(
                  builder: (_) => const LibraryTasksPage()))),
          if (sourceMenu.data.sources.isNotEmpty) ...[
            const PopupMenuDivider(),
            const PopupMenuItem<LibraryMenuAction>(
                enabled: false, height: 32, child: Text('媒体源管理')),
            ...sourceMenu.managementEntries(context),
          ],
        ],
      );

  PopupMenuItem<LibraryMenuAction> _menuAction(BuildContext context,
      IconData icon, String label, LibraryMenuAction? action,
      {bool busy = false, String? unavailable}) {
    final enabled = action != null && !busy;
    final reason = unavailable ?? (data.isLoading ? '请等待当前扫描完成' : '请先打开目录');
    return PopupMenuItem<LibraryMenuAction>(
      value: action,
      height: DesktopControls.extent(context),
      enabled: enabled,
      child: Row(children: [
        if (busy)
          const SizedBox.square(
              dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
        else
          Icon(icon,
              size: 18,
              color: enabled ? null : Theme.of(context).disabledColor),
        const SizedBox(width: 10),
        Flexible(
            child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
              Text(label),
              if (!enabled && !busy)
                Text(reason,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant)),
            ])),
      ]),
    );
  }

  KeyEventResult _handleTvSearchKeyEvent(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final direction = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowLeft => TraversalDirection.left,
      LogicalKeyboardKey.arrowRight => TraversalDirection.right,
      LogicalKeyboardKey.arrowUp => TraversalDirection.up,
      LogicalKeyboardKey.arrowDown => TraversalDirection.down,
      _ => null,
    };
    if (direction != null) {
      final moved =
          FocusManager.instance.primaryFocus?.focusInDirection(direction) ??
              false;
      return moved ? KeyEventResult.handled : KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape ||
        event.logicalKey == LogicalKeyboardKey.goBack ||
        event.logicalKey == LogicalKeyboardKey.browserBack) {
      FocusManager.instance.primaryFocus?.unfocus();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Widget _button(
    BuildContext context,
    IconData icon,
    String tooltip,
    FutureOr<void> Function()? callback,
  ) =>
      DesktopIconButton(
        icon: icon,
        tooltip: tooltip,
        onPressed: callback == null ? null : () async => await callback(),
      );

  Widget _status(BuildContext context, ColorScheme colors) {
    final status = data.status;
    final textTheme = Theme.of(context).textTheme;
    if (status.kind == LibraryDirectoryStatusKind.idle ||
        status.kind == LibraryDirectoryStatusKind.loading) {
      return Text(
        status.label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: textTheme.bodySmall?.copyWith(color: colors.outline),
      );
    }
    if (status.kind == LibraryDirectoryStatusKind.indexFailures) {
      return Padding(
          padding: const EdgeInsets.only(right: 8),
          child: Row(children: [
            Icon(Icons.error_outline, size: 16, color: colors.error),
            const SizedBox(width: 6),
            Expanded(
                child: Text(status.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.bodySmall?.copyWith(
                        color: colors.error, fontWeight: FontWeight.w600))),
            TextButton(
                onPressed: onShowFailures == null
                    ? null
                    : () async => await onShowFailures!(),
                child: const Text('查看')),
          ]));
    }
    final showBar = status.kind == LibraryDirectoryStatusKind.indexing ||
        status.kind == LibraryDirectoryStatusKind.fetchingPosters;
    return Padding(
        padding: const EdgeInsets.only(right: 8),
        child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(children: [
                if (!showBar) ...[
                  const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2)),
                  const SizedBox(width: 8)
                ],
                Expanded(
                    child: Text(status.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.bodySmall?.copyWith(
                            color: colors.primary,
                            fontWeight: FontWeight.w600))),
                if (status.progressLabel.isNotEmpty)
                  Text(status.progressLabel,
                      style: textTheme.labelSmall
                          ?.copyWith(color: colors.primary)),
                if (status.kind == LibraryDirectoryStatusKind.indexing)
                  IconButton(
                      tooltip: '取消扫描',
                      icon: const Icon(Icons.stop_circle_outlined, size: 20),
                      onPressed: onCancelScan == null
                          ? null
                          : () async => await onCancelScan!(),
                      style: DesktopControls.iconStyle(context)),
              ]),
              if (showBar) ...[
                const SizedBox(height: 3),
                ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                        value: status.progress, minHeight: 3)),
              ],
              if (status.currentFile.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(status.currentFile,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style:
                        textTheme.labelSmall?.copyWith(color: colors.outline)),
              ],
            ]));
  }
}

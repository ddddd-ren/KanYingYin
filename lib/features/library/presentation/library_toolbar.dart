import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:kanyingyin/features/library/presentation/library_search_field.dart';
import 'package:kanyingyin/features/library_tasks/library_tasks_page.dart';
import 'package:kanyingyin/platform/app_platform_io.dart';
import 'package:kanyingyin/theme/desktop_controls.dart';

/// 媒体库页面共用的标题、搜索和操作排列。
/// 页面仍负责提供筛选、排序、刷新等具体动作，工具栏只处理布局。
class LibraryToolbar extends StatelessWidget {
  const LibraryToolbar({
    super.key,
    required this.title,
    required this.icon,
    this.count,
    this.countUnit = '部',
    this.status,
    this.searchController,
    this.searchField,
    this.searchHint = '搜索媒体',
    this.onSearchChanged,
    this.onClearSearch,
    this.tabs,
    this.leading,
    this.filter,
    this.sort,
    this.refresh,
    this.actions = const <Widget>[],
    this.headerActions = const <Widget>[],
    this.extraHeaderWidth = 0,
    this.titleKey,
    this.searchKey,
  });

  final String title;
  final IconData icon;
  final int? count;
  final String countUnit;
  final String? status;
  final TextEditingController? searchController;
  final Widget? searchField;
  final String searchHint;
  final ValueChanged<String>? onSearchChanged;
  final VoidCallback? onClearSearch;
  final Widget? tabs;
  final Widget? leading;
  final Widget? filter;
  final Widget? sort;
  final Widget? refresh;
  final List<Widget> actions;
  final List<Widget> headerActions;
  final double extraHeaderWidth;
  final Key? titleKey;
  final Key? searchKey;

  @override
  Widget build(BuildContext context) {
    final search = searchField ??
        (searchController == null
            ? null
            : LibrarySearchField(
                fieldKey: searchKey,
                controller: searchController!,
                onChanged: onSearchChanged,
                onClear: onClearSearch,
                decoration: InputDecoration(hintText: searchHint),
              ));
    final primary = [
      DesktopIconButton(
        tooltip: '识别任务与变动记录',
        icon: Icons.assignment_outlined,
        onPressed: () => Navigator.of(context).push(
          MaterialPageRoute<void>(builder: (_) => const LibraryTasksPage()),
        ),
      ),
      if (refresh != null) refresh!,
      ...headerActions,
    ];
    final controls = [
      if (filter != null) filter!,
      if (sort != null) sort!,
      ...actions,
    ];
    final extent = DesktopControls.extent(context);
    return Padding(
      key: const ValueKey<String>('library-toolbar'),
      padding: libraryToolbarInsets(context),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LibraryToolbarHeading(
            title: title,
            titleKey: titleKey,
            icon: icon,
            count: count,
            countUnit: countUnit,
            search: search,
            trailing: Row(
                mainAxisSize: MainAxisSize.min, spacing: 4, children: primary),
            trailingWidth: primary.length * (extent + 4) + extraHeaderWidth,
          ),
          if (status case final text? when text.isNotEmpty)
            Text(text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall),
          if (tabs != null || leading != null || controls.isNotEmpty) ...[
            const SizedBox(height: 8),
            LayoutBuilder(builder: (context, constraints) {
              final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
              final sourceWidth = (156 * scale).clamp(156.0, 232.0);
              final filters =
                  Row(mainAxisSize: MainAxisSize.min, spacing: 4, children: [
                if (leading != null)
                  Flexible(
                      child: ConstrainedBox(
                          constraints: BoxConstraints(
                              maxWidth: sourceWidth, minHeight: extent),
                          child: leading!)),
                ...controls,
              ]);
              if (tabs == null) {
                return Align(alignment: Alignment.centerRight, child: filters);
              }
              if (constraints.maxWidth < 560 * scale) {
                return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      tabs!,
                      Align(alignment: Alignment.centerRight, child: filters),
                    ]);
              }
              return Row(
                  spacing: 8, children: [Expanded(child: tabs!), filters]);
            }),
          ],
          const SizedBox(height: 4),
          const Divider(height: 1, thickness: 1),
        ],
      ),
    );
  }
}

EdgeInsets libraryToolbarInsets(BuildContext context) {
  final side = DesktopControls.pageMargin(context);
  return EdgeInsets.fromLTRB(side, 12, side, 4);
}

/// 目录、网盘、分类与个人片库统一使用这一行。换行时保留输入法和焦点。
class LibraryToolbarHeading extends StatefulWidget {
  const LibraryToolbarHeading({
    super.key,
    required this.title,
    required this.trailing,
    required this.trailingWidth,
    this.titleKey,
    this.icon,
    this.count,
    this.countHint,
    this.countUnit = '部',
    this.search,
  });

  final String title;
  final Widget trailing;
  final double trailingWidth;
  final Key? titleKey;
  final IconData? icon;
  final int? count;
  final String? countHint;
  final String countUnit;
  final Widget? search;

  @override
  State<LibraryToolbarHeading> createState() => _LibraryToolbarHeadingState();
}

class _LibraryToolbarHeadingState extends State<LibraryToolbarHeading> {
  final _searchKey = GlobalKey();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final extent = DesktopControls.extent(context);
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    final search = widget.search == null
        ? null
        : KeyedSubtree(key: _searchKey, child: widget.search!);
    return LayoutBuilder(builder: (context, constraints) {
      final width = constraints.maxWidth;
      // 电视遥控器从搜索框向左应直接回侧栏，保持独占一行的焦点范围。
      final inline = !detectAppPlatform().isAndroidTv &&
          width >= widget.trailingWidth + 460 * scale;
      final searchWidth = (width * .32).clamp(232.0, 376.0);
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(spacing: 8, children: [
            Expanded(
              child: LayoutBuilder(
                  builder: (context, content) => Row(children: [
                        if (widget.icon != null &&
                            extent > 40 &&
                            content.maxWidth > 270 * scale) ...[
                          Icon(widget.icon,
                              size: 20, color: theme.colorScheme.primary),
                          const SizedBox(width: 8),
                        ],
                        Flexible(
                            child: Semantics(
                                header: true,
                                child: Text(
                                  widget.title,
                                  key: widget.titleKey,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.titleLarge?.copyWith(
                                      fontSize: 24,
                                      fontWeight: FontWeight.w600,
                                      height: 1.25),
                                ))),
                        if (widget.count != null &&
                            content.maxWidth >= 96 * scale) ...[
                          const SizedBox(width: 12),
                          ConstrainedBox(
                            constraints:
                                BoxConstraints(maxWidth: content.maxWidth * .4),
                            child: Tooltip(
                              message: widget.countHint ??
                                  '${widget.count} ${widget.countUnit}',
                              child: Text('${widget.count} ${widget.countUnit}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                      color:
                                          theme.colorScheme.onSurfaceVariant)),
                            ),
                          ),
                        ],
                      ])),
            ),
            if (inline && search != null)
              SizedBox(width: searchWidth, child: search),
            widget.trailing,
          ]),
          if (!inline && search != null) ...[const SizedBox(height: 8), search],
        ],
      );
    });
  }
}

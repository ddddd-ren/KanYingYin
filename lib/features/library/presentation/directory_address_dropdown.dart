import 'dart:async';

import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter/services.dart';
import 'package:kanyingyin/platform/app_platform_io.dart';
import 'package:kanyingyin/theme/desktop_controls.dart';

typedef DirectoryChildrenLoader = Future<List<DirectoryNavigationItem>>
    Function(String path);
typedef DirectoryChildSelected = FutureOr<void> Function(
  DirectoryNavigationItem item,
);
typedef DirectoryAddressSubmit = Future<String?> Function(String path);

class DirectoryNavigationItem {
  const DirectoryNavigationItem({
    required this.label,
    required this.path,
    this.subtitle,
  });

  final String label;
  final String path;
  final String? subtitle;
}

String normalizeDirectoryAddress(String value) {
  var normalized = value.trim();
  if (normalized.length >= 2 &&
      normalized.startsWith('"') &&
      normalized.endsWith('"')) {
    normalized = normalized.substring(1, normalized.length - 1).trim();
  }
  return normalized;
}

/// 可编辑地址框，并按需下拉当前目录的直接子文件夹。
class DirectoryAddressDropdown extends StatefulWidget {
  const DirectoryAddressDropdown({
    super.key,
    required this.currentPath,
    required this.enabled,
    required this.loadChildren,
    required this.onChildSelected,
    required this.onSubmitted,
    this.addressController,
    this.addressKey = const ValueKey<String>('directory-address'),
    this.hintText = '输入文件夹地址',
    this.savedDirectories = const [],
    this.recentDirectories = const [],
    this.breadcrumbs = const [],
    this.onBreadcrumbSelected,
    this.borderless = false,
  });

  final String currentPath;
  final bool enabled;
  final DirectoryChildrenLoader loadChildren;
  final DirectoryChildSelected onChildSelected;
  final DirectoryAddressSubmit onSubmitted;
  final TextEditingController? addressController;
  final Key addressKey;
  final String hintText;
  final List<DirectoryNavigationItem> savedDirectories;
  final List<DirectoryNavigationItem> recentDirectories;
  final List<DirectoryNavigationItem> breadcrumbs;
  final DirectoryChildSelected? onBreadcrumbSelected;
  final bool borderless;

  @override
  State<DirectoryAddressDropdown> createState() =>
      _DirectoryAddressDropdownState();
}

class _DirectoryAddressDropdownState extends State<DirectoryAddressDropdown> {
  final MenuController _menuController = MenuController();
  final FocusNode _focusNode = FocusNode();
  TextEditingController? _localController;
  TextEditingController get _controller =>
      widget.addressController ??
      (_localController ??= TextEditingController());
  List<DirectoryNavigationItem> _children = const <DirectoryNavigationItem>[];
  String? _error;
  bool _loadingChildren = false;
  bool _childrenFailed = false;
  bool _editing = false;
  bool _checkingAddress = false;
  int _operationGeneration = 0;
  int _childrenGeneration = 0;

  @override
  void initState() {
    super.initState();
    _focusNode.addListener(_focusChanged);
    _showPath(widget.currentPath);
  }

  void _focusChanged() {
    if (widget.breadcrumbs.isNotEmpty) setState(() {});
  }

  void _showPath(String path) {
    _editing = false;
    _controller.value = TextEditingValue(
      text: path,
      selection: TextSelection.collapsed(offset: path.length),
    );
  }

  @override
  void didUpdateWidget(covariant DirectoryAddressDropdown oldWidget) {
    super.didUpdateWidget(oldWidget);
    final controllerChanged =
        oldWidget.addressController != widget.addressController;
    if (oldWidget.currentPath == widget.currentPath && !controllerChanged) {
      return;
    }
    _operationGeneration++;
    _childrenGeneration++;
    if (_checkingAddress && !_editing) _focusNode.unfocus();
    // 旧地址刚验证成功时，用户可能已经在输入下一个地址。
    if (controllerChanged || !_editing || !_focusNode.hasFocus) {
      _showPath(widget.currentPath);
    }
    _error = null;
    _checkingAddress = false;
    _loadingChildren = false;
    _childrenFailed = false;
    _children = const [];
    if (_menuController.isOpen) _menuController.close();
  }

  @override
  void dispose() {
    _operationGeneration++;
    _localController?.dispose();
    _focusNode
      ..removeListener(_focusChanged)
      ..dispose();
    super.dispose();
  }

  Future<void> _toggleChildren() async {
    if (_menuController.isOpen) {
      _menuController.close();
      return;
    }
    if (!widget.enabled) return;
    final generation = ++_childrenGeneration;
    bool canShowChildren() =>
        mounted && generation == _childrenGeneration && _menuController.isOpen;
    setState(() {
      _children = const [];
      _loadingChildren = true;
      _childrenFailed = false;
      _error = null;
    });
    // 先让用户切换已添加目录或最近访问，慢盘的子目录稍后补上。
    _menuController.open();
    try {
      final children = await widget.loadChildren(widget.currentPath);
      if (!canShowChildren()) return;
      setState(() {
        _children = List<DirectoryNavigationItem>.unmodifiable(children);
        _loadingChildren = false;
      });
    } on Object {
      if (!canShowChildren()) return;
      setState(() {
        _children = const [];
        _loadingChildren = false;
        _childrenFailed = true;
      });
    }
  }

  Future<void> _selectChild(DirectoryNavigationItem item,
      {DirectoryChildSelected? select}) async {
    _menuController.close();
    final generation = ++_operationGeneration;
    setState(() {
      _showPath(widget.currentPath);
      _checkingAddress = false;
      _error = null;
    });
    try {
      await (select ?? widget.onChildSelected)(item);
    } on Object {
      if (!mounted || generation != _operationGeneration) return;
      setState(() => _error = '目录不存在或无法访问');
    }
  }

  void _editAddress(String value) {
    _operationGeneration++;
    if (_menuController.isOpen) _menuController.close();
    setState(() {
      _editing = value != widget.currentPath;
      _checkingAddress = false;
      _error = null;
    });
  }

  void _restoreAddress() {
    _operationGeneration++;
    setState(() {
      _showPath(widget.currentPath);
      _checkingAddress = false;
      _error = null;
    });
    _focusNode.unfocus();
  }

  Future<void> _submit() async {
    if (!widget.enabled) return;
    if (_menuController.isOpen) _menuController.close();
    final generation = ++_operationGeneration;
    final path = normalizeDirectoryAddress(_controller.text);
    if (path.isEmpty) {
      setState(() => _error = '请输入文件夹地址');
      return;
    }
    setState(() {
      _showPath(path);
      _checkingAddress = true;
      _error = null;
    });
    String? error;
    try {
      error = await widget.onSubmitted(path);
    } on Object {
      error = '目录不存在或无法访问';
    }
    if (!mounted || generation != _operationGeneration) return;
    setState(() {
      _error = error;
      _checkingAddress = false;
      _editing = error != null;
    });
    if (error == null) _focusNode.unfocus();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final isAndroidTv = detectAppPlatform().isAndroidTv;
    final extent = DesktopControls.extent(context);
    final showPath = widget.breadcrumbs.isNotEmpty &&
        _controller.text == widget.currentPath &&
        !_editing &&
        !_checkingAddress &&
        !_focusNode.hasFocus;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        MenuAnchor(
          controller: _menuController,
          alignmentOffset: const Offset(0, 4),
          style: const MenuStyle(
            maximumSize: WidgetStatePropertyAll<Size>(Size(360, 320)),
          ),
          menuChildren: _menuItems(context),
          builder: (context, controller, child) => Focus(
            canRequestFocus: false,
            skipTraversal: true,
            onKeyEvent: isAndroidTv ? _handleTvDirectionKeyEvent : null,
            child: CallbackShortcuts(
              bindings: <ShortcutActivator, VoidCallback>{
                const SingleActivator(LogicalKeyboardKey.escape): () {
                  if (controller.isOpen) {
                    controller.close();
                  } else {
                    _restoreAddress();
                  }
                },
              },
              child: Stack(alignment: Alignment.centerLeft, children: [
                TextField(
                  key: widget.addressKey,
                  controller: _controller,
                  focusNode: _focusNode,
                  enabled: widget.enabled,
                  selectAllOnFocus: true,
                  onChanged: _editAddress,
                  // 按 Enter 后等验证通过再移开焦点，失败时仍可按 Esc 还原。
                  onEditingComplete: _controller.clearComposing,
                  textInputAction: TextInputAction.go,
                  textAlignVertical: TextAlignVertical.center,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: showPath ? Colors.transparent : colors.onSurface,
                      ),
                  onSubmitted: (_) => _submit(),
                  decoration: InputDecoration(
                    hintText: widget.hintText,
                    contentPadding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    prefixIconConstraints:
                        BoxConstraints.tightFor(width: extent, height: extent),
                    suffixIconConstraints:
                        BoxConstraints(minWidth: extent, minHeight: extent),
                    prefixIcon: _checkingAddress
                        ? const Center(
                            child: SizedBox.square(
                            dimension: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ))
                        : _editing
                            ? null
                            : const Icon(Icons.folder_outlined, size: 18),
                    suffixIcon: Row(mainAxisSize: MainAxisSize.min, children: [
                      if (_editing)
                        DesktopIconButton(
                          tooltip: '跳转到此目录',
                          onPressed: widget.enabled ? _submit : null,
                          icon: Icons.arrow_forward_rounded,
                        ),
                      DesktopIconButton(
                        tooltip: widget.savedDirectories.isEmpty &&
                                widget.recentDirectories.isEmpty
                            ? '展开子文件夹'
                            : '选择目录与子文件夹',
                        onPressed: widget.enabled ? _toggleChildren : null,
                        active: controller.isOpen,
                        icon: controller.isOpen
                            ? Icons.arrow_drop_up_rounded
                            : Icons.arrow_drop_down_rounded,
                      ),
                    ]),
                    isDense: true,
                    filled: !widget.borderless,
                    fillColor: colors.surfaceContainerLow,
                    border: widget.borderless
                        ? InputBorder.none
                        : OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8),
                            borderSide: BorderSide.none,
                          ),
                    enabledBorder: widget.borderless
                        ? InputBorder.none
                        : OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8),
                            borderSide: BorderSide.none,
                          ),
                  ),
                ),
                if (showPath)
                  Positioned(
                    left: extent,
                    right: extent,
                    child: _breadcrumbs(context, colors),
                  ),
              ]),
            ),
          ),
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(top: 3, left: 4),
            child: Text(
              _error!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: colors.error,
                  ),
            ),
          ),
      ],
    );
  }

  Widget _breadcrumbs(BuildContext context, ColorScheme colors) =>
      LayoutBuilder(builder: (context, constraints) {
        final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
        final count = (constraints.maxWidth / (90 * scale)).floor().clamp(1, 5);
        final items = widget.breadcrumbs;
        final start = items.length > count ? items.length - count : 0;
        return Row(children: [
          for (var i = start; i < items.length; i++) ...[
            if (i > start)
              Icon(Icons.chevron_right_rounded,
                  size: 16, color: colors.onSurfaceVariant),
            Flexible(
              child: Tooltip(
                message: items[i].path,
                child: TextButton(
                  style: DesktopControls.buttonStyle(context).copyWith(
                    padding: const WidgetStatePropertyAll(
                        EdgeInsets.symmetric(horizontal: 4)),
                  ),
                  onPressed: !widget.enabled
                      ? null
                      : i == items.length - 1
                          ? () => _focusNode.requestFocus()
                          : () => _selectChild(items[i],
                              select: widget.onBreadcrumbSelected),
                  child: Text(items[i].label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontWeight: i == items.length - 1
                            ? FontWeight.w600
                            : FontWeight.w400,
                        color: i == items.length - 1
                            ? colors.onSurface
                            : colors.onSurfaceVariant,
                      )),
                ),
              ),
            ),
          ],
        ]);
      });

  KeyEventResult _handleTvDirectionKeyEvent(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final direction = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowLeft => TraversalDirection.left,
      LogicalKeyboardKey.arrowRight => TraversalDirection.right,
      LogicalKeyboardKey.arrowUp => TraversalDirection.up,
      LogicalKeyboardKey.arrowDown => TraversalDirection.down,
      _ => null,
    };
    if (direction == null) return KeyEventResult.ignored;
    final moved =
        FocusManager.instance.primaryFocus?.focusInDirection(direction) ??
            false;
    return moved ? KeyEventResult.handled : KeyEventResult.ignored;
  }

  List<Widget> _menuItems(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return <Widget>[
      if (widget.savedDirectories.isNotEmpty) ...[
        const MenuItemButton(onPressed: null, child: Text('已添加目录')),
        for (final item in widget.savedDirectories)
          _directoryItem(context, colors, item),
        const Divider(height: 8),
      ],
      if (widget.recentDirectories.isNotEmpty) ...[
        const MenuItemButton(onPressed: null, child: Text('最近访问')),
        for (final item in widget.recentDirectories)
          _directoryItem(context, colors, item),
        const Divider(height: 8),
      ],
      if (widget.savedDirectories.isNotEmpty ||
          widget.recentDirectories.isNotEmpty)
        const MenuItemButton(onPressed: null, child: Text('当前目录的子文件夹')),
      if (_loadingChildren)
        const MenuItemButton(onPressed: null, child: Text('正在读取子文件夹…'))
      else if (_childrenFailed)
        const MenuItemButton(onPressed: null, child: Text('目录不存在或无法访问'))
      else if (_children.isEmpty)
        const MenuItemButton(onPressed: null, child: Text('没有子文件夹')),
      for (final item in _children) _directoryItem(context, colors, item),
    ];
  }

  Widget _directoryItem(BuildContext context, ColorScheme colors,
          DirectoryNavigationItem item) =>
      MenuItemButton(
        onPressed: () => _selectChild(item),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 180, maxWidth: 320),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(item.label, maxLines: 1, overflow: TextOverflow.ellipsis),
              if (item.subtitle case final subtitle?)
                Text(subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context)
                        .textTheme
                        .labelSmall
                        ?.copyWith(color: colors.outline)),
            ],
          ),
        ),
      );
}

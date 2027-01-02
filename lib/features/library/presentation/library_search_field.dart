import 'dart:async';

import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:kanyingyin/theme/desktop_controls.dart';

/// 媒体库的本地筛选框。输入草稿只更新本控件，提交后再刷新作品列表。
class LibrarySearchField extends StatefulWidget {
  const LibrarySearchField({
    super.key,
    required this.controller,
    required this.decoration,
    required this.onChanged,
    required this.onClear,
    this.fieldKey,
  });

  final TextEditingController controller;
  final InputDecoration decoration;
  final ValueChanged<String>? onChanged;
  final VoidCallback? onClear;
  final Key? fieldKey;

  @override
  State<LibrarySearchField> createState() => _LibrarySearchFieldState();
}

class _LibrarySearchFieldState extends State<LibrarySearchField> {
  static final _shortEnglish = RegExp(r'^[a-zA-Z]{1,2}$');
  Timer? _debounce;
  late TextEditingValue _previous;

  @override
  void initState() {
    super.initState();
    _listen();
  }

  void _listen() {
    _previous = widget.controller.value;
    widget.controller.addListener(_editingChanged);
  }

  @override
  void didUpdateWidget(LibrarySearchField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      _debounce?.cancel();
      oldWidget.controller.removeListener(_editingChanged);
      _listen();
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    widget.controller.removeListener(_editingChanged);
    super.dispose();
  }

  bool _composing(TextEditingValue value) =>
      value.isComposingRangeValid && !value.composing.isCollapsed;

  void _editingChanged() {
    final previous = _previous;
    final current = _previous = widget.controller.value;
    if (previous.text.isEmpty != current.text.isEmpty) setState(() {});
    if (previous.text != current.text || _composing(current)) {
      // 切换目录、清空输入等程序修改不会触发 TextField.onChanged。
      _debounce?.cancel();
    } else if (_composing(previous)) {
      // 有些输入法上屏时只结束组合，文本本身没有变化。
      _changed(current.text);
    }
  }

  void _changed(String text) {
    _debounce?.cancel();
    if (_composing(widget.controller.value)) return;
    final keyword = text.trim();
    if (keyword.isEmpty) {
      widget.onChanged?.call('');
    } else if (!_shortEnglish.hasMatch(keyword)) {
      _debounce = Timer(const Duration(milliseconds: 280), () {
        widget.onChanged?.call(text);
      });
    }
  }

  void _submit(String text) {
    _debounce?.cancel();
    if (!_composing(widget.controller.value)) {
      widget.onChanged?.call(text.trim().isEmpty ? '' : text);
    }
  }

  @override
  Widget build(BuildContext context) {
    final extent = DesktopControls.extent(context);
    final iconBox = BoxConstraints.tightFor(width: extent, height: extent);
    return TextField(
      key: widget.fieldKey,
      controller: widget.controller,
      onChanged: _changed,
      onSubmitted: _submit,
      textInputAction: TextInputAction.search,
      style: Theme.of(context).textTheme.bodyMedium,
      textAlignVertical: TextAlignVertical.center,
      decoration: widget.decoration.copyWith(
        isDense: true,
        prefixIcon:
            widget.decoration.prefixIcon ?? const Icon(Icons.search, size: 20),
        prefixIconConstraints: iconBox,
        suffixIconConstraints: iconBox,
        contentPadding: const EdgeInsets.symmetric(vertical: 6, horizontal: 12),
        suffixIcon: widget.controller.text.isEmpty || widget.onClear == null
            ? null
            : DesktopIconButton(
                tooltip: '清空搜索',
                icon: Icons.close,
                onPressed: widget.onClear,
              ),
      ),
    );
  }
}

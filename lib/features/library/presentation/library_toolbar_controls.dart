import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:kanyingyin/theme/desktop_controls.dart';
import 'package:kanyingyin/utils/constants.dart';

/// 菜单打开期间保留触发键的选中底色，关闭后仍可用键盘接着操作。
class LibraryMenuButton<T> extends StatefulWidget {
  const LibraryMenuButton({
    super.key,
    this.menuKey,
    required this.tooltip,
    required this.icon,
    required this.itemBuilder,
    required this.onSelected,
    this.enabled = true,
    this.active = false,
    this.label,
    this.constraints,
  });

  final Key? menuKey;
  final String tooltip;
  final Widget icon;
  final PopupMenuItemBuilder<T> itemBuilder;
  final PopupMenuItemSelected<T> onSelected;
  final bool enabled;
  final bool active;
  final String? label;
  final BoxConstraints? constraints;

  @override
  State<LibraryMenuButton<T>> createState() => _LibraryMenuButtonState<T>();
}

class _LibraryMenuButtonState<T> extends State<LibraryMenuButton<T>> {
  final _anchor = FocusNode(skipTraversal: true, canRequestFocus: false);
  bool _open = false;
  bool _focused = false;

  @override
  void dispose() {
    _anchor.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final active = _open || widget.active;
    final label = widget.label;
    final colors = Theme.of(context).colorScheme;
    final color = !widget.enabled
        ? Theme.of(context).disabledColor
        : active
            ? colors.primary
            : colors.onSurface;
    return Focus(
      focusNode: _anchor,
      onFocusChange: (focused) => setState(() => _focused = focused),
      child: PopupMenuButton<T>(
        key: widget.menuKey,
        tooltip: widget.tooltip,
        enabled: widget.enabled,
        itemBuilder: widget.itemBuilder,
        constraints: widget.constraints,
        popUpAnimationStyle: AppMotion.menuAnimation(context),
        position: PopupMenuPosition.under,
        offset: const Offset(0, 4),
        padding: EdgeInsets.zero,
        borderRadius: DesktopControls.radius,
        style: DesktopControls.iconStyle(context, active: active),
        onOpened: () => setState(() => _open = true),
        onCanceled: () {
          setState(() => _open = false);
          if (widget.enabled) {
            _anchor.traversalDescendants.firstOrNull?.requestFocus();
          }
        },
        onSelected: (value) {
          setState(() => _open = false);
          widget.onSelected(value);
        },
        icon: label == null ? widget.icon : null,
        child: label == null
            ? null
            : AnimatedContainer(
                duration: AppMotion.duration(context, AppMotion.hover),
                constraints:
                    BoxConstraints(minHeight: DesktopControls.extent(context)),
                decoration: BoxDecoration(
                  borderRadius: DesktopControls.radius,
                  color: active && widget.enabled
                      ? colors.primary.withValues(alpha: .16)
                      : Colors.transparent,
                  border: Border.all(
                    color: _focused && widget.enabled
                        ? colors.primary
                        : Colors.transparent,
                    width: 2,
                  ),
                ),
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  IconTheme.merge(
                    data: IconThemeData(size: 18, color: color),
                    child: widget.icon,
                  ),
                  const SizedBox(width: 6),
                  Text(label,
                      style: Theme.of(context)
                          .textTheme
                          .labelLarge
                          ?.copyWith(color: color)),
                  Icon(Icons.expand_more_rounded, color: color, size: 16),
                ]),
              ),
      ),
    );
  }
}

/// 保留 ChoiceChip 原有的键盘导航和选中语义，文字与下划线独立切换。
class LibraryChoiceTab extends StatelessWidget {
  const LibraryChoiceTab({
    super.key,
    this.chipKey,
    required this.label,
    required this.selected,
    required this.onPressed,
    this.compact = false,
  });

  final Key? chipKey;
  final String label;
  final bool selected;
  final VoidCallback? onPressed;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final duration = AppMotion.duration(context, AppMotion.change);
    final transition = AnimationStyle(
      duration: duration,
      reverseDuration: duration,
    );
    final chip = ChoiceChip(
      key: chipKey,
      selected: selected,
      onSelected: onPressed == null ? null : (_) => onPressed!(),
      showCheckmark: false,
      pressElevation: 0,
      chipAnimationStyle: ChipAnimationStyle(
        selectAnimation: transition,
        enableAnimation: transition,
      ),
      visualDensity: VisualDensity.standard,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      shape: const RoundedRectangleBorder(borderRadius: DesktopControls.radius),
      color: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.disabled)) return Colors.transparent;
        return states.contains(WidgetState.hovered) ||
                states.contains(WidgetState.focused)
            ? colors.onSurface.withValues(alpha: .08)
            : Colors.transparent;
      }),
      side: WidgetStateBorderSide.resolveWith((states) => BorderSide(
            color: states.contains(WidgetState.focused)
                ? colors.primary
                : Colors.transparent,
            width: 2,
          )),
      padding: EdgeInsets.zero,
      labelPadding: EdgeInsets.symmetric(horizontal: compact ? 6 : 10),
      label: AnimatedContainer(
        duration: duration,
        curve: AppMotion.curve,
        constraints: BoxConstraints(minHeight: DesktopControls.extent(context)),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              color: selected ? colors.primary : Colors.transparent,
              width: 2,
            ),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            AnimatedDefaultTextStyle(
              duration: duration,
              style: (compact
                      ? theme.textTheme.labelLarge
                      : theme.textTheme.titleMedium)!
                  .copyWith(
                fontWeight: FontWeight.w600,
                color: onPressed == null
                    ? theme.disabledColor
                    : selected
                        ? colors.onSurface
                        : colors.onSurfaceVariant,
              ),
              child: Text(label),
            ),
          ],
        ),
      ),
    );
    // ChoiceChip 自带的 Material 会用画布色铺底，让未选中的标签看起来像按钮。
    return Theme(
      data: theme.copyWith(canvasColor: Colors.transparent),
      child: chip,
    );
  }
}

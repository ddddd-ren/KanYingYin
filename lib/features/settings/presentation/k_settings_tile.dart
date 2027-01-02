import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:kanyingyin/features/settings/presentation/settings_motion.dart';
import 'package:kanyingyin/features/settings/presentation/tv_settings_focus_surface.dart';

enum _KSettingsTileKind { plain, navigation, toggle, radio }

/// 设置项迁移适配器，让现有页面只替换表现层而不改动业务回调。
class KSettingsTile<T> extends StatelessWidget {
  const KSettingsTile({
    super.key,
    required this.title,
    this.description,
    this.leading,
    this.trailing,
  })  : _kind = _KSettingsTileKind.plain,
        value = null,
        enabled = true,
        onPressed = null,
        initialValue = null,
        onToggle = null,
        radioValue = null,
        groupValue = null,
        onChanged = null;

  const KSettingsTile.navigation({
    super.key,
    required this.title,
    this.description,
    this.leading,
    this.value,
    this.enabled = true,
    this.onPressed,
  })  : _kind = _KSettingsTileKind.navigation,
        trailing = null,
        initialValue = null,
        onToggle = null,
        radioValue = null,
        groupValue = null,
        onChanged = null;

  const KSettingsTile.switchTile({
    super.key,
    required this.title,
    this.description,
    this.leading,
    required this.initialValue,
    this.enabled = true,
    required this.onToggle,
  })  : _kind = _KSettingsTileKind.toggle,
        value = null,
        trailing = null,
        onPressed = null,
        radioValue = null,
        groupValue = null,
        onChanged = null;

  const KSettingsTile.radioTile({
    super.key,
    required this.title,
    this.description,
    this.leading,
    required this.radioValue,
    required this.groupValue,
    this.enabled = true,
    required this.onChanged,
  })  : _kind = _KSettingsTileKind.radio,
        value = null,
        trailing = null,
        onPressed = null,
        initialValue = null,
        onToggle = null;

  final _KSettingsTileKind _kind;
  final Widget title;
  final Widget? description;
  final Widget? leading;
  final Widget? trailing;
  final Widget? value;
  final bool enabled;
  final ValueChanged<BuildContext>? onPressed;
  final bool? initialValue;
  final ValueChanged<bool?>? onToggle;
  final T? radioValue;
  final T? groupValue;
  final ValueChanged<T?>? onChanged;

  @override
  Widget build(BuildContext context) {
    final radioChanged = onChanged;
    return switch (_kind) {
      _KSettingsTileKind.plain => _SettingsTileContent(
          title: title,
          description: description,
          leading: leading,
          trailing: trailing,
          enabled: true,
        ),
      _KSettingsTileKind.navigation when onPressed == null =>
        _SettingsTileContent(
          title: title,
          description: description,
          leading: leading,
          trailing: value,
          enabled: enabled,
        ),
      _KSettingsTileKind.navigation => KSettingsNavigationTile(
          title: title,
          description: description,
          leading: leading,
          value: value,
          enabled: enabled,
          onPressed: () => onPressed!(context),
        ),
      _KSettingsTileKind.toggle => KSettingsSwitchTile(
          title: title,
          description: description,
          leading: leading,
          value: initialValue!,
          enabled: enabled,
          onChanged: (nextValue) => onToggle!(nextValue),
        ),
      _KSettingsTileKind.radio => KSettingsRadioTile<T>(
          title: title,
          description: description,
          leading: leading,
          value: radioValue as T,
          groupValue: groupValue,
          enabled: enabled && radioChanged != null,
          onChanged: radioChanged ?? (_) {},
        ),
    };
  }
}

class KSettingsNavigationTile extends StatelessWidget {
  const KSettingsNavigationTile({
    super.key,
    required this.title,
    this.description,
    this.leading,
    this.value,
    this.enabled = true,
    required this.onPressed,
  });

  final Widget title;
  final Widget? description;
  final Widget? leading;
  final Widget? value;
  final bool enabled;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return MergeSemantics(
      child: Semantics(
        container: true,
        button: true,
        enabled: enabled,
        onTap: enabled ? onPressed : null,
        child: _InteractiveSettingsTile(
          enabled: enabled,
          onPressed: onPressed,
          child: _SettingsTileContent(
            title: title,
            description: description,
            leading: leading,
            enabled: enabled,
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (value != null) ...[
                  Flexible(child: value!),
                  const SizedBox(width: 8),
                ],
                ExcludeSemantics(
                  child: Icon(
                    Icons.chevron_right_rounded,
                    size: 20,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class KSettingsSwitchTile extends StatelessWidget {
  const KSettingsSwitchTile({
    super.key,
    required this.title,
    this.description,
    this.leading,
    required this.value,
    this.enabled = true,
    required this.onChanged,
  });

  final Widget title;
  final Widget? description;
  final Widget? leading;
  final bool value;
  final bool enabled;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    void toggle() => onChanged(!value);
    final scheme = Theme.of(context).colorScheme;
    final highContrast = MediaQuery.highContrastOf(context);
    return MergeSemantics(
      child: Semantics(
        container: true,
        enabled: enabled,
        toggled: value,
        onTap: enabled ? toggle : null,
        child: _InteractiveSettingsTile(
          enabled: enabled,
          onPressed: toggle,
          child: _SettingsTileContent(
            title: title,
            description: description,
            leading: leading,
            enabled: enabled,
            trailing: ExcludeSemantics(
              child: ExcludeFocus(
                child: Switch(
                  value: value,
                  activeTrackColor: scheme.primary,
                  activeThumbColor: scheme.onPrimary,
                  inactiveTrackColor: highContrast
                      ? scheme.outline
                      : scheme.brightness == Brightness.dark
                          ? const Color(0xFF515D6B)
                          : const Color(0xFFC4CCD6),
                  inactiveThumbColor: Colors.white,
                  trackOutlineColor: highContrast
                      ? null
                      : const WidgetStatePropertyAll(Colors.transparent),
                  onChanged: enabled ? onChanged : null,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class KSettingsRadioTile<T> extends StatelessWidget {
  const KSettingsRadioTile({
    super.key,
    required this.title,
    this.description,
    this.leading,
    required this.value,
    required this.groupValue,
    this.enabled = true,
    required this.onChanged,
  });

  final Widget title;
  final Widget? description;
  final Widget? leading;
  final T value;
  final T? groupValue;
  final bool enabled;
  final ValueChanged<T?> onChanged;

  @override
  Widget build(BuildContext context) {
    final selected = value == groupValue;
    void select() => onChanged(value);
    return MergeSemantics(
      child: Semantics(
        container: true,
        inMutuallyExclusiveGroup: true,
        checked: selected,
        enabled: enabled,
        onTap: enabled ? select : null,
        child: _InteractiveSettingsTile(
          enabled: enabled,
          selected: selected,
          onPressed: select,
          child: _SettingsTileContent(
            title: title,
            description: description,
            leading: leading,
            enabled: enabled,
            trailing: ExcludeSemantics(
              child: RadioGroup<T>(
                groupValue: groupValue,
                onChanged: onChanged,
                child: Radio<T>(
                  value: value,
                  enabled: enabled,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class KSettingsStatusBadge extends StatelessWidget {
  const KSettingsStatusBadge(this.label, {super.key});

  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: scheme.primaryContainer.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
        child: Text(
          label,
          style: Theme.of(context).textTheme.labelSmall?.copyWith(
                color: scheme.onPrimaryContainer,
                fontWeight: FontWeight.w700,
              ),
        ),
      ),
    );
  }
}

class _InteractiveSettingsTile extends StatefulWidget {
  const _InteractiveSettingsTile({
    required this.enabled,
    required this.onPressed,
    required this.child,
    this.selected = false,
  });

  final bool enabled;
  final VoidCallback onPressed;
  final Widget child;
  final bool selected;

  @override
  State<_InteractiveSettingsTile> createState() =>
      _InteractiveSettingsTileState();
}

class _InteractiveSettingsTileState extends State<_InteractiveSettingsTile> {
  bool _hovered = false;
  bool _pressed = false;
  bool _focused = false;

  @override
  void didUpdateWidget(_InteractiveSettingsTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled) _pressed = _hovered = _focused = false;
  }

  void _setHovered(bool value) {
    if (_hovered == value) return;
    setState(() => _hovered = value);
  }

  void _setPressed(bool value) {
    if (_pressed == value) return;
    setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tint = widget.selected ? scheme.primary : scheme.onSurface;
    final alpha = _pressed
        ? 0.12
        : _hovered
            ? (widget.selected ? 0.14 : 0.055)
            : widget.selected
                ? 0.09
                : 0.0;
    return TvSettingsFocusSurface(
      enabled: widget.enabled,
      onPressed: widget.onPressed,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: widget.enabled ? widget.onPressed : null,
          onHover: widget.enabled ? _setHovered : null,
          onHighlightChanged: widget.enabled ? _setPressed : null,
          onFocusChange: (value) => setState(() => _focused = value),
          overlayColor: const WidgetStatePropertyAll(Colors.transparent),
          splashFactory: NoSplash.splashFactory,
          child: AnimatedContainer(
            duration: SettingsMotion.duration(
              context,
              _pressed
                  ? SettingsMotion.pressDuration
                  : SettingsMotion.hoverDuration,
            ),
            curve: SettingsMotion.hoverCurve,
            color: tint.withValues(alpha: alpha),
            foregroundDecoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                width: 2,
                color: _focused && widget.enabled
                    ? scheme.primary
                    : Colors.transparent,
              ),
            ),
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

class _SettingsTileContent extends StatelessWidget {
  const _SettingsTileContent({
    required this.title,
    required this.description,
    required this.leading,
    required this.trailing,
    required this.enabled,
  });

  final Widget title;
  final Widget? description;
  final Widget? leading;
  final Widget? trailing;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final opacity = enabled ? 1.0 : 0.55;
    return Opacity(
      opacity: opacity,
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: description == null ? 56 : 68),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: LayoutBuilder(builder: (context, constraints) {
            return Row(
              children: [
                if (leading != null) ...[
                  SizedBox.square(
                    dimension: 24,
                    child: IconTheme.merge(
                      data: IconThemeData(
                        size: 20,
                        color: scheme.onSurfaceVariant,
                      ),
                      child: Center(child: leading!),
                    ),
                  ),
                  const SizedBox(width: 16),
                ],
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      DefaultTextStyle.merge(
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: scheme.onSurface,
                          fontSize: 14,
                          fontWeight: FontWeight.w500,
                          height: 1.4,
                        ),
                        child: title,
                      ),
                      if (description != null) ...[
                        const SizedBox(height: 3),
                        DefaultTextStyle.merge(
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                            fontSize: 13,
                            height: 1.4,
                          ),
                          child: description!,
                        ),
                      ],
                    ],
                  ),
                ),
                if (trailing != null) ...[
                  const SizedBox(width: 12),
                  ConstrainedBox(
                    constraints:
                        BoxConstraints(maxWidth: constraints.maxWidth * 0.44),
                    child: DefaultTextStyle.merge(
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                      textAlign: TextAlign.end,
                      child: trailing!,
                    ),
                  ),
                ],
              ],
            );
          }),
        ),
      ),
    );
  }
}

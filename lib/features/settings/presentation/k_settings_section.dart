import 'package:flutter/material.dart'; // ignore: deprecated_member_use

/// 设置项语义分区。
class KSettingsSection extends StatelessWidget {
  const KSettingsSection({
    super.key,
    this.title,
    this.description,
    this.bottomInfo,
    required this.tiles,
  });

  final Widget? title;
  final Widget? description;
  final Widget? bottomInfo;
  final List<Widget> tiles;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (title != null || description != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (title != null)
                  DefaultTextStyle.merge(
                    style: theme.textTheme.titleMedium?.copyWith(
                      color: scheme.onSurface,
                      fontWeight: FontWeight.w600,
                      fontSize: 16,
                    ),
                    child: title!,
                  ),
                if (description != null) ...[
                  const SizedBox(height: 4),
                  DefaultTextStyle.merge(
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                      fontSize: 13,
                      height: 1.45,
                    ),
                    child: description!,
                  ),
                ],
              ],
            ),
          ),
        Material(
          color: theme.brightness == Brightness.dark
              ? scheme.surface
              : scheme.surfaceContainerLowest,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(
                color: scheme.outlineVariant.withValues(alpha: 0.38)),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var index = 0; index < tiles.length; index++) ...[
                tiles[index],
                if (index != tiles.length - 1)
                  Divider(
                    height: 1,
                    thickness: 1,
                    indent: 16,
                    endIndent: 16,
                    color: scheme.outlineVariant.withValues(alpha: 0.38),
                  ),
              ],
            ],
          ),
        ),
        if (bottomInfo != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: DefaultTextStyle.merge(
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
              child: bottomInfo!,
            ),
          ),
      ],
    );
  }
}

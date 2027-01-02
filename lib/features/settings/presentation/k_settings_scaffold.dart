import 'package:flutter/material.dart'; // ignore: deprecated_member_use

/// 设置子页统一框架，负责标题栏、内容宽度与入场衔接。
class KSettingsScaffold extends StatelessWidget {
  const KSettingsScaffold({
    super.key,
    required this.title,
    this.description,
    required this.body,
    this.maxWidth = 920,
    this.actions,
  });

  final String title;
  final String? description;
  final Widget body;
  final double maxWidth;
  final List<Widget>? actions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: PreferredSize(
        preferredSize: const Size.fromHeight(kToolbarHeight),
        child: Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxWidth),
            child: AppBar(
              title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
              titleSpacing: Navigator.canPop(context) ? 8 : 24,
              titleTextStyle: theme.textTheme.headlineSmall?.copyWith(
                color: theme.colorScheme.onSurface,
                fontWeight: FontWeight.w600,
              ),
              centerTitle: false,
              actions: actions,
              backgroundColor: theme.scaffoldBackgroundColor,
              surfaceTintColor: Colors.transparent,
              shadowColor: Colors.transparent,
              scrolledUnderElevation: 0,
            ),
          ),
        ),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (description != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 8, 24, 8),
                  child: Text(
                    description!,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                  ),
                ),
              Expanded(
                child: body is KSettingsList
                    ? body
                    : Material(
                        key: const ValueKey<String>('settings-page-surface'),
                        color: theme.brightness == Brightness.dark
                            ? theme.colorScheme.surface
                            : theme.colorScheme.surfaceContainerLowest,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                          side: BorderSide(
                            color: theme.colorScheme.outlineVariant
                                .withValues(alpha: 0.38),
                          ),
                        ),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(13),
                          child: body,
                        ),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 设置页统一滚动容器。
class KSettingsList extends StatelessWidget {
  const KSettingsList({
    super.key,
    required this.sections,
    this.maxWidth = 920,
    this.padding = const EdgeInsets.fromLTRB(24, 16, 24, 32),
  });

  final List<Widget> sections;
  final double maxWidth;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: ListView.separated(
          padding: padding,
          itemCount: sections.length,
          separatorBuilder: (_, __) => const SizedBox(height: 24),
          itemBuilder: (_, index) => sections[index],
        ),
      ),
    );
  }
}

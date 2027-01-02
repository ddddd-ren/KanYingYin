import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter/services.dart';
import 'package:kanyingyin/bean/widget/glass_surface.dart';
import 'package:kanyingyin/features/tv/presentation/tv_focus_surface.dart';
import 'package:kanyingyin/pages/navigation/navigation_config.dart';
import 'package:kanyingyin/platform/app_platform.dart';
import 'package:kanyingyin/platform/app_platform_io.dart';
import 'package:kanyingyin/theme/desktop_controls.dart';
import 'package:kanyingyin/utils/constants.dart';

const double compactNavigationBreakpoint = 640;
const double expandedSidebarBreakpoint = 960;

typedef NavigationWrapper = Widget Function(Widget child);

// 只改变侧栏的展示顺序，路由和启动页始终使用原始索引。
const _sidebarGroups = [
  ['/my-library', '/history'],
  ['/movies', '/tv-series', '/anime', '/variety'],
  ['/local', '/cloud', '/resource-search'],
];

List<int> _sidebarOrder(List<NavigationDestinationConfig> destinations) {
  final remaining = {
    for (final (index, item) in destinations.indexed)
      if (item.path != '/my') item.path: index,
  };
  return [
    for (final group in _sidebarGroups)
      for (final path in group)
        if (remaining.remove(path) case final index?) index,
    ...remaining.values,
  ];
}

/// 按窗口宽度切换桌面侧栏、紧凑侧栏和底部导航。
class AdaptiveNavigationShell extends StatelessWidget {
  const AdaptiveNavigationShell({
    super.key,
    required this.selectedIndex,
    required this.destinations,
    required this.onDestinationSelected,
    required this.content,
    this.topBar,
    this.navigationHidden = false,
    this.navigationWrapper,
    this.onThemeModeChanged,
    this.capabilities,
  });

  final int selectedIndex;
  final List<NavigationDestinationConfig> destinations;
  final ValueChanged<int> onDestinationSelected;
  final Widget content;
  final Widget? topBar;
  final bool navigationHidden;
  final NavigationWrapper? navigationWrapper;
  final ValueChanged<ThemeMode>? onThemeModeChanged;
  final AppPlatformCapabilities? capabilities;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final platform = capabilities ?? detectAppPlatform();
        final sidebarVisible = !navigationHidden &&
            (platform.isAndroidTv ||
                constraints.maxWidth >= compactNavigationBreakpoint);
        final myLibraryIndex =
            destinations.indexWhere((item) => item.path == '/my-library');
        return LibraryNavigationScope(
          sidebarVisible: sidebarVisible,
          openMyLibrary: myLibraryIndex < 0
              ? null
              : () => onDestinationSelected(myLibraryIndex),
          child: navigationHidden
              ? _contentOnly(context)
              : sidebarVisible
                  ? _desktopLayout(context,
                      expanded: platform.isAndroidTv ||
                          constraints.maxWidth >= expandedSidebarBreakpoint,
                      isAndroidTv: platform.isAndroidTv)
                  : _bottomLayout(context),
        );
      },
    );
  }

  Widget _contentOnly(BuildContext context) {
    return Scaffold(
      backgroundColor: Theme.of(context).colorScheme.surfaceContainerLowest,
      body: Column(
        children: [
          if (topBar != null) topBar!,
          Expanded(
            child: FocusTraversalGroup(
              key: const ValueKey<String>('tv-content-focus-group'),
              child: content,
            ),
          ),
        ],
      ),
    );
  }

  Widget _bottomLayout(BuildContext context) {
    final navigationColor = Theme.of(context).colorScheme.surfaceContainerLow;
    final visibleDestinations = <({
      int globalIndex,
      NavigationDestinationConfig destination,
    })>[
      for (var index = 0; index < destinations.length; index++)
        if (destinations[index].showInBottomNavigation)
          (globalIndex: index, destination: destinations[index]),
    ];
    final categoryDestinations = <({
      int globalIndex,
      NavigationDestinationConfig destination,
    })>[
      for (var index = 0; index < destinations.length; index++)
        if (!destinations[index].showInBottomNavigation &&
            destinations[index].path != '/my-library')
          (globalIndex: index, destination: destinations[index]),
    ];
    final selectedCoreIndex = visibleDestinations.indexWhere(
      (item) => item.globalIndex == selectedIndex,
    );
    final categorySelected = categoryDestinations.any(
      (item) => item.globalIndex == selectedIndex,
    );
    final selectedBottomIndex = categorySelected
        ? 0
        : selectedCoreIndex < 0
            ? 1
            : selectedCoreIndex + 1;
    return Scaffold(
      backgroundColor: Theme.of(context).colorScheme.surface,
      body: SafeArea(
        key: const ValueKey<String>('mobile-safe-content'),
        bottom: false,
        child: Column(
          children: [
            if (topBar != null) topBar!,
            Expanded(
              child: FocusTraversalGroup(
                key: const ValueKey<String>('tv-content-focus-group'),
                child: content,
              ),
            ),
          ],
        ),
      ),
      bottomNavigationBar: FocusTraversalGroup(
        key: const ValueKey<String>('tv-navigation-focus-group'),
        child: GlassSurface(
          key: const ValueKey<String>('compact-bottom-navigation-surface'),
          borderRadius: BorderRadius.zero,
          blurSigma: 18,
          color: navigationColor.withValues(alpha: 0.78),
          border: Border(
            top: BorderSide(
              color: Theme.of(context)
                  .colorScheme
                  .outlineVariant
                  .withValues(alpha: 0.32),
            ),
          ),
          child: SafeArea(
            key: const ValueKey<String>('compact-bottom-navigation-safe-area'),
            top: false,
            child: NavigationBar(
              key: const ValueKey<String>('compact-bottom-navigation'),
              backgroundColor: Colors.transparent,
              surfaceTintColor: Colors.transparent,
              selectedIndex: selectedBottomIndex,
              onDestinationSelected: (index) async {
                if (index == 0) {
                  final previousFocus = FocusManager.instance.primaryFocus;
                  final selected = await _showCategorySelector(
                    context,
                    categoryDestinations,
                  );
                  if (selected != null) onDestinationSelected(selected);
                  if (previousFocus?.canRequestFocus == true) {
                    previousFocus!.requestFocus();
                  }
                  return;
                }
                onDestinationSelected(
                  visibleDestinations[index - 1].globalIndex,
                );
              },
              destinations: [
                const NavigationDestination(
                  selectedIcon: Icon(Icons.category_rounded),
                  icon: Icon(Icons.category_outlined),
                  label: '分类',
                ),
                for (final item in visibleDestinations)
                  NavigationDestination(
                    selectedIcon: Icon(item.destination.selectedIcon),
                    icon: Icon(item.destination.icon),
                    label: item.destination.label,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<int?> _showCategorySelector(
    BuildContext context,
    List<
            ({
              int globalIndex,
              NavigationDestinationConfig destination,
            })>
        categories,
  ) {
    return showModalBottomSheet<int>(
      context: context,
      builder: (context) => FocusTraversalGroup(
        key: const ValueKey<String>('tv-category-focus-group'),
        child: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var index = 0; index < categories.length; index++)
                  Focus(
                    autofocus: index == 0,
                    child: ListTile(
                      leading: Icon(
                        selectedIndex == categories[index].globalIndex
                            ? categories[index].destination.selectedIcon
                            : categories[index].destination.icon,
                      ),
                      title: Text(categories[index].destination.label),
                      trailing: selectedIndex == categories[index].globalIndex
                          ? const Icon(Icons.check)
                          : null,
                      onTap: () => Navigator.of(context)
                          .pop(categories[index].globalIndex),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _desktopLayout(
    BuildContext context, {
    required bool expanded,
    required bool isAndroidTv,
  }) {
    final colors = Theme.of(context).colorScheme;
    final settingsIndex = destinations.indexWhere((item) => item.path == '/my');
    final order = isAndroidTv
        ? [
            for (final i in destinations.asMap().keys)
              if (i != settingsIndex) i
          ]
        : _sidebarOrder(destinations);
    final selectedPrimaryIndex = order.indexOf(selectedIndex);
    final navigation = expanded
        ? _ExpandedSidebar(
            key: const ValueKey<String>('desktop-sidebar-expanded'),
            selectedIndex: selectedIndex,
            destinations: destinations,
            order: order,
            settingsIndex: settingsIndex,
            grouped: !isAndroidTv,
            onDestinationSelected: onDestinationSelected,
            onThemeModeChanged: onThemeModeChanged,
          )
        : _CompactSidebar(
            key: const ValueKey<String>('desktop-sidebar-compact'),
            selectedIndex:
                selectedPrimaryIndex < 0 ? null : selectedPrimaryIndex,
            destinations: [for (final index in order) destinations[index]],
            onDestinationSelected: (index) =>
                onDestinationSelected(order[index]),
            onSettingsPressed: settingsIndex < 0
                ? null
                : () => onDestinationSelected(settingsIndex),
            onThemeModeChanged: onThemeModeChanged,
          );
    final wrappedNavigation = navigationWrapper?.call(navigation) ?? navigation;
    final navigationGroup = FocusTraversalGroup(
      key: const ValueKey<String>('tv-navigation-focus-group'),
      child: wrappedNavigation,
    );
    final contentGroup = FocusTraversalGroup(
      key: const ValueKey<String>('tv-content-focus-group'),
      child: content,
    );
    final contentSurface = ColoredBox(
      key: const ValueKey<String>('navigation-content-surface'),
      color: Theme.of(context).scaffoldBackgroundColor,
      child: contentGroup,
    );
    return Scaffold(
      backgroundColor: colors.surfaceContainerLowest,
      body: Column(
        children: [
          if (topBar != null) topBar!,
          Expanded(
            child: FocusTraversalGroup(
              policy: WidgetOrderTraversalPolicy(),
              child: isAndroidTv
                  ? _TvFocusBridge(
                      navigation: navigationGroup,
                      content: contentSurface,
                    )
                  : Row(
                      children: [
                        navigationGroup,
                        Expanded(child: contentSurface),
                      ],
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 由导航外层提供实际侧栏状态，工具栏不再根据自己的宽度猜测。
class LibraryNavigationScope extends InheritedWidget {
  const LibraryNavigationScope(
      {super.key,
      required this.sidebarVisible,
      required this.openMyLibrary,
      required super.child});

  final bool sidebarVisible;
  final VoidCallback? openMyLibrary;

  static LibraryNavigationScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<LibraryNavigationScope>();

  @override
  bool updateShouldNotify(LibraryNavigationScope oldWidget) =>
      sidebarVisible != oldWidget.sidebarVisible ||
      openMyLibrary != oldWidget.openMyLibrary;
}

class _TvFocusBridge extends StatefulWidget {
  const _TvFocusBridge({
    required this.navigation,
    required this.content,
  });

  final Widget navigation;
  final Widget content;

  @override
  State<_TvFocusBridge> createState() => _TvFocusBridgeState();
}

class _TvFocusBridgeState extends State<_TvFocusBridge> {
  late final FocusScopeNode _navigationScope = FocusScopeNode(
    debugLabel: 'Android TV navigation focus scope',
    skipTraversal: true,
    onKeyEvent: _handleNavigationKeyEvent,
  );
  late final FocusScopeNode _contentScope = FocusScopeNode(
    debugLabel: 'Android TV content focus scope',
    skipTraversal: true,
    directionalTraversalEdgeBehavior: TraversalEdgeBehavior.parentScope,
    onKeyEvent: _handleContentKeyEvent,
  );
  FocusNode? _lastContentFocus;

  @override
  void dispose() {
    _navigationScope.dispose();
    _contentScope.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        FocusScope.withExternalFocusNode(
          focusScopeNode: _navigationScope,
          child: widget.navigation,
        ),
        Expanded(
          child: FocusScope.withExternalFocusNode(
            focusScopeNode: _contentScope,
            child: widget.content,
          ),
        ),
      ],
    );
  }

  KeyEventResult _handleNavigationKeyEvent(
    FocusNode _,
    KeyEvent event,
  ) {
    if (event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.arrowRight) {
      return KeyEventResult.ignored;
    }
    final moved = FocusManager.instance.primaryFocus?.focusInDirection(
          TraversalDirection.right,
        ) ??
        false;
    if (moved) return KeyEventResult.handled;
    _requestContentFocus();
    return KeyEventResult.handled;
  }

  KeyEventResult _handleContentKeyEvent(
    FocusNode _,
    KeyEvent event,
  ) {
    if (event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.arrowLeft) {
      return KeyEventResult.ignored;
    }
    final primaryFocus = FocusManager.instance.primaryFocus;
    if (primaryFocus != null) _lastContentFocus = primaryFocus;
    if (primaryFocus != null && !_hasFocusableToLeft(primaryFocus)) {
      _requestNavigationFocus();
      return KeyEventResult.handled;
    }
    final moved =
        primaryFocus?.focusInDirection(TraversalDirection.left) ?? false;
    if (moved) return KeyEventResult.handled;
    _requestNavigationFocus();
    return KeyEventResult.handled;
  }

  bool _hasFocusableToLeft(FocusNode current) {
    final currentRect = _focusRect(current);
    if (currentRect == null) return true;
    for (final candidate in _contentScope.traversalDescendants) {
      if (identical(candidate, current) ||
          !candidate.canRequestFocus ||
          candidate.skipTraversal) {
        continue;
      }
      final candidateRect = _focusRect(candidate);
      if (candidateRect == null) continue;
      final overlapsVertically = candidateRect.top < currentRect.bottom - 1 &&
          candidateRect.bottom > currentRect.top + 1;
      if (overlapsVertically &&
          candidateRect.center.dx < currentRect.center.dx - 1) {
        return true;
      }
    }
    return false;
  }

  Rect? _focusRect(FocusNode node) {
    final renderObject = node.context?.findRenderObject();
    if (renderObject is! RenderBox || !renderObject.hasSize) return null;
    return renderObject.localToGlobal(Offset.zero) & renderObject.size;
  }

  void _requestNavigationFocus() {
    final focusedChild = _navigationScope.focusedChild;
    if (focusedChild != null && focusedChild.canRequestFocus) {
      focusedChild.requestFocus();
      return;
    }
    final firstChild = _navigationScope.traversalDescendants
        .where((node) => node.canRequestFocus && !node.skipTraversal)
        .firstOrNull;
    firstChild?.requestFocus();
  }

  void _requestContentFocus() {
    final lastFocus = _lastContentFocus;
    if (lastFocus?.context != null && lastFocus!.canRequestFocus) {
      lastFocus.requestFocus();
      return;
    }
    _findFirstFocusable(_contentScope)?.requestFocus();
  }

  FocusNode? _findFirstFocusable(FocusNode node) {
    for (final child in node.children) {
      if (child.canRequestFocus && !child.skipTraversal) {
        return child;
      }
      final descendant = _findFirstFocusable(child);
      if (descendant != null) return descendant;
    }
    return null;
  }
}

class _CompactSidebar extends StatelessWidget {
  const _CompactSidebar({
    super.key,
    required this.selectedIndex,
    required this.destinations,
    required this.onDestinationSelected,
    required this.onSettingsPressed,
    this.onThemeModeChanged,
  });

  final int? selectedIndex;
  final List<NavigationDestinationConfig> destinations;
  final ValueChanged<int> onDestinationSelected;
  final VoidCallback? onSettingsPressed;
  final ValueChanged<ThemeMode>? onThemeModeChanged;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: DesktopControls.extent(context) * 2 + 8,
      child: Material(
          color: Theme.of(context).colorScheme.surfaceContainerLow,
          child: Stack(
            alignment: Alignment.topCenter,
            children: [
              Padding(
                  padding: const EdgeInsets.only(bottom: 104),
                  child: NavigationRail(
                    scrollable: true,
                    selectedIndex: selectedIndex,
                    labelType: NavigationRailLabelType.none,
                    groupAlignment: -0.72,
                    leading: Padding(
                      padding: EdgeInsets.only(top: 10, bottom: 18),
                      child: Icon(Icons.play_circle_fill_rounded,
                          size: 30,
                          color: Theme.of(context).colorScheme.primary),
                    ),
                    onDestinationSelected: onDestinationSelected,
                    destinations: [
                      for (final item in destinations)
                        NavigationRailDestination(
                          selectedIcon: Icon(item.selectedIcon),
                          icon: Tooltip(
                              message: item.label, child: Icon(item.icon)),
                          label: Text(item.label),
                        ),
                    ],
                  )),
              Positioned(
                left: 4,
                right: 4,
                bottom: 12,
                child: _CompactSidebarTools(
                  onSettingsPressed: onSettingsPressed,
                  onThemeModeChanged: onThemeModeChanged,
                ),
              ),
            ],
          )),
    );
  }
}

class _ExpandedSidebar extends StatelessWidget {
  const _ExpandedSidebar({
    super.key,
    required this.selectedIndex,
    required this.destinations,
    required this.order,
    required this.settingsIndex,
    required this.grouped,
    required this.onDestinationSelected,
    this.onThemeModeChanged,
  });

  final int selectedIndex;
  final List<NavigationDestinationConfig> destinations;
  final List<int> order;
  final int settingsIndex;
  final bool grouped;
  final ValueChanged<int> onDestinationSelected;
  final ValueChanged<ThemeMode>? onThemeModeChanged;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    final utilityIndex = settingsIndex;
    int groupOf(int index) => _sidebarGroups
        .indexWhere((group) => group.contains(destinations[index].path));
    return SizedBox(
      width: (184 + 84 * (scale - 1)).clamp(184.0, 252.0),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colors.surfaceContainerLow,
          border: Border(
              right: BorderSide(
            color: colors.outlineVariant.withValues(alpha: 0.40),
          )),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 12, 10, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 4, 6, 24),
                child: Row(
                  children: [
                    Icon(Icons.play_circle_fill_rounded,
                        size: 34, color: colors.primary),
                    const SizedBox(width: 10),
                    const Flexible(
                        child: Text(
                      '看影音',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style:
                          TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
                    )),
                  ],
                ),
              ),
              Expanded(
                child: SingleChildScrollView(
                  primary: false,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final (position, index) in order.indexed) ...[
                        if (grouped &&
                            position > 0 &&
                            groupOf(index) != groupOf(order[position - 1]))
                          const Divider(height: 25, indent: 10, endIndent: 10),
                        _SidebarDestination(
                          destination: destinations[index],
                          selected: selectedIndex == index,
                          onTap: () => onDestinationSelected(index),
                        ),
                        const SizedBox(height: 2),
                      ],
                    ],
                  ),
                ),
              ),
              if (utilityIndex >= 0)
                Row(
                  children: [
                    Expanded(
                      child: _SidebarDestination(
                        destination: destinations[utilityIndex],
                        selected: selectedIndex == utilityIndex,
                        onTap: () => onDestinationSelected(utilityIndex),
                      ),
                    ),
                    const SizedBox(width: 4),
                    _ThemeModeButton(
                      onChanged: onThemeModeChanged,
                    ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CompactSidebarTools extends StatelessWidget {
  const _CompactSidebarTools({
    required this.onSettingsPressed,
    this.onThemeModeChanged,
  });

  final VoidCallback? onSettingsPressed;
  final ValueChanged<ThemeMode>? onThemeModeChanged;

  @override
  Widget build(BuildContext context) {
    return Row(
      key: const ValueKey<String>('desktop-sidebar-compact-tools'),
      mainAxisSize: MainAxisSize.min,
      children: [
        DesktopIconButton(
          tooltip: '设置',
          onPressed: onSettingsPressed,
          icon: Icons.settings_outlined,
        ),
        _ThemeModeButton(
          onChanged: onThemeModeChanged,
        ),
      ],
    );
  }
}

class _ThemeModeButton extends StatelessWidget {
  const _ThemeModeButton({this.onChanged});

  final ValueChanged<ThemeMode>? onChanged;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return DesktopIconButton(
      tooltip: dark ? '切换浅色模式' : '切换深色模式',
      onPressed: onChanged == null
          ? null
          : () => onChanged!(dark ? ThemeMode.light : ThemeMode.dark),
      icon: dark ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
    );
  }
}

class _SidebarDestination extends StatelessWidget {
  const _SidebarDestination({
    required this.destination,
    required this.selected,
    required this.onTap,
  });

  final NavigationDestinationConfig destination;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Semantics(
      selected: selected,
      child: TvFocusSurface(
        reserveFocusSpace: false,
        focusedScale: 1,
        onPressed: onTap,
        child: Material(
            animationDuration: AppMotion.duration(context, AppMotion.change),
            color: selected
                ? colors.primary.withValues(alpha: 0.16)
                : Colors.transparent,
            borderRadius: DesktopControls.radius,
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: onTap,
              splashFactory: NoSplash.splashFactory,
              canRequestFocus: false,
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                child: Row(
                  children: [
                    Icon(
                      selected ? destination.selectedIcon : destination.icon,
                      size: 21,
                      color:
                          selected ? colors.primary : colors.onSurfaceVariant,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        destination.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.labelLarge?.copyWith(
                              color: selected
                                  ? colors.onSurface
                                  : colors.onSurfaceVariant,
                              fontWeight:
                                  selected ? FontWeight.w600 : FontWeight.w500,
                            ),
                      ),
                    ),
                  ],
                ),
              ),
            )),
      ),
    );
  }
}

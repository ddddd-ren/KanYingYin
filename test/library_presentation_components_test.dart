import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart'
    show PointerEnterEvent, kSecondaryMouseButton;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/bean/widget/glass_surface.dart';
import 'package:kanyingyin/bean/widget/skeleton_loader.dart';
import 'package:kanyingyin/features/library/application/media_library_classification.dart';
import 'package:kanyingyin/features/library/application/media_technical_badges.dart';
import 'package:kanyingyin/features/library/presentation/directory_address_dropdown.dart';
import 'package:kanyingyin/features/library/presentation/immersive_media_card.dart';
import 'package:kanyingyin/features/library/presentation/library_media_grid.dart';
import 'package:kanyingyin/features/library/presentation/library_path_bar.dart';
import 'package:kanyingyin/features/library/presentation/library_source_menu.dart';
import 'package:kanyingyin/features/library/presentation/media_classification_dialog.dart';
import 'package:kanyingyin/features/tv/presentation/tv_focus_surface.dart';
import 'package:kanyingyin/platform/app_platform.dart';
import 'package:kanyingyin/widgets/poster_cover.dart';
import 'package:kanyingyin/widgets/tmdb_network_image.dart';

LibrarySourceMenu _emptySourceMenu() => LibrarySourceMenu(
      data: LibrarySourceMenuViewData(sources: const []),
      onOpen: (_) {},
      onRemove: (_) {},
      onRemoveUnavailable: () {},
    );

Future<void> _tapToolbarAction(WidgetTester tester, String label) async {
  await tester.tap(find.byTooltip('更多媒体库操作'));
  await tester.pumpAndSettle();
  await tester.tap(find.text(label));
  await tester.pumpAndSettle();
}

Future<void> _sortToolbar(WidgetTester tester, String label) async {
  await tester.tap(find.byTooltip('排序'));
  await tester.pumpAndSettle();
  await tester.tap(find.widgetWithText(CheckedPopupMenuItem<String>, label));
  await tester.pumpAndSettle();
}

void main() {
  test('TMDB 匹配状态显示实际 current/total 而不是插值字面量', () {
    final status = LibraryDirectoryStatusViewData.matchingMetadata(
      label: '正在匹配',
      current: 3,
      total: 12,
    );

    expect(status.progressLabel, '3/12');
    expect(status.progressLabel, isNot(contains(r'${')));
  });

  test('媒体库地址去除空白和成对双引号', () {
    expect(normalizeLibraryPathAddress(r'  D:\媒体  '), r'D:\媒体');
    expect(normalizeLibraryPathAddress(r'"D:\媒体"'), r'D:\媒体');
    expect(
      normalizeLibraryPathAddress(r'  "\\NAS\动画"  '),
      r'\\NAS\动画',
    );
    expect(normalizeLibraryPathAddress(r'"D:\媒体'), r'"D:\媒体');
  });

  test('展示 view data 会复制并冻结所有列表', () {
    const breadcrumb = LibraryBreadcrumbViewData(label: 'D:', path: r'D:\');
    const source = LibrarySourceViewData(
      id: 'local',
      name: '本地',
      path: r'D:\',
      subtitle: '本地来源',
    );
    const media = LibraryMediaItemViewData(
      id: 'media',
      title: '标题',
      subtitle: '副标题',
      infoText: '信息',
      modifiedText: '2026-07-19',
      hasMultipleEpisodes: false,
      hasSubtitle: false,
      scrapeLabel: '未刮削',
    );
    final breadcrumbs = <LibraryBreadcrumbViewData>[breadcrumb];
    final sources = <LibrarySourceViewData>[source];
    final items = <LibraryMediaItemViewData>[media];
    final sourceData = LibrarySourceMenuViewData(sources: sources);
    final pathData = LibraryPathBarViewData(
      breadcrumbs: breadcrumbs,
      recentPaths: const [],
      sortBy: 'name',
      sortAscending: true,
      status: const LibraryDirectoryStatusViewData(
        kind: LibraryDirectoryStatusKind.idle,
        label: '',
      ),
    );
    final gridData = LibraryMediaGridViewData(items: items);

    breadcrumbs.clear();
    sources.clear();
    items.clear();
    expect(pathData.breadcrumbs, hasLength(1));
    expect(sourceData.sources, hasLength(1));
    expect(gridData.items, hasLength(1));
    expect(() => pathData.breadcrumbs.add(breadcrumb), throwsUnsupportedError);
    expect(
        () => pathData.recentPaths.add(
              const LibraryRecentPathViewData(label: '视频', path: r'D:\视频'),
            ),
        throwsUnsupportedError);
    expect(() => sourceData.sources.add(source), throwsUnsupportedError);
    expect(() => gridData.items.add(media), throwsUnsupportedError);
  });

  group('LibraryPathBar', () {
    final recordedActions = <String>[];
    late TextEditingController pathBarSearchController;

    setUp(() {
      recordedActions.clear();
      pathBarSearchController = TextEditingController();
    });

    tearDown(() => pathBarSearchController.dispose());

    Future<void> pumpPathBar(
      WidgetTester tester, {
      required double width,
      String currentPath = r'D:\a TV\动画',
      bool loading = false,
      Future<String?> Function(String path)? onPathSubmitted,
      DirectoryChildrenLoader? onLoadChildDirectories,
      DirectoryChildSelected? onChildDirectorySelected,
      Widget? classificationControl,
    }) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 900);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LibraryPathBar(
              data: LibraryPathBarViewData(
                currentPath: currentPath,
                isLoading: loading,
                canNavigateUp: true,
                mediaCount: 26,
                breadcrumbs: const [
                  LibraryBreadcrumbViewData(label: 'D:', path: 'D:\\'),
                  LibraryBreadcrumbViewData(
                    label: 'a TV',
                    path: 'D:\\a TV',
                  ),
                  LibraryBreadcrumbViewData(
                    label: '动画',
                    path: 'D:\\a TV\\动画',
                    isCurrent: true,
                  ),
                ],
                recentPaths: const [],
                sortBy: 'name',
                sortAscending: true,
                status: const LibraryDirectoryStatusViewData(
                  kind: LibraryDirectoryStatusKind.idle,
                  label: '412 个视频',
                ),
              ),
              sourceMenu: _emptySourceMenu(),
              searchController: pathBarSearchController,
              onPickDirectory: () async => recordedActions.add('pick'),
              onRefresh: () async => recordedActions.add('refresh'),
              onCancelDirectoryScan: () => recordedActions.add('stop'),
              onNavigateUp: () => recordedActions.add('up'),
              onSort: (field) async => recordedActions.add('sort:$field'),
              onSearchChanged: (value) => recordedActions.add('search:$value'),
              onClearSearch: () => recordedActions.add('clear-search'),
              onBreadcrumbSelected: (path) async =>
                  recordedActions.add('path:$path'),
              onPathSubmitted: onPathSubmitted ??
                  (path) async {
                    recordedActions.add('address:$path');
                    return null;
                  },
              onLoadChildDirectories: onLoadChildDirectories,
              onChildDirectorySelected: onChildDirectorySelected,
              classificationControl: classificationControl,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('右侧工具栏在宽屏和手机宽度下无溢出', (tester) async {
      for (final width in <double>[1280, 900, 640, 390, 320]) {
        await pumpPathBar(tester, width: width);

        expect(
          find.byKey(const ValueKey('library-path-command-surface')),
          findsOneWidget,
        );
        expect(find.text('媒体库'), findsOneWidget);
        expect(find.text('26 部'), findsOneWidget);
        expect(find.byTooltip('添加文件夹'), findsOneWidget);
        expect(
          tester
              .getSize(find.byKey(const ValueKey('library-path-address')))
              .width,
          greaterThanOrEqualTo(190),
        );
        expect(
          find.byKey(const ValueKey('library-path-breadcrumb-surface')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('library-path-search-surface')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull, reason: '窗口宽度 $width');
      }
    });

    testWidgets('来源工具栏在窄屏保留分类确认入口且无溢出', (tester) async {
      for (final width in <double>[1280, 390, 320]) {
        await pumpPathBar(
          tester,
          width: width,
          classificationControl: MediaClassificationReviewMenu(
            mode: MediaClassificationMode.conservative,
            compact: true,
          ),
        );

        expect(
          find.byTooltip('分类确认'),
          findsOneWidget,
          reason: '窗口宽度 $width',
        );
        expect(tester.takeException(), isNull, reason: '窗口宽度 $width');
      }
    });

    testWidgets('路径导航靠右且保留上级目录', (tester) async {
      await pumpPathBar(tester, width: 900);

      final surface = find.byKey(
        const ValueKey('library-path-breadcrumb-surface'),
      );
      expect(surface, findsOneWidget);
      expect(find.byIcon(Icons.folder_outlined), findsOneWidget);
      expect(tester.getCenter(surface).dx, greaterThan(900 / 2));
      final upButton = find.byTooltip('上级目录');
      expect(
        find.descendant(
          of: upButton,
          matching: find.byIcon(Icons.keyboard_arrow_up_rounded),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: upButton,
          matching: find.byIcon(Icons.arrow_upward),
        ),
        findsNothing,
      );
      expect(
          find.byKey(const ValueKey('library-path-address')), findsOneWidget);
      expect(
        tester
            .widget<TextField>(
              find.byKey(const ValueKey('library-path-address')),
            )
            .controller!
            .text,
        r'D:\a TV\动画',
      );
      expect(
        tester
            .getSize(find.byKey(const ValueKey('library-path-address')))
            .width,
        greaterThanOrEqualTo(300),
      );
    });

    testWidgets('扫描中仍能添加文件夹、切换地址、上移和单独停止当前目录扫描', (tester) async {
      await pumpPathBar(tester, width: 900, loading: true);
      final field = find.byKey(const ValueKey('library-path-address'));
      expect(tester.widget<TextField>(field).enabled, isTrue);
      expect(find.byTooltip('刷新当前目录'), findsNothing);
      await tester.tap(find.byTooltip('添加文件夹'));
      await tester.tap(find.byTooltip('上级目录'));
      await tester.enterText(field, r'Z:\电影');
      await tester.pump();
      await tester.tap(find.byTooltip('跳转到此目录'));
      await tester.pump();
      await tester.tap(find.byTooltip('停止当前目录扫描'));
      expect(recordedActions, ['pick', 'up', r'address:Z:\电影', 'stop']);
      expect(tester.takeException(), isNull);
    });

    testWidgets('轻量优化后全部工具动作仍按原参数转发', (tester) async {
      await pumpPathBar(tester, width: 900);
      await tester.tap(find.byTooltip('添加文件夹'));
      await tester.tap(find.byTooltip('刷新当前目录'));
      await _sortToolbar(tester, '日期');
      await tester.enterText(
        find.widgetWithText(TextField, '搜索当前目录'),
        '关键字',
      );
      await tester.pump(const Duration(milliseconds: 280));
      await tester.enterText(
        find.byKey(const ValueKey('library-path-address')),
        r'D:\',
      );
      await tester.testTextInput.receiveAction(TextInputAction.go);
      expect(recordedActions, [
        'pick',
        'refresh',
        'sort:modified',
        'search:关键字',
        r'address:D:\',
      ]);
    });

    testWidgets('显示路径工具、排序和搜索，并转发动作', (tester) async {
      var picked = false;
      var refreshed = false;
      var sortedBy = '';
      var searched = '';
      var breadcrumbPath = '';
      var fetchedMediaInfo = false;
      var generatedThumbnails = false;
      var matchedMetadata = false;
      final searchController = TextEditingController();
      addTearDown(searchController.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LibraryPathBar(
              data: LibraryPathBarViewData(
                breadcrumbs: [
                  LibraryBreadcrumbViewData(label: 'D:', path: r'D:\'),
                  LibraryBreadcrumbViewData(
                    label: '动画',
                    path: r'D:\动画',
                    isCurrent: true,
                  ),
                ],
                currentPath: r'D:\动画',
                recentPaths: [],
                sortBy: 'name',
                sortAscending: true,
                status: LibraryDirectoryStatusViewData(
                  kind: LibraryDirectoryStatusKind.idle,
                  label: '2 部剧/12 个视频',
                ),
                canReadMediaInfo: true,
                canGenerateThumbnails: true,
                canMatchMetadata: true,
              ),
              sourceMenu: _emptySourceMenu(),
              searchController: searchController,
              onPickDirectory: () async => picked = true,
              onRefresh: () async => refreshed = true,
              onSort: (field) async => sortedBy = field,
              onSearchChanged: (value) => searched = value,
              onClearSearch: () {},
              onBreadcrumbSelected: (path) async => breadcrumbPath = path,
              onPathSubmitted: (path) async {
                breadcrumbPath = path;
                return null;
              },
              onFetchMediaInfo: () async => fetchedMediaInfo = true,
              onGenerateThumbnails: () async => generatedThumbnails = true,
              onMatchMetadata: () async => matchedMetadata = true,
            ),
          ),
        ),
      );

      expect(find.byTooltip('选择目录'), findsNothing);
      expect(find.byTooltip('更多媒体库操作'), findsOneWidget);
      expect(find.byTooltip('刷新当前目录'), findsOneWidget);
      expect(
          find.byKey(const ValueKey('library-path-address')), findsOneWidget);
      expect(find.text('排序：名称'), findsOneWidget);
      expect(find.text('2 部剧/12 个视频'), findsOneWidget);
      expect(find.widgetWithText(TextField, '搜索当前目录'), findsOneWidget);
      expect(find.text('获取海报'), findsNothing);
      expect(find.byTooltip('读取媒体信息'), findsNothing);
      await _tapToolbarAction(tester, '读取当前目录媒体信息');
      await _tapToolbarAction(tester, '生成当前目录缩略图');
      await _tapToolbarAction(tester, '匹配媒体库影片信息');
      expect(fetchedMediaInfo, isTrue);
      expect(generatedThumbnails, isTrue);
      expect(matchedMetadata, isTrue);

      await tester.tap(find.byTooltip('添加文件夹'));
      await tester.tap(find.byTooltip('刷新当前目录'));
      await _sortToolbar(tester, '大小');
      await tester.enterText(
        find.widgetWithText(TextField, '搜索当前目录'),
        '关键字',
      );
      await tester.pump(const Duration(milliseconds: 280));
      await tester.enterText(
        find.byKey(const ValueKey('library-path-address')),
        r'D:\',
      );
      await tester.testTextInput.receiveAction(TextInputAction.go);
      await tester.pump();

      expect(picked, isTrue);
      expect(refreshed, isTrue);
      expect(sortedBy, 'size');
      expect(searched, '关键字');
      expect(breadcrumbPath, r'D:\');
    });

    testWidgets('展开的媒体操作只在自身忙碌时显示进度', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LibraryPathBar(
              data: LibraryPathBarViewData(
                currentPath: r'D:\',
                breadcrumbs: const [
                  LibraryBreadcrumbViewData(
                    label: 'D:',
                    path: r'D:\',
                    isCurrent: true,
                  ),
                ],
                recentPaths: const [],
                sortBy: 'name',
                sortAscending: true,
                status: const LibraryDirectoryStatusViewData(
                  kind: LibraryDirectoryStatusKind.idle,
                  label: '',
                ),
                isFetchingMediaInfo: true,
                canGenerateThumbnails: true,
                canMatchMetadata: true,
              ),
              sourceMenu: _emptySourceMenu(),
              searchController: pathBarSearchController,
              onPickDirectory: () {},
              onRefresh: () {},
              onSort: (_) {},
              onSearchChanged: (_) {},
              onClearSearch: () {},
              onBreadcrumbSelected: (_) {},
              onPathSubmitted: (_) async => null,
              onFetchMediaInfo: () {},
              onGenerateThumbnails: () {},
              onMatchMetadata: () {},
            ),
          ),
        ),
      );

      await tester.tap(find.byTooltip('更多媒体库操作'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      for (final label in ['读取当前目录媒体信息', '生成当前目录缩略图', '匹配媒体库影片信息']) {
        final menuItem = find.ancestor(
            of: find.text(label),
            matching: find.byType(PopupMenuItem<LibraryMenuAction>));
        expect(
            find.descendant(
                of: menuItem, matching: find.byType(CircularProgressIndicator)),
            label == '读取当前目录媒体信息' ? findsOneWidget : findsNothing);
      }
      await tester.tapAt(const Offset(2, 2));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    });

    testWidgets('地址框按 Enter 跳转并显示失败错误', (tester) async {
      var submitted = '';
      var shouldFail = false;
      await pumpPathBar(
        tester,
        width: 900,
        onPathSubmitted: (path) async {
          submitted = path;
          return shouldFail ? '目录不存在或无法访问' : null;
        },
      );

      final field = find.byKey(const ValueKey('library-path-address'));
      expect(field, findsOneWidget);
      expect(tester.getSize(field).width, greaterThanOrEqualTo(300));

      await tester.enterText(field, r' "E:\新目录" ');
      await tester.testTextInput.receiveAction(TextInputAction.go);
      await tester.pumpAndSettle();
      expect(submitted, r'E:\新目录');

      shouldFail = true;
      await tester.enterText(field, r'Z:\不存在');
      await tester.testTextInput.receiveAction(TextInputAction.go);
      await tester.pumpAndSettle();
      expect(submitted, r'Z:\不存在');
      expect(find.text('目录不存在或无法访问'), findsOneWidget);
      expect(find.text(r'Z:\不存在'), findsOneWidget);
    });

    testWidgets('路径栏转发直接子目录加载和选择', (tester) async {
      DirectoryNavigationItem? selected;
      await pumpPathBar(
        tester,
        width: 900,
        onLoadChildDirectories: (_) async => const <DirectoryNavigationItem>[
          DirectoryNavigationItem(
            label: '子目录',
            path: r'D:\a TV\动画\子目录',
          ),
        ],
        onChildDirectorySelected: (item) => selected = item,
      );

      await tester.tap(find.byTooltip('展开子文件夹'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('子目录'));
      await tester.pumpAndSettle();

      expect(selected?.path, r'D:\a TV\动画\子目录');
    });
  });

  group('LibrarySourceMenu', () {
    testWidgets('展示可用和失效来源，并转发打开与清理动作', (tester) async {
      String? opened;
      String? removed;
      var cleaned = false;
      const available = LibrarySourceViewData(
        id: r'D:\动画',
        name: '动画',
        path: r'D:\动画',
        subtitle: '3 个文件夹  12 个视频  未扫描',
        isCurrent: true,
      );
      const unavailable = LibrarySourceViewData(
        id: r'Z:\离线',
        name: '离线盘',
        path: r'Z:\离线',
        subtitle: '目录不可访问，可移除这条记录',
        isAvailable: false,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LibrarySourceMenu(
              data: LibrarySourceMenuViewData(
                sources: [available, unavailable],
                unavailableCount: 1,
              ),
              onOpen: (source) async => opened = source.id,
              onRemove: (source) async => removed = source.id,
              onRemoveUnavailable: () async => cleaned = true,
            ),
          ),
        ),
      );

      await tester.tap(find.byTooltip('媒体源'));
      await tester.pumpAndSettle();
      expect(find.text('动画'), findsOneWidget);
      expect(find.text('离线盘'), findsOneWidget);
      expect(find.text('目录不可访问，可移除这条记录'), findsOneWidget);
      expect(find.text('清理 1 个失效媒体源'), findsOneWidget);
      expect(find.byIcon(Icons.error_outline), findsOneWidget);

      await tester.tap(find.text('动画'));
      await tester.pumpAndSettle();
      expect(opened, available.id);

      await tester.tap(find.byTooltip('媒体源'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('移除“离线盘”'));
      await tester.pumpAndSettle();
      expect(removed, unavailable.id);

      await tester.tap(find.byTooltip('媒体源'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('清理 1 个失效媒体源'));
      await tester.pumpAndSettle();
      expect(cleaned, isTrue);
    });
  });

  group('ImmersiveMediaCard', () {
    testWidgets('技术标签只在信息面板显示且空列表不占位', (tester) async {
      Future<void> pump(List<MediaTechnicalBadge> badges) => tester.pumpWidget(
            MaterialApp(
              home: SizedBox(
                width: 260,
                height: 380,
                child: ImmersiveMediaCard(
                  cover: const ColoredBox(color: Colors.blue),
                  title: '测试电影',
                  overlayMode: ImmersiveMediaCardOverlayMode.hover,
                  technicalBadges: badges,
                ),
              ),
            ),
          );

      await pump(const [
        MediaTechnicalBadge('4K', MediaTechnicalBadgeKind.resolution),
        MediaTechnicalBadge('杜比视界', MediaTechnicalBadgeKind.dolbyVision),
      ]);
      expect(
        find.byKey(const ValueKey('media-technical-badges-poster')),
        findsOneWidget,
      );
      expect(
        tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity)).opacity,
        0,
      );
      expect(
        tester.widget<AnimatedSlide>(find.byType(AnimatedSlide)).offset,
        const Offset(0, 0.08),
      );

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(tester.getCenter(find.byType(ImmersiveMediaCard)));
      await tester.pump(const Duration(milliseconds: 160));

      expect(find.text('4K'), findsOneWidget);
      expect(find.text('杜比视界'), findsOneWidget);
      expect(
        tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity)).opacity,
        1,
      );
      expect(
        tester.widget<AnimatedSlide>(find.byType(AnimatedSlide)).offset,
        Offset.zero,
      );
      final glass = tester.getRect(find.byType(GlassSurface));
      final row = tester.getRect(
        find.byKey(const ValueKey('media-technical-badges-poster')),
      );
      expect(row.top, greaterThanOrEqualTo(glass.top));
      expect(row.bottom, lessThanOrEqualTo(glass.bottom));

      await mouse.moveTo(const Offset(700, 700));
      await tester.pumpAndSettle();
      expect(
        tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity)).opacity,
        0,
      );

      await pump(const []);
      expect(
        find.byKey(const ValueKey('media-technical-badges-poster')),
        findsNothing,
      );
    });

    testWidgets('always 模式始终显示信息和状态标签', (tester) async {
      var tapped = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 260,
              height: 380,
              child: ImmersiveMediaCard(
                overlayMode: ImmersiveMediaCardOverlayMode.always,
                cover: const ColoredBox(color: Colors.blue),
                title: '中文片名',
                subtitle: '真实文件名.mkv',
                details: '8.7 ★  ·  电影  ·  2025  ·  2.0 GB',
                badges: const <ImmersiveMediaCardBadge>[
                  ImmersiveMediaCardBadge(
                    icon: Icons.closed_caption_outlined,
                    label: '有字幕',
                  ),
                  ImmersiveMediaCardBadge(
                    icon: Icons.image_search_outlined,
                    label: '已刮削',
                  ),
                ],
                onTap: () => tapped = true,
              ),
            ),
          ),
        ),
      );

      final cardMaterial = tester
          .widgetList<Material>(
            find.descendant(
              of: find.byType(ImmersiveMediaCard),
              matching: find.byType(Material),
            ),
          )
          .first;
      expect(cardMaterial.borderRadius, BorderRadius.circular(12));
      expect(cardMaterial.clipBehavior, Clip.antiAlias);
      final opacity =
          tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity));
      expect(opacity.opacity, 1);
      expect(opacity.duration, const Duration(milliseconds: 160));
      expect(opacity.curve, Curves.easeOut);
      expect(
        tester.widget<AnimatedSlide>(find.byType(AnimatedSlide)).offset,
        Offset.zero,
      );
      expect(find.text('中文片名'), findsOneWidget);
      expect(find.text('真实文件名.mkv'), findsOneWidget);
      expect(find.textContaining('2025'), findsOneWidget);
      expect(find.text('有字幕'), findsOneWidget);
      expect(find.text('已刮削'), findsOneWidget);
      final cardRect = tester.getRect(find.byType(ImmersiveMediaCard));
      final glassRect = tester.getRect(find.byType(GlassSurface));
      expect(glassRect.left, closeTo(cardRect.left, 0.1));
      expect(glassRect.right, closeTo(cardRect.right, 0.1));
      expect(glassRect.top, greaterThan(cardRect.top));
      expect(glassRect.bottom, closeTo(cardRect.bottom, 0.1));
      expect(glassRect.height, lessThan(cardRect.height));
      await tester.tap(find.byType(InkWell));
      expect(tapped, isTrue);
    });

    testWidgets('Android 手机默认隐藏信息浮窗并保留点击播放', (tester) async {
      var taps = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: SizedBox(
            width: 260,
            height: 380,
            child: ImmersiveMediaCard(
              capabilities: AppPlatformCapabilities.android,
              overlayMode: ImmersiveMediaCardOverlayMode.hover,
              cover: const ColoredBox(color: Colors.blue),
              title: '安卓电影',
              subtitle: '原文件名.mkv',
              details: '8.5 ★  ·  电影  ·  2026',
              badges: const [
                ImmersiveMediaCardBadge(
                  icon: Icons.closed_caption_outlined,
                  label: '有字幕',
                ),
              ],
              technicalBadges: const [
                MediaTechnicalBadge('4K', MediaTechnicalBadgeKind.resolution),
              ],
              onTap: () => taps += 1,
            ),
          ),
        ),
      );

      expect(
        find.byKey(const ValueKey('media-technical-badges-poster')),
        findsOneWidget,
      );
      expect(
        tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity)).opacity,
        0,
      );
      expect(find.text('安卓电影'), findsOneWidget);
      expect(find.text('原文件名.mkv'), findsOneWidget);
      expect(find.textContaining('8.5 ★'), findsOneWidget);
      expect(find.text('有字幕'), findsOneWidget);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(tester.getCenter(find.byType(ImmersiveMediaCard)));
      await tester.pump(const Duration(milliseconds: 160));
      expect(
        tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity)).opacity,
        0,
      );
      await tester.tap(find.byType(InkWell));
      expect(taps, 1);
    });

    testWidgets('键盘焦点使用 Enter 和 Space 触发主操作', (tester) async {
      var taps = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 260,
              height: 380,
              child: ImmersiveMediaCard(
                overlayMode: ImmersiveMediaCardOverlayMode.always,
                cover: const ColoredBox(color: Colors.blue),
                title: '键盘卡片',
                onTap: () => taps += 1,
              ),
            ),
          ),
        ),
      );

      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(taps, 1);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(taps, 2);
    });
  });

  group('LibraryMediaGrid', () {
    const item = LibraryMediaItemViewData(
      id: 'show-1',
      title: '测试动画',
      subtitle: '第 1 季',
      infoText: 'MKV  1.0 GB',
      modifiedText: '2026-07-19',
      hasMultipleEpisodes: true,
      hasSubtitle: true,
      scrapeLabel: '已刮削',
      heroTag: 'library-show-1',
    );

    testWidgets('本地海报墙保持海报尺寸并随宽度增加列数', (tester) async {
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final layoutItems = <LibraryMediaItemViewData>[
        for (var index = 0; index < 20; index++)
          LibraryMediaItemViewData(
            id: 'show-$index',
            title: '测试动画 $index',
            subtitle: '第 1 季',
            infoText: 'MKV  1.0 GB',
            modifiedText: '2026-07-20',
            hasMultipleEpisodes: true,
            hasSubtitle: false,
            scrapeLabel: '未刮削',
          ),
      ];

      Future<void> pumpAt(double width) async {
        tester.view.physicalSize = Size(width, 720);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: LibraryMediaGrid(
                data: LibraryMediaGridViewData(items: layoutItems),
              ),
            ),
          ),
        );
      }

      Future<({int columns, double cardWidth})> layoutAt(double width) async {
        await pumpAt(width);
        final grid = tester.widget<GridView>(find.byType(GridView));
        expect(
          grid.gridDelegate,
          isA<SliverGridDelegateWithMaxCrossAxisExtent>(),
        );
        final delegate =
            grid.gridDelegate as SliverGridDelegateWithMaxCrossAxisExtent;
        expect(delegate.maxCrossAxisExtent, 300);
        expect(delegate.childAspectRatio, posterAspectRatio);
        expect(delegate.crossAxisSpacing, 12);
        expect(delegate.mainAxisSpacing, 12);
        final cards = find.byType(ImmersiveMediaCard);
        final firstTop = tester.getTopLeft(cards.first).dy;
        final firstRow = <Rect>[
          for (var index = 0; index < cards.evaluate().length; index++)
            tester.getRect(cards.at(index)),
        ].where((rect) => (rect.top - firstTop).abs() < 0.5).toList();
        return (
          columns: firstRow.length,
          cardWidth: firstRow.first.width,
        );
      }

      final narrow = await layoutAt(620);
      final regular = await layoutAt(1320);
      final maximized = await layoutAt(1920);

      expect(narrow.columns, lessThan(regular.columns));
      expect(maximized.columns, greaterThan(regular.columns));
      expect(narrow.cardWidth, lessThanOrEqualTo(300));
      expect(regular.cardWidth, lessThanOrEqualTo(300));
      expect(maximized.cardWidth, lessThanOrEqualTo(300));
      expect(tester.takeException(), isNull);
    });

    testWidgets('桌面卡片保持悬浮信息且点击卡片', (tester) async {
      String? played;

      Future<void> pumpAt(Size size) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = size;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: LibraryMediaGrid(
                data: LibraryMediaGridViewData(items: const [item]),
                onPlay: (value) async => played = value.id,
                onShowActions: (_) async {},
              ),
            ),
          ),
        );
      }

      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      await pumpAt(const Size(1000, 700));
      expect(find.byType(ImmersiveMediaCard), findsOneWidget);
      expect(
        tester
            .widget<ImmersiveMediaCard>(find.byType(ImmersiveMediaCard))
            .overlayMode,
        ImmersiveMediaCardOverlayMode.hover,
      );
      expect(find.text('测试动画'), findsOneWidget);
      expect(find.text('有字幕'), findsOneWidget);
      expect(find.text('已刮削'), findsOneWidget);
      expect(tester.widget<Hero>(find.byType(Hero)).tag, item.heroTag);
      expect(
          tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity)).opacity,
          0);
      expect(find.byIcon(Icons.movie_outlined), findsOneWidget);

      await tester.tap(find.byType(InkWell));
      await tester.pump();
      expect(played, item.id);
    });

    testWidgets('TV 网格固定五列并保持紧凑卡片和遥控器主动作', (tester) async {
      String? played;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1280, 720);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LibraryMediaGrid(
              capabilities: AppPlatformCapabilities.android.copyWith(
                television: true,
              ),
              data: LibraryMediaGridViewData(items: const [item]),
              onPlay: (value) async => played = value.id,
            ),
          ),
        ),
      );
      await tester.pump();

      final grid = tester.widget<GridView>(find.byType(GridView));
      final delegate =
          grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount;
      expect(delegate.crossAxisCount, 5);
      expect(delegate.childAspectRatio, 0.78);
      expect(delegate.crossAxisSpacing, 16);
      expect(delegate.mainAxisSpacing, 16);
      expect(grid.padding, const EdgeInsets.fromLTRB(20, 16, 20, 24));
      expect(
        find.byKey(
          const ValueKey<String>('library-media-grid-focus-group'),
        ),
        findsOneWidget,
      );
      expect(find.byType(TvFocusSurface), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(played, item.id);
    });

    testWidgets('TV 网格海报限制解码尺寸', (tester) async {
      tester.view.devicePixelRatio = 2;
      tester.view.physicalSize = const Size(1280, 720);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      const imageItem = LibraryMediaItemViewData(
        id: 'tv-image-budget',
        title: '电视海报',
        subtitle: '',
        infoText: '',
        modifiedText: '',
        hasMultipleEpisodes: false,
        hasSubtitle: false,
        scrapeLabel: '已刮削',
        networkCoverUrl: 'https://image.example.invalid/poster.jpg',
      );
      final imageLoad = Completer<List<int>>();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LibraryMediaGrid(
              capabilities: AppPlatformCapabilities.android.copyWith(
                television: true,
                androidSdkInt: 28,
              ),
              data: LibraryMediaGridViewData(items: const [imageItem]),
              networkImageLoader: (_) => imageLoad.future,
            ),
          ),
        ),
      );
      await tester.pump();

      final image = tester.widget<TmdbNetworkImage>(
        find.byType(TmdbNetworkImage).first,
      );
      expect(image.cacheWidth, 720);
      expect(image.cacheHeight, 1080);
      expect(image.filterQuality, FilterQuality.medium);
    });

    testWidgets('TV 首屏以两行五列显示十张海报', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1309, 919);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final items = [
        for (var index = 0; index < 10; index++)
          LibraryMediaItemViewData(
            id: 'tv-show-$index',
            title: '电视海报 $index',
            subtitle: '第 1 季',
            infoText: '1080P',
            modifiedText: '2026-08-07',
            hasMultipleEpisodes: false,
            hasSubtitle: true,
            scrapeLabel: '已刮削',
          ),
      ];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LibraryMediaGrid(
              capabilities: AppPlatformCapabilities.android.copyWith(
                television: true,
              ),
              data: LibraryMediaGridViewData(items: items),
            ),
          ),
        ),
      );
      await tester.pump();
      final cards = find.byType(ImmersiveMediaCard);
      expect(cards, findsNWidgets(10));
      final firstTop = tester.getTopLeft(cards.first).dy;
      final firstRow = [
        for (var index = 0; index < cards.evaluate().length; index++)
          tester.getRect(cards.at(index)),
      ].where((rect) => (rect.top - firstTop).abs() < 0.5).toList();
      expect(firstRow, hasLength(5));
      expect(
        tester.getTopLeft(cards.at(5)).dy,
        greaterThan(tester.getTopLeft(cards.first).dy),
      );
    });

    testWidgets('长按卡片触发更多动作', (tester) async {
      String? actionItem;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: LibraryMediaGrid(
            data: LibraryMediaGridViewData(items: const [item]),
            onShowActions: (value) async => actionItem = value.id,
          ),
        ),
      ));

      await tester.longPress(find.byType(InkWell));
      await tester.pump();
      expect(actionItem, item.id);
    });

    testWidgets('鼠标右键触发更多动作', (tester) async {
      String? actionItem;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: LibraryMediaGrid(
            data: LibraryMediaGridViewData(items: const [item]),
            onShowActions: (value) async => actionItem = value.id,
          ),
        ),
      ));

      await tester.tap(find.byType(InkWell), buttons: kSecondaryMouseButton);
      await tester.pump();
      expect(actionItem, item.id);
    });

    testWidgets('悬浮 160ms 后显示信息 overlay 并保持原动画曲线', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: LibraryMediaGrid(
            data: LibraryMediaGridViewData(items: const [item]),
          ),
        ),
      ));
      final opacityFinder = find.byType(AnimatedOpacity);
      var opacity = tester.widget<AnimatedOpacity>(opacityFinder);
      expect(opacity.opacity, 0);
      expect(opacity.duration, const Duration(milliseconds: 160));
      expect(opacity.curve, Curves.easeOut);

      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(gesture.removePointer);
      await gesture.addPointer(location: Offset.zero);
      await gesture.moveTo(tester.getCenter(find.byType(InkWell)));
      await tester.pump();
      opacity = tester.widget<AnimatedOpacity>(opacityFinder);
      expect(opacity.opacity, 1);
      await tester.pump(const Duration(milliseconds: 160));
      expect(tester.widget<AnimatedOpacity>(opacityFinder).opacity, 1);
    });

    testWidgets('本地三点菜单常驻且底部信息只在悬停后显示', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: LibraryMediaGrid(
            data: LibraryMediaGridViewData(items: const [item]),
            trailingBuilder: (context, item) => PopupMenuButton<String>(
              tooltip: '本地媒体操作',
              itemBuilder: (_) => const <PopupMenuEntry<String>>[
                PopupMenuItem(value: 'scrape', child: Text('TMDB 刮削')),
                PopupMenuItem(value: 'rematch', child: Text('重新匹配')),
              ],
            ),
          ),
        ),
      ));

      final opacityFinder = find.byType(AnimatedOpacity);
      expect(tester.widget<AnimatedOpacity>(opacityFinder).opacity, 0);
      expect(find.byTooltip('本地媒体操作'), findsOneWidget);

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(tester.getCenter(find.byType(ImmersiveMediaCard)));
      await tester.pump(const Duration(milliseconds: 160));
      expect(tester.widget<AnimatedOpacity>(opacityFinder).opacity, 1);
      expect(find.byTooltip('本地媒体操作'), findsOneWidget);
    });

    testWidgets('媒体项重排后悬浮状态按 id 跟随而不按位置串位', (tester) async {
      const first = LibraryMediaItemViewData(
        id: 'first',
        title: '第一项',
        subtitle: '',
        infoText: '',
        modifiedText: '',
        hasMultipleEpisodes: false,
        hasSubtitle: false,
        scrapeLabel: '已刮削',
      );
      const second = LibraryMediaItemViewData(
        id: 'second',
        title: '第二项',
        subtitle: '',
        infoText: '',
        modifiedText: '',
        hasMultipleEpisodes: false,
        hasSubtitle: false,
        scrapeLabel: '已刮削',
      );

      Widget build(List<LibraryMediaItemViewData> items) => MaterialApp(
            home: Scaffold(
              body: LibraryMediaGrid(
                data: LibraryMediaGridViewData(items: items),
              ),
            ),
          );

      await tester.pumpWidget(build(const [first, second]));
      final cardRegion = tester
          .widgetList<MouseRegion>(find.byType(MouseRegion))
          .firstWhere((region) => region.onEnter != null);
      cardRegion.onEnter!(const PointerEnterEvent());
      await tester.pump();
      double opacityFor(String title) => tester
          .widget<AnimatedOpacity>(find
              .ancestor(
                of: find.text(title),
                matching: find.byType(AnimatedOpacity),
              )
              .first)
          .opacity;

      expect(opacityFor('第一项'), 1);
      expect(opacityFor('第二项'), 0);

      await tester.pumpWidget(build(const [second, first]));
      await tester.pump();
      expect(opacityFor('第二项'), 0);
      expect(opacityFor('第一项'), 1);
      expect(
        tester.getTopLeft(find.byKey(const ValueKey<String>('second'))).dx,
        lessThan(
            tester.getTopLeft(find.byKey(const ValueKey<String>('first'))).dx),
      );
    });

    testWidgets('加载和海报刮削状态显示进度', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: LibraryMediaGrid(
            data: LibraryMediaGridViewData(isLoading: true),
          ),
        ),
      ));
      expect(find.byType(MediaCardSkeleton), findsWidgets);

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: LibraryMediaGrid(
            data: LibraryMediaGridViewData(items: const [
              LibraryMediaItemViewData(
                id: 'fetching',
                title: '刮削中',
                subtitle: '',
                infoText: '',
                modifiedText: '',
                hasMultipleEpisodes: false,
                hasSubtitle: false,
                scrapeLabel: '正在刮削',
                isScraping: true,
              ),
            ]),
          ),
        ),
      ));
      expect(find.text('正在刮削'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
    });

    testWidgets('网络封面失败后回退本地封面，本地失败后显示占位', (tester) async {
      final localCover = File(r'C:\test\cover.png');
      final networkProvider = MemoryImage(base64Decode('AA=='));

      final item = LibraryMediaItemViewData(
        id: 'local-fallback',
        title: '本地回退',
        subtitle: '',
        infoText: '',
        modifiedText: '',
        hasMultipleEpisodes: false,
        hasSubtitle: false,
        scrapeLabel: '已刮削',
        networkCoverUrl: 'https://unused.invalid/cover.png',
        localCoverPath: localCover.path,
        networkCoverProvider: networkProvider,
        localCoverProvider: FileImage(localCover),
      );
      late BuildContext imageContext;
      await tester.pumpWidget(MaterialApp(
        home: Builder(builder: (context) {
          imageContext = context;
          return const SizedBox.shrink();
        }),
      ));
      final networkImage = LibraryMediaCoverFallback.buildNetwork(
        item,
        localBuilder: (context) => LibraryMediaCoverFallback.buildLocal(
          item,
          placeholderBuilder: (_) => const Icon(Icons.play_circle_fill),
        ),
      ) as Image;
      expect(networkImage.image, same(networkProvider));
      expect(networkImage.fit, BoxFit.cover);
      final localFallback = networkImage.errorBuilder!(
        imageContext,
        StateError('模拟网络封面失败'),
        StackTrace.empty,
      ) as Image;
      expect(localFallback.image, isA<FileImage>());
      expect(localFallback.fit, BoxFit.cover);

      final placeholder = localFallback.errorBuilder!(
        imageContext,
        StateError('模拟本地封面失败'),
        StackTrace.empty,
      );
      await tester.pumpWidget(MaterialApp(home: placeholder));
      expect(find.byIcon(Icons.play_circle_fill), findsOneWidget);
    });

    test('封面优先级可选择本地已下载海报或季度网络海报', () {
      final localProvider = MemoryImage(base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
      ));
      final networkProvider = MemoryImage(base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
      ));
      LibraryMediaItemViewData item({required bool preferLocalCover}) =>
          LibraryMediaItemViewData(
            id: 'season-2',
            title: '第 2 季',
            subtitle: '',
            infoText: '',
            modifiedText: '',
            hasMultipleEpisodes: true,
            hasSubtitle: false,
            scrapeLabel: '已刮削',
            preferLocalCover: preferLocalCover,
            localCoverProvider: localProvider,
            networkCoverProvider: networkProvider,
          );

      final localFirst = LibraryMediaCoverFallback.build(
        item(preferLocalCover: true),
        placeholderBuilder: (_) => const Icon(Icons.movie_outlined),
      ) as Image;
      final networkFirst = LibraryMediaCoverFallback.build(
        item(preferLocalCover: false),
        placeholderBuilder: (_) => const Icon(Icons.movie_outlined),
      ) as Image;

      expect(localFirst.image, same(localProvider));
      expect(networkFirst.image, same(networkProvider));
    });

    testWidgets('失败 ImageProvider 在真实卡片中依次回退到本地和占位', (tester) async {
      const failed = _FailingImageProvider();
      final local = MemoryImage(base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
      ));
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: LibraryMediaGrid(
            data: LibraryMediaGridViewData(items: [
              LibraryMediaItemViewData(
                id: 'local',
                title: '本地回退',
                subtitle: '',
                infoText: '',
                modifiedText: '',
                hasMultipleEpisodes: false,
                hasSubtitle: false,
                scrapeLabel: '已刮削',
                networkCoverProvider: failed,
                localCoverProvider: local,
              ),
              const LibraryMediaItemViewData(
                id: 'placeholder',
                title: '占位回退',
                subtitle: '',
                infoText: '',
                modifiedText: '',
                hasMultipleEpisodes: true,
                hasSubtitle: false,
                scrapeLabel: '未刮削',
                networkCoverProvider: failed,
                localCoverProvider: failed,
              ),
            ]),
          ),
        ),
      ));
      await tester.pump();
      await tester.pump();

      expect(
        tester.widgetList<Image>(find.byType(Image)).any(
              (image) => identical(image.image, local),
            ),
        isTrue,
      );
      expect(find.byIcon(Icons.movie_outlined), findsOneWidget);
    });

    testWidgets('停止扫描后可重新扫描，不误报目录为空', (tester) async {
      var retried = false;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: LibraryMediaGrid(
            data: LibraryMediaGridViewData(
                currentPath: r'D:\', scanStopped: true),
            onRetry: () => retried = true,
          ),
        ),
      ));
      expect(find.text('没有发现视频文件'), findsNothing);
      expect(find.text('已停止扫描'), findsOneWidget);
      await tester.tap(find.text('重新扫描'));
      expect(retried, isTrue);
    });

    testWidgets('空目录保留选择文件夹入口', (tester) async {
      var picked = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LibraryMediaGrid(
              data: LibraryMediaGridViewData(currentPath: ''),
              onPickDirectory: () async => picked = true,
            ),
          ),
        ),
      );

      expect(find.text('请先设置本地文件目录'), findsOneWidget);
      await tester.tap(find.text('选择文件夹'));
      await tester.pump();
      expect(picked, isTrue);
    });
  });

  test('展示组件不依赖控制器、Modular、服务或仓储', () {
    const files = [
      'lib/features/library/presentation/library_path_bar.dart',
      'lib/features/library/presentation/library_media_grid.dart',
      'lib/features/library/presentation/library_source_menu.dart',
    ];
    for (final path in files) {
      final source = File(path).readAsStringSync();
      expect(source, isNot(contains('local_controller.dart')), reason: path);
      expect(source, isNot(contains('flutter_modular')), reason: path);
      expect(source, isNot(contains('/services/')), reason: path);
      expect(source, isNot(contains('/repositories/')), reason: path);
    }
  });

  test('LocalPage 实际组合三个媒体库展示组件', () {
    final source = File('lib/pages/local/local_page.dart').readAsStringSync();
    final viewDataBuilder = File(
      'lib/features/library/application/library_media_view_data_builder.dart',
    ).readAsStringSync();
    expect(source, contains('LibraryPathBar('));
    expect(source,
        contains('classificationControl: MediaClassificationReviewMenu('));
    expect(source, contains('LibrarySourceMenu('));
    expect(source, contains('LibrarySourceMenuViewData('));
    expect(
      source,
      matches(RegExp(
        r'enabled:\s*!localController\.isLoading\s*&&\s*'
        r'!localController\.isIndexingLibrary',
      )),
    );
    expect(
      RegExp(
        r'if \(localController\.isLoading \|\|\s*'
        r'localController\.isIndexingLibrary\) return;',
      ).allMatches(source),
      hasLength(2),
    );
    expect(source, contains('LibraryMediaGrid('));
    expect(source, contains('_mediaViewDataBuilder.build('));
    expect(viewDataBuilder, contains('heroTag: first.path'));
    expect(source, contains('trailingBuilder:'));
    expect(source, contains('PopupMenuButton<_LocalMediaAction>'));
    final menuStart = source.indexOf('Widget _localMediaMenu');
    final menuEnd = source.indexOf('Future<void> _copyGroupPath', menuStart);
    expect(menuStart, isNonNegative);
    expect(menuEnd, greaterThan(menuStart));
    final menuSource = source.substring(menuStart, menuEnd);
    expect(
      menuSource,
      contains(
        "key: const ValueKey<String>('local-media-action-surface')",
      ),
    );
    expect(menuSource, contains('type: MaterialType.transparency'));
    expect(menuSource, contains('minimumSize: const Size.square(32)'));
    expect(menuSource, contains('maximumSize: const Size.square(32)'));
    expect(menuSource, contains('iconSize: 16'));
    expect(source, contains('_LocalMediaAction.scrapeTmdb'));
    expect(source, contains('_LocalMediaAction.rematchTmdb'));
    expect(source, contains('TmdbMatchDialog<TmdbScrapeResult>'));
    expect(source, contains('仅更新看影音中的资料，不会修改本地文件'));
    expect(source, isNot(contains('TmdbScrapeOptionsSheet(')));
    expect(source, isNot(contains('TmdbMatchSheet(')));
  });
}

class _FailingImageProvider extends ImageProvider<_FailingImageProvider> {
  const _FailingImageProvider();

  @override
  Future<_FailingImageProvider> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<_FailingImageProvider>(this);

  @override
  ImageStreamCompleter loadImage(
    _FailingImageProvider key,
    ImageDecoderCallback decode,
  ) {
    return OneFrameImageStreamCompleter(
      Future<ImageInfo>.error(StateError('测试图片加载失败')),
    );
  }
}

import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/features/library/presentation/library_toolbar.dart';
import 'package:kanyingyin/features/library/presentation/library_toolbar_controls.dart';
import 'package:kanyingyin/theme/app_theme.dart';

void main() {
  testWidgets('菜单展开时保留高亮，减少动效取消过渡，Esc 返回触发键', (tester) async {
    var selected = false;
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.dark(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: true),
        child: child!,
      ),
      home: Scaffold(
        body: LibraryMenuButton<String>(
          tooltip: '操作',
          icon: const Icon(Icons.more_horiz),
          onSelected: (_) => selected = true,
          itemBuilder: (_) => const [
            PopupMenuItem(value: 'scan', child: Text('扫描')),
          ],
        ),
      ),
    ));
    final menu = find.byType(PopupMenuButton<String>);
    Color? buttonColor() => tester
        .widget<PopupMenuButton<String>>(menu)
        .style!
        .backgroundColor!
        .resolve({});
    final resting = buttonColor();
    expect(tester.widget<PopupMenuButton<String>>(menu).popUpAnimationStyle,
        AnimationStyle.noAnimation);
    await tester.tap(menu);
    await tester.pumpAndSettle();
    expect(buttonColor(), isNot(resting));
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('扫描'), findsNothing);
    expect(selected, isFalse);
    expect(buttonColor(), resting);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('扫描'), findsOneWidget);
    await tester.tap(find.text('扫描'));
    await tester.pumpAndSettle();
    expect(selected, isTrue);
  });

  testWidgets('窗口缩放换行保留搜索焦点和输入法草稿', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1280, 720);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    final changes = <String>[];
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: LibraryToolbar(
          title: '我的片库',
          icon: Icons.bookmark_outline,
          searchController: controller,
          onSearchChanged: changes.add,
        ),
      ),
    ));
    await tester.showKeyboard(find.byType(TextField));
    const draft = TextEditingValue(
      text: 'dian',
      selection: TextSelection.collapsed(offset: 4),
      composing: TextRange(start: 0, end: 4),
    );
    tester.testTextInput.updateEditingValue(draft);
    await tester.pump();
    for (final width in [390.0, 640.0, 960.0, 1280.0]) {
      tester.view.physicalSize = Size(width, 720);
      await tester.pumpAndSettle();
      expect(
          tester
              .widget<EditableText>(find.byType(EditableText))
              .focusNode
              .hasFocus,
          isTrue);
      expect(controller.value, draft);
      expect(changes, isEmpty);
    }
  });

  for (final width in [640.0, 1280.0]) {
    testWidgets('Windows 工具栏在 $width 宽和两倍文字下可搜索和清空', (tester) async {
      tester.view.physicalSize = Size(width, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final controller = TextEditingController();
      addTearDown(controller.dispose);
      var keyword = '';
      var refreshed = false;
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(platform: TargetPlatform.windows),
        builder: (context, child) => MediaQuery(
          data:
              MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(2)),
          child: child!,
        ),
        home: Scaffold(
          body: StatefulBuilder(builder: (context, setState) {
            return Column(children: [
              LibraryToolbar(
                title: '网盘媒体库',
                icon: Icons.video_library_outlined,
                count: 10000,
                searchController: controller,
                onSearchChanged: (value) => setState(() => keyword = value),
                onClearSearch: () => setState(() {
                  controller.clear();
                  keyword = '';
                }),
                refresh: IconButton(
                  tooltip: '刷新已有资料',
                  onPressed: () => refreshed = true,
                  icon: const Icon(Icons.refresh),
                ),
              ),
            ]);
          }),
        ),
      ));
      await tester.enterText(find.byType(TextField), '原始片名');
      await tester.pump(const Duration(milliseconds: 280));
      expect(keyword, '原始片名');
      final editable = tester
          .state<EditableTextState>(find.byType(EditableText))
          .renderEditable;
      expect(editable.size.height,
          greaterThanOrEqualTo(editable.preferredLineHeight),
          reason: '放大文字后的输入行不能被固定高度裁剪');
      await tester.tap(find.byTooltip('清空搜索'));
      await tester.pump();
      expect(keyword, isEmpty);
      expect(controller.text, isEmpty);
      await tester.tap(find.byTooltip('刷新已有资料'));
      expect(refreshed, isTrue);
      expect(tester.takeException(), isNull);
    });
  }
}

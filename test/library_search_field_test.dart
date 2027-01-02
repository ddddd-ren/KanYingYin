import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/features/library/presentation/library_search_field.dart';

void main() {
  late TextEditingController controller;
  late List<String> applied;

  Future<void> showSearch(WidgetTester tester) async {
    controller = TextEditingController();
    addTearDown(controller.dispose);
    applied = [];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: LibrarySearchField(
          controller: controller,
          decoration: const InputDecoration(hintText: '搜索作品'),
          onChanged: applied.add,
          onClear: () {
            controller.clear();
            applied.add('');
          },
        ),
      ),
    ));
    await tester.showKeyboard(find.byType(TextField));
  }

  void edit(WidgetTester tester, String value, {bool composing = false}) {
    tester.testTextInput.updateEditingValue(TextEditingValue(
      text: value,
      selection: TextSelection.collapsed(offset: value.length),
      composing:
          composing ? TextRange(start: 0, end: value.length) : TextRange.empty,
    ));
  }

  testWidgets('拼音组合期间不查，上屏中文单字后等待 280 毫秒', (tester) async {
    await showSearch(tester);
    for (final value in ['z', 'zh', 'zhong']) {
      edit(tester, value, composing: true);
      await tester.pump(const Duration(seconds: 1));
      expect(applied, isEmpty);
    }
    edit(tester, '中');
    await tester.pump(const Duration(milliseconds: 279));
    expect(applied, isEmpty);
    await tester.pump(const Duration(milliseconds: 1));
    expect(applied, ['中']);
  });

  testWidgets('上屏仅修改组合区也能检索，移动光标不重复触发', (tester) async {
    await showSearch(tester);
    edit(tester, '中文', composing: true);
    await tester.pump(const Duration(milliseconds: 400));
    edit(tester, '中文');
    await tester.pump(const Duration(milliseconds: 280));
    expect(applied, ['中文']);
    controller.selection = const TextSelection.collapsed(offset: 1);
    await tester.pump(const Duration(milliseconds: 400));
    expect(applied, ['中文']);
  });

  testWidgets('短英文保留输入和清空按钮，仅回车立即查，数字不受长度限制', (tester) async {
    await showSearch(tester);
    for (final value in ['A', 'Ab']) {
      edit(tester, value);
      await tester.pump(const Duration(seconds: 1));
      expect(applied, isEmpty);
      expect(find.byTooltip('清空搜索'), findsOneWidget);
    }
    await tester.testTextInput.receiveAction(TextInputAction.search);
    expect(applied, ['Ab']);
    await tester.enterText(find.byType(TextField), '7');
    await tester.pump(const Duration(milliseconds: 280));
    expect(applied, ['Ab', '7']);
  });

  testWidgets('英文连输只查最后一次，回车取消计时，清空立即恢复', (tester) async {
    await showSearch(tester);
    for (final value in ['abc', 'abcd', 'abcde']) {
      edit(tester, value);
      await tester.pump(const Duration(milliseconds: 180));
      expect(applied, isEmpty);
    }
    await tester.pump(const Duration(milliseconds: 100));
    expect(applied, ['abcde']);
    edit(tester, 'abcdef');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    expect(applied, ['abcde', 'abcdef']);
    await tester.pump(const Duration(seconds: 1));
    expect(applied, ['abcde', 'abcdef']);
    await tester.enterText(find.byType(TextField), '');
    expect(applied, ['abcde', 'abcdef', '']);
  });

  testWidgets('开始组合、退回短英文、点击清空、切换目录和离开页面均取消待查词', (tester) async {
    await showSearch(tester);
    edit(tester, '前一个搜索');
    edit(tester, 'zhong', composing: true);
    await tester.pump(const Duration(seconds: 1));
    expect(applied, isEmpty);
    edit(tester, 'abc');
    edit(tester, 'ab');
    await tester.pump(const Duration(seconds: 1));
    expect(applied, isEmpty);
    edit(tester, 'abc');
    await tester.pump();
    await tester.tap(find.byTooltip('清空搜索'));
    expect(controller.text, isEmpty);
    await tester.pump(const Duration(seconds: 1));
    await tester.enterText(find.byType(TextField), '切换目录');
    controller.clear();
    await tester.pump(const Duration(seconds: 1));
    await tester.enterText(find.byType(TextField), '离开页面');
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    expect(applied, ['']);
  });
}

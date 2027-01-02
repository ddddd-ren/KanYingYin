import 'dart:io';

import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/features/resource_search/seedhub.dart';
import 'package:kanyingyin/pages/cloud/resource_search/seedhub_surface.dart';

import 'support/magnet_fixture.dart';

void main() {
  testWidgets('缺少 WebView2 可重新检测，资料目录不可用时仍可手动粘贴磁力', (tester) async {
    var probes = 0;
    final session = SeedSession(
        availableVersion: () async => ++probes == 1 ? null : '159.0.0.0',
        supportDirectory: () async =>
            throw const FileSystemException('private-path'));
    final uri = SeedHub.search('样片');
    final result = session.read(uri);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: SeedHubSurface(session: session, uri: uri))));
    await tester.pumpAndSettle();
    expect(find.textContaining('未检测到 WebView2'), findsOneWidget);
    expect(find.text('获取 WebView2'), findsOneWidget);
    await tester.tap(find.text('重试启动'));
    await tester.pumpAndSettle();
    expect(probes, 2);
    expect(find.text('获取 WebView2'), findsNothing);
    expect(find.textContaining('无法创建搜索资料目录'), findsOneWidget);
    expect(find.textContaining('private-path'), findsNothing);
    await tester.enterText(
        find.byType(TextField), 'https://example.invalid/share/123');
    await tester.tap(find.text('使用磁力'));
    await tester.pumpAndSettle();
    expect(find.textContaining('仅支持一条有效'), findsOneWidget);
    await tester.enterText(find.byType(TextField), fixtureLink.url);
    await tester.tap(find.text('使用磁力'));
    await tester.pumpAndSettle();
    expect((await result)?['link'], fixtureLink.url);
    await tester.pumpWidget(const SizedBox.shrink());
    session.dispose();
  });

  testWidgets('运行时检测异常提示初始化故障，允许重新启动和取消', (tester) async {
    final session =
        SeedSession(availableVersion: () async => throw StateError('private'));
    final uri = SeedHub.search('样片');
    final result = session.read(uri);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: SeedHubSurface(session: session, uri: uri))));
    await tester.pumpAndSettle();
    expect(find.textContaining('WebView2 初始化失败'), findsOneWidget);
    expect(find.text('获取 WebView2'), findsNothing);
    expect(find.byTooltip('在浏览器中打开'), findsOneWidget);
    await tester.tap(find.byTooltip('取消读取'));
    await tester.pumpAndSettle();
    expect(await result, isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    session.dispose();
  });
}

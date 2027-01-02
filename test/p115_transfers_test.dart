import 'dart:convert';

import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/features/library/application/media_library_category.dart';
import 'package:kanyingyin/features/resource_search/magnet_transfers.dart';
import 'package:kanyingyin/features/resource_search/seed_artwork.dart';
import 'package:kanyingyin/features/settings/application/typed_settings.dart';
import 'package:kanyingyin/modules/cloud/cloud_source.dart';
import 'package:kanyingyin/pages/cloud/resource_search/resource_search_page.dart';
import 'package:kanyingyin/services/cloud/core/cloud_core.dart';

import 'support/magnet_fixture.dart';
import 'support/p115_fixture.dart';

void main() {
  late MagnetFixture f;
  late P115Fixture remote;
  MagnetTransfers create() => MagnetTransfers(
        settings: f.settings,
        sources: f.sources,
        credentials: f.credentials,
        clientFactory: (_) => f.api,
        p115ApiFactory: remote.api,
        refreshSource: (id) async {
          f.scans.add(id);
          if (f.failIndex) throw StateError('模拟换源失败');
        },
      );
  setUp(() async {
    f = MagnetFixture();
    await f.initialize();
    remote = P115Fixture();
    await f.sources.save(p115Source);
    await f.credentials.write(p115Source.id, p115Credential);
    f.transfers.dispose();
    f.transfers = create();
  });
  tearDown(() => f.dispose());

  Future<MagnetJob> submit({MagnetJob? retry, bool autoIndex = true}) =>
      f.transfers.submit115(
          source: p115Source,
          directory: p115Directory,
          link: fixtureLink,
          title: '示例作品',
          autoIndex: autoIndex,
          retry: retry);
  void accepted() => remote.respond([
        {
          'state': true,
          'code': 0,
          'info_hash': fixtureHash.toUpperCase(),
          'url': fixtureLink.url
        },
      ]);
  void status(int state,
          {String directory = '88',
          int page = 1,
          int pages = 1,
          int percent = 0,
          String? fileId}) =>
      remote.respond({
        'page': page,
        'page_count': pages,
        'tasks': [
          {
            'status': state,
            'info_hash': fixtureHash.toUpperCase(),
            'wp_path_id': directory,
            'file_id': fileId,
            'percentDone': percent
          },
        ],
      });

  test('夸克与 115 分开记忆分类目录，旧记录仍按夸克恢复', () async {
    for (final category in MediaLibraryCategory.values) {
      final selected = CloudRemoteRef(
          id: '${category.index + 1}', path: '/${category.label}');
      await f.transfers.remember(p115Source, category, selected);
      expect(
          f.transfers.directoryFor(fixtureSource, category), fixtureDirectory);
    }
    for (final category in MediaLibraryCategory.values) {
      expect(f.transfers.directoryFor(p115Source, category)?.path,
          '/${category.label}');
    }
    final original = await f.submit();
    final legacy = original.toJson()..remove('provider');
    expect(MagnetJob.restore(legacy).provider, CloudSourceType.quark);
    expect(await f.controller.load(), isTrue);
    expect(f.controller.isMagnetSourceUsable(p115Source), isTrue);
    expect(f.controller.isQuarkSourceUsable(p115Source.id), isFalse);
    await f.credentials.delete(p115Source.id);
    await f.controller.load();
    expect(f.controller.isMagnetSourceUsable(p115Source), isFalse);
    expect((await submit()).stage, MagnetStage.failed);
    expect(remote.requests, isEmpty);
  });

  test('整包只提交一次，重启后查进度，核对相同任务、目录及文件 ID 再入库', () async {
    accepted();
    final pending = submit();
    await expectLater(submit(), throwsFormatException);
    final job = await pending;
    expect(job.stage, MagnetStage.queued);
    expect(job.files, isEmpty);
    expect(job.taskId, fixtureHash);
    expect(f.api.submissions, 0);
    final first = remote.requests.single;
    expect(first.uri.toString(),
        'https://proapi.115.com/open/offline/add_task_urls');
    expect(first.contentType, startsWith('multipart/form-data'));
    expect(remote.bodies.single, contains('name="wp_path_id"\r\n\r\n88'));
    expect(remote.bodies.single,
        contains('name="urls"\r\n\r\n${fixtureLink.url}'));
    status(2, page: 1, pages: 2, directory: '89', fileId: '66');
    status(1, page: 2, pages: 2, percent: 61);
    await f.transfers.refresh(job);
    expect(job.percent, 61);
    expect(job.stage, MagnetStage.running);
    expect(remote.requests.last.uri.queryParameters['page'], '2');
    final history =
        jsonEncode(f.settings.values[SettingBoxKey.quarkMagnetHistory]);
    for (final sensitive in [
      'magnet:',
      'sample-access',
      'sample-refresh',
      'example-app'
    ]) {
      expect(history, isNot(contains(sensitive)));
    }
    f.transfers.dispose();
    f.transfers = create();
    final restored = f.transfers.jobs.single;
    expect(restored.provider, CloudSourceType.p115);
    expect(restored.percent, 61);
    status(2, fileId: '66');
    remote.files([
      {'fid': '67', 'fc': 1, 'fn': '示例作品.mkv', 'fs': 990}
    ]);
    await f.transfers.refresh(restored);
    expect(restored.stage, MagnetStage.checking);
    expect(f.scans, isEmpty);
    remote
      ..files([
        {'fid': '66', 'fc': '0', 'fn': '示例作品'}
      ])
      ..respond(
          {'file_id': '66', 'file_category': '0', 'count': 0, 'size_byte': 0});
    await f.transfers.refresh(restored);
    expect(f.scans, isEmpty);
    remote
      ..files([
        {'fid': '66', 'fc': '0', 'fn': '示例作品'}
      ])
      ..respond({
        'file_id': '66',
        'file_category': '0',
        'count': 3,
        'size_byte': 8000
      });
    f.failIndex = true;
    await f.transfers.refresh(restored);
    expect(restored.stage, MagnetStage.indexFailed);
    f.failIndex = false;
    remote
      ..files([
        {'fid': '66', 'fc': '0', 'fn': '示例作品'}
      ])
      ..respond({
        'file_id': '66',
        'file_category': '0',
        'count': 3,
        'size_byte': 8000
      });
    await Future.wait(
        [f.transfers.refresh(restored), f.transfers.refresh(restored)]);
    expect(restored.stage, MagnetStage.indexed);
    expect(f.scans, [p115Source.id, p115Source.id]);
    expect((await f.sources.getById(p115Source.id))!.remoteRoots,
        [p115Source.remoteRoots.first, p115Directory]);
    expect(remote.requests.where((r) => r.method == 'POST'), hasLength(1));
  });

  test('配额耗尽、单条拒绝和远端失败能手动重试，关闭入库只核对文件', () async {
    remote.respond({'count': 120, 'surplus': 27, 'used': 93});
    expect(await f.transfers.quota115(p115Source.id), 27);
    remote.respond([
      {'state': false, 'code': 1000012, 'message': '不会展示服务端正文'}
    ]);
    final failed = await submit();
    expect(failed.stage, MagnetStage.failed);
    expect(failed.notice, '115 云下载配额已用完');
    accepted();
    final second = await submit(retry: failed);
    status(-1);
    await f.transfers.refresh(second);
    expect(second.stage, MagnetStage.failed);
    accepted();
    final last = await submit(retry: second, autoIndex: false);
    status(2, fileId: '51');
    remote.files([
      {'fid': 51, 'fc': 1, 'fs': '18', 'fn': '样片.mkv'}
    ]);
    await f.transfers.refresh(last);
    expect(last.stage, MagnetStage.saved);
    expect(f.scans, isEmpty);
    expect(await f.sources.getById(p115Source.id), p115Source);
  });

  test('不明确的提交结果禁止自动重发，来源停用后不能查询或写入', () async {
    remote.respond([
      {'state': true, 'code': 0, 'info_hash': ''}
    ]);
    final job = await submit();
    expect(job.stage, MagnetStage.uncertain);
    expect(job.notice, contains('115'));
    await f.transfers.refresh(job);
    await expectLater(submit(), throwsFormatException);
    await f.sources.save(p115Source.copyWith(enabled: false));
    final retry = await submit(retry: job);
    expect(retry.stage, MagnetStage.failed);
    expect(remote.requests, hasLength(1));
    expect(f.scans, isEmpty);
  });

  test('保存位置的 ID 和路径不一致时不向根目录误投，损坏的进度不恢复', () async {
    await expectLater(
      f.transfers.submit115(
        source: p115Source,
        directory: const CloudRemoteRef(id: '0', path: '/电影'),
        link: fixtureLink,
        title: '示例作品',
        autoIndex: true,
      ),
      throwsA(isA<CloudDriveException>()),
    );
    expect(remote.requests, isEmpty);
    accepted();
    final job = await submit();
    expect(() => MagnetJob.restore(job.toJson()..['percent'] = 101),
        throwsFormatException);
  });

  testWidgets('资源搜索切换到 115，确认前仅查配额，提交后展示进度', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1100, 820);
    addTearDown(tester.view.reset);
    await f.transfers
        .remember(p115Source, MediaLibraryCategory.movie, p115Directory);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ResourceSearchPage(
      artwork: SeedArtwork(readImage: (_) async => null),
      controller: f.controller,
      transfers: f.transfers,
      read: (_) async => throw StateError('手动磁力不访问站点'),
    ))));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, fixtureLink.url);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    await tester.tap(find.byType(DropdownButton<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('115 网盘').last);
    await tester.pumpAndSettle();
    expect(find.text('整包云下载'), findsOneWidget);
    expect(find.text('解析并选择文件'), findsNothing);
    remote.respond({'surplus': 0});
    await tester.tap(find.text('整包云下载'));
    await tester.pumpAndSettle();
    expect(find.text('云下载剩余配额 0 次'), findsOneWidget);
    expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, '确认云下载'))
            .onPressed,
        isNull);
    remote.respond({'surplus': 8});
    await tester.tap(find.byTooltip('刷新配额'));
    await tester.pumpAndSettle();
    expect(find.text('云下载剩余配额 8 次'), findsOneWidget);
    expect(find.textContaining('包含包内所有文件'), findsOneWidget);
    expect(remote.requests.every((r) => r.method == 'GET'), isTrue);
    accepted();
    await tester.tap(find.text('确认云下载'));
    await tester.pumpAndSettle();
    expect(f.transfers.jobs.single.stage, MagnetStage.queued);
    expect(f.api.previews, 0);
    expect(f.api.submissions, 0);
    remote.respond({'surplus': 7});
    await tester.tap(find.text('转存任务'));
    await tester.pumpAndSettle();
    expect(find.textContaining('云下载剩余配额 7 次'), findsOneWidget);
    status(1, percent: 43);
    await tester.tap(find.text('刷新'));
    await tester.pumpAndSettle();
    expect(find.textContaining('43%'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    f.transfers.dispose();
    f.transfers = MagnetTransfers(
        settings: FixtureSettings(),
        sources: f.sources,
        credentials: f.credentials,
        refreshSource: (_) async {});
  });
}

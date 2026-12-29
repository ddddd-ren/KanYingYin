import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/features/library/application/media_library_category.dart';
import 'package:kanyingyin/features/resource_search/magnet_transfers.dart';
import 'package:kanyingyin/features/settings/application/typed_settings.dart';
import 'package:kanyingyin/modules/cloud/cloud_source.dart';
import 'package:kanyingyin/modules/cloud/quark/quark_magnet.dart';
import 'package:kanyingyin/services/cloud/core/cloud_core.dart';

import 'support/magnet_fixture.dart';

void main() {
  late MagnetFixture f;
  const other = CloudRemoteRef(id: 'anime', path: '/动漫');
  setUp(() async {
    f = MagnetFixture();
    await f.initialize();
  });
  tearDown(() => f.dispose());

  test('按账号和分类独立记忆，临时目录不改变分享转存默认值', () async {
    final manager = f.transfers;
    await manager.remember(fixtureSource, MediaLibraryCategory.anime, other);
    expect(
        manager.directoryFor(fixtureSource, MediaLibraryCategory.anime), other);
    expect(manager.directoryFor(fixtureSource, MediaLibraryCategory.movie),
        fixtureDirectory);
    const second = CloudSource(
        id: 'two',
        name: '夸克二',
        type: CloudSourceType.quark,
        rootPaths: [],
        baseUrl: '');
    expect(manager.directoryFor(second, MediaLibraryCategory.anime), isNull);
    final job = await f.submit(directory: other, auto: false);
    expect(f.api.destination, other.id);
    f.api
      ..remote = MagnetRemoteState.completed
      ..visible = true;
    await manager.refresh(job);
    expect(job.stage, MagnetStage.saved);
    expect(f.scans, isEmpty);
    expect(await f.sources.getById('fixture'), fixtureSource);
  });

  test('重复点击只提交一次，目标、来源、已选文件参与去重', () async {
    final first = f.submit(selection: {8});
    await expectLater(f.submit(), throwsFormatException);
    final submitted = await first;
    expect(submitted.stage, MagnetStage.queued);
    expect(f.api.submissions, 1);
    await f.submit(selection: {2});
    await f.submit(directory: other);
    expect(f.api.submissions, 3);
    expect(f.scans, isEmpty);
    final raw = jsonEncode(f.settings.values);
    for (final value in [
      'temporary-fixture-token',
      'local-fixture-cookie',
      'magnet:',
      'sidhub.cc'
    ]) {
      expect(raw, isNot(contains(value)));
    }
  });

  test('重启恢复任务，不重发，夸克完成后必须核对到文件才能触发入库', () async {
    await f.submit(directory: other);
    f.transfers.dispose();
    final history = f.settings.values[SettingBoxKey.quarkMagnetHistory] as List;
    f.settings.values[SettingBoxKey.quarkMagnetHistory] = [
      {'hash': 'bad'},
      ...history
    ];
    f.transfers = f.createTransfers();
    final job = f.transfers.jobs.single;
    expect(job.taskId, 'fixture-1');
    f.api.remote = MagnetRemoteState.running;
    await f.transfers.refresh(job);
    expect(job.stage, MagnetStage.running);
    f.api.remote = MagnetRemoteState.completed;
    await f.transfers.refresh(job);
    expect(job.stage, MagnetStage.checking);
    expect(f.scans, isEmpty);
    expect((await f.sources.getById('fixture'))!.rootPaths, ['/电影']);
    f.api.visible = true;
    await Future.wait([f.transfers.refresh(job), f.transfers.refresh(job)]);
    expect(f.api.submissions, 1);
    expect(f.scans, ['fixture']);
    expect(job.stage, MagnetStage.indexed);
    final updated = (await f.sources.getById('fixture'))!;
    expect(updated.remoteRoots, [fixtureRoot, other]);
    expect(updated.defaultTransferDirectory, fixtureDirectory);
    await f.transfers.refresh(job);
    expect(f.scans, hasLength(1));
  });

  test('已保存的任务只重试入库，不重复添加子目录或重复提交', () async {
    f.failIndex = true;
    final job = await f.submit();
    f.api
      ..visible = true
      ..remote = MagnetRemoteState.completed;
    await f.transfers.refresh(job);
    expect(job.stage, MagnetStage.indexFailed);
    expect((await f.sources.getById('fixture'))!.remoteRoots, [fixtureRoot]);
    f.failIndex = false;
    await f.transfers.refresh(job);
    expect(f.scans, hasLength(2));
    expect(f.api.submissions, 1);
    expect(job.stage, MagnetStage.indexed);
    await expectLater(f.submit(), throwsFormatException);
  });

  test('目标与已收录目录同名而 ID 已变时修复目录，不覆盖分享默认位置', () async {
    const recreated = CloudRemoteRef(id: 'new-id', path: '/电影');
    final job = await f.submit(directory: recreated);
    f.api
      ..visible = true
      ..remote = MagnetRemoteState.completed;
    await f.transfers.refresh(job);
    final source = (await f.sources.getById('fixture'))!;
    expect(source.remoteRoots, [recreated]);
    expect(source.defaultTransferDirectory, fixtureDirectory);
    expect(job.stage, MagnetStage.indexed);
  });

  test('写入本地记录失败不提交，提交超时需人工核对，查询异常不重发', () async {
    f.settings.failWrite = true;
    await expectLater(f.submit(), throwsFormatException);
    expect(f.api.submissions, 0);
    f.settings.failWrite = false;
    f.api.submitError = const CloudDriveException(CloudDriveErrorType.timeout);
    final unknown = await f.submit();
    expect(unknown.stage, MagnetStage.uncertain);
    await expectLater(f.submit(), throwsFormatException);
    expect(f.api.submissions, 1);
    f.api.submitError = null;
    final next = await f.submit(retry: unknown);
    expect(f.transfers.jobs.single, next);
    f.api.queryError = const CloudDriveException(CloudDriveErrorType.network);
    for (var i = 0; i < 3; i++) {
      await f.transfers.refresh(next);
    }
    expect(next.stage, MagnetStage.paused);
    f.api
      ..queryError = null
      ..remote = MagnetRemoteState.failed;
    await f.transfers.refresh(next);
    expect(next.stage, MagnetStage.failed);
    expect(f.api.submissions, 2);
    expect(f.scans, isEmpty);
  });

  test('来源被禁用、切换供应商或凭据失效后不会发送任务', () async {
    await f.sources.save(fixtureSource.copyWith(enabled: false));
    expect((await f.submit()).stage, MagnetStage.failed);
    await f.sources.save(const CloudSource(
        id: 'fixture',
        name: '其他来源',
        type: CloudSourceType.baidu,
        rootPaths: [],
        baseUrl: ''));
    await expectLater(
        f.transfers.connect('fixture'), throwsA(isA<CloudDriveException>()));
    await f.sources.save(fixtureSource);
    await f.credentials.delete('fixture');
    expect((await f.submit()).stage, MagnetStage.failed);
    expect(f.api.submissions, 0);
  });
}

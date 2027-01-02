import 'dart:async';
import 'package:flutter/gestures.dart'
    show kSecondaryMouseButton, PointerDeviceKind;

import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/features/library/application/media_card_info.dart';
import 'package:kanyingyin/features/library/application/media_library_user_state_repository.dart';
import 'package:kanyingyin/features/library/presentation/immersive_media_card.dart';
import 'package:kanyingyin/features/settings/application/typed_settings.dart';
import 'package:kanyingyin/modules/cloud/cloud_file_entry.dart';
import 'package:kanyingyin/modules/cloud/cloud_source.dart';
import 'package:kanyingyin/modules/cloud/cloud_work_tmdb_record.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resource_playback_request.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resources_controller.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resources_page.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_unified_collection.dart';
import 'package:kanyingyin/repositories/cloud_hidden_video_repository.dart';
import 'package:kanyingyin/repositories/cloud_media_index_repository.dart';
import 'package:kanyingyin/repositories/cloud_media_tag_repository.dart';
import 'package:kanyingyin/repositories/cloud_resource_tmdb_repository.dart';
import 'package:kanyingyin/repositories/cloud_source_repository.dart';
import 'package:kanyingyin/repositories/cloud_work_tmdb_repository.dart';
import 'package:kanyingyin/services/cloud/cloud_credential_store.dart';
import 'package:kanyingyin/services/cloud/cloud_drive_client.dart';
import 'package:kanyingyin/services/cloud/cloud_media_indexer.dart';
import 'package:kanyingyin/services/cloud/cloud_media_tree_resolver.dart';
import 'package:kanyingyin/services/cloud/cloud_playback_resolver.dart';
import 'package:kanyingyin/services/cloud/cloud_video_info.dart';
import 'package:kanyingyin/services/cloud/cloud_video_info_probe.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_subject.dart';
import 'package:kanyingyin/services/cloud/cloud_provider_registry.dart';
import 'package:kanyingyin/services/cloud/cloud_remote_ref.dart';
import 'package:kanyingyin/services/cloud/cloud_source_badge.dart';
import 'package:kanyingyin/services/cloud/cloud_work_tmdb_coordinator.dart';

const _a = CloudSource(
    id: 'a',
    type: CloudSourceType.quark,
    name: '主账号',
    baseUrl: '',
    rootPaths: ['/电影']);
const _b = CloudSource(
    id: 'b',
    type: CloudSourceType.p115,
    name: '家庭账号',
    baseUrl: '',
    rootPaths: ['/电影']);
const _movie = '云海.2025.2160p.HDR.mkv';

class _Settings extends Fake implements TypedSettings {
  final data = <String, Object?>{};
  bool failWrites = false;
  @override
  Object? readRaw(String key, {Object? defaultValue}) =>
      data[key] ?? defaultValue;
  @override
  Future<void> write<T>(String key, T value) async {
    if (failWrites) throw StateError('测试写入失败');
    data[key] = value;
  }
}

class _Probe extends Fake implements CloudVideoInfoProbe {
  final targets = <CloudPlaybackTarget>[];
  @override
  Future<CloudVideoInfo> read(
    CloudPlaybackTarget target, {
    required Future<CloudResolvedPlayback> Function(CloudPlaybackTarget)
        resolve,
    required bool Function() isCurrent,
    String? proxy,
  }) async {
    expect(isCurrent(), isTrue);
    targets.add(target);
    return const CloudVideoInfo(
        width: 1920, height: 1080, codec: 'H265', bitDepth: 10, hasAac: true);
  }
}

class _Drive extends Fake implements CloudDriveClient {
  _Drive(this.id, this.file);
  final String id;
  final String file;
  String root = '/电影';
  int extra = 0;
  List<String> additionalEpisodes = const [];
  int reads = 0;
  bool offline = false;
  bool rateLimited = false;
  Completer<void>? delay;
  List<CloudFileEntry> get entries => [
        for (final name in additionalEpisodes)
          CloudFileEntry(
              id: name,
              remotePath: '$root/$name',
              name: name,
              size: 1 << 30,
              modifiedAt: null,
              isDirectory: false),
        for (var i = 0; i < extra; i++)
          CloudFileEntry(
              id: 'more-$i',
              remotePath: '$root/海岸${String.fromCharCode(0x4e00 + i)}.mkv',
              name: '海岸${String.fromCharCode(0x4e00 + i)}.mkv',
              size: 5 << 30,
              modifiedAt: null,
              isDirectory: false),
        CloudFileEntry(
            id: 'same-id',
            remotePath: '$root/$file',
            name: file,
            size: (id == 'a' ? 100 : 130) << 30,
            modifiedAt: DateTime.utc(id == 'a' ? 2024 : 2025),
            isDirectory: false),
        if (root == '/云海')
          CloudFileEntry(
              id: 'episode-2',
              remotePath: '$root/${file.replaceAll('E01', 'E02')}',
              name: file.replaceAll('E01', 'E02'),
              size: 1 << 30,
              modifiedAt: null,
              isDirectory: false),
        CloudFileEntry(
            id: '$id-subtitle',
            remotePath: '$root/${file.replaceAll('.mkv', '.srt')}',
            name: file.replaceAll('.mkv', '.srt'),
            size: 123,
            modifiedAt: null,
            isDirectory: false),
      ];
  @override
  Future<List<CloudFileEntry>> listDirectory(CloudRemoteRef directory) async {
    reads++;
    await delay?.future;
    if (rateLimited) {
      throw const CloudDriveException(CloudDriveErrorType.rateLimited);
    }
    if (offline) {
      throw const CloudDriveException(CloudDriveErrorType.authentication);
    }
    return entries;
  }

  @override
  Future<void> close() async {}
}

class _Library {
  _Library({String first = _movie, String second = _movie})
      : a = _Drive('a', first),
        b = _Drive('b', second);
  final _Drive a;
  final _Drive b;
  final settings = _Settings();
  final probe = _Probe();
  final sources = CloudSourceRepository(
      storage: MemoryCloudSourceStorage(),
      credentialStore: MemoryCloudCredentialStore());
  final index =
      CloudMediaIndexRepository(storage: MemoryCloudMediaIndexStorage());
  final metadata =
      CloudWorkTmdbRepository(storage: MemoryCloudWorkTmdbStorage());
  final plays = <CloudResourcePlaybackRequest>[];
  late final controller = CloudResourcesController(
      repository: sources,
      credentialStore: MemoryCloudCredentialStore(),
      mediaIndexRepository: index,
      workTmdbRepository: metadata,
      mediaTagRepository:
          CloudMediaTagRepository(storage: MemoryCloudMediaTagStorage()),
      hiddenVideoRepository:
          CloudHiddenVideoRepository(storage: MemoryCloudHiddenVideoStorage()),
      workTmdbCoordinator: CloudWorkTmdbCoordinator(
          repository: metadata,
          legacyRepository: CloudResourceTmdbRepository(
              storage: MemoryCloudResourceTmdbStorage()),
          indexRepository: index,
          serviceFactory: (_) => throw StateError('不走网络'),
          apiKeyProvider: () => ''),
      providerRegistry: CloudProviderRegistry(clientFactories: {
        CloudSourceType.quark: (_, __, ___) => a,
        CloudSourceType.p115: (_, __, ___) => b,
        CloudSourceType.baidu: (_, __, ___) => b,
        CloudSourceType.openList: (source, _, __) => source.id == a.id ? a : b,
      }),
      minRecognizedVideoSizeBytesProvider: () => 0);

  Future<void> prepare(
      {bool match = false,
      double confidence = 1,
      TmdbMatchOrigin origin = TmdbMatchOrigin.legacyUnknown,
      int? episodeCount,
      bool series = false,
      bool hasCatalog = true,
      bool skipSecondMatch = false,
      List<String> genres = const ['科幻'],
      int secondId = 91}) async {
    if (series) {
      a.root = b.root = '/云海';
    }
    await sources.save(_a.copyWith(rootPaths: [a.root]));
    await sources.save(_b.copyWith(rootPaths: [b.root]));
    await sources.save(const CloudSource(
        id: 'disabled',
        type: CloudSourceType.baidu,
        name: '未启用',
        baseUrl: '',
        rootPaths: ['/电影'],
        enabled: false));
    if (match) {
      for (final drive in [a, if (!skipSecondMatch) b]) {
        final tree = const CloudMediaTreeResolver().resolve(
            sourceId: drive.id,
            configuredRoots: [drive.root],
            directoryEntries: {drive.root: drive.entries},
            minSizeBytes: 0);
        final work = tree.works.single;
        await metadata.upsert(CloudWorkTmdbRecord.matched(
            sourceId: drive.id,
            workKey: work.workKey,
            workRootId: work.root.id,
            workRootPath: work.root.remotePath,
            remoteName: work.remoteName,
            checkedAt: DateTime.utc(2026),
            tmdbMatchOrigin: drive == a ? TmdbMatchOrigin.automatic : origin,
            metadata: TmdbMetadata(
                id: drive == a ? 91 : secondId,
                mediaType: series ? TmdbMediaType.tv : TmdbMediaType.movie,
                title: '云海',
                genres: genres,
                language: 'zh-CN',
                matchedAt: DateTime.utc(2026),
                seasons: [
                  if (episodeCount != null)
                    TmdbSeasonMetadata(
                        id: 71,
                        seasonNumber: 1,
                        name: '第一季',
                        episodeCount: episodeCount)
                  else if (series && hasCatalog)
                    for (var number = 1; number <= 4; number++)
                      TmdbSeasonMetadata(
                          id: 70 + number,
                          seasonNumber: number,
                          name: '第 $number 季',
                          episodeCount: 3),
                ],
                matchConfidence:
                    drive == a && episodeCount == null ? 1 : confidence)));
      }
    }
    addTearDown(controller.dispose);
  }

  Future<void> show(WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 880);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(MaterialApp(
        home: CloudResourcesPage(
            controller: controller,
            settings: settings,
            videoInfoProbe: probe,
            userStateRepository: MediaLibraryUserStateRepository(
                storage: MemoryMediaLibraryUserStateStorage()),
            onPlayRequest: plays.add)));
    await tester.pumpAndSettle();
  }
}

void main() {
  const sheetKey = ValueKey('cloud-resource-episode-sheet');
  Finder sheetTiles() => find.descendant(
      of: find.byKey(sheetKey), matching: find.byType(ListTile));

  testWidgets('显示方式或合并设置保存失败时恢复原选择并给出重试提示', (tester) async {
    final lib = _Library(first: '云海.S03E01.mkv', second: '云海.S04E01.mkv');
    await lib.prepare(match: true, series: true);
    await lib.show(tester);
    lib.settings.failWrites = true;
    final mode = find.byKey(const ValueKey('cloud-display-mode'));
    await tester.tap(mode);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('cloud-display-collection')));
    await tester.pumpAndSettle();
    expect(find.text('显示方式保存失败，已恢复原设置，请重试'), findsOneWidget);
    expect(find.byType(ImmersiveMediaCard), findsNWidgets(2));
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('更多网盘操作'));
    await tester.pumpAndSettle();
    final merge = find.ancestor(
        of: find.text('合并相同作品'),
        matching:
            find.byWidgetPredicate((widget) => widget is CheckedPopupMenuItem));
    await tester.tap(merge);
    await tester.pumpAndSettle();
    expect(find.text('合并设置保存失败，已恢复原设置，请重试'), findsOneWidget);
    await tester.tap(find.byTooltip('更多网盘操作'));
    await tester.pumpAndSettle();
    expect((tester.widget(merge) as CheckedPopupMenuItem).checked, isTrue);
    expect([lib.a.reads, lib.b.reads], [1, 1]);
  });

  testWidgets('Windows 启动恢复各盘完整索引，不逐盘重扫，手动刷新仍能发现新片', (tester) async {
    final lib = _Library();
    await lib.prepare();
    final indexer = CloudMediaIndexer(repository: lib.index);
    await indexer.scan(source: _a, client: lib.a);
    await indexer.scan(source: _b, client: lib.b);
    lib.b.extra = 1;
    await lib.show(tester);
    expect([lib.a.reads, lib.b.reads], [1, 1]);
    expect(lib.controller.ownerForSource('a')!.entries, hasLength(1));
    final peer = lib.controller.ownerForSource('b')!;
    expect(peer.entries, hasLength(1));
    await peer.refresh();
    await tester.pumpAndSettle();
    expect([lib.a.reads, lib.b.reads], [1, 2]);
    expect(peer.entries, hasLength(2));
  });

  testWidgets('Windows 启动只扫描配置变动的盘，已完整扫描的空目录继续使用缓存', (tester) async {
    final lib = _Library();
    await lib.prepare();
    await lib.index.replaceSource(
        'a', const [], const {}, const {'/电影': []}, const ['/电影']);
    await CloudMediaIndexer(repository: lib.index)
        .scan(source: _b, client: lib.b);
    lib.b.root = '/新目录';
    await lib.sources.save(_b.copyWith(rootPaths: [lib.b.root]));
    await lib.show(tester);
    expect([lib.a.reads, lib.b.reads], [0, 2]);
    expect(lib.controller.ownerForSource('a')!.entries, isEmpty);
    expect(lib.controller.ownerForSource('b')!.entries.single.remotePath,
        startsWith('/新目录/'));
  });

  testWidgets('Windows 启动发现子目录尚未建立索引时仍会扫描', (tester) async {
    final lib = _Library();
    await lib.prepare();
    const child = CloudFileEntry(
        id: 'child',
        remotePath: '/电影/未完成',
        name: '未完成',
        size: 0,
        modifiedAt: null,
        isDirectory: true);
    await lib.index.replaceSource('a', const [], const {}, const {
      '/电影': [child]
    }, const [
      '/电影'
    ]);
    await lib.show(tester);
    expect([lib.a.reads, lib.b.reads], [1, 1]);
    expect(lib.controller.ownerForSource('a')!.entries, hasLength(1));
  });

  testWidgets('海报进入三版本选集，切换高亮、读取信息、记忆和播放对应同一版本', (tester) async {
    final lib = _Library(first: '云海.S01E01.1080p.mkv', second: '云海.S02E01.mkv');
    lib.a.additionalEpisodes = ['云海.S01E01.2160p.mkv', '云海.S01E01.576p.mkv'];
    await lib.prepare(match: true, series: true);
    await lib.show(tester);
    final card = find.byType(ImmersiveMediaCard).first;
    final chips = find.descendant(
        of: find.byKey(sheetKey), matching: find.byType(ChoiceChip));
    await tester.tap(card);
    await tester.pumpAndSettle();
    expect(chips, findsNWidgets(3));
    expect(find.text('记住此版本'), findsOneWidget);
    expect(find.text('读取媒体信息'), findsOneWidget);
    for (var i = 0; i < 3; i++) {
      final chip = tester.widget<ChoiceChip>(chips.at(i));
      expect((chip.label as Text).data, startsWith('版本 ${i + 1} · '));
      expect(chip.selected, i == 0);
    }
    for (final index in [1, 2]) {
      await tester.ensureVisible(chips.at(index));
      await tester.tap(chips.at(index));
      await tester.pumpAndSettle();
      final selected = tester.widget<ChoiceChip>(chips.at(index));
      expect(selected.selected, isTrue);
      expect(
          tester.widgetList<ChoiceChip>(chips).where((chip) => chip.selected),
          hasLength(1));
      final label = (selected.label as Text).data!;
      final resolution = RegExp(r'(2160|576)P').firstMatch(label)!.group(1)!;
      final file = '云海.S01E01.${resolution}p.mkv';
      await tester.tap(find.text('读取媒体信息'));
      await tester.pumpAndSettle();
      expect(lib.probe.targets.last.remoteId, file);
      await tester.ensureVisible(sheetTiles().first);
      await tester.tap(sheetTiles().first);
      await tester.pumpAndSettle();
      expect(lib.plays.last.targets.first.remoteId, file);
      expect(lib.plays.last.selectedStableId, contains(file));
      await tester.tap(card);
      await tester.pumpAndSettle();
      expect(tester.widget<ChoiceChip>(chips.at(index)).selected, isTrue);
    }
    expect(lib.plays, hasLength(2));
    expect(lib.probe.targets.map((target) => target.remoteId).toSet(),
        hasLength(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('单盘多版本直接选集，读取所选版本并记住共享补集的播放列表', (tester) async {
    final lib = _Library(first: '云海.S01E01.1080p.mkv', second: '云海.S02E01.mkv');
    lib.a.additionalEpisodes = ['云海.S01E01.2160p.mkv'];
    await lib.prepare(match: true, series: true);
    await lib.show(tester);
    final card = find.byType(ImmersiveMediaCard).first;
    await tester.tap(card);
    await tester.pumpAndSettle();
    expect(find.text('选择播放版本'), findsNothing);
    expect(find.byKey(sheetKey), findsOneWidget);
    final high = find.widgetWithText(ChoiceChip, '版本 2 · 云海 · 2160P');
    expect(high, findsOneWidget);
    await tester.tap(high);
    await tester.pumpAndSettle();
    await tester.tap(find.text('读取媒体信息'));
    await tester.pumpAndSettle();
    expect(lib.probe.targets.single.remotePath, contains('2160p'));
    expect(sheetTiles(), findsNWidgets(2));
    expect(find.textContaining('共享自版本 1'), findsOneWidget);
    await tester.ensureVisible(sheetTiles().last);
    await tester.tap(sheetTiles().last);
    await tester.pumpAndSettle();
    expect(lib.plays.single.selectedStableId, contains('a:episode-2:'));
    expect(lib.plays.single.targets.map((e) => e.remoteId),
        ['云海.S01E01.2160p.mkv', 'episode-2']);
    await tester.pumpWidget(const SizedBox.shrink());
    await lib.show(tester);
    await tester.tap(card);
    await tester.pumpAndSettle();
    expect(tester.widget<ChoiceChip>(high).selected, isTrue);
    await tester.tap(find.text('记住此版本'));
    await tester.pumpAndSettle();
    await tester.tap(sheetTiles().first);
    await tester.pumpAndSettle();
    await tester.tap(card);
    await tester.pumpAndSettle();
    expect(tester.widget<ChoiceChip>(high).selected, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('跨盘多版本只选一次，切换来源和记忆均按所选季度版本播放', (tester) async {
    final lib =
        _Library(first: '云海.S01E01.1080p.mkv', second: '云海.S01E01.1080p.mkv');
    lib.b.additionalEpisodes = ['云海.S01E01.2160p.mkv'];
    await lib.prepare(match: true, series: true);
    await lib.show(tester);
    await tester.tap(find.byType(ImmersiveMediaCard));
    await tester.pumpAndSettle();
    final high = find.text('版本 2 · 云海 · 2160P');
    expect(high, findsOneWidget);
    await tester.ensureVisible(high);
    await tester.tap(high);
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认播放'));
    await tester.pumpAndSettle();
    expect(find.byKey(sheetKey), findsOneWidget);
    expect(
        find.descendant(
            of: find.byKey(sheetKey), matching: find.byType(ChoiceChip)),
        findsNothing);
    expect(sheetTiles(), findsNWidgets(2));
    expect(find.textContaining('家庭账号 · 版本 2'), findsOneWidget);
    await tester.tap(find.text('更换来源或版本'));
    await tester.pumpAndSettle();
    expect(find.text('选择播放版本'), findsOneWidget);
    expect(find.textContaining('家庭账号 · 上次选择'), findsOneWidget);
    expect(lib.plays, isEmpty);
    await tester.tap(find.text('确认播放'));
    await tester.pumpAndSettle();
    await tester.tap(sheetTiles().first);
    await tester.pumpAndSettle();
    expect(lib.plays.single.targets.map((e) => e.sourceId), everyElement('b'));
    expect(lib.plays.single.targets.map((e) => e.remoteId),
        ['云海.S01E01.2160p.mkv', 'episode-2']);
    expect(lib.plays.single.selectedStableId, contains('2160p'));
    await tester.tap(find.byType(ImmersiveMediaCard));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('夸克 · 主账号'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认播放'));
    await tester.pumpAndSettle();
    await tester.tap(sheetTiles().first);
    await tester.pumpAndSettle();
    expect(lib.plays.last.targets.map((e) => e.sourceId), everyElement('a'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('选集时所选版本被移除，切换来源只会列出刷新后的候选', (tester) async {
    final lib =
        _Library(first: '云海.S01E01.1080p.mkv', second: '云海.S01E01.1080p.mkv');
    lib.b.additionalEpisodes = ['云海.S01E01.2160p.mkv'];
    await lib.prepare(match: true, series: true);
    await lib.show(tester);
    await tester.tap(find.byType(ImmersiveMediaCard));
    await tester.pumpAndSettle();
    final high = find.text('版本 2 · 云海 · 2160P');
    await tester.ensureVisible(high);
    await tester.tap(high);
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认播放'));
    await tester.pumpAndSettle();
    lib.b.additionalEpisodes = [];
    await lib.controller.ownerForSource('b')!.refresh();
    await tester.pumpAndSettle();
    expect(find.text('所选版本已变更，请重新选择'), findsOneWidget);
    expect(sheetTiles(), findsNothing);
    await tester.tap(find.text('更换来源或版本'));
    await tester.pumpAndSettle();
    expect(find.text('选择播放版本'), findsOneWidget);
    expect(high, findsNothing);
    expect(lib.plays, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('跨盘合集按季选来源，筛选和关闭合并均不重扫', (tester) async {
    final lib = _Library(first: '云海.S03E01.mkv', second: '云海.S04E01.mkv');
    await lib.prepare(match: true, series: true);
    await lib.show(tester);
    final posters = find.byType(ImmersiveMediaCard);
    expect(posters, findsNWidgets(2));
    await tester.tap(find.byKey(const ValueKey('cloud-display-mode')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('cloud-display-collection')));
    await tester.pumpAndSettle();
    expect(lib.settings.data[SettingBoxKey.cloudWallDisplay], 'collection');
    final card = tester.widget<ImmersiveMediaCard>(posters);
    expect(card.subtitle, '2 季 · 4 集');
    expect(
        card.badges.map((b) => b.label), containsAll(['115', '夸克', '集名待补全']));
    expect(card.badges.singleWhere((b) => b.label == '115').tooltip,
        contains('家庭账号'));
    await tester.tap(posters);
    await tester.pumpAndSettle();
    expect(find.textContaining('夸克 · 主账号 · 集名待补全'), findsOneWidget);
    expect(find.textContaining('115 · 家庭账号 · 集名待补全'), findsOneWidget);
    await tester.tap(find.widgetWithText(ListTile, '第 4 季 · 云海'));
    await tester.pumpAndSettle();
    final sheet = find.byKey(const ValueKey('cloud-resource-episode-sheet'));
    expect(find.byKey(const ValueKey('cloud-season-4')), findsOneWidget);
    expect(find.byKey(const ValueKey('cloud-season-3')), findsNothing);
    await tester
        .tap(find.descendant(of: sheet, matching: find.byType(ListTile)).last);
    await tester.pumpAndSettle();
    expect(lib.plays.single.targets, hasLength(2));
    expect(lib.plays.single.targets.map((t) => t.sourceId), everyElement('b'));
    expect(lib.plays.single.targets.map((t) => t.remotePath),
        everyElement(contains('S04')));
    expect(lib.plays.single.selectedStableId, startsWith('b:episode-2:'));
    await tester.tap(find.byKey(const ValueKey('cloud-quick-夸克')));
    await tester.pumpAndSettle();
    expect(tester.widget<ImmersiveMediaCard>(posters).subtitle, '2 集');
    await tester.tap(find.byKey(const ValueKey('cloud-quick-全部网盘')));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('更多网盘操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.ancestor(
        of: find.text('合并相同作品'),
        matching: find
            .byWidgetPredicate((widget) => widget is CheckedPopupMenuItem)));
    await tester.pumpAndSettle();
    expect(posters, findsNWidgets(2));
    expect(lib.settings.data[SettingBoxKey.cloudMergeWorks], isFalse);
    expect([lib.a.reads, lib.b.reads], [1, 1]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('同一季集号部分重叠时保留各来源，合集按季集号去重', (tester) async {
    final lib = _Library(first: '云海.S03E01.mkv', second: '云海.S04E01.mkv');
    lib.b.additionalEpisodes = ['云海.S03E02.mkv', '云海.S03E03.mkv'];
    await lib.prepare(match: true, series: true);
    lib.settings.data[SettingBoxKey.cloudWallDisplay] = 'collection';
    await lib.show(tester);
    final owners = lib.controller.sourceControllers;
    final grouped =
        CloudUnifiedCollection(owners, display: CloudWallDisplay.collection);
    final card = grouped.cards.values.single;
    expect(card.seasonCount, 2);
    expect(card.episodeCount, 5);
    expect(card.totalBytes, 234 << 30);
    expect(
        card.parts.map(
            (part) => (part.first.source.id, part.first.group.seasonNumber)),
        [('a', 3), ('b', 3), ('b', 4)]);
    final separate = CloudUnifiedCollection(owners,
        display: CloudWallDisplay.collection, merge: false);
    expect(separate.cards, hasLength(2));
    expect(
        separate.cards.values
            .singleWhere((c) => c.isCollection)
            .resources
            .map((r) => r.source.id),
        everyElement('b'));
    await tester.tap(find.byType(ImmersiveMediaCard));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(ListTile, '第 3 季 · 云海'), findsNWidgets(2));
    await tester.tap(find.textContaining('115 · 家庭账号 · 集名待补全').first);
    await tester.pumpAndSettle();
    final sheet = find.byKey(const ValueKey('cloud-resource-episode-sheet'));
    await tester
        .tap(find.descendant(of: sheet, matching: find.byType(ListTile)).last);
    await tester.pumpAndSettle();
    expect(lib.plays.single.targets.map((t) => t.sourceId), everyElement('b'));
    expect(lib.plays.single.targets.map((t) => t.remotePath),
        ['/云海/云海.S03E02.mkv', '/云海/云海.S03E03.mkv']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('跨盘合集隐藏仅作用于选择的网盘和季度', (tester) async {
    final lib = _Library(first: '云海.S03E01.mkv', second: '云海.S04E01.mkv');
    await lib.prepare(match: true, series: true);
    lib.settings.data[SettingBoxKey.cloudWallDisplay] = 'collection';
    await lib.show(tester);
    await tester.tap(find.byTooltip('资源操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('隐藏视频'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, '第 4 季 · 云海'));
    await tester.pumpAndSettle();
    expect(find.text('选择要隐藏的视频'), findsOneWidget);
    final boxes = find.descendant(
        of: find.byType(AlertDialog), matching: find.byType(Checkbox));
    expect(boxes, findsNWidgets(2));
    for (var i = 0; i < 2; i++) {
      if (tester.widget<Checkbox>(boxes.at(i)).value != true) {
        await tester.tap(boxes.at(i));
        await tester.pumpAndSettle();
      }
    }
    await tester.tap(find.widgetWithText(FilledButton, '隐藏所选'));
    await tester.pumpAndSettle();
    expect(lib.controller.ownerForSource('a')!.hiddenVideos, isEmpty);
    expect(lib.controller.ownerForSource('b')!.hiddenVideos, hasLength(2));
    final remaining =
        tester.widget<ImmersiveMediaCard>(find.byType(ImmersiveMediaCard));
    expect(remaining.badges.map((b) => b.label), contains('夸克'));
    expect(remaining.badges.map((b) => b.label), isNot(contains('115')));
    expect(tester.takeException(), isNull);
  });

  for (final scenario in ['低可信度', '不同编号', '只匹配一季', '均未匹配']) {
    testWidgets('跨盘合集不会仅凭同名合并不同季，$scenario', (tester) async {
      final lib = _Library(first: '云海.S03E01.mkv', second: '云海.S04E01.mkv');
      await lib.prepare(
          match: scenario != '均未匹配',
          series: true,
          skipSecondMatch: scenario == '只匹配一季',
          confidence: scenario == '低可信度' ? .4 : 1,
          secondId: scenario == '不同编号' ? 92 : 91);
      lib.settings.data[SettingBoxKey.cloudWallDisplay] = 'collection';
      await lib.show(tester);
      expect(find.byType(ImmersiveMediaCard), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('跨盘合集保留可用季，选季途中停用的来源不会被其他账号替代', (tester) async {
    final lib = _Library(first: '云海.S03E01.mkv', second: '云海.S04E01.mkv');
    await lib.prepare(match: true, series: true);
    lib.settings.data[SettingBoxKey.cloudWallDisplay] = 'collection';
    await lib.show(tester);
    lib.a.offline = true;
    await lib.controller.ownerForSource('a')!.refresh();
    await tester.pumpAndSettle();
    final poster = find.byType(ImmersiveMediaCard);
    expect(tester.widget<ImmersiveMediaCard>(poster).badges.map((b) => b.label),
        isNot(contains('来源不可用')));
    await tester.tap(poster);
    await tester.pumpAndSettle();
    final third = find.widgetWithText(ListTile, '第 3 季 · 云海');
    final fourth = find.widgetWithText(ListTile, '第 4 季 · 云海');
    expect(tester.widget<ListTile>(third).enabled, isFalse);
    expect(tester.widget<ListTile>(fourth).enabled, isTrue);
    await lib.sources
        .save(_b.copyWith(rootPaths: [lib.b.root], enabled: false));
    await lib.controller.reloadSourcesAndSnapshot();
    await tester.pumpAndSettle();
    await tester.tap(fourth);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('cloud-resource-episode-sheet')),
        findsNothing);
    expect(lib.plays, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('分集显示记住选择，跨盘选版定位到所选集并保留本季列表', (tester) async {
    final lib = _Library(first: '云海.S01E01.mkv', second: '云海.S01E01.mkv');
    await lib.prepare(match: true, series: true);
    lib.settings.data[SettingBoxKey.cloudWallDisplay] = 'obsolete';
    await lib.show(tester);
    expect(find.text('分季显示'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('cloud-display-mode')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('cloud-display-episode')));
    await tester.pumpAndSettle();
    expect(lib.settings.data[SettingBoxKey.cloudWallDisplay], 'episode');
    expect(find.byType(ImmersiveMediaCard), findsNWidgets(2));
    await tester.tap(find.byType(ImmersiveMediaCard).last);
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('115 · 家庭账号'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认播放'));
    await tester.pumpAndSettle();
    expect(lib.plays.single.targets, hasLength(2));
    expect(lib.plays.single.selectedStableId, contains('b:episode-2:'));
    await tester.pumpWidget(const SizedBox.shrink());
    await lib.show(tester);
    expect(find.text('分集显示'), findsOneWidget);
    expect(find.byType(ImmersiveMediaCard), findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });

  test('只认可当前连接已核对的挂载，按根目录隔离并保留旧配置兼容', () async {
    const mounted = CloudSource(
        id: 'mount',
        type: CloudSourceType.openList,
        name: '115账号',
        baseUrl: 'http://127.0.0.1:5244',
        rootPaths: ['/影片', '/影片/其他', '/115'],
        openList115Roots: ['/影片']);
    final saved = CloudSource.fromJson(mounted.toJson());
    expect(saved, mounted);
    expect(saved.providerBadges, {'OpenList', '115'});
    expect(saved.badgeForPath('/影片/电影/a.mkv'), '115');
    for (final path in ['/影片/其他/a.mkv', '/影片2/a.mkv', '/115/a.mkv']) {
      expect(saved.badgeForPath(path), 'OpenList');
    }
    expect(
        saved
            .copyWith(baseUrl: 'https://example.invalid')
            .badgeForPath('/影片/a.mkv'),
        'OpenList');
    expect(
        CloudSource.fromJson({...saved.toJson()}..remove('openList115Roots'))
            .badgeForPath('/影片/a.mkv'),
        'OpenList');
    final repository =
        CloudSourceRepository(storage: MemoryCloudSourceStorage());
    await repository.save(mounted.copyWith(rootPaths: ['/已更换']));
    expect(await repository.saveVerifiedRoots(mounted, ['/影片']), isNull);
    expect((await repository.getById('mount'))!.rootPaths, ['/已更换']);
  });

  testWidgets('相同 115 电影合并为一张海报，底部提示两条连接，切换筛选不重复扫描', (tester) async {
    final lib = _Library();
    await lib.prepare(match: true);
    for (final id in ['a', 'b']) {
      await lib.sources.save(CloudSource(
          id: id,
          type: CloudSourceType.openList,
          name: id == 'a' ? '远端' : '电脑',
          baseUrl:
              id == 'a' ? 'https://mount.example.org' : 'http://localhost:5244',
          rootPaths: const ['/电影'],
          openList115Roots: const ['/电影']));
    }
    await lib.show(tester);
    final poster = find.byType(ImmersiveMediaCard);
    expect(poster, findsOneWidget);
    final badge = tester
        .widget<ImmersiveMediaCard>(poster)
        .badges
        .where((b) => b.icon == Icons.cloud_outlined)
        .single;
    expect(badge.label, '115');
    expect(badge.tooltip, contains('本机 OpenList'));
    expect(badge.tooltip, contains('服务器 OpenList'));
    final reads = (lib.a.reads, lib.b.reads);
    await tester.tap(poster);
    await tester.pumpAndSettle();
    final local = find.textContaining('本机 OpenList · 电脑 · 推荐');
    final remote = find.textContaining('服务器 OpenList · 远端');
    expect(tester.getCenter(local).dy, lessThan(tester.getCenter(remote).dy));
    await tester.tap(local);
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认播放'));
    await tester.pumpAndSettle();
    expect(lib.plays.single.targets.single.sourceId, 'b');
    await tester.tap(find.byKey(const ValueKey('cloud-connection-filter')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('服务器 OpenList').last);
    await tester.pumpAndSettle();
    expect(poster, findsOneWidget);
    await tester.tap(poster);
    await tester.pumpAndSettle();
    expect(lib.plays.last.targets.single.sourceId, 'a');
    expect((lib.a.reads, lib.b.reads), reads);
    expect(tester.takeException(), isNull);
  });

  testWidgets('夸克和百度历史零分记录按同季完整集号合并，只读取点选版本的一集', (tester) async {
    final lib =
        _Library(first: '云海.S01E01.4K.WEB-DL.mkv', second: '云海.S01E01.mkv');
    await lib.prepare(
        match: true, series: true, confidence: 0, episodeCount: 2);
    await lib.sources.save(CloudSource(
        id: 'b',
        name: '家庭账号',
        type: CloudSourceType.baidu,
        baseUrl: '',
        rootPaths: [lib.b.root]));
    await lib.show(tester);
    final poster = find.byType(ImmersiveMediaCard);
    final card = tester.widget<ImmersiveMediaCard>(poster);
    expect(card.subtitle, '2 集 · 2 个版本');
    expect(card.badges.map((b) => b.label), containsAll(['百度', '夸克']));
    expect(card.technicalBadges, isEmpty);
    expect(lib.probe.targets, isEmpty);
    await tester.tap(poster);
    await tester.pumpAndSettle();
    expect(find.text('4K'), findsOneWidget);
    expect(find.textContaining('未知'), findsNothing);
    expect(find.textContaining('101.0 GB'), findsOneWidget);
    expect(find.textContaining('131.0 GB'), findsOneWidget);
    await tester.tap(find.text('读取媒体信息').last);
    await tester.pumpAndSettle();
    expect(lib.probe.targets.single.sourceId, 'b');
    expect(lib.probe.targets.single.episodeNumber, 1);
    expect(lib.probe.targets.single.subtitleRemotePath, isNull);
    expect(find.textContaining('第 1 集实测'), findsOneWidget);
    expect(find.text('AAC'), findsOneWidget);
    expect(find.text('1080P'), findsOneWidget);
    expect(find.text('H265'), findsOneWidget);
    expect(find.text('4K'), findsOneWidget);
    expect(lib.plays, isEmpty);
    expect([lib.a.reads, lib.b.reads], [1, 1]);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('cloud-quick-百度')));
    await tester.pumpAndSettle();
    final filtered = tester.widget<ImmersiveMediaCard>(poster);
    expect(filtered.technicalBadges.map((e) => e.label),
        containsAll(['1080P', 'H265', '10bit', 'AAC']));
    expect(filtered.details, contains('第 1 集实测'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('右键选择读取版本只更新该盘，不启动播放', (tester) async {
    final lib = _Library();
    await lib.prepare(match: true);
    await lib.show(tester);
    await tester.tapAt(tester.getCenter(find.byType(ImmersiveMediaCard)),
        kind: PointerDeviceKind.mouse, buttons: kSecondaryMouseButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('读取媒体信息'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('115 · 家庭账号'));
    await tester.pumpAndSettle();
    expect(lib.probe.targets.single.sourceId, 'b');
    expect(lib.plays, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('未标注匹配方式的旧零分记录缺集时不合并', (tester) async {
    final lib = _Library(first: '云海.S01E01.mkv', second: '云海.S01E01.mkv');
    await lib.prepare(
        match: true, series: true, confidence: 0, episodeCount: 3);
    await lib.show(tester);
    expect(find.byType(ImmersiveMediaCard), findsNWidgets(2));
  });

  testWidgets('手动匹配的相同作品不受旧自动评分影响', (tester) async {
    final lib = _Library();
    await lib.prepare(
        match: true, confidence: .3, origin: TmdbMatchOrigin.manual);
    await lib.show(tester);
    expect(find.byType(ImmersiveMediaCard), findsOneWidget);
  });

  testWidgets('同剧同季只有不同集时不合并', (tester) async {
    final lib = _Library(first: '云海.S01E01.mkv', second: '云海.S01E02.mkv');
    await lib.prepare(match: true, series: true);
    lib.settings.data[SettingBoxKey.cloudMergeWorks] = true;
    await lib.show(tester);
    expect(find.byType(ImmersiveMediaCard), findsNWidgets(2));
  });

  testWidgets('季度资料缺失导致集号待确认时，即使两盘编号相同也不组成版本', (tester) async {
    final lib = _Library(first: '云海.S01E01.mkv', second: '云海.S01E01.mkv');
    await lib.prepare(match: true, series: true, hasCatalog: false);
    lib.settings.data[SettingBoxKey.cloudMergeWorks] = true;
    await lib.show(tester);
    final wall = CloudUnifiedCollection(lib.controller.sourceControllers);
    expect(wall.cards, hasLength(2));
    expect(wall.cards.keys.every((group) => group.hasPendingEpisodes), isTrue);
    expect(wall.cards.values.every((card) => !card.merged), isTrue);
  });

  testWidgets('网盘快捷分类可从已有资料筛出综艺，电视剧不重复显示', (tester) async {
    final lib = _Library(first: '云海.S01E01.mkv', second: '云海.S01E01.mkv');
    await lib.prepare(
        match: true, series: true, genres: ['Reality'], secondId: 92);
    await lib.show(tester);
    await tester.tap(find.byKey(const ValueKey('cloud-quick-综艺')));
    await tester.pumpAndSettle();
    expect(find.byType(ImmersiveMediaCard), findsNWidgets(2));
    await tester.tap(find.byKey(const ValueKey('cloud-quick-电视剧')));
    await tester.pumpAndSettle();
    expect(find.byType(ImmersiveMediaCard), findsNothing);
    expect([lib.a.reads, lib.b.reads], [1, 1]);
  });

  testWidgets('网盘待确认的低分综艺仅保留在全部类型', (tester) async {
    final lib = _Library(first: '云海.S01E01.mkv', second: '云海.S01E01.mkv');
    await lib.prepare(
        match: true,
        series: true,
        genres: ['Talk'],
        confidence: .3,
        secondId: 92);
    await lib.show(tester);
    expect(find.byType(ImmersiveMediaCard), findsNWidgets(2));
    await tester.tap(find.byKey(const ValueKey('cloud-quick-综艺')));
    await tester.pumpAndSettle();
    expect(find.byType(ImmersiveMediaCard), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('cloud-quick-电视剧')));
    await tester.pumpAndSettle();
    expect(find.byType(ImmersiveMediaCard), findsNothing);
  });

  testWidgets('电影文件不继承同目录剧集的综艺分类', (tester) async {
    final lib = _Library();
    await lib.prepare(
        match: true, series: true, genres: ['Reality'], secondId: 92);
    await lib.show(tester);
    expect(find.byType(ImmersiveMediaCard), findsNWidgets(2));
    await tester.tap(find.byKey(const ValueKey('cloud-quick-综艺')));
    await tester.pumpAndSettle();
    expect(find.byType(ImmersiveMediaCard), findsNothing);
  });

  testWidgets('同路径同文件编号分盘显示、过滤和播放，全程不重新扫描', (tester) async {
    final lib = _Library();
    await lib.prepare();
    await lib.show(tester);
    expect(lib.controller.sourceControllers, hasLength(2));
    expect(find.byKey(const ValueKey('cloud-quick-百度')), findsNothing);
    expect(find.byType(ImmersiveMediaCard), findsNWidgets(2));
    final cards =
        tester.widgetList<ImmersiveMediaCard>(find.byType(ImmersiveMediaCard));
    expect(
        cards.map((card) => card.badges
            .where((b) => b.icon == Icons.cloud_outlined)
            .single
            .label),
        ['夸克', '115']);
    expect(
        lib.controller.mediaLibrarySnapshot.series.map(
            (s) => UnifiedMediaCardInfoBuilder.forSeries(s).badges.first.label),
        ['夸克', '115']);
    expect(
        CloudUnifiedCollection(lib.controller.sourceControllers, merge: true)
            .cards,
        hasLength(2));
    await tester.enterText(
        find.byKey(const ValueKey('cloud-resource-search')), '云海');
    await tester.pump(const Duration(milliseconds: 280));
    await tester.pumpAndSettle();
    for (final label in ['115', '夸克']) {
      await tester.tap(find.byKey(ValueKey('cloud-quick-$label')));
      await tester.pumpAndSettle();
      expect(find.byType(ImmersiveMediaCard), findsOneWidget);
      expect(lib.controller.query, '云海');
      await tester.tap(find.byType(ImmersiveMediaCard));
      await tester.pumpAndSettle();
      final id = label == '115' ? 'b' : 'a';
      expect(lib.plays.last.targets.single.sourceId, id);
      expect(lib.plays.last.targets.single.subtitleRemoteId, '$id-subtitle');
      expect(lib.plays.last.selectedStableId, startsWith('$id:'));
    }
    await tester.tap(find.byKey(const ValueKey('cloud-quick-全部网盘')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('cloud-quick-电视剧')));
    await tester.pumpAndSettle();
    expect(find.byType(ImmersiveMediaCard), findsNothing);
    await tester.tap(find.byKey(const ValueKey('cloud-quick-电影')));
    await tester.pumpAndSettle();
    expect(find.byType(ImmersiveMediaCard), findsNWidgets(2));
    expect([lib.a.reads, lib.b.reads], [1, 1]);
    final peer = lib.controller.ownerForSource('b')!;
    await peer.saveCustomTags(peer.collection.groups.single, ['精选']);
    lib.controller.toggleGenre('精选');
    await tester.pumpAndSettle();
    expect(find.byType(ImmersiveMediaCard), findsOneWidget);
    expect(lib.controller.collection.groups, isEmpty);
    lib.controller.clearGenres();
    final item = lib.controller.mediaLibrarySnapshot.series
        .singleWhere((s) => s.sourceId == 'b');
    await lib.controller.hideMediaLibraryEpisodes(item.episodes);
    await tester.pumpAndSettle();
    expect(peer.collection.groups, isEmpty);
    expect(lib.controller.collection.groups, hasLength(1));
    await peer.restoreAllHiddenVideos();
    await tester.pumpAndSettle();
    expect(find.byType(ImmersiveMediaCard), findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });

  const refreshMain = ValueKey('cloud-refresh-main');
  const refreshMenu = ValueKey('cloud-refresh-menu');

  for (final label in ['夸克', '115']) {
    testWidgets('Windows 筛选 $label 后只刷新该盘，显示新增数量并保留筛选', (tester) async {
      final lib = _Library();
      await lib.prepare();
      await lib.show(tester);
      final filter = find.byKey(ValueKey('cloud-quick-$label'));
      await tester.tap(filter);
      await tester.pumpAndSettle();
      lib.a.extra = lib.b.extra = 1;
      await tester.tap(find.byKey(refreshMain));
      await tester.pumpAndSettle();
      expect([lib.a.reads, lib.b.reads], label == '夸克' ? [2, 1] : [1, 2]);
      expect(find.textContaining('新增 1'), findsWidgets);
      expect(tester.widget<ChoiceChip>(filter).selected, isTrue);
      expect(find.byType(ImmersiveMediaCard), findsNWidgets(2));
    });
  }

  testWidgets('Windows 窄屏刷新菜单可跨筛选选盘或刷新全部，保留原筛选', (tester) async {
    final lib = _Library();
    await lib.prepare();
    await lib.show(tester);
    tester.view.physicalSize = const Size(320, 800);
    await tester.pumpAndSettle();
    final filter = find.byKey(const ValueKey('cloud-quick-夸克'));
    await tester.tap(filter);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.tap(find.byKey(refreshMenu));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('cloud-refresh-source-disabled')),
        findsNothing);
    await tester.tap(find.byKey(const ValueKey('cloud-refresh-source-b')));
    await tester.pumpAndSettle();
    expect([lib.a.reads, lib.b.reads], [1, 2]);
    expect(tester.widget<ChoiceChip>(filter).selected, isTrue);
    await tester.tap(find.byKey(refreshMenu));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('cloud-refresh-all')));
    await tester.pumpAndSettle();
    expect([lib.a.reads, lib.b.reads], [2, 3]);
    expect(tester.widget<ChoiceChip>(filter).selected, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Windows 筛出两个 115 账号时先选盘，限定连接后直接刷新该账号', (tester) async {
    final lib = _Library();
    await lib.prepare();
    for (final source in [_a, _b]) {
      await lib.sources.save(CloudSource(
          id: source.id,
          type: CloudSourceType.openList,
          name: source.name,
          baseUrl: source == _a
              ? 'https://mount.example.org'
              : 'http://localhost:5244',
          rootPaths: source.rootPaths,
          openList115Roots: source.rootPaths));
    }
    await lib.show(tester);
    await tester.tap(find.byKey(const ValueKey('cloud-quick-115')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(refreshMain));
    await tester.pumpAndSettle();
    expect(find.text('选择要刷新的网盘'), findsOneWidget);
    expect([lib.a.reads, lib.b.reads], [1, 1]);
    await tester.tap(find.textContaining('家庭账号'));
    await tester.pumpAndSettle();
    expect([lib.a.reads, lib.b.reads], [1, 2]);
    await tester.tap(find.byKey(const ValueKey('cloud-connection-filter')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('服务器 OpenList').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(refreshMain));
    await tester.pumpAndSettle();
    expect(find.text('选择要刷新的网盘'), findsNothing);
    expect([lib.a.reads, lib.b.reads], [2, 2]);
  });

  testWidgets('Windows 单盘忙碌时重复点击不改刷其他盘，停止后保留原索引', (tester) async {
    final lib = _Library();
    await lib.prepare();
    await lib.show(tester);
    final peer = lib.controller.ownerForSource('b')!;
    await tester.tap(find.byKey(const ValueKey('cloud-quick-115')));
    await tester.pumpAndSettle();
    lib.b.extra = 1;
    lib.b.delay = Completer<void>();
    await tester.tap(find.byKey(refreshMain));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(peer.scanning, isTrue);
    await tester.tapAt(tester.getCenter(find.byKey(refreshMain)));
    await tester.pump();
    expect([lib.a.reads, lib.b.reads], [1, 2]);
    await tester.tap(find.descendant(
        of: find.byKey(const ValueKey('cloud-activity-b')),
        matching: find.text('停止')));
    await tester.pump();
    expect(peer.stopping, isTrue);
    lib.b.delay!.complete();
    await tester.pumpAndSettle();
    expect(peer.scanning, isFalse);
    expect([lib.a.reads, lib.b.reads], [1, 2]);
    expect(peer.entries.single.name, _movie);
    expect(
        (await lib.index.snapshot('b')).items.single.remotePath, '/电影/$_movie');
  });

  testWidgets('滚动位置随网盘筛选恢复，排序和刷新指定网盘互相独立', (tester) async {
    final lib = _Library();
    lib.a.extra = 32;
    lib.b.extra = 16;
    await lib.prepare();
    await lib.show(tester);
    Finder scroll() => find
        .descendant(
            of: find.byType(GridView), matching: find.byType(Scrollable))
        .first;
    double offset() => tester.state<ScrollableState>(scroll()).position.pixels;
    await tester.drag(find.byType(GridView), const Offset(0, -1100));
    await tester.pumpAndSettle();
    final previous = offset();
    expect(previous, greaterThan(100));
    await tester.tap(find.byKey(const ValueKey('cloud-quick-115')));
    await tester.pumpAndSettle();
    expect(offset(), 0);
    await tester.tap(find.byKey(const ValueKey('cloud-quick-全部网盘')));
    await tester.pumpAndSettle();
    expect(offset(), closeTo(previous, 1));
    await tester.tap(find.byKey(const ValueKey('cloud-sort-selector')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('排序 · 文件大小').last);
    await tester.pumpAndSettle();
    final first = tester
        .widget<ImmersiveMediaCard>(find.byType(ImmersiveMediaCard).first);
    expect(first.badges.first.label, '115');
    expect([lib.a.reads, lib.b.reads], [1, 1]);
    await tester.tap(find.byTooltip('更多网盘操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('刷新指定网盘'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('家庭账号'));
    await tester.pumpAndSettle();
    expect([lib.a.reads, lib.b.reads], [1, 2]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('合并卡片隐藏时选择具体来源，不会隐藏另一盘同一文件', (tester) async {
    final lib = _Library();
    await lib.prepare(match: true);
    lib.settings.data[SettingBoxKey.cloudMergeWorks] = true;
    await lib.show(tester);
    await tester.tap(find.byTooltip('资源操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('隐藏视频'));
    await tester.pumpAndSettle();
    expect(find.text('选择要操作的网盘'), findsOneWidget);
    await tester.tap(find.text('115 · 家庭账号'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('隐藏'));
    await tester.pumpAndSettle();
    expect(lib.controller.hiddenVideos, isEmpty);
    expect(lib.controller.ownerForSource('b')!.hiddenVideos, hasLength(1));
    expect(
        tester
            .widget<ImmersiveMediaCard>(find.byType(ImmersiveMediaCard))
            .badges
            .first
            .label,
        '夸克');
    expect(tester.takeException(), isNull);
  });

  testWidgets('可靠匹配按需合并，选择具体画质和来源，重开记住上次选择，索引仍独立', (tester) async {
    final lib = _Library();
    await lib.prepare(match: true);
    lib.settings.data[SettingBoxKey.cloudMergeWorks] = false;
    await lib.show(tester);
    expect(find.byType(ImmersiveMediaCard), findsNWidgets(2));
    await tester.tap(find.byTooltip('更多网盘操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.ancestor(
        of: find.text('合并相同作品'),
        matching: find
            .byWidgetPredicate((widget) => widget is CheckedPopupMenuItem)));
    await tester.pumpAndSettle();
    expect(lib.settings.data[SettingBoxKey.cloudMergeWorks], true);
    final card =
        tester.widget<ImmersiveMediaCard>(find.byType(ImmersiveMediaCard));
    expect(
        card.badges
            .where((b) => b.icon == Icons.cloud_outlined)
            .map((b) => b.label),
        ['夸克', '115']);
    expect(card.subtitle, contains('2 个版本'));
    expect(card.technicalBadges, isEmpty);
    expect(card.details, isNot(contains('GB')));
    expect(card.badges.map((b) => b.label), isNot(contains('有字幕')));
    await tester.tap(find.byType(ImmersiveMediaCard));
    await tester.pumpAndSettle();
    expect(find.text('选择播放版本'), findsOneWidget);
    expect(find.textContaining('HDR'), findsWidgets);
    expect(find.textContaining('130.0 GB'), findsWidgets);
    await tester.tap(find.textContaining('115 · 家庭账号'));
    await tester.pumpAndSettle();
    expect(lib.plays, isEmpty);
    await tester.tap(find.text('确认播放'));
    await tester.pumpAndSettle();
    expect(lib.plays.single.targets.single.sourceId, 'b');
    expect(lib.plays.single.targets.single.subtitleRemoteId, 'b-subtitle');
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    await lib.show(tester);
    await tester.tap(find.byType(ImmersiveMediaCard));
    await tester.pumpAndSettle();
    expect(find.textContaining('家庭账号 · 上次选择'), findsOneWidget);
    expect(lib.controller.mediaLibrarySnapshot.series, hasLength(2));
    for (final id in ['a', 'b']) {
      expect((await lib.index.snapshot(id)).items.single.sourceId, id);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('停止、掉线和重试只作用于指定网盘，保留缓存和其他网盘播放', (tester) async {
    final lib = _Library();
    await lib.prepare();
    await lib.show(tester);
    final peer = lib.controller.ownerForSource('b')!;
    lib.b.delay = Completer<void>();
    lib.a.delay = Completer<void>();
    await tester.tap(find.byTooltip('刷新全部网盘'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(lib.controller.scanning, isTrue);
    expect(peer.scanning, isTrue);
    await tester.tap(find.descendant(
        of: find.byKey(const ValueKey('cloud-activity-b')),
        matching: find.text('停止')));
    await tester.pump();
    expect(peer.stopping, isTrue);
    expect(lib.controller.stopping, isFalse);
    lib.b.delay!.complete();
    lib.a.delay!.complete();
    await tester.pumpAndSettle();
    expect(peer.scanning, isFalse);
    expect(peer.entries, hasLength(1));
    lib.b.offline = true;
    await peer.refresh();
    await tester.pumpAndSettle();
    expect(find.byType(ImmersiveMediaCard), findsNWidgets(2));
    expect(peer.unavailable, isTrue);
    final offline = lib.controller.mediaLibrarySnapshot.series
        .singleWhere((s) => s.sourceId == 'b');
    expect(offline.isAvailable, isFalse);
    expect(
        UnifiedMediaCardInfoBuilder.forSeries(offline)
            .badges
            .map((b) => b.label),
        containsAll(['115', '来源不可用']));
    expect(find.text('来源不可用'), findsOneWidget);
    await tester.tap(find.byType(ImmersiveMediaCard).first);
    await tester.pumpAndSettle();
    expect(lib.plays.single.targets.single.sourceId, 'a');
    lib.b.offline = false;
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(peer.unavailable, isFalse);
    expect([lib.a.reads, lib.b.reads], [2, 4]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('限流后全库同步不可用，取消重试仍可单独恢复该盘', (tester) async {
    final lib = _Library();
    await lib.prepare(match: true);
    lib.settings.data[SettingBoxKey.cloudMergeWorks] = true;
    await lib.show(tester);
    final peer = lib.controller.ownerForSource('b')!;
    bool available() => lib.controller.mediaLibrarySnapshot.series
        .singleWhere((s) => s.sourceId == 'b')
        .isAvailable;
    lib.b.rateLimited = true;
    await peer.refresh();
    await tester.pumpAndSettle();
    expect(available(), isFalse);
    expect(peer.entries, hasLength(1));
    expect(lib.b.reads, 2);
    await tester.tap(find.byType(ImmersiveMediaCard));
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<ListTile>(
                find.widgetWithText(ListTile, '115 · 家庭账号 · 来源不可用'))
            .enabled,
        isFalse);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    lib.b.rateLimited = false;
    lib.b.delay = Completer<void>();
    final retry = peer.retry();
    await tester.pump();
    peer.stopScan();
    lib.b.delay!.complete();
    await retry;
    await tester.pumpAndSettle();
    expect(find.text('重试'), findsOneWidget);
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(available(), isTrue);
    expect(lib.a.reads, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('隐藏窗口打开后停用原网盘，不能隐藏接替它的同名文件', (tester) async {
    final lib = _Library();
    await lib.prepare();
    await lib.show(tester);
    await tester.tap(find.byTooltip('资源操作').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('隐藏视频'));
    await tester.pumpAndSettle();
    await lib.sources.save(_a.copyWith(enabled: false));
    await lib.controller.reloadSourcesAndSnapshot();
    await tester.pumpAndSettle();
    expect(lib.controller.selectedSource!.id, 'b');
    await tester.tap(find.text('隐藏'));
    await tester.pumpAndSettle();
    expect(lib.controller.hiddenVideos, isEmpty);
    expect(find.byType(ImmersiveMediaCard), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('选集窗口打开后停用原网盘，不会播放另一盘路径相同的剧集', (tester) async {
    final lib = _Library(first: '云海.S01E01.mkv', second: '云海.S01E01.mkv');
    await lib.prepare(match: true, series: true);
    lib.settings.data[SettingBoxKey.cloudMergeWorks] = false;
    await lib.show(tester);
    await tester.tap(find.byType(ImmersiveMediaCard).first);
    await tester.pumpAndSettle();
    final sheet = find.byKey(const ValueKey('cloud-resource-episode-sheet'));
    expect(sheet, findsOneWidget);
    await lib.sources
        .save(_a.copyWith(rootPaths: [lib.a.root], enabled: false));
    await lib.controller.reloadSourcesAndSnapshot();
    await tester.pumpAndSettle();
    expect(lib.controller.selectedSource!.id, 'b');
    await tester
        .tap(find.descendant(of: sheet, matching: find.byType(ListTile)).first);
    await tester.pumpAndSettle();
    expect(sheet, findsNothing);
    expect(lib.plays, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('没有作品键的零散剧集也能按原网盘播放且不会误合并', (tester) async {
    final lib = _Library(first: '云海.S01E01.mkv', second: '云海.S02E01.mkv');
    await lib.prepare();
    lib.settings.data[SettingBoxKey.cloudMergeWorks] = true;
    await lib.show(tester);
    expect(find.byType(ImmersiveMediaCard), findsNWidgets(2));
    expect(lib.controller.mediaLibrarySnapshot.series, hasLength(2));
    expect(tester.takeException(), isNull);
  });

  for (final scenario in ['低可信度', '不同编号', '不同季', '同季']) {
    testWidgets('同名作品合并核对$scenario', (tester) async {
      final tv = scenario.endsWith('季');
      final lib = tv
          ? _Library(
              first: '云海.S01E01.mkv',
              second: scenario == '同季' ? '云海.S01E01.mkv' : '云海.S02E01.mkv')
          : _Library();
      await lib.prepare(
          match: true,
          confidence: scenario == '低可信度' ? .5 : 1,
          secondId: scenario == '不同编号' ? 92 : 91,
          series: tv);
      lib.settings.data[SettingBoxKey.cloudMergeWorks] = true;
      await lib.show(tester);
      expect(find.byType(ImmersiveMediaCard),
          findsNWidgets(scenario == '同季' ? 1 : 2));
      if (scenario == '同季') {
        await tester.tap(find.byType(ImmersiveMediaCard));
        await tester.pumpAndSettle();
        await tester.tap(find.textContaining('115 · 家庭账号'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('确认播放'));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('cloud-resource-episode-sheet')),
            findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    });
  }
}

import 'dart:async';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/features/episode_matching/application/cloud_episode_match_service.dart';
import 'package:kanyingyin/features/library/presentation/immersive_media_card.dart';
import 'package:kanyingyin/features/library/application/media_library_user_state_repository.dart';
import 'package:kanyingyin/features/settings/application/typed_settings.dart';
import 'package:kanyingyin/modules/cloud/cloud_file_entry.dart';
import 'package:kanyingyin/modules/cloud/cloud_hidden_video.dart';
import 'package:kanyingyin/modules/cloud/cloud_media_index_item.dart';
import 'package:kanyingyin/modules/cloud/cloud_media_tree.dart';
import 'package:kanyingyin/modules/cloud/cloud_resource_tmdb_record.dart';
import 'package:kanyingyin/modules/cloud/cloud_source.dart';
import 'package:kanyingyin/modules/cloud/cloud_work_tmdb_record.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/modules/media/media_name_analysis.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_media_details_dialog.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resource_collection.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resource_episode_sheet.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resource_playback_request.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resource_poster_wall.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resources_controller.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resources_page.dart';
import 'package:kanyingyin/platform/app_platform.dart';
import 'package:kanyingyin/repositories/cloud_media_index_repository.dart';
import 'package:kanyingyin/repositories/cloud_hidden_video_repository.dart';
import 'package:kanyingyin/repositories/cloud_media_tag_repository.dart';
import 'package:kanyingyin/repositories/cloud_episode_match_rule_repository.dart';
import 'package:kanyingyin/repositories/cloud_resource_tmdb_repository.dart';
import 'package:kanyingyin/repositories/cloud_source_repository.dart';
import 'package:kanyingyin/repositories/cloud_work_tmdb_repository.dart';
import 'package:kanyingyin/services/cloud/cloud_credential_store.dart';
import 'package:kanyingyin/services/cloud/cloud_drive_client.dart';
import 'package:kanyingyin/services/cloud/cloud_media_indexer.dart';
import 'package:kanyingyin/services/cloud/cloud_provider_registry.dart';
import 'package:kanyingyin/services/cloud/cloud_remote_ref.dart';
import 'package:kanyingyin/services/cloud/cloud_resource_tmdb_search.dart';
import 'package:kanyingyin/services/cloud/cloud_resource_tmdb_coordinator.dart';
import 'package:kanyingyin/services/cloud/cloud_resource_tmdb_service.dart';
import 'package:kanyingyin/services/cloud/cloud_work_tmdb_coordinator.dart';
import 'package:kanyingyin/services/cloud/cloud_work_tmdb_service.dart';
import 'package:kanyingyin/services/tmdb/tmdb_matcher.dart';
import 'package:kanyingyin/services/tmdb/tmdb_api_key_provider.dart';
import 'package:kanyingyin/services/tmdb/tmdb_client.dart';
import 'package:kanyingyin/services/tmdb/tmdb_client_capabilities.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_options.dart';
import 'package:kanyingyin/widgets/cloud_poster_image.dart';
import 'package:kanyingyin/widgets/poster_cover.dart';
import 'package:kanyingyin/widgets/tmdb_network_image.dart';

CloudResourceMediaGroup _seasonMediaGroup() {
  const video = CloudFileEntry(
    id: 'episode',
    remotePath: '/影视/作品/第三季/01.mkv',
    name: '中文剧名 S03E01.mkv',
    size: 200,
    modifiedAt: null,
    isDirectory: false,
  );
  final record = CloudWorkTmdbRecord.matched(
    sourceId: 'source',
    workKey: 'source|work|show',
    workRootId: 'show',
    workRootPath: '/影视/作品',
    remoteName: '作品原名',
    metadata: TmdbMetadata(
      id: 42,
      mediaType: TmdbMediaType.tv,
      title: '中文剧名',
      language: 'zh-CN',
      matchedAt: DateTime.utc(2026, 7, 20),
      matchConfidence: 1,
      seasons: const <TmdbSeasonMetadata>[
        TmdbSeasonMetadata(
          id: 300,
          seasonNumber: 3,
          name: '第 3 季',
          episodeCount: 6,
          posterUrl: '/season-3.jpg',
        ),
      ],
    ),
    checkedAt: DateTime.utc(2026, 7, 20),
  );
  final season = CloudResourceSeasonGroup(
    seasonNumber: 3,
    videos: const <CloudFileEntry>[video],
    metadata: record.seasons.single,
  );
  return CloudResourceMediaGroup(
    stableKey: 'source|work|show|season:3',
    workKey: 'source|work|show',
    displayName: '中文剧名 第 3 季',
    seriesName: '中文剧名',
    isSeries: true,
    seasonNumber: 3,
    videos: const <CloudFileEntry>[video],
    seasons: <CloudResourceSeasonGroup>[season],
    record: null,
    workRecord: record,
    seasonMetadata: record.seasons.single,
    isWorkScoped: true,
  );
}

CloudResourceMediaGroup _standaloneMediaGroup() {
  const videos = <CloudFileEntry>[
    CloudFileEntry(
      id: 'first',
      remotePath: '/影视/作品/01.mp4',
      name: '01.mp4',
      size: 200,
      modifiedAt: null,
      isDirectory: false,
    ),
    CloudFileEntry(
      id: 'second',
      remotePath: '/影视/作品/02.mp4',
      name: '02.mp4',
      size: 200,
      modifiedAt: null,
      isDirectory: false,
    ),
  ];
  return CloudResourceMediaGroup(
    stableKey: 'source|work|standalone',
    workKey: 'source|work|standalone',
    displayName: '未识别季度作品',
    seriesName: '未识别季度作品',
    isSeries: false,
    videos: videos,
    seasons: const <CloudResourceSeasonGroup>[],
    record: null,
    isWorkScoped: true,
  );
}

CloudResourceMediaGroup _unmatchedMediaGroup() {
  final base = _standaloneMediaGroup();
  final video = base.videos.first;
  final record = CloudResourceTmdbRecord.unmatched(
    sourceId: 'source',
    remoteId: video.id,
    remotePath: video.remotePath,
    displayName: video.name,
    resourceKind: CloudResourceKind.standaloneVideo,
    checkedAt: DateTime.utc(2026, 7, 20),
  );
  return CloudResourceMediaGroup(
    stableKey: base.stableKey,
    workKey: base.workKey,
    displayName: base.displayName,
    seriesName: base.seriesName,
    isSeries: false,
    videos: base.videos,
    seasons: base.seasons,
    record: record,
  );
}

CloudResourceMediaGroup _variantMediaGroup() {
  const videos = <CloudFileEntry>[
    CloudFileEntry(
      id: '4k-1',
      remotePath: '/作品/4K 高码率/The.Resurrected.S01E01.mkv',
      name: '回魂计 S01E01 [4K 高码率].mkv',
      size: 200,
      modifiedAt: null,
      isDirectory: false,
    ),
    CloudFileEntry(
      id: 'embedded-1',
      remotePath: '/作品/内封/The.Resurrected.S01E01.mkv',
      name: '回魂计 S01E01 [1080p 内封简繁英].mkv',
      size: 200,
      modifiedAt: null,
      isDirectory: false,
    ),
    CloudFileEntry(
      id: 'burned-in-1',
      remotePath: '/作品/内嵌/The.Resurrected.S01E01.mkv',
      name: '回魂计 S01E01 [1080p 内嵌中字].mkv',
      size: 200,
      modifiedAt: null,
      isDirectory: false,
    ),
  ];
  final season = CloudResourceSeasonGroup(
    seasonNumber: 1,
    videos: videos,
    uniqueEpisodeCount: 9,
  );
  return CloudResourceMediaGroup(
    stableKey: 'source|work|resurrected|season:1',
    workKey: 'source|work|resurrected',
    displayName: '回魂计 第 1 季',
    seriesName: '回魂计',
    isSeries: true,
    seasonNumber: 1,
    videos: videos,
    seasons: <CloudResourceSeasonGroup>[season],
    record: null,
    uniqueEpisodeCount: 9,
    isWorkScoped: true,
  );
}

CloudResourceMediaGroup _indexedVariantMediaGroup({required int? tmdbId}) {
  const sourceId = 'source';
  const workKey = 'source|work|duplicate-episodes';
  const root = CloudFileEntry(
    id: 'duplicate-episodes',
    remotePath: '/影视/测试剧',
    name: '测试剧',
    size: 0,
    modifiedAt: null,
    isDirectory: true,
  );
  const work = CloudWorkIdentity(
    sourceId: sourceId,
    workKey: workKey,
    root: root,
    remoteName: '测试剧',
    displayTitle: '测试剧',
    titleCandidates: <String>['测试剧'],
    seasons: <CloudSeasonIdentity>[
      CloudSeasonIdentity(
        workKey: workKey,
        seasonNumber: 3,
        displayName: '测试剧 第 3 季',
        remoteDirectories: <CloudFileEntry>[],
        episodes: <CloudEpisodeIdentity>[],
      ),
    ],
  );
  final items = <CloudMediaIndexItem>[];
  for (var episode = 1; episode <= 6; episode++) {
    final token = episode.toString().padLeft(2, '0');
    for (final (id, folder, tags) in const <(String, String, MediaReleaseTags)>[
      (
        'web',
        '第 3 季 - 2160p WEB-DL H265 DDP 5.1 Atmos',
        MediaReleaseTags(
          resolution: '2160p',
          source: 'WEB-DL',
          codec: 'H265',
          audio: <String>['DDP 5.1', 'Atmos'],
        ),
      ),
      (
        'dv',
        '第三季（2025）4K DV&HDR',
        MediaReleaseTags(
          resolution: '4K',
          dynamicRange: <String>['DV', 'HDR'],
        ),
      ),
    ]) {
      items.add(
        CloudMediaIndexItem(
          sourceId: sourceId,
          remoteId: '$id-$episode',
          remotePath: '/影视/测试剧/$folder/$token.mkv',
          name: '$token.mkv',
          remoteName: '$token.mkv',
          displayName: '测试剧 S03E$token.mkv',
          tmdbId: tmdbId,
          workKey: workKey,
          workRootId: root.id,
          workRootPath: root.remotePath,
          size: 1024,
          modifiedAt: null,
          seriesName: '测试剧',
          seasonNumber: 3,
          episodeNumber: episode,
          mediaType: CloudMediaType.episode,
          releaseTags: tags,
        ),
      );
    }
  }
  return CloudResourceCollectionGrouper()
      .group(
        items: items,
        works: const <CloudWorkIdentity>[work],
        query: '',
      )
      .groups
      .single;
}

CloudResourceMediaGroup _conflictMediaGroup() {
  const video = CloudFileEntry(
    id: 'conflict-episode',
    remotePath: '/作品/The.Resurrected.S01E01.mkv',
    name: 'The Resurrected S01E01.mkv',
    size: 200,
    modifiedAt: null,
    isDirectory: false,
  );
  final record = CloudWorkTmdbRecord.conflict(
    sourceId: 'source',
    workKey: 'source|work|conflict',
    workRootId: 'conflict',
    workRootPath: '/作品',
    remoteName: 'H-回-云鬼-计 【台剧】',
    checkedAt: DateTime.utc(2026, 7, 20),
  );
  return CloudResourceMediaGroup(
    stableKey: 'source|work|conflict|season:1',
    workKey: 'source|work|conflict',
    displayName: 'The Resurrected 第 1 季',
    seriesName: 'The Resurrected',
    isSeries: true,
    seasonNumber: 1,
    videos: const <CloudFileEntry>[video],
    seasons: <CloudResourceSeasonGroup>[
      CloudResourceSeasonGroup(
        seasonNumber: 1,
        videos: const <CloudFileEntry>[video],
      ),
    ],
    record: null,
    workRecord: record,
    isWorkScoped: true,
  );
}

Future<void> _openCloudMoreActions(WidgetTester tester) async {
  await tester.tap(find.byTooltip('更多网盘操作'));
  await tester.pump();
  // 等菜单完整展开，避免最后一项仍在动画裁剪区域内。
  final route = ModalRoute.of(tester.element(find.text('移除当前来源')));
  await tester.pump(route!.transitionDuration);
}

void main() {
  testWidgets('Android TV 首次加载只恢复快照且 Windows 保持自动扫描', (tester) async {
    final tvController = _RecordingLoadCloudResourcesController();
    await tester.pumpWidget(
      MaterialApp(
        home: CloudResourcesPage(
          controller: tvController,
          capabilities: AppPlatformCapabilities.android.copyWith(
            television: true,
            androidSdkInt: 28,
          ),
        ),
      ),
    );
    await tester.pump();

    expect(tvController.startScanValues, <bool>[false]);
    tvController.dispose();

    final windowsController = _RecordingLoadCloudResourcesController();
    await tester.pumpWidget(
      MaterialApp(
        home: CloudResourcesPage(
          key: const ValueKey<String>('windows-cloud-resources-page'),
          controller: windowsController,
          capabilities: AppPlatformCapabilities.windows,
        ),
      ),
    );
    await tester.pump();

    expect(windowsController.startScanValues, <bool>[true]);

    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
    await tester.pumpWidget(
      MaterialApp(
        home: CloudResourcesPage(
          key: const ValueKey<String>('windows-cloud-resources-page-again'),
          controller: windowsController,
          capabilities: AppPlatformCapabilities.windows,
        ),
      ),
    );
    await tester.pump();

    expect(windowsController.startScanValues, <bool>[true]);
    await windowsController.load();
    expect(windowsController.startScanValues, <bool>[true, true]);
    windowsController.dispose();
  });

  test('网盘控制器加载完整季度并保存逐视频匹配', () async {
    final credentials = MemoryCloudCredentialStore();
    final sourceRepository = CloudSourceRepository(
      storage: MemoryCloudSourceStorage(),
      credentialStore: credentials,
    );
    await sourceRepository.save(_quarkSource);
    final indexRepository = CloudMediaIndexRepository(
      storage: MemoryCloudMediaIndexStorage(),
    );
    const video = CloudFileEntry(
      id: 'episode',
      remotePath: '/影视/作品/第三季/Show.S03E01.mkv',
      name: 'Show.S03E01.mkv',
      size: 200,
      modifiedAt: null,
      isDirectory: false,
    );
    await indexRepository.replaceSource(
      _quarkSource.id,
      const <CloudMediaIndexItem>[
        CloudMediaIndexItem(
          sourceId: 'quark-source',
          remoteId: 'episode',
          remotePath: '/影视/作品/第三季/Show.S03E01.mkv',
          name: 'Show.S03E01.mkv',
          size: 200,
          modifiedAt: null,
          seriesName: 'Show',
          seasonNumber: 3,
          episodeNumber: 1,
          mediaType: CloudMediaType.episode,
        ),
      ],
      const <String, String>{},
      const <String, List<CloudFileEntry>>{},
      const <String>['/影视'],
    );
    final ruleRepository = CloudEpisodeMatchRuleRepository(
      storage: MemoryCloudEpisodeMatchRuleStorage(),
    );
    final episodeService = CloudEpisodeMatchService(
      ruleRepository: ruleRepository,
      indexRepository: indexRepository,
    );
    final tmdbClient = _ManualEpisodeTmdbClient();
    final tmdbCoordinator = _ManualTmdbCoordinator();
    final controller = CloudResourcesController(
      repository: sourceRepository,
      credentialStore: credentials,
      mediaIndexRepository: indexRepository,
      tmdbCoordinator: tmdbCoordinator,
      episodeMatchService: episodeService,
      tmdbApiKeyProvider: TmdbApiKeyProvider(userKeyReader: () => 'key'),
      tmdbClientContextRegistry: TmdbClientContextRegistry(
        clientFactory: (_) => tmdbClient,
      ),
      minRecognizedVideoSizeBytesProvider: () => 0,
    );
    await controller.reloadSourcesAndSnapshot(
      preferredSourceId: _quarkSource.id,
    );
    final group = CloudResourceMediaGroup(
      stableKey: 'manual-season-3',
      workKey: 'manual-season-3',
      displayName: 'Show 第 3 季',
      seriesName: 'Show',
      isSeries: true,
      seasonNumber: 3,
      videos: const <CloudFileEntry>[video],
      seasons: const <CloudResourceSeasonGroup>[],
      record: null,
      isWorkScoped: true,
    );

    final matchController =
        await controller.manualEpisodeMatchControllerForGroup(
      group: group,
      selectedSeries: _manualEpisodeMetadata(summaryOnly: true),
    );
    await matchController.initialize();
    matchController.assignEpisode('episode', 2);
    final outcome = await controller.saveManualEpisodeAssignments(
      group: group,
      assignments: matchController.assignments,
      metadata: matchController.metadata,
      selectedSeasonNumber: 3,
    );

    expect(tmdbClient.detailsCalls, 1);
    expect(tmdbClient.seasonCalls, <int>[3]);
    expect(outcome.indexSynced, isTrue);
    expect(tmdbCoordinator.selectedCandidate?.seasons.single.episodes,
        hasLength(2));
    final updated = controller.detailsFor(video);
    expect(updated.episodeNumber, 2);
    expect(updated.tmdbTitle, '异世界悠闲农家');
    expect(updated.displayName, '异世界悠闲农家 S03E02 第一位村民.mkv');
    expect(await ruleRepository.getBySource(_quarkSource.id), hasLength(1));
    controller.dispose();
  });

  test('单季度手动改选 TMDB 季度后作品同步使用新的季度号', () async {
    final credentials = MemoryCloudCredentialStore();
    final sourceRepository = CloudSourceRepository(
      storage: MemoryCloudSourceStorage(),
      credentialStore: credentials,
    );
    await sourceRepository.save(_quarkSource);
    final indexRepository = CloudMediaIndexRepository(
      storage: MemoryCloudMediaIndexStorage(),
    );
    const video = CloudFileEntry(
      id: 'episode-1',
      remotePath: '/影视/古灵精探B/第 2 季/古灵精探B.S02E01.mp4',
      name: '古灵精探B.S02E01.mp4',
      size: 200,
      modifiedAt: null,
      isDirectory: false,
    );
    await indexRepository.replaceSource(
      _quarkSource.id,
      const <CloudMediaIndexItem>[
        CloudMediaIndexItem(
          sourceId: 'quark-source',
          remoteId: 'episode-1',
          remotePath: '/影视/古灵精探B/第 2 季/古灵精探B.S02E01.mp4',
          name: '古灵精探B.S02E01.mp4',
          workKey: 'quark-source|work|work-root',
          workRootId: 'work-root',
          workRootPath: '/影视/古灵精探B',
          size: 200,
          modifiedAt: null,
          seriesName: '古灵精探B',
          seasonNumber: 2,
          episodeNumber: 1,
          mediaType: CloudMediaType.episode,
        ),
      ],
      const <String, String>{},
      const <String, List<CloudFileEntry>>{
        '/影视': <CloudFileEntry>[
          CloudFileEntry(
            id: 'work-root',
            remotePath: '/影视/古灵精探B',
            name: '古灵精探B',
            size: 0,
            modifiedAt: null,
            isDirectory: true,
          ),
        ],
        '/影视/古灵精探B': <CloudFileEntry>[
          CloudFileEntry(
            id: 'season-2',
            remotePath: '/影视/古灵精探B/第 2 季',
            name: '第 2 季',
            size: 0,
            modifiedAt: null,
            isDirectory: true,
          ),
        ],
        '/影视/古灵精探B/第 2 季': <CloudFileEntry>[video],
      },
      const <String>['/影视'],
    );
    final episodeService = CloudEpisodeMatchService(
      ruleRepository: CloudEpisodeMatchRuleRepository(
        storage: MemoryCloudEpisodeMatchRuleStorage(),
      ),
      indexRepository: indexRepository,
    );
    final workCoordinator = _ManualWorkTmdbCoordinator(indexRepository);
    final controller = CloudResourcesController(
      repository: sourceRepository,
      credentialStore: credentials,
      mediaIndexRepository: indexRepository,
      workTmdbCoordinator: workCoordinator,
      episodeMatchService: episodeService,
      tmdbApiKeyProvider: TmdbApiKeyProvider(userKeyReader: () => 'key'),
      tmdbClientContextRegistry: TmdbClientContextRegistry(
        clientFactory: (_) => _SeasonOneManualEpisodeTmdbClient(),
      ),
      minRecognizedVideoSizeBytesProvider: () => 0,
    );
    await controller.reloadSourcesAndSnapshot(
      preferredSourceId: _quarkSource.id,
    );
    final group = controller.collection.groups.single;
    expect(controller.works, hasLength(1));
    expect(controller.works.single.seasons.single.seasonNumber, 2);
    expect(group.workKeys, contains(controller.works.single.workKey));
    final matchController =
        await controller.manualEpisodeMatchControllerForGroup(
      group: group,
      selectedSeries: _seasonOneManualEpisodeMetadata(summaryOnly: true),
    );
    await matchController.initialize();
    await matchController.selectSeason(1);
    matchController.assignEpisode('episode-1', 1);

    await controller.saveManualEpisodeAssignments(
      group: group,
      assignments: matchController.assignments,
      metadata: matchController.metadata,
      selectedSeasonNumber: 1,
    );

    expect(workCoordinator.selectedWork?.seasons.single.seasonNumber, 1);

    workCoordinator.failSelection = true;
    await expectLater(
      controller.saveManualEpisodeAssignments(
        group: group,
        assignments: matchController.assignments,
        metadata: matchController.metadata,
        selectedSeasonNumber: 1,
      ),
      completes,
    );
    controller.dispose();
  });

  test('网盘播放失败诊断不包含异常中的远程地址', () {
    const source = CloudSource(
      id: 'baidu-source',
      type: CloudSourceType.baidu,
      name: '百度网盘',
      baseUrl: 'https://pan.baidu.com',
      rootPaths: <String>['/'],
    );

    final message = cloudPlaybackFailureDiagnostic(
      source,
      StateError('https://d.pcs.baidu.com/file?access_token=secret'),
    );

    expect(message, contains('provider=baidu'));
    expect(message, contains('sourceId=baidu-source'));
    expect(message, contains('errorType=StateError'));
    expect(message, isNot(contains('d.pcs.baidu.com')));
    expect(message, isNot(contains('secret')));
  });

  test('Android 9 TV 播放失败诊断包含安全档位且保持脱敏', () {
    const source = CloudSource(
      id: 'quark-source',
      type: CloudSourceType.quark,
      name: '夸克网盘',
      baseUrl: 'https://pan.quark.cn',
      rootPaths: <String>['/'],
    );
    final capabilities = AppPlatformCapabilities.android.copyWith(
      television: true,
      androidSdkInt: 28,
    );

    final message = cloudPlaybackFailureDiagnostic(
      source,
      StateError('https://dl.quark.cn/file?token=secret'),
      capabilities: capabilities,
    );

    expect(message, contains('provider=quark'));
    expect(message, contains('sdk=28'));
    expect(message, contains('profile=android_tv_safe'));
    expect(message, contains('errorType=StateError'));
    expect(message, isNot(contains('dl.quark.cn')));
    expect(message, isNot(contains('secret')));
  });

  testWidgets('长片名网盘海报保留季号、详细资料和标签，贴边浮窗不超过半张海报', (tester) async {
    const title = 'Re：从零开始的异世界生活';
    final videos = [
      for (var i = 1; i <= 19; i++)
        CloudFileEntry(
          id: 'episode-$i',
          remotePath: '/测试/$i.mkv',
          name: '第 $i 集.mkv',
          size: 1400000000,
          modifiedAt: DateTime(2026, 12, 31),
          isDirectory: false,
          seasonNumber: 4,
          episodeNumber: i,
          releaseTags: const MediaReleaseTags(
            codec: 'HEVC',
            releaseGroup: 'Almighty',
          ),
        ),
    ];
    final group = CloudResourceMediaGroup(
      stableKey: 'test-season-4',
      seriesName: title,
      displayName: '$title 第 4 季',
      seasonNumber: 4,
      isSeries: true,
      isWorkScoped: true,
      videos: videos,
      seasons: [CloudResourceSeasonGroup(seasonNumber: 4, videos: videos)],
      seasonMetadata: TmdbSeasonMetadata(
        id: 4,
        seasonNumber: 4,
        name: '第 4 季',
        episodeCount: videos.length,
        episodes: [
          for (var i = 1; i <= videos.length; i++)
            TmdbEpisodeMetadata(id: i, episodeNumber: i, name: '第 $i 集'),
        ],
      ),
      record: null,
      workRecord: CloudWorkTmdbRecord.matched(
        sourceId: 'source',
        workKey: 'series',
        workRootId: 'test',
        workRootPath: '/测试',
        remoteName: title,
        metadata: TmdbMetadata(
          id: 42,
          mediaType: TmdbMediaType.tv,
          title: title,
          rating: 8.1,
          language: 'zh-CN',
          matchedAt: DateTime.utc(2026, 12, 31),
          matchConfidence: 1,
        ),
        checkedAt: DateTime.utc(2026, 12, 31),
      ),
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: CloudResourcePosterWall(
          sourceId: 'source',
          sourceName: '115',
          collection: CloudResourceCollection(groups: [group]),
          scrapingKeys: const {},
          subtitleVideoKeys: {
            cloudResourceTmdbKey(
              sourceId: 'source',
              remoteId: videos.first.id,
              remotePath: videos.first.remotePath,
            ),
          },
          onOpenGroup: (_) {},
          onEditTitle: (_) {},
          onScrape: (_) {},
          onRematch: (_) {},
        ),
      ),
    ));
    final card = find.byType(ImmersiveMediaCard);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(card));
    await tester.pumpAndSettle();
    final panel = find.byKey(const ValueKey('poster-information'));
    final bounds = tester.getRect(panel);
    final cover = tester.getRect(find.byKey(const ValueKey('poster-surface')));
    expect(cover.top, tester.getRect(card).top - 4);
    expect(bounds.left, cover.left);
    expect(bounds.right, cover.right);
    expect(bounds.bottom, cover.bottom);
    expect(bounds.height, lessThanOrEqualTo(cover.height * 0.5));
    expect(tester.widget<Text>(find.text('$title 第 4 季')).style?.fontSize, 16);
    expect(find.text('19 集'), findsOneWidget);
    final metadata = tester.widget<Text>(find.textContaining('8.1 ★'));
    for (final detail in ['第 1-19 集', 'MKV', 'GB', '2026-12-31']) {
      expect(metadata.data, contains(detail));
    }
    for (final tag in ['来源：115', '有字幕', 'HEVC', 'Almighty', '已刮削']) {
      expect(
          find.descendant(of: panel, matching: find.text(tag)), findsOneWidget);
    }
    expect(tester.getBottomLeft(find.text('HEVC')).dy,
        lessThan(tester.getTopLeft(find.text('来源：115')).dy));
    expect(find.descendant(of: panel, matching: find.byType(Scrollable)),
        findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('季度海报墙和选集只显示当前季度虚拟名称', (tester) async {
    final group = _seasonMediaGroup();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Column(
              children: [
                Expanded(
                  child: CloudResourcePosterWall(
                    sourceId: 'source',
                    collection: CloudResourceCollection(
                        groups: <CloudResourceMediaGroup>[group]),
                    scrapingKeys: const <String>{},
                    onOpenGroup: (_) => showCloudResourceEpisodeSheet(
                      context: context,
                      sourceId: 'source',
                      group: group,
                    ),
                    onEditTitle: (_) {},
                    onScrape: (_) {},
                    onRematch: (_) {},
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final resourceAction = find.byTooltip('资源操作');
    expect(tester.getSize(resourceAction), const Size.square(32));
    final actionButton = tester.widget<IconButton>(
      find.ancestor(of: resourceAction, matching: find.byType(IconButton)),
    );
    expect(actionButton.iconSize, 16);
    expect(find.byIcon(Icons.more_vert), findsOneWidget);
    final actionSurface = tester.widget<Material>(
      find.byKey(const ValueKey<String>('cloud-resource-action-surface')),
    );
    expect(actionSurface.type, MaterialType.transparency);
    expect(find.text('中文剧名 第 3 季'), findsOneWidget);
    expect(
      find.byKey(
        const ValueKey<String>(
          'cloud-poster-source|work|show|season:3',
        ),
      ),
      findsOneWidget,
    );
    await tester.tap(find.byTooltip('资源操作'));
    await tester.pumpAndSettle();
    expect(find.text('修改刮削名称'), findsOneWidget);
    expect(find.text('媒体详情'), findsOneWidget);
    await tester.tap(find.text('媒体详情'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(ImmersiveMediaCard));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey<String>('cloud-resource-episode-sheet')),
        findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(
          const ValueKey<String>('cloud-resource-episode-sheet'),
        ),
        matching: find.text('中文剧名 第 3 季'),
      ),
      findsOneWidget,
    );
    expect(find.text('中文剧名 S03E01.mkv'), findsOneWidget);
    expect(find.text('01.mkv'), findsNothing);
    expect(
        find.byKey(const ValueKey<String>('cloud-season-3')), findsOneWidget);
  });

  testWidgets('单季刮削状态只标记目标季并保留另一季海报 State', (tester) async {
    final first = _seasonMediaGroup();
    final second = CloudResourceMediaGroup(
      stableKey: '${first.workKey}|season:4',
      workKey: first.workKey,
      seriesName: first.seriesName,
      displayName: '中文剧名 第 4 季',
      isSeries: true,
      seasonNumber: 4,
      videos: first.videos,
      seasons: first.seasons,
      record: null,
      workRecord: first.workRecord,
      isWorkScoped: true,
    );
    Widget app(Set<String> keys) => MaterialApp(
          home: Scaffold(
            body: CloudResourcePosterWall(
              sourceId: 'source',
              collection: CloudResourceCollection(
                  groups: <CloudResourceMediaGroup>[first, second]),
              scrapingKeys: keys,
              onOpenGroup: (_) {},
              onEditTitle: (_) {},
              onScrape: (_) {},
              onRematch: (_) {},
            ),
          ),
        );
    await tester.pumpWidget(app(<String>{}));
    await tester.pump();
    final poster =
        find.byKey(ValueKey<String>('cloud-poster-${second.stableKey}'));
    final state = tester.state(poster);
    await tester.pumpWidget(app(<String>{'${first.workKey}|season:3'}));
    final cards = tester
        .widgetList<ImmersiveMediaCard>(find.byType(ImmersiveMediaCard))
        .toList();
    expect(cards.first.loading, isTrue);
    expect(cards.last.loading, isFalse);
    expect(identical(tester.state(poster), state), isTrue);
    await tester.pumpWidget(app(<String>{}));
    await tester.pumpAndSettle();
  });

  testWidgets('季度卡片重新刮削明确标注本季', (tester) async {
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
      body: CloudResourcePosterWall(
        sourceId: 'source',
        collection: CloudResourceCollection(
            groups: <CloudResourceMediaGroup>[_seasonMediaGroup()]),
        scrapingKeys: const <String>{},
        onOpenGroup: (_) {},
        onEditTitle: (_) {},
        onScrape: (_) {},
        onRematch: (_) {},
      ),
    )));
    await tester.tap(find.byTooltip('资源操作'));
    await tester.pumpAndSettle();
    expect(find.text('重新刮削本季'), findsOneWidget);
    expect(find.text('TMDB 刮削'), findsNothing);
    expect(find.text('重新匹配'), findsNothing);
  });

  testWidgets('未匹配的连号剧集只需点击一次匹配整剧', (tester) async {
    final base = _variantMediaGroup();
    final numbered = CloudResourceMediaGroup(
      stableKey: 'source|work|numbered-demo|season:1',
      workKey: 'source|work|numbered-demo',
      seriesName: '示例剧',
      isSeries: true,
      seasonNumber: 1,
      videos: base.videos,
      seasons: base.seasons,
      record: null,
      isWorkScoped: true,
    );
    final calls = <CloudResourceMediaGroup>[];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: CloudResourcePosterWall(
          sourceId: 'source',
          collection: CloudResourceCollection(groups: [numbered]),
          scrapingKeys: const <String>{},
          onOpenGroup: (_) {},
          onEditTitle: (_) {},
          onScrape: calls.add,
          onRematch: (_) => fail('不应进入逐季重刮'),
        ),
      ),
    ));
    await tester.tap(find.byTooltip('资源操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('一键匹配整剧'));
    await tester.pumpAndSettle();
    expect(calls, [numbered]);
  });

  testWidgets('未匹配资源菜单只显示 TMDB 刮削动作', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: CloudResourcePosterWall(
          sourceId: 'source',
          collection: CloudResourceCollection(
            groups: <CloudResourceMediaGroup>[_unmatchedMediaGroup()],
          ),
          scrapingKeys: const <String>{},
          onOpenGroup: (_) {},
          onEditTitle: (_) {},
          onScrape: (_) {},
          onRematch: (_) {},
        ),
      ),
    ));
    await tester.tap(find.byTooltip('资源操作'));
    await tester.pumpAndSettle();

    expect(find.text('TMDB 刮削'), findsOneWidget);
    expect(find.text('重新匹配'), findsNothing);
    expect(find.text('手动确认匹配'), findsNothing);
  });

  testWidgets('没有分类剧集时不显示编辑分类与标签', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: CloudResourcePosterWall(
          sourceId: 'source',
          collection: CloudResourceCollection(
            groups: <CloudResourceMediaGroup>[_standaloneMediaGroup()],
          ),
          scrapingKeys: const <String>{},
          onOpenGroup: (_) {},
          onEditTitle: (_) {},
          onEditTags: (_) {},
          onScrape: (_) {},
          onRematch: (_) {},
          classificationSeriesForGroup: (_) => null,
        ),
      ),
    ));
    await tester.tap(find.byTooltip('资源操作'));
    await tester.pumpAndSettle();

    expect(find.text('编辑分类与标签'), findsNothing);
  });

  testWidgets('TV 网盘海报和季度缩略图限制解码尺寸', (tester) async {
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(1280, 720);
    addTearDown(tester.view.resetPhysicalSize);
    final group = _seasonMediaGroup();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showCloudResourceEpisodeSheet(
                context: context,
                sourceId: 'source',
                group: group,
                capabilities: AppPlatformCapabilities.android.copyWith(
                  television: true,
                  androidSdkInt: 28,
                ),
              ),
              child: CloudResourcePosterWall(
                capabilities: AppPlatformCapabilities.android.copyWith(
                  television: true,
                  androidSdkInt: 28,
                ),
                sourceId: 'source',
                collection: CloudResourceCollection(
                  groups: <CloudResourceMediaGroup>[group],
                ),
                scrapingKeys: const <String>{},
                onOpenGroup: (_) {},
                onEditTitle: (_) {},
                onScrape: (_) {},
                onRematch: (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final poster = tester.widget<TmdbNetworkImage>(
      find.byType(TmdbNetworkImage).first,
    );
    expect(poster.cacheWidth, 720);
    expect(poster.cacheHeight, 1080);
    expect(poster.filterQuality, FilterQuality.medium);

    await tester.tap(find.byType(TextButton));
    await tester.pumpAndSettle();
    final seasonPoster = tester.widget<TmdbNetworkImage>(
      find.byType(TmdbNetworkImage).last,
    );
    expect(seasonPoster.cacheWidth, 368);
    expect(seasonPoster.cacheHeight, 552);
    expect(seasonPoster.filterQuality, FilterQuality.medium);
  });

  testWidgets('网盘海报下载完成前显示媒体占位而不是空白卡片', (tester) async {
    final group = _seasonMediaGroup();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CloudResourcePosterWall(
            sourceId: 'source',
            collection: CloudResourceCollection(
              groups: <CloudResourceMediaGroup>[group],
            ),
            scrapingKeys: const <String>{},
            onOpenGroup: (_) {},
            onEditTitle: (_) {},
            onScrape: (_) {},
            onRematch: (_) {},
          ),
        ),
      ),
    );

    final poster = tester.widget<TmdbNetworkImage>(
      find.byType(TmdbNetworkImage),
    );
    expect(poster.loadingBuilder, isNotNull);
    expect(
      find.byKey(const ValueKey<String>('poster-cover-placeholder')),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(minutes: 2));
  });

  testWidgets('普通资源匹配状态变化时保持同一个海报 State', (tester) async {
    const video = CloudFileEntry(
      id: 'video-fid',
      remotePath: '/影视/动漫.mkv',
      name: '动漫.mkv',
      size: 200,
      modifiedAt: null,
      isDirectory: false,
    );
    CloudResourceMediaGroup group(CloudResourceTmdbRecord record) =>
        CloudResourceMediaGroup(
          stableKey: 'source|card|anime',
          seriesName: '动漫',
          isSeries: false,
          videos: const <CloudFileEntry>[video],
          seasons: const <CloudResourceSeasonGroup>[],
          record: record,
        );
    Widget app(CloudResourceMediaGroup value) => MaterialApp(
          home: Scaffold(
            body: CloudResourcePosterWall(
              sourceId: 'source',
              collection: CloudResourceCollection(
                groups: <CloudResourceMediaGroup>[value],
              ),
              scrapingKeys: const <String>{},
              onOpenGroup: (_) {},
              onEditTitle: (_) {},
              onScrape: (_) {},
              onRematch: (_) {},
            ),
          ),
        );

    final unmatched = CloudResourceTmdbRecord.unmatched(
      sourceId: 'source',
      remoteId: video.id,
      remotePath: video.remotePath,
      displayName: video.name,
      resourceKind: CloudResourceKind.standaloneVideo,
      checkedAt: DateTime.utc(2026, 8, 23),
    );
    await tester.pumpWidget(app(group(unmatched)));
    final originalState = tester.state(find.byType(CloudPosterImage));

    final matched = CloudResourceTmdbRecord.matched(
      sourceId: 'source',
      remoteId: video.id,
      remotePath: video.remotePath,
      displayName: video.name,
      resourceKind: CloudResourceKind.standaloneVideo,
      metadata: TmdbMetadata(
        id: 42,
        mediaType: TmdbMediaType.movie,
        title: '中文片名',
        language: 'zh-CN',
        matchedAt: DateTime.utc(2026, 8, 23),
        matchConfidence: 1,
      ),
      checkedAt: DateTime.utc(2026, 8, 23),
    );
    await tester.pumpWidget(app(group(matched)));

    expect(
      identical(tester.state(find.byType(CloudPosterImage)), originalState),
      isTrue,
    );
  });

  testWidgets('季度识别状态变化时保持同一个海报 State', (tester) async {
    final original = _standaloneMediaGroup();
    final season = CloudResourceMediaGroup(
      stableKey: original.stableKey,
      workKey: original.workKey,
      displayName: '未识别季度作品 第 3 季',
      seriesName: original.seriesName,
      isSeries: true,
      seasonNumber: 3,
      videos: original.videos,
      seasons: original.seasons,
      record: original.record,
      isWorkScoped: true,
    );
    Widget app(CloudResourceMediaGroup value) => MaterialApp(
          home: Scaffold(
            body: CloudResourcePosterWall(
              sourceId: 'source',
              collection: CloudResourceCollection(
                groups: <CloudResourceMediaGroup>[value],
              ),
              scrapingKeys: const <String>{},
              onOpenGroup: (_) {},
              onEditTitle: (_) {},
              onScrape: (_) {},
              onRematch: (_) {},
            ),
          ),
        );

    await tester.pumpWidget(app(original));
    final originalState = tester.state(find.byType(CloudPosterImage));
    await tester.pumpWidget(app(season));

    expect(
      identical(tester.state(find.byType(CloudPosterImage)), originalState),
      isTrue,
    );
  });

  testWidgets('媒体详情显示真实原名路径和发布规格', (tester) async {
    final item = CloudMediaIndexItem(
      sourceId: 'source',
      remoteId: 'episode',
      remotePath: '/影视/作品/第三季（2025）4K DV&HDR/01.mkv',
      name: '01.mkv',
      remoteName: '01.mkv',
      displayName: '中文剧名 S03E01.mkv',
      workKey: 'source|work|show',
      workRootId: 'show',
      workRootPath: '/影视/作品',
      size: 200,
      modifiedAt: null,
      seriesName: '中文剧名',
      seasonNumber: 3,
      episodeNumber: 1,
      mediaType: CloudMediaType.episode,
      releaseTags: const MediaReleaseTags(
        resolution: '4K',
        dynamicRange: <String>['DV', 'HDR'],
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showCloudMediaDetailsDialog(
                context: context,
                item: item,
              ),
              child: const Text('打开详情'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开详情'));
    await tester.pumpAndSettle();
    expect(find.text('媒体详情'), findsOneWidget);
    expect(find.text('01.mkv'), findsOneWidget);
    expect(
      find.text('/影视/作品/第三季（2025）4K DV&HDR/01.mkv'),
      findsOneWidget,
    );
    expect(find.text('S03E01'), findsOneWidget);
    expect(find.text('4K · DV · HDR'), findsOneWidget);
  });

  testWidgets('无季度电影多版本弹层显示版本数量和全部视频', (tester) async {
    final group = _standaloneMediaGroup();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showCloudResourceEpisodeSheet(
                context: context,
                sourceId: 'source',
                group: group,
              ),
              child: const Text('打开选集'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开选集'));
    await tester.pumpAndSettle();

    expect(find.text('未识别季度作品'), findsOneWidget);
    expect(find.text('2 个版本'), findsNWidgets(2));
    expect(find.text('版本 1'), findsOneWidget);
    expect(find.text('版本 2'), findsOneWidget);
    expect(find.text('01.mp4'), findsOneWidget);
    expect(find.text('02.mp4'), findsOneWidget);
  });

  testWidgets('多版本选集显示唯一集数和每个版本标签', (tester) async {
    final group = _variantMediaGroup();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showCloudResourceEpisodeSheet(
                context: context,
                sourceId: 'source',
                group: group,
              ),
              child: const Text('打开多版本选集'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开多版本选集'));
    await tester.pumpAndSettle();

    expect(find.text('9 集'), findsNWidgets(2));
    expect(find.text('S01E01 · 4K 高码率'), findsOneWidget);
    expect(find.text('S01E01 · 1080p 内封简繁英'), findsOneWidget);
    expect(find.text('S01E01 · 1080p 内嵌中字'), findsOneWidget);
    expect(find.byType(ListTile), findsNWidgets(3));
  });

  test('只有目录和画质差异、尚未确认作品的重复集号不自动拆版', () {
    final group = _indexedVariantMediaGroup(tmdbId: null);
    expect(group.videos, hasLength(12));
    expect(group.versions, isEmpty);
    expect(group.seasons.single.versions, isEmpty);
    expect(group.videos.any((video) => video.isShared), isFalse);
  });

  testWidgets('不同资源的重复集号使用索引身份且保留全部版本', (tester) async {
    final group = _indexedVariantMediaGroup(tmdbId: 42);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showCloudResourceEpisodeSheet(
                context: context,
                sourceId: 'source',
                group: group,
              ),
              child: const Text('打开重复集号选集'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开重复集号选集'));
    await tester.pumpAndSettle();

    expect(group.uniqueEpisodeCount, 6);
    expect(group.videos, hasLength(12));
    expect(find.text('6 集'), findsNWidgets(2));
    final versions = group.versions;
    expect(versions, hasLength(2));
    expect(find.byType(ChoiceChip), findsNWidgets(2));
    expect(find.byType(ListTile), findsNWidgets(6));
    for (final version in versions) {
      await tester.tap(find.widgetWithText(ChoiceChip, version.label));
      await tester.pumpAndSettle();
      expect(find.byType(ListTile), findsNWidgets(6));
      expect(find.text('S03E01 · ${version.videos.first.variantLabel}'),
          findsOneWidget);
    }
    expect(find.textContaining('第 2 集'), findsNothing);
  });

  testWidgets('待确认卡片提供菜单和状态标签双入口', (tester) async {
    final group = _conflictMediaGroup();
    var manualMatchCalls = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CloudResourcePosterWall(
            sourceId: 'source',
            collection: CloudResourceCollection(
              groups: <CloudResourceMediaGroup>[group],
            ),
            scrapingKeys: const <String>{},
            onOpenGroup: (_) {},
            onEditTitle: (_) {},
            onScrape: (_) {},
            onRematch: (_) {},
            onManualMatch: (_) => manualMatchCalls++,
          ),
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.byTooltip('资源操作'));
    await tester.pumpAndSettle();
    expect(find.text('手动确认匹配'), findsOneWidget);
    expect(find.text('TMDB 刮削'), findsNothing);
    expect(find.text('重新匹配'), findsNothing);
    expect(find.text('重新刮削本季'), findsNothing);
    await tester.tap(find.text('手动确认匹配'));
    await tester.pumpAndSettle();
    expect(manualMatchCalls, 1);

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(find.byType(ImmersiveMediaCard)));
    await tester.pump(const Duration(milliseconds: 160));
    await tester.tap(
      find.byKey(const ValueKey<String>('cloud-manual-match-badge')),
    );
    await tester.pump();
    expect(manualMatchCalls, 2);
  });

  testWidgets('资源操作菜单把隐藏视频回调给当前卡片', (tester) async {
    final group = _standaloneMediaGroup();
    CloudResourceMediaGroup? hiddenGroup;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CloudResourcePosterWall(
            sourceId: 'source',
            collection: CloudResourceCollection(
              groups: <CloudResourceMediaGroup>[group],
            ),
            scrapingKeys: const <String>{},
            onOpenGroup: (_) {},
            onEditTitle: (_) {},
            onScrape: (_) {},
            onRematch: (_) {},
            onHide: (selected) => hiddenGroup = selected,
          ),
        ),
      ),
    );

    await tester.tap(find.byTooltip('资源操作'));
    await tester.pumpAndSettle();
    expect(find.text('隐藏视频'), findsOneWidget);
    await tester.tap(find.text('隐藏视频'));
    await tester.pumpAndSettle();

    expect(hiddenGroup, same(group));
  });

  testWidgets('网盘资源菜单把匹配剧集回调给当前卡片', (tester) async {
    final group = _standaloneMediaGroup();
    CloudResourceMediaGroup? matchedGroup;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CloudResourcePosterWall(
            sourceId: 'source',
            collection: CloudResourceCollection(
              groups: <CloudResourceMediaGroup>[group],
            ),
            scrapingKeys: const <String>{},
            onOpenGroup: (_) {},
            onEditTitle: (_) {},
            onScrape: (_) {},
            onRematch: (_) {},
            onMatchEpisodes: (selected) => matchedGroup = selected,
          ),
        ),
      ),
    );

    await tester.tap(find.byTooltip('资源操作'));
    await tester.pumpAndSettle();
    expect(find.text('匹配剧集'), findsOneWidget);
    await tester.tap(find.text('匹配剧集'));
    await tester.pumpAndSettle();

    expect(matchedGroup, same(group));
  });

  testWidgets('海报卡多版本隐藏操作可以只隐藏 B 版本', (tester) async {
    final controller = _HideVideoPageController();
    await tester.pumpWidget(
      MaterialApp(home: CloudResourcesPage(controller: controller)),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('资源操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('隐藏视频'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey<String>('hide-video-video-b')),
    );
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, '隐藏所选'));
    await tester.pumpAndSettle();

    expect(controller.hiddenIds, <String>{'video-b'});
    expect(find.text('已隐藏 1 个视频'), findsOneWidget);
    expect(
        tester
            .widget<ImmersiveMediaCard>(find.byType(ImmersiveMediaCard))
            .subtitle,
        '示例电影 [A 版本].mkv');
    controller.dispose();
  });

  testWidgets('顶部更多菜单提供管理已隐藏视频入口', (tester) async {
    final controller = _HideVideoPageController();
    await tester.pumpWidget(
      MaterialApp(home: CloudResourcesPage(controller: controller)),
    );
    await tester.pumpAndSettle();

    await _openCloudMoreActions(tester);

    expect(find.text('管理已隐藏视频'), findsOneWidget);
    controller.dispose();
  });

  testWidgets('全部视频隐藏时显示可恢复空状态', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CloudResourcePosterWall(
            sourceId: 'source',
            collection: CloudResourceCollection(
              groups: const <CloudResourceMediaGroup>[],
            ),
            scrapingKeys: const <String>{},
            hiddenVideoCount: 2,
            onOpenGroup: (_) {},
            onEditTitle: (_) {},
            onScrape: (_) {},
            onRematch: (_) {},
          ),
        ),
      ),
    );

    expect(
      find.text('视频已隐藏，可从更多网盘操作中恢复'),
      findsOneWidget,
    );
  });

  testWidgets('网盘刷新不覆盖未提交的拼音和短英文，回车可立即查', (tester) async {
    final controller = _HideVideoPageController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(home: CloudResourcesPage(controller: controller)),
    );
    await tester.pumpAndSettle();
    final field = find.byKey(const ValueKey('cloud-resource-search'));
    await tester.showKeyboard(field);
    const draft = TextEditingValue(
      text: 'zhong',
      selection: TextSelection.collapsed(offset: 5),
      composing: TextRange(start: 0, end: 5),
    );
    tester.testTextInput.updateEditingValue(draft);
    controller.emitProgress();
    await tester.pump(const Duration(seconds: 1));
    expect(tester.widget<TextField>(field).controller!.value, draft);
    expect(controller.query, isEmpty);
    await tester.enterText(field, 'zh');
    controller.emitProgress();
    await tester.pump(const Duration(seconds: 1));
    expect(tester.widget<TextField>(field).controller!.text, 'zh');
    expect(controller.query, isEmpty);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    expect(controller.query, 'zh');
    expect(find.text('没有找到匹配的视频'), findsOneWidget);
    await tester.tap(find.byTooltip('清空搜索'));
    await tester.pump();
    expect(controller.query, isEmpty);
    expect(find.text('没有找到匹配的视频'), findsNothing);
  });

  testWidgets('搜索无匹配结果时不误报视频已隐藏', (tester) async {
    final controller = _HideVideoPageController(
      hasHistoricalHiddenVideo: true,
    );
    await tester.pumpWidget(
      MaterialApp(home: CloudResourcesPage(controller: controller)),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.widgetWithText(TextField, '搜索全部网盘资源'),
      'zho',
    );
    await tester.pump(const Duration(milliseconds: 280));

    expect(find.text('没有找到匹配的视频'), findsOneWidget);
    expect(find.text('视频已隐藏，可从更多网盘操作中恢复'), findsNothing);
    controller.dispose();
  });

  testWidgets('首次来源读取失败后点击真实重试按钮恢复来源与内容', (tester) async {
    final storage = _RetryCloudSourceStorage();
    final video = _pageVideo('retry-video', '/影视/重试电影.mkv', '重试电影.mkv');
    final fixture = await _PageFixture.create(
      source: _quarkSource,
      sourceStorage: storage,
      entries: [video],
    );
    addTearDown(fixture.controller.dispose);
    storage.failReads = true;
    await tester.pumpWidget(MaterialApp(
      home: CloudResourcesPage(controller: fixture.controller),
    ));
    await tester.pumpAndSettle();
    expect(find.text('网盘来源加载失败'), findsOneWidget);
    expect(fixture.controller.selectedSource, isNull);

    storage.failReads = false;
    final readGate = Completer<void>();
    storage.readGate = readGate;
    final readsBeforeRetry = storage.reads;
    await tester.tap(find.widgetWithText(TextButton, '重试'));
    await tester.tap(find.widgetWithText(TextButton, '重试'));
    expect(storage.reads, readsBeforeRetry + 1);
    storage.readGate = null;
    readGate.complete();
    await tester.pumpAndSettle();

    expect(fixture.controller.selectedSource?.id, _quarkSource.id);
    expect(
        fixture.controller.entries.map((entry) => entry.id), ['retry-video']);
    expect(find.text('网盘来源加载失败'), findsNothing);
    expect(find.textContaining('重试电影'), findsWidgets);
    fixture.controller.setQuery('重试电影');
    final readsAfterRetry = storage.reads;
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    await tester.pumpWidget(MaterialApp(
      home: CloudResourcesPage(controller: fixture.controller),
    ));
    await tester.pumpAndSettle();
    expect(storage.reads, readsAfterRetry);
    expect(fixture.controller.query, '重试电影');
  });

  testWidgets('扫描失败后的真实重试按钮重新扫描且阻止重复请求', (tester) async {
    final storage = _RetryCloudSourceStorage();
    final video = _pageVideo('scan-retry', '/影视/扫描恢复.mkv', '扫描恢复.mkv');
    final client = _RetryPageCloudClient([video]);
    final fixture = await _PageFixture.create(
      source: _quarkSource,
      sourceStorage: storage,
      client: client,
    );
    addTearDown(fixture.controller.dispose);
    await tester.pumpWidget(
        MaterialApp(home: CloudResourcesPage(controller: fixture.controller)));
    await tester.pumpAndSettle();
    expect(fixture.controller.selectedSource?.id, _quarkSource.id);
    expect(find.widgetWithText(TextButton, '重试'), findsOneWidget);
    final gate = Completer<void>();
    client.fail = false;
    client.scanGate = gate;
    final scans = client.scans;
    final reads = storage.reads;

    await tester.tap(find.widgetWithText(TextButton, '重试'));
    await tester.tap(find.widgetWithText(TextButton, '重试'));
    await tester.pump();
    expect(client.scans, scans + 1);
    expect(storage.reads, reads);
    client.scanGate = null;
    gate.complete();
    await tester.pumpAndSettle();

    expect(fixture.controller.entries.single.id, video.id);
    expect(fixture.controller.errorMessage, isNull);
    expect(find.textContaining('扫描恢复'), findsWidgets);
  });

  testWidgets('真实移除最后来源按钮同步清空分类快照', (tester) async {
    final fixture = await _PageFixture.create(
      source: _quarkSource,
      entries: [_pageVideo('removed-video', '/影视/旧电影.mkv', '旧电影.mkv')],
    );
    addTearDown(fixture.controller.dispose);
    await tester.pumpWidget(MaterialApp(
      home: CloudResourcesPage(
        controller: fixture.controller,
        onDeleteSource: fixture.repository.delete,
      ),
    ));
    await tester.pumpAndSettle();
    expect(fixture.controller.mediaLibrarySnapshot.series, isNotEmpty);

    await _openCloudMoreActions(tester);
    await tester.tap(find.text('移除当前来源'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '移除'));
    await tester.pumpAndSettle();

    expect(find.text('还没有可用的网盘来源'), findsOneWidget);
    expect(fixture.controller.mediaLibrarySnapshot.series, isEmpty);
    expect(
        fixture.controller.mediaLibrarySnapshot.filters
            .map((filter) => filter.id),
        ['all']);
  });

  testWidgets('Windows 无来源时显示六种网盘添加入口', (tester) async {
    final fixture = await _PageFixture.create();

    await tester.pumpWidget(
      MaterialApp(
        home: CloudResourcesPage(controller: fixture.controller),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('还没有可用的网盘来源'), findsOneWidget);
    expect(find.text('添加 115 网盘'), findsOneWidget);
    expect(find.text('添加夸克网盘'), findsOneWidget);
    expect(find.text('添加百度网盘'), findsOneWidget);
    expect(find.text('添加迅雷网盘'), findsOneWidget);
    expect(find.text('添加本机 OpenList'), findsOneWidget);
    expect(find.text('添加服务器 OpenList'), findsOneWidget);
    fixture.controller.dispose();
  });

  testWidgets('工具栏在宽窄窗口中靠右排列并保留排序及数量', (tester) async {
    final fixture = await _PageFixture.create(
      source: _quarkSource.copyWith(name: '这是一个很长很长的个人网盘媒体来源名称'),
      entries: [_pageVideo('toolbar-video', '/影视/测试.mkv', '测试.mkv')],
    );
    addTearDown(fixture.controller.dispose);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    for (final width in [1280.0, 800.0, 680.0, 640.0, 390.0, 320.0]) {
      tester.view.physicalSize = Size(width, 900);
      await tester.pumpWidget(MaterialApp(
          home: CloudResourcesPage(controller: fixture.controller)));
      await tester.pumpAndSettle();
      expect(find.text('1 部'), findsOneWidget);
      expect(find.byTooltip('识别任务与变动记录').hitTestable(), findsOneWidget);
      final source = find.byKey(const ValueKey('cloud-sort-selector'));
      final refresh = find.byTooltip('刷新当前来源');
      final more = find.byTooltip('更多网盘操作');
      expect(tester.getCenter(refresh).dx,
          greaterThan(tester.getCenter(source).dx));
      expect(
          tester.getCenter(more).dx, greaterThan(tester.getCenter(refresh).dx));
      expect(width - tester.getTopRight(more).dx, inInclusiveRange(8, 24));
      expect(tester.takeException(), isNull, reason: '窗口宽度 $width');
    }
  });

  testWidgets('来源页分类菜单只提供确认入口且保留已有设置', (tester) async {
    final fixture = await _PageFixture.create(
      source: _quarkSource,
      entries: [_pageVideo('classification-mode', '/影视/测试.mkv', '测试.mkv')],
    );
    addTearDown(fixture.controller.dispose);
    final settings = _RecordingClassificationSettings()..value = 'standard';

    await tester.pumpWidget(MaterialApp(
      home: CloudResourcesPage(
        controller: fixture.controller,
        settings: settings,
        userStateRepository: MediaLibraryUserStateRepository(
          storage: MemoryMediaLibraryUserStateStorage(),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    final menu = find.byKey(const ValueKey('media-classification-menu'));
    expect(menu, findsOneWidget);
    await tester.tap(menu);
    await tester.pumpAndSettle();
    expect(find.text('保守'), findsNothing);
    expect(find.text('标准'), findsNothing);
    expect(find.text('全手动'), findsNothing);
    expect(find.text('待确认（1）'), findsOneWidget);
    expect(find.text('已确认（0）'), findsOneWidget);
    await tester.tap(find.text('待确认（1）'));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('media-classification-review')),
        findsOneWidget);
    expect(settings.value, 'standard');
    expect(fixture.controller.classificationMode.name, 'standard');
    expect(menu, findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('网盘确认入口覆盖当前来源子目录且保存失败后可重试', (tester) async {
    final fixture = await _PageFixture.create(
      source: _quarkSource,
      mediaTagRepository:
          CloudMediaTagRepository(storage: MemoryCloudMediaTagStorage()),
      entries: [
        _pageVideo('pending-a', '/影视/甲/甲片.mkv', '甲片.mkv'),
        _pageVideo('pending-b', '/影视/乙/乙片.mkv', '乙片.mkv'),
      ],
    );
    addTearDown(fixture.controller.dispose);
    final storage = _FailClassificationStorage();
    final repository = MediaLibraryUserStateRepository(storage: storage);
    final playback = Completer<void>();
    addTearDown(() {
      if (!playback.isCompleted) playback.complete();
    });
    await tester.pumpWidget(MaterialApp(
        home: CloudResourcesPage(
      controller: fixture.controller,
      settings: _DefaultClassificationSettings(),
      userStateRepository: repository,
      onPlayRequest: (_) => playback.future,
    )));
    await tester.pumpAndSettle();
    fixture.controller.selectDirectoryScope('/影视/甲');
    fixture.controller.setQuery('没有匹配的片名');
    await tester.pumpAndSettle();
    final menu = find.byKey(const ValueKey('media-classification-menu'));
    await tester.tap(menu);
    await tester.pumpAndSettle();
    expect(find.text('待确认（2）'), findsOneWidget);
    expect(find.text('已确认（0）'), findsOneWidget);
    await tester.tap(find.text('待确认（2）'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('编辑分类与标签'), findsNWidgets(2));
    await tester.tap(find.byTooltip('编辑分类与标签').first);
    await tester.pumpAndSettle();
    storage.failNextWrite = true;
    await tester.tap(find.byKey(const ValueKey('classification-category-电影')));
    await tester.tap(find.byKey(const ValueKey('classification-save')));
    await tester.pumpAndSettle();
    expect(find.text('分类与标签保存失败，已保留选择，请重试。'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('classification-save')));
    await tester.pumpAndSettle();
    expect(find.text('待确认（1）'), findsOneWidget);
    expect(find.text('已确认（1）'), findsOneWidget);
    expect(find.byTooltip('编辑分类与标签'), findsOneWidget);
    await tester.tap(find.widgetWithText(ChoiceChip, '已确认（1）'));
    await tester.pumpAndSettle();
    expect(find.text('已手动确认'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, '关闭'));
    await tester.pumpAndSettle();
    expect(fixture.controller.currentDirectoryScope, '/影视/甲');
    expect(fixture.controller.query, '没有匹配的片名');
    await tester.tap(menu);
    await tester.pumpAndSettle();
    expect(find.text('待确认（1）'), findsOneWidget);
    expect(find.text('已确认（1）'), findsOneWidget);
    await tester.tap(find.text('已确认（1）'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(ListTile).first);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '播放'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('media-classification-review')),
        findsNothing);
    playback.complete();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('确认编辑期间作品移出索引时拒绝保存旧对象', (tester) async {
    final video = _pageVideo('removed-review', '/影视/待移出.mkv', '待移出.mkv');
    final fixture = await _PageFixture.create(
      source: _quarkSource,
      entries: [video],
      mediaTagRepository:
          CloudMediaTagRepository(storage: MemoryCloudMediaTagStorage()),
    );
    addTearDown(fixture.controller.dispose);
    final repository = MediaLibraryUserStateRepository(
        storage: MemoryMediaLibraryUserStateStorage());
    await tester.pumpWidget(MaterialApp(
        home: CloudResourcesPage(
      controller: fixture.controller,
      settings: _DefaultClassificationSettings(),
      userStateRepository: repository,
    )));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('media-classification-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('待确认（1）'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('编辑分类与标签'));
    await tester.pumpAndSettle();
    await fixture.controller.hideVideos([video]);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('classification-category-电影')));
    await tester.tap(find.byKey(const ValueKey('classification-save')));
    await tester.pumpAndSettle();
    expect(find.text('分类与标签保存失败，已保留选择，请重试。'), findsOneWidget);
    expect(
        (await repository.getAll())
            .values
            .any((state) => state.categoryOverride != null),
        isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Windows 已有来源时更多菜单保留六种添加入口', (tester) async {
    final fixture = await _PageFixture.create(source: _quarkSource);

    await tester.pumpWidget(
      MaterialApp(
        home: CloudResourcesPage(controller: fixture.controller),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('更多网盘操作'));
    await tester.pumpAndSettle();
    expect(find.text('添加 115 网盘'), findsOneWidget);
    expect(find.text('添加夸克网盘'), findsOneWidget);
    expect(find.text('添加百度网盘'), findsOneWidget);
    expect(find.text('添加迅雷网盘'), findsOneWidget);
    expect(find.text('添加本机 OpenList'), findsOneWidget);
    expect(find.text('添加服务器 OpenList'), findsOneWidget);
    expect(find.text('管理网盘来源'), findsOneWidget);
    expect(find.text('调试中'), findsNothing);
    fixture.controller.dispose();
  });

  testWidgets('迅雷和 OpenList 快捷新增后刷新并选中新来源', (tester) async {
    final xunleiFixture = await _PageFixture.create();
    const xunlei = CloudSource(
      id: 'xunlei-added',
      type: CloudSourceType.xunlei,
      name: '迅雷新来源',
      baseUrl: 'https://pan.xunlei.com',
      rootPaths: <String>[],
    );
    await tester.pumpWidget(MaterialApp(
      home: CloudResourcesPage(
        controller: xunleiFixture.controller,
        onAddXunlei: () async {
          await xunleiFixture.repository.save(xunlei);
          return xunlei.id;
        },
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('添加迅雷网盘'));
    await tester.pumpAndSettle();
    expect(xunleiFixture.controller.selectedSource?.id, xunlei.id);
    xunleiFixture.controller.dispose();
    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));

    final openListFixture = await _PageFixture.create();
    const openList = CloudSource(
      id: 'openlist-added',
      type: CloudSourceType.openList,
      name: 'OpenList 新来源',
      baseUrl: 'https://openlist.example.invalid',
      rootPaths: <String>[],
    );
    await tester.pumpWidget(MaterialApp(
      home: CloudResourcesPage(
        controller: openListFixture.controller,
        onAddOpenList: () async {
          await openListFixture.repository.save(openList);
          return openList.id;
        },
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('添加服务器 OpenList'));
    await tester.pumpAndSettle();
    expect(openListFixture.controller.selectedSource?.id, openList.id);
    openListFixture.controller.dispose();
  });

  testWidgets('显示来源和视频且隐藏文件夹与字幕文件', (tester) async {
    final fixture = await _PageFixture.create(
      source: const CloudSource(
        id: 'quark-source',
        type: CloudSourceType.quark,
        name: '夸克媒体库',
        baseUrl: 'https://pan.quark.cn',
        rootPaths: <String>['/影视'],
        rootRefs: <CloudRemoteRef>[
          CloudRemoteRef(id: 'root-fid', path: '/影视'),
        ],
      ),
      entries: <CloudFileEntry>[
        const CloudFileEntry(
          id: 'folder-fid',
          remotePath: '/影视/动漫',
          name: '动漫',
          size: 0,
          modifiedAt: null,
          isDirectory: true,
        ),
        CloudFileEntry(
          id: 'video-fid',
          remotePath: '/影视/第01集.mkv',
          name: '第01集.mkv',
          size: 1024 * 1024 * 700,
          modifiedAt: DateTime(2026, 7, 19),
          isDirectory: false,
        ),
        const CloudFileEntry(
          id: 'subtitle-fid',
          remotePath: '/影视/第01集.ass',
          name: '第01集.ass',
          size: 1024,
          modifiedAt: null,
          isDirectory: false,
        ),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: CloudResourcesPage(controller: fixture.controller),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('网盘媒体库'), findsOneWidget);
    expect(find.byKey(const ValueKey('cloud-quick-夸克')), findsOneWidget);
    expect(find.byKey(const ValueKey('cloud-quick-动漫')), findsOneWidget);
    expect(
        find.descendant(
            of: find.byType(ImmersiveMediaCard), matching: find.text('动漫')),
        findsNothing);
    expect(
        tester
            .widget<ImmersiveMediaCard>(find.byType(ImmersiveMediaCard))
            .subtitle,
        '第01集.mkv');
    expect(find.text('第01集.ass'), findsNothing);
    expect(find.textContaining('700.0 MB'), findsOneWidget);
    expect(find.textContaining('2026-07-19'), findsOneWidget);
    expect(find.text('有字幕'), findsOneWidget);
    expect(find.text('无字幕'), findsNothing);
    expect(
      find.widgetWithText(TextField, '搜索全部网盘资源'),
      findsOneWidget,
    );
    expect(find.text('已汇总全部媒体根目录'), findsNothing);
    expect(find.byTooltip('返回上级'), findsNothing);
    expect(find.byTooltip('管理网盘来源'), findsNothing);
    expect(find.byTooltip('刷新当前来源'), findsOneWidget);
    expect(find.byTooltip('更多网盘操作'), findsOneWidget);
    final filter = tester.widget<PopupMenuButton<String>>(
      find.byKey(const ValueKey<String>('cloud-resource-filter')),
    );
    expect(filter.enabled, isTrue);
    expect(filter.constraints, isNotNull);
    await tester.tap(find.byTooltip('筛选'));
    await tester.pumpAndSettle();
    expect(find.text('暂无类型标签'), findsOneWidget);
    expect(find.text('刮削当前来源生成标签'), findsOneWidget);
    await tester.tapAt(const Offset(2, 2));
    await tester.pumpAndSettle();
    expect(find.text('自动整理当前来源'), findsNothing);
    expect(find.text('刮削当前来源'), findsNothing);
    expect(find.text('移除当前来源'), findsNothing);
    await _openCloudMoreActions(tester);
    expect(find.text('自动整理当前来源'), findsOneWidget);
    expect(find.text('刮削当前来源'), findsOneWidget);
    expect(find.text('移除当前来源'), findsOneWidget);
    await tester.tapAt(const Offset(2, 2));
    await tester.pumpAndSettle();
    fixture.controller.dispose();
  });

  testWidgets('网盘媒体库不显示目录导航且展示全部海报', (tester) async {
    final fixture = await _PageFixture.create(
      source: _quarkSource,
      entries: <CloudFileEntry>[
        CloudFileEntry(
          id: 'movie-a',
          remotePath: '/影视/电影/影片 A.mkv',
          name: '影片 A.mkv',
          size: 1024 * 1024 * 700,
          modifiedAt: DateTime(2026, 7, 24),
          isDirectory: false,
        ),
        CloudFileEntry(
          id: 'show-b',
          remotePath: '/影视/剧集/剧集 B.mkv',
          name: '剧集 B.mkv',
          size: 1024 * 1024 * 700,
          modifiedAt: DateTime(2026, 7, 24),
          isDirectory: false,
        ),
      ],
    );
    await tester.pumpWidget(
      MaterialApp(home: CloudResourcesPage(controller: fixture.controller)),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey<String>('cloud-directory-address')),
      findsNothing,
    );
    expect(find.text('已汇总全部媒体根目录'), findsNothing);
    expect(find.byTooltip('返回上级'), findsNothing);
    expect(
        tester
            .widgetList<ImmersiveMediaCard>(find.byType(ImmersiveMediaCard))
            .map((card) => card.subtitle),
        unorderedEquals(['影片 A.mkv', '剧集 B.mkv']));
    fixture.controller.dispose();
  });

  testWidgets('排序菜单右侧的类型菜单支持多选任一匹配和清除', (tester) async {
    final entries = <CloudFileEntry>[
      _pageVideo('science-fiction', '/影视/科幻作品.mkv', '科幻作品.mkv'),
      _pageVideo('documentary', '/影视/纪录片作品.mkv', '纪录片作品.mkv'),
    ];
    final indexedItems = <CloudMediaIndexItem>[
      _pageIndexedVideo(entries[0], const <String>['科幻']),
      _pageIndexedVideo(entries[1], const <String>['纪录片']),
    ];
    final fixture = await _PageFixture.create(
      source: _quarkSource,
      entries: entries,
      snapshotOnly: true,
      indexedItems: indexedItems,
    );
    final states = await _confirmSampleGenres(fixture.controller, indexedItems);
    await tester.pumpWidget(
      MaterialApp(
          home: CloudResourcesPage(
        controller: fixture.controller,
        userStateRepository: states,
        settings: _DefaultClassificationSettings(),
      )),
    );
    await tester.pumpAndSettle();

    final sourceSelector = find.byKey(
      const ValueKey<String>('cloud-sort-selector'),
    );
    final filter = find.byKey(const ValueKey<String>('cloud-resource-filter'));
    expect(filter, findsOneWidget);
    expect(tester.getCenter(filter).dx,
        greaterThan(tester.getCenter(sourceSelector).dx));
    expect(tester.getCenter(sourceSelector).dx,
        greaterThan(tester.getCenter(find.text('网盘媒体库')).dx));
    await tester.tap(find.byTooltip('筛选'));
    await tester.pumpAndSettle();
    await tester.tap(_checkedCloudGenreItem('科幻'));
    await tester.pumpAndSettle();
    expect(find.text('科幻作品'), findsOneWidget);
    expect(find.text('纪录片作品'), findsNothing);

    await tester.tap(find.byTooltip('筛选'));
    await tester.pumpAndSettle();
    await tester.tap(_checkedCloudGenreItem('纪录片'));
    await tester.pumpAndSettle();
    expect(find.text('科幻作品'), findsOneWidget);
    expect(find.text('纪录片作品'), findsOneWidget);

    await tester.tap(find.byTooltip('筛选'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('清除'));
    await tester.pumpAndSettle();
    expect(fixture.controller.selectedGenres, isEmpty);
    fixture.controller.dispose();
  });

  testWidgets('网盘标签菜单超出首屏高度时支持内部滚动', (tester) async {
    final entries = List<CloudFileEntry>.generate(
      20,
      (index) => _pageVideo(
        'genre-$index',
        '/影视/类型-$index.mkv',
        '类型-$index.mkv',
      ),
    );
    final indexedItems = List<CloudMediaIndexItem>.generate(
      entries.length,
      (index) => _pageIndexedVideo(entries[index], <String>['类型 $index']),
    );
    final fixture = await _PageFixture.create(
      source: _quarkSource,
      entries: entries,
      snapshotOnly: true,
      indexedItems: indexedItems,
    );
    final states = await _confirmSampleGenres(fixture.controller, indexedItems);
    await tester.pumpWidget(
      MaterialApp(
          home: CloudResourcesPage(
        controller: fixture.controller,
        userStateRepository: states,
        settings: _DefaultClassificationSettings(),
      )),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('筛选'));
    await tester.pumpAndSettle();
    final menuScrollable = find.ancestor(
      of: find.text('类型 19'),
      matching: find.byType(Scrollable),
    );
    expect(menuScrollable, findsOneWidget);
    final state = tester.state<ScrollableState>(menuScrollable);
    expect(state.position.maxScrollExtent, greaterThan(0));
    await tester.drag(menuScrollable, const Offset(0, -220));
    await tester.pumpAndSettle();
    expect(state.position.pixels, greaterThan(0));
    fixture.controller.dispose();
  });

  testWidgets('没有类型标签时可从标签菜单直接刮削当前来源', (tester) async {
    final coordinator = _ManualTmdbCoordinator();
    final fixture = await _PageFixture.create(
      source: _quarkSource,
      entries: <CloudFileEntry>[
        _pageVideo('untagged', '/影视/未刮削.mkv', '未刮削.mkv'),
      ],
      tmdbCoordinator: coordinator,
    );
    await tester.pumpWidget(
      MaterialApp(home: CloudResourcesPage(controller: fixture.controller)),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('筛选'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('刮削当前来源生成标签'));
    await tester.pumpAndSettle();

    expect(coordinator.scrapedTarget?.remote.id, 'untagged');
    expect(find.textContaining('当前来源刮削完成'), findsOneWidget);
    fixture.controller.dispose();
  });

  testWidgets('资源菜单支持新增自定义标签并可从当前来源筛选', (tester) async {
    final entries = <CloudFileEntry>[
      _pageVideo('custom-tag-video', '/影视/收藏.mkv', '收藏.mkv'),
    ];
    final fixture = await _PageFixture.create(
      source: _quarkSource,
      entries: entries,
      snapshotOnly: true,
      indexedItems: <CloudMediaIndexItem>[
        _pageIndexedVideo(entries.single, const <String>[]),
      ],
      mediaTagRepository: CloudMediaTagRepository(
        storage: MemoryCloudMediaTagStorage(),
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
          home: CloudResourcesPage(
        controller: fixture.controller,
        userStateRepository: MediaLibraryUserStateRepository(
          storage: MemoryMediaLibraryUserStateStorage(),
        ),
        settings: _DefaultClassificationSettings(),
      )),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('资源操作'));
    await tester.pumpAndSettle();
    expect(find.text('编辑分类与标签'), findsOneWidget);
    await tester.tap(find.text('编辑分类与标签'));
    await tester.pumpAndSettle();
    expect(find.text('编辑分类与标签'), findsOneWidget);

    await tester.ensureVisible(
        find.byKey(const ValueKey('classification-custom-tag-input')));
    await tester.enterText(
      find.byKey(const ValueKey('classification-custom-tag-input')),
      '收藏',
    );
    await tester.tap(find.byTooltip('添加自定义标签'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(InputChip, '收藏'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('classification-save')));
    await tester.pumpAndSettle();

    expect(fixture.controller.availableCustomTags, <String>['收藏']);
    await tester.tap(find.byTooltip('筛选'));
    await tester.pumpAndSettle();
    expect(find.text('自定义标签'), findsOneWidget);
    await tester.tap(_checkedCloudGenreItem('收藏'));
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<ImmersiveMediaCard>(find.byType(ImmersiveMediaCard))
            .subtitle,
        '收藏.mkv');
    fixture.controller.dispose();
  });

  for (final tagReadFailure in [true, false]) {
    testWidgets('${tagReadFailure ? '标签回读' : '分类写入'}失败时恢复旧标签和筛选且保留编辑',
        (tester) async {
      final entry = _pageVideo('rollback-video', '/影视/回滚.mkv', '回滚.mkv');
      final tags = _FailAfterWriteTagRepository();
      final fixture = await _PageFixture.create(
        source: _quarkSource,
        entries: [entry],
        snapshotOnly: true,
        indexedItems: [_pageIndexedVideo(entry, const [])],
        mediaTagRepository: tags,
      );
      final stateStorage = _FailClassificationStorage();
      final states = MediaLibraryUserStateRepository(storage: stateStorage);
      await tester.pumpWidget(MaterialApp(
          home: CloudResourcesPage(
        controller: fixture.controller,
        userStateRepository: states,
        settings: _DefaultClassificationSettings(),
      )));
      await tester.pumpAndSettle();
      final group = fixture.controller.collection.groups.single;
      await fixture.controller.saveCustomTags(group, ['收藏']);
      fixture.controller.toggleGenre('收藏');
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('资源操作'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('编辑分类与标签'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(
          find.byKey(const ValueKey('classification-custom-tag-input')));
      await tester.tap(find.descendant(
        of: find.widgetWithText(InputChip, '收藏'),
        matching: find.byIcon(Icons.clear),
      ));
      await tester.enterText(
          find.byKey(const ValueKey('classification-custom-tag-input')), '新增');
      await tester.tap(find.byTooltip('添加自定义标签'));
      tags.failNextReadAfterSave = tagReadFailure;
      stateStorage.failNextWrite = !tagReadFailure;
      await tester.tap(find.byKey(const ValueKey('classification-save')));
      await tester.pumpAndSettle();

      expect(find.textContaining('保存失败'), findsOneWidget);
      expect(find.widgetWithText(InputChip, '新增'), findsOneWidget);
      expect((await tags.getBySource(_quarkSource.id)).values.single, ['收藏']);
      expect(fixture.controller.customTagsForGroup(group), ['收藏']);
      expect(fixture.controller.selectedGenres, {'收藏'});
      expect(await states.get(group.stableKey), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      fixture.controller.dispose();
    });
  }

  testWidgets('点击视频使用来源 ID、远程 ID 和同名字幕播放', (tester) async {
    CloudResourcePlaybackRequest? playbackRequest;
    final fixture = await _PageFixture.create(
      source: _quarkSource,
      entries: const <CloudFileEntry>[
        CloudFileEntry(
          id: 'video-fid',
          remotePath: '/影视/第01集.mkv',
          name: '第01集.mkv',
          size: 1024 * 1024 * 700,
          modifiedAt: null,
          isDirectory: false,
        ),
        CloudFileEntry(
          id: 'subtitle-fid',
          remotePath: '/影视/第01集.ass',
          name: '第01集.ass',
          size: 1024,
          modifiedAt: null,
          isDirectory: false,
        ),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: CloudResourcesPage(
          controller: fixture.controller,
          onPlayRequest: (value) async => playbackRequest = value,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byType(ImmersiveMediaCard));
    await tester.pump();

    expect(playbackRequest?.targets, hasLength(1));
    final target = playbackRequest?.targets.single;
    expect(target?.sourceId, 'quark-source');
    expect(target?.remoteId, 'video-fid');
    expect(target?.remotePath, '/影视/第01集.mkv');
    expect(target?.subtitleRemoteId, 'subtitle-fid');
    expect(target?.subtitleRemotePath, '/影视/第01集.ass');
    expect(playbackRequest?.selectedStableId, target?.stableId);
    fixture.controller.dispose();
  });

  testWidgets('Android 手机点击任一资源先显示图二选集详情', (tester) async {
    final fixture = await _PageFixture.create(
      source: _quarkSource,
      entries: const <CloudFileEntry>[
        CloudFileEntry(
          id: 'android-video',
          remotePath: '/影视/安卓电影.mkv',
          name: '安卓电影.mkv',
          size: 1024 * 1024 * 700,
          modifiedAt: null,
          isDirectory: false,
        ),
      ],
    );
    CloudResourcePlaybackRequest? playbackRequest;

    await tester.pumpWidget(
      MaterialApp(
        home: CloudResourcesPage(
          controller: fixture.controller,
          capabilities: AppPlatformCapabilities.android,
          onPlayRequest: (request) async => playbackRequest = request,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byType(ImmersiveMediaCard));
    await tester.pumpAndSettle();

    final sheet = find.byKey(
      const ValueKey<String>('cloud-resource-episode-sheet'),
    );
    expect(sheet, findsOneWidget);
    expect(find.descendant(of: sheet, matching: find.text('安卓电影.mkv')),
        findsOneWidget);
    expect(playbackRequest, isNull);

    await tester.tap(
      find.descendant(of: sheet, matching: find.byType(ListTile)),
    );
    await tester.pumpAndSettle();
    expect(playbackRequest?.targets.single.remoteId, 'android-video');
    fixture.controller.dispose();
  });

  testWidgets('播放请求进行中连续点击只进入一次', (tester) async {
    final release = Completer<void>();
    var calls = 0;
    final fixture = await _PageFixture.create(
      source: _quarkSource,
      entries: const <CloudFileEntry>[
        CloudFileEntry(
          id: 'video-fid',
          remotePath: '/影视/电影.mkv',
          name: '电影.mkv',
          size: 1024 * 1024 * 700,
          modifiedAt: null,
          isDirectory: false,
        ),
      ],
    );
    await tester.pumpWidget(
      MaterialApp(
        home: CloudResourcesPage(
          controller: fixture.controller,
          onPlayRequest: (_) async {
            calls++;
            await release.future;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    final card = find.byType(ImmersiveMediaCard).first;
    await tester.tap(card);
    await tester.pump();
    await tester.tap(card);
    await tester.pump();

    expect(calls, 1);
    release.complete();
    await tester.pumpAndSettle();
    fixture.controller.dispose();
  });

  testWidgets('海报墙默认分季，切换合集或分集后仍按本季播放', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1360, 920));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    CloudResourcePlaybackRequest? playbackRequest;
    final fixture = await _PageFixture.create(
      source: _quarkSource,
      entries: const <CloudFileEntry>[
        CloudFileEntry(
          id: 'folder',
          remotePath: '/影视/子目录',
          name: '子目录',
          size: 0,
          modifiedAt: null,
          isDirectory: true,
        ),
        CloudFileEntry(
          id: 'episode-2',
          remotePath: '/影视/Show.S01E02.mkv',
          name: 'Show.S01E02.mkv',
          size: 200,
          modifiedAt: null,
          isDirectory: false,
        ),
        CloudFileEntry(
          id: 'episode-s2',
          remotePath: '/影视/Show.S02E01.mkv',
          name: 'Show.S02E01.mkv',
          size: 200,
          modifiedAt: null,
          isDirectory: false,
        ),
        CloudFileEntry(
          id: 'episode-1',
          remotePath: '/影视/Show.S01E01.mkv',
          name: 'Show.S01E01.mkv',
          size: 200,
          modifiedAt: null,
          isDirectory: false,
        ),
        CloudFileEntry(
          id: 'movie',
          remotePath: '/影视/Movie.2026.mkv',
          name: 'Movie.2026.mkv',
          size: 101,
          modifiedAt: null,
          isDirectory: false,
        ),
        CloudFileEntry(
          id: 'subtitle-2',
          remotePath: '/影视/Show.S01E02.ass',
          name: 'Show.S01E02.ass',
          size: 10,
          modifiedAt: null,
          isDirectory: false,
        ),
        CloudFileEntry(
          id: 'sample',
          remotePath: '/影视/样片.mkv',
          name: '样片.mkv',
          size: 100,
          modifiedAt: null,
          isDirectory: false,
        ),
      ],
      minRecognizedVideoSizeBytesProvider: () => 100,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: CloudResourcesPage(
          controller: fixture.controller,
          onPlayRequest: (value) => playbackRequest = value,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey<String>('cloud-folder-navigation')),
      findsNothing,
    );
    expect(find.text('子目录'), findsNothing);
    expect(find.byType(ImmersiveMediaCard), findsNWidgets(3));
    expect(find.text('Show.S01E02.mkv'), findsNothing);
    expect(find.text('Show.S01E02.ass'), findsNothing);
    expect(find.text('样片.mkv'), findsNothing);
    expect(find.text('2 集'), findsOneWidget);
    expect(find.text('分季显示'), findsOneWidget);
    Future<void> display(String name) async {
      await tester.tap(find.byKey(const ValueKey('cloud-display-mode')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey('cloud-display-$name')));
      await tester.pumpAndSettle();
    }

    await display('episode');
    expect(find.byType(ImmersiveMediaCard), findsNWidgets(4));
    await tester.tap(find.ancestor(
        of: find.text('Show.S02E01'),
        matching: find.byType(ImmersiveMediaCard)));
    await tester.pumpAndSettle();
    expect(playbackRequest?.targets.single.remoteId, 'episode-s2');
    playbackRequest = null;
    await display('collection');
    expect(find.byType(ImmersiveMediaCard), findsNWidgets(2));
    await tester.tap(find.ancestor(
        of: find.text('2 季 · 3 集'), matching: find.byType(ImmersiveMediaCard)));
    await tester.pumpAndSettle();
    expect(find.text('选择季度'), findsOneWidget);
    expect(find.textContaining('未刮削'), findsAtLeastNWidgets(2));
    await tester.tap(find.widgetWithText(ListTile, '第 1 季 · Show'));
    await tester.pumpAndSettle();
    expect(
        find.byKey(const ValueKey<String>('cloud-season-1')), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('cloud-season-2')), findsNothing);
    expect(find.text('S01E01'), findsOneWidget);
    expect(find.text('S01E02'), findsOneWidget);
    expect(find.text('S02E01'), findsNothing);

    await tester.tap(find.text('Show.S01E02.mkv'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(playbackRequest?.seriesTitle, 'Show');
    expect(
      playbackRequest?.targets.map((target) => target.remoteId),
      <String>['episode-1', 'episode-2'],
    );
    expect(
      playbackRequest?.targets.map((target) => target.remoteId),
      isNot(contains('episode-s2')),
    );
    final selected = playbackRequest?.targets.last;
    expect(selected?.remotePath, '/影视/Show.S01E02.mkv');
    expect(selected?.subtitleRemoteId, 'subtitle-2');
    expect(playbackRequest?.selectedStableId, selected?.stableId);
    fixture.controller.dispose();
  });

  test('未识别季度播放请求保留作品全部视频', () {
    final group = _standaloneMediaGroup();
    final request = buildCloudResourcePlaybackRequest(
      sourceId: 'source',
      group: group,
      selected: group.videos.last,
      subtitleFor: (_) => null,
    );

    expect(
      request.targets.map((target) => target.remoteId),
      <String>['first', 'second'],
    );
    expect(request.selectedStableId, request.targets.last.stableId);
  });

  test('网盘播放请求保留已经解析的 TMDB 集名', () {
    const video = CloudFileEntry(
      id: 'episode-1',
      remotePath: '/Show/Show.S01E01.mkv',
      name: '异世界悠闲农家 S01E01 万能农具.mkv',
      size: 200,
      modifiedAt: null,
      isDirectory: false,
      episodeNumber: 1,
    );
    final group = CloudResourceMediaGroup(
      stableKey: 'show-season-1',
      seriesName: '异世界悠闲农家',
      isSeries: true,
      videos: const <CloudFileEntry>[video],
      seasons: const <CloudResourceSeasonGroup>[],
      record: null,
    );

    final request = buildCloudResourcePlaybackRequest(
      sourceId: 'source',
      group: group,
      selected: video,
      subtitleFor: (_) => null,
    );

    expect(request.targets.single.title, '异世界悠闲农家 S01E01 万能农具.mkv');
    expect(request.targets.single.episodeNumber, 1);
  });

  testWidgets('移除来源先提示不删除远程文件', (tester) async {
    String? deletedSourceId;
    final fixture = await _PageFixture.create(
      source: _quarkSource,
      entries: const <CloudFileEntry>[],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: CloudResourcesPage(
          controller: fixture.controller,
          onDeleteSource: (sourceId) async => deletedSourceId = sourceId,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _openCloudMoreActions(tester);
    await tester.tap(find.text('移除当前来源'));
    await tester.pumpAndSettle();

    expect(
      find.textContaining('不会删除网盘中的任何文件'),
      findsOneWidget,
    );
    await tester.tap(find.widgetWithText(FilledButton, '移除'));
    await tester.pumpAndSettle();
    expect(deletedSourceId, 'quark-source');
    fixture.controller.dispose();
  });

  testWidgets('自动批量整理先确认递归范围和网盘文件安全边界', (tester) async {
    final fixture = await _PageFixture.create(
      source: _quarkSource,
      entries: const <CloudFileEntry>[],
      tmdbCoordinator: _ManualTmdbCoordinator(),
    );

    await tester.pumpWidget(
      MaterialApp(home: CloudResourcesPage(controller: fixture.controller)),
    );
    await tester.pumpAndSettle();
    await _openCloudMoreActions(tester);
    await tester.tap(find.text('自动整理当前来源'));
    await tester.pumpAndSettle();

    expect(find.text('自动批量整理'), findsOneWidget);
    expect(find.textContaining('递归扫描'), findsOneWidget);
    expect(find.textContaining('不会修改网盘文件'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '开始整理'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, '取消'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    fixture.controller.dispose();
  });

  testWidgets('自动批量整理显示进度禁用重复操作并保持视频可播放', (tester) async {
    const video = CloudFileEntry(
      id: 'video-fid',
      remotePath: '/影视/电影.mkv',
      name: '电影.mkv',
      size: 1024,
      modifiedAt: null,
      isDirectory: false,
    );
    final client = _StagedPageCloudClient(const <CloudFileEntry>[video]);
    final coordinator = _DelayedAutoOrganizeCoordinator();
    final fixture = await _PageFixture.create(
      source: _quarkSource,
      client: client,
      tmdbCoordinator: coordinator,
    );
    var playedId = '';

    await tester.pumpWidget(
      MaterialApp(
        home: CloudResourcesPage(
          controller: fixture.controller,
          onPlayRequest: (request) =>
              playedId = request.targets.single.remoteId,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(CloudPosterImage), findsOneWidget);
    final originalPosterState = tester.state(find.byType(CloudPosterImage));
    await _openCloudMoreActions(tester);
    await tester.tap(find.text('自动整理当前来源'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '开始整理'));
    await tester.pump();

    expect(find.text('正在扫描目录 0，已发现 0 项'), findsOneWidget);
    expect(
      identical(
        tester.state(find.byType(CloudPosterImage)),
        originalPosterState,
      ),
      isTrue,
    );
    expect(
      tester
          .widget<DropdownButton<String>>(
            find.byKey(const ValueKey<String>('cloud-sort-selector')),
          )
          .onChanged,
      isNotNull,
      reason: '排序只影响显示，整理期间仍能切换',
    );
    final refreshButton = find
        .ancestor(
          of: find.byTooltip('刷新当前来源'),
          matching: find.byType(IconButton),
        )
        .first;
    expect(tester.widget<IconButton>(refreshButton).onPressed, isNull);
    await _openCloudMoreActions(tester);
    for (final label in <String>[
      '自动整理当前来源',
      '刮削当前来源',
      '移除当前来源',
    ]) {
      final item = find
          .ancestor(
            of: find.text(label),
            matching: find.byWidgetPredicate(
              (widget) => widget is PopupMenuItem,
            ),
          )
          .first;
      expect((tester.widget(item) as PopupMenuItem).enabled, isFalse);
    }
    await tester.tapAt(const Offset(2, 2));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    await tester.tap(find.byType(ImmersiveMediaCard));
    await tester.pump();
    expect(playedId, 'video-fid');

    client.completeAutoScan();
    await tester.pump();
    expect(coordinator.scrapeStarted, isTrue);
    expect(find.text('正在整理 0/1'), findsOneWidget);

    coordinator.completeMatched();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      identical(
        tester.state(find.byType(CloudPosterImage)),
        originalPosterState,
      ),
      isTrue,
    );
    expect(
      find.textContaining(
        '自动整理完成：成功 1 项，待确认 0 项，无结果 0 项，失败 0 项，已跳过 0 项',
      ),
      findsOneWidget,
    );
    fixture.controller.dispose();
  });

  testWidgets('卡片显示海报区域、中文标题、评分和原文件名', (tester) async {
    final record = _matchedVideoRecord();
    final fixture = await _PageFixture.create(
      source: _quarkSource,
      entries: const <CloudFileEntry>[
        CloudFileEntry(
          id: 'video-fid',
          remotePath: '/影视/动漫.mkv',
          name: '动漫.mkv',
          size: 1024 * 1024 * 700,
          modifiedAt: null,
          isDirectory: false,
        ),
      ],
      record: record,
    );

    await tester.pumpWidget(
      MaterialApp(home: CloudResourcesPage(controller: fixture.controller)),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(
        const ValueKey<String>('cloud-poster-quark-source|tmdb|movie|42'),
      ),
      findsOneWidget,
    );
    expect(find.byType(ImmersiveMediaCard), findsOneWidget);
    expect(
      tester
          .widget<ImmersiveMediaCard>(find.byType(ImmersiveMediaCard))
          .overlayMode,
      ImmersiveMediaCardOverlayMode.hover,
    );
    final cardOpacity = find.descendant(
      of: find.byType(ImmersiveMediaCard),
      matching: find.byKey(const ValueKey('poster-overlay')),
    );
    expect(tester.widget<AnimatedOpacity>(cardOpacity).opacity, 0);
    expect(find.byTooltip('资源操作'), findsOneWidget);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(find.byType(ImmersiveMediaCard)));
    await tester.pump(const Duration(milliseconds: 160));
    expect(tester.widget<AnimatedOpacity>(cardOpacity).opacity, 1);
    expect(find.text('中文片名'), findsOneWidget);
    expect(find.textContaining('8.7 ★'), findsOneWidget);
    expect(find.textContaining('2025'), findsOneWidget);
    expect(find.text('动漫.mkv'), findsOneWidget);
    expect(find.text('已刮削'), findsOneWidget);
    fixture.controller.dispose();
  });

  testWidgets('文件夹不显示且独立视频使用媒体卡', (tester) async {
    final collection = CloudResourceCollectionGrouper().group(
      sourceId: 'source',
      entries: const <CloudFileEntry>[
        CloudFileEntry(
          id: 'folder',
          remotePath: '/影视/普通目录',
          name: '普通目录',
          size: 0,
          modifiedAt: null,
          isDirectory: true,
        ),
        CloudFileEntry(
          id: 'video',
          remotePath: '/影视/电影.mkv',
          name: '电影.mkv',
          size: 1024,
          modifiedAt: null,
          isDirectory: false,
        ),
      ],
      records: const <String, CloudResourceTmdbRecord>{},
      minSizeBytes: 0,
      query: '',
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CloudResourcePosterWall(
            sourceId: 'source',
            collection: collection,
            scrapingKeys: const <String>{},
            subtitleVideoKeys: const <String>{},
            onOpenGroup: (_) {},
            onEditTitle: (_) {},
            onScrape: (_) {},
            onRematch: (_) {},
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.byType(ImmersiveMediaCard), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('cloud-folder-navigation')),
      findsNothing,
    );
    expect(find.byIcon(Icons.folder_outlined), findsNothing);
    expect(find.text('普通目录'), findsNothing);
    expect(
        tester
            .widget<ImmersiveMediaCard>(find.byType(ImmersiveMediaCard))
            .subtitle,
        '电影.mkv');
    expect(find.text('电影.mkv'), findsOneWidget);
    expect(find.textContaining('MKV'), findsOneWidget);
  });

  testWidgets('网盘资源网格保持海报尺寸并随宽度增加列数', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    Future<void> pumpAt(double width) async {
      tester.view.physicalSize = Size(width, 720);
      final collection = CloudResourceCollectionGrouper().group(
        sourceId: 'source',
        entries: <CloudFileEntry>[
          for (var index = 0; index < 20; index++)
            CloudFileEntry(
              id: 'video-$index',
              remotePath: '/影视/电影$index.mkv',
              name: '电影$index.mkv',
              size: 1024,
              modifiedAt: null,
              isDirectory: false,
            ),
        ],
        records: const <String, CloudResourceTmdbRecord>{},
        minSizeBytes: 0,
        query: '',
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CloudResourcePosterWall(
              sourceId: 'source',
              collection: collection,
              scrapingKeys: const <String>{},
              subtitleVideoKeys: const <String>{},
              onOpenGroup: (_) {},
              onEditTitle: (_) {},
              onScrape: (_) {},
              onRematch: (_) {},
            ),
          ),
        ),
      );
    }

    Future<({int columns, double cardWidth})> layoutAt(double width) async {
      await pumpAt(width);
      final grid = tester.widget<GridView>(find.byType(GridView));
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
      expect(firstRow, isNotEmpty);
      expect(tester.takeException(), isNull);
      return (
        columns: firstRow.length,
        cardWidth: firstRow.first.width,
      );
    }

    final narrow = await layoutAt(620);
    final regular = await layoutAt(1320);
    final maximized = await layoutAt(1920);

    expect([narrow.columns, regular.columns, maximized.columns], [2, 5, 7]);
    expect(narrow.cardWidth, 292);
    expect(regular.cardWidth, inInclusiveRange(225, 300));
    expect(maximized.cardWidth, inInclusiveRange(225, 300));
  });

  testWidgets('刮削遮罩只覆盖目标媒体卡且另一张仍可播放', (tester) async {
    var playedId = '';
    const first = CloudFileEntry(
      id: 'first',
      remotePath: '/影视/第一部.mkv',
      name: '第一部.mkv',
      size: 1024,
      modifiedAt: null,
      isDirectory: false,
    );
    const second = CloudFileEntry(
      id: 'second',
      remotePath: '/影视/第二部.mkv',
      name: '第二部.mkv',
      size: 1024,
      modifiedAt: null,
      isDirectory: false,
    );
    final scrapingKey = cloudResourceTmdbKey(
      sourceId: 'source',
      remoteId: first.id,
      remotePath: first.remotePath,
    );
    final collection = CloudResourceCollectionGrouper().group(
      sourceId: 'source',
      entries: const <CloudFileEntry>[first, second],
      records: const <String, CloudResourceTmdbRecord>{},
      minSizeBytes: 0,
      query: '',
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CloudResourcePosterWall(
            sourceId: 'source',
            collection: collection,
            scrapingKeys: <String>{scrapingKey},
            subtitleVideoKeys: const <String>{},
            onOpenGroup: (group) => playedId = group.anchor.id,
            onEditTitle: (_) {},
            onScrape: (_) {},
            onRematch: (_) {},
          ),
        ),
      ),
    );
    await tester.pump();

    final cards = tester
        .widgetList<ImmersiveMediaCard>(find.byType(ImmersiveMediaCard))
        .toList(growable: false);
    expect(cards.map((card) => card.loading), <bool>[true, false]);
    expect(find.text('刮削中'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('poster-cover-placeholder')),
      findsNWidgets(2),
    );
    await tester.tap(find.byType(ImmersiveMediaCard).last);
    await tester.pump();
    expect(playedId, second.id);
  });

  testWidgets('来源级页面不再显示目录系列头部', (tester) async {
    final record = _matchedVideoRecord();
    final fixture = await _PageFixture.create(
      source: _quarkSource,
      entries: const <CloudFileEntry>[
        CloudFileEntry(
          id: 'video-fid',
          remotePath: '/影视/动漫.mkv',
          name: '动漫.mkv',
          size: 1024,
          modifiedAt: null,
          isDirectory: false,
        ),
      ],
      record: record,
    );
    await tester.pumpWidget(
      MaterialApp(home: CloudResourcesPage(controller: fixture.controller)),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey<String>('cloud-series-header')),
      findsNothing,
    );
    expect(find.text('中文片名'), findsOneWidget);
    expect(find.text('已汇总全部媒体根目录'), findsNothing);
    fixture.controller.dispose();
  });

  testWidgets('TMDB 刮削显示可编辑搜索词与候选并保存', (tester) async {
    final coordinator = _ManualTmdbCoordinator();
    final fixture = await _PageFixture.create(
      source: _quarkSource,
      entries: const <CloudFileEntry>[
        CloudFileEntry(
          id: 'video-fid',
          remotePath: '/影视/动漫.mkv',
          name: '动漫.mkv',
          size: 1024,
          modifiedAt: null,
          isDirectory: false,
        ),
      ],
      tmdbCoordinator: coordinator,
    );
    await tester.pumpWidget(
      MaterialApp(home: CloudResourcesPage(controller: fixture.controller)),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('资源操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('TMDB 刮削'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('tmdb-match-dialog')),
      findsOneWidget,
    );
    expect(find.text('动漫'), findsWidgets);
    expect(find.text('本次刮削选项'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '搜索 TMDB'));
    await tester.pumpAndSettle();
    expect(find.text('候选片名'), findsOneWidget);
    await tester.tap(find.text('候选片名'));
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, '应用匹配'));
    await tester.pumpAndSettle();

    expect(coordinator.selectedCandidate?.id, 42);
    expect(
      find.text('已保存“候选片名”，并自动匹配同目录 3 个分集'),
      findsOneWidget,
    );
    fixture.controller.dispose();
  });

  testWidgets('来源批量刮削只请求新文件，单独保留已有索引资料', (tester) async {
    final old = _pageVideo('old', '/影视/已匹配.mkv', '已匹配.mkv');
    final added = _pageVideo('added', '/影视/新增.mkv', '新增.mkv');
    final coordinator = _ManualTmdbCoordinator();
    final fixture = await _PageFixture.create(
      source: _quarkSource,
      entries: [added, old],
      indexedItems: [
        _pageIndexedVideo(old, []).copyWith(tmdbId: 42, tmdbTitle: '保留原名'),
      ],
      tmdbCoordinator: coordinator,
    );
    await tester.pumpWidget(
      MaterialApp(home: CloudResourcesPage(controller: fixture.controller)),
    );
    await tester.pumpAndSettle();
    await _openCloudMoreActions(tester);
    await tester.tap(find.text('刮削当前来源'));
    await tester.pumpAndSettle();
    expect(coordinator.scrapedTarget?.remote.id, 'added');
    expect(find.textContaining('无结果 1 项，失败 0 项，已保留 1 项已有资料'), findsOneWidget);
    fixture.controller.dispose();
  });

  testWidgets('批量刮削不中断并汇总成功待确认无结果和失败', (tester) async {
    final coordinator = _BatchTmdbCoordinator();
    final fixture = await _PageFixture.create(
      source: _quarkSource,
      entries: const <CloudFileEntry>[
        CloudFileEntry(
          id: 'matched',
          remotePath: '/影视/成功.mkv',
          name: '成功.mkv',
          size: 100,
          modifiedAt: null,
          isDirectory: false,
        ),
        CloudFileEntry(
          id: 'pending',
          remotePath: '/影视/待确认.mkv',
          name: '待确认.mkv',
          size: 100,
          modifiedAt: null,
          isDirectory: false,
        ),
        CloudFileEntry(
          id: 'empty',
          remotePath: '/影视/无结果.mkv',
          name: '无结果.mkv',
          size: 100,
          modifiedAt: null,
          isDirectory: false,
        ),
        CloudFileEntry(
          id: 'failed',
          remotePath: '/影视/失败.mkv',
          name: '失败.mkv',
          size: 100,
          modifiedAt: null,
          isDirectory: false,
        ),
      ],
      tmdbCoordinator: coordinator,
    );
    await tester.pumpWidget(
      MaterialApp(home: CloudResourcesPage(controller: fixture.controller)),
    );
    await tester.pumpAndSettle();

    await _openCloudMoreActions(tester);
    await tester.tap(find.text('刮削当前来源'));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey<String>('tmdb-match-dialog')),
      findsNothing,
    );
    expect(
      find.textContaining('成功 1 项，待确认 1 项，无结果 1 项，失败 1 项'),
      findsOneWidget,
    );
    fixture.controller.dispose();
  });

  testWidgets('递归发现的单集视频可直接执行来源级刮削', (tester) async {
    final coordinator = _ManualTmdbCoordinator();
    final fixture = await _PageFixture.create(
      source: _quarkSource,
      entriesById: const <String, List<CloudFileEntry>>{
        'root-fid': <CloudFileEntry>[
          CloudFileEntry(
            id: 'series-fid',
            remotePath: '/影视/弥留之国的爱丽丝',
            name: '弥留之国的爱丽丝',
            size: 0,
            modifiedAt: null,
            isDirectory: true,
          ),
        ],
        'series-fid': <CloudFileEntry>[
          CloudFileEntry(
            id: 'season-fid',
            remotePath: '/影视/弥留之国的爱丽丝/第一季',
            name: '第一季',
            size: 0,
            modifiedAt: null,
            isDirectory: true,
          ),
        ],
        'season-fid': <CloudFileEntry>[
          CloudFileEntry(
            id: 'episode-fid',
            remotePath: '/影视/弥留之国的爱丽丝/第一季/Alice in Borderland S01E01.mkv',
            name: 'Alice in Borderland S01E01.mkv',
            size: 1024,
            modifiedAt: null,
            isDirectory: false,
          ),
        ],
      },
      tmdbCoordinator: coordinator,
    );
    await tester.pumpWidget(
      MaterialApp(home: CloudResourcesPage(controller: fixture.controller)),
    );
    await tester.pumpAndSettle();

    expect(find.text('Alice in Borderland'), findsOneWidget);
    await _openCloudMoreActions(tester);
    await tester.tap(find.text('刮削当前来源'));
    await tester.pumpAndSettle();

    expect(coordinator.scrapedTarget?.remote.id, 'episode-fid');
    expect(
      coordinator.scrapedTarget?.remote.path,
      '/影视/弥留之国的爱丽丝/第一季/Alice in Borderland S01E01.mkv',
    );
    expect(
      coordinator.scrapedTarget?.displayName,
      'Alice in Borderland S01E01.mkv',
    );
    expect(
      coordinator.scrapedTarget?.resourceKind,
      CloudResourceKind.standaloneVideo,
    );
    fixture.controller.dispose();
  });

  testWidgets('来源没有视频时提示没有需要刮削的资源', (tester) async {
    final coordinator = _ManualTmdbCoordinator();
    final fixture = await _PageFixture.create(
      source: _quarkSource,
      entriesById: const <String, List<CloudFileEntry>>{
        'root-fid': <CloudFileEntry>[
          CloudFileEntry(
            id: 'empty-fid',
            remotePath: '/影视/空目录',
            name: '空目录',
            size: 0,
            modifiedAt: null,
            isDirectory: true,
          ),
        ],
        'empty-fid': <CloudFileEntry>[],
      },
      tmdbCoordinator: coordinator,
    );
    await tester.pumpWidget(
      MaterialApp(home: CloudResourcesPage(controller: fixture.controller)),
    );
    await tester.pumpAndSettle();

    await _openCloudMoreActions(tester);
    await tester.tap(find.text('刮削当前来源'));
    await tester.pump();

    expect(find.text('当前来源没有需要刮削的资源'), findsOneWidget);
    expect(coordinator.scrapedTarget, isNull);
    fixture.controller.dispose();
  });

  testWidgets('资源菜单修改剧名后立即显示且保留原文件名', (tester) async {
    final fixture = await _PageFixture.create(
      source: _quarkSource,
      entries: const <CloudFileEntry>[
        CloudFileEntry(
          id: 'video-fid',
          remotePath: '/影视/动漫.mkv',
          name: '动漫.mkv',
          size: 1024,
          modifiedAt: null,
          isDirectory: false,
        ),
      ],
      record: _matchedVideoRecord(),
    );
    await tester.pumpWidget(
      MaterialApp(home: CloudResourcesPage(controller: fixture.controller)),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('资源操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('修改剧名'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey<String>('cloud-title-input')),
      '新剧名',
    );
    await tester.tap(find.widgetWithText(FilledButton, '保存'));
    await tester.pumpAndSettle();

    expect(find.text('新剧名'), findsOneWidget);
    expect(
        tester
            .widget<ImmersiveMediaCard>(find.byType(ImmersiveMediaCard))
            .subtitle,
        '动漫.mkv');
    fixture.controller.dispose();
  });

  testWidgets('恢复 TMDB 标题只清除自定义剧名', (tester) async {
    final fixture = await _PageFixture.create(
      source: _quarkSource,
      entries: const <CloudFileEntry>[
        CloudFileEntry(
          id: 'video-fid',
          remotePath: '/影视/动漫.mkv',
          name: '动漫.mkv',
          size: 1024,
          modifiedAt: null,
          isDirectory: false,
        ),
      ],
      record: _matchedVideoRecord().withCustomTitle('自定义剧名'),
    );
    await tester.pumpWidget(
      MaterialApp(home: CloudResourcesPage(controller: fixture.controller)),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('资源操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('修改剧名'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('恢复 TMDB 标题'));
    await tester.pumpAndSettle();

    expect(find.text('中文片名'), findsOneWidget);
    expect(
        tester
            .widget<ImmersiveMediaCard>(find.byType(ImmersiveMediaCard))
            .subtitle,
        '动漫.mkv');
    fixture.controller.dispose();
  });

  testWidgets('空白剧名不会保存并显示提示', (tester) async {
    final fixture = await _PageFixture.create(
      source: _quarkSource,
      entries: const <CloudFileEntry>[
        CloudFileEntry(
          id: 'video-fid',
          remotePath: '/影视/动漫.mkv',
          name: '动漫.mkv',
          size: 1024,
          modifiedAt: null,
          isDirectory: false,
        ),
      ],
      record: _matchedVideoRecord(),
    );
    await tester.pumpWidget(
      MaterialApp(home: CloudResourcesPage(controller: fixture.controller)),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('资源操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('修改剧名'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey<String>('cloud-title-input')),
      '   ',
    );
    await tester.tap(find.widgetWithText(FilledButton, '保存'));
    await tester.pump();

    expect(find.text('剧名不能为空'), findsOneWidget);
    expect(find.byType(AlertDialog), findsOneWidget);
    fixture.controller.dispose();
  });
}

const _quarkSource = CloudSource(
  id: 'quark-source',
  type: CloudSourceType.quark,
  name: '夸克媒体库',
  baseUrl: 'https://pan.quark.cn',
  rootPaths: <String>['/影视'],
  rootRefs: <CloudRemoteRef>[
    CloudRemoteRef(id: 'root-fid', path: '/影视'),
  ],
);

class _HideVideoPageController extends CloudResourcesController {
  factory _HideVideoPageController({bool hasHistoricalHiddenVideo = false}) {
    final credentials = MemoryCloudCredentialStore();
    final repository = CloudSourceRepository(
      storage: MemoryCloudSourceStorage(),
      credentialStore: credentials,
    );
    return _HideVideoPageController._(
      repository,
      credentials,
      hasHistoricalHiddenVideo,
    );
  }

  _HideVideoPageController._(
    CloudSourceRepository repository,
    MemoryCloudCredentialStore credentials,
    this.hasHistoricalHiddenVideo,
  ) : super(repository: repository, credentialStore: credentials) {
    sources = const <CloudSource>[_quarkSource];
    selectedSource = _quarkSource;
    entries = const <CloudFileEntry>[_versionA, _versionB];
  }

  static const _versionA = CloudFileEntry(
    id: 'video-a',
    remotePath: '/影视/示例电影/A.mkv',
    name: '示例电影 [A 版本].mkv',
    size: 2048,
    modifiedAt: null,
    isDirectory: false,
    variantLabel: 'A 版本',
  );
  static const _versionB = CloudFileEntry(
    id: 'video-b',
    remotePath: '/影视/示例电影/B.mkv',
    name: '示例电影 [B 版本].mkv',
    size: 1024,
    modifiedAt: null,
    isDirectory: false,
    variantLabel: 'B 版本',
  );

  final Set<String> hiddenIds = <String>{};
  final bool hasHistoricalHiddenVideo;

  void emitProgress() => notifyListeners();

  @override
  List<CloudHiddenVideo> get hiddenVideos => hasHistoricalHiddenVideo
      ? const <CloudHiddenVideo>[
          CloudHiddenVideo(
            sourceId: 'quark-source',
            remoteId: 'historical-hidden',
            remotePath: '/影视/已删除.mkv',
            fileName: '已删除.mkv',
          ),
        ]
      : const <CloudHiddenVideo>[];

  @override
  Future<void> load({bool startScan = true}) async {}

  @override
  CloudResourceCollection get collection {
    final videos = const <CloudFileEntry>[_versionA, _versionB]
        .where(
          (video) =>
              !hiddenIds.contains(video.id) &&
              (query.trim().isEmpty ||
                  video.name.toLowerCase().contains(query.toLowerCase())),
        )
        .toList(growable: false);
    if (videos.isEmpty) {
      return CloudResourceCollection(groups: const <CloudResourceMediaGroup>[]);
    }
    return CloudResourceCollection(
      groups: <CloudResourceMediaGroup>[
        CloudResourceMediaGroup(
          stableKey: 'source|work|example',
          workKey: 'source|work|example',
          displayName: '示例电影',
          seriesName: '示例电影',
          isSeries: false,
          videos: videos,
          seasons: const <CloudResourceSeasonGroup>[],
          record: null,
          isWorkScoped: true,
        ),
      ],
    );
  }

  @override
  Future<void> hideVideos(Iterable<CloudFileEntry> videos) async {
    hiddenIds.addAll(videos.map((video) => video.id));
    notifyListeners();
  }
}

class _PageFixture {
  const _PageFixture(this.controller, this.repository);

  final CloudResourcesController controller;
  final CloudSourceRepository repository;

  static Future<_PageFixture> create({
    CloudSource? source,
    CloudSourceStorage? sourceStorage,
    List<CloudFileEntry> entries = const <CloudFileEntry>[],
    List<CloudMediaIndexItem> indexedItems = const <CloudMediaIndexItem>[],
    bool snapshotOnly = false,
    Map<String, List<CloudFileEntry>>? entriesById,
    CloudResourceTmdbRecord? record,
    CloudResourceTmdbCoordinator? tmdbCoordinator,
    CloudDriveClient? client,
    ICloudMediaTagRepository? mediaTagRepository,
    int Function()? minRecognizedVideoSizeBytesProvider,
  }) async {
    final credentials = MemoryCloudCredentialStore();
    final repository = CloudSourceRepository(
      storage: sourceStorage ?? MemoryCloudSourceStorage(),
      credentialStore: credentials,
    );
    if (source != null) await repository.save(source);
    if (record != null) {
      final resourceRepository = CloudResourceTmdbRepository(
        storage: MemoryCloudResourceTmdbStorage(),
      );
      await resourceRepository.upsert(record);
      tmdbCoordinator = CloudResourceTmdbCoordinator(
        repository: resourceRepository,
        serviceFactory: (_) => throw UnimplementedError(),
        apiKeyProvider: () => '',
      );
    }
    final resolvedClient =
        client ?? _PageCloudClient(entries, entriesById: entriesById);
    final registry = CloudProviderRegistry(
      clientFactories: <CloudSourceType, CloudProviderClientFactory>{
        CloudSourceType.openList: (_, __, ___) => resolvedClient,
        CloudSourceType.quark: (_, __, ___) => resolvedClient,
        CloudSourceType.xunlei: (_, __, ___) => resolvedClient,
      },
    );
    final indexRepository = CloudMediaIndexRepository(
      storage: MemoryCloudMediaIndexStorage(),
    );
    if (source != null && indexedItems.isNotEmpty) {
      await indexRepository.replaceSource(
        source.id,
        indexedItems,
        const <String, String>{},
        const <String, List<CloudFileEntry>>{},
        source.remoteRoots.map((root) => root.path).toList(growable: false),
      );
    }
    final minSizeProvider = minRecognizedVideoSizeBytesProvider ?? (() => 0);
    final controller = snapshotOnly
        ? _SnapshotOnlyCloudResourcesController(
            repository: repository,
            credentialStore: credentials,
            mediaIndexRepository: indexRepository,
            mediaTagRepository: mediaTagRepository,
            minRecognizedVideoSizeBytesProvider: minSizeProvider,
          )
        : CloudResourcesController(
            repository: repository,
            credentialStore: credentials,
            providerRegistry: registry,
            hiddenVideoRepository: CloudHiddenVideoRepository(
              storage: MemoryCloudHiddenVideoStorage(),
            ),
            mediaIndexRepository: indexRepository,
            mediaTagRepository: mediaTagRepository,
            mediaIndexer: CloudMediaIndexer(
              repository: indexRepository,
              minRecognizedVideoSizeBytesProvider: minSizeProvider,
            ),
            tmdbCoordinator: tmdbCoordinator,
            minRecognizedVideoSizeBytesProvider: minSizeProvider,
          );
    return _PageFixture(controller, repository);
  }
}

class _RetryCloudSourceStorage extends MemoryCloudSourceStorage {
  bool failReads = false;
  int reads = 0;
  Completer<void>? readGate;

  @override
  Future<List<Map<String, dynamic>>> read() async {
    reads++;
    if (failReads) throw StateError('模拟来源读取失败');
    if (readGate != null) await readGate!.future;
    return super.read();
  }
}

class _RetryPageCloudClient extends _PageCloudClient {
  _RetryPageCloudClient(super.entries);

  bool fail = true;
  int scans = 0;
  Completer<void>? scanGate;

  @override
  Future<List<CloudFileEntry>> listDirectory(CloudRemoteRef directory) async {
    scans++;
    if (fail) throw StateError('模拟扫描失败');
    if (scanGate != null) await scanGate!.future;
    return super.listDirectory(directory);
  }
}

class _SnapshotOnlyCloudResourcesController extends CloudResourcesController {
  _SnapshotOnlyCloudResourcesController({
    required super.repository,
    required super.credentialStore,
    required super.mediaIndexRepository,
    super.mediaTagRepository,
    required super.minRecognizedVideoSizeBytesProvider,
  });

  @override
  Future<void> load({bool startScan = true}) => reloadSourcesAndSnapshot();
}

Future<MediaLibraryUserStateRepository> _confirmSampleGenres(
  CloudResourcesController controller,
  List<CloudMediaIndexItem> items,
) async {
  await controller.ensureLoaded(startScan: false);
  final repository = MediaLibraryUserStateRepository(
    storage: MemoryMediaLibraryUserStateStorage(),
  );
  for (final group in controller.collection.groups) {
    final series = controller.classificationSeriesForGroup(group)!;
    final ids = group.videos.map((video) => video.id).toSet();
    await repository.saveClassification(
      series.key,
      categories: null,
      genres: items
          .where((item) => ids.contains(item.remoteId))
          .expand((item) => item.tmdbGenres)
          .toSet()
          .toList(),
      mediaIds: series.episodes.map((episode) => episode.stableId),
    );
  }
  return repository;
}

class _DefaultClassificationSettings extends Fake implements TypedSettings {
  @override
  Object? readRaw(String key, {Object? defaultValue}) => defaultValue;
}

class _RecordingClassificationSettings extends _DefaultClassificationSettings {
  Object? value;

  @override
  Object? readRaw(String key, {Object? defaultValue}) => value ?? defaultValue;

  @override
  Future<void> write<T>(String key, T next) async {
    if (key == SettingBoxKey.mediaClassificationMode) value = next;
  }
}

class _FailClassificationStorage extends MemoryMediaLibraryUserStateStorage {
  bool failNextWrite = false;

  @override
  Future<void> write(Map<String, Object?> value) {
    if (failNextWrite) {
      failNextWrite = false;
      throw StateError('模拟分类写入失败');
    }
    return super.write(value);
  }
}

class _FailAfterWriteTagRepository implements ICloudMediaTagRepository {
  final _delegate =
      CloudMediaTagRepository(storage: MemoryCloudMediaTagStorage());
  bool failNextReadAfterSave = false;
  bool _failRead = false;

  @override
  Future<Map<String, List<String>>> getBySource(String sourceId) {
    if (_failRead) {
      _failRead = false;
      throw StateError('模拟保存成功后回读失败');
    }
    return _delegate.getBySource(sourceId);
  }

  @override
  Future<void> saveForResource(
      String sourceId, String resourceKey, Iterable<String> tags) async {
    await _delegate.saveForResource(sourceId, resourceKey, tags);
    if (failNextReadAfterSave) {
      failNextReadAfterSave = false;
      _failRead = true;
    }
  }

  @override
  Future<void> removeSource(String sourceId) =>
      _delegate.removeSource(sourceId);
}

class _RecordingLoadCloudResourcesController extends CloudResourcesController {
  factory _RecordingLoadCloudResourcesController() {
    final credentials = MemoryCloudCredentialStore();
    final repository = CloudSourceRepository(
      storage: MemoryCloudSourceStorage(),
      credentialStore: credentials,
    );
    return _RecordingLoadCloudResourcesController._(repository, credentials);
  }

  _RecordingLoadCloudResourcesController._(
    CloudSourceRepository repository,
    MemoryCloudCredentialStore credentials,
  ) : super(repository: repository, credentialStore: credentials);

  final List<bool> startScanValues = <bool>[];

  @override
  Future<void> load({bool startScan = true}) async {
    startScanValues.add(startScan);
  }
}

CloudFileEntry _pageVideo(String id, String path, String name) {
  return CloudFileEntry(
    id: id,
    remotePath: path,
    name: name,
    size: 1024 * 1024 * 700,
    modifiedAt: DateTime.utc(2026, 8, 4),
    isDirectory: false,
  );
}

CloudMediaIndexItem _pageIndexedVideo(
  CloudFileEntry entry,
  List<String> genres,
) {
  return CloudMediaIndexItem(
    sourceId: _quarkSource.id,
    remoteId: entry.id,
    remotePath: entry.remotePath,
    name: entry.name,
    size: entry.size,
    modifiedAt: entry.modifiedAt,
    seriesName: entry.name.replaceFirst('.mkv', ''),
    mediaType: CloudMediaType.movie,
    tmdbGenres: genres,
  );
}

Finder _checkedCloudGenreItem(String value) {
  return find.byWidgetPredicate(
    (widget) => widget is CheckedPopupMenuItem<String> && widget.value == value,
  );
}

CloudResourceTmdbRecord _matchedVideoRecord() {
  return CloudResourceTmdbRecord.matched(
    sourceId: 'quark-source',
    remoteId: 'video-fid',
    remotePath: '/影视/动漫.mkv',
    displayName: '动漫.mkv',
    resourceKind: CloudResourceKind.standaloneVideo,
    metadata: TmdbMetadata(
      id: 42,
      mediaType: TmdbMediaType.movie,
      title: '中文片名',
      overview: '系列简介',
      rating: 8.7,
      releaseDate: '2025-01-01',
      language: 'zh-CN',
      matchedAt: DateTime.utc(2026, 7, 19),
      matchConfidence: 1,
    ),
    checkedAt: DateTime.utc(2026, 7, 19),
  );
}

class _ManualTmdbCoordinator extends CloudResourceTmdbCoordinator {
  _ManualTmdbCoordinator()
      : super(
          repository: CloudResourceTmdbRepository(
            storage: MemoryCloudResourceTmdbStorage(),
          ),
          serviceFactory: (_) => throw UnimplementedError(),
          apiKeyProvider: () => 'key',
        );

  TmdbMetadata? selectedCandidate;
  CloudResourceTmdbTarget? scrapedTarget;

  @override
  Future<void> loadAndSchedule(CloudResourceDirectoryContext context) async {}

  @override
  Future<CloudResourceTmdbOutcome> scrape(
    CloudResourceTmdbTarget target, {
    TmdbScrapeOptions? options,
  }) async {
    scrapedTarget = target;
    return const CloudResourceTmdbOutcome(
      candidates: <TmdbMetadata>[],
    );
  }

  @override
  Future<CloudResourceTmdbOutcome> scrapeWithPropagation(
    CloudResourceTmdbTarget target, {
    TmdbScrapeOptions? options,
    List<CloudResourceTmdbTarget> propagationCandidates =
        const <CloudResourceTmdbTarget>[],
  }) =>
      scrape(target, options: options);

  @override
  Future<CloudResourceTmdbOutcome> rematch(
    CloudResourceTmdbTarget target, {
    TmdbScrapeOptions? options,
  }) async {
    return CloudResourceTmdbOutcome(
      candidates: <TmdbMetadata>[_candidate],
    );
  }

  @override
  Future<CloudResourceTmdbSearchOutcome> searchPrepared(
    CloudResourceTmdbTarget target,
    CloudResourceTmdbSearchRequest request,
  ) async {
    return CloudResourceTmdbSearchOutcome(
      ranked: TmdbRankedResult(
        candidates: <TmdbRankedCandidate>[
          TmdbRankedCandidate(
            metadata: _candidate,
            score: 1,
            titleMatched: true,
            yearMatched: true,
            typeMatched: true,
          ),
        ],
        shouldAutoMatch: true,
      ),
    );
  }

  @override
  Future<CloudResourceTmdbSelectionOutcome> selectPrepared(
    CloudResourceTmdbTarget target,
    TmdbRankedCandidate candidate, {
    required TmdbScrapeOptions options,
    List<CloudResourceTmdbTarget> propagationCandidates =
        const <CloudResourceTmdbTarget>[],
  }) async {
    final record = await select(
      target,
      candidate.metadata,
      options: options,
    );
    return CloudResourceTmdbSelectionOutcome(
      record: record,
      posterCached: true,
      indexSynced: true,
      seriesPropagation: const CloudSeriesPropagationSummary(
        eligible: true,
        ruleSaved: true,
        propagatedCount: 3,
        indexSyncFailures: 0,
      ),
    );
  }

  @override
  Future<CloudResourceTmdbRecord> select(
    CloudResourceTmdbTarget target,
    TmdbMetadata candidate, {
    TmdbScrapeOptions? options,
    List<CloudResourceTmdbTarget> propagationCandidates =
        const <CloudResourceTmdbTarget>[],
  }) async {
    selectedCandidate = candidate;
    return CloudResourceTmdbRecord.matched(
      sourceId: target.sourceId,
      remoteId: target.remote.id,
      remotePath: target.remote.path,
      displayName: target.displayName,
      resourceKind: target.resourceKind,
      metadata: candidate,
      checkedAt: DateTime.utc(2026, 7, 19),
    );
  }
}

class _BatchTmdbCoordinator extends _ManualTmdbCoordinator {
  @override
  Future<CloudResourceTmdbOutcome> scrape(
    CloudResourceTmdbTarget target, {
    TmdbScrapeOptions? options,
  }) async {
    switch (target.remote.id) {
      case 'matched':
        return CloudResourceTmdbOutcome(
          candidates: <TmdbMetadata>[_candidate],
          selected: CloudResourceTmdbRecord.matched(
            sourceId: target.sourceId,
            remoteId: target.remote.id,
            remotePath: target.remote.path,
            displayName: target.displayName,
            resourceKind: target.resourceKind,
            metadata: _candidate,
            checkedAt: DateTime.utc(2026, 7, 19),
          ),
        );
      case 'pending':
        return CloudResourceTmdbOutcome(
          candidates: <TmdbMetadata>[_candidate],
        );
      case 'empty':
        return const CloudResourceTmdbOutcome(
          candidates: <TmdbMetadata>[],
        );
      case 'failed':
        throw StateError('模拟失败');
    }
    throw StateError('未识别的测试资源');
  }
}

class _DelayedAutoOrganizeCoordinator extends _ManualTmdbCoordinator {
  final Completer<CloudResourceTmdbOutcome> _result =
      Completer<CloudResourceTmdbOutcome>();
  bool scrapeStarted = false;

  @override
  Future<CloudResourceTmdbOutcome> scrape(
    CloudResourceTmdbTarget target, {
    TmdbScrapeOptions? options,
  }) {
    scrapedTarget = target;
    scrapeStarted = true;
    return _result.future;
  }

  void completeMatched() {
    final target = scrapedTarget!;
    _result.complete(
      CloudResourceTmdbOutcome(
        candidates: <TmdbMetadata>[_candidate],
        selected: CloudResourceTmdbRecord.matched(
          sourceId: target.sourceId,
          remoteId: target.remote.id,
          remotePath: target.remote.path,
          displayName: target.displayName,
          resourceKind: target.resourceKind,
          metadata: _candidate,
          checkedAt: DateTime.utc(2026, 7, 20),
        ),
      ),
    );
  }
}

final _candidate = TmdbMetadata(
  id: 42,
  mediaType: TmdbMediaType.tv,
  title: '候选片名',
  releaseDate: '2025-01-01',
  language: 'zh-CN',
  matchedAt: DateTime.utc(2026, 7, 19),
  matchConfidence: 1,
);

TmdbMetadata _manualEpisodeMetadata({required bool summaryOnly}) {
  return TmdbMetadata(
    id: 196285,
    mediaType: TmdbMediaType.tv,
    title: '异世界悠闲农家',
    language: 'zh-CN',
    matchedAt: DateTime.utc(2026, 8, 6),
    matchConfidence: 1,
    seasons: <TmdbSeasonMetadata>[
      TmdbSeasonMetadata(
        id: 3,
        seasonNumber: 3,
        name: '第 3 季',
        episodeCount: 2,
        episodes: summaryOnly
            ? const <TmdbEpisodeMetadata>[]
            : const <TmdbEpisodeMetadata>[
                TmdbEpisodeMetadata(id: 31, episodeNumber: 1, name: '万能农具'),
                TmdbEpisodeMetadata(
                  id: 32,
                  episodeNumber: 2,
                  name: '第一位村民',
                ),
              ],
      ),
    ],
  );
}

TmdbMetadata _seasonOneManualEpisodeMetadata({required bool summaryOnly}) {
  return TmdbMetadata(
    id: 7694,
    mediaType: TmdbMediaType.tv,
    title: '古灵精探B',
    language: 'zh-CN',
    matchedAt: DateTime.utc(2026, 8, 17),
    matchConfidence: 1,
    seasons: <TmdbSeasonMetadata>[
      TmdbSeasonMetadata(
        id: 1,
        seasonNumber: 1,
        name: '第 1 季',
        episodeCount: 1,
        episodes: summaryOnly
            ? const <TmdbEpisodeMetadata>[]
            : const <TmdbEpisodeMetadata>[
                TmdbEpisodeMetadata(
                  id: 11,
                  episodeNumber: 1,
                  name: '灵异奇案',
                ),
              ],
      ),
    ],
  );
}

final class _ManualWorkTmdbCoordinator extends CloudWorkTmdbCoordinator {
  _ManualWorkTmdbCoordinator(CloudMediaIndexRepository indexRepository)
      : super(
          repository: CloudWorkTmdbRepository(
            storage: MemoryCloudWorkTmdbStorage(),
          ),
          legacyRepository: CloudResourceTmdbRepository(
            storage: MemoryCloudResourceTmdbStorage(),
          ),
          indexRepository: indexRepository,
          serviceFactory: (_) => throw UnimplementedError(),
          apiKeyProvider: () => 'key',
        );

  CloudWorkIdentity? selectedWork;
  bool failSelection = false;

  @override
  Future<void> loadAndSchedule(CloudMediaTree tree) async {}

  @override
  Future<CloudWorkTmdbSelectionOutcome> selectCandidate(
    CloudWorkIdentity work,
    TmdbMetadata candidate, {
    TmdbScrapeOptions? options,
  }) async {
    if (failSelection) throw StateError('作品元数据同步失败');
    selectedWork = work;
    return CloudWorkTmdbSelectionOutcome(
      record: CloudWorkTmdbRecord.matched(
        sourceId: work.sourceId,
        workKey: work.workKey,
        workRootId: work.root.id,
        workRootPath: work.root.remotePath,
        remoteName: work.remoteName,
        metadata: candidate,
        checkedAt: DateTime.utc(2026, 8, 17),
      ),
      updatedIndexItems: 1,
      posterCached: true,
      indexSynced: true,
    );
  }
}

final class _SeasonOneManualEpisodeTmdbClient
    implements ITmdbClient, ITmdbClientCapabilities {
  @override
  Future<TmdbMetadata> details(
    int id,
    TmdbMediaType mediaType, {
    String language = 'zh-CN',
  }) async =>
      _seasonOneManualEpisodeMetadata(summaryOnly: true);

  @override
  Future<TmdbSeasonMetadata> seasonDetails(
    int id,
    int seasonNumber, {
    String language = 'zh-CN',
  }) async =>
      _seasonOneManualEpisodeMetadata(summaryOnly: false).seasons.single;

  @override
  Future<List<TmdbMetadata>> search(
    String query,
    TmdbMediaType mediaType, {
    String language = 'zh-CN',
  }) async =>
      <TmdbMetadata>[_seasonOneManualEpisodeMetadata(summaryOnly: true)];

  @override
  Future<TmdbSearchPage> searchPage(
    String query,
    TmdbMediaType mediaType, {
    String language = 'zh-CN',
    required int page,
  }) async =>
      TmdbSearchPage(
        page: page,
        totalPages: 1,
        results: <TmdbMetadata>[
          _seasonOneManualEpisodeMetadata(summaryOnly: true),
        ],
      );

  @override
  Future<List<String>> alternativeTitles(
    int id,
    TmdbMediaType mediaType, {
    String language = 'zh-CN',
  }) async =>
      const <String>[];
}

final class _ManualEpisodeTmdbClient
    implements ITmdbClient, ITmdbClientCapabilities {
  int detailsCalls = 0;
  final List<int> seasonCalls = <int>[];

  @override
  Future<TmdbMetadata> details(
    int id,
    TmdbMediaType mediaType, {
    String language = 'zh-CN',
  }) async {
    detailsCalls++;
    return _manualEpisodeMetadata(summaryOnly: true);
  }

  @override
  Future<TmdbSeasonMetadata> seasonDetails(
    int id,
    int seasonNumber, {
    String language = 'zh-CN',
  }) async {
    seasonCalls.add(seasonNumber);
    return _manualEpisodeMetadata(summaryOnly: false).seasons.single;
  }

  @override
  Future<List<TmdbMetadata>> search(
    String query,
    TmdbMediaType mediaType, {
    String language = 'zh-CN',
  }) async =>
      <TmdbMetadata>[_manualEpisodeMetadata(summaryOnly: true)];

  @override
  Future<TmdbSearchPage> searchPage(
    String query,
    TmdbMediaType mediaType, {
    String language = 'zh-CN',
    required int page,
  }) async {
    return TmdbSearchPage(
      page: page,
      totalPages: 1,
      results: <TmdbMetadata>[_manualEpisodeMetadata(summaryOnly: true)],
    );
  }

  @override
  Future<List<String>> alternativeTitles(
    int id,
    TmdbMediaType mediaType, {
    String language = 'zh-CN',
  }) async =>
      const <String>[];
}

class _PageCloudClient implements CloudDriveClient {
  const _PageCloudClient(this.entries, {this.entriesById});

  final List<CloudFileEntry> entries;
  final Map<String, List<CloudFileEntry>>? entriesById;

  @override
  Future<void> authenticate(CloudSource source, CloudCredential credential) =>
      throw UnimplementedError();

  @override
  Future<void> close() async {}

  @override
  Future<CloudFileEntry> getFile(CloudRemoteRef file) =>
      throw UnimplementedError();

  @override
  Future<List<CloudFileEntry>> listDirectory(
    CloudRemoteRef directory,
  ) async =>
      entriesById?[directory.id] ?? entries;

  @override
  Future<CloudPlaybackResource> resolvePlayback(CloudRemoteRef file) =>
      throw UnimplementedError();
}

class _StagedPageCloudClient implements CloudDriveClient {
  _StagedPageCloudClient(this.entries);

  final List<CloudFileEntry> entries;
  final Completer<List<CloudFileEntry>> _autoScan =
      Completer<List<CloudFileEntry>>();
  int _listCount = 0;

  void completeAutoScan() => _autoScan.complete(entries);

  @override
  Future<void> authenticate(CloudSource source, CloudCredential credential) =>
      throw UnimplementedError();

  @override
  Future<void> close() async {}

  @override
  Future<CloudFileEntry> getFile(CloudRemoteRef file) =>
      throw UnimplementedError();

  @override
  Future<List<CloudFileEntry>> listDirectory(
    CloudRemoteRef directory,
  ) {
    _listCount++;
    if (_listCount == 1) return Future<List<CloudFileEntry>>.value(entries);
    return _autoScan.future;
  }

  @override
  Future<CloudPlaybackResource> resolvePlayback(CloudRemoteRef file) =>
      throw UnimplementedError();
}

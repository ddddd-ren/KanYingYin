import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/features/episode_matching/application/cloud_episode_match_service.dart';
import 'package:kanyingyin/features/episode_matching/application/manual_episode_match_controller.dart';
import 'package:kanyingyin/features/episode_matching/domain/manual_episode_match.dart';
import 'package:kanyingyin/features/episode_matching/presentation/manual_episode_match_dialog.dart';
import 'package:kanyingyin/features/library/application/library_episode_audit.dart';
import 'package:kanyingyin/features/library/application/library_versions.dart';
import 'package:kanyingyin/modules/cloud/cloud_media_index_item.dart';
import 'package:kanyingyin/modules/cloud/cloud_resource_tmdb_record.dart';
import 'package:kanyingyin/modules/cloud/cloud_source.dart';
import 'package:kanyingyin/modules/cloud/cloud_work_tmdb_record.dart';
import 'package:kanyingyin/modules/local/local_media_index_item.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_group_poster.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resource_collection.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resource_episode_sheet.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resource_media_library_adapter.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resource_playback_request.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resources_controller.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_unified_collection.dart';
import 'package:kanyingyin/repositories/cloud_episode_match_rule_repository.dart';
import 'package:kanyingyin/repositories/cloud_hidden_video_repository.dart';
import 'package:kanyingyin/repositories/cloud_media_index_repository.dart';
import 'package:kanyingyin/repositories/cloud_media_tag_repository.dart';
import 'package:kanyingyin/repositories/cloud_resource_tmdb_repository.dart';
import 'package:kanyingyin/repositories/cloud_source_repository.dart';
import 'package:kanyingyin/repositories/cloud_work_tmdb_repository.dart';
import 'package:kanyingyin/services/cloud/cloud_credential_store.dart';
import 'package:kanyingyin/services/cloud/cloud_media_library.dart';
import 'package:kanyingyin/services/cloud/cloud_work_selection.dart';
import 'package:kanyingyin/services/cloud/cloud_work_tmdb_coordinator.dart';
import 'package:kanyingyin/services/cloud/cloud_work_tmdb_service.dart';
import 'package:kanyingyin/services/tmdb/tmdb_api_key_provider.dart';
import 'package:kanyingyin/services/tmdb/tmdb_client.dart';
import 'package:kanyingyin/services/tmdb/tmdb_client_capabilities.dart';
import 'package:kanyingyin/services/tmdb/tmdb_episode_matcher.dart';
import 'package:kanyingyin/services/tmdb/tmdb_episode_section.dart';
import 'package:kanyingyin/services/tmdb/tmdb_matcher.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_engine.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_options.dart';

const _reZeroTitle = 'Re:从零开始的异世界生活';
const _romaji = 'Re Zero kara Hajimeru Isekai Seikatsu 3rd Season';
const _stoneDir =
    '石纪元 第三季 Part 2[全22集][简繁英字幕].Dr.Stone.S03.2023.1080p.CR.WEB-DL.x264.AAC-ZeroTV';
const _matcher = TmdbEpisodeMatcher();

String _reZeroPath(int n) => '/$_romaji [Ma10p_1080p]/'
    '[hyakuhuyu&VCB-Studio] $_romaji [${n.toString().padLeft(2, '0')}]'
    '[Ma10p_1080p][x265_flac_aac].mkv';

String _fourthPath(String value) => '/动画/Season 4/'
    '[Almighty] ReZero kara Hajimeru Isekai Seikatsu S4 - $value'
    ' [BD 1920x1080 x264 FLAC].mkv';

// 复现标准目录和分组的实际大小与关键集 ID，其余单集使用测试 ID。
TmdbMetadata _reZero() {
  final seasons = [
    for (final (season, count) in [(0, 93), (1, 85)])
      TmdbSeasonMetadata(
        id: 100 + season,
        seasonNumber: season,
        name: '第 $season 季',
        episodeCount: count,
        episodes: [
          for (var i = 1; i <= count; i++)
            TmdbEpisodeMetadata(
              id: switch ((season, i)) {
                (1, 51) => 5524784,
                (1, 66) => 5563280,
                _ => (season + 1) * 1000 + i,
              },
              episodeNumber: i,
              name: '标准剧集 $i',
            ),
        ],
      ),
  ];
  final entries = [
    for (final (group, start, count) in [
      (1, 1, 25),
      (2, 26, 25),
      (0, 1, 90),
      (3, 51, 16),
      (4, 67, 19),
    ])
      for (var i = 0; i < count; i++)
        TmdbEpisodeGroupEntry(
          episodeId: seasons[group == 0 ? 0 : 1].episodes[start + i - 1].id,
          seasonNumber: group == 0 ? 0 : 1,
          episodeNumber: start + i,
          groupOrder: group,
          groupName: group == 0 ? 'Specials' : 'Season $group',
          order: i,
        ),
  ];
  return TmdbMetadata(
    id: 65942,
    mediaType: TmdbMediaType.tv,
    title: _reZeroTitle,
    language: 'zh-CN',
    matchedAt: DateTime.utc(2026),
    matchConfidence: 1,
    seasons: seasons,
    episodeGroups: [
      TmdbEpisodeGroup(
        id: '641eb9d6b234b9007ac67063',
        type: 6,
        name: 'Seasons',
        groupCount: 5,
        episodeCount: 175,
        entries: entries.reversed.toList(),
      ),
    ],
  );
}

ManualEpisodeMatchController _controller(
    TmdbMetadata show, List<ManualEpisodeMatchItem> items) {
  return ManualEpisodeMatchController(
    selectedSeries: show,
    items: items,
    loadDetails: (_, __, ___) async => show,
    loadSeason: (_, __, ___) async => throw StateError('不应再请求其他季度'),
  );
}

ManualEpisodeMatchItem _item(String id, String path,
        {int? tmdbId = 65942, bool locked = false}) =>
    ManualEpisodeMatchItem(
      resourceId: id,
      originalName: path.split('/').last,
      originalPath: path,
      seriesKey: _reZeroTitle,
      tmdbId: tmdbId,
      manualOverride: locked,
      existingSeasonNumber: locked ? 1 : null,
      existingEpisodeNumber: locked ? 60 : null,
    );

final class _WallOwner extends Fake implements CloudResourcesController {
  _WallOwner(String id, TmdbMetadata metadata, Iterable<int> numbers)
      : selectedSource = CloudSource(
          id: id,
          type: CloudSourceType.quark,
          name: id,
          baseUrl: '',
          rootPaths: const ['/动画'],
        ) {
    final workKey = '$id|work|numbered-1';
    workTmdbRecords = {
      workKey: CloudWorkTmdbRecord.matched(
        sourceId: id,
        workKey: workKey,
        workRootId: 'work',
        workRootPath: '/动画',
        remoteName: _reZeroTitle,
        metadata: metadata,
        checkedAt: DateTime.utc(2026),
      ),
    };
    items = [
      for (final n in numbers)
        CloudMediaIndexItem(
          sourceId: id,
          remoteId: '$n',
          remotePath: '/动画/${n == 60 ? '01' : n}.mkv',
          name: '$n.mkv',
          workKey: workKey,
          size: 1000,
          modifiedAt: null,
          seriesName: metadata.title,
          mediaType: CloudMediaType.episode,
          seasonNumber: 1,
          episodeNumber: n,
          tmdbId: metadata.id,
          tmdbTitle: metadata.title,
          manualEpisodeOverride: n == 60,
        ),
    ];
    collection = CloudResourceCollectionGrouper()
        .group(items: items, recordsByWorkKey: workTmdbRecords, query: '');
  }

  @override
  final CloudSource selectedSource;
  @override
  late final Map<String, CloudWorkTmdbRecord> workTmdbRecords;
  @override
  late final CloudResourceCollection collection;
  late final List<CloudMediaIndexItem> items;

  @override
  MediaLibrarySeries visibleSeriesForGroup(CloudResourceMediaGroup group) =>
      const CloudResourceMediaLibraryAdapter()
          .convert(
              source: selectedSource,
              collection: CloudResourceCollection(groups: [group]),
              indexedItems: items)
          .single;
}

final class _ReZeroClient extends Fake
    implements
        ITmdbClient,
        ITmdbClientCapabilities,
        ITmdbEpisodeGroupCapabilities {
  _ReZeroClient(this.show);

  final TmdbMetadata show;
  final seasons = <int>[];

  @override
  Future<TmdbMetadata> details(int id, TmdbMediaType mediaType,
          {String language = 'zh-CN'}) async =>
      show.copyWith(episodeGroups: const [], seasons: [
        for (final season in show.seasons) season.copyWith(episodes: const []),
      ]);

  @override
  Future<List<TmdbEpisodeGroup>> episodeGroups(int seriesId) async =>
      show.episodeGroups;

  @override
  Future<TmdbEpisodeGroup> episodeGroupDetails(
          int seriesId, TmdbEpisodeGroup group) async =>
      group;

  @override
  Future<TmdbSeasonMetadata> seasonDetails(int id, int seasonNumber,
      {String language = 'zh-CN'}) async {
    seasons.add(seasonNumber);
    return show.seasons.singleWhere((s) => s.seasonNumber == seasonNumber);
  }
}

void main() {
  test('仅删除分组能够解释的虚拟季占位，其他请求失败的季度仍可重试', () async {
    final show = _reZero();
    final client = _ReZeroClient(show);
    final result = await TmdbScrapeEngine(client: client)
        .hydrateSeasons(show, seasonNumbers: [3, 7]);
    expect(client.seasons.toSet(), {0, 1, 3, 7});
    expect(result.seasons.map((s) => s.seasonNumber), [0, 1, 7]);
    expect(result.seasons.last.needsRetry, isTrue);
    expect(TmdbEpisodeSection.displayFor(result, 1, 51)?.seasonHint, 3);
    final platform = show.copyWith(episodeGroups: [
      TmdbEpisodeGroup(
        id: 'platform',
        name: 'Crunchyroll',
        type: 4,
        entries: show.episodeGroups.single.entries,
      ),
    ]);
    final retry = await TmdbScrapeEngine(client: _ReZeroClient(platform))
        .hydrateSeasons(platform, seasonNumbers: [3]);
    expect(retry.seasons.map((s) => s.seasonNumber), [0, 1, 3]);
    expect(retry.seasons.last.needsRetry, isTrue);
  });

  for (final pending in [false, true]) {
    test(
        pending
            ? '待确认第四季手动详情和重刮只请求标准季，仅重绑 19 个文件'
            : '连号作品刷新第三季仅写入该组文件，其他展示季不变，网络请求只用标准季号', () async {
      final show = _reZero();
      final snapshot =
          _WallOwner('a', show, [1, 26, 51, 60, 66, if (!pending) 67]);
      if (pending) {
        for (var i = 1; i <= 19; i++) {
          final path = _fourthPath(i.toString().padLeft(2, '0'));
          snapshot.items.add(CloudMediaIndexItem(
            sourceId: 'a',
            remoteId: 'pending-$i',
            remotePath: path,
            name: path.split('/').last,
            workKey: snapshot.items.first.workKey,
            size: 1000,
            modifiedAt: null,
            seriesName: show.title,
            mediaType: CloudMediaType.episode,
            seasonNumber: 4,
            episodeNumber: i,
            episodeMatchPending: true,
            tmdbId: show.id,
            tmdbTitle: show.title,
          ));
        }
      }
      final store = MemoryCloudMediaIndexStorage();
      final index = CloudMediaIndexRepository(storage: store);
      await index.replaceSource('a', snapshot.items, {}, {}, ['/动画']);
      final records =
          CloudWorkTmdbRepository(storage: MemoryCloudWorkTmdbStorage());
      await records.upsert(snapshot.workTmdbRecords.values.single);
      final client = _ReZeroClient(show);
      final coordinator = CloudWorkTmdbCoordinator(
        repository: records,
        legacyRepository: CloudResourceTmdbRepository(
            storage: MemoryCloudResourceTmdbStorage()),
        indexRepository: index,
        serviceFactory: (_) => CloudWorkTmdbService(
            repository: records, indexRepository: index, client: client),
        apiKeyProvider: () => 'test',
      );
      addTearDown(coordinator.dispose);
      final credentials = MemoryCloudCredentialStore();
      final sources = CloudSourceRepository(
        storage: MemoryCloudSourceStorage(),
        credentialStore: credentials,
      );
      await sources.save(snapshot.selectedSource);
      final owner = CloudResourcesController(
        repository: sources,
        credentialStore: credentials,
        mediaIndexRepository: index,
        workTmdbRepository: records,
        workTmdbCoordinator: coordinator,
        hiddenVideoRepository: CloudHiddenVideoRepository(
            storage: MemoryCloudHiddenVideoStorage()),
        mediaTagRepository:
            CloudMediaTagRepository(storage: MemoryCloudMediaTagStorage()),
        episodeMatchService: CloudEpisodeMatchService(
          ruleRepository: CloudEpisodeMatchRuleRepository(
            storage: MemoryCloudEpisodeMatchRuleStorage(),
          ),
          indexRepository: index,
        ),
        tmdbApiKeyProvider: TmdbApiKeyProvider(userKeyReader: () => 'test'),
        tmdbClientContextRegistry:
            TmdbClientContextRegistry(clientFactory: (_) => client),
        minRecognizedVideoSizeBytesProvider: () => 0,
      );
      addTearDown(owner.dispose);
      await owner.ensureLoaded(startScan: false);
      final group = CloudResourceCollectionGrouper()
          .group(
            items: snapshot.items,
            recordsByWorkKey: snapshot.workTmdbRecords,
            query: '',
          )
          .groups
          .singleWhere((g) => g.displaySeasonNumber == (pending ? 4 : 3));
      final summary = show.copyWith(seasons: const [], episodeGroups: const []);
      if (pending) {
        expect(group.hasPendingEpisodes, isTrue);
        expect(group.episodeSection, isNull);
        final session = await owner.manualEpisodeMatchSessionForGroup(
          group: group,
          selectedSeries: summary,
        );
        final controller = session.controller;
        addTearDown(controller.dispose);
        await controller.initialize();
        expect(client.seasons.toSet(), {0, 1});
        expect(controller.availableSeasons.map((s) => s.seasonNumber), [0, 1]);
        await controller.selectSection(controller.availableSections[4]);
        expect(
            controller.assignments
                .map((a) => (a.seasonNumber, a.episodeNumber)),
            [for (var n = 67; n <= 85; n++) (1, n)]);
        client.seasons.clear();
      }
      expect(group.usesAbsoluteNumbers, isTrue);
      expect(
          owner.selectionFor(group.videos).files.map((f) => f.remoteId),
          pending
              ? [for (var i = 1; i <= 19; i++) 'pending-$i']
              : ['51', '60', '66']);
      final before = await store.read();
      if (pending) {
        final previous = show.episodeGroups.single;
        final reordered = show.copyWith(episodeGroups: [
          TmdbEpisodeGroup(
            id: previous.id,
            name: previous.name,
            type: previous.type,
            entries: [
              for (final entry in previous.entries)
                if (entry.groupOrder == 4 && entry.order < 2)
                  TmdbEpisodeGroupEntry(
                    episodeId: entry.episodeId,
                    seasonNumber: entry.seasonNumber,
                    episodeNumber: entry.episodeNumber,
                    groupOrder: entry.groupOrder,
                    groupName: entry.groupName,
                    order: 1 - entry.order,
                  )
                else
                  entry,
            ],
          ),
        ]);
        final changed = CloudWorkTmdbService(
            repository: records,
            indexRepository: index,
            client: _ReZeroClient(reordered));
        await expectLater(
            changed.selectFiles(
              CloudWorkSelection(owner.selectionFor(group.videos).files,
                  pendingSection: group.pendingSectionFor(summary)),
              summary,
              options: const TmdbScrapeOptions.defaults(),
              isCurrent: () => true,
            ),
            throwsA(isA<StateError>()
                .having((e) => e.message, '变化提示', contains('编排已变化'))));
        expect(await store.read(), before);
        expect(await records.getAll(), hasLength(1));
      }
      final outcome = await owner.applyWorkTmdbCandidate(
          group,
          TmdbRankedCandidate(
              metadata: summary,
              score: 1,
              titleMatched: true,
              yearMatched: true,
              typeMatched: true),
          options: const TmdbScrapeOptions.defaults());
      expect(outcome.updatedIndexItems, pending ? 19 : 3);
      expect(client.seasons.toSet(), {0, 1});
      final after = await store.read();
      for (final i in pending ? [0, 1, 2, 3, 4] : [0, 1, 5]) {
        expect((after['items']! as List)[i], (before['items']! as List)[i]);
      }
      final rebound = (await index.getBySource('a'))
          .where((item) => item.hasIndependentBinding);
      if (pending) {
        expect(
            rebound.map((item) => (
                  item.seasonNumber,
                  item.episodeNumber,
                  item.episodeMatchPending
                )),
            [for (var n = 67; n <= 85; n++) (1, n, false)]);
        return;
      }
      expect(rebound.map((item) => item.remoteId), ['51', '60', '66']);
      expect(
          rebound
              .singleWhere((item) => item.remoteId == '60')
              .manualEpisodeOverride,
          isTrue);
      expect(rebound.map((item) => item.episodeNumber), [51, 60, 66]);
    });
  }

  test('本地和网盘按核实编排分季，标准号用于索引、人工绑定、集名和海报', () {
    final original = _reZero();
    final show = original.copyWith(seasons: [
      original.seasons.first,
      original.seasons.last.copyWith(posterUrl: '/standard-s1.jpg'),
    ]);
    final numbers = [1, 26, for (var n = 51; n <= 66; n++) n, 67];
    final owner = _WallOwner('a', show, numbers.reversed);
    final local = [
      for (final n in numbers)
        LocalMediaIndexItem(
          path: 'D:/动画/$n.mkv',
          parentPath: 'D:/动画',
          sourcePath: 'D:/',
          name: '$n.mkv',
          modified: DateTime.utc(2026),
          indexedAt: DateTime.utc(2026),
          size: 1000,
          seriesName: _reZeroTitle,
          tmdb: show,
          seasonNumber: 1,
          episodeNumber: n,
          manualOverride: n == 60,
        ),
    ];
    final episode = local.firstWhere((item) => item.episodeNumber == 51);
    expect(episode.episodeInfo?.episodeLabel, 'S01E51');
    expect(episode.toFileItem().episodeInfo?.episodeLabel, 'S03E01');
    expect(episode.episodeDisplayTitle, 'S03E01  标准剧集 51');
    expect(episode.playbackTitleFor(_reZeroTitle), contains('S03E01 标准剧集 51'));
    expect(episode.toJson()['seasonNumber'], 1);
    expect(episode.toJson()['episodeNumber'], 51);
    expect(local.firstWhere((item) => item.manualOverride).displayEpisodeNumber,
        10);
    final library = const CloudMediaLibraryAggregator().build(
      localItems: local,
      cloudItems: owner.items,
      cloudSources: [owner.selectedSource],
      workRecordsByKey: owner.workTmdbRecords,
    );
    expect(library.series, hasLength(8));
    final thirds =
        library.series.where((s) => s.title.endsWith(' S03')).toList();
    expect(thirds, hasLength(2));
    for (final series in thirds) {
      expect(series.episodes.map((e) => e.displayEpisodeNumber),
          [for (var i = 1; i <= 16; i++) i]);
      expect(series.episodes.first.name, contains('S03E01 标准剧集 51'));
      expect(series.episodes.last.name, contains('S03E16 标准剧集 66'));
      expect(series.episodes.first.seasonNumber, 1);
      expect(series.episodes.first.episodeNumber, 51);
      final audit = LibraryEpisodeAudit.inspect(series);
      expect(audit.seasons.single.number, 3);
      expect(audit.seasons.single.expected, 16);
      expect(audit.hasProblems, isFalse);
    }
    final wall = owner.collection.groups;
    expect(wall.map((g) => g.displaySeasonNumber), [1, 2, 3, 4]);
    expect(wall.map((g) => g.stableKey).toSet(), hasLength(4));
    final third = wall[2];
    expect(third.displayName, '$_reZeroTitle 第 3 季');
    expect(third.seasonNumber, 1);
    expect(third.seasons.single.seasonNumber, 1);
    expect(third.seasonMetadata?.seasonNumber, 1);
    expect(third.missingEpisodeTitles, isFalse);
    expect(
        third.videos.map((v) => v.id), [for (var i = 51; i <= 66; i++) '$i']);
    expect(third.videos[9].name, contains('S03E10 标准剧集 60'));
    expect(third.videos[9].remotePath, '/动画/01.mkv');
    expect(cloudGroupPoster(third).url, '/standard-s1.jpg');
    final playback = buildCloudResourcePlaybackRequest(
        sourceId: 'a',
        group: third,
        selected: third.anchor,
        subtitleFor: (_) => null);
    expect(playback.targets, hasLength(16));
    expect(playback.targets.first.title, contains('S03E01 标准剧集 51'));
    expect(playback.targets.first.posterUrl, '/standard-s1.jpg');
    expect(playback.targets.first.episodeNumber, 51);
    expect(
        owner.visibleSeriesForGroup(third).episodes.first.displayEpisodeNumber,
        1);
  });

  test('分组合集和分集按展示号排序，缺少分组、平台排序、冲突和待确认不套用编号', () {
    final show = _reZero();
    final raw = show.copyWith(episodeGroups: []);
    final owner = _WallOwner('a', show, [67, 51, 26, 1]);
    final other = _WallOwner('b', show, [51]);
    final standard = _WallOwner('c', raw, [51]);
    final cards = CloudUnifiedCollection([owner, other, standard]).cards.values;
    expect(cards, hasLength(5));
    expect(
        cards.singleWhere((c) => c.merged).first.group.displaySeasonNumber, 3);
    final collection = CloudUnifiedCollection([owner, other, standard],
            display: CloudWallDisplay.collection)
        .cards
        .values;
    expect(collection, hasLength(2));
    final combined = collection.singleWhere((c) => c.isCollection);
    expect(combined.episodeCount, 4);
    expect(combined.seasonCount, 4);
    expect(combined.parts.map((c) => c.first.group.displaySeasonNumber),
        [1, 2, 3, 4]);
    final singles =
        CloudUnifiedCollection([owner], display: CloudWallDisplay.episode)
            .cards
            .values;
    expect(singles.map((c) => c.first.group.displaySeasonNumber), [1, 2, 3, 4]);
    expect(
        singles.map(
            (c) => c.first.group.displayEpisodeNumber(c.first.group.anchor)),
        everyElement(1));
    final third = owner.visibleSeriesForGroup(owner.collection.groups[2]);
    final original =
        standard.visibleSeriesForGroup(standard.collection.groups.single);
    expect(original.episodes.single.name, contains('S01E51'));
    expect(
        LibraryVersionIndex([third, original]).optionsFor(third), hasLength(1));
    final unresolved = other.items.single.withEpisodeMapping(
        seasonNumber: 1,
        episodeNumber: 51,
        keepOriginal: true,
        episodeMatchPending: true);
    final group = CloudResourceCollectionGrouper()
        .group(
            items: [unresolved],
            recordsByWorkKey: other.workTmdbRecords,
            query: '')
        .groups
        .single;
    expect(group.episodeSection, isNull);
    expect(group.anchor.name, unresolved.remoteName);
    final entry = show.episodeGroups.single.entries.last;
    for (final metadata in [
      raw,
      show.copyWith(episodeGroups: [
        TmdbEpisodeGroup(
            id: 'platform',
            name: '平台排序',
            type: 4,
            entries: show.episodeGroups.single.entries),
      ]),
      show.copyWith(episodeGroups: [
        ...show.episodeGroups,
        TmdbEpisodeGroup(id: 'other', name: '冲突', type: 6, entries: [entry]),
      ]),
      show.copyWith(seasons: [
        ...show.seasons,
        const TmdbSeasonMetadata(
            id: 3, name: '第三季', seasonNumber: 3, episodeCount: 1),
      ]),
    ]) {
      expect(TmdbEpisodeSection.displayFor(metadata, 1, 51), isNull);
      expect(TmdbEpisodeSection.virtualSeason(metadata, 3), isNull);
    }
  });

  test('旧的独立文件可按自身分组展示，资料缺失时退回标准编号', () {
    final show = _reZero();
    final owner = _WallOwner('a', show, [51]);
    final item = owner.items.single;
    final file = CloudResourceTmdbRecord.matched(
      sourceId: 'a',
      remoteId: item.remoteId,
      remotePath: item.remotePath,
      displayName: item.name,
      resourceKind: CloudResourceKind.standaloneVideo,
      metadata: show,
      checkedAt: DateTime.utc(2026),
    );
    final grouper = CloudResourceCollectionGrouper();
    for (final video in [item, item.copyWith(workKey: '')]) {
      final withRecord = grouper
          .group(items: [video], records: {file.stableKey: file}, query: '')
          .groups
          .single;
      expect(withRecord.displaySeasonNumber, 3);
      expect(withRecord.anchor.name, contains('S03E01 标准剧集 51'));
      final withoutRecord =
          grouper.group(items: [video], query: '').groups.single;
      expect(withoutRecord.displaySeasonNumber, 1);
      expect(withoutRecord.anchor.episodeNumber, 51);
    }
  });

  testWidgets('网盘第三季选集面板展示组内序号，点击后仍返回标准坐标', (tester) async {
    final group = _WallOwner('a', _reZero(), [51, 52]).collection.groups.single;
    (int?, int?)? selected;
    await tester.pumpWidget(MaterialApp(
        home: Builder(
            builder: (context) => Scaffold(
                  body: TextButton(
                      onPressed: () async {
                        final file = await showCloudResourceEpisodeSheet(
                            context: context, sourceId: 'a', group: group);
                        selected = (file?.seasonNumber, file?.episodeNumber);
                      },
                      child: const Text('显示选集')),
                ))));
    await tester.tap(find.text('显示选集'));
    await tester.pumpAndSettle();
    expect(find.text('第 3 季'), findsOneWidget);
    expect(find.text('S03E01'), findsOneWidget);
    await tester.tap(find.text('S03E01'));
    await tester.pumpAndSettle();
    expect(selected, (1, 51));
    expect(tester.takeException(), isNull);
  });

  test('65942 的组内编号与总集号都匹配标准 S01E51 到 S01E66，不落回唯一正季', () {
    final metadata = TmdbMetadata.fromJson(_reZero().toJson());
    final sections = TmdbEpisodeSection.verified(metadata);
    expect(sections.map((s) => s.groupOrder), [0, 1, 2, 3, 4]);
    final third = sections[3];
    expect(third.name, 'Season 3');
    expect(third.items, hasLength(16));
    expect(third.byOrdinal[1]?.entry.order, 0);
    expect(third.byEpisode[66]?.ordinal, 16);
    expect(third.byEpisode[51]?.episode.id, 5524784);
    expect(third.byEpisode[66]?.episode.id, 5563280);
    for (final start in [1, 51]) {
      final matches = _matcher.match(metadata, [
        for (var i = 0; i < 16; i++)
          TmdbEpisodeSource(
            id: '$i',
            path: _reZeroPath(start + i),
            seasonNumber: 1,
            episodeNumber: start + i,
          ),
      ]);
      expect(
        matches.values.map((d) => (d.matched, d.seasonNumber, d.episodeNumber)),
        [for (var i = 51; i <= 66; i++) (true, 1, i)],
      );
      expect(matches.values.every((d) => d.reason == 'TMDB 剧集分组'), isTrue);
    }
    const paths = [
      '/第三季/01.mkv',
      '/S03/51.mkv',
      '/第三季/总第66集.mkv',
      '/Season 2/S02E01.mkv',
      '/第 4 季/19.mkv',
      '/Season 3/17.mkv',
      '/Season 3/50.mkv',
      '/第三季/总第1集.mkv',
      '/第三季/67.mkv',
    ];
    final mapped = _matcher.match(metadata, [
      for (final path in paths) TmdbEpisodeSource(id: path, path: path),
      TmdbEpisodeSource(
        id: 'locked',
        path: _reZeroPath(1),
        manual: true,
        seasonNumber: 1,
        episodeNumber: 60,
      ),
    ]);
    expect(
        [...paths, 'locked']
            .map((id) => mapped[id]!)
            .map((d) => (d.matched, d.seasonNumber, d.episodeNumber)),
        [
          (true, 1, 51),
          (true, 1, 51),
          (true, 1, 66),
          (true, 1, 26),
          (true, 1, 85),
          for (var i = 0; i < 4; i++) (false, null, null),
          (true, 1, 60),
        ]);
  });

  test('第四季 S4 - 01 后带压制标签时自动匹配和手动预选均落到 S01E67 至 85', () async {
    final show = _reZero();
    final files = [
      for (var i = 1; i <= 19; i++)
        TmdbEpisodeSource(
            id: '$i', path: _fourthPath(i.toString().padLeft(2, '0'))),
    ];
    final expected = [for (var i = 67; i <= 85; i++) (1, i)];
    final matches = _matcher.match(show, files);
    expect(
        matches.values
            .where((d) => d.matched)
            .map((d) => (d.seasonNumber, d.episodeNumber)),
        expected);
    final controller = _controller(show, [
      for (final file in files) _item(file.id, file.path),
    ]);
    addTearDown(controller.dispose);
    await controller.initialize();
    await controller.selectSection(controller.availableSections[4]);
    expect(controller.assignments.map((a) => (a.seasonNumber, a.episodeNumber)),
        expected);
    final invalid = _matcher.match(show, [
      for (final value in ['01-02', '20', '4K', '2026', ''])
        TmdbEpisodeSource(id: value, path: _fourthPath(value)),
    ]);
    for (final entry in invalid.entries) {
      expect(entry.value.matched, isFalse,
          reason:
              '${entry.key} 不应匹配为第 ${entry.value.episodeNumber} 集，${entry.value.reason}');
    }
  });

  test('多个分组指向不同集、分组缺项或 ID 错误时保留待确认', () {
    final metadata = _reZero();
    final third = TmdbEpisodeSection.verified(metadata)[3];
    final first = third.items.first.entry;
    final other = TmdbEpisodeGroup(
      id: 'other',
      name: '另一套排序',
      type: 6,
      entries: [
        TmdbEpisodeGroupEntry(
          episodeId: third.items.last.episode.id,
          seasonNumber: 1,
          episodeNumber: 66,
          groupOrder: 6,
          groupName: '第 3 季',
          order: 0,
        ),
      ],
    );
    for (final groups in [
      [...metadata.episodeGroups, other],
      [
        TmdbEpisodeGroup(
          id: 'gap',
          name: '缺项',
          type: 6,
          entries: [first, third.items[2].entry],
        ),
      ],
      [
        const TmdbEpisodeGroup(
          id: 'wrong',
          name: '其他剧集',
          type: 6,
          entries: [
            TmdbEpisodeGroupEntry(
              episodeId: 901,
              seasonNumber: 1,
              episodeNumber: 51,
              groupOrder: 3,
              groupName: 'Season 3',
              order: 0,
            ),
          ],
        ),
      ],
    ]) {
      final show = metadata.copyWith(episodeGroups: groups);
      final match = _matcher
          .match(show, [
            TmdbEpisodeSource(id: 'a', path: _reZeroPath(1)),
          ])
          .values
          .single;
      expect(match.matched, isFalse);
      expect(match.seasonNumber, isNull);
    }
  });

  test('目录为展示季且文件标注标准季时需恰好对应，平台排序不可仅凭季号自动套用', () {
    final show = _reZero();
    const paths = [
      '/第三季/S01E51.mkv',
      '/第三季/S01E66.mkv',
      '/第三季/S01E01.mkv',
      '/第三季/S01E67.mkv'
    ];
    final matches = _matcher.match(show, [
      for (final path in paths) TmdbEpisodeSource(id: path, path: path),
    ]);
    expect(
        matches.values.map((item) => item.matched), [true, true, false, false]);
    final platform = show.copyWith(episodeGroups: [
      TmdbEpisodeGroup(
          id: 'platform',
          type: 4,
          name: 'Crunchyroll',
          entries: show.episodeGroups.single.entries),
    ]);
    const source = TmdbEpisodeSource(id: 'a', path: '/第三季/01.mkv');
    expect(_matcher.match(platform, [source]).values.single.matched, isFalse);
    final manual = _matcher
        .match(platform, [source],
            section: TmdbEpisodeSection.verified(platform)[3])
        .values
        .single;
    expect((manual.seasonNumber, manual.episodeNumber), (1, 51));
  });

  test('按原目录预选，其他季、不明目录、其他作品和已确认文件不被分组带入', () async {
    final controller = _controller(_reZero(), [
      _item('a', _reZeroPath(51)),
      _item('b', '/$_reZeroTitle/第三季/02.mkv', tmdbId: null),
      _item('c', '/$_reZeroTitle/第二季/02.mkv'),
      _item('d', '/无季号/01.mkv'),
      _item('e', _reZeroPath(53), tmdbId: 86031),
      _item('f', _reZeroPath(54), locked: true),
    ]);
    addTearDown(controller.dispose);
    await controller.initialize();
    await controller.selectSection(controller.availableSections[3]);
    expect(controller.selectedSeasonNumber, 1);
    expect(controller.episodes.map((e) => e.episodeNumber),
        [for (var i = 51; i <= 66; i++) i]);
    expect(
      controller.assignments
          .map((a) => (a.resourceId, a.seasonNumber, a.episodeNumber)),
      [('a', 1, 51), ('b', 1, 52)],
    );
    expect(controller.assignmentFor('f')?.episodeNumber, 60);
    expect(() => controller.assignEpisode('a', 1), throwsStateError);
    controller.assignEpisode('a', 55);
    expect(controller.assignmentFor('b')?.episodeNumber, 52);
    expect(controller.assignmentFor('f')?.episodeNumber, 60);
    expect(controller.assignmentFor('d'), isNull);
    await controller.selectSeason(1);
    expect(controller.selectedSection, isNull);
    expect(controller.episodes, hasLength(85));
  });

  testWidgets('手动选择 Season 3 显示组内编号和标准坐标，保存仅使用标准季集', (tester) async {
    await tester.binding.setSurfaceSize(const Size(380, 660));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final controller = _controller(_reZero(), [_item('a', _reZeroPath(1))]);
    addTearDown(controller.dispose);
    (int, int?, int?)? saved;
    await tester.pumpWidget(MaterialApp(
      home: ManualEpisodeMatchDialog<void>(
        controller: controller,
        onSave: (_, season, assignments) async {
          final item = assignments.single;
          saved = (season, item.seasonNumber, item.episodeNumber);
        },
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(DropdownButtonFormField<int>));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('Season 3（16 集）').last);
    await tester.pumpAndSettle();
    expect(find.textContaining('第 1 集 · S01E51'), findsOneWidget);
    await tester.tap(find.byType(DropdownButtonFormField<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('第 2 集 · S01E52').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(saved, (1, 1, 52));
    expect(tester.takeException(), isNull);
  });

  test('86031 按真实标准季 ID、集数及首末集核对，不能用平台分组的组号换季', () async {
    final adapter = _StoneAdapter();
    final client =
        TmdbClient(apiKey: 'test', dio: Dio()..httpClientAdapter = adapter);
    final engine = TmdbScrapeEngine(client: client);
    final details = await engine.details(86031, TmdbMediaType.tv);
    expect(details.seasons.map((s) => (s.id, s.episodeCount)),
        [for (final item in _stoneSeasons) (item.$1, item.$2)]);
    final show = await engine.hydrateSeasons(details, seasonNumbers: [3]);
    expect(TmdbEpisodeSection.virtualSeason(show, 4), isNull);
    expect(adapter.requestedSeasons, {0, 1, 2, 3, 4});
    expect(show.seasons, hasLength(5));
    for (final (i, season) in show.seasons.indexed) {
      final (id, count, first, last) = _stoneSeasons[i];
      expect((season.id, season.seasonNumber, season.episodeCount),
          (id, i, count));
      expect(season.needsRetry, isFalse);
      expect(season.episodes, hasLength(count));
      expect(
          (season.episodes.first.id, season.episodes.last.id), (first, last));
      expect(season.episodes.any((e) => e.name == '错季'), isFalse);
    }
    final matches = _matcher.match(show, [
      for (final path in [
        '/$_stoneDir/01.mkv',
        '/$_stoneDir/22.mkv',
        '/$_stoneDir/23.mkv',
        '/石纪元/S04/S04E37.mkv',
        '/石纪元/Season 2/S02E11.mkv',
        '/石纪元/S00/S00E03.mkv',
      ])
        TmdbEpisodeSource(id: path, path: path, seasonNumber: 1),
    ]);
    expect(
        matches.values.map((d) => (d.matched, d.seasonNumber, d.episode?.id)), [
      (true, 3, 4293032),
      (true, 3, 4926656),
      (false, 3, null),
      (true, 4, 7155824),
      (true, 2, 2659420),
      (true, 0, 3496996),
    ]);
    final controller = _controller(show, [
      _item('a', '/$_stoneDir/22.mkv', tmdbId: 86031),
      _item('b', '/石纪元/第四季/22.mkv', tmdbId: 86031),
    ]);
    addTearDown(controller.dispose);
    await controller.initialize();
    expect(controller.availableSeasons.map((s) => s.seasonNumber),
        [0, 1, 2, 3, 4]);
    await controller.selectSeason(3);
    expect(controller.episodes, hasLength(22));
    expect(controller.assignments.single.resourceId, 'a');
    expect(controller.assignments.single.episodeNumber, 22);
    expect(controller.availableSections.first.seasonNumber, 0);
    expect(controller.availableSections.last.seasonNumber, 3);
  });
}

const _stoneSeasons = [
  (166462, 3, 6401176, 3496996),
  (117113, 24, 1678174, 1845973),
  (164875, 11, 2547319, 2659420),
  (300424, 22, 4293032, 4926656),
  (370955, 37, 5757949, 7155824),
];

final class _StoneAdapter implements HttpClientAdapter {
  final requestedSeasons = <int>{};

  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    final path = options.uri.path;
    if (path == '/3/tv/86031') {
      return _response({
        'id': 86031,
        'name': '石纪元',
        'seasons': [
          for (final (s, item) in _stoneSeasons.indexed.toList().reversed)
            {
              'id': item.$1,
              'season_number': s,
              'episode_count': item.$2,
              'name': '第 $s 季',
            },
        ],
      });
    }
    if (path == '/3/tv/86031/episode_groups') {
      return _response({
        'id': 86031,
        'results': [
          {'id': 'platform', 'type': 4, 'name': 'Crunchyroll'},
        ],
      });
    }
    if (path == '/3/tv/episode_group/platform') {
      return _response({
        'id': 'platform',
        'type': 4,
        'groups': [
          for (final (group, s, first, last) in [(3, 0, 3, 3), (4, 3, 1, 22)])
            {
              'name': 'Season $group',
              'order': group,
              'episodes': [
                for (var n = first; n <= last; n++)
                  {..._episode(s, n), 'order': n - first},
              ],
            },
        ],
      });
    }
    final s = int.parse(options.uri.pathSegments.last);
    requestedSeasons.add(s);
    final (id, count, _, _) = _stoneSeasons[s];
    return _response({
      'id': id,
      'season_number': s,
      'name': '第 $s 季',
      'episodes': [
        for (var n = count; n > 0; n--) _episode(s, n),
        if (s == 3) {..._episode(4, 22), 'name': '错季'},
      ],
    });
  }

  Map<String, Object> _episode(int s, int n) {
    final (_, count, first, last) = _stoneSeasons[s];
    return {
      'id': n == 1 ? first : (n == count ? last : 1000 * s + n),
      'show_id': 86031,
      'season_number': s,
      'episode_number': n,
      'name': '第 $n 集',
    };
  }

  ResponseBody _response(Map<String, Object> data) =>
      ResponseBody.fromString(jsonEncode(data), 200, headers: {
        Headers.contentTypeHeader: ['application/json'],
      });

  @override
  void close({bool force = false}) {}
}

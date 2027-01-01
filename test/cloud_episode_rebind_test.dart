import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/features/episode_matching/application/cloud_episode_match_service.dart';
import 'package:kanyingyin/features/episode_matching/domain/manual_episode_match.dart';
import 'package:kanyingyin/modules/cloud/cloud_episode_match_rule.dart';
import 'package:kanyingyin/modules/cloud/cloud_file_entry.dart';
import 'package:kanyingyin/modules/cloud/cloud_media_index_item.dart';
import 'package:kanyingyin/modules/cloud/cloud_source.dart';
import 'package:kanyingyin/modules/cloud/cloud_work_tmdb_record.dart';
import 'package:kanyingyin/modules/local/tmdb_image_override.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resource_collection.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resources_controller.dart';
import 'package:kanyingyin/repositories/cloud_episode_match_rule_repository.dart';
import 'package:kanyingyin/repositories/cloud_hidden_video_repository.dart';
import 'package:kanyingyin/repositories/cloud_media_index_repository.dart';
import 'package:kanyingyin/repositories/cloud_media_tag_repository.dart';
import 'package:kanyingyin/repositories/cloud_resource_tmdb_repository.dart';
import 'package:kanyingyin/repositories/cloud_source_repository.dart';
import 'package:kanyingyin/repositories/cloud_work_tmdb_repository.dart';
import 'package:kanyingyin/services/cloud/cloud_credential_store.dart';
import 'package:kanyingyin/services/cloud/cloud_episode_binding.dart';
import 'package:kanyingyin/services/cloud/cloud_work_tmdb_coordinator.dart';
import 'package:kanyingyin/services/cloud/cloud_work_tmdb_service.dart';
import 'package:kanyingyin/services/tmdb/tmdb_client.dart';

void main() {
  final date = DateTime.utc(2026, 12, 31);
  const sourceId = 'sample';
  const root = '$sourceId|work|show';
  const season = TmdbSeasonMetadata(
    id: 1,
    seasonNumber: 1,
    name: '第 1 季',
    episodeCount: 2,
    posterUrl: '/season.jpg',
    episodes: [
      TmdbEpisodeMetadata(id: 11, episodeNumber: 1, name: '上篇'),
      TmdbEpisodeMetadata(id: 12, episodeNumber: 2, name: '下篇'),
    ],
  );
  final ova = TmdbMetadata(
    id: 295182,
    mediaType: TmdbMediaType.tv,
    title: '魔神山篇',
    posterUrl: '/ova.jpg',
    language: 'zh-CN',
    matchedAt: date,
    matchConfidence: 1,
    seasons: const [season],
  );
  const ids = ['ova', 'tv'];
  CloudMediaIndexItem old(String id) => CloudMediaIndexItem(
        sourceId: sourceId,
        remoteId: id,
        remotePath: '/魔神英雄传/$id.mkv',
        name: '$id.mkv',
        workKey: root,
        size: 120,
        modifiedAt: date,
        seriesName: '魔神英雄传',
        mediaType: CloudMediaType.episode,
        seasonNumber: 1,
        episodeNumber: 2,
        manualEpisodeOverride: true,
        tmdbId: 19612,
        tmdbTitle: '魔神英雄传',
        tmdbPosterUrl: '/old.jpg',
        posterCachePath: 'old.jpg',
      );
  CloudEpisodeMatchRule rule(String id, {int number = 2}) =>
      CloudEpisodeMatchRule.mapped(
        sourceId: sourceId,
        remoteId: id,
        remotePath: old(id).remotePath,
        tmdbId: 19612,
        seasonNumber: 1,
        episodeNumber: number,
        updatedAt: date,
      );
  ManualEpisodeAssignment map(String id) => ManualEpisodeAssignment.mapped(
        resourceId: id,
        seasonNumber: 1,
        episodeNumber: 1,
      );

  late _IndexStorage storage;
  late CloudMediaIndexRepository index;
  late CloudEpisodeMatchRuleRepository rules;
  late CloudEpisodeMatchService service;
  late CloudEpisodeMatchSnapshot snapshot;
  Future<CloudEpisodeMatchSnapshot> open() => service.loadSnapshot(
        sourceId: sourceId,
        resourceIds: ids,
        expectedSeriesName: ova.title,
        selectedSeasonNumber: 1,
      );
  Future<CloudEpisodeMatchSaveOutcome> save({
    bool confirm = true,
    bool useSnapshot = true,
    List<String> selected = const ['ova'],
  }) =>
      service.save(
        sourceId: sourceId,
        resourceIds: ids,
        assignments: selected.map(map).toList(),
        metadata: ova,
        selectedSeasonNumber: 1,
        snapshot: useSnapshot ? snapshot : null,
        confirmWorkChange: confirm,
      );
  setUp(() async {
    storage = _IndexStorage();
    index = CloudMediaIndexRepository(storage: storage);
    rules = CloudEpisodeMatchRuleRepository(
        storage: MemoryCloudEpisodeMatchRuleStorage());
    await index.replaceSource(sourceId, ids.map(old).toList(), {}, {}, ['/']);
    for (final id in ids) {
      await rules.upsert(rule(id));
    }
    service =
        CloudEpisodeMatchService(ruleRepository: rules, indexRepository: index);
    snapshot = await open();
  });

  test('同根独立 OVA 仅在核实旧作品并确认后改绑，正片规则和海报不变', () async {
    final changes = snapshot.workChanges(ova, [map('ova')]);
    expect(changes, hasLength(1));
    expect(changes.single, contains('ova.mkv'));
    expect(changes.single, contains('19612'));
    await expectLater(save(confirm: false), throwsStateError);
    await expectLater(save(useSnapshot: false), throwsStateError);
    expect(await rules.get(rule('ova').stableKey), rule('ova'));

    expect((await save()).indexSynced, isTrue);
    final files = await index.getBySource(sourceId);
    expect(files.first.tmdbId, 295182);
    expect(files.first.displayName, contains('魔神山篇 S01E01 上篇'));
    expect(files.first.tmdbPosterUrl, '/season.jpg');
    expect(files.first.posterCachePath, isNull);
    expect(files.last.tmdbId, 19612);
    expect(files.last.episodeNumber, 2);
    expect(files.last.posterCachePath, 'old.jpg');
    expect((await rules.get(rule('ova').stableKey))?.tmdbId, 295182);
    expect(await rules.get(rule('tv').stableKey), rule('tv'));
  });

  for (final fail in [false, true]) {
    test(fail ? '作品同步失败时保留季集并明确返回部分成功' : '部分改绑后立即显示独立作品和季度海报，原同目录正片仍保留',
        () async {
      final credentials = MemoryCloudCredentialStore();
      final sources = CloudSourceRepository(
        storage: MemoryCloudSourceStorage(),
        credentialStore: credentials,
      );
      await sources.save(const CloudSource(
        id: sourceId,
        type: CloudSourceType.quark,
        name: '测试网盘',
        baseUrl: 'https://example.invalid',
        rootPaths: ['/'],
      ));
      final records =
          CloudWorkTmdbRepository(storage: MemoryCloudWorkTmdbStorage());
      final coordinator = CloudWorkTmdbCoordinator(
        repository: records,
        legacyRepository: CloudResourceTmdbRepository(
            storage: MemoryCloudResourceTmdbStorage()),
        indexRepository: index,
        serviceFactory: (_) {
          if (fail) throw StateError('模拟作品同步失败');
          return CloudWorkTmdbService(
              repository: records,
              indexRepository: index,
              client: _OfflineClient());
        },
        apiKeyProvider: () => 'test',
      );
      final controller = CloudResourcesController(
        repository: sources,
        credentialStore: credentials,
        mediaIndexRepository: index,
        episodeMatchService: service,
        workTmdbCoordinator: coordinator,
        workTmdbRepository: records,
        hiddenVideoRepository: CloudHiddenVideoRepository(
            storage: MemoryCloudHiddenVideoStorage()),
        mediaTagRepository:
            CloudMediaTagRepository(storage: MemoryCloudMediaTagStorage()),
        minRecognizedVideoSizeBytesProvider: () => 0,
      );
      addTearDown(controller.dispose);
      await controller.reloadSourcesAndSnapshot(preferredSourceId: sourceId);
      final group = CloudResourceMediaGroup(
        stableKey: root,
        seriesName: old('tv').seriesName,
        isSeries: true,
        videos: [
          for (final file in ids.map(old))
            CloudFileEntry(
              id: file.remoteId,
              remotePath: file.remotePath,
              name: file.remoteName,
              size: file.size,
              modifiedAt: file.modifiedAt,
              isDirectory: false,
            ),
        ],
        seasons: const [],
        record: null,
      );
      final outcome = await controller.saveManualEpisodeAssignments(
        group: group,
        assignments: [map('ova')],
        metadata: ova,
        selectedSeasonNumber: 1,
        snapshot: snapshot,
        confirmWorkChange: true,
      );
      final files = await index.getBySource(sourceId);
      expect(outcome.indexSynced, isTrue);
      expect(outcome.rulesSaved, isTrue);
      expect(outcome.workSynced, !fail);
      expect(files.first.tmdbId, ova.id);
      expect(files.first.episodeNumber, 1);
      expect(files.first.tmdbPosterUrl, '/season.jpg');
      expect(files.first.hasIndependentBinding, !fail);
      expect(files.last.workKey, root);
      expect(files.last.tmdbId, 19612);
      if (fail) return;
      expect((await records.get(files.first.workKey!))?.metadata?.id, ova.id);
      final card = controller.collection.groups
          .singleWhere((group) => group.workKey == files.first.workKey);
      expect(card.videos.single.id, 'ova');
      expect(card.seasonMetadata?.posterUrl, '/season.jpg');
      final series = controller.mediaLibrarySnapshot.series
          .singleWhere((series) => series.tmdbMetadata?.id == ova.id);
      expect(series.tmdbPosterUrl, '/season.jpg');
    });
  }

  test('确认后另一窗口已改作品时拒绝整批提交，原规则保持不动', () async {
    await index.updateMatching(sourceId, (file) => file.remoteId == 'tv',
        (file) => file.copyWith(tmdbId: 241319));
    await expectLater(save(selected: ids), throwsStateError);
    expect((await index.getBySource(sourceId)).map((file) => file.tmdbId),
        [19612, 241319]);
    expect(await rules.getBySource(sourceId), ids.map(rule));
  });

  test('确认后人工规则单独变化也会拦截，不能覆盖更新的规则', () async {
    final updated = rule('ova', number: 1);
    await rules.upsert(updated);
    await expectLater(save(), throwsStateError);
    expect((await index.getBySource(sourceId)).first.tmdbId, 19612);
    expect(await rules.get(updated.stableKey), updated);
  });

  test('确认后文件被移走，不能先保存规则再等待下次扫描', () async {
    await index.replaceSource(sourceId, [old('tv')], {}, {}, ['/']);
    await expectLater(save(), throwsStateError);
    expect(await rules.get(rule('ova').stableKey), rule('ova'));
  });

  test('更换作品时索引写入失败要恢复旧规则，不能留下永远无法应用的新规则', () async {
    storage.failWrites = true;
    await expectLater(
        save(),
        throwsA(isA<StateError>()
            .having((error) => error.message, 'message', contains('已保留原作品'))));
    expect(await rules.get(rule('ova').stableKey), rule('ova'));
    expect((await index.getBySource(sourceId)).first.tmdbId, 19612);
  });

  test('同一预览重复提交时最多成功一次', () async {
    Future<bool> attempt() async {
      try {
        return (await save()).indexSynced;
      } on StateError {
        return false;
      }
    }

    expect(await Future.wait([attempt(), attempt()]),
        unorderedEquals([true, false]));
    expect((await rules.get(rule('ova').stableKey))?.tmdbId, 295182);
  });

  test('季海报和缓存来自同一张图，兼容只有季缓存的旧资料', () {
    final cached = ova.copyWith(seasons: [
      season.copyWith(posterCachePath: 'season.jpg'),
    ]);
    final custom = cached.copyWith(
      imageOverride: const TmdbImageOverride(
        poster: '/picked.jpg',
        seasonPosters: {1: '/picked-season.jpg'},
      ),
    );
    final oldCache = ova.copyWith(seasons: const [
      TmdbSeasonMetadata(
        id: 1,
        seasonNumber: 1,
        name: '第 1 季',
        episodeCount: 2,
        posterCachePath: 'season.jpg',
      ),
    ]);
    expect(CloudEpisodeBinding.posterFor(ova, 1, 'work.jpg'),
        (url: '/season.jpg', cachePath: null));
    expect(CloudEpisodeBinding.posterFor(ova, 2, 'work.jpg'),
        (url: '/ova.jpg', cachePath: 'work.jpg'));
    expect(CloudEpisodeBinding.posterFor(cached, 1, 'work.jpg'),
        (url: '/season.jpg', cachePath: 'season.jpg'));
    expect(CloudEpisodeBinding.posterFor(custom, 1, 'work.jpg'),
        (url: '/picked-season.jpg', cachePath: null));
    expect(CloudEpisodeBinding.posterFor(oldCache, 1, 'work.jpg').cachePath,
        'season.jpg');
  });

  test('独立电影 985946 清除 480 集及过期类别，数字重号的剧集记录不能改回', () async {
    final live = TmdbMetadata(
      id: 985946,
      mediaType: TmdbMediaType.movie,
      title: '侍战队真剑者 Final Live Tour 2010',
      posterUrl: '/live.jpg',
      language: 'zh-CN',
      matchedAt: date,
      matchConfidence: 1,
    );
    final file = old('ova').withEpisodeMapping(
      seasonNumber: 1,
      episodeNumber: 480,
      absoluteEpisodeNumber: 480,
      keepOriginal: false,
      episodeMatchPending: true,
    );
    final movie = CloudEpisodeBinding.sync([file], live, 'live.jpg').single;
    expect(movie.tmdbId, 985946);
    expect(movie.mediaType, CloudMediaType.movie);
    expect(movie.seriesName, live.title);
    expect(movie.displayName, file.remoteName);
    expect(movie.episodeMatchPending, isFalse);
    expect(movie.episodeNumber, isNull);
    expect(movie.seasonNumber, isNull);
    expect(movie.absoluteEpisodeNumber, isNull);
    expect(movie.posterCachePath, 'live.jpg');
    final tv = TmdbMetadata.fromJson({...ova.toJson(), 'id': 985946});
    final record = CloudWorkTmdbRecord.matched(
      sourceId: sourceId,
      workKey: root,
      workRootId: 'show',
      workRootPath: '/魔神英雄传',
      remoteName: 'show',
      metadata: tv,
      checkedAt: date,
    );
    expect(CloudEpisodeBinding.syncWorks([movie], {root: record}).single,
        same(movie));
    await rules.upsert(CloudEpisodeMatchRule.mapped(
      sourceId: sourceId,
      remoteId: movie.remoteId,
      remotePath: movie.remotePath,
      tmdbId: tv.id,
      seasonNumber: 1,
      episodeNumber: 1,
      updatedAt: date,
    ));
    final byPath = {movie.remotePath: movie};
    await service.applySavedAssignments(sourceId, byPath);
    expect(byPath[movie.remotePath], same(movie));
  });
}

final class _IndexStorage extends MemoryCloudMediaIndexStorage {
  bool failWrites = false;

  @override
  Future<void> write(Map<String, Object?> value) {
    if (failWrites) throw StateError('索引写入失败');
    return super.write(value);
  }
}

final class _OfflineClient extends Fake implements ITmdbClient {}

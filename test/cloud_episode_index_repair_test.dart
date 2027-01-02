import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/features/episode_matching/application/cloud_episode_match_service.dart';
import 'package:kanyingyin/modules/cloud/cloud_episode_match_rule.dart';
import 'package:kanyingyin/modules/cloud/cloud_file_entry.dart';
import 'package:kanyingyin/modules/cloud/cloud_media_index_item.dart';
import 'package:kanyingyin/modules/cloud/cloud_source.dart';
import 'package:kanyingyin/modules/cloud/cloud_work_tmdb_record.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/modules/media/media_name_analysis.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resources_controller.dart';
import 'package:kanyingyin/repositories/cloud_episode_match_rule_repository.dart';
import 'package:kanyingyin/repositories/cloud_hidden_video_repository.dart';
import 'package:kanyingyin/repositories/cloud_media_index_repository.dart';
import 'package:kanyingyin/repositories/cloud_media_tag_repository.dart';
import 'package:kanyingyin/repositories/cloud_resource_tmdb_repository.dart';
import 'package:kanyingyin/repositories/cloud_series_match_rule_repository.dart';
import 'package:kanyingyin/repositories/cloud_source_repository.dart';
import 'package:kanyingyin/repositories/cloud_work_tmdb_repository.dart';
import 'package:kanyingyin/services/cloud/cloud_credential_store.dart';
import 'package:kanyingyin/services/cloud/cloud_drive_client.dart';
import 'package:kanyingyin/services/cloud/cloud_episode_binding.dart';
import 'package:kanyingyin/services/cloud/cloud_episode_index_repair.dart';
import 'package:kanyingyin/services/cloud/cloud_media_indexer.dart';
import 'package:kanyingyin/services/cloud/cloud_media_tree_resolver.dart';
import 'package:kanyingyin/services/cloud/cloud_remote_ref.dart';
import 'package:kanyingyin/services/cloud/cloud_work_tmdb_coordinator.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_subject.dart';

const _folder = '/特摄/假面骑士BLACK RX';
const _source = CloudSource(
  id: 'disk',
  type: CloudSourceType.openList,
  name: '个人网盘',
  baseUrl: 'https://example.invalid',
  rootPaths: [_folder],
);
const _workKey = 'disk|work|bound-tv-47|anchor';
final _date = DateTime.utc(2026, 12, 31);

CloudMediaIndexItem _old(
  int number, {
  String source = 'disk',
  String directory = _folder,
  String title = 'Kamen Rider Black RX',
  String extension = 'mkv',
}) {
  final name = '$title ${number.toString().padLeft(2, '0')} (BD).$extension';
  final id = '$number-$extension';
  final path = '$directory/$name';
  return CloudMediaIndexItem(
    sourceId: source,
    remoteId: id,
    remotePath: path,
    name: name,
    seriesName: name,
    workKey: '$source|movie|$id',
    workRootId: id,
    workRootPath: path,
    mediaType: CloudMediaType.movie,
    size: 50000000,
    modifiedAt: _date,
    recognitionVersion: 17,
    subtitlePaths: ['$path.ass'],
    subtitleRefs: [CloudRemoteRef(id: 'sub-$id', path: '$path.ass')],
    releaseTags: const MediaReleaseTags(codec: 'HEVC'),
  );
}

CloudFileEntry _entry(CloudMediaIndexItem item) => CloudFileEntry(
      id: item.remoteId,
      remotePath: item.remotePath,
      name: item.remoteName,
      size: item.size,
      modifiedAt: item.modifiedAt,
      isDirectory: false,
    );

CloudWorkTmdbRecord _record({
  String workKey = _workKey,
  List<int> counts = const [47],
  bool incomplete = false,
}) =>
    CloudWorkTmdbRecord.matched(
      sourceId: 'disk',
      workKey: workKey,
      workRootId: '14-mkv',
      workRootPath: _old(14).remotePath,
      remoteName: _old(14).remoteName,
      metadata: TmdbMetadata(
        id: 47,
        mediaType: TmdbMediaType.tv,
        title: '假面骑士BLACK RX',
        language: 'zh-CN',
        matchedAt: _date,
        matchConfidence: 1,
        seasons: [
          for (final (i, count) in counts.indexed)
            TmdbSeasonMetadata(
              id: i + 1,
              seasonNumber: i + 1,
              name: '第${i + 1}季',
              episodeCount: count,
              posterUrl: '/s${i + 1}.jpg',
              posterCachePath: 'cached-${i + 1}.jpg',
              episodes: [
                for (var n = 1; n <= count - (incomplete ? 1 : 0); n++)
                  TmdbEpisodeMetadata(
                      id: 1000 * i + n, episodeNumber: n, name: '剧情$n'),
              ],
            ),
        ],
      ),
      checkedAt: _date,
      tmdbMatchOrigin: TmdbMatchOrigin.manual,
    );

CloudEpisodeMatchRule _rule(
  int raw, {
  int season = 1,
  int? episode,
  String? workKey = _workKey,
  bool link = true,
  List<int> exclude = const [],
}) =>
    CloudEpisodeMatchRule.mapped(
      sourceId: 'disk',
      remoteId: _old(raw).remoteId,
      remotePath: _old(raw).remotePath,
      seasonNumber: season,
      episodeNumber: episode ?? raw,
      tmdbId: 47,
      updatedAt: _date,
      workKey: workKey,
      linkSiblings: link,
      excludedSiblingKeys: [for (final n in exclude) _rule(n).stableKey],
    );

CloudMediaIndexItem _manual(int raw,
        {int season = 1, int? episode, String? key = _workKey}) =>
    _old(raw)
        .withEpisodeMapping(
          seasonNumber: season,
          episodeNumber: episode ?? raw,
          tmdbId: 47,
          keepOriginal: false,
          manualEpisodeOverride: true,
          workKey: key,
        )
        .copyWith(displayName: '用户保留的第$raw集.mkv');

class _Drive implements CloudDriveClient {
  _Drive(this.items, {this.subtitles = const []});
  final List<CloudMediaIndexItem> items;
  final List<CloudFileEntry> subtitles;

  @override
  Future<List<CloudFileEntry>> listDirectory(CloudRemoteRef directory) async {
    expect(directory.path, _folder);
    return [...items.map(_entry), ...subtitles];
  }

  @override
  Never noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('测试只允许列目录');
}

class _DuringScan extends MemoryCloudSeriesMatchRuleStorage {
  _DuringScan(this.change);
  final Future<void> Function() change;

  @override
  Future<List<Map<String, Object?>>> read() async {
    await change();
    return super.read();
  }
}

class _CancelOnCatalogRead extends CloudWorkTmdbRepository {
  _CancelOnCatalogRead(this.token)
      : super(storage: MemoryCloudWorkTmdbStorage());
  final CloudScanCancellationToken token;

  @override
  Future<List<CloudWorkTmdbRecord>> getBySource(String sourceId) async {
    token.cancel();
    return [_record()];
  }
}

void main() {
  late CloudMediaIndexRepository index;
  late CloudEpisodeMatchRuleRepository rules;
  late CloudWorkTmdbRepository records;
  late CloudMediaIndexer indexer;

  setUp(() {
    index = CloudMediaIndexRepository(storage: MemoryCloudMediaIndexStorage());
    records = CloudWorkTmdbRepository(storage: MemoryCloudWorkTmdbStorage());
    rules = CloudEpisodeMatchRuleRepository(
        storage: MemoryCloudEpisodeMatchRuleStorage());
    indexer = CloudMediaIndexer(
      repository: index,
      episodeMatchRuleRepository: rules,
      workTmdbRepository: records,
    );
  });

  test('旧电影索引按原始目录识别 47 集，不依赖 TMDB 或单集手工信息', () {
    final old = [for (var n = 47; n >= 1; n--) _old(n)];
    final tree = const CloudMediaTreeResolver().resolve(
      sourceId: 'disk',
      configuredRoots: [_folder],
      directoryEntries: {_folder: old.map(_entry).toList()},
      minSizeBytes: 0,
    );
    final repair = CloudEpisodeIndexRepair(sourceId: 'disk');
    final result = repair.repairs(old, works: tree.works);
    expect(result, hasLength(47));
    expect(result.values.map((e) => e.workKey).toSet(), hasLength(1));
    for (var n = 1; n <= 47; n++) {
      final file = result[_old(n).remotePath]!;
      expect(file.episodeNumber, n);
      expect(file.mediaType, CloudMediaType.episode);
      expect(file.tmdbId, isNull);
      expect(file.subtitleRefs.single.id, 'sub-$n-mkv');
      expect(file.releaseTags.codec, 'HEVC');
    }
    expect(repair.repairs(result.values, works: tree.works), isEmpty);
  });

  test('离线启动用旧版第 14 集的实际季度目录补齐 46 集，列表与分类均合为一部', () async {
    final old = [
      for (var n = 1; n <= 47; n++) n == 14 ? _manual(n, key: null) : _old(n),
    ];
    final anchor = old[13];
    await index.replaceSource(
        'disk', old, {}, {_folder: old.map(_entry).toList()}, [_folder]);
    await rules.upsert(_rule(14, workKey: null));
    await records.upsert(_record(workKey: anchor.workKey!));
    final credentials = MemoryCloudCredentialStore();
    final sources = CloudSourceRepository(
        storage: MemoryCloudSourceStorage(), credentialStore: credentials);
    await sources.save(_source);
    final coordinator = CloudWorkTmdbCoordinator(
      repository: records,
      legacyRepository: CloudResourceTmdbRepository(
          storage: MemoryCloudResourceTmdbStorage()),
      indexRepository: index,
      serviceFactory: (_) => throw StateError('离线修复不能请求 TMDB'),
      apiKeyProvider: () => '',
    );
    final controller = CloudResourcesController(
      repository: sources,
      credentialStore: credentials,
      mediaIndexRepository: index,
      workTmdbRepository: records,
      workTmdbCoordinator: coordinator,
      episodeMatchService: CloudEpisodeMatchService(
          ruleRepository: rules, indexRepository: index),
      hiddenVideoRepository:
          CloudHiddenVideoRepository(storage: MemoryCloudHiddenVideoStorage()),
      mediaTagRepository:
          CloudMediaTagRepository(storage: MemoryCloudMediaTagStorage()),
      minRecognizedVideoSizeBytesProvider: () => 0,
    );
    addTearDown(controller.dispose);
    await controller.load(startScan: false);
    final result = await index.getBySource('disk');
    expect(result, hasLength(47));
    expect(result.where((file) => file.manualEpisodeOverride), hasLength(1));
    expect(CloudMediaIndexRepository.sameItem(result[13], anchor), isTrue);
    expect(result.map((file) => file.workKey).toSet(), {anchor.workKey});
    for (var n = 1; n <= 47; n++) {
      final file = result[n - 1];
      expect((file.seasonNumber, file.episodeNumber, file.tmdbId), (1, n, 47));
      if (n != 14) {
        expect(file.displayName, contains('剧情$n'));
        expect(file.posterCachePath, 'cached-1.jpg');
      }
    }
    expect(controller.collection.groups.single.uniqueEpisodeCount, 47);
    expect(
        controller.mediaLibrarySnapshot.series.single.episodes, hasLength(47));
    expect((await rules.getAll()).single.stableKey, _rule(14).stableKey);
  });

  for (final (first, season, counts) in [
    (25, 2, [24, 12]),
    (101, 1, [12])
  ]) {
    test('从 $first 映射到第 $season 季第 1 集，重扫新增缺号和同集版本不挤占集号', () async {
      await records.upsert(_record(counts: counts));
      await rules.upsert(_rule(first, season: season, episode: 1));
      final drive = _Drive([_old(first), _old(first + 2)]);
      await indexer.scan(source: _source, client: drive);
      var files = await index.getBySource('disk');
      expect(files.last.tmdbId, 47);
      expect((files.last.seasonNumber, files.last.episodeNumber), (season, 3));
      drive.items.addAll([_old(first + 1), _old(first + 2, extension: 'mp4')]);
      await indexer.scan(source: _source, client: drive);
      files = await index.getBySource('disk');
      expect(files.map((e) => e.episodeNumber), unorderedEquals([1, 2, 3, 3]));
      expect(files.map((e) => e.workKey).toSet(), {_workKey});
      expect(files.where((e) => e.manualEpisodeOverride), hasLength(1));
      final unchanged = await indexer.scan(source: _source, client: drive);
      expect(unchanged.indexChanged, isFalse);
    });
  }

  test('已确认的物理目录仍可继承偏移，其他已保护的作品保持原样', () {
    const physical = 'disk|work|physical';
    const separate = 'disk|work|separate';
    final repair = CloudEpisodeIndexRepair(sourceId: 'disk', records: [
      _record(workKey: physical, counts: [12]),
      _record(workKey: separate, counts: [12]),
    ]);
    final next = _old(102).withEpisodeMapping(
        seasonNumber: 1,
        episodeNumber: 102,
        keepOriginal: true,
        workKey: physical);
    final other = _old(103).withEpisodeMapping(
        seasonNumber: 1,
        episodeNumber: 103,
        keepOriginal: true,
        workKey: separate);
    final result = repair.repairs([
      _manual(101, episode: 1, key: physical),
      next,
      other,
    ]);
    expect(result.keys, [next.remotePath]);
    final file = result.values.single;
    expect((file.seasonNumber, file.episodeNumber, file.workKey),
        (1, 2, physical));
    expect(file.manualEpisodeOverride, isFalse);
    expect(file.subtitleRefs.single.id, next.subtitleRefs.single.id);
  });

  test('扫描期间撤销联动，保留最新选择且不把旧映射写入新增文件', () async {
    await records.upsert(_record());
    await rules.upsert(_rule(1));
    final drive = _Drive([_old(1), _old(2)]);
    await indexer.scan(source: _source, client: drive);
    expect((await index.getBySource('disk')).last.tmdbId, 47);
    drive.items.add(_old(3));
    final interleaved = CloudMediaIndexer(
      repository: index,
      episodeMatchRuleRepository: rules,
      workTmdbRepository: records,
      seriesMatchRuleRepository: CloudSeriesMatchRuleRepository(
        storage: _DuringScan(() async {
          await rules.upsert(_rule(1, link: false, exclude: [2]));
          await index.updateMatching('disk', (file) => file.remoteId == '2-mkv',
              (_) => _old(2).copyWith(episodeLinkExcluded: true));
        }),
      ),
    );
    final scan = await interleaved.scan(source: _source, client: drive);
    final saved = await index.getBySource('disk');
    expect(saved.first.manualEpisodeOverride, isTrue);
    expect(saved[1].episodeLinkExcluded, isTrue);
    expect(saved.last.tmdbId, isNull);
    expect(
        scan.changes
            .singleWhere((change) => change.path == _old(3).remotePath)
            .after!
            .tmdbId,
        isNull);
  });

  test('合并前读取季度目录时取消扫描，不写入新文件和目录指纹', () async {
    final original = _manual(1);
    await rules.upsert(_rule(1));
    await index.replaceSource('disk', [original], {}, {}, [_folder]);
    final token = CloudScanCancellationToken();
    final scan = await CloudMediaIndexer(
      repository: index,
      episodeMatchRuleRepository: rules,
      workTmdbRepository: _CancelOnCatalogRead(token),
    ).scan(
      source: _source,
      client: _Drive([original, _old(2)]),
      cancellationToken: token,
    );
    final snapshot = await index.snapshot('disk');
    expect(scan.cancelled, isTrue);
    expect(scan.indexChanged, isFalse);
    expect(snapshot.fingerprints, isEmpty);
    expect(CloudMediaIndexRepository.sameItem(snapshot.items.single, original),
        isTrue);
  });

  test('离线补齐写入前仅联动开关发生变化，也要放弃旧计划', () async {
    await rules.upsert(_rule(1));
    await records.upsert(_record());
    final before = [_manual(1), _old(2)];
    await index.replaceSource('disk', before, {}, {}, [_folder]);
    final repair = await CloudEpisodeIndexRepair.load(
      sourceId: 'disk',
      items: before,
      ruleRepository: rules,
      workRepository: records,
    );
    final updates = repair.repairs(before);
    expect(updates.values.single.tmdbId, 47);
    await rules.upsert(_rule(1, link: false));
    expect(await repair.save(index, before, updates, isCurrent: () => true),
        isFalse);
    expect((await index.getBySource('disk')).last.tmdbId, isNull);
  });

  test('取消勾选与撤销都禁止重新继承，同时保留原分组、字幕和主动重新匹配能力', () async {
    await records.upsert(_record());
    await rules.upsert(_rule(1, exclude: [2]));
    final original = _old(2);
    await index
        .replaceSource('disk', [_manual(1), original], {}, {}, [_folder]);
    final subtitle = CloudFileEntry(
      id: 'sub-2',
      remotePath: original.remotePath.replaceFirst('.mkv', '.ass'),
      name: original.remoteName.replaceFirst('.mkv', '.ass'),
      size: 1024,
      modifiedAt: _date,
      isDirectory: false,
    );
    final drive = _Drive([_old(1), original, _old(3)], subtitles: [subtitle]);
    await indexer.scan(source: _source, client: drive);
    final first = await index.getBySource('disk');
    final excluded =
        first.singleWhere((file) => file.remoteId == original.remoteId);
    expect(excluded.episodeLinkExcluded, isTrue);
    expect(excluded.workKey, original.workKey);
    expect(excluded.tmdbId, isNull);
    expect(excluded.subtitleRefs.single.id, subtitle.id);
    expect(excluded.subtitlePaths.single, subtitle.remotePath);
    expect(first.last.tmdbId, 47);
    final restored = _old(3).copyWith(episodeLinkExcluded: true);
    await index.updateMatching(
        'disk', (file) => file.remoteId == restored.remoteId, (_) => restored);
    await rules.upsert(_rule(1, link: false, exclude: [2, 3]));
    drive.items.add(_old(4));
    await indexer.scan(source: _source, client: drive);
    final after = await index.getBySource('disk');
    expect(after.where((file) => file.tmdbId != null), hasLength(1));
    expect(after.where((file) => file.episodeLinkExcluded), hasLength(2));
    final unbound = restored.copyWith(workKey: _workKey);
    expect(
        CloudEpisodeBinding.syncWorks([unbound], {_workKey: _record()}).single,
        same(unbound));
    expect(
        CloudEpisodeBinding.linkedEpisode(unbound, _record().metadata!,
                seasonNumber: 1, episodeNumber: 3, manual: true)
            .episodeLinkExcluded,
        isFalse);
  });

  test('来源、目录、同目录的别名作品、人工保留原名及独立绑定均不能串配', () {
    final kept = _old(4).withEpisodeMapping(
        seasonNumber: null,
        episodeNumber: null,
        keepOriginal: true,
        manualEpisodeOverride: true,
        tmdbId: 47);
    final files = [
      _manual(1),
      _old(2),
      _old(3, source: 'another'),
      _old(3, directory: '$_folder/另一个目录'),
      _old(3, title: 'Kamen Rider Black'),
      kept,
      _old(5).copyWith(workKey: 'disk|work|bound-tv-47|separate'),
    ];
    final repair =
        CloudEpisodeIndexRepair(sourceId: 'disk', records: [_record()]);
    expect(repair.repairs(files).keys, [_old(2).remotePath]);
  });

  test('季集目录不完整或人工锚点偏移矛盾时不静默重排', () {
    final files = [_manual(1), _old(2), _old(3)];
    final partial = CloudEpisodeIndexRepair(
        sourceId: 'disk', records: [_record(incomplete: true)]);
    expect(partial.repairs(files), isEmpty);
    final full =
        CloudEpisodeIndexRepair(sourceId: 'disk', records: [_record()]);
    expect(full.repairs([...files, _manual(4, episode: 5)]), isEmpty);
    expect(full.repairs([...files, _old(5).copyWith(tmdbId: 88)]), isEmpty);
  });

  test('目录指纹相同时可补用晚到的离线资料，另一窗口改过锚点时整批放弃', () async {
    final drive = _Drive([_old(1), _old(2)]);
    await rules.upsert(_rule(1));
    await indexer.scan(source: _source, client: drive);
    final files = await index.getBySource('disk');
    expect(files.last.tmdbId, isNull);
    await records.upsert(_record());
    final repair =
        CloudEpisodeIndexRepair(sourceId: 'disk', records: [_record()]);
    final changes = repair.repairs(files);
    expect(changes.keys, [_old(2).remotePath]);
    final scan = await indexer.scan(source: _source, client: drive);
    expect(scan.skipped, 1);
    expect(scan.indexChanged, isTrue);
    expect((await index.getBySource('disk')).last.tmdbId, 47);
    await index.replaceSource('disk', files, {}, {}, [_folder]);
    await index.updateMatching('disk', (file) => file.manualEpisodeOverride,
        (file) => file.copyWith(episodeNumber: 9));
    expect(await repair.save(index, files, changes, isCurrent: () => true),
        isFalse);
    final latest = await index.getBySource('disk');
    expect(latest.first.episodeNumber, 9);
    expect(latest.last.tmdbId, isNull);
  });
}

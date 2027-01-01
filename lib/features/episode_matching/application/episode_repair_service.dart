import 'package:kanyingyin/modules/cloud/cloud_episode_match_rule.dart';
import 'package:kanyingyin/modules/cloud/cloud_media_index_item.dart';
import 'package:kanyingyin/modules/cloud/cloud_resource_tmdb_record.dart';
import 'package:kanyingyin/modules/cloud/cloud_work_tmdb_record.dart';
import 'package:kanyingyin/modules/local/local_media_index_item.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/repositories/cloud_episode_match_rule_repository.dart';
import 'package:kanyingyin/repositories/cloud_media_index_repository.dart';
import 'package:kanyingyin/repositories/cloud_resource_tmdb_repository.dart';
import 'package:kanyingyin/repositories/cloud_source_repository.dart';
import 'package:kanyingyin/repositories/cloud_work_tmdb_repository.dart';
import 'package:kanyingyin/repositories/local_media_index_repository.dart';
import 'package:kanyingyin/services/cloud/cloud_episode_binding.dart';
import 'package:kanyingyin/services/cloud/cloud_series_identity_resolver.dart';
import 'package:kanyingyin/services/tmdb/local_tmdb_episode_binding.dart';
import 'package:kanyingyin/services/tmdb/tmdb_episode_matcher.dart';
import 'package:kanyingyin/services/tmdb/tmdb_metadata_merge_policy.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_options.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_subject.dart';
import 'package:path/path.dart' as p;

typedef EpisodeRepairDirectory = (String source, String path);
typedef EpisodeRepairCatalogLoader = Future<TmdbMetadata> Function(
    int id, Set<int> seasons, String language);

final class EpisodeRepairMissingKey implements Exception {
  const EpisodeRepairMissingKey();
}

enum EpisodeRepairStatus { change, pending, protected, failed, unchanged }

final class EpisodeRepairInventory {
  EpisodeRepairInventory._(this._files);

  final List<_File> _files;
  int get count => _files.length;
  late final shows = <int, String>{
    for (final file in _files)
      if (file.metadata case final show?) show.id: show.title,
  };
  late final directories = <EpisodeRepairDirectory, String>{
    for (final file in _files) file.directory: file.directoryLabel,
  };
}

final class EpisodeRepairRow {
  EpisodeRepairRow._(this._file, this.status, this.reason,
      {this.decision, LocalMediaIndexItem? local, CloudMediaIndexItem? cloud})
      : _local = local,
        _cloud = cloud;

  final _File _file;
  final LocalMediaIndexItem? _local;
  final CloudMediaIndexItem? _cloud;
  final EpisodeRepairStatus status;
  final String reason;
  final TmdbEpisodeDecision? decision;
  String get name => _file.local?.name ?? _file.cloud!.remoteName;
  String get directory => _file.directoryLabel;
  String get title {
    final target = _file.metadata;
    if (target == null) return '';
    final title = '${target.title}（TMDB ${target.id}）';
    final previous = _file.local?.tmdb;
    if (status == EpisodeRepairStatus.change &&
        previous?.mediaType == TmdbMediaType.movie) {
      return '电影《${previous!.title}》 → 剧集$title';
    }
    return title;
  }

  int? get oldSeason => _file.season;
  int? get oldEpisode => _file.episode;
}

final class EpisodeRepairPreview {
  EpisodeRepairPreview._(
      List<EpisodeRepairRow> rows, this._catalogs, this._options)
      : rows = List.unmodifiable(rows);

  final List<EpisodeRepairRow> rows;
  final Map<int, TmdbMetadata> _catalogs;
  final TmdbScrapeOptions _options;
  int count(EpisodeRepairStatus status) =>
      rows.where((r) => r.status == status).length;
}

final class EpisodeRepairResult {
  const EpisodeRepairResult(this.local, this.cloud, this.skipped, this.failed);

  final int local;
  final int cloud;
  final int skipped;
  final int failed;
}

final class _File {
  _File({
    required this.directory,
    required this.directoryLabel,
    required this.metadata,
    required this.protected,
    this.local,
    this.cloud,
    this.work,
    this.resource,
    this.rule,
    this.requiresSpecialTitle = false,
  });

  final EpisodeRepairDirectory directory;
  final String directoryLabel;
  final LocalMediaIndexItem? local;
  final CloudMediaIndexItem? cloud;
  final CloudWorkTmdbRecord? work;
  final CloudResourceTmdbRecord? resource;
  final CloudEpisodeMatchRule? rule;
  final TmdbMetadata? metadata;
  final bool protected;
  final bool requiresSpecialTitle;
  int? get season => local?.seasonNumber ?? cloud?.seasonNumber;
  int? get episode => local?.episodeNumber ?? cloud?.episodeNumber;

  // 只借用已明确指定的季集，不将“保留原名”或过期的异剧规则当成样本。
  bool get canAnchor {
    if (!protected || metadata == null) return false;
    final mapping = rule;
    if (mapping != null) {
      return mapping.mode == CloudEpisodeMatchMode.mapped &&
          mapping.mediaType == TmdbMediaType.tv &&
          mapping.tmdbId == metadata!.id;
    }
    return season != null &&
        episode != null &&
        (local?.effectiveTmdbIdentity == 'tv:${metadata!.id}' ||
            cloud?.tmdbId == metadata!.id);
  }

  CloudMediaIndexItem get cloudEvidence {
    final mapping = rule;
    if (mapping == null) return cloud!;
    return cloud!.withEpisodeMapping(
      seasonNumber: mapping.seasonNumber,
      episodeNumber: mapping.episodeNumber,
      keepOriginal: false,
      manualEpisodeOverride: true,
    );
  }
}

String _ruleKey(CloudMediaIndexItem item) => cloudEpisodeMatchRuleKey(
      sourceId: item.sourceId,
      remoteId: item.remoteId,
      remotePath: item.remotePath,
    );

CloudResourceTmdbRecord? _resourceFor(
    CloudMediaIndexItem item, Map<String, CloudResourceTmdbRecord> records) {
  final direct = records[cloudResourceTmdbKey(
    sourceId: item.sourceId,
    remoteId: item.remoteId,
    remotePath: item.remotePath,
  )];
  if (direct != null || item.workRootId == null || item.workRootPath == null) {
    return direct;
  }
  return records[cloudResourceTmdbKey(
    sourceId: item.sourceId,
    remoteId: item.workRootId!,
    remotePath: item.workRootPath!,
  )];
}

/// 预览与写入分离。用已有作品身份查目录，原文件名始终来自索引快照。
final class EpisodeRepairService {
  EpisodeRepairService({
    required this.localIndex,
    required this.cloudIndex,
    required this.sources,
    required this.works,
    required this.resources,
    required this.rules,
    required this.loadCatalog,
    required this.options,
  });

  final ILocalMediaIndexRepository localIndex;
  final CloudMediaIndexRepository cloudIndex;
  final CloudSourceRepository sources;
  final CloudWorkTmdbRepository works;
  final CloudResourceTmdbRepository resources;
  final CloudEpisodeMatchRuleRepository rules;
  final EpisodeRepairCatalogLoader loadCatalog;
  final TmdbScrapeOptions Function() options;

  Future<EpisodeRepairInventory> inventory() async {
    final files = <_File>[];
    final local = localIndex.getAll();
    // 旧版可能把没有集号的单集识别成电影。只有自动匹配且无自定义资料
    // 时才让它参与标题核对，原始记录仍保留在快照中供提交前比对。
    final specialCandidates = LocalTmdbEpisodeBinding.specialCandidates(
      local.map((item) {
        if (item.tmdb?.mediaType != TmdbMediaType.movie ||
            item.tmdbMatchOrigin != TmdbMatchOrigin.automatic ||
            item.manualOverride ||
            item.titleLocked ||
            item.posterLocked ||
            item.overviewLocked ||
            !item.tmdb!.imageOverride.isEmpty) {
          return item;
        }
        return item.copyWith(
          clearTmdb: true,
          clearTmdbIdentity: true,
          scrapeStatus: TmdbScrapeStatus.none,
        );
      }),
    );
    final neighbors = <(String, String, String), Map<String, TmdbMetadata>>{};
    for (final item in local) {
      final identity = item.effectiveTmdbIdentity;
      final metadata = item.tmdb;
      if (identity == null ||
          metadata == null ||
          item.scrapeStatus != TmdbScrapeStatus.matched ||
          item.seriesName.trim().isEmpty) {
        continue;
      }
      (neighbors[LocalTmdbEpisodeBinding.scope(item)] ??= {})[identity] =
          metadata;
    }
    for (final item in local) {
      final special = specialCandidates[item.id];
      var metadata = special ?? item.tmdb;
      if (metadata == null && item.effectiveTmdbIdentity == null) {
        metadata =
            neighbors[LocalTmdbEpisodeBinding.scope(item)]?.values.singleOrNull;
      }
      if (metadata?.mediaType != TmdbMediaType.tv) {
        if (metadata != null ||
            (item.episodeNumber == null &&
                !TmdbEpisodeMatcher.isSpecial(item.episodeSourcePath))) {
          continue;
        }
        metadata = null;
      }
      if (special == null &&
          item.effectiveTmdbIdentity != null &&
          item.effectiveTmdbIdentity != 'tv:${metadata?.id}') {
        metadata = null;
      }
      files.add(_File(
        local: item,
        directory: (
          'local:${item.sourceLocation.stableId}',
          item.parentLocation.stableId
        ),
        directoryLabel: '本地 · ${item.parentPath}',
        metadata: metadata,
        protected: item.manualOverride,
        requiresSpecialTitle: special != null &&
            (item.tmdb != null ||
                !TmdbEpisodeMatcher.isSpecial(item.episodeSourcePath)),
      ));
    }

    final workMap = {for (final r in await works.getAll()) r.workKey: r};
    final byRoot = <(String, String), List<CloudWorkTmdbRecord>>{};
    for (final record in workMap.values) {
      if (record.status != CloudWorkTmdbStatus.matched ||
          record.metadata?.mediaType != TmdbMediaType.tv) {
        continue;
      }
      final root =
          CloudSeriesIdentityResolver.normalizeRemotePath(record.workRootPath);
      if (root != '/') (byRoot[(record.sourceId, root)] ??= []).add(record);
    }
    final resourceMap = {
      for (final r in await resources.getAll()) r.stableKey: r
    };
    final manual = {for (final r in await rules.getAll()) r.stableKey: r};
    for (final source in await sources.getAll()) {
      for (final item in await cloudIndex.getBySource(source.id)) {
        final parent = p.posix.dirname(
            CloudSeriesIdentityResolver.normalizeRemotePath(item.remotePath));
        final work = workMap[item.workKey];
        final resource = _resourceFor(item, resourceMap);
        final sibling = work == null &&
                resource == null &&
                item.workKey == null &&
                item.tmdbId == null &&
                item.episodeNumber == null
            ? byRoot[(source.id, parent)]?.singleOrNull
            : null;
        final byWork = work?.sourceId == source.id &&
                work?.status == CloudWorkTmdbStatus.matched
            ? work?.metadata
            : null;
        final byFile = resource?.status == CloudResourceTmdbStatus.matched
            ? resource?.toMetadata(
                matchConfidence: resource.matchConfidence ?? 1)
            : null;
        var metadata = byFile ?? byWork ?? sibling?.metadata;
        if (metadata?.mediaType != TmdbMediaType.tv) {
          if (metadata != null ||
              ![CloudMediaType.episode, CloudMediaType.special]
                      .contains(item.mediaType) &&
                  !TmdbEpisodeMatcher.isSpecial(item.remotePath)) {
            continue;
          }
          metadata = null;
        }
        // 电影与电视剧的数字 ID 可能重号，不用文件索引中孤立的数字猜作品类型。
        if (byFile != null &&
                byWork != null &&
                (byFile.mediaType != byWork.mediaType ||
                    byFile.id != byWork.id) ||
            item.tmdbId != null && item.tmdbId != metadata?.id) {
          metadata = null;
        }
        final rule = manual[_ruleKey(item)];
        files.add(_File(
          cloud: item,
          directory: ('cloud:${source.id}', parent),
          directoryLabel: '${source.name} · $parent',
          metadata: metadata,
          work: byWork == null ? sibling : work,
          resource: byFile == null ? null : resource,
          rule: rule,
          requiresSpecialTitle:
              (sibling != null || item.mediaType == CloudMediaType.movie) &&
                  item.episodeNumber == null &&
                  !TmdbEpisodeMatcher.isSpecial(item.remotePath),
          protected: item.manualEpisodeOverride || rule != null,
        ));
      }
    }
    return EpisodeRepairInventory._(files);
  }

  Future<EpisodeRepairPreview?> preview(
    EpisodeRepairInventory inventory, {
    int? tmdbId,
    EpisodeRepairDirectory? directory,
    bool Function()? cancelled,
    void Function(int completed, int total)? progress,
  }) async {
    final settings = options();
    final rows = <EpisodeRepairRow>[];
    final catalogs = <int, TmdbMetadata>{};
    final groups = <int, List<_File>>{};
    final anchors = <int, List<_File>>{};
    for (final file in inventory._files) {
      final id = file.metadata?.id;
      if (tmdbId != null && id != tmdbId ||
          directory != null && directory != file.directory) {
        continue;
      }
      if (file.protected) {
        rows.add(
            EpisodeRepairRow._(file, EpisodeRepairStatus.protected, '保留人工选择'));
        if (id != null && file.canAnchor) (anchors[id] ??= []).add(file);
      } else if (id == null || id <= 0) {
        rows.add(EpisodeRepairRow._(
            file, EpisodeRepairStatus.pending, '请先确认所属的 TMDB 剧集'));
      } else {
        (groups[id] ??= []).add(file);
      }
    }
    var completed = 0;
    progress?.call(0, groups.length);
    for (final group in groups.entries) {
      if (cancelled?.call() == true) return null;
      final files = group.value;
      try {
        final catalog = await loadCatalog(
            group.key,
            {
              for (final file in files)
                if (file.season case final int s) s,
            },
            settings.language);
        if (cancelled?.call() == true) return null;
        if (catalog.mediaType != TmdbMediaType.tv ||
            catalog.id != group.key ||
            catalog.seasons.isEmpty ||
            catalog.seasons.any(
                (s) => s.needsRetry || s.episodeCount != s.episodes.length)) {
          throw const FormatException('季度资料不完整');
        }
        catalogs[group.key] = catalog;
        final batch =
            _resolve([...files, ...?anchors[group.key]], catalog, settings);
        rows.addAll(batch);
      } on EpisodeRepairMissingKey {
        rethrow;
      } on Object {
        for (final file in files) {
          rows.add(EpisodeRepairRow._(
              file, EpisodeRepairStatus.failed, '未取到完整季集资料，请重试'));
        }
      }
      progress?.call(++completed, groups.length);
    }
    if (cancelled?.call() == true) return null;
    rows.sort((a, b) => a.status.index.compareTo(b.status.index));
    return EpisodeRepairPreview._(rows, catalogs, settings);
  }

  List<EpisodeRepairRow> _resolve(
      List<_File> files, TmdbMetadata catalog, TmdbScrapeOptions settings) {
    final rows = <EpisodeRepairRow>[];
    final decisions = <String, TmdbEpisodeDecision>{};
    final local = const LocalTmdbEpisodeBinding().apply(
      files
          .map((f) => f.requiresSpecialTitle
              ? f.local?.copyWith(clearTmdb: true, clearTmdbIdentity: true)
              : f.local)
          .nonNulls,
      catalog,
      decisions: decisions,
      options: settings,
    );
    final mergedCatalogs = Map<TmdbMetadata, TmdbMetadata>.identity();
    final inheritedCatalogs = Map<TmdbMetadata, TmdbMetadata>.identity();
    final cloudGroups = <String, List<_File>>{};
    for (final file in files) {
      final item = file.local;
      if (item == null) {
        (cloudGroups[file.cloud!.sourceId] ??= []).add(file);
        continue;
      }
      if (file.protected) continue;
      final next = local[item.id];
      final original = file.requiresSpecialTitle ? null : item.tmdb;
      // 只补全本剧目录，作品上的自定义标题、海报等字段原样保留。
      final merged = next?.tmdb;
      TmdbMetadata? metadata;
      if (merged != null) {
        if (original == null) {
          // 详情接口只返回资料，匹配可信度来自已确认的同剧记录。
          final confidence = file.metadata!.matchConfidence;
          metadata = inheritedCatalogs.putIfAbsent(
              merged, () => merged.copyWith(matchConfidence: confidence));
        } else {
          metadata = mergedCatalogs.putIfAbsent(
              merged,
              () => original.copyWith(
                    seasons: merged.seasons,
                    episodeGroups: merged.episodeGroups,
                  ));
        }
      }
      rows.add(_row(file, decisions[item.id], settings,
          local: next?.copyWith(
              tmdb: metadata,
              tmdbMatchOrigin: original == null
                  ? TmdbMatchOrigin.automatic
                  : item.tmdbMatchOrigin)));
    }
    for (final batch in cloudGroups.values) {
      final matches = <String, TmdbEpisodeDecision>{};
      final items = CloudEpisodeBinding.bind(
          batch.map((f) => f.cloudEvidence), catalog,
          options: settings, decisions: matches);
      for (var i = 0; i < items.length; i++) {
        if (batch[i].protected) continue;
        final next = items[i];
        rows.add(_row(batch[i], matches[next.remotePath], settings,
            cloud: next.copyWith(
              tmdbId: catalog.id,
              tmdbTitle: next.tmdbTitle ?? catalog.title,
            )));
      }
    }
    return rows;
  }

  EpisodeRepairRow _row(
      _File file, TmdbEpisodeDecision? decision, TmdbScrapeOptions settings,
      {LocalMediaIndexItem? local, CloudMediaIndexItem? cloud}) {
    if (decision == null ||
        !decision.matched ||
        decision.episode == null ||
        local == null && cloud == null) {
      return EpisodeRepairRow._(
          file, EpisodeRepairStatus.pending, decision?.reason ?? '已有作品与所选剧集冲突');
    }
    if (file.requiresSpecialTitle &&
        !(decision.matchedByTitle && decision.seasonNumber == 0)) {
      return EpisodeRepairRow._(
          file, EpisodeRepairStatus.pending, '未找到唯一匹配的特别篇标题');
    }
    final previous =
        file.local?.tmdb ?? (file.cloud == null ? null : file.metadata);
    final oldEpisode = previous?.seasons
        .where((s) => s.seasonNumber == decision.seasonNumber)
        .firstOrNull
        ?.episodes
        .where((e) => e.episodeNumber == decision.episodeNumber)
        .firstOrNull;
    final changed = file.season != decision.seasonNumber ||
        file.episode != decision.episodeNumber ||
        oldEpisode == null ||
        oldEpisode.id != decision.episode!.id ||
        settings.scrapeEpisodeNames &&
            decision.episode!.name.isNotEmpty &&
            oldEpisode.name != decision.episode!.name ||
        (oldEpisode.overview ?? '').isEmpty &&
            (decision.episode!.overview ?? '').isNotEmpty ||
        file.local?.episodeMatchPending == true ||
        file.cloud?.episodeMatchPending == true ||
        cloud != null &&
            (file.cloud?.tmdbId != cloud.tmdbId ||
                file.cloud?.displayName != cloud.displayName ||
                file.cloud?.mediaType != cloud.mediaType);
    return EpisodeRepairRow._(
        file,
        changed ? EpisodeRepairStatus.change : EpisodeRepairStatus.unchanged,
        decision.reason,
        decision: decision,
        local: changed ? local : null,
        cloud: changed ? cloud : null);
  }

  Future<EpisodeRepairResult> apply(EpisodeRepairPreview preview) async {
    final originals = <String, LocalMediaIndexItem>{};
    final updates = <String, LocalMediaIndexItem>{};
    final batches = <String, Map<String, EpisodeRepairRow>>{};
    for (final row in preview.rows) {
      if (row._local case final item?) {
        originals[item.id] = row._file.local!;
        updates[item.id] = item;
      }
      if (row._cloud case final item?) {
        (batches[item.sourceId] ??= {})[_ruleKey(item)] = row;
      }
    }
    var local = 0, cloud = 0, failed = 0;
    try {
      local =
          await localIndex.patchUnchangedItems(updates, originals: originals);
    } on Object {
      failed += updates.length;
    }
    for (final batch in batches.entries) {
      try {
        cloud += await _applyCloud(batch.key, batch.value, preview);
      } on Object {
        failed += batch.value.length;
      }
    }
    final skipped =
        preview.count(EpisodeRepairStatus.change) - local - cloud - failed;
    return EpisodeRepairResult(local, cloud, skipped, failed);
  }

  Future<int> _applyCloud(String source, Map<String, EpisodeRepairRow> batch,
      EpisodeRepairPreview preview) async {
    if (!(await sources.getAll()).any((s) => s.id == source)) return 0;
    final protectedKeys = {
      for (final r in await rules.getBySource(source)) r.stableKey
    };
    final current = await cloudIndex.getBySource(source);
    final currentWorks = {
      for (final record in await works.getBySource(source))
        record.workKey: record
    };
    final currentResources = {
      for (final record in await resources.getBySource(source))
        record.stableKey: record
    };
    final workChecks = <String, bool>{};
    final resourceChecks = <String, bool>{};
    final eligible = <String, EpisodeRepairRow>{};
    for (final item in current) {
      final key = _ruleKey(item);
      final row = batch[key];
      if (row == null ||
          protectedKeys.contains(key) ||
          !_sameFile(item, row._file.cloud!)) {
        continue;
      }
      final expectedWork = row._file.work;
      final actualWork = currentWorks[expectedWork?.workKey ?? item.workKey];
      if (expectedWork != null
          ? !workChecks.putIfAbsent(
              expectedWork.workKey, () => actualWork == expectedWork)
          : actualWork?.status == CloudWorkTmdbStatus.matched) {
        continue;
      }
      final expectedResource = row._file.resource;
      final actualResource = _resourceFor(item, currentResources);
      if (expectedResource != null
          ? actualResource?.stableKey != expectedResource.stableKey ||
              !resourceChecks.putIfAbsent(expectedResource.stableKey,
                  () => actualResource == expectedResource)
          : actualResource?.status == CloudResourceTmdbStatus.matched) {
        continue;
      }
      eligible[key] = row;
    }
    if (eligible.isEmpty) return 0;
    final workOriginals = <String, CloudWorkTmdbRecord>{};
    final resourceOriginals = <String, CloudResourceTmdbRecord>{};
    for (final row in eligible.values) {
      if (row._file.work case final work?) workOriginals[work.workKey] = work;
      if (row._file.resource case final resource?) {
        resourceOriginals[resource.stableKey] = resource;
      }
    }
    TmdbMetadata merge(TmdbMetadata previous) {
      final enriched = const TmdbMetadataMergePolicy().merge(
        existing: previous,
        fetched: preview._catalogs[previous.id]!,
        options: preview._options,
        matchConfidence: previous.matchConfidence,
      );
      return previous.copyWith(
          seasons: enriched.seasons, episodeGroups: enriched.episodeGroups);
    }

    // 季集资料与索引分库存储。先条件补齐目录，失败时可再次预览并继续补索引。
    final workConflicts = await works.patchRecords({
      for (final work in workOriginals.values)
        work.workKey: work.withMetadata(merge(work.metadata!)),
    }, originals: workOriginals, skipConflicts: true);
    final resourceUpdates = <String, CloudResourceTmdbRecord>{};
    for (final resource in resourceOriginals.values) {
      final merged = merge(
          resource.toMetadata(matchConfidence: resource.matchConfidence ?? 1)!);
      resourceUpdates[resource.stableKey] = resource.withImageOverride(
          resource.imageOverride,
          seasons: merged.seasons,
          episodeGroups: merged.episodeGroups);
    }
    final resourceConflicts = await resources.patchRecords(resourceUpdates,
        originals: resourceOriginals, skipConflicts: true);
    final manual = {
      for (final r in await rules.getBySource(source)) r.stableKey
    };
    return cloudIndex.updateMatching(source, (item) {
      final key = _ruleKey(item);
      final row = eligible[key];
      return row != null &&
          !manual.contains(key) &&
          !workConflicts.contains(row._file.work?.workKey) &&
          !resourceConflicts.contains(row._file.resource?.stableKey) &&
          _sameFile(item, row._file.cloud!);
    }, (item) {
      final row = eligible[_ruleKey(item)]!;
      final next = row._cloud!;
      final work = item.workKey == null ? row._file.work : null;
      return item
          .withEpisodeMapping(
            workKey: work?.workKey,
            workRootId: work?.workRootId,
            workRootPath: work?.workRootPath,
            seasonNumber: next.seasonNumber,
            episodeNumber: next.episodeNumber,
            absoluteEpisodeNumber: item.absoluteEpisodeNumber,
            tmdbId: next.tmdbId,
            keepOriginal: false,
          )
          .copyWith(
              displayName: next.displayName,
              tmdbTitle: next.tmdbTitle,
              seriesName: work?.metadata?.title);
    });
  }

  bool _sameFile(CloudMediaIndexItem item, CloudMediaIndexItem original) =>
      !item.manualEpisodeOverride &&
      item.workKey == original.workKey &&
      item.workRootId == original.workRootId &&
      item.workRootPath == original.workRootPath &&
      item.remotePath == original.remotePath &&
      item.remoteName == original.remoteName &&
      item.tmdbId == original.tmdbId &&
      item.tmdbTitle == original.tmdbTitle &&
      item.size == original.size &&
      item.modifiedAt == original.modifiedAt &&
      item.seriesName == original.seriesName &&
      item.displayName == original.displayName &&
      item.mediaType == original.mediaType &&
      item.seasonNumber == original.seasonNumber &&
      item.episodeNumber == original.episodeNumber &&
      item.episodeMatchPending == original.episodeMatchPending &&
      item.absoluteEpisodeNumber == original.absoluteEpisodeNumber;
}

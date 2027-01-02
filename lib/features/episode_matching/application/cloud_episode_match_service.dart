import 'package:kanyingyin/features/episode_matching/domain/episode_link_plan.dart';
import 'package:kanyingyin/features/episode_matching/domain/manual_episode_match.dart';
import 'package:kanyingyin/features/episode_matching/domain/manual_episode_pre_matcher.dart';
import 'package:kanyingyin/modules/cloud/cloud_episode_match_rule.dart';
import 'package:kanyingyin/modules/cloud/cloud_media_index_item.dart';
import 'package:kanyingyin/modules/cloud/cloud_media_tree.dart';
import 'package:kanyingyin/modules/cloud/cloud_work_tmdb_record.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/repositories/cloud_episode_match_rule_repository.dart';
import 'package:kanyingyin/repositories/cloud_media_index_repository.dart';
import 'package:kanyingyin/repositories/cloud_work_tmdb_repository.dart';
import 'package:kanyingyin/services/cloud/cloud_episode_binding.dart';
import 'package:kanyingyin/services/cloud/cloud_episode_index_repair.dart';
import 'package:kanyingyin/services/cloud/cloud_series_identity_resolver.dart';
import 'package:kanyingyin/services/cloud/cloud_work_selection.dart';
import 'package:kanyingyin/services/numbered_episode_name.dart';
import 'package:kanyingyin/services/tmdb/tmdb_episode_title_resolver.dart';
import 'package:kanyingyin/services/tmdb/tmdb_metadata_merge_policy.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_subject.dart';
import 'package:path/path.dart' as p;

part 'cloud_episode_link_transaction.dart';

final class CloudEpisodeMatchSaveOutcome {
  const CloudEpisodeMatchSaveOutcome({
    required this.rulesSaved,
    required this.indexSynced,
    this.workSynced = true,
    this.workPersisted = false,
    this.undoAutomatic,
  });

  final bool rulesSaved;
  final bool indexSynced;
  final bool workSynced;
  final bool workPersisted;
  final Future<void> Function()? undoAutomatic;
}

String _ruleKey(CloudMediaIndexItem item) => cloudEpisodeMatchRuleKey(
      sourceId: item.sourceId,
      remoteId: item.remoteId,
      remotePath: item.remotePath,
    );

/// 对话框打开时的文件与规则。确认仅针对本次选中的文件和当时看到的作品。
final class CloudEpisodeMatchSnapshot {
  CloudEpisodeMatchSnapshot._(
    this.sourceId,
    this.items,
    this._byId,
    this._rules,
    this._initialIds,
    this._includeSiblings,
  );

  final String sourceId;
  final List<ManualEpisodeMatchItem> items;
  final Map<String, CloudMediaIndexItem> _byId;
  final Map<String, CloudEpisodeMatchRule> _rules;
  final Set<String> _initialIds;
  final bool _includeSiblings;

  List<String> workChanges(
    TmdbMetadata metadata,
    List<ManualEpisodeAssignment> assignments,
  ) {
    final changes = <String>[];
    for (final assignment in assignments) {
      final item = _byId[assignment.resourceId];
      if (item == null) throw StateError('文件已变化，请重新打开剧集匹配');
      final rule = _rules[_ruleKey(item)];
      final old = <String>{};
      if (item.tmdbId != null &&
          !CloudEpisodeBinding.sameWork(item, metadata)) {
        final type = item.mediaType == CloudMediaType.movie ? '电影' : '剧集';
        old.add('$type ${item.tmdbId}');
      }
      if (rule != null &&
          (rule.mediaType != metadata.mediaType ||
              rule.tmdbId != metadata.id)) {
        final type = rule.mediaType == TmdbMediaType.movie ? '电影' : '剧集';
        old.add('$type ${rule.tmdbId}');
      }
      if (old.isNotEmpty) {
        changes.add('${item.remotePath}（原 TMDB ${old.join('、')}）');
      }
    }
    return changes;
  }
}

final class CloudEpisodeMatchService {
  CloudEpisodeMatchService({
    required CloudEpisodeMatchRuleRepository ruleRepository,
    required CloudMediaIndexRepository indexRepository,
    ManualEpisodePreMatcher preMatcher = const ManualEpisodePreMatcher(),
    DateTime Function()? now,
  })  : _ruleRepository = ruleRepository,
        _indexRepository = indexRepository,
        _preMatcher = preMatcher,
        _now = now ?? DateTime.now;

  final CloudEpisodeMatchRuleRepository _ruleRepository;
  CloudEpisodeMatchRuleRepository get ruleRepository => _ruleRepository;
  final CloudMediaIndexRepository _indexRepository;
  final ManualEpisodePreMatcher _preMatcher;
  final DateTime Function() _now;

  /// 旧版未记录是否手动指定过同一个集号，迁移前需再按文件身份核对一次。
  Future<void> applySavedAssignments(
      String sourceId, Map<String, CloudMediaIndexItem> byPath) async {
    for (final rule in await _ruleRepository.getBySource(sourceId)) {
      final item = byPath[rule.remotePath];
      if (item == null ||
          _ruleKey(item) != rule.stableKey ||
          rule.mediaType != TmdbMediaType.tv ||
          (item.tmdbId != null &&
              (item.tmdbId != rule.tmdbId ||
                  item.mediaType == CloudMediaType.movie))) {
        continue;
      }
      byPath[rule.remotePath] = item.withEpisodeMapping(
        workKey: rule.workKey,
        seasonNumber: rule.seasonNumber,
        episodeNumber: rule.episodeNumber,
        keepOriginal: rule.mode == CloudEpisodeMatchMode.keepOriginal,
        tmdbId: rule.tmdbId,
        manualEpisodeOverride: true,
      );
    }
  }

  Future<List<ManualEpisodeMatchItem>> loadMatchItems({
    required String sourceId,
    required Iterable<String> resourceIds,
    required String expectedSeriesName,
    int? selectedSeasonNumber,
  }) async =>
      (await loadSnapshot(
        sourceId: sourceId,
        resourceIds: resourceIds,
        expectedSeriesName: expectedSeriesName,
        selectedSeasonNumber: selectedSeasonNumber,
      ))
          .items;

  Future<CloudEpisodeMatchSnapshot> loadSnapshot({
    required String sourceId,
    required Iterable<String> resourceIds,
    required String expectedSeriesName,
    int? selectedSeasonNumber,
    bool includeSiblings = false,
  }) async {
    final requestedIds = resourceIds.toList(growable: false);
    final requested = requestedIds.toSet();
    final indexed = await _indexRepository.getBySource(sourceId);
    final directories = {
      if (includeSiblings)
        for (final item in indexed)
          if (requested.contains(item.remoteId))
            p.posix.dirname(item.remotePath),
    };
    final expanded = includeSiblings
        ? const EpisodeLinkPlanner().relatedIds(
            items: indexed
                .where((item) =>
                    directories.contains(p.posix.dirname(item.remotePath)))
                .map(CloudEpisodeIndexRepair.matchItem),
            selectedIds: requested,
          )
        : requested;
    final indexedByRemoteId = <String, CloudMediaIndexItem>{};
    for (final item in indexed) {
      if (!expanded.contains(item.remoteId)) continue;
      if (indexedByRemoteId.containsKey(item.remoteId)) {
        throw StateError('存在重复的网盘文件标识，请重新扫描后再匹配');
      }
      indexedByRemoteId[item.remoteId] = item;
    }
    final keys = indexedByRemoteId.values.map(_ruleKey).toSet();
    final rulesByKey = <String, CloudEpisodeMatchRule>{
      for (final rule in await _ruleRepository.getBySource(sourceId))
        if (keys.contains(rule.stableKey)) rule.stableKey: rule,
    };
    final result = <ManualEpisodeMatchItem>[];
    for (final resourceId in [
      ...requestedIds,
      ...expanded.where((id) => !requested.contains(id)),
    ]) {
      final item = indexedByRemoteId[resourceId];
      if (item == null) throw StateError('网盘索引中不存在资源：$resourceId');
      final parentPath = p.posix.dirname(item.remotePath);
      final rule = rulesByKey[_ruleKey(item)];
      final series = item.workKey ??
          CloudSeriesIdentityResolver.normalizeSeriesName(item.seriesName);
      final pattern =
          CloudSeriesIdentityResolver.numberingPattern(item.remotePath);
      final automatic = _preMatcher.match(
        originalName: item.remoteName,
        parentName: p.posix.basename(parentPath),
        grandParentName: p.posix.basename(p.posix.dirname(parentPath)),
        expectedSeriesName: expectedSeriesName,
        selectedSeasonNumber: selectedSeasonNumber,
      );
      result.add(
        ManualEpisodeMatchItem(
          resourceId: item.remoteId,
          sourceId: item.sourceId,
          originalName: item.remoteName,
          originalPath: item.remotePath,
          seriesKey: series.isEmpty ? null : '$sourceId|$series|$pattern',
          tmdbId: item.tmdbId,
          parentName: p.posix.basename(parentPath),
          existingSeasonNumber: item.seasonNumber,
          existingEpisodeNumber: item.episodeNumber,
          absoluteEpisodeNumber: item.absoluteEpisodeNumber,
          automaticSeasonNumber: item.absoluteEpisodeNumber != null
              ? item.seasonNumber
              : automatic?.seasonNumber,
          automaticEpisodeNumber: item.absoluteEpisodeNumber != null
              ? item.episodeNumber
              : automatic?.episodeNumber,
          manualOverride: item.manualEpisodeOverride ||
              item.hasIndependentBinding ||
              item.episodeLinkExcluded ||
              rule != null ||
              (item.tmdbId != null && item.mediaType == CloudMediaType.movie),
        ),
      );
    }
    return CloudEpisodeMatchSnapshot._(
      sourceId,
      List.unmodifiable(result),
      indexedByRemoteId,
      rulesByKey,
      requested,
      includeSiblings,
    );
  }

  Future<CloudEpisodeMatchSaveOutcome> save({
    required String sourceId,
    required Iterable<String> resourceIds,
    required List<ManualEpisodeAssignment> assignments,
    required TmdbMetadata metadata,
    required int selectedSeasonNumber,
    CloudEpisodeMatchSnapshot? snapshot,
    bool confirmWorkChange = false,
    Set<String> automaticIds = const {},
    Set<String> excludedIds = const {},
    bool onlyCurrent = false,
    CloudWorkTmdbRepository? workRepository,
  }) async {
    if (metadata.mediaType != TmdbMediaType.tv) {
      throw StateError('剧集匹配只支持 TMDB 电视剧');
    }
    final season = metadata.seasons
        .where((item) => item.seasonNumber == selectedSeasonNumber)
        .firstOrNull;
    if (season == null || season.episodes.isEmpty) {
      throw StateError('当前季度没有可匹配的 TMDB 剧集');
    }

    if (assignments.isEmpty) throw StateError('请先选择需要匹配的文件');
    final requestedIds = resourceIds.toList(growable: false);
    final original = snapshot ??
        await loadSnapshot(
          sourceId: sourceId,
          resourceIds: requestedIds,
          expectedSeriesName: metadata.title,
          selectedSeasonNumber: selectedSeasonNumber,
          includeSiblings: automaticIds.isNotEmpty || excludedIds.isNotEmpty,
        );
    if (original.sourceId != sourceId) throw StateError('网盘来源已变化，请重新打开剧集匹配');
    final indexedByRemoteId = original._byId;
    final requested = requestedIds.toSet();
    if (requested.isEmpty ||
        requested.length != requestedIds.length ||
        !requested.every(indexedByRemoteId.containsKey) ||
        original._includeSiblings &&
            !requested.containsAll(original._initialIds)) {
      throw StateError('所选文件重复或已变化，请重新打开剧集匹配');
    }
    final errors = validateManualEpisodeAssignments(
      items: original.items
          .where((item) =>
              original._includeSiblings || requested.contains(item.resourceId))
          .toList(growable: false),
      assignments: assignments,
      selectedSeasonNumber: selectedSeasonNumber,
      validEpisodeNumbers:
          season.episodes.map((item) => item.episodeNumber).toSet(),
    );
    if (errors.isNotEmpty) throw StateError(errors.join('\n'));
    final changesWork = original.workChanges(metadata, assignments).isNotEmpty;
    if (changesWork && (snapshot == null || !confirmWorkChange)) {
      throw StateError('请先确认更换所选文件的 TMDB 作品');
    }

    final linked = original._includeSiblings ||
        onlyCurrent ||
        automaticIds.isNotEmpty ||
        excludedIds.isNotEmpty;
    if (linked || assignments.length > 1) {
      return _saveLinked(
        original: original,
        assignments: assignments,
        metadata: metadata,
        automaticIds: automaticIds,
        excludedIds: excludedIds,
        onlyCurrent: onlyCurrent,
        workRepository: linked ? workRepository : null,
      );
    }

    final assignmentsById = <String, ManualEpisodeAssignment>{
      for (final assignment in assignments) assignment.resourceId: assignment,
    };
    final selection = CloudWorkSelection(
      assignmentsById.keys.map((id) => indexedByRemoteId[id]!),
    );
    final targetKeys = <String>{};
    final replacements = <CloudEpisodeMatchRule>[];
    for (final assignment in assignments) {
      final item = indexedByRemoteId[assignment.resourceId]!;
      targetKeys.add(_ruleKey(item));
      final replacement = _buildRule(
        item: item,
        assignment: assignment,
        metadata: metadata,
      );
      if (replacement != null) replacements.add(replacement);
    }
    var rulesSaved = false;
    try {
      final updatedCount = await _indexRepository.updateMatchingBatch(
        sourceId,
        selection.contains,
        (items) {
          selection.verify(items);
          final mapped = CloudEpisodeBinding.bind(
            items.map((item) => _applyAssignment(
                  item: item,
                  assignment: assignmentsById[item.remoteId]!,
                  metadata: metadata,
                )),
            metadata,
          );
          return [
            for (final item in mapped)
              CloudEpisodeBinding.withMetadata(item, metadata, null),
          ];
        },
        beforeWrite: () async {
          await _ruleRepository.replaceItems(
            targetKeys: targetKeys,
            replacements: replacements,
            expectedRules: original._rules,
          );
          rulesSaved = true;
        },
      );
      if (updatedCount == 0) throw StateError('文件已移除，请重新打开剧集匹配');
      return const CloudEpisodeMatchSaveOutcome(
          rulesSaved: true, indexSynced: true);
    } on Object {
      if (!rulesSaved) rethrow;
      if (changesWork) {
        // 旧索引仍指向另一部作品时，重扫无法安全应用新规则。回滚本次改绑，
        // 若已有更新的人工选择，则由条件写入保护它。
        await _ruleRepository.replaceItems(
          targetKeys: targetKeys,
          replacements: original._rules.values
              .where((rule) => targetKeys.contains(rule.stableKey)),
          expectedRules: {
            for (final rule in replacements)
              rule.stableKey: CloudEpisodeMatchRule.fromJson(rule.toJson()),
          },
        );
        throw StateError('索引保存失败，已保留原作品和匹配规则，请重试');
      }
      return const CloudEpisodeMatchSaveOutcome(
        rulesSaved: true,
        indexSynced: false,
      );
    }
  }

  CloudEpisodeMatchRule? _buildRule({
    required CloudMediaIndexItem item,
    required ManualEpisodeAssignment assignment,
    required TmdbMetadata metadata,
  }) {
    switch (assignment.mode) {
      case ManualEpisodeAssignmentMode.mapped:
        return CloudEpisodeMatchRule.mapped(
          sourceId: item.sourceId,
          remoteId: item.remoteId,
          remotePath: item.remotePath,
          tmdbId: metadata.id,
          seasonNumber: assignment.seasonNumber!,
          episodeNumber: assignment.episodeNumber!,
          updatedAt: _now(),
        );
      case ManualEpisodeAssignmentMode.keepOriginal:
        return CloudEpisodeMatchRule.keepOriginal(
          sourceId: item.sourceId,
          remoteId: item.remoteId,
          remotePath: item.remotePath,
          tmdbId: metadata.id,
          updatedAt: _now(),
        );
      case ManualEpisodeAssignmentMode.restoreAutomatic:
        return null;
    }
  }

  CloudMediaIndexItem _applyAssignment({
    required CloudMediaIndexItem item,
    required ManualEpisodeAssignment assignment,
    required TmdbMetadata metadata,
  }) {
    final enriched =
        item.tmdbId != null && !CloudEpisodeBinding.sameWork(item, metadata)
            ? item.copyWith(seriesName: metadata.title)
            : item;
    switch (assignment.mode) {
      case ManualEpisodeAssignmentMode.mapped:
        return _withEpisodeTitle(
          enriched.withEpisodeMapping(
            seasonNumber: assignment.seasonNumber,
            episodeNumber: assignment.episodeNumber,
            keepOriginal: false,
            tmdbId: metadata.id,
            manualEpisodeOverride: true,
          ),
          metadata,
        );
      case ManualEpisodeAssignmentMode.keepOriginal:
        return enriched.withEpisodeMapping(
          seasonNumber: null,
          episodeNumber: null,
          keepOriginal: true,
          tmdbId: metadata.id,
          manualEpisodeOverride: true,
        );
      case ManualEpisodeAssignmentMode.restoreAutomatic:
        final absolute = CloudWorkIdentity.hasAbsoluteNumbers(enriched.workKey)
            ? NumberedEpisodeName.parse(enriched.remoteName)?.seriesEpisode
            : null;
        final parentPath = p.posix.dirname(enriched.remotePath);
        final automatic = _preMatcher.match(
          originalName: enriched.remoteName,
          parentName: p.posix.basename(parentPath),
          grandParentName: p.posix.basename(p.posix.dirname(parentPath)),
          expectedSeriesName: enriched.seriesName,
        );
        return enriched.withEpisodeMapping(
          seasonNumber: automatic?.seasonNumber,
          episodeNumber: absolute ?? automatic?.episodeNumber,
          absoluteEpisodeNumber: absolute,
          keepOriginal: true,
          tmdbId: metadata.id,
        );
    }
  }

  CloudMediaIndexItem _withEpisodeTitle(
    CloudMediaIndexItem item,
    TmdbMetadata metadata,
  ) {
    final seasonNumber = item.seasonNumber;
    final episodeNumber = item.episodeNumber;
    if (seasonNumber == null || episodeNumber == null) return item;
    String? episodeName;
    for (final season in metadata.seasons) {
      if (season.seasonNumber != seasonNumber) continue;
      for (final episode in season.episodes) {
        if (episode.episodeNumber == episodeNumber) {
          episodeName = episode.name;
          break;
        }
      }
      break;
    }
    final displayName = const TmdbEpisodeTitleResolver().resolveWithExtension(
      seriesTitle: metadata.title,
      seasonNumber: seasonNumber,
      episodeNumber: episodeNumber,
      episodeName: episodeName,
      originalFileName: item.remoteName,
    );
    return item.copyWith(displayName: displayName);
  }
}

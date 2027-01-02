import 'package:kanyingyin/features/episode_matching/domain/episode_link_plan.dart';
import 'package:kanyingyin/features/episode_matching/domain/manual_episode_match.dart';
import 'package:kanyingyin/modules/cloud/cloud_episode_match_rule.dart';
import 'package:kanyingyin/modules/cloud/cloud_media_index_item.dart';
import 'package:kanyingyin/modules/cloud/cloud_media_tree.dart';
import 'package:kanyingyin/modules/cloud/cloud_work_tmdb_record.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/repositories/cloud_episode_match_rule_repository.dart';
import 'package:kanyingyin/repositories/cloud_media_index_repository.dart';
import 'package:kanyingyin/repositories/cloud_work_tmdb_repository.dart';
import 'package:kanyingyin/services/cloud/cloud_episode_binding.dart';
import 'package:kanyingyin/services/cloud/cloud_numbered_episodes.dart';
import 'package:path/path.dart' as p;

/// 加载旧缓存与重新扫描共用。只读取本来源的持久化规则和已缓存的实际季度目录。
final class CloudEpisodeIndexRepair {
  CloudEpisodeIndexRepair({
    required this.sourceId,
    Iterable<CloudEpisodeMatchRule> rules = const [],
    Iterable<CloudWorkTmdbRecord> records = const [],
    CloudEpisodeMatchRuleRepository? ruleRepository,
  })  : _ruleRepository = ruleRepository,
        _rules = {
          for (final rule in rules)
            if (rule.sourceId == sourceId) rule.stableKey: rule,
        },
        _records = {
          for (final record in records)
            if (record.sourceId == sourceId) record.workKey: record,
        };

  final String sourceId;
  final CloudEpisodeMatchRuleRepository? _ruleRepository;
  final Map<String, CloudEpisodeMatchRule> _rules;
  final Map<String, CloudWorkTmdbRecord> _records;
  late final _excluded = {
    for (final rule in _rules.values) ...rule.excludedSiblingKeys,
  };

  static Future<CloudEpisodeIndexRepair> load({
    required String sourceId,
    required Iterable<CloudMediaIndexItem> items,
    CloudEpisodeMatchRuleRepository? ruleRepository,
    CloudWorkTmdbRepository? workRepository,
  }) async {
    if (!items.any((item) => !item.hasSavedMatch)) {
      return CloudEpisodeIndexRepair(sourceId: sourceId);
    }
    final rules = await ruleRepository?.getBySource(sourceId) ?? const [];
    final hasAnchor = rules.isNotEmpty ||
        items.any((item) => item.manualEpisodeOverride && item.tmdbId != null);
    return CloudEpisodeIndexRepair(
      sourceId: sourceId,
      ruleRepository: ruleRepository,
      rules: rules,
      records: hasAnchor
          ? await workRepository?.getBySource(sourceId) ?? const []
          : const [],
    );
  }

  static ManualEpisodeMatchItem matchItem(
    CloudMediaIndexItem item, {
    String? resourceId,
  }) =>
      ManualEpisodeMatchItem(
        resourceId: resourceId ?? item.remoteId,
        sourceId: item.sourceId,
        originalName: item.remoteName,
        originalPath: item.remotePath,
        seriesKey: item.workKey ?? item.seriesName,
        tmdbId: item.tmdbId,
        existingSeasonNumber: item.seasonNumber,
        existingEpisodeNumber: item.episodeNumber,
        absoluteEpisodeNumber: item.absoluteEpisodeNumber,
        manualOverride: item.manualEpisodeOverride ||
            item.episodeLinkExcluded ||
            item.hasIndependentBinding ||
            (item.tmdbId != null && item.mediaType == CloudMediaType.movie),
      );

  static String _key(CloudMediaIndexItem item) => cloudEpisodeMatchRuleKey(
        sourceId: item.sourceId,
        remoteId: item.remoteId,
        remotePath: item.remotePath,
      );

  /// 即使索引尚未保存排除标记，重扫也要保留该文件原来的作品归属。
  bool isExcluded(CloudMediaIndexItem item) =>
      item.episodeLinkExcluded ||
      _excluded.isNotEmpty &&
          _excluded.contains(_key(item)) &&
          !_rules.containsKey(_key(item));

  CloudWorkTmdbRecord? _catalog(
      CloudMediaIndexItem item, int id, CloudEpisodeMatchRule? rule) {
    final record = _records[rule?.workKey ?? item.workKey];
    if (record == null ||
        record.status != CloudWorkTmdbStatus.matched ||
        record.metadata?.mediaType != TmdbMediaType.tv ||
        record.metadata?.id != id) {
      return null;
    }
    return record;
  }

  CloudMediaIndexItem _restoreRule(
      CloudMediaIndexItem file, CloudEpisodeMatchRule rule) {
    final work = _catalog(file, rule.tmdbId, rule);
    final metadata = work?.metadata;
    final season = metadata?.seasons
        .where((s) => s.seasonNumber == rule.seasonNumber)
        .singleOrNull;
    if (season?.episodes
            .where((e) => e.episodeNumber == rule.episodeNumber)
            .singleOrNull !=
        null) {
      return CloudEpisodeBinding.linkedEpisode(
        file,
        metadata!,
        seasonNumber: rule.seasonNumber!,
        episodeNumber: rule.episodeNumber!,
        manual: true,
        work: work,
      );
    }
    // 季度资料缺失也应恢复用户明确保存的集号，但不能据此推算其他文件。
    return file.withEpisodeMapping(
      seasonNumber: rule.seasonNumber,
      episodeNumber: rule.episodeNumber,
      keepOriginal: rule.mode == CloudEpisodeMatchMode.keepOriginal,
      tmdbId: rule.tmdbId,
      manualEpisodeOverride: true,
      workKey: rule.workKey,
      workRootId: work?.workRootId,
      workRootPath: work?.workRootPath,
    );
  }

  Map<String, CloudMediaIndexItem> repairs(
    Iterable<CloudMediaIndexItem> items, {
    List<CloudWorkIdentity> works = const [],
  }) {
    if (_rules.isEmpty && _records.isEmpty) {
      if (works.isEmpty) return const {};
      return CloudNumberedEpisodes.repairs(
          items.where((item) => item.sourceId == sourceId).toList(), works);
    }
    final files = <String, CloudMediaIndexItem>{};
    final result = <String, CloudMediaIndexItem>{};
    final anchors = <String, Map<String, List<ManualEpisodeAssignment>>>{};
    final blocked = <String>{};
    for (final original in items) {
      if (original.sourceId != sourceId) continue;
      final key = _key(original);
      final rule = _rules[key];
      var file = original;
      if (!original.hasSavedMatch) {
        if (isExcluded(original)) {
          file = original.copyWith(episodeLinkExcluded: true);
        } else if (rule != null && rule.mediaType == TmdbMediaType.tv) {
          file = _restoreRule(original, rule);
        }
      }
      if (!identical(file, original)) result[file.remotePath] = file;
      files[key] = file;
      final id = file.tmdbId;
      final season = file.seasonNumber;
      final number = file.episodeNumber;
      if (file.hasSavedMatch || rule != null) {
        blocked.add(key);
      }
      if (id == null ||
          season == null ||
          season <= 0 ||
          number == null ||
          number <= 0 ||
          file.episodeLinkExcluded ||
          file.mediaType == CloudMediaType.movie ||
          !file.manualEpisodeOverride && rule == null ||
          rule != null &&
              (!rule.linkSiblings ||
                  rule.mediaType != TmdbMediaType.tv ||
                  rule.tmdbId != id ||
                  rule.seasonNumber != season ||
                  rule.episodeNumber != number ||
                  rule.workKey != null && rule.workKey != file.workKey)) {
        continue;
      }
      final work = _catalog(file, id, rule);
      if (work == null) continue;
      final parent = p.posix.dirname(file.remotePath);
      final byWork = anchors[parent] ??= {};
      (byWork[work.workKey] ??= []).add(ManualEpisodeAssignment.mapped(
        resourceId: key,
        seasonNumber: season,
        episodeNumber: number,
      ));
    }

    // 原始目录可独立纠正旧电影分组。不得把旧剧名、目录排序或旧作品键当成集号证据。
    if (works.isNotEmpty) {
      result.addAll(CloudNumberedEpisodes.repairs([
        for (final entry in files.entries)
          if (!blocked.contains(entry.key) &&
              _records[entry.value.workKey]?.protectedFromAutoMatch != true)
            entry.value,
      ], works));
    }
    if (anchors.isEmpty) return result;
    final siblings = <String, List<ManualEpisodeMatchItem>>{};
    for (final entry in files.entries) {
      final directory = p.posix.dirname(entry.value.remotePath);
      if (!anchors.containsKey(directory)) continue;
      (siblings[directory] ??= [])
          .add(matchItem(entry.value, resourceId: entry.key));
    }
    for (final directory in anchors.entries) {
      final candidates = siblings[directory.key]!;
      if (candidates.every((item) => blocked.contains(item.resourceId))) {
        continue;
      }
      for (final group in directory.value.entries) {
        final work = _records[group.key]!;
        final metadata = work.metadata!;
        final confirmed = group.value.map((e) => e.resourceId).toSet();
        // 物理目录本身已有该作品的资料时，同键的新集也需要使用用户指定的偏移。
        // 其他作品、单独指定的文件和已保存的人工选择仍受保护。
        final excluded = <String>{};
        for (final candidate in candidates) {
          final key = candidate.resourceId;
          if (confirmed.contains(key)) continue;
          final previous = _records[files[key]!.workKey];
          if (blocked.contains(key) ||
              previous != null &&
                  previous.workKey != work.workKey &&
                  previous.protectedFromAutoMatch) {
            excluded.add(key);
          }
        }
        final plan = const EpisodeLinkPlanner().plan(
          metadata: metadata,
          items: candidates,
          anchors: group.value,
          excludedIds: excluded,
        );
        for (final assignment in plan.automatic) {
          final file = files[assignment.resourceId]!;
          result[file.remotePath] = CloudEpisodeBinding.linkedEpisode(
            result[file.remotePath] ?? file,
            metadata,
            seasonNumber: assignment.seasonNumber!,
            episodeNumber: assignment.episodeNumber!,
            manual: false,
            work: work,
          );
        }
      }
    }
    return result;
  }

  /// 修复依据包含未改动的人工锚点。提交时一并核对，防止把过期集号写入其他文件。
  Future<bool> save(
    CloudMediaIndexRepository repository,
    List<CloudMediaIndexItem> originals,
    Map<String, CloudMediaIndexItem> repairs, {
    required bool Function() isCurrent,
  }) async {
    final before = {for (final item in originals) _key(item): item};
    final rules = _ruleRepository;
    var saved = false;
    await repository.updateMatchingBatch(
      sourceId,
      (item) => before.containsKey(_key(item)),
      (current) {
        if (!isCurrent() ||
            current.length != originals.length ||
            current.any((item) => !CloudMediaIndexRepository.sameItem(
                before[_key(item)]!, item))) {
          return current;
        }
        saved = true;
        return [for (final item in current) repairs[item.remotePath] ?? item];
      },
      transaction: rules == null
          ? null
          : (commit) async {
              if (!saved) return;
              // 「仅当前文件」可以只改变联动开关，索引中的锚点内容保持不变。
              var verified = false;
              try {
                await rules.replaceItems(
                  targetKeys: const {},
                  replacements: const [],
                  expectedRules: _rules,
                  verifyKeys: {...before.keys, ..._rules.keys},
                  commit: () async {
                    verified = true;
                    if (!isCurrent()) {
                      saved = false;
                      return;
                    }
                    await commit();
                  },
                );
              } on StateError {
                if (verified) rethrow;
                saved = false;
              }
            },
    );
    return saved;
  }
}

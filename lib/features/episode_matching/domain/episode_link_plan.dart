import 'package:kanyingyin/features/episode_matching/domain/manual_episode_match.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/services/media_directory_analyzer.dart';
import 'package:kanyingyin/services/tmdb/tmdb_episode_matcher.dart';
import 'package:path/path.dart' as p;

/// 自动结果可直接保存，建议仅供用户在本次预览中确认。
final class EpisodeLinkPlan {
  const EpisodeLinkPlan({
    this.automatic = const [],
    this.proposals = const [],
    this.pendingIds = const {},
  });

  final List<ManualEpisodeAssignment> automatic;
  final List<ManualEpisodeAssignment> proposals;
  final Set<String> pendingIds;
}

typedef _Entry = (ManualEpisodeMatchItem, MediaDirectoryEntry);
typedef _Scope = (String, String, String, int?);

/// 只信任原始路径与已经确认的映射。旧海报标题、旧 workKey 不参与身份比较。
final class EpisodeLinkPlanner {
  const EpisodeLinkPlanner();

  Map<_Scope, List<_Entry>> _groups(Iterable<ManualEpisodeMatchItem> items) {
    final directories = <(String, String), List<ManualEpisodeMatchItem>>{};
    for (final item in items) {
      final path = item.originalPath?.replaceAll('\\', '/');
      if (path == null || path.isEmpty) continue;
      final directory = p.posix.dirname(path);
      if (directory == '.' || directory.isEmpty) continue;
      (directories[(item.sourceId, directory)] ??= []).add(item);
    }
    final groups = <_Scope, List<_Entry>>{};
    for (final directory in directories.entries) {
      final entries = const MediaDirectoryAnalyzer()
          .analyze(directory.value.map((item) => item.originalPath!));
      for (final item in directory.value) {
        final entry = entries[item.originalPath];
        if (entry == null ||
            !entry.isEpisode && !entry.isCandidate ||
            entry.identity.isEmpty ||
            entry.isSpecial ||
            entry.hasSeasonConflict ||
            (entry.episodeNumber ?? 0) <= 0 ||
            entry.analysis.episodeEndNumber != null &&
                entry.analysis.episodeEndNumber != entry.episodeNumber) {
          continue;
        }
        final key = (
          directory.key.$1,
          directory.key.$2,
          entry.identity,
          entry.seasonNumber,
        );
        (groups[key] ??= []).add((item, entry));
      }
    }
    return groups;
  }

  /// 只扩展用户选中的原始命名组。调用方仍需对保存时的索引做快照校验。
  Set<String> relatedIds({
    required Iterable<ManualEpisodeMatchItem> items,
    required Set<String> selectedIds,
  }) {
    final result = {...selectedIds};
    for (final group in _groups(items).values) {
      if (group.any((row) => selectedIds.contains(row.$1.resourceId))) {
        result.addAll(group.map((row) => row.$1.resourceId));
      }
    }
    return result;
  }

  EpisodeLinkPlan plan({
    required TmdbMetadata metadata,
    required List<ManualEpisodeMatchItem> items,
    required List<ManualEpisodeAssignment> anchors,
    Set<String> excludedIds = const {},
  }) {
    if (metadata.mediaType != TmdbMediaType.tv ||
        metadata.id <= 0 ||
        anchors.isEmpty) {
      return const EpisodeLinkPlan();
    }
    final confirmed = {
      for (final anchor in anchors)
        if (anchor.mode == ManualEpisodeAssignmentMode.mapped &&
            !excludedIds.contains(anchor.resourceId))
          anchor.resourceId: anchor,
    };
    final automatic = <ManualEpisodeAssignment>[];
    final proposals = <ManualEpisodeAssignment>[];
    final pending = <String>{};
    for (final group in _groups(items).values) {
      final evidence = group
          .where((row) => confirmed.containsKey(row.$1.resourceId))
          .toList();
      if (evidence.isEmpty) continue;
      final targets = group
          .where((row) =>
              !confirmed.containsKey(row.$1.resourceId) &&
              !excludedIds.contains(row.$1.resourceId) &&
              !row.$1.manualOverride &&
              (row.$1.tmdbId == null || row.$1.tmdbId == metadata.id))
          .toList();
      if (targets.isEmpty) continue;
      pending.addAll(targets.map((row) => row.$1.resourceId));
      final rules = <(int, int)>{};
      var conflict = false;
      for (final (item, entry) in group) {
        final anchor = confirmed[item.resourceId];
        if (anchor == null &&
            item.tmdbId != null &&
            item.tmdbId != metadata.id) {
          conflict = true;
          break;
        }
        if (anchor == null &&
            (!item.manualOverride ||
                item.tmdbId != metadata.id ||
                item.existingEpisodeNumber == null)) {
          continue;
        }
        final season = anchor?.seasonNumber ?? item.existingSeasonNumber;
        final episode = anchor?.episodeNumber ?? item.existingEpisodeNumber;
        if (season == null || season <= 0 || episode == null) {
          conflict = true;
          break;
        }
        rules.add((season, episode - entry.episodeNumber!));
      }
      if (conflict || rules.length != 1) continue;
      final (season, offset) = rules.single;
      final catalog =
          metadata.seasons.where((s) => s.seasonNumber == season).singleOrNull;
      if (catalog == null || catalog.episodes.isEmpty) continue;
      final numbers = catalog.episodes.map((e) => e.episodeNumber).toSet();
      if (numbers.length != catalog.episodes.length ||
          evidence.any(
              (row) => !numbers.contains(row.$2.episodeNumber! + offset))) {
        continue;
      }
      final raw = group.map((row) => row.$2.episodeNumber!).toSet();
      final first = raw.reduce((a, b) => a < b ? a : b);
      final previous = metadata.seasons
          .where((s) => s.seasonNumber > 0 && s.seasonNumber < season);
      final continuous = offset < 0 &&
          previous.map((s) => s.seasonNumber).toSet().length == season - 1 &&
          previous.every((s) => s.episodeCount > 0 && !s.needsRetry) &&
          previous.fold<int>(0, (n, s) => n + s.episodeCount) == -offset;
      // 编号从非 1 开始时，除了实际季度边界，还需首集或第二个独立锚点佐证。
      final verifiedOffset = offset == 0 ||
          continuous ||
          evidence.map((e) => e.$2.episodeNumber).toSet().length > 1 ||
          (offset < 0 &&
              first + offset == 1 &&
              evidence.any((row) => row.$2.episodeNumber == first) &&
              raw.every((n) => numbers.contains(n + offset)));
      final complete = !catalog.needsRetry &&
          catalog.episodeCount == numbers.length &&
          numbers.every((n) => n > 0);
      final decisions = const TmdbEpisodeMatcher().match(metadata, [
        for (final (item, entry) in group)
          TmdbEpisodeSource(
            id: item.resourceId,
            path: item.originalPath!,
            manual: confirmed.containsKey(item.resourceId),
            seasonNumber:
                confirmed[item.resourceId]?.seasonNumber ?? entry.seasonNumber,
            episodeNumber: confirmed[item.resourceId]?.episodeNumber ??
                entry.episodeNumber,
            // 裸编号既可能是季内号也可能是总集号。用户已经指定季集时，
            // 只有经前季集数验证的连续编号才能作为额外的总集号证据。
            absoluteEpisodeNumber: continuous ? entry.episodeNumber : null,
          ),
      ]);
      final review = !complete ||
          !verifiedOffset ||
          evidence.any((row) =>
              !row.$2.isEpisode ||
              row.$2.seasonNumber != null && row.$2.seasonNumber != season) ||
          decisions.values.any((d) => d.catalogConflict) ||
          raw.any((n) => !numbers.contains(n + offset)) &&
              metadata.seasons.where((s) => s.seasonNumber > 0).length == 1;
      for (final (item, entry) in targets) {
        final number = entry.episodeNumber! + offset;
        if (number <= 0 || !numbers.contains(number)) continue;
        final decision = decisions[item.resourceId];
        final different = decision?.matched == true &&
            (decision!.seasonNumber != season ||
                decision.episodeNumber != number);
        final requiresReview = review ||
            !entry.isEpisode ||
            different &&
                (decision.matchedByTitle ||
                    entry.isAbsoluteNumber ||
                    offset == 0) ||
            decision?.matched == false &&
                offset == 0 &&
                decision?.ambiguousSeason != true;
        final assignment = ManualEpisodeAssignment.mapped(
          resourceId: item.resourceId,
          seasonNumber: season,
          episodeNumber: number,
        );
        (requiresReview ? proposals : automatic).add(assignment);
        pending.remove(item.resourceId);
      }
    }
    return EpisodeLinkPlan(
      automatic: List.unmodifiable(automatic),
      proposals: List.unmodifiable(proposals),
      pendingIds: Set.unmodifiable(pending),
    );
  }
}

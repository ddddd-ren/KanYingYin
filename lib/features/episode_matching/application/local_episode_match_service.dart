import 'package:kanyingyin/features/episode_matching/application/local_episode_recognition.dart';
import 'package:kanyingyin/features/episode_matching/domain/episode_link_plan.dart';
import 'package:kanyingyin/features/episode_matching/domain/manual_episode_match.dart';
import 'package:kanyingyin/features/episode_matching/domain/manual_episode_pre_matcher.dart';
import 'package:kanyingyin/modules/local/local_media_index_item.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/repositories/local_media_index_repository.dart';
import 'package:kanyingyin/services/tmdb/local_tmdb_episode_binding.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_subject.dart';
import 'package:path/path.dart' as p;

final class LocalEpisodeMatchOutcome {
  const LocalEpisodeMatchOutcome(
      {this.automatic = const [], this.undoAutomatic});

  final List<ManualEpisodeAssignment> automatic;
  final Future<void> Function()? undoAutomatic;
}

final class LocalEpisodeMatchService {
  LocalEpisodeMatchService({
    required ILocalMediaIndexRepository repository,
    ManualEpisodePreMatcher preMatcher = const ManualEpisodePreMatcher(),
  })  : _repository = repository,
        _preMatcher = preMatcher;

  final ILocalMediaIndexRepository _repository;
  final ManualEpisodePreMatcher _preMatcher;
  static const _binding = LocalTmdbEpisodeBinding();

  Future<LocalEpisodeMatchOutcome> save({
    required Iterable<String> resourceIds,
    required List<ManualEpisodeAssignment> assignments,
    required TmdbMetadata metadata,
    required int selectedSeasonNumber,
    String? seriesNameOverride,
    Map<String, LocalMediaIndexItem>? snapshot,
    Set<String> automaticIds = const {},
    Set<String> excludedIds = const {},
    bool onlyCurrent = false,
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

    final indexedById = snapshot ??
        <String, LocalMediaIndexItem>{
          for (final item in _repository.getAll()) item.id: item,
        };
    final requestedItems = <LocalMediaIndexItem>[];
    for (final id in resourceIds) {
      final item = indexedById[id];
      if (item == null) throw StateError('本地媒体索引中不存在资源：$id');
      requestedItems.add(item);
    }
    final requestedIds = requestedItems.map((item) => item.id).toSet();
    final scopes = requestedItems
        .map((i) => (i.sourceLocation.stableId, i.parentLocation.stableId))
        .toSet();
    final relevant = indexedById.values
        .where((i) => scopes
            .contains((i.sourceLocation.stableId, i.parentLocation.stableId)))
        .toList();
    final inputs = relevant.map(LocalEpisodeRecognition.matchItem).toList();
    final allowedIds = snapshot == null
        ? requestedIds
        : const EpisodeLinkPlanner()
            .relatedIds(items: inputs, selectedIds: requestedIds);
    final matchItems =
        inputs.where((item) => allowedIds.contains(item.resourceId)).toList();
    final errors = validateManualEpisodeAssignments(
      items: matchItems,
      assignments: assignments,
      selectedSeasonNumber: selectedSeasonNumber,
      validEpisodeNumbers:
          season.episodes.map((item) => item.episodeNumber).toSet(),
    );
    if (errors.isNotEmpty) throw StateError(errors.join('\n'));

    if (assignments.isEmpty) return const LocalEpisodeMatchOutcome();
    if (onlyCurrent &&
        (assignments.length != 1 ||
            !requestedIds.contains(assignments.single.resourceId) ||
            excludedIds.isNotEmpty ||
            automaticIds.isNotEmpty)) {
      throw StateError('仅匹配当前文件时只能选择一个视频');
    }
    final selected = assignments.map((a) => a.resourceId).toSet();
    if (!selected.containsAll(automaticIds) ||
        selected.intersection(excludedIds).isNotEmpty ||
        !allowedIds.containsAll(excludedIds)) {
      throw StateError('选择范围已变化，请重新预览');
    }
    final anchors = assignments
        .where((a) =>
            a.mode == ManualEpisodeAssignmentMode.mapped &&
            !automaticIds.contains(a.resourceId))
        .toList();
    final plan = !onlyCurrent && anchors.isNotEmpty
        ? const EpisodeLinkPlanner().plan(
            metadata: metadata,
            items: inputs,
            anchors: anchors,
            excludedIds: excludedIds,
          )
        : const EpisodeLinkPlan();
    final allowed = {
      for (final a in [...plan.automatic, ...plan.proposals])
        (a.resourceId, a.seasonNumber, a.episodeNumber),
    };
    final automatic = [
      for (final a in assignments)
        if (automaticIds.contains(a.resourceId)) a,
      if (snapshot == null)
        for (final a in plan.automatic)
          if (!requestedIds.contains(a.resourceId)) a,
    ];
    if (automatic.any((a) =>
        a.mode != ManualEpisodeAssignmentMode.mapped ||
        !allowed.contains((a.resourceId, a.seasonNumber, a.episodeNumber)))) {
      throw StateError('联动范围或季集资料已变化，请重新预览');
    }
    final updates = <String, LocalMediaIndexItem>{};
    final confirmed = metadata.copyWith(matchConfidence: 1);
    final batch = LocalTmdbMetadataBatch(confirmed);
    final restore = <LocalMediaIndexItem>[];
    for (final assignment in assignments) {
      if (automaticIds.contains(assignment.resourceId)) continue;
      final item = indexedById[assignment.resourceId]!;
      final updated = _applyAssignment(
        item: item,
        assignment: assignment,
        metadata: batch.forItem(item),
        seriesNameOverride: seriesNameOverride,
      );
      updates[item.id] = updated.copyWith(episodeLinkDisabled: onlyCurrent);
      if (assignment.mode == ManualEpisodeAssignmentMode.restoreAutomatic) {
        restore.add(updated);
      }
    }
    if (restore.isNotEmpty) {
      updates.addAll(_binding.apply(restore, confirmed));
    }
    for (final assignment in automatic) {
      final item = indexedById[assignment.resourceId]!;
      if (!item.canAutoScrapeTmdb &&
              item.effectiveTmdbIdentity != 'tv:${metadata.id}' ||
          item.hasManualTmdbEdits ||
          item.episodeLinkDisabled) {
        throw StateError('文件已有人工匹配，请重新预览');
      }
      updates[item.id] = item.withEpisodeMapping(
        seasonNumber: assignment.seasonNumber,
        episodeNumber: assignment.episodeNumber,
        manualOverride: false,
        metadata: batch.forItem(item),
        matchOrigin: TmdbMatchOrigin.automatic,
        seriesName: seriesNameOverride,
      );
    }
    for (final id in excludedIds) {
      final item = indexedById[id]!;
      if (item.canAutoScrapeTmdb) {
        updates[id] = item.copyWith(episodeLinkDisabled: true);
      }
    }
    await _repository.replaceEpisodeMatches(updates, originals: {
      for (final item in relevant) item.id: item,
    });
    return LocalEpisodeMatchOutcome(
      automatic: List.unmodifiable(automatic),
      undoAutomatic: automatic.isEmpty
          ? null
          : () async {
              final revert = <String, LocalMediaIndexItem>{
                for (final a in automatic)
                  a.resourceId: indexedById[a.resourceId]!
                      .copyWith(episodeLinkDisabled: true),
                for (final a in anchors)
                  a.resourceId: updates[a.resourceId]!
                      .copyWith(episodeLinkDisabled: true),
              };
              await _repository.replaceEpisodeMatches(revert, originals: {
                for (final id in revert.keys) id: updates[id]!,
              });
            },
    );
  }

  LocalMediaIndexItem _applyAssignment({
    required LocalMediaIndexItem item,
    required ManualEpisodeAssignment assignment,
    required TmdbMetadata metadata,
    String? seriesNameOverride,
  }) {
    switch (assignment.mode) {
      case ManualEpisodeAssignmentMode.mapped:
        return item.withEpisodeMapping(
          seasonNumber: assignment.seasonNumber,
          episodeNumber: assignment.episodeNumber,
          manualOverride: true,
          metadata: metadata,
          matchOrigin: TmdbMatchOrigin.manual,
          seriesName: seriesNameOverride,
        );
      case ManualEpisodeAssignmentMode.keepOriginal:
        return item.withEpisodeMapping(
          seasonNumber: null,
          episodeNumber: null,
          manualOverride: true,
          metadata: metadata,
          matchOrigin: TmdbMatchOrigin.manual,
          seriesName: seriesNameOverride,
        );
      case ManualEpisodeAssignmentMode.restoreAutomatic:
        final parentName = p.basename(item.parentPath);
        final grandParentName = p.basename(p.dirname(item.parentPath));
        final automatic = _preMatcher.match(
          originalName: item.name,
          parentName: parentName,
          grandParentName: grandParentName,
          expectedSeriesName: item.seriesName,
        );
        return item.withEpisodeMapping(
          seasonNumber: automatic?.seasonNumber,
          episodeNumber: automatic?.episodeNumber,
          manualOverride: false,
          metadata: metadata,
          matchOrigin: TmdbMatchOrigin.manual,
          seriesName: seriesNameOverride,
        );
    }
  }
}

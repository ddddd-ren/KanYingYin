part of 'cloud_episode_match_service.dart';

extension _CloudLinkTransaction on CloudEpisodeMatchService {
  Future<CloudEpisodeMatchSaveOutcome> _saveLinked({
    required CloudEpisodeMatchSnapshot original,
    required List<ManualEpisodeAssignment> assignments,
    required TmdbMetadata metadata,
    required Set<String> automaticIds,
    required Set<String> excludedIds,
    required bool onlyCurrent,
    required CloudWorkTmdbRepository? workRepository,
  }) async {
    final byId = {for (final value in assignments) value.resourceId: value};
    final manual = assignments
        .where((value) => !automaticIds.contains(value.resourceId))
        .toList(growable: false);
    if (manual.isEmpty ||
        !automaticIds.every(byId.containsKey) ||
        excludedIds.any(
            (id) => !original._byId.containsKey(id) || byId.containsKey(id)) ||
        onlyCurrent &&
            (automaticIds.isNotEmpty ||
                excludedIds.isNotEmpty ||
                manual.length != 1 ||
                !original._initialIds.contains(manual.single.resourceId))) {
      throw StateError('本次联动的文件范围已变化，请重新确认');
    }
    if (automaticIds.isNotEmpty) {
      final plan = const EpisodeLinkPlanner().plan(
        metadata: metadata,
        items: original.items,
        anchors: manual,
        excludedIds: excludedIds,
      );
      final allowed = {
        for (final value in [...plan.automatic, ...plan.proposals])
          (value.resourceId, value.seasonNumber, value.episodeNumber),
      };
      for (final id in automaticIds) {
        final value = byId[id]!;
        if (value.mode != ManualEpisodeAssignmentMode.mapped ||
            !allowed.contains((id, value.seasonNumber, value.episodeNumber))) {
          throw StateError('联动集号与原始目录或 TMDB 季集不符，请重新确认');
        }
      }
    }
    final source = original.sourceId;
    final files = {for (final id in byId.keys) id: original._byId[id]!};
    final anchors = [
      for (final value in manual)
        if (value.mode != ManualEpisodeAssignmentMode.restoreAutomatic)
          files[value.resourceId]!,
    ];
    final knownWorks = <String, CloudWorkTmdbRecord>{
      if (workRepository != null)
        for (final work in await workRepository.getBySource(source))
          work.workKey: work,
    };
    if (automaticIds.any((id) {
      final file = files[id]!;
      final work = knownWorks[file.workKey];
      return file.hasIndependentBinding ||
          work?.scrapeTitleOverride != null ||
          work?.status == CloudWorkTmdbStatus.conflict ||
          work?.metadata != null &&
              (work!.metadata!.id != metadata.id ||
                  work.metadata!.mediaType != TmdbMediaType.tv);
    })) {
      throw StateError('联动文件已有独立作品或手动资料，请重新核对');
    }
    // 作品键只由人工选择决定。撤销时仍能保留正确的锚点作品和完整季集目录。
    final work = workRepository == null || anchors.isEmpty
        ? null
        : _linkedWork(anchors, metadata, knownWorks);
    final catalog = work?.metadata ?? metadata;
    final excludedKeys = {
      for (final id in excludedIds) _ruleKey(original._byId[id]!),
    };
    final rules = <String, CloudEpisodeMatchRule>{};
    final targets = <String>{};
    final mapped = <String, CloudMediaIndexItem>{};
    for (final item in original.items) {
      final id = item.resourceId;
      if (!excludedIds.contains(id) || item.manualOverride) continue;
      final file = original._byId[id]!;
      files[id] = file;
      mapped[id] = file.copyWith(episodeLinkExcluded: true);
    }
    for (final value in assignments) {
      final id = value.resourceId;
      final file = files[id]!;
      final key = _ruleKey(file);
      final isManual = !automaticIds.contains(id);
      if (isManual) {
        targets.add(key);
        final rule = _buildRule(
          item: file,
          assignment: value,
          metadata: catalog,
        );
        if (rule != null) {
          rules[key] = CloudEpisodeMatchRule.fromJson({
            ...rule.toJson(),
            if (onlyCurrent) 'linkSiblings': false,
            if (excludedKeys.isNotEmpty)
              'excludedSiblingKeys': excludedKeys.toList(),
            if (work != null) 'workKey': work.workKey,
          });
        }
      }
      if (value.mode == ManualEpisodeAssignmentMode.mapped) {
        mapped[id] = CloudEpisodeBinding.linkedEpisode(
          file,
          catalog,
          seasonNumber: value.seasonNumber!,
          episodeNumber: value.episodeNumber!,
          manual: isManual,
          work: work,
        );
      } else {
        var result =
            _applyAssignment(item: file, assignment: value, metadata: catalog);
        if (value.mode == ManualEpisodeAssignmentMode.keepOriginal &&
            work != null) {
          result = result.copyWith(
            workKey: work.workKey,
            workRootId: work.workRootId,
            workRootPath: work.workRootPath,
          );
        } else if (value.mode == ManualEpisodeAssignmentMode.restoreAutomatic) {
          result = CloudEpisodeBinding.bind([result], catalog).single;
        }
        mapped[id] = CloudEpisodeBinding.withMetadata(
            result, catalog, work?.posterCachePath);
      }
    }

    Future<void> persist({
      required Map<String, CloudMediaIndexItem> before,
      required Map<String, CloudMediaIndexItem> after,
      required Map<String, CloudEpisodeMatchRule> expected,
      required Iterable<CloudEpisodeMatchRule> replacements,
      required bool undo,
    }) async {
      final selection = CloudWorkSelection(before.values);
      final count = await _indexRepository.updateMatchingBatch(
        source,
        selection.contains,
        (current) {
          selection.verify(current);
          if (current.any((file) => !CloudMediaIndexRepository.sameItem(
              before[file.remoteId]!, file))) {
            throw StateError('文件或手动资料已变化，已取消整批操作');
          }
          return [for (final file in current) after[file.remoteId] ?? file];
        },
        transaction: (commit) => _ruleRepository.replaceItems(
          targetKeys: targets,
          verifyKeys: before.values.map(_ruleKey).toSet(),
          expectedRules: expected,
          replacements: replacements,
          commit: () async {
            if (work == null || workRepository == null || undo) {
              return commit();
            }
            await workRepository.patchRecords({work.workKey: work},
                originals: {work.workKey: knownWorks[work.workKey]},
                commit: commit);
          },
        ),
      );
      if (count != selection.files.length) {
        throw StateError('文件已移除，请重新打开剧集匹配');
      }
    }

    await persist(
      before: files,
      after: mapped,
      expected: original._rules,
      replacements: rules.values,
      undo: false,
    );
    final restored = {
      for (final id in automaticIds)
        id: files[id]!.copyWith(episodeLinkExcluded: true),
    };
    Future<void> undo() async {
      await persist(
        before: mapped,
        after: restored,
        expected: {
          for (final entry in original._rules.entries)
            if (!targets.contains(entry.key)) entry.key: entry.value,
          ...rules,
        },
        replacements:
            rules.values.map((rule) => CloudEpisodeMatchRule.fromJson({
                  ...rule.toJson(),
                  'linkSiblings': false,
                  'excludedSiblingKeys': [
                    ...excludedKeys,
                    ...restored.values.map(_ruleKey),
                  ],
                })),
        undo: true,
      );
    }

    return CloudEpisodeMatchSaveOutcome(
      rulesSaved: true,
      indexSynced: true,
      workPersisted: work != null,
      undoAutomatic: restored.isEmpty ? null : undo,
    );
  }

  CloudWorkTmdbRecord _linkedWork(
    List<CloudMediaIndexItem> anchors,
    TmdbMetadata metadata,
    Map<String, CloudWorkTmdbRecord> known,
  ) {
    final work = CloudWorkSelection(anchors).forCandidate(metadata);
    final previous = [
      known[work.workKey],
      for (final file in anchors) known[file.workKey],
    ]
        .whereType<CloudWorkTmdbRecord>()
        .where((record) =>
            record.metadata?.id == metadata.id &&
            record.metadata?.mediaType == metadata.mediaType)
        .firstOrNull;
    final existing = previous?.metadata;
    var merged = metadata;
    if (existing != null) {
      final seasons = {
        for (final season in existing.seasons) season.seasonNumber: season,
      };
      for (final season in metadata.seasons) {
        seasons[season.seasonNumber] = const TmdbMetadataMergePolicy()
            .mergeSeason(season, seasons[season.seasonNumber]);
      }
      merged = existing.copyWith(
        seasons: seasons.values.toList()
          ..sort((a, b) => a.seasonNumber.compareTo(b.seasonNumber)),
        episodeGroups: metadata.episodeGroups.isEmpty
            ? existing.episodeGroups
            : metadata.episodeGroups,
        overview: existing.overview ?? metadata.overview,
        posterUrl: existing.posterUrl ?? metadata.posterUrl,
        backdropUrl: existing.backdropUrl ?? metadata.backdropUrl,
      );
    }
    return CloudWorkTmdbRecord.matched(
      sourceId: work.sourceId,
      workKey: work.workKey,
      workRootId: work.root.id,
      workRootPath: work.root.remotePath,
      remoteName: work.remoteName,
      metadata: merged,
      checkedAt: _now(),
      posterCachePath: previous?.posterCachePath,
      scrapeTitleOverride: previous?.scrapeTitleOverride,
      tmdbMatchOrigin: TmdbMatchOrigin.manual,
      tmdbRuleVersion: previous?.tmdbRuleVersion ?? 0,
    );
  }
}

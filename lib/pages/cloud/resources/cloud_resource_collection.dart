import 'package:kanyingyin/features/library/application/media_library_query.dart';
import 'package:kanyingyin/modules/cloud/cloud_file_entry.dart';
import 'package:kanyingyin/modules/cloud/cloud_media_index_item.dart';
import 'package:kanyingyin/modules/cloud/cloud_media_tree.dart';
import 'package:kanyingyin/modules/cloud/cloud_resource_tmdb_record.dart';
import 'package:kanyingyin/modules/cloud/cloud_work_tmdb_record.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/services/cloud/cloud_series_identity_resolver.dart';
import 'package:kanyingyin/services/cloud/cloud_media_grouping_metadata.dart';
import 'package:kanyingyin/services/cloud/cloud_numbered_episodes.dart';
import 'package:kanyingyin/services/cloud/cloud_work_grouping_policy.dart';
import 'package:kanyingyin/services/local_video_file_types.dart';
import 'package:kanyingyin/services/media_name_analyzer.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_subject.dart';
import 'package:kanyingyin/services/tmdb/tmdb_episode_section.dart';
import 'package:kanyingyin/services/tmdb/tmdb_episode_title_resolver.dart';
import 'package:path/path.dart' as p;

class CloudResourceCollection {
  CloudResourceCollection({required List<CloudResourceMediaGroup> groups})
      : _base = null,
        groups = List<CloudResourceMediaGroup>.unmodifiable(groups);

  CloudResourceCollection._filtered(
      CloudResourceCollection base, String keyword)
      : _base = base,
        groups = List<CloudResourceMediaGroup>.unmodifiable(base.groups
            .where((group) => group._searchTitles.matchesNormalized(keyword)));

  final List<CloudResourceMediaGroup> groups;
  final CloudResourceCollection? _base;

  /// 目录、隐藏项和标签筛选后的完整集合，引用随数据变更而更换。
  CloudResourceCollection get base => _base ?? this;

  CloudResourceCollection search(String query) {
    final keyword = query.trim().toLowerCase();
    return keyword.isEmpty
        ? base
        : CloudResourceCollection._filtered(base, keyword);
  }

  /// 兼容旧调用方；来源级海报墙不再暴露文件夹入口。
  List<CloudFileEntry> get folders => const <CloudFileEntry>[];
}

class CloudResourceSeasonGroup {
  CloudResourceSeasonGroup({
    required this.seasonNumber,
    required List<CloudFileEntry> videos,
    int? uniqueEpisodeCount,
    this.metadata,
    List<CloudResourceVersionGroup>? versions,
  })  : videos = List<CloudFileEntry>.unmodifiable(videos),
        versions = List<CloudResourceVersionGroup>.unmodifiable(
          versions ?? const <CloudResourceVersionGroup>[],
        ),
        uniqueEpisodeCount =
            uniqueEpisodeCount ?? metadata?.episodeCount ?? videos.length;

  final int? seasonNumber;
  final List<CloudFileEntry> videos;
  final int uniqueEpisodeCount;
  final TmdbSeasonMetadata? metadata;
  final List<CloudResourceVersionGroup> versions;
}

class CloudResourceVersionGroup {
  CloudResourceVersionGroup({
    required this.key,
    required this.label,
    required List<CloudFileEntry> videos,
  }) : videos = List<CloudFileEntry>.unmodifiable(videos);

  final String key;
  final String label;
  final List<CloudFileEntry> videos;
}

class CloudResourceMediaGroup {
  CloudResourceMediaGroup({
    required this.stableKey,
    required this.seriesName,
    required this.isSeries,
    required List<CloudFileEntry> videos,
    required List<CloudResourceSeasonGroup> seasons,
    required this.record,
    int? uniqueEpisodeCount,
    String? workKey,
    String? displayName,
    List<String>? workKeys,
    this.seasonNumber,
    this.episodeSection,
    this.workRecord,
    this.seasonMetadata,
    this.isWorkScoped = false,
    this.hasPendingEpisodes = false,
    this.hasConflictingWork = false,
    List<String> workSearchTitles = const [],
    List<CloudResourceVersionGroup>? versions,
  })  : videos = List<CloudFileEntry>.unmodifiable(videos),
        _workSearchTitles = List<String>.unmodifiable(workSearchTitles),
        seasons = List<CloudResourceSeasonGroup>.unmodifiable(seasons),
        uniqueEpisodeCount =
            uniqueEpisodeCount ?? seasonMetadata?.episodeCount ?? videos.length,
        workKey = workKey ?? stableKey,
        workKeys = _normalizedWorkKeys(workKey ?? stableKey, workKeys),
        displayName = displayName ?? seriesName,
        versions = List<CloudResourceVersionGroup>.unmodifiable(
          versions ?? const <CloudResourceVersionGroup>[],
        );

  final String stableKey;
  final String workKey;
  final String displayName;
  final List<String> workKeys;
  final String seriesName;

  // 作品分组包含原始目录、标题候选和真实文件名，不能只从虚拟集名还原。
  final List<String> _workSearchTitles;
  late final MediaSearchTitles _searchTitles = MediaSearchTitles([
    displayName,
    seriesName,
    if (isWorkScoped) ...[
      workRecord?.metadata?.title,
      workRecord?.metadata?.originalTitle,
      ...?workRecord?.metadata?.aliases,
      ..._workSearchTitles,
    ] else ...[
      record?.effectiveTitle,
      record?.title,
      record?.displayName,
      record?.originalTitle,
      ...?record?.aliases,
      stableKey,
      for (final video in videos) video.name,
    ],
  ]);

  List<String> get legacySeriesTitles {
    final titles = <String>{
      displayName,
      seriesName,
      if (workRecord?.metadata?.title case final title?) title,
      if (record?.title case final title?) title,
    }.where((title) => title.trim().isNotEmpty);
    return [
      ...titles,
      if (seasonNumber case final season? when season > 0)
        for (final title in titles)
          '$title S${season.toString().padLeft(2, '0')}',
    ];
  }

  final bool isSeries;
  final int? seasonNumber;
  final TmdbEpisodeSection? episodeSection;
  int? get displaySeasonNumber => episodeSection?.seasonHint ?? seasonNumber;
  int? displayEpisodeNumber(CloudFileEntry video) =>
      episodeSection?.byEpisode[video.episodeNumber]?.ordinal ??
      video.episodeNumber;
  final List<CloudFileEntry> videos;
  final List<CloudResourceSeasonGroup> seasons;
  final int uniqueEpisodeCount;
  final CloudResourceTmdbRecord? record;
  final CloudWorkTmdbRecord? workRecord;
  final TmdbSeasonMetadata? seasonMetadata;
  final bool isWorkScoped;
  final bool hasPendingEpisodes;
  final bool hasConflictingWork;

  TmdbEpisodeSection? pendingSectionFor(TmdbMetadata candidate) {
    final previous = workRecord?.metadata;
    if (!hasPendingEpisodes ||
        episodeSection != null ||
        previous == null ||
        previous.id != candidate.id ||
        previous.mediaType != candidate.mediaType) {
      return null;
    }
    return TmdbEpisodeSection.virtualSeason(previous, seasonNumber);
  }

  bool get usesAbsoluteNumbers => CloudWorkIdentity.hasAbsoluteNumbers(workKey);
  final List<CloudResourceVersionGroup> versions;

  CloudFileEntry get anchor => videos.first;

  // 剧目命中不代表本季的每一集都有名称。只核对本地实际存在的集号。
  bool get missingEpisodeTitles {
    if (!isSeries || seasonNumber == null) return false;
    final named = <int>{
      for (final episode
          in seasonMetadata?.episodes ?? const <TmdbEpisodeMetadata>[])
        if (episode.name.trim().isNotEmpty) episode.episodeNumber,
    };
    return videos.any((video) =>
        video.episodeNumber != null &&
        video.episodeNumber! > 0 &&
        !named.contains(video.episodeNumber));
  }
}

class CloudResourceCollectionGrouper {
  CloudResourceCollectionGrouper({
    CloudSeriesIdentityResolver? identityResolver,
    CloudWorkGroupingPolicy? workGroupingPolicy,
  })  : _identityResolver = identityResolver ?? CloudSeriesIdentityResolver(),
        _workGroupingPolicy =
            workGroupingPolicy ?? const CloudWorkGroupingPolicy();

  final CloudSeriesIdentityResolver _identityResolver;
  final CloudWorkGroupingPolicy _workGroupingPolicy;

  CloudResourceCollection group({
    String? sourceId,
    List<CloudFileEntry> entries = const <CloudFileEntry>[],
    Map<String, CloudResourceTmdbRecord> records =
        const <String, CloudResourceTmdbRecord>{},
    int minSizeBytes = 0,
    List<CloudMediaIndexItem> items = const <CloudMediaIndexItem>[],
    List<CloudWorkIdentity> works = const <CloudWorkIdentity>[],
    Map<String, CloudWorkTmdbRecord> recordsByWorkKey =
        const <String, CloudWorkTmdbRecord>{},
    required String query,
  }) {
    if (items.isNotEmpty || works.isNotEmpty || recordsByWorkKey.isNotEmpty) {
      final matched = _groupWorks(
        items: items,
        works: works,
        records: records,
        recordsByWorkKey: recordsByWorkKey,
      );
      // 部分旧索引或零散剧集没有作品键。将它们按真实来源交给文件分组，避免被作品视图漏掉。
      final loose = <String, List<CloudFileEntry>>{};
      final looseItems = <String, CloudMediaIndexItem>{};
      for (final item in items) {
        if (item.workKey?.isNotEmpty == true || item.sourceId.trim().isEmpty) {
          continue;
        }
        looseItems[cloudResourceTmdbKey(
          sourceId: item.sourceId,
          remoteId: item.remoteId,
          remotePath: item.remotePath,
        )] = item;
        (loose[item.sourceId] ??= []).add(CloudFileEntry(
          id: item.remoteId,
          remotePath: item.remotePath,
          name: item.episodeMatchPending ? item.remoteName : item.displayName,
          size: item.size,
          modifiedAt: item.modifiedAt,
          isDirectory: false,
          seasonNumber: item.seasonNumber,
          episodeNumber: item.episodeNumber,
          releaseTags: item.releaseTags,
        ));
      }
      if (loose.isEmpty) return matched.search(query);
      // 用未筛选的匹配记录保留作品键，避免搜索或切换目录后两张卡片共用一个身份。
      final workGroupKeys = recordsByWorkKey.values
          .map((record) =>
              _workGroupingPolicy.matchedGroupKey(record.sourceId, record))
          .nonNulls
          .toSet()
        ..addAll(matched.groups.map((group) => group.stableKey));
      return CloudResourceCollection(groups: [
        ...matched.groups,
        for (final batch in loose.entries)
          ..._groupFiles(
            legacySourceId: batch.key,
            entries: batch.value,
            records: records,
            minSizeBytes: minSizeBytes,
            workGroupKeys: workGroupKeys,
            indexedItems: looseItems,
          ).groups,
      ]).search(query);
    }
    if (sourceId == null || sourceId.trim().isEmpty) {
      throw ArgumentError.value(sourceId, 'sourceId');
    }
    return _groupFiles(
      legacySourceId: sourceId,
      entries: entries,
      records: records,
      minSizeBytes: minSizeBytes,
    ).search(query);
  }

  CloudResourceCollection _groupFiles({
    required String legacySourceId,
    required List<CloudFileEntry> entries,
    required Map<String, CloudResourceTmdbRecord> records,
    required int minSizeBytes,
    Set<String> workGroupKeys = const {},
    Map<String, CloudMediaIndexItem> indexedItems = const {},
  }) {
    final candidates = <_CloudResourceCandidate>[];
    for (final entry in entries) {
      if (entry.isDirectory ||
          !LocalVideoFileTypes.isRecognizedVideo(
            entry.name,
            size: entry.size,
            minSizeBytes: minSizeBytes,
          )) {
        continue;
      }
      final resourceKey = cloudResourceTmdbKey(
        sourceId: legacySourceId,
        remoteId: entry.id,
        remotePath: entry.remotePath,
      );
      final indexed = indexedItems[resourceKey];
      final candidateRecord = records[resourceKey];
      final record = candidateRecord?.stableKey == resourceKey &&
              (indexed == null ||
                  _compatibleFileRecord(indexed, candidateRecord!))
          ? candidateRecord
          : null;
      final preserveName = indexed?.episodeMatchPending == true ||
          (indexed?.manualEpisodeOverride == true &&
              indexed?.episodeNumber == null);
      candidates.add(
        _CloudResourceCandidate(
          entry: entry,
          resourceKey: resourceKey,
          indexed: indexed,
          preserveName: preserveName,
          episodeSection: preserveName
              ? null
              : _fileSection(record, entry.seasonNumber, entry.episodeNumber),
          identity: preserveName ||
                  record?.mediaType == TmdbMediaType.movie ||
                  indexed?.mediaType == CloudMediaType.movie
              ? null
              : _identityResolver.resolve(
                  sourceId: legacySourceId,
                  remotePath: entry.remotePath,
                  size: entry.size,
                  minSizeBytes: minSizeBytes,
                ),
          record: record,
        ),
      );
    }

    // 同名剧集只能在相同季号内补全匹配。未知季号单独保留。
    final tmdbKeysBySeries = <(String, int?), Set<String>>{};
    final recordsByGroupKey = <String, CloudResourceTmdbRecord>{};
    for (final candidate in candidates) {
      final record = candidate.record;
      final identity = candidate.identity;
      final groupKey = _matchedGroupKey(legacySourceId, record);
      if (groupKey == null) continue;
      recordsByGroupKey[candidate.scopedKey(groupKey)] = record!;
      if (identity != null && record.mediaType == TmdbMediaType.tv) {
        tmdbKeysBySeries.putIfAbsent((identity.stableKey, candidate.season),
            () => <String>{}).add(groupKey);
      }
    }

    final builders = <String, _CloudResourceMediaGroupBuilder>{};
    for (final candidate in candidates) {
      final identity = candidate.identity;
      var stableKey = _matchedGroupKey(legacySourceId, candidate.record);
      if (stableKey == null && candidate.indexed?.tmdbId != null) {
        final type = candidate.indexed?.mediaType == CloudMediaType.movie
            ? 'movie'
            : 'tv';
        stableKey = '$legacySourceId|tmdb|$type|${candidate.indexed!.tmdbId}';
      }
      if (stableKey == null && identity != null) {
        final matchedKeys =
            tmdbKeysBySeries[(identity.stableKey, candidate.season)];
        stableKey = matchedKeys?.length == 1
            ? matchedKeys!.single
            : '$legacySourceId|series|${identity.parentPath}|${identity.normalizedSeriesName}';
      }
      stableKey ??= candidate.resourceKey;
      final scopedKey = candidate.scopedKey(stableKey);
      final resolvedStableKey =
          workGroupKeys.contains(stableKey) || workGroupKeys.contains(scopedKey)
              ? '$scopedKey|file'
              : scopedKey;
      final inheritedRecord = recordsByGroupKey[scopedKey];
      final builder = builders.putIfAbsent(
        resolvedStableKey,
        () => _CloudResourceMediaGroupBuilder(
          stableKey: resolvedStableKey,
          episodeSection: candidate.episodeSection,
          seriesName: identity?.seriesName.trim().isNotEmpty == true
              ? identity!.seriesName.trim()
              : candidate.indexed?.seriesName ??
                  p.basenameWithoutExtension(candidate.entry.name),
          isSeries: identity != null ||
              candidate.indexed?.mediaType == CloudMediaType.episode ||
              candidate.indexed?.mediaType == CloudMediaType.special ||
              candidate.entry.seasonNumber != null ||
              candidate.entry.episodeNumber != null ||
              candidate.record?.mediaType == TmdbMediaType.tv ||
              inheritedRecord?.mediaType == TmdbMediaType.tv,
        ),
      );
      final key = _entryKey(candidate.entry);
      if (candidate.preserveName) builder.preserveNames.add(key);
      final id = candidate.record?.tmdbId ?? candidate.indexed?.tmdbId;
      if (id != null &&
          id > 0 &&
          !candidate.preserveName &&
          (candidate.record == null || _trustedFileMatch(candidate.record!))) {
        builder.sharingIdentities[key] =
            '$legacySourceId|$id|${candidate.season}|${_contentDirectory(p.posix.dirname(candidate.entry.remotePath))}';
      }
      builder
        ..videos.add(candidate.entry)
        ..identities[_entryKey(candidate.entry)] = identity
        ..considerRecord(candidate.record ?? inheritedRecord);
    }

    final groups = [for (final builder in builders.values) builder.build()];
    groups.sort((first, second) {
      final firstTitle = first.record?.effectiveTitle ?? first.seriesName;
      final secondTitle = second.record?.effectiveTitle ?? second.seriesName;
      final byTitle =
          firstTitle.toLowerCase().compareTo(secondTitle.toLowerCase());
      return byTitle != 0
          ? byTitle
          : (first.displaySeasonNumber ?? -1)
              .compareTo(second.displaySeasonNumber ?? -1);
    });
    return CloudResourceCollection(groups: groups);
  }

  CloudResourceCollection _groupWorks({
    required List<CloudMediaIndexItem> items,
    required List<CloudWorkIdentity> works,
    required Map<String, CloudResourceTmdbRecord> records,
    required Map<String, CloudWorkTmdbRecord> recordsByWorkKey,
  }) {
    final itemsByWorkKey = <String, List<CloudMediaIndexItem>>{};
    final repairs = CloudNumberedEpisodes.repairs(items, works);
    final plans = <String, CloudNumberedEpisodes>{};
    for (final raw in items) {
      var item = repairs[raw.remotePath] ?? raw;
      final workKey = item.workKey;
      if (workKey == null || workKey.isEmpty) continue;
      if (item.absoluteEpisodeNumber != null &&
          item.tmdbId == null &&
          !item.episodeMatchPending) {
        final record = recordsByWorkKey[workKey];
        final metadata = record?.metadata;
        if (record?.status == CloudWorkTmdbStatus.matched && metadata != null) {
          final plan =
              plans.putIfAbsent(workKey, () => CloudNumberedEpisodes(metadata));
          item = plan.map(item);
        }
      }
      itemsByWorkKey.putIfAbsent(workKey, () => <CloudMediaIndexItem>[]).add(
            item,
          );
    }
    final uniqueWorks = <String, CloudWorkIdentity>{
      for (final work in works) work.workKey: work,
    };
    for (final entry in itemsByWorkKey.entries) {
      uniqueWorks.putIfAbsent(
        entry.key,
        () => _syntheticWork(entry.value),
      );
    }
    final aggregates = <String, _CloudWorkAggregate>{};
    final regularSeasons = <String, Set<int>>{};
    for (final work in uniqueWorks.values) {
      final current = recordsByWorkKey[work.workKey];
      for (final item
          in itemsByWorkKey[work.workKey] ?? const <CloudMediaIndexItem>[]) {
        final fileKey = records.isEmpty
            ? null
            : cloudResourceTmdbKey(
                sourceId: item.sourceId,
                remoteId: item.remoteId,
                remotePath: item.remotePath);
        final candidate = records[fileKey];
        final file = candidate != null &&
                candidate.stableKey == fileKey &&
                candidate.status == CloudResourceTmdbStatus.matched &&
                (candidate.tmdbId ?? 0) > 0 &&
                candidate.mediaType != null &&
                _compatibleFileRecord(item, candidate)
            ? candidate
            : null;
        final type = _indexedType(item);
        final metadata = current?.metadata;
        final id = item.tmdbId ?? file?.tmdbId;
        final record = current?.sourceId == item.sourceId &&
                current?.workKey == item.workKey &&
                (id == null || metadata?.id == id) &&
                (metadata == null ||
                    (type ?? file?.mediaType ?? metadata.mediaType) ==
                        metadata.mediaType)
            ? current
            : null;
        final mediaType =
            type ?? file?.mediaType ?? record?.metadata?.mediaType;
        final season = mediaType == TmdbMediaType.movie
            ? null
            : CloudMediaGroupingMetadata.seasonNumber(item);
        final isSeries = season != null || mediaType == TmdbMediaType.tv;
        final identity =
            _workGroupingPolicy.matchedGroupKey(work.sourceId, record) ??
                (id == null || id <= 0
                    ? work.workKey
                    : '${item.sourceId}|tmdb|${isSeries ? 'tv' : 'movie'}|$id');
        final section =
            !isSeries || item.episodeMatchPending || season != item.seasonNumber
                ? null
                : record?.status == CloudWorkTmdbStatus.matched &&
                        record!.metadata?.episodeGroups.isNotEmpty == true
                    ? TmdbEpisodeSection.displayFor(
                        record.metadata, season, item.episodeNumber)
                    : _fileSection(file, season, item.episodeNumber);
        final displaySeason = section?.seasonHint ?? season;
        final suffix = section == null ? '' : '|section:${section.displayKey}';
        // 未确认季度的不同篇章常从 01 重新编号，单独保留原始目录。
        final key = !isSeries
            ? identity
            : season == null
                ? '$identity|season:unknown|${p.posix.dirname(item.remotePath)}'
                : '$identity|season:$season$suffix';
        if (displaySeason != null && displaySeason > 0) {
          (regularSeasons[identity] ??= {}).add(displaySeason);
        }
        final aggregate = aggregates.putIfAbsent(
            key,
            () => _CloudWorkAggregate(
                  key: key,
                  identity: identity,
                  season: season,
                  isSeries: isSeries,
                  episodeSection: section,
                ));
        if (aggregate.works.isEmpty ||
            aggregate.works.last.workKey != work.workKey) {
          aggregate.works.add(work);
          if (record != null) aggregate.records.add(record);
        }
        if (file != null) aggregate.considerFile(file);
        if (item.episodeMatchPending ||
            !_trustedEpisodeMatch(item, record, file, current)) {
          aggregate.unverified.add(item);
        }
        if (record == null && metadata != null) {
          aggregate.conflictingRoot = true;
          if (file == null && metadata.mediaType != mediaType) {
            aggregate.conflictingType = true;
            if (metadata.id == item.tmdbId) aggregate.ambiguousId = true;
          }
        }
        aggregate.items.add(item);
      }
    }
    final groups = <CloudResourceMediaGroup>[];
    for (final aggregate in aggregates.values) {
      final representative = _representativeWork(aggregate);
      final seasonItems = aggregate.items;
      final record =
          _mergeWorkRecords(representative, aggregate.records, seasonItems);
      final file = aggregate.fileRecord ??
          (record == null && !aggregate.ambiguousId
              ? _indexedRecord(seasonItems,
                  isSeries: aggregate.isSeries,
                  useCache: !aggregate.conflictingRoot)
              : null);
      final title = record?.effectiveTitle(representative.displayTitle) ??
          file?.effectiveTitle ??
          (aggregate.ambiguousId ? null : seasonItems.first.tmdbTitle) ??
          representative.displayTitle;
      final seasonNumber = aggregate.season;
      final displaySeason =
          aggregate.episodeSection?.seasonHint ?? seasonNumber;
      final seasonMetadata = seasonNumber == null
          ? null
          : _seasonMetadata(record, seasonNumber) ??
              file?.seasons
                  .where((s) => s.seasonNumber == seasonNumber)
                  .firstOrNull;
      final videos = _virtualEntries(
        seasonItems,
        labelMovieVariants: !aggregate.isSeries,
        metadata: record?.metadata ??
            file?.toMetadata(matchConfidence: file.verifiedConfidence ?? 0),
        unverified: aggregate.unverified,
        section: aggregate.episodeSection,
        seriesTitle: title,
      );
      final indexed = {
        for (final item in seasonItems)
          '${item.remoteId}|${item.remotePath}': item
      };
      final versions = seasonNumber == null
          ? const <CloudResourceVersionGroup>[]
          : _buildEpisodeVersions(
              videos,
              originFor: (video) {
                final item = indexed[_entryKey(video)]!;
                return '${item.sourceId}|${item.workRootId ?? item.workRootPath ?? item.workKey}';
              },
              directoryFor: (video) =>
                  _versionDirectory(indexed[_entryKey(video)]!),
              sharingIdentity: (video) {
                final item = indexed[_entryKey(video)]!;
                if (aggregate.unverified.contains(item)) return null;
                final id = item.tmdbId ?? record?.metadata?.id ?? file?.tmdbId;
                if (id == null || id <= 0) return null;
                return '${item.sourceId}|$id|$seasonNumber|${_contentDirectory(_versionDirectory(item))}';
              },
            );
      final count = _uniqueEpisodeCount(seasonItems);
      final onlyFirst = displaySeason == 1 &&
          regularSeasons[aggregate.identity]?.length == 1 &&
          !aggregate.works.any((work) =>
              work.seasons
                  .where((season) => (season.seasonNumber ?? 0) > 0)
                  .length >
              1);
      final group = CloudResourceMediaGroup(
        stableKey: aggregate.key,
        workKey: representative.workKey,
        workKeys:
            aggregate.works.map((work) => work.workKey).toList(growable: false),
        displayName: !aggregate.isSeries || onlyFirst
            ? title
            : switch (displaySeason) {
                null => '$title 待确认',
                0 => '$title 特别篇',
                _ => '$title 第 $displaySeason 季',
              },
        seriesName: title,
        isSeries: aggregate.isSeries,
        seasonNumber: seasonNumber,
        episodeSection: aggregate.episodeSection,
        videos: videos,
        seasons: [
          if (aggregate.isSeries)
            CloudResourceSeasonGroup(
              seasonNumber: seasonNumber,
              videos: videos,
              uniqueEpisodeCount: count,
              metadata: seasonMetadata,
              versions: versions,
            )
        ],
        record: file,
        uniqueEpisodeCount: count,
        workRecord: record,
        seasonMetadata: seasonMetadata,
        isWorkScoped: true,
        workSearchTitles: [
          for (final work in aggregate.works) ...[
            work.remoteName,
            ...work.titleCandidates
          ],
          for (final item in seasonItems) ...[
            item.remoteName,
            item.displayName
          ],
        ],
        hasPendingEpisodes: seasonItems.any((item) => item.episodeMatchPending),
        hasConflictingWork: aggregate.conflictingType,
        versions: versions,
      );
      groups.add(group);
    }
    groups.sort((first, second) {
      final title = first.seriesName.toLowerCase().compareTo(
            second.seriesName.toLowerCase(),
          );
      if (title != 0) return title;
      return (first.displaySeasonNumber ?? -1)
          .compareTo(second.displaySeasonNumber ?? -1);
    });
    return CloudResourceCollection(groups: groups);
  }

  CloudWorkIdentity _syntheticWork(List<CloudMediaIndexItem> items) {
    final anchor = items.firstWhere(
      (item) => item.seriesName.trim().isNotEmpty,
      orElse: () => items.first,
    );
    final workKey = anchor.workKey!;
    final rootPath = anchor.workRootPath?.trim().isNotEmpty == true
        ? anchor.workRootPath!.trim()
        : p.posix.dirname(anchor.remotePath);
    final rootName = anchor.remoteName.trim().isNotEmpty
        ? anchor.remoteName.trim()
        : p.basename(rootPath);
    final displayTitle = <String?>[
      anchor.seriesName,
      anchor.tmdbTitle,
      anchor.tmdbOriginalTitle,
      rootName,
      anchor.name,
    ].map((value) => value?.trim() ?? '').firstWhere(
          (value) => value.isNotEmpty,
          orElse: () => workKey,
        );
    final titleCandidates = <String>{};
    final seasonNumbers = <int>{};
    for (final item in items) {
      for (final value in <String?>[
        item.seriesName,
        item.tmdbTitle,
        item.tmdbOriginalTitle,
        item.remoteName,
        item.displayName,
        item.name,
      ]) {
        final normalized = value?.trim() ?? '';
        if (normalized.isNotEmpty) titleCandidates.add(normalized);
      }
      final season = item.seasonNumber;
      if (season != null && season >= 0) seasonNumbers.add(season);
    }
    final sortedSeasons = seasonNumbers.toList()..sort();
    return CloudWorkIdentity(
      sourceId: anchor.sourceId,
      workKey: workKey,
      root: CloudFileEntry(
        id: anchor.workRootId?.trim().isNotEmpty == true
            ? anchor.workRootId!.trim()
            : workKey,
        remotePath: rootPath.isEmpty ? '/' : rootPath,
        name: rootName.isEmpty ? displayTitle : rootName,
        size: 0,
        modifiedAt: anchor.modifiedAt,
        isDirectory: true,
      ),
      remoteName: rootName.isEmpty ? displayTitle : rootName,
      displayTitle: displayTitle,
      titleCandidates: titleCandidates.toList(growable: false),
      seasons: <CloudSeasonIdentity>[
        for (final season in sortedSeasons)
          CloudSeasonIdentity(
            workKey: workKey,
            seasonNumber: season,
            displayName: '$displayTitle 第 $season 季',
            remoteDirectories: const <CloudFileEntry>[],
            episodes: const <CloudEpisodeIdentity>[],
          ),
      ],
    );
  }

  List<CloudFileEntry> _virtualEntries(
    List<CloudMediaIndexItem> items, {
    bool labelMovieVariants = false,
    TmdbMetadata? metadata,
    required TmdbEpisodeSection? section,
    required Set<CloudMediaIndexItem> unverified,
    required String seriesTitle,
  }) {
    final sorted = List<CloudMediaIndexItem>.from(items)
      ..sort((first, second) {
        final season = (first.seasonNumber ?? -1).compareTo(
          second.seasonNumber ?? -1,
        );
        if (season != 0) return season;
        final episode = (section?.byEpisode[first.episodeNumber]?.ordinal ??
                first.episodeNumber ??
                -1)
            .compareTo(
          section?.byEpisode[second.episodeNumber]?.ordinal ??
              second.episodeNumber ??
              -1,
        );
        if (episode != 0) return episode;
        return first.remotePath.compareTo(second.remotePath);
      });
    final duplicateCounts = <int, int>{};
    for (final item in sorted) {
      final episode = item.episodeNumber;
      if (!item.episodeMatchPending &&
          item.seasonNumber != null &&
          episode != null) {
        duplicateCounts[episode] = (duplicateCounts[episode] ?? 0) + 1;
      }
    }
    final duplicateIndexes = <int, int>{};
    var movieVariantIndex = 0;
    return sorted.map((item) {
      var displayName = _episodeDisplayName(
        item,
        metadata,
        seriesTitle: seriesTitle,
        section: section,
      );
      final episode = item.episodeNumber;
      String? variantLabel;
      if (!item.episodeMatchPending &&
          episode != null &&
          (duplicateCounts[episode] ?? 0) > 1) {
        final index = (duplicateIndexes[episode] ?? 0) + 1;
        duplicateIndexes[episode] = index;
        final summary = _releaseSummary(item);
        if (summary.isNotEmpty || !unverified.contains(item)) {
          variantLabel = summary.isEmpty ? '版本 $index' : summary;
          final extension = p.extension(displayName);
          final base = p.basenameWithoutExtension(displayName);
          displayName = '$base [$variantLabel]$extension';
        }
      } else if (episode == null && labelMovieVariants && sorted.length > 1) {
        movieVariantIndex++;
        final summary = _releaseSummary(item);
        variantLabel = summary.isEmpty ? '版本 $movieVariantIndex' : summary;
        final extension = p.extension(displayName);
        final base = p.basenameWithoutExtension(displayName);
        displayName = '$base [$variantLabel]$extension';
      }
      return CloudFileEntry(
        id: item.remoteId,
        remotePath: item.remotePath,
        name: displayName,
        size: item.size,
        modifiedAt: item.modifiedAt,
        isDirectory: false,
        seasonNumber: item.seasonNumber,
        episodeNumber: item.episodeNumber,
        variantLabel: variantLabel,
        releaseTags: item.releaseTags,
      );
    }).toList(growable: false);
  }

  String _episodeDisplayName(
    CloudMediaIndexItem item,
    TmdbMetadata? metadata, {
    required String seriesTitle,
    required TmdbEpisodeSection? section,
  }) {
    if (item.episodeMatchPending ||
        (item.manualEpisodeOverride && item.episodeNumber == null)) {
      return item.remoteName;
    }
    final episode = item.episodeNumber;
    if (item.seasonNumber == null && episode != null) return item.remoteName;
    final effectiveTitle = seriesTitle.trim();
    final title = effectiveTitle.isNotEmpty
        ? effectiveTitle
        : metadata?.title.trim() ?? item.tmdbTitle?.trim() ?? '';
    if (episode == null || episode <= 0 || title.isEmpty) {
      return item.displayName;
    }
    final info = section?.byEpisode[episode];
    final episodeName = info?.episode.name ??
        _episodeName(
          metadata,
          item.seasonNumber,
          episode,
        );
    return const TmdbEpisodeTitleResolver().resolveWithExtension(
      seriesTitle: title,
      seasonNumber: section?.seasonHint ?? item.seasonNumber,
      episodeNumber: info?.ordinal ?? episode,
      episodeName: episodeName,
      originalFileName: item.displayName,
    );
  }

  String? _episodeName(
    TmdbMetadata? metadata,
    int? seasonNumber,
    int? episodeNumber,
  ) {
    if (metadata == null || seasonNumber == null || episodeNumber == null) {
      return null;
    }
    for (final season in metadata.seasons) {
      if (season.seasonNumber != seasonNumber) continue;
      for (final episode in season.episodes) {
        if (episode.episodeNumber == episodeNumber &&
            episode.name.trim().isNotEmpty) {
          return episode.name;
        }
      }
    }
    return null;
  }

  String _releaseSummary(CloudMediaIndexItem item) {
    final tags = item.releaseTags;
    return <String?>[
      tags.resolution,
      tags.bitrate,
      tags.source,
      tags.codec,
      ...tags.dynamicRange,
      ...tags.audio,
      ...tags.subtitles,
    ].whereType<String>().where((value) => value.trim().isNotEmpty).join(' ');
  }

  int _uniqueEpisodeCount(List<CloudMediaIndexItem> items) {
    final known = items.where(
        (item) => !item.episodeMatchPending && item.episodeNumber != null);
    return known.map((item) => item.episodeNumber).toSet().length +
        items.length -
        known.length;
  }

  TmdbSeasonMetadata? _seasonMetadata(
    CloudWorkTmdbRecord? record,
    int seasonNumber,
  ) {
    for (final season in record?.seasons ?? const <TmdbSeasonMetadata>[]) {
      if (season.seasonNumber == seasonNumber) return season;
    }
    return null;
  }

  static String? _matchedGroupKey(
    String sourceId,
    CloudResourceTmdbRecord? record,
  ) {
    final tmdbId = record?.tmdbId;
    final mediaType = record?.mediaType;
    if (record?.status != CloudResourceTmdbStatus.matched ||
        tmdbId == null ||
        tmdbId <= 0 ||
        mediaType == null) {
      return null;
    }
    return '$sourceId|tmdb|${mediaType.name}|$tmdbId';
  }

  static TmdbMediaType? _indexedType(CloudMediaIndexItem item) =>
      switch (item.mediaType) {
        CloudMediaType.movie => TmdbMediaType.movie,
        CloudMediaType.episode ||
        CloudMediaType.series ||
        CloudMediaType.special =>
          TmdbMediaType.tv,
        CloudMediaType.unknown =>
          item.seasonNumber != null || item.episodeNumber != null
              ? TmdbMediaType.tv
              : null,
      };

  static bool _compatibleFileRecord(
      CloudMediaIndexItem item, CloudResourceTmdbRecord record) {
    final type = _indexedType(item);
    return (item.tmdbId == null || item.tmdbId == record.tmdbId) &&
        (type == null || record.mediaType == null || type == record.mediaType);
  }

  static bool _trustedFileMatch(CloudResourceTmdbRecord record) {
    final score = record.matchConfidence;
    return record.status == CloudResourceTmdbStatus.matched &&
        record.mediaType == TmdbMediaType.tv &&
        (record.tmdbMatchOrigin == TmdbMatchOrigin.manual ||
            (score != null && score >= .8 && score <= 1));
  }

  static TmdbEpisodeSection? _fileSection(
      CloudResourceTmdbRecord? record, int? season, int? episode) {
    if (record == null ||
        record.status != CloudResourceTmdbStatus.matched ||
        record.episodeGroups.isEmpty) {
      return null;
    }
    return TmdbEpisodeSection.displayFor(
        record.toMetadata(matchConfidence: record.verifiedConfidence ?? 0),
        season,
        episode);
  }

  static bool _trustedEpisodeMatch(
    CloudMediaIndexItem item,
    CloudWorkTmdbRecord? record,
    CloudResourceTmdbRecord? file,
    CloudWorkTmdbRecord? root,
  ) {
    if (item.seasonNumber == null) return false;
    if (file != null && _trustedFileMatch(file)) return true;
    if (record != null) {
      final metadata = record.metadata;
      return record.status == CloudWorkTmdbStatus.matched &&
          metadata != null &&
          metadata.id > 0 &&
          metadata.mediaType == TmdbMediaType.tv &&
          (record.tmdbMatchOrigin == TmdbMatchOrigin.manual ||
              (metadata.matchConfidence >= .8 &&
                  metadata.matchConfidence <= 1));
    }
    // 旧版文件索引可独立保存已匹配的 TMDB 编号；冲突或低分记录不能借此升级为确认。
    return (item.tmdbId ?? 0) > 0 &&
        (item.manualEpisodeOverride || (file == null && root == null));
  }

  // 只读兼容早期只写文件索引的人工映射。绝不把所属正剧的海报缓存借给独立作品。
  static CloudResourceTmdbRecord? _indexedRecord(
    List<CloudMediaIndexItem> items, {
    required bool isSeries,
    required bool useCache,
  }) {
    final item = items
        .where((item) =>
            (item.tmdbId ?? 0) > 0 && item.tmdbTitle?.trim().isNotEmpty == true)
        .firstOrNull;
    if (item == null) return null;
    return CloudResourceTmdbRecord(
      sourceId: item.sourceId,
      remoteId: item.remoteId,
      remotePath: item.remotePath,
      displayName: item.displayName,
      resourceKind: CloudResourceKind.standaloneVideo,
      status: CloudResourceTmdbStatus.matched,
      checkedAt: item.modifiedAt ??
          DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      tmdbId: item.tmdbId,
      title: item.tmdbTitle,
      mediaType: isSeries ? TmdbMediaType.tv : TmdbMediaType.movie,
      originalTitle: item.tmdbOriginalTitle,
      genres: item.tmdbGenres,
      overview: item.tmdbOverview,
      rating: item.tmdbRating,
      posterUrl: item.tmdbPosterUrl,
      backdropUrl: item.tmdbBackdropUrl,
      posterCachePath: useCache ? item.posterCachePath : null,
    );
  }

  CloudWorkIdentity _representativeWork(_CloudWorkAggregate aggregate) {
    // 同根下可能另有不属于本组的匹配，代表作品必须从本组已核实的记录中选。
    final keys = aggregate.records
        .where((r) =>
            r.status == CloudWorkTmdbStatus.matched && r.metadata != null)
        .map((r) => r.workKey)
        .toSet();
    return aggregate.works.firstWhere((work) => keys.contains(work.workKey),
        orElse: () => aggregate.works.first);
  }

  CloudWorkTmdbRecord? _mergeWorkRecords(
    CloudWorkIdentity representative,
    List<CloudWorkTmdbRecord> records,
    List<CloudMediaIndexItem> items,
  ) {
    if (records.isEmpty) return null;
    final matched = records
        .where(
          (record) =>
              record.status == CloudWorkTmdbStatus.matched &&
              record.metadata != null,
        )
        .toList(growable: false);
    if (matched.isEmpty) return records.first;

    final base = matched.reduce((first, second) {
      final firstPriority = _workRecordPriority(first);
      final secondPriority = _workRecordPriority(second);
      return secondPriority > firstPriority ? second : first;
    });
    final metadata = base.metadata!;
    final genres = <String>[];
    final seasonsByNumber = <int, TmdbSeasonMetadata>{};
    final seasonOwners = <int, Set<String>>{};
    for (final item in items) {
      final number = CloudMediaGroupingMetadata.seasonNumber(item);
      final key = item.workKey;
      if (number != null && key != null) {
        seasonOwners.putIfAbsent(number, () => <String>{}).add(key);
      }
    }
    final ownedSeasons = <int>{};
    for (final record in matched) {
      final current = record.metadata!;
      for (final genre in current.genres) {
        final normalized = genre.trim();
        if (normalized.isNotEmpty && !genres.contains(normalized)) {
          genres.add(normalized);
        }
      }
      for (final season in current.seasons) {
        final previous = seasonsByNumber[season.seasonNumber];
        final owned =
            seasonOwners[season.seasonNumber]?.contains(record.workKey) == true;
        seasonsByNumber[season.seasonNumber] = previous == null
            ? season
            : owned && !ownedSeasons.contains(season.seasonNumber)
                ? _mergeSeasonMetadata(season, previous)
                : _mergeSeasonMetadata(previous, season);
        if (owned) ownedSeasons.add(season.seasonNumber);
      }
    }
    final seasons = seasonsByNumber.values.toList(growable: false)
      ..sort(
        (first, second) => first.seasonNumber.compareTo(second.seasonNumber),
      );
    final mergedMetadata = metadata.copyWith(
      genres: genres,
      seasons: seasons,
    );
    final customTitle = matched
        .map((record) => record.scrapeTitleOverride?.trim())
        .whereType<String>()
        .firstWhere(
          (value) => value.isNotEmpty,
          orElse: () => '',
        );
    final checkedAt = matched
        .map((record) => record.checkedAt)
        .reduce((first, second) => first.isAfter(second) ? first : second);
    final posterCachePath = matched
        .where((record) => record.metadata?.posterUrl == metadata.posterUrl)
        .map((record) => record.posterCachePath?.trim())
        .whereType<String>()
        .firstWhere(
          (value) => value.isNotEmpty,
          orElse: () => '',
        );
    final origin = matched.any(
      (record) => record.tmdbMatchOrigin == TmdbMatchOrigin.manual,
    )
        ? TmdbMatchOrigin.manual
        : base.tmdbMatchOrigin;
    return CloudWorkTmdbRecord.matched(
      sourceId: representative.sourceId,
      workKey: representative.workKey,
      workRootId: representative.root.id,
      workRootPath: representative.root.remotePath,
      remoteName: representative.remoteName,
      metadata: mergedMetadata,
      checkedAt: checkedAt,
      scrapeTitleOverride: customTitle.isEmpty ? null : customTitle,
      posterCachePath: posterCachePath.isEmpty ? null : posterCachePath,
      tmdbMatchOrigin: origin,
      tmdbRuleVersion: matched
          .map((record) => record.tmdbRuleVersion)
          .reduce((first, second) => first < second ? first : second),
    );
  }

  static int _workRecordPriority(CloudWorkTmdbRecord record) {
    final customTitle = record.scrapeTitleOverride?.trim();
    if (customTitle != null && customTitle.isNotEmpty) return 2;
    if (record.tmdbMatchOrigin == TmdbMatchOrigin.manual) return 1;
    return 0;
  }

  static TmdbSeasonMetadata _mergeSeasonMetadata(
    TmdbSeasonMetadata primary,
    TmdbSeasonMetadata fallback,
  ) {
    // 同一作品的季号也可能在目录调整后复用，身份冲突时不能混用旧季的海报和集名。
    if (primary.id > 0 && fallback.id > 0 && primary.id != fallback.id) {
      return primary;
    }
    return primary.copyWith(
      name: primary.name.trim().isNotEmpty ? primary.name : fallback.name,
      episodeCount: primary.episodeCount > 0
          ? primary.episodeCount
          : fallback.episodeCount,
      overview: primary.overview?.trim().isNotEmpty == true
          ? primary.overview
          : fallback.overview,
      airDate: primary.airDate?.trim().isNotEmpty == true
          ? primary.airDate
          : fallback.airDate,
      posterUrl: primary.posterUrl?.trim().isNotEmpty == true
          ? primary.posterUrl
          : fallback.posterUrl,
      posterCachePath: primary.posterCachePath?.trim().isNotEmpty == true
          ? primary.posterCachePath
          : primary.posterUrl?.trim().isNotEmpty == true &&
                  primary.posterUrl != fallback.posterUrl
              ? null
              : fallback.posterCachePath,
      episodes: _mergeEpisodes(primary.episodes, fallback.episodes),
    );
  }

  static List<TmdbEpisodeMetadata> _mergeEpisodes(
    List<TmdbEpisodeMetadata> primary,
    List<TmdbEpisodeMetadata> fallback,
  ) {
    final byNumber = <int, TmdbEpisodeMetadata>{
      for (final episode in fallback) episode.episodeNumber: episode,
    };
    for (final episode in primary) {
      final previous = byNumber[episode.episodeNumber];
      byNumber[episode.episodeNumber] = previous == null ||
              (episode.id > 0 && previous.id > 0 && episode.id != previous.id)
          ? episode
          : episode.copyWith(
              name:
                  episode.name.trim().isNotEmpty ? episode.name : previous.name,
              overview: episode.overview?.trim().isNotEmpty == true
                  ? episode.overview
                  : previous.overview,
              airDate: episode.airDate?.trim().isNotEmpty == true
                  ? episode.airDate
                  : previous.airDate,
              stillUrl: episode.stillUrl?.trim().isNotEmpty == true
                  ? episode.stillUrl
                  : previous.stillUrl,
              rating: episode.rating ?? previous.rating,
            );
    }
    final result = byNumber.values.toList(growable: false)
      ..sort(
        (first, second) => first.episodeNumber.compareTo(second.episodeNumber),
      );
    return result;
  }
}

List<String> _normalizedWorkKeys(String primary, List<String>? values) {
  final result = <String>[];
  for (final value in <String>[primary, ...?values]) {
    final normalized = value.trim();
    if (normalized.isNotEmpty && !result.contains(normalized)) {
      result.add(normalized);
    }
  }
  return List<String>.unmodifiable(result);
}

class _CloudWorkAggregate {
  _CloudWorkAggregate(
      {required this.key,
      required this.identity,
      required this.season,
      required this.isSeries,
      required this.episodeSection});

  final String key;
  final String identity;
  final int? season;
  final TmdbEpisodeSection? episodeSection;
  final bool isSeries;
  final List<CloudWorkIdentity> works = <CloudWorkIdentity>[];
  final List<CloudMediaIndexItem> items = <CloudMediaIndexItem>[];
  final List<CloudWorkTmdbRecord> records = <CloudWorkTmdbRecord>[];
  final Set<CloudMediaIndexItem> unverified = {};
  bool conflictingRoot = false;
  bool conflictingType = false;
  bool ambiguousId = false;
  CloudResourceTmdbRecord? fileRecord;

  void considerFile(CloudResourceTmdbRecord candidate) {
    final current = fileRecord;
    if (current != null) {
      final manual = current.tmdbMatchOrigin == TmdbMatchOrigin.manual;
      final nextManual = candidate.tmdbMatchOrigin == TmdbMatchOrigin.manual;
      if (manual != nextManual
          ? manual
          : !candidate.checkedAt.isAfter(current.checkedAt)) {
        return;
      }
    }
    fileRecord = candidate;
  }
}

class _CloudResourceCandidate {
  const _CloudResourceCandidate({
    required this.entry,
    required this.resourceKey,
    required this.identity,
    required this.record,
    required this.indexed,
    required this.preserveName,
    required this.episodeSection,
  });

  final CloudFileEntry entry;
  final String resourceKey;
  final CloudSeriesEpisodeIdentity? identity;
  final CloudResourceTmdbRecord? record;
  final CloudMediaIndexItem? indexed;
  final bool preserveName;
  final TmdbEpisodeSection? episodeSection;

  int? get season => entry.seasonNumber ?? identity?.seasonNumber;
  String scopedKey(String base) {
    if (identity == null &&
        record?.mediaType != TmdbMediaType.tv &&
        indexed?.mediaType != CloudMediaType.episode &&
        indexed?.mediaType != CloudMediaType.special &&
        entry.seasonNumber == null &&
        entry.episodeNumber == null) {
      return base;
    }
    // 保留旧版第一季的收藏、分类与观看记录键。
    if (season == null) {
      return '$base|season:unknown|${p.posix.dirname(entry.remotePath)}';
    }
    final scoped = season == 1 ? base : '$base|season:$season';
    return episodeSection == null
        ? scoped
        : '$scoped|section:${episodeSection!.displayKey}';
  }
}

class _CloudResourceMediaGroupBuilder {
  _CloudResourceMediaGroupBuilder({
    required this.stableKey,
    required this.episodeSection,
    required this.seriesName,
    required this.isSeries,
  });

  final String stableKey;
  final TmdbEpisodeSection? episodeSection;
  final String seriesName;
  final bool isSeries;
  final List<CloudFileEntry> videos = <CloudFileEntry>[];
  final preserveNames = <String>{};
  final sharingIdentities = <String, String>{};
  final Map<String, CloudSeriesEpisodeIdentity?> identities =
      <String, CloudSeriesEpisodeIdentity?>{};
  CloudResourceTmdbRecord? record;
  int _recordPriority = -1;

  void considerRecord(CloudResourceTmdbRecord? candidate) {
    final priority = _priority(candidate);
    if (candidate == null ||
        identical(candidate, record) ||
        priority < _recordPriority) {
      return;
    }
    if (priority == _recordPriority && record != null) {
      final first = videos.first;
      final number =
          first.seasonNumber ?? identities[_entryKey(first)]?.seasonNumber;
      int named(CloudResourceTmdbRecord value) => value.seasons
          .where((season) => season.seasonNumber == number)
          .expand((season) => season.episodes)
          .where((episode) => episode.name.trim().isNotEmpty)
          .length;
      final delta = named(candidate) - named(record!);
      if (delta < 0 ||
          (delta == 0 && !candidate.checkedAt.isAfter(record!.checkedAt))) {
        return;
      }
    }
    record = candidate;
    _recordPriority = priority;
  }

  CloudResourceMediaGroup build() {
    videos.sort(_compareVideos);
    for (var index = 0; index < videos.length; index += 1) {
      videos[index] = _withTmdbEpisodeTitle(videos[index]);
    }
    final season = isSeries ? _buildSeason() : null;
    final number = season?.seasonNumber;
    final title = record?.customTitle ?? record?.title ?? seriesName;
    return CloudResourceMediaGroup(
      stableKey: stableKey,
      seriesName: seriesName,
      displayName: switch (episodeSection?.seasonHint ?? number) {
        0 => '$title 特别篇',
        null when isSeries => '$title 待确认',
        final value? when value > 1 => '$title 第 $value 季',
        _ => title,
      },
      isSeries: isSeries,
      seasonNumber: number,
      episodeSection: episodeSection,
      seasonMetadata: season?.metadata,
      uniqueEpisodeCount: season?.uniqueEpisodeCount,
      videos: videos,
      seasons: [if (season != null) season],
      versions: season?.versions,
      record: record,
      hasPendingEpisodes: preserveNames.isNotEmpty,
    );
  }

  // 仅补充展示名与解析出的季集号，播放、字幕和刮削仍以原始路径定位。
  CloudFileEntry _withTmdbEpisodeTitle(CloudFileEntry entry) {
    if (preserveNames.contains(_entryKey(entry))) return entry;
    final identity = identities[_entryKey(entry)];
    final seasonNumber = entry.seasonNumber ?? identity?.seasonNumber;
    final episodeNumber = entry.episodeNumber ?? identity?.episodeNumber;
    var displayName = entry.name;
    final current = record;
    if (current != null &&
        current.status == CloudResourceTmdbStatus.matched &&
        episodeNumber != null &&
        episodeNumber > 0) {
      final info = episodeSection?.byEpisode[episodeNumber];
      final name = info?.episode.name ??
          _episodeName(current.seasons, seasonNumber, episodeNumber);
      if (name != null || info != null) {
        displayName = const TmdbEpisodeTitleResolver().resolveWithExtension(
          seriesTitle: current.effectiveTitle,
          seasonNumber: episodeSection?.seasonHint ?? seasonNumber,
          episodeNumber: info?.ordinal ?? episodeNumber,
          episodeName: name,
          originalFileName: entry.name,
        );
      }
    }
    if (displayName == entry.name &&
        seasonNumber == entry.seasonNumber &&
        episodeNumber == entry.episodeNumber) {
      return entry;
    }
    return CloudFileEntry(
      id: entry.id,
      remotePath: entry.remotePath,
      name: displayName,
      size: entry.size,
      modifiedAt: entry.modifiedAt,
      isDirectory: entry.isDirectory,
      seasonNumber: seasonNumber,
      episodeNumber: episodeNumber,
      variantLabel: entry.variantLabel,
      releaseTags: entry.releaseTags,
      isShared: entry.isShared,
      sharedFromVersionLabel: entry.sharedFromVersionLabel,
      playbackVersionKey: entry.playbackVersionKey,
    );
  }

  String? _episodeName(
    List<TmdbSeasonMetadata> seasons,
    int? seasonNumber,
    int episodeNumber,
  ) {
    if (seasonNumber == null) return null;
    for (final season in seasons) {
      if (season.seasonNumber != seasonNumber) continue;
      for (final episode in season.episodes) {
        if (episode.episodeNumber == episodeNumber &&
            episode.name.trim().isNotEmpty) {
          return episode.name;
        }
      }
    }
    return null;
  }

  CloudResourceSeasonGroup _buildSeason() {
    final number = videos.first.seasonNumber;
    final metadata =
        record?.seasons.where((s) => s.seasonNumber == number).firstOrNull;
    final numbers = videos.map((video) => video.episodeNumber).nonNulls.toSet();
    return CloudResourceSeasonGroup(
      seasonNumber: number,
      videos: videos,
      uniqueEpisodeCount:
          numbers.length + videos.where((v) => v.episodeNumber == null).length,
      metadata: metadata,
      versions: number == null
          ? const []
          : _buildEpisodeVersions(videos,
              originFor: (_) => stableKey,
              sharingIdentity: (video) => sharingIdentities[_entryKey(video)]),
    );
  }

  int _compareVideos(CloudFileEntry first, CloudFileEntry second) {
    if (!isSeries) return _compareEntriesByName(first, second);
    final firstIdentity = identities[_entryKey(first)];
    final secondIdentity = identities[_entryKey(second)];
    final season = (firstIdentity?.seasonNumber ?? (1 << 30))
        .compareTo(secondIdentity?.seasonNumber ?? (1 << 30));
    if (season != 0) return season;
    final episode = (episodeSection?.byEpisode[first.episodeNumber]?.ordinal ??
            first.episodeNumber ??
            firstIdentity?.episodeNumber ??
            (1 << 30))
        .compareTo(episodeSection?.byEpisode[second.episodeNumber]?.ordinal ??
            second.episodeNumber ??
            secondIdentity?.episodeNumber ??
            (1 << 30));
    return episode != 0 ? episode : _compareEntriesByName(first, second);
  }

  static int _priority(CloudResourceTmdbRecord? candidate) {
    if (candidate == null) return -1;
    final customTitle = candidate.customTitle?.trim();
    if (customTitle != null && customTitle.isNotEmpty) return 2;
    if (candidate.status == CloudResourceTmdbStatus.matched) return 1;
    return 0;
  }

  static int _compareEntriesByName(
    CloudFileEntry first,
    CloudFileEntry second,
  ) =>
      first.name.toLowerCase().compareTo(second.name.toLowerCase());
}

String _entryKey(CloudFileEntry entry) => '${entry.id}|${entry.remotePath}';

List<CloudResourceVersionGroup> _buildEpisodeVersions(
  List<CloudFileEntry> videos, {
  required String Function(CloudFileEntry) originFor,
  String Function(CloudFileEntry)? directoryFor,
  required String? Function(CloudFileEntry) sharingIdentity,
}) {
  // 季度和作品已经在上层分组。目录或规格本身不能作为版本证据。
  final seen = <int>{};
  var overlap = false;
  for (final video in videos) {
    if (video.isShared || video.sharedFromVersionLabel != null) continue;
    final number = video.episodeNumber;
    if (number != null && number > 0 && !seen.add(number)) overlap = true;
  }
  if (!overlap) return const [];
  final identities = <String, String>{};
  for (final video in videos) {
    final identity = sharingIdentity(video);
    if (identity == null) return const [];
    identities[_entryKey(video)] = identity;
  }
  final roots = <String, List<CloudFileEntry>>{};
  final specsByEntry = {
    for (final video in videos) _entryKey(video): _versionSpecs(video)
  };
  for (final video in videos) {
    roots.putIfAbsent(originFor(video), () => []).add(video);
  }
  final buckets = <String, List<CloudFileEntry>>{};
  for (final root in roots.entries) {
    final directories = <String, List<CloudFileEntry>>{};
    final episodeDirectories = <int, Set<String>>{};
    for (final video in root.value) {
      final directory = directoryFor?.call(video) ??
          p.posix.dirname(video.remotePath.replaceAll('\\', '/'));
      directories.putIfAbsent(directory, () => []).add(video);
      final number = video.episodeNumber;
      if (number != null && number > 0) {
        episodeDirectories.putIfAbsent(number, () => {}).add(directory);
      }
    }
    final splitDirectories =
        episodeDirectories.values.any((dirs) => dirs.length > 1);
    for (final directory
        in (splitDirectories ? directories : {'': root.value}).entries) {
      final prefix = '${root.key}|directory:${directory.key}';
      final byEpisode = <int, List<CloudFileEntry>>{};
      for (final video in directory.value) {
        final number = video.episodeNumber;
        if (number != null && number > 0) {
          byEpisode.putIfAbsent(number, () => []).add(video);
        }
      }
      // 仅同集的明确规格冲突触发拆版，单集缺标签不建立新版本。
      final dimensions = <int>[];
      for (var index = 0; index < 8; index++) {
        if (byEpisode.values.any((entries) =>
            entries
                .map((video) => specsByEntry[_entryKey(video)]![index])
                .where((value) => value.isNotEmpty)
                .toSet()
                .length >
            1)) {
          dimensions.add(index);
        }
      }
      final known = <String, List<CloudFileEntry>>{};
      final unspecified = <CloudFileEntry>[];
      for (final video in directory.value) {
        final specs = specsByEntry[_entryKey(video)]!;
        final signature = dimensions.map((index) => specs[index]).join('|');
        if (dimensions.any((index) => specs[index].isEmpty)) {
          unspecified.add(video);
        } else {
          known.putIfAbsent(signature, () => []).add(video);
        }
      }
      if (known.isEmpty) {
        // 规格互相缺失、没有完整签名时不猜测所属版本。
        buckets['$prefix|spec:'] = directory.value;
        continue;
      }
      final signatures = known.keys.toList()..sort();
      for (final video in unspecified) {
        final specs = specsByEntry[_entryKey(video)]!;
        final compatible = signatures.where((signature) {
          final values = signature.split('|');
          return List.generate(dimensions.length, (index) => index).every(
            (index) =>
                specs[dimensions[index]].isEmpty ||
                specs[dimensions[index]] == values[index],
          );
        });
        known[compatible.firstOrNull ?? signatures.first]!.add(video);
      }
      for (final signature in signatures) {
        buckets['$prefix|spec:$signature'] = known[signature]!;
      }
    }
  }
  if (buckets.length < 2) return const [];
  // 每个版本都要有与另一份文件相同的有效集号。单独存放的互补集不单列版本。
  final owners = <int, Set<String>>{};
  for (final bucket in buckets.entries) {
    for (final video in bucket.value) {
      if (video.isShared || video.sharedFromVersionLabel != null) continue;
      final number = video.episodeNumber;
      if (number != null && number > 0) {
        (owners[number] ??= {}).add(bucket.key);
      }
    }
  }
  final proven = owners.values
      .where((keys) => keys.length > 1)
      .expand((keys) => keys)
      .toSet();
  if (proven.length < 2) return const [];
  final isolated = buckets.keys.where((key) => !proven.contains(key)).toList()
    ..sort();
  if (isolated.isNotEmpty) {
    final targets = proven.toList()..sort();
    for (final key in isolated) {
      final files = buckets[key]!;
      final identity = identities[_entryKey(files.first)];
      // 独立篇章或未编号文件没有可确认的归属，保留平铺列表以免丢失入口。
      final target = targets
          .where((target) => buckets[target]!
              .every((v) => identities[_entryKey(v)] == identity))
          .firstOrNull;
      if (target == null ||
          files.any((v) =>
              (v.episodeNumber ?? 0) <= 0 ||
              identities[_entryKey(v)] != identity)) {
        return const [];
      }
      buckets[target]!.addAll(files);
      buckets.remove(key);
    }
  }
  final keys = buckets.keys.toList()..sort();
  final labels = <String, String>{};
  for (var index = 0; index < keys.length; index++) {
    final key = keys[index];
    final directory = key.split('|directory:').last.split('|spec:').first;
    final spec = key.split('|spec:').last.replaceAll('|', ' · ');
    final own = buckets[key]!.where((video) => !video.isShared);
    final folders = own
        .map((video) =>
            directoryFor?.call(video) ??
            p.posix.dirname(video.remotePath.replaceAll('\\', '/')))
        .toSet();
    final folder = directory.isNotEmpty ? directory : folders.singleOrNull;
    final resolutions = own
        .map((video) => specsByEntry[_entryKey(video)]!.first)
        .where((value) => value.isNotEmpty)
        .toSet();
    final resolution = resolutions.singleOrNull;
    labels[key] = [
      '版本 ${index + 1}',
      if (folder != null && folder != '/' && folder != '.')
        p.posix.basename(folder),
      if (resolution != null && !spec.contains(resolution)) resolution,
      if (spec.isNotEmpty) spec,
    ].join(' · ');
  }
  return [
    for (final key in keys)
      CloudResourceVersionGroup(
        key: key,
        label: labels[key]!,
        videos: () {
          final ownNumbers =
              buckets[key]!.map((video) => video.episodeNumber).toSet();
          final identity = buckets[key]!
              .map((v) => identities[_entryKey(v)])
              .toSet()
              .singleOrNull;
          final shared = <int, (String, CloudFileEntry)>{};
          if (identity != null) {
            for (final owner in keys) {
              if (owner == key) continue;
              // 仅有第三个版本同时与双方重叠，不能证明双方可以直接互相补集。
              if (!buckets[owner]!.any((video) =>
                  (video.episodeNumber ?? 0) > 0 &&
                  ownNumbers.contains(video.episodeNumber) &&
                  identities[_entryKey(video)] == identity)) {
                continue;
              }
              for (final video in buckets[owner]!) {
                final number = video.episodeNumber;
                if (number == null ||
                    number <= 0 ||
                    ownNumbers.contains(number) ||
                    identities[_entryKey(video)] != identity) {
                  continue;
                }
                final previous = shared[number];
                if (previous == null ||
                    video.remotePath.compareTo(previous.$2.remotePath) < 0 ||
                    (video.remotePath == previous.$2.remotePath &&
                        video.id.compareTo(previous.$2.id) < 0)) {
                  shared[number] = (owner, video);
                }
              }
            }
          }
          final selected = [
            for (final video in buckets[key]!) (key, video),
            ...shared.values
          ];
          final entries = <CloudFileEntry>[
            for (final (owner, video) in selected)
              CloudFileEntry(
                id: video.id,
                remotePath: video.remotePath,
                name: video.name,
                size: video.size,
                modifiedAt: video.modifiedAt,
                isDirectory: video.isDirectory,
                seasonNumber: video.seasonNumber,
                episodeNumber: video.episodeNumber,
                variantLabel: video.variantLabel,
                releaseTags: video.releaseTags,
                playbackVersionKey: key,
                isShared: owner != key,
                sharedFromVersionLabel: owner == key ? null : labels[owner],
              ),
          ]..sort((first, second) {
              final number = (first.episodeNumber ?? (1 << 30))
                  .compareTo(second.episodeNumber ?? (1 << 30));
              if (number != 0) return number;
              final path = first.remotePath.compareTo(second.remotePath);
              return path != 0 ? path : first.id.compareTo(second.id);
            });
          return entries;
        }(),
      ),
  ];
}

List<String> _versionSpecs(CloudFileEntry video) {
  final tags = video.releaseTags;
  final originalTags = const MediaNameAnalyzer()
      .analyze(
        p.posix.basename(video.remotePath.replaceAll('\\', '/')),
        isDirectory: false,
      )
      .releaseTags;
  String normalize(String? value) {
    final token =
        (value ?? '').toUpperCase().replaceAll(RegExp(r'[\s._-]'), '');
    return switch (token) {
      '4K' || 'UHD' => '2160P',
      'H265' || 'X265' => 'HEVC',
      'H264' || 'X264' => 'AVC',
      _ => token,
    };
  }

  final ranges = (tags.dynamicRange.isNotEmpty
          ? tags.dynamicRange
          : originalTags.dynamicRange)
      .map(normalize)
      .toSet()
      .toList()
    ..sort();
  String normalizeList(List<String> values) {
    final sorted = values.map(normalize).toSet().toList()..sort();
    return sorted.join('+');
  }

  return [
    normalize(tags.resolution ?? originalTags.resolution),
    normalize(tags.source ?? originalTags.source),
    normalize(tags.codec ?? originalTags.codec),
    ranges.isEmpty ? '普通' : ranges.join('+'),
    normalize(tags.releaseGroup ?? originalTags.releaseGroup),
    normalize(tags.bitrate ?? originalTags.bitrate),
    normalizeList(tags.audio.isNotEmpty ? tags.audio : originalTags.audio),
    normalizeList(
        tags.subtitles.isNotEmpty ? tags.subtitles : originalTags.subtitles),
  ];
}

String _contentDirectory(String path) {
  final name = p.posix.basename(path);
  // 只忽略可识别的版本标记，保留篇章名，避免把各自从第一集开始的目录互补。
  return const MediaNameAnalyzer()
      .cleanReleaseTokens(name)
      .replaceAll(
          RegExp(
              r'^(?:[a-z]|版本[ ._-]*[a-z0-9]+|s\d+|season[ ._-]*\d+|第[零〇一二三四五六七八九十\d]+季)$',
              caseSensitive: false),
          '')
      .trim()
      .toLowerCase();
}

String _versionDirectory(CloudMediaIndexItem item) {
  final parent = p.posix.dirname(item.remotePath.replaceAll('\\', '/'));
  final root = item.workRootPath?.replaceAll('\\', '/');
  if (root == null || !p.posix.isWithin(root, parent)) return parent;
  final parts = p.posix.split(p.posix.relative(parent, from: root));
  // 按版本目录归并其下的季度、逐集子目录，避免一套资源被拆成很多版本。
  final versionParts = parts
      .where((part) => !RegExp(
            r'^(?:S\d+|Season[ ._-]*\d+|第?[\d一二三四五六七八九十]+季)$',
            caseSensitive: false,
          ).hasMatch(part))
      .toList();
  return versionParts.isEmpty ? root : p.posix.join(root, versionParts.first);
}

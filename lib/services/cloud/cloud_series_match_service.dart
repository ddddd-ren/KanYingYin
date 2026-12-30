import 'package:kanyingyin/modules/cloud/cloud_media_index_item.dart';
import 'package:kanyingyin/modules/cloud/cloud_resource_tmdb_record.dart';
import 'package:kanyingyin/modules/cloud/cloud_series_match_rule.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/repositories/cloud_media_index_repository.dart';
import 'package:kanyingyin/repositories/cloud_resource_tmdb_repository.dart';
import 'package:kanyingyin/repositories/cloud_series_match_rule_repository.dart';
import 'package:kanyingyin/services/cloud/cloud_episode_binding.dart';
import 'package:kanyingyin/services/cloud/cloud_remote_ref.dart';
import 'package:kanyingyin/services/cloud/cloud_resource_tmdb_service.dart';
import 'package:kanyingyin/services/cloud/cloud_series_identity_resolver.dart';
import 'package:kanyingyin/services/local_video_file_types.dart';

class CloudSeriesPropagationResult {
  CloudSeriesPropagationResult({
    required this.eligible,
    required this.ruleSaved,
    required List<CloudResourceTmdbRecord> records,
    required this.indexSyncFailures,
    required List<CloudResourceTmdbTarget> pendingIndexSyncTargets,
  })  : records = List<CloudResourceTmdbRecord>.unmodifiable(records),
        pendingIndexSyncTargets = List<CloudResourceTmdbTarget>.unmodifiable(
          pendingIndexSyncTargets,
        );

  const CloudSeriesPropagationResult.notEligible()
      : eligible = false,
        ruleSaved = true,
        records = const <CloudResourceTmdbRecord>[],
        indexSyncFailures = 0,
        pendingIndexSyncTargets = const <CloudResourceTmdbTarget>[];

  final bool eligible;
  final bool ruleSaved;
  final List<CloudResourceTmdbRecord> records;
  final int indexSyncFailures;
  final List<CloudResourceTmdbTarget> pendingIndexSyncTargets;
}

class CloudSeriesRuleApplication {
  const CloudSeriesRuleApplication({
    required this.record,
    required this.metadata,
    required this.indexSynced,
  });

  final CloudResourceTmdbRecord record;
  final TmdbMetadata metadata;
  final bool indexSynced;
}

class CloudSeriesMatchService {
  CloudSeriesMatchService({
    required CloudSeriesMatchRuleRepository ruleRepository,
    required CloudResourceTmdbRepository recordRepository,
    required CloudMediaIndexRepository indexRepository,
    CloudSeriesIdentityResolver? identityResolver,
    int Function()? minRecognizedVideoSizeBytesProvider,
    DateTime Function()? now,
  })  : _ruleRepository = ruleRepository,
        _recordRepository = recordRepository,
        _indexRepository = indexRepository,
        _identityResolver = identityResolver ?? CloudSeriesIdentityResolver(),
        _minRecognizedVideoSizeBytesProvider =
            minRecognizedVideoSizeBytesProvider ??
                (() => LocalVideoFileTypes.minRecognizedVideoSizeBytes),
        _now = now ?? DateTime.now;

  final CloudSeriesMatchRuleRepository _ruleRepository;
  final CloudResourceTmdbRepository _recordRepository;
  final CloudMediaIndexRepository _indexRepository;
  final CloudSeriesIdentityResolver _identityResolver;
  final int Function() _minRecognizedVideoSizeBytesProvider;
  final DateTime Function() _now;

  CloudSeriesEpisodeIdentity? identityFor(CloudResourceTmdbTarget target) {
    final size = target.size;
    if (target.resourceKind != CloudResourceKind.standaloneVideo ||
        size == null) {
      return null;
    }
    return _identityResolver.resolve(
      sourceId: target.sourceId,
      remotePath: target.remote.path,
      size: size,
      minSizeBytes: _minRecognizedVideoSizeBytesProvider(),
    );
  }

  Future<CloudSeriesPropagationResult> learnAndPropagate({
    required CloudResourceTmdbTarget anchor,
    required CloudResourceTmdbRecord anchorRecord,
    required List<CloudResourceTmdbTarget> candidates,
    required Map<String, CloudResourceTmdbRecord> existingRecords,
    required String language,
  }) async {
    final anchorIdentity = identityFor(anchor);
    if (anchorIdentity == null ||
        anchorRecord.status != CloudResourceTmdbStatus.matched ||
        anchorRecord.mediaType != TmdbMediaType.tv) {
      return const CloudSeriesPropagationResult.notEligible();
    }
    final metadata = _metadataFromRecord(anchorRecord, language: language);
    if (metadata == null) {
      return const CloudSeriesPropagationResult.notEligible();
    }
    final indexed = await _indexRepository.getBySource(anchor.sourceId);
    try {
      CloudEpisodeBinding.checkTargetCatalog(indexed, metadata, anchor.remote);
    } on CloudEpisodeCatalogConflict {
      return const CloudSeriesPropagationResult.notEligible();
    }
    final indexedByKey = {for (final item in indexed) _key(item): item};
    final anchorItem = indexedByKey[anchor.stableKey];
    final originals = {
      for (final record in await _recordRepository.getBySource(anchor.sourceId))
        record.stableKey: record,
    };
    final effectiveCandidatesByKey = <String, CloudResourceTmdbTarget>{
      for (final target in _targetsFromIndex(
        items: indexed,
        existingRecords: existingRecords,
      ))
        target.stableKey: target,
      for (final target in candidates) target.stableKey: target,
    };
    final rule = CloudSeriesMatchRule(
      sourceId: anchorIdentity.sourceId,
      parentPath: anchorIdentity.parentPath,
      normalizedSeriesName: anchorIdentity.normalizedSeriesName,
      numberingPattern: CloudSeriesIdentityResolver.numberingPattern(anchor.remote.path),
      metadata: metadata,
      posterCachePath: anchorRecord.posterCachePath,
      updatedAt: _now(),
    );
    var ruleSaved = true;
    try {
      await _ruleRepository.upsert(rule);
    } on Object {
      ruleSaved = false;
    }

    final propagationEntries = <_PropagationEntry>[];
    for (final target in effectiveCandidatesByKey.values) {
      if (target.stableKey == anchor.stableKey) continue;
      final identity = identityFor(target);
      final item = indexedByKey[target.stableKey];
      if (identity?.stableKey != anchorIdentity.stableKey ||
          !rule.accepts(target.remote.path) ||
          item?.manualEpisodeOverride == true ||
          item?.tmdbId != null ||
          item?.workKey != anchorItem?.workKey ||
          _mustPreserve(originals[target.stableKey], target) ||
          _mustPreserve(existingRecords[target.stableKey], target)) {
        continue;
      }
      propagationEntries.add(
        _PropagationEntry(
          target: target,
          record: _matchedRecord(
            target: target,
            metadata: metadata,
            posterCachePath: anchorRecord.posterCachePath,
          ),
        ),
      );
    }
    final conflicts = await _recordRepository.patchRecords(
      {for (final entry in propagationEntries) entry.record.stableKey: entry.record},
      originals: {
        for (final entry in propagationEntries)
          entry.record.stableKey: originals[entry.record.stableKey],
      },
      skipConflicts: true,
    );
    propagationEntries.removeWhere((entry) => conflicts.contains(entry.record.stableKey));
    final records = [for (final entry in propagationEntries) entry.record];
    final keys = records.map((record) => record.stableKey).toSet();
    final pendingTargets = <CloudResourceTmdbTarget>[];
    if (keys.isNotEmpty) {
      try {
        await _indexRepository.updateMatchingBatch(
          anchor.sourceId,
          (item) => item.workKey == anchorItem?.workKey &&
              ((_key(item) == anchor.stableKey &&
                  (item.tmdbId == null || item.tmdbId == metadata.id)) ||
                  (keys.contains(_key(item)) && item.tmdbId == null &&
                      !item.manualEpisodeOverride)),
          (items) => CloudEpisodeBinding.sync(items, metadata, anchorRecord.posterCachePath,
              preserveExisting: true),
        );
      } on Object {
        pendingTargets.addAll(propagationEntries.map((entry) => entry.target));
      }
    }
    return CloudSeriesPropagationResult(
      eligible: true,
      ruleSaved: ruleSaved,
      records: records,
      indexSyncFailures: pendingTargets.length,
      pendingIndexSyncTargets: pendingTargets,
    );
  }

  Future<CloudSeriesRuleApplication?> applyRule({
    required CloudResourceTmdbTarget target,
    CloudResourceTmdbRecord? existingRecord,
  }) async {
    if (_mustPreserve(existingRecord, target)) return null;
    final identity = identityFor(target);
    if (identity == null) return null;
    final rule = await _ruleRepository.get(identity.stableKey);
    if (rule == null || rule.metadata.mediaType != TmdbMediaType.tv ||
        !rule.accepts(target.remote.path)) {
      return null;
    }
    final original = await _recordRepository.get(target.stableKey);
    if (_mustPreserve(original, target)) return null;
    final indexed = await _indexRepository.getBySource(target.sourceId);
    try {
      CloudEpisodeBinding.checkTargetCatalog(indexed, rule.metadata, target.remote);
    } on CloudEpisodeCatalogConflict {
      return null;
    }
    if (indexed.any((item) => _key(item) == target.stableKey &&
        (item.tmdbId != null || item.manualEpisodeOverride))) {
      return null;
    }
    final record = _matchedRecord(
      target: target,
      metadata: rule.metadata,
      posterCachePath: rule.posterCachePath,
    );
    final conflicts = await _recordRepository.patchRecords(
      {record.stableKey: record}, originals: {record.stableKey: original},
      skipConflicts: true,
    );
    if (conflicts.isNotEmpty) return null;
    final indexSynced = await syncRecordToIndex(
      target: target,
      record: record,
      fullMetadata: rule.metadata,
    );
    return CloudSeriesRuleApplication(
      record: record,
      metadata: rule.metadata,
      indexSynced: indexSynced,
    );
  }

  Future<bool> syncRecordToIndex({
    required CloudResourceTmdbTarget target,
    required CloudResourceTmdbRecord record,
    TmdbMetadata? fullMetadata,
  }) async {
    final metadata = fullMetadata ?? _metadataFromRecord(record, language: 'zh-CN');
    if (metadata == null) return false;
    try {
      await _indexRepository.updateMatchingBatch(
        target.sourceId,
        (item) => _key(item) == target.stableKey &&
            (item.tmdbId == null || item.tmdbId == metadata.id) &&
            !item.manualEpisodeOverride,
        (items) => CloudEpisodeBinding.sync(items, metadata, record.posterCachePath,
            preserveExisting: true),
      );
      return true;
    } on Object {
      return false;
    }
  }

  bool _mustPreserve(
    CloudResourceTmdbRecord? existing,
    CloudResourceTmdbTarget target,
  ) {
    final existingCustom = existing?.customTitle?.trim();
    final targetCustom = target.customTitle?.trim();
    return existing?.status == CloudResourceTmdbStatus.matched ||
        existing?.status == CloudResourceTmdbStatus.conflict ||
        (existingCustom != null && existingCustom.isNotEmpty) ||
        (targetCustom != null && targetCustom.isNotEmpty);
  }

  static String _key(CloudMediaIndexItem item) => cloudResourceTmdbKey(
      sourceId: item.sourceId, remoteId: item.remoteId, remotePath: item.remotePath);

  List<CloudResourceTmdbTarget> _targetsFromIndex({
    required List<CloudMediaIndexItem> items,
    required Map<String, CloudResourceTmdbRecord> existingRecords,
  }) {
    return items
        .where(
      (item) =>
          item.mediaType == CloudMediaType.episode ||
          item.episodeNumber != null,
    )
        .map(
      (item) {
        final key = cloudResourceTmdbKey(
          sourceId: item.sourceId,
          remoteId: item.remoteId,
          remotePath: item.remotePath,
        );
        final existing = existingRecords[key];
        return CloudResourceTmdbTarget(
          sourceId: item.sourceId,
          remote: CloudRemoteRef(
            id: item.remoteId,
            path: item.remotePath,
          ),
          displayName: item.name,
          resourceKind: CloudResourceKind.standaloneVideo,
          customTitle: existing?.customTitle,
          matchingTitle: item.seriesName,
          matchingSeasonNumber: item.seasonNumber,
          matchingEpisodeNumber: item.episodeNumber,
          size: item.size,
        );
      },
    ).toList(growable: false);
  }

  CloudResourceTmdbRecord _matchedRecord({
    required CloudResourceTmdbTarget target,
    required TmdbMetadata metadata,
    required String? posterCachePath,
  }) {
    final targetSeason = identityFor(target)?.seasonNumber;
    return CloudResourceTmdbRecord.matched(
      sourceId: target.sourceId,
      remoteId: target.remote.id,
      remotePath: target.remote.path,
      displayName: target.displayName,
      resourceKind: target.resourceKind,
      metadata: metadata.copyWith(
        episodeGroups: const [],
        seasons: [
          for (final season in metadata.seasons)
            if (season.seasonNumber == targetSeason)
              season
            else
              season.copyWith(episodes: const []),
        ],
      ),
      checkedAt: _now(),
      posterCachePath: posterCachePath,
      customTitle: target.customTitle,
    );
  }

  static TmdbMetadata? _metadataFromRecord(
    CloudResourceTmdbRecord record, {
    required String language,
  }) {
    return record.toMetadata(matchConfidence: 1)?.copyWith(language: language);
  }
}

class _PropagationEntry {
  const _PropagationEntry({required this.target, required this.record});

  final CloudResourceTmdbTarget target;
  final CloudResourceTmdbRecord record;
}

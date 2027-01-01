import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:kanyingyin/modules/cloud/cloud_file_entry.dart';
import 'package:kanyingyin/modules/cloud/cloud_media_index_item.dart';
import 'package:kanyingyin/modules/cloud/cloud_media_tree.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/services/local_video_file_types.dart';
import 'package:kanyingyin/services/tmdb/tmdb_episode_section.dart';

/// 一次确认对应的实际文件。虚拟作品键和旧目录键隔离，不改变网盘路径。
class CloudWorkSelection {
  CloudWorkSelection(Iterable<CloudMediaIndexItem> items, {this.pendingSection})
      : files = List.unmodifiable(items) {
    if (files.isEmpty ||
        files.any((file) => file.sourceId != files.first.sourceId) ||
        _byFile.length != files.length) {
      throw StateError('所选文件为空、重复或不属于同一来源');
    }
  }

  final List<CloudMediaIndexItem> files;
  // 仅用于核对重新加载的编排，原始文件和旧索引仍按原值校验。
  final TmdbEpisodeSection? pendingSection;
  late final _byFile = {
    for (final file in files) (file.remoteId, file.remotePath): file,
  };
  String get sourceId => files.first.sourceId;

  bool contains(CloudMediaIndexItem file) =>
      file.sourceId == sourceId &&
      _byFile.containsKey((file.remoteId, file.remotePath));

  void verify(List<CloudMediaIndexItem> current) {
    if (current.length != files.length ||
        current
                .map((file) => (file.remoteId, file.remotePath))
                .toSet()
                .length !=
            files.length ||
        current.any((file) {
          final old = _byFile[(file.remoteId, file.remotePath)];
          return old == null ||
              old.sourceId != file.sourceId ||
              old.remoteName != file.remoteName ||
              old.size != file.size ||
              old.modifiedAt != file.modifiedAt ||
              old.workKey != file.workKey ||
              old.tmdbId != file.tmdbId ||
              old.mediaType != file.mediaType ||
              old.seasonNumber != file.seasonNumber ||
              old.episodeNumber != file.episodeNumber ||
              old.absoluteEpisodeNumber != file.absoluteEpisodeNumber ||
              old.manualEpisodeOverride != file.manualEpisodeOverride ||
              old.episodeMatchPending != file.episodeMatchPending;
        })) {
      throw StateError('文件或匹配资料已变化，请重新选择');
    }
  }

  CloudWorkIdentity forCandidate(TmdbMetadata metadata) {
    final identities = files
        .map((file) => jsonEncode([file.remoteId, file.remotePath]))
        .toList()
      ..sort();
    final digest = sha256.convert(utf8.encode(jsonEncode(identities)));
    final key =
        '$sourceId|work|bound-${metadata.mediaType.name}-${metadata.id}|$digest';
    return _work(files, key, metadata.title, metadata.mediaType);
  }

  /// 目录树按扫描指纹缓存。单独投影已经确认的归属，避免旧树再次带上拆出的文件。
  static CloudMediaTree applyToTree(
    CloudMediaTree tree,
    Iterable<CloudMediaIndexItem> items,
    int threshold,
  ) {
    final detached = {
      for (final file in items)
        if (file.sourceId == tree.sourceId && file.hasSavedMatch)
          (file.remoteId, file.remotePath): file,
    };
    if (detached.isEmpty) return tree;
    // 新规则可能把已刮削的旧文件归入另一部作品。只重建归属变化的部分。
    for (final work in tree.works) {
      void check(CloudFileEntry entry) {
        final id = (entry.id, entry.remotePath);
        if (detached[id]?.workKey == work.workKey) detached.remove(id);
      }

      work.standaloneVideos.forEach(check);
      for (final season in work.seasons) {
        for (final episode in season.episodes) {
          check(episode.entry);
        }
      }
    }
    if (detached.isEmpty) return tree;
    final pending =
        detached.values.map((file) => file.workKey).nonNulls.toSet();
    final byWork = <String, List<CloudMediaIndexItem>>{};
    for (final file in items) {
      final key = file.workKey;
      if (file.sourceId == tree.sourceId &&
          key != null &&
          key.isNotEmpty &&
          pending.contains(key) &&
          LocalVideoFileTypes.isRecognizedVideoSize(file.size,
              minSizeBytes: threshold)) {
        (byWork[key] ??= []).add(file);
      }
    }
    bool keep(CloudFileEntry file) =>
        !detached.containsKey((file.id, file.remotePath));
    final works = <CloudWorkIdentity>[];
    final originals = <String, CloudWorkIdentity>{};
    for (final work in tree.works) {
      if (byWork.containsKey(work.workKey)) {
        originals[work.workKey] = work;
        continue;
      }
      if (work.standaloneVideos.every(keep) &&
          work.seasons.every((season) =>
              season.episodes.every((episode) => keep(episode.entry)))) {
        works.add(work);
        continue;
      }
      final standalone = work.standaloneVideos.where(keep).toList();
      final seasons = <CloudSeasonIdentity>[];
      for (final season in work.seasons) {
        final episodes = season.episodes.where((e) => keep(e.entry)).toList();
        if (episodes.isEmpty) continue;
        seasons.add(CloudSeasonIdentity(
          workKey: season.workKey,
          seasonNumber: season.seasonNumber,
          displayName: season.displayName,
          remoteDirectories: season.remoteDirectories,
          episodes: episodes,
          year: season.year,
        ));
      }
      if (seasons.isEmpty && standalone.isEmpty) continue;
      works.add(CloudWorkIdentity(
        sourceId: work.sourceId,
        workKey: work.workKey,
        root: work.root,
        remoteName: work.remoteName,
        displayTitle: work.displayTitle,
        titleCandidates: work.titleCandidates,
        seasons: seasons,
        standaloneVideos: standalone,
        standaloneReleaseTags: work.standaloneReleaseTags,
      ));
    }
    for (final entry in byWork.entries) {
      final first = entry.value.first;
      works.add(_work(
        entry.value,
        entry.key,
        first.tmdbTitle ?? first.seriesName,
        first.mediaType == CloudMediaType.movie
            ? TmdbMediaType.movie
            : TmdbMediaType.tv,
        original: originals[entry.key],
      ));
    }
    return CloudMediaTree(
      sourceId: tree.sourceId,
      works: works,
      ignored: tree.ignored,
      conflicts: tree.conflicts.where((c) => keep(c.entry)).toList(),
    );
  }

  static CloudWorkIdentity _work(List<CloudMediaIndexItem> files, String key,
      String title, TmdbMediaType type,
      {CloudWorkIdentity? original}) {
    final seasons = <int?, List<CloudEpisodeIdentity>>{};
    final videos = <CloudFileEntry>[];
    for (final file in files) {
      final entry = CloudFileEntry(
        id: file.remoteId,
        remotePath: file.remotePath,
        name: file.remoteName,
        size: file.size,
        modifiedAt: file.modifiedAt,
        isDirectory: false,
        releaseTags: file.releaseTags,
      );
      videos.add(entry);
      if (type == TmdbMediaType.movie) continue;
      (seasons[file.seasonNumber] ??= []).add(CloudEpisodeIdentity(
        entry: entry,
        remoteName: file.remoteName,
        displayName: file.displayName,
        seasonNumber: file.seasonNumber,
        episodeNumber: file.episodeNumber,
        releaseTags: file.releaseTags,
      ));
    }
    return CloudWorkIdentity(
      sourceId: files.first.sourceId,
      workKey: key,
      root: original?.root ?? videos.first,
      remoteName: original?.remoteName ?? videos.first.name,
      displayTitle: original?.displayTitle ?? title,
      titleCandidates: original?.titleCandidates ?? [title],
      standaloneVideos: type == TmdbMediaType.movie ? videos : const [],
      seasons: [
        for (final season in seasons.entries)
          CloudSeasonIdentity(
            workKey: key,
            seasonNumber: season.key,
            displayName: title,
            remoteDirectories: const [],
            episodes: season.value,
          ),
      ],
    );
  }
}

import 'package:kanyingyin/features/library/application/library_versions.dart';
import 'package:kanyingyin/features/library/application/media_library_category.dart';
import 'package:kanyingyin/features/library/application/media_library_classification.dart';
import 'package:kanyingyin/modules/cloud/cloud_file_entry.dart';
import 'package:kanyingyin/modules/cloud/cloud_resource_tmdb_record.dart';
import 'package:kanyingyin/modules/cloud/cloud_source.dart';
import 'package:kanyingyin/modules/cloud/cloud_work_tmdb_record.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resource_collection.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resources_controller.dart';
import 'package:kanyingyin/services/cloud/cloud_media_library.dart';
import 'package:kanyingyin/services/cloud/cloud_source_badge.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_subject.dart';

part 'cloud_wall_display.dart';

enum CloudWallSort {
  title('名称'),
  recent('最近更新'),
  size('文件大小');

  const CloudWallSort(this.label);
  final String label;
}

/// 保留卡片原属的账号和分组。合并只建立引用，不构造跨来源播放列表。
class CloudWallResource {
  CloudWallResource(this.owner, this.group, {this.seasonResource})
      : source = owner.selectedSource!;
  final CloudWallResource? seasonResource;
  final CloudResourcesController owner;
  final CloudSource source;
  final CloudResourceMediaGroup group;
  late final String label = source.badgeForPath(group.anchor.remotePath);
  String get description => source.badgeDescription(label);
  late final MediaLibrarySeries? series = owner.visibleSeriesForGroup(group);
  late final List<LibraryVersion> versions = _versions();

  // 分集卡使用临时展示键。保存偏好时还原到同一季度的版本，补集也按所选版本记忆。
  String preferenceKey(LibraryVersion version) {
    final parent = seasonResource;
    if (parent == null) return version.key;
    final episode = version.episodes.firstOrNull;
    if (episode == null) return version.key;
    final matching = parent.versions.where((candidate) => candidate.episodes
        .any((file) =>
            file.playbackVersionKey == episode.playbackVersionKey &&
            file.remoteId == episode.remoteId &&
            file.remotePath == episode.remotePath));
    return matching.singleOrNull?.key ?? version.key;
  }

  LibraryVersion? versionForPlaybackKey(String? key) => key == null
      ? null
      : versions
          .where((version) =>
              version.episodes.firstOrNull?.playbackVersionKey == key)
          .singleOrNull;

  List<LibraryVersion> _versions() {
    final item = series;
    if (item == null) return const [];
    if (seasonResource != null &&
        item.versions.isEmpty &&
        item.episodes.length > 1) {
      return [
        for (final episode in item.episodes)
          LibraryVersion(item, episode.name, [episode],
              '${episode.stableId}|${episode.remotePath}')
      ];
    }
    if (item.mediaType == TmdbMediaType.movie &&
        item.episodes.length > 1 &&
        item.versions.isEmpty) {
      return [
        for (final episode in item.episodes)
          LibraryVersion(item, episode.name, [episode],
              '${episode.stableId}|${episode.remotePath}')
      ];
    }
    return LibraryVersionIndex.versionsOf(item);
  }

  late final String title =
      (group.record?.effectiveTitle ?? group.displayName).toLowerCase();
  late final int size =
      group.videos.fold<int>(0, (total, file) => total + file.size);
  late final int updated = group.videos.fold<int>(0, (latest, file) {
    final time = file.modifiedAt?.millisecondsSinceEpoch ?? 0;
    return time > latest ? time : latest;
  });

  bool matchesCategory(String? category) {
    if (category == null) return true;
    final item = series;
    if (item == null) return false;
    final state = owner.classificationStates[item.key];
    final result = const MediaClassificationResolver()
        .resolve(item, state: state, mode: owner.classificationMode);
    // 综艺由题材判断，待确认的建议不能当作已经归类的节目。
    if (category == MediaLibraryCategory.variety.label ||
        result.categories.isNotEmpty ||
        state?.categoryOverride != null ||
        owner.classificationMode == MediaClassificationMode.manual) {
      return result.categories.contains(category);
    }
    return result.categorySuggestions
        .any((suggestion) => suggestion.label == category);
  }

  // 旧版网盘刮削把选中候选的默认值 0 写入了已匹配记录。仅在原始作品
  // 独立匹配、身份完整时兼容这个缺失值，不修改存档或放宽实际的低分匹配。
  bool _verified(CloudWorkTmdbRecord? record, TmdbMetadata metadata) {
    final original = record?.metadata;
    if (record == null ||
        record.status != CloudWorkTmdbStatus.matched ||
        record.sourceId != source.id ||
        original == null ||
        original.id != metadata.id ||
        original.mediaType != metadata.mediaType ||
        original.title.trim().isEmpty) {
      return false;
    }
    final score = original.matchConfidence;
    if (!score.isFinite || score < 0 || score > 1) return false;
    if (record.tmdbMatchOrigin == TmdbMatchOrigin.manual || score >= 0.8) {
      return true;
    }
    if (score != 0 || record.tmdbRuleVersion > 5) return false;
    if (record.tmdbMatchOrigin == TmdbMatchOrigin.automatic) return true;
    // 更早的记录没有标注匹配方式，需有完整的分季集数佐证。
    final season = group.seasonNumber;
    if (season == null || original.mediaType != TmdbMediaType.tv) return false;
    final count = original.seasons
        .where((item) => item.seasonNumber == season)
        .firstOrNull
        ?.episodeCount;
    final numbers = group.videos.map((video) => video.episodeNumber).toSet();
    return count != null &&
        count > 0 &&
        numbers.length == count &&
        numbers.every((n) => n != null && n >= 1 && n <= count);
  }

  // 跨季只比较经过同一套来源、置信度和季集校验的剧目身份。
  late final ({String identity, String versionKey})? _match = _verifiedMatch();
  String? get mergeKey => _match?.versionKey;

  ({String identity, String versionKey})? _verifiedMatch() {
    final item = series;
    if (item == null ||
        item.episodes.isEmpty ||
        group.hasPendingEpisodes ||
        group.hasConflictingWork) {
      return null;
    }
    final work = group.workRecord;
    final legacy = group.record;
    String? identity;
    if (work != null &&
        work.status == CloudWorkTmdbStatus.matched &&
        work.sourceId == source.id) {
      final metadata = item.tmdbMetadata;
      if (metadata == null ||
          metadata.id <= 0 ||
          metadata.mediaType != item.mediaType ||
          !_verified(work, metadata)) {
        return null;
      }
      identity = 'tmdb:${metadata.mediaType.name}:${metadata.id}';
      // 同盘分组可能通过片名继承资料。跨盘合并前逐一检查原作品是否已确认。
      for (final key in group.workKeys) {
        final original = owner.workTmdbRecords[key];
        if (!_verified(original, metadata)) return null;
      }
    } else if (work == null &&
        legacy?.status == CloudResourceTmdbStatus.matched &&
        legacy?.sourceId == source.id &&
        legacy?.verifiedConfidence != null &&
        (legacy?.tmdbId ?? 0) > 0 &&
        legacy?.mediaType == item.mediaType &&
        legacy?.title?.trim().isNotEmpty == true) {
      for (final video in group.videos) {
        final record = owner.tmdbRecords[cloudResourceTmdbKey(
            sourceId: source.id,
            remoteId: video.id,
            remotePath: video.remotePath)];
        if (record?.verifiedConfidence == null ||
            record?.sourceId != source.id ||
            record?.tmdbId != legacy?.tmdbId ||
            record?.mediaType != legacy?.mediaType) {
          return null;
        }
      }
      identity = 'tmdb:${legacy!.mediaType!.name}:${legacy.tmdbId}';
    }
    if (identity == null) return null;
    if (item.mediaType == TmdbMediaType.movie) {
      if (group.isSeries ||
          group.seasonNumber != null ||
          item.episodes
              .any((e) => e.seasonNumber != null || e.episodeNumber != null)) {
        return null;
      }
      return (identity: identity, versionKey: identity);
    }
    if (item.mediaType != TmdbMediaType.tv || !group.isSeries) return null;
    final season = group.seasonNumber ?? group.seasonMetadata?.seasonNumber;
    if (season == null ||
        season < 0 ||
        item.episodes
            .any((e) => e.seasonNumber != null && e.seasonNumber != season) ||
        group.seasons.any((part) => part.seasonNumber != season)) {
      return null;
    }
    final numbers = item.episodes.map((e) => e.episodeNumber).toSet();
    if (numbers.any((n) => n == null || n <= 0)) return null;
    final section = group.episodeSection;
    if (section != null) {
      if (section.seasonNumber != season ||
          numbers.any((n) => !section.byEpisode.containsKey(n))) {
        return null;
      }
      identity = '$identity:order:${section.group.id}';
    }
    final ordered = numbers.whereType<int>().toList()..sort();
    final scope = section == null ? '' : ':section:${section.displayKey}';
    return (
      identity: identity,
      versionKey:
          '$identity:season:$season$scope:episodes:${ordered.join(',')}',
    );
  }
}

class CloudWallCard {
  CloudWallCard(this.members, {this.parts = const []});
  // 合集只保留各季卡片的引用，播放、刮削、隐藏等操作必须先选季。
  final List<CloudWallCard> parts;
  bool get isCollection => parts.isNotEmpty;
  bool get isEpisode => first.seasonResource != null;
  Iterable<CloudWallResource> get resources =>
      isCollection ? parts.expand((part) => part.members) : members;
  late final int seasonCount =
      parts.map((part) => part.first.group.displaySeasonNumber).toSet().length;
  late final int episodeCount = _countEpisodes();

  int _countEpisodes() {
    if (!isCollection) return first.group.uniqueEpisodeCount;
    // 各盘同一季的集号可能仅部分重叠，仍保留各自的选集入口。
    final numbers = <(int?, int)>{};
    var unnumbered = 0;
    for (final part in parts) {
      final group = part.first.group;
      final episodes =
          group.videos.map(group.displayEpisodeNumber).nonNulls.toSet();
      numbers.addAll(
          episodes.map((number) => (group.displaySeasonNumber, number)));
      if (group.uniqueEpisodeCount > episodes.length) {
        unnumbered += group.uniqueEpisodeCount - episodes.length;
      }
    }
    return numbers.length + unnumbered;
  }

  late final int totalBytes = isCollection
      ? parts.fold<int>(0, (sum, card) => sum + card.totalBytes)
      : members.fold<int>(0, (sum, item) => sum + item.size);
  String get seriesTitle =>
      first.group.workRecord?.scrapeTitleOverride ??
      first.group.workRecord?.metadata?.title ??
      first.group.record?.customTitle ??
      first.group.record?.title ??
      first.group.seriesName;
  final List<CloudWallResource> members;
  CloudWallResource get first => members.first;
  bool get merged => members.length > 1;
  String get preferenceScope {
    final resource = first.seasonResource ?? first;
    return merged
        ? 'cloud:${resource.mergeKey!.split(':episodes:').first}'
        : 'cloud:source:${resource.source.id}:${resource.group.stableKey}';
  }

  late final List<String> labels =
      resources.map((m) => m.label).toSet().toList();
  String tooltipFor(String label) => resources
      .where((m) => m.label == label)
      .map((m) => m.description)
      .toSet()
      .join('\n');
  late final List<LibraryVersion> versionsForDisplay =
      members.expand((member) => member.versions).toList(growable: false);
  int get versionCount => versionsForDisplay.length;
  bool get unavailable => resources.every((m) => m.owner.unavailable);
  String get commonDetails {
    final ratings = members.map((m) => m.series?.tmdbRating).toSet();
    final years = members
        .map((m) => RegExp(r'^\d{4}')
            .firstMatch(m.series?.tmdbReleaseDate ?? '')
            ?.group(0))
        .toSet();
    return [
      if (ratings.length == 1 && ratings.single != null)
        '${ratings.single!.toStringAsFixed(1)} ★',
      if (first.group.isSeries) '剧集' else '电影',
      if (years.length == 1 && years.single != null) years.single!,
    ].join(' · ');
  }
}

class CloudUnifiedCollection {
  CloudUnifiedCollection(
    Iterable<CloudResourcesController> owners, {
    this.provider,
    this.category,
    this.merge = true,
    this.sort = CloudWallSort.title,
    this.display = CloudWallDisplay.season,
    CloudUnifiedCollection? previous,
  }) {
    final matches = <CloudResourcesController, Set<CloudResourceMediaGroup>>{};
    for (final owner in owners) {
      if (owner.selectedSource == null) continue;
      final collection = owner.collection;
      _collections[owner] = collection;
      if (!identical(collection.base, collection)) {
        matches[owner] = collection.groups.toSet();
      }
    }
    // 仅关键词发生变化时，复用全部来源的排序和已核验的作品身份。
    // 仍然先筛选后合并，避免把另一网盘里未命中的版本带入结果。
    if (previous != null &&
        previous.provider == provider &&
        previous.category == category &&
        previous.sort == sort &&
        previous._collections.length == _collections.length &&
        _collections.entries.every((entry) => identical(
            previous._collections[entry.key]?.base, entry.value.base))) {
      _sortedResources = previous._sortedResources;
      _subtitleKeys = previous._subtitleKeys;
    } else {
      _sortedResources = _sortResources();
    }
    final merged = <String, CloudWallCard>{};
    for (final resource in _sortedResources) {
      if (matches[resource.owner]?.contains(resource.group) == false) continue;
      final identity = merge ? resource.mergeKey : null;
      final existing = merged[identity];
      if (existing != null &&
          !existing.members.any((m) => m.source.id == resource.source.id)) {
        existing.members.add(resource);
      } else {
        final card = CloudWallCard([resource]);
        cards[resource.group] = card;
        if (identity != null) merged.putIfAbsent(identity, () => card);
      }
    }
    if (display != CloudWallDisplay.season) {
      final projected =
          _projectCards(cards.values, display, sort, merge: merge);
      cards.clear();
      for (final card in projected) {
        cards[card.first.group] = card;
      }
    }
    collection = CloudResourceCollection(groups: cards.keys.toList());
  }
  final String? provider;
  final String? category;
  final bool merge;
  final CloudWallSort sort;
  final CloudWallDisplay display;
  final _collections = <CloudResourcesController, CloudResourceCollection>{};
  late final List<CloudWallResource> _sortedResources;

  List<CloudWallResource> _sortResources() {
    final items = <CloudWallResource>[];
    for (final entry in _collections.entries) {
      for (final group in entry.value.base.groups) {
        if (group.videos.isEmpty) continue;
        final resource = CloudWallResource(entry.key, group);
        if ((provider == null || provider == resource.label) &&
            resource.matchesCategory(category)) {
          items.add(resource);
        }
      }
    }
    items.sort((a, b) {
      final order = switch (sort) {
        CloudWallSort.recent => b.updated.compareTo(a.updated),
        CloudWallSort.size => b.size.compareTo(a.size),
        CloudWallSort.title => 0,
      };
      if (order != 0) return order;
      final title = a.title.compareTo(b.title);
      if (title != 0) return title;
      final source = a.source.id.compareTo(b.source.id);
      return source != 0
          ? source
          : a.group.stableKey.compareTo(b.group.stableKey);
    });
    return items;
  }

  // 扫描只更新进度时复用排序、版本和字幕信息，数据变化后按来源集合引用失效。
  bool reusable(List<CloudResourcesController> owners, String? provider,
          String? category, bool merge, CloudWallSort sort,
          [CloudWallDisplay display = CloudWallDisplay.season]) =>
      this.display == display &&
      this.provider == provider &&
      this.category == category &&
      this.merge == merge &&
      this.sort == sort &&
      owners.length == _collections.length &&
      owners.every((owner) => identical(_collections[owner], owner.collection));

  Set<String>? _subtitleKeys;
  Set<String> get subtitleKeys => _subtitleKeys ??= {
        for (final owner in _collections.keys)
          for (final entry in owner.entries)
            if (owner.hasSubtitle(entry))
              cloudResourceTmdbKey(
                  sourceId: owner.selectedSource!.id,
                  remoteId: entry.id,
                  remotePath: entry.remotePath),
      };
  final cards = <CloudResourceMediaGroup, CloudWallCard>{};
  late final CloudResourceCollection collection;
}

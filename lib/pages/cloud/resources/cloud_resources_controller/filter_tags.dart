part of '../cloud_resources_controller.dart';

/// 过滤与集合派生：搜索关键字、流派、自定义标签与可见条目/集合视图。
mixin _CloudFilterTagsMixin on _CloudResourcesControllerBase {
  List<String> get availableGenres => <String>{
        ..._classificationGenres.values.expand((genres) => genres),
        for (final peer in _peers.values) ...peer.availableGenres,
      }.toList()
        ..sort();

  List<MediaLibrarySeries> get _classificationSeries {
    final cached = _classificationSeriesCache;
    if (cached != null) return cached;
    final source = selectedSource;
    if (source == null) return const [];
    final fullCollection = _workTmdbCoordinator != null && _works.isNotEmpty
        ? _collectionGrouper.group(
            items: _indexedItems.values.toList(growable: false),
            works: _works,
            records: tmdbRecords,
            recordsByWorkKey: workTmdbRecords,
            query: '',
          )
        : _collectionGrouper.group(
            sourceId: source.id,
            entries: entries,
            records: tmdbRecords,
            minSizeBytes: _minRecognizedVideoSizeBytesProvider(),
            query: '',
          );
    return _classificationSeriesCache = _mediaLibraryAdapter.convert(
      source: source,
      collection: fullCollection,
      indexedItems: _indexedItems.values,
    );
  }

  CloudResourceMediaGroup? classificationGroupForSeries(
      MediaLibrarySeries series) {
    if (series.sourceId != selectedSource?.id) return null;
    final ids = series.episodes.map((episode) => episode.stableId).toSet();
    // 检查列表使用完整索引的作品身份，不使用当前目录的旧式分组键。
    return _collectionGrouper
        .group(
          sourceId: series.sourceId,
          items: _indexedItems.values
              .where(
                  (item) => ids.contains('${item.sourceId}|${item.remoteId}'))
              .toList(growable: false),
          works: _works,
          records: tmdbRecords,
          recordsByWorkKey: workTmdbRecords,
          query: '',
        )
        .groups
        .where((group) => group.stableKey == series.key)
        .firstOrNull;
  }

  MediaLibrarySeries? classificationSeriesForGroup(
          CloudResourceMediaGroup group) =>
      (_classificationSeriesByKey ??= {
        for (final series in _classificationSeries) series.key: series
      })[group.stableKey];

  MediaLibrarySeries? visibleSeriesForGroup(CloudResourceMediaGroup group) {
    final source = selectedSource;
    if (source == null) return null;
    final complete = classificationSeriesForGroup(group);
    if (complete != null && complete.episodes.length == group.videos.length) {
      return complete;
    }
    // 隐藏和标签筛选不改变作品身份，但版本选择器只能提供当前可见文件。
    return _mediaLibraryAdapter
        .convert(
          source: source,
          collection: CloudResourceCollection(groups: [group]),
          indexedItems: group.videos
              .map(_indexedItemFor)
              .whereType<CloudMediaIndexItem>(),
        )
        .firstOrNull;
  }

  Map<String, List<String>> get _classificationGenres {
    final cached = _classificationGenresCache;
    if (cached != null) return cached;
    final result = <String, List<String>>{};
    for (final series in _classificationSeries) {
      final genres = const MediaClassificationResolver()
          .resolve(
            series,
            state: _classificationStates[series.key],
            mode: classificationMode,
          )
          .genres;
      for (final episode in series.episodes) {
        result[episode.stableId] = genres;
      }
    }
    return _classificationGenresCache = result;
  }

  Iterable<String> _effectiveGenres(CloudMediaIndexItem item) =>
      _classificationGenres['${item.sourceId}|${item.remoteId}'] ?? const [];

  List<String> get availableCustomTags {
    final tags = <String>{
      for (final peer in _peers.values) ...peer.availableCustomTags
    };
    for (final item in _indexedItems.values) {
      tags.addAll(_customTagsForItem(item));
    }
    return tags.toList(growable: false)..sort();
  }

  List<String> get availableTags {
    final tags = <String>{
      ...availableGenres,
      ...availableCustomTags,
    };
    return tags.toList(growable: false)..sort();
  }

  List<CloudMediaIndexItem> get visibleIndexedItems {
    final scopeTree = _directoryScopeTree;
    return _genreFilter
        .apply(
          _indexedItems.values,
          _selectedGenres,
          customTagsFor: _customTagsForItem,
          genresFor: _effectiveGenres,
        )
        .where(
          (item) =>
              !_isHidden(
                sourceId: item.sourceId,
                remoteId: item.remoteId,
                remotePath: item.remotePath,
              ) &&
              scopeTree.contains(
                item.remotePath,
                currentDirectoryScope,
              ),
        )
        .toList(growable: false);
  }

  bool containsPlayableFile(CloudFileEntry entry) =>
      _indexedItemFor(entry) != null && !_isHiddenEntry(entry);

  List<CloudFileEntry> get visibleEntries {
    final matchingIds = query.trim().isEmpty
        ? null
        : collection.groups
            .expand((group) => group.videos)
            .map((entry) => entry.id)
            .toSet();
    final minSizeBytes = _minRecognizedVideoSizeBytesProvider();
    final scopeTree = _directoryScopeTree;
    final filtered = entries
        .where(
          (entry) =>
              !_isHiddenEntry(entry) &&
              LocalVideoFileTypes.isRecognizedVideo(
                entry.name,
                size: entry.size,
                minSizeBytes: minSizeBytes,
              ) &&
              scopeTree.contains(
                entry.remotePath,
                currentDirectoryScope,
              ) &&
              (matchingIds == null || matchingIds.contains(entry.id)),
        )
        .toList(growable: false);
    filtered.sort(
      (first, second) =>
          first.name.toLowerCase().compareTo(second.name.toLowerCase()),
    );
    return filtered;
  }

  CloudResourceCollection get collection {
    final minSizeBytes = _minRecognizedVideoSizeBytesProvider();
    if (_collectionMinSizeBytes != minSizeBytes) {
      if (_collectionMinSizeBytes != null) _invalidateCollection();
      _collectionMinSizeBytes = minSizeBytes;
    }
    final keyword = query.trim().toLowerCase();
    final cached = _collectionCache;
    if (cached != null && _collectionQuery == keyword) return cached;
    final base = _baseCollection ??= _groupVisibleItems(minSizeBytes);
    final result = base.search(keyword);
    _collectionQuery = keyword;
    return _collectionCache = result;
  }

  CloudResourceCollection _groupVisibleItems(int minSizeBytes) {
    if (_workTmdbCoordinator != null && _works.isNotEmpty) {
      final scopedItems = visibleIndexedItems;
      final visibleWorkKeys =
          scopedItems.map((item) => item.workKey).whereType<String>().toSet();
      return _collectionGrouper.group(
        sourceId: selectedSource?.id,
        items: scopedItems,
        works: _works
            .where((work) => visibleWorkKeys.contains(work.workKey))
            .toList(growable: false),
        records: tmdbRecords,
        minSizeBytes: minSizeBytes,
        recordsByWorkKey: workTmdbRecords,
        query: '',
      );
    }
    final scopeTree = _directoryScopeTree;
    return _collectionGrouper.group(
      sourceId: selectedSource?.id ?? '',
      entries: entries
          .where(
            (entry) =>
                !_isHiddenEntry(entry) &&
                _matchesSelectedGenres(entry) &&
                scopeTree.contains(
                  entry.remotePath,
                  currentDirectoryScope,
                ),
          )
          .toList(growable: false),
      records: tmdbRecords,
      minSizeBytes: minSizeBytes,
      query: '',
    );
  }

  List<CloudFileEntry> get tmdbEntriesForSelectedSource {
    final minSizeBytes = _minRecognizedVideoSizeBytesProvider();
    return entries
        .where(
          (entry) => LocalVideoFileTypes.isRecognizedVideo(
            entry.name,
            size: entry.size,
            minSizeBytes: minSizeBytes,
          ),
        )
        .toList(growable: false);
  }

  void setQuery(String value) {
    if (query == value) return;
    query = value;
    _applySharedFilters();
    _notify();
  }

  void toggleGenre(String genre) {
    final normalized = genre.trim();
    if (normalized.isEmpty || !availableTags.contains(normalized)) return;
    if (!_selectedGenres.remove(normalized)) {
      _selectedGenres.add(normalized);
    }
    _applySharedFilters();
    _invalidateCollection();
    _notify();
  }

  void clearGenres() {
    if (_selectedGenres.isEmpty) return;
    _selectedGenres.clear();
    _applySharedFilters();
    _invalidateCollection();
    _notify();
  }

  List<String> customTagsForGroup(CloudResourceMediaGroup group) {
    final key = _customTagKeyForGroup(group);
    return List<String>.unmodifiable(
      _customTagsByResourceKey[key] ?? const <String>[],
    );
  }

  Future<void> saveCustomTags(
    CloudResourceMediaGroup group,
    Iterable<String> tags,
  ) async {
    final source = selectedSource;
    if (source == null) throw StateError('尚未选择网盘来源');
    final key = _customTagKeyForGroup(group);
    await _mediaTagRepository.saveForResource(source.id, key, tags);
    if (selectedSource?.id != source.id) return;
    final saved = await _mediaTagRepository.getBySource(source.id);
    if (selectedSource?.id != source.id) return;
    _customTagsByResourceKey
      ..clear()
      ..addAll(saved);
    (_parent ?? this)._reconcileSelectedGenres();
    _invalidateCollection();
    _notify();
  }

  bool _matchesSelectedGenres(CloudFileEntry entry) {
    if (_selectedGenres.isEmpty) return true;
    final item = _indexedItemFor(entry);
    if (item == null) return false;
    return _genreFilter.apply(
      <CloudMediaIndexItem>[item],
      _selectedGenres,
      customTagsFor: _customTagsForItem,
      genresFor: _effectiveGenres,
    ).isNotEmpty;
  }

  @override
  void _reconcileSelectedGenres() {
    if (_parent != null ||
        _selectedGenres.isEmpty ||
        _peers.values.any((peer) => peer.loading)) {
      return;
    }
    final retained = _genreFilter.retainAvailable(
      _selectedGenres,
      availableTags,
    );
    if (setEquals(retained, _selectedGenres)) return;
    _selectedGenres
      ..clear()
      ..addAll(retained);
    _applySharedFilters();
    _invalidateCollection();
  }

  Iterable<String> _customTagsForItem(CloudMediaIndexItem item) sync* {
    final tags = <String>{};
    for (final key in _customTagKeysForItem(item)) {
      tags.addAll(_customTagsByResourceKey[key] ?? const <String>[]);
    }
    yield* tags;
  }

  Iterable<String> _customTagKeysForItem(CloudMediaIndexItem item) sync* {
    final resourceKey = _resourceKeyForItem(item);
    yield resourceKey;
    final workKey = item.workKey?.trim();
    if (workKey != null && workKey.isNotEmpty) {
      yield workKey;
    }

    final record = tmdbRecords[resourceKey];
    final tmdbId = record?.status == CloudResourceTmdbStatus.matched
        ? record?.tmdbId
        : record == null
            ? item.tmdbId
            : null;
    final mediaType = record?.status == CloudResourceTmdbStatus.matched
        ? record?.mediaType
        : record == null
            ? _tmdbMediaTypeForItem(item)
            : null;
    if (tmdbId != null && mediaType != null) {
      yield '${item.sourceId}|tmdb|${mediaType.name}|$tmdbId';
    }

    final normalizedSeriesName =
        CloudSeriesIdentityResolver.normalizeSeriesName(item.seriesName);
    if (normalizedSeriesName.isNotEmpty && item.episodeNumber != null) {
      yield '${item.sourceId}|series|$normalizedSeriesName';
    }
  }

  TmdbMediaType? _tmdbMediaTypeForItem(CloudMediaIndexItem item) {
    return switch (item.mediaType) {
      CloudMediaType.movie => TmdbMediaType.movie,
      CloudMediaType.series ||
      CloudMediaType.episode ||
      CloudMediaType.special =>
        TmdbMediaType.tv,
      CloudMediaType.unknown => null,
    };
  }

  String _customTagKeyForGroup(CloudResourceMediaGroup group) {
    return group.isWorkScoped ? group.workKey : group.stableKey;
  }
}

import 'dart:io';

import 'package:mobx/mobx.dart'
    show Computed, Observable, ReactionDisposer, reaction, runInAction;
import 'package:file_picker/file_picker.dart';
import 'package:kanyingyin/pages/menu/adaptive_navigation_shell.dart';

import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_modular/flutter_modular.dart';
import 'package:flutter_mobx/flutter_mobx.dart';
import 'package:flutter/services.dart';
import 'package:kanyingyin/bean/dialog/async_confirmation_dialog.dart';
import 'package:kanyingyin/features/history/application/playback_history_reader.dart';
import 'package:kanyingyin/features/library/application/library_versions.dart';
import 'package:kanyingyin/features/library/application/media_details_progress.dart';
import 'package:kanyingyin/features/library/application/media_watch_state.dart';
import 'package:kanyingyin/features/library/application/library_media_view_data_builder.dart';
import 'package:kanyingyin/features/library/application/media_library_classification.dart';
import 'package:kanyingyin/features/library/application/media_library_query.dart';
import 'package:kanyingyin/features/library/application/media_library_user_state.dart';
import 'package:kanyingyin/features/library/application/media_library_user_state_repository.dart';
import 'package:kanyingyin/features/library/presentation/media_classification_dialog.dart';
import 'package:kanyingyin/features/library/presentation/media_library_details_dialog.dart';
import 'package:kanyingyin/repositories/local_media_tag_repository.dart';
import 'package:kanyingyin/services/cloud/cloud_media_library.dart';
import 'package:kanyingyin/features/library/presentation/directory_address_dropdown.dart';
import 'package:kanyingyin/features/library/presentation/library_media_grid.dart';
import 'package:kanyingyin/features/library/presentation/library_path_bar.dart';
import 'package:kanyingyin/features/library/presentation/library_source_menu.dart';
import 'package:kanyingyin/features/settings/application/typed_settings.dart';
import 'package:kanyingyin/services/media_recognition_settings.dart';
import 'package:kanyingyin/pages/tmdb_match_dialog.dart';
import 'package:kanyingyin/modules/local/local_media_index_item.dart';
import 'package:kanyingyin/modules/local/local_media_source.dart';
import 'package:kanyingyin/modules/local/media_location.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/pages/local/local_controller.dart';
import 'package:kanyingyin/pages/local/manual_episode_match_flow.dart';
import 'package:kanyingyin/pages/local/local_directory_picker.dart';
import 'package:kanyingyin/pages/local/library_sheet.dart';
import 'package:kanyingyin/pages/cloud/quark/quark_share_import_action.dart';
import 'package:kanyingyin/providers/cloud_library_controller.dart';
import 'package:kanyingyin/services/local_custom_cover_service.dart';
import 'package:kanyingyin/services/local_media_library_builder.dart';
import 'package:kanyingyin/services/local_media_indexer.dart';
import 'package:kanyingyin/services/local_playback_request_builder.dart';
import 'package:kanyingyin/services/local_series_grouper.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scraper.dart';
import 'package:kanyingyin/pages/video/local_video_controller.dart';
import 'package:kanyingyin/theme/desktop_controls.dart';
import 'package:kanyingyin/utils/constants.dart';
import 'package:kanyingyin/utils/logger.dart';
import 'package:path/path.dart' as p;

enum _LocalMediaAction {
  play,
  details,
  editTitle,
  editTags,
  customCover,
  scrapeTmdb,
  rematchTmdb,
  matchEpisodes,
  findPoster,
  copyPath,
}

class LocalPage extends StatefulWidget {
  const LocalPage({super.key});

  @override
  State<LocalPage> createState() => _LocalPageState();
}

class _LocalPageState extends State<LocalPage>
    with AutomaticKeepAliveClientMixin {
  final LocalController localController = Modular.get<LocalController>();
  final LocalVideoController localVideoController =
      Modular.get<LocalVideoController>();
  final ScrollController _scrollController = ScrollController();
  final TextEditingController _searchController = TextEditingController();
  final TextEditingController _addressController = TextEditingController();
  final LocalSeriesGrouper _seriesGrouper = const LocalSeriesGrouper();
  final LibraryMediaViewDataBuilder _mediaViewDataBuilder =
      const LibraryMediaViewDataBuilder();
  final _keyword = Observable('');
  final _directoryFilter = Observable(LibraryDirectoryFilter.all);
  String get _searchKeyword => _keyword.value;
  final _userStateRepository = MediaLibraryUserStateRepository();
  final _classificationChanges = ValueNotifier<int>(0);
  Map<String, MediaLibraryUserState> _userStates = const {};
  Map<String, MediaWatchState> _posterStates = const {};
  Map<String, MediaLibrarySeries> _librarySeriesByPath = const {};
  MediaClassificationMode _classificationMode =
      MediaClassificationMode.conservative;
  CloudMediaLibrary? _pathLibrary;
  late final ReactionDisposer _disposeIndexReaction;
  late final ReactionDisposer _disposeDirectoryReaction;
  int _classificationLoad = 0;
  int _reconciledVersion = 0;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _disposeIndexReaction = reaction((_) => localController.cachedIndexVersion,
        (_) => _reloadClassifications());
    _disposeDirectoryReaction =
        reaction((_) => localController.currentPath, (_) {
      if (_scrollController.hasClients) _scrollController.jumpTo(0);
      if (_searchController.text.isNotEmpty) _clearSearch();
      _setDirectoryFilter(LibraryDirectoryFilter.all);
    });
    localController.init();
    _posterStates = _loadPosterStates();
    MediaWatchStateRepository.changes.addListener(_refreshPosterStates);
    MediaLibraryUserStateRepository.changes.addListener(_reloadClassifications);
    _reloadClassifications();
  }

  @override
  void dispose() {
    MediaWatchStateRepository.changes.removeListener(_refreshPosterStates);
    _disposeIndexReaction();
    _disposeDirectoryReaction();
    localController.cancelDirectoryScan();
    localController.cancelDerivedMetadataRefresh();
    MediaLibraryUserStateRepository.changes
        .removeListener(_reloadClassifications);
    _scrollController.dispose();
    _searchController.dispose();
    _addressController.dispose();
    _classificationChanges.dispose();
    super.dispose();
  }

  Map<String, MediaWatchState> _loadPosterStates() {
    try {
      return MediaDetailsProgress.readWatchStates(Modular.get<TypedSettings>());
    } on Object {
      // 存储未就绪时仍可浏览本地目录。
      return const {};
    }
  }

  void _refreshPosterStates() {
    if (mounted) setState(() => _posterStates = _loadPosterStates());
  }

  Future<void> _reloadClassifications() async {
    final generation = ++_classificationLoad;
    try {
      final states = await _userStateRepository.getAll();
      if (!mounted || generation != _classificationLoad) return;
      final value = Modular.get<TypedSettings>()
          .readRaw(SettingBoxKey.mediaClassificationMode);
      if (!mounted) return;
      setState(() {
        _userStates = states;
        _classificationMode = MediaClassificationMode.values.firstWhere(
          (mode) => mode.name == value,
          orElse: () => MediaClassificationMode.conservative,
        );
      });
      _classificationChanges.value++;
      final version = localController.cachedIndexVersion;
      if (version == 0 ||
          version == _reconciledVersion ||
          !states.keys.any((key) => key.startsWith('local|'))) {
        return;
      }
      _reconciledVersion = version;
      await _userStateRepository.reconcile({
        for (final series in localController.cachedLocalMediaLibrary.series)
          series.key:
              series.episodes.map((episode) => episode.stableId).toSet(),
      },
          sourceIds: const {
            'local'
          },
          isCurrent: () =>
              mounted && version == localController.cachedIndexVersion);
    } on Object {
      if (generation == _classificationLoad) _reconciledVersion = 0;
      // 暂不可读时沿用已加载的人工选择。
    }
  }

  MediaLibrarySeries? _librarySeriesForGroup(LocalVideoGroup group) {
    final matches = group.episodes
        .map((episode) => _librarySeriesByPath[
            LocalMediaIndexItem.normalizePath(episode.path)])
        .toSet();
    return matches.length == 1 ? matches.single : null;
  }

  bool _groupHasTmdbMatch(LocalVideoGroup group) {
    return group.episodes.any((episode) =>
        episode.tmdbIdentity != null && episode.tmdbIdentity!.isNotEmpty);
  }

  Future<void> _editGroupTags(
      BuildContext context, LocalVideoGroup group) async {
    final series = _librarySeriesForGroup(group);
    if (series == null) return;
    await _editSeriesTags(context, series);
  }

  Future<void> _editSeriesTags(
      BuildContext context, MediaLibrarySeries series) async {
    final tags = LocalMediaTagRepository();
    await tags.reconcileSourceKeys({
      for (final item in localController.cachedLocalMediaLibrary.series)
        item.seriesKey:
            item.episodes.map((episode) => episode.stableId).toSet(),
    });
    if (!context.mounted) return;
    final initialTags = tags.getAll()[series.seriesKey] ?? const <String>[];
    await showMediaClassificationDialog(
      context,
      series: series,
      state: _userStates[series.key] ?? MediaLibraryUserState.empty,
      mode: _classificationMode,
      customTags: initialTags,
      onSave: (state, selectedTags) async {
        if (!localController.localMediaLibrary.series
            .any((item) => item.key == series.key)) {
          throw StateError('作品已不在媒体库中，请刷新后重试');
        }
        try {
          await tags.saveForSeries(series.seriesKey, selectedTags);
          await _userStateRepository.saveClassification(
            series.key,
            categories: state.categoryOverride,
            genres: state.genreOverride,
            mediaIds: series.episodes.map((episode) => episode.stableId),
          );
        } on Object {
          await tags.saveForSeries(series.seriesKey, initialTags);
          rethrow;
        }
        await _reloadClassifications();
      },
    );
  }

  Future<void> _reviewClassifications(bool needsConfirmation) {
    return showMediaClassificationReviewDialog(
      context,
      seriesProvider: () => localController.localMediaLibrary.series,
      sourceLabel: '本地媒体库',
      userStatesProvider: () => _userStates,
      modeProvider: () => _classificationMode,
      initialNeedsConfirmation: needsConfirmation,
      libraryListenable: _classificationChanges,
      onEdit: (series) => _editSeriesTags(context, series),
      onOpen: _showLocalDetails,
    );
  }

  Future<void> _showGroupDetails(LocalVideoGroup group) {
    final indexed = _librarySeriesForGroup(group);
    if (indexed != null) {
      // 同一作品可分散在不同目录，当前卡片只能续播和切换其可见文件。
      final ids = group.episodes.map((file) => file.location.stableId).toSet();
      final episodes = indexed.episodes
          .where(
              (episode) => ids.contains(episode.localItem?.location.stableId))
          .toList(growable: false);
      if (episodes.length == indexed.episodes.length) {
        return _showLocalDetails(indexed);
      }
      if (episodes.isNotEmpty) {
        return _showLocalDetails(MediaLibrarySeries(
          key: indexed.key,
          seriesKey: indexed.seriesKey,
          title: group.title,
          sourceKind: indexed.sourceKind,
          sourceId: indexed.sourceId,
          sourceName: indexed.sourceName,
          isAvailable: indexed.isAvailable,
          episodes: episodes,
          tmdbMetadata: indexed.tmdbMetadata,
          mediaType: indexed.mediaType,
          genres: indexed.genres,
          tmdbTitle: indexed.tmdbTitle,
          tmdbOverview: indexed.tmdbOverview,
          tmdbRating: indexed.tmdbRating,
          tmdbReleaseDate: indexed.tmdbReleaseDate,
        ));
      }
    }
    // 浏览未入库目录时仅投影当前已有文件，不启动扫描或新建索引。
    final entries = <MediaLibraryEpisode>[];
    for (final file in group.episodes) {
      final parent = file.location.isFile
          ? MediaLocation.file(p.dirname(file.path))
          : file.location;
      final item = LocalMediaIndexItem(
        location: file.location,
        parentLocation: parent,
        sourceLocation: parent,
        name: file.name,
        size: file.size,
        modified: file.modified,
        indexedAt: file.modified,
        seriesName: group.title,
        seasonNumber: file.episodeInfo?.seasonNumber,
        episodeNumber: file.episodeInfo?.episodeNumber,
        subtitlePath: file.subtitlePath,
        videoWidth: file.videoWidth,
        videoHeight: file.videoHeight,
        resolution: file.resolution,
        codec: file.codec,
        originalNames: file.originalNames,
      );
      entries.add(MediaLibraryEpisode.local(
          stableId: item.id, name: item.name, localItem: item));
    }
    final key = group.firstEpisode.location.stableId;
    return _showLocalDetails(
      MediaLibrarySeries(
        key: 'local|$key',
        seriesKey: key,
        title: group.title,
        sourceKind: MediaSourceKind.local,
        sourceId: 'local',
        sourceName: '本地',
        isAvailable: true,
        episodes: entries,
      ),
      indexed: false,
    );
  }

  Future<void> _showLocalDetails(MediaLibrarySeries series,
      {bool indexed = true}) async {
    final settings = Modular.get<TypedSettings>();
    Future<void>? playback;
    await showMediaLibraryDetailsDialog(
      context: context,
      series: series,
      userStates: _userStates,
      classificationMode: _classificationMode,
      playbackHistory: Modular.get<PlaybackHistoryReader>(),
      watchStates: MediaDetailsProgress.readWatchStates(settings),
      onFavoriteChanged: !indexed
          ? null
          : (favorite) async {
              final current = localController.localMediaLibrary.series
                  .where((work) => work.key == series.key)
                  .singleOrNull;
              if (current == null) {
                throw StateError('作品已移出媒体库');
              }
              await _userStateRepository.updateMarks(
                series.key,
                favorite: favorite,
                mediaIds: current.episodes.map((episode) => episode.stableId),
              );
            },
      onPlayEpisode: (work, selected) =>
          playback ??= _playLocalDetail(work, selected, indexed: indexed),
    );
    await playback;
  }

  Future<void> _playLocalDetail(
      MediaLibrarySeries original, MediaLibraryEpisode selected,
      {required bool indexed}) async {
    try {
      final current = indexed
          ? localController.localMediaLibrary.series
              .where((series) => series.key == original.key)
              .singleOrNull
          : original;
      if (current == null || !current.isAvailable) {
        throw StateError('作品已移出媒体库');
      }
      final ids = original.episodes.map((episode) => episode.stableId).toSet();
      final movie = (current.mediaType ?? current.tmdbMetadata?.mediaType) ==
          TmdbMediaType.movie;
      final playlist = LibraryVersionIndex.playlistFor(current, selected)
          .where((entry) =>
              ids.contains(entry.stableId) &&
              entry.isAvailable &&
              (!movie || entry.stableId == selected.stableId))
          .toList(growable: false);
      final item = playlist
          .where((entry) =>
              entry.stableId == selected.stableId && entry.isAvailable)
          .singleOrNull
          ?.localItem;
      if (item == null ||
          item.location != selected.localItem?.location ||
          item.modified.millisecondsSinceEpoch !=
              selected.modifiedAt?.millisecondsSinceEpoch ||
          item.size != selected.size) {
        throw StateError('文件已变更');
      }
      if (item.location.isFile) {
        final stat = await File(item.path).stat();
        if (stat.type != FileSystemEntityType.file ||
            stat.size != item.size ||
            stat.modified.millisecondsSinceEpoch !=
                item.modified.millisecondsSinceEpoch) {
          throw StateError('文件已失效');
        }
      }
      if (!mounted) return;
      await _playLibraryEpisode(
        LocalMediaSeries(
          key: current.seriesKey,
          title: current.title,
          legacySeriesTitles: current.legacySeriesTitles,
          episodes: playlist
              .map((entry) => entry.localItem)
              .whereType<LocalMediaIndexItem>()
              .toList(growable: false),
        ),
        item,
      );
    } on Object {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('无法打开所选视频，请检查文件并刷新媒体库')),
        );
      }
    }
  }

  Future<void> _playGroup(LocalVideoGroup group) async {
    final firstEpisode = group.firstEpisode;
    final legacyTitles = localController.localLegacySeriesTitlesByMediaId;
    final indexedItemsByPath = <String, LocalMediaIndexItem>{
      for (final item in localController.localLibraryItems)
        LocalMediaIndexItem.normalizePath(item.path): item,
    };
    final directoryFiles = group.playlistFilesForPlayback.map((file) {
      final indexed =
          indexedItemsByPath[LocalMediaIndexItem.normalizePath(file['path']!)];
      return <String, String>{
        ...file,
        if (indexed != null) 'title': indexed.playbackTitleFor(group.title),
        'sourcePath': indexed?.sourcePath ?? localController.currentPath,
      };
    }).toList(growable: false);
    AppLogger().i(
      'LocalPage: playing local series: ${group.title} '
      '(${group.episodeCount} episodes)',
    );
    await localVideoController.openFilePlayback(
      filePath: firstEpisode.path,
      seriesTitle: group.title,
      legacySeriesTitles: LocalMediaLibraryBuilder.legacySeriesTitlesFor(
        group.episodes.map((item) => item.location.isFile
            ? LocalMediaIndexItem.normalizePath(item.path)
            : item.location.stableId),
        legacyTitles,
      ),
      directoryFiles: directoryFiles,
      playlistAlreadyIsolated: true,
      autoLoadSubtitle: Modular.get<TypedSettings>().getTyped<bool>(
        SettingBoxKey.localAutoLoadSubtitle,
        defaultValue: true,
      ),
    );
    Modular.to.pushNamed('/video/');
  }

  Future<void> _playLibraryEpisode(
    LocalMediaSeries series,
    LocalMediaIndexItem episode,
  ) async {
    final directoryFiles = series.episodes
        .map((item) => {
              'path': item.path,
              'name': item.name,
              'title': item.playbackTitleFor(series.displayTitle),
            })
        .toList(growable: false);
    final playbackEntries = series.episodes
        .map((item) => LocalPlaybackEntry(
              location: item.location,
              parentLocation: item.parentLocation,
              name: item.name,
              title: item.playbackTitleFor(series.displayTitle),
              subtitlePath: item.subtitlePath,
              sourcePath: item.sourcePath,
            ))
        .toList(growable: false);
    AppLogger().i(
        'LocalPage: playing library episode: ${episode.path} (${directoryFiles.length} videos in series)');
    await localVideoController.openFilePlayback(
      filePath: episode.path,
      seriesTitle: series.displayTitle,
      legacySeriesTitles: series.legacySeriesTitles,
      directoryFiles: directoryFiles,
      playbackEntries: playbackEntries,
      playlistAlreadyIsolated: true,
      autoLoadSubtitle: Modular.get<TypedSettings>().getTyped<bool>(
        SettingBoxKey.localAutoLoadSubtitle,
        defaultValue: true,
      ),
    );
    Modular.to.pushNamed('/video/');
  }

  Future<void> _enterDirectory(String path) => localController.navigateTo(path);

  Future<String?> _submitDirectoryAddress(String rawPath) async {
    final path = normalizeLibraryPathAddress(rawPath);
    if (path.isEmpty) return '请输入文件夹地址';
    return localController.submitDirectoryAddress(
      path,
      isCancelled: () =>
          !mounted ||
          normalizeLibraryPathAddress(_addressController.text) != path,
    );
  }

  Future<List<DirectoryNavigationItem>> _loadChildDirectories(
    String path,
  ) async {
    if (path.trim().isEmpty) return const <DirectoryNavigationItem>[];
    final directories = await loadLocalDirectories(path);
    return directories
        .map(
          (child) => DirectoryNavigationItem(
            label: p.basename(child).isEmpty ? child : p.basename(child),
            path: child,
            subtitle: child,
          ),
        )
        .toList(growable: false);
  }

  Future<void> _pickDirectory() async {
    final path = normalizeLibraryPathAddress(_addressController.text);
    FocusScope.of(context).unfocus();
    final result = await LocalDirectoryPickerPage.pick(
      context,
      initialPath: path.isEmpty ? null : path,
      addingToLibrary: true,
    );
    if (!mounted || result == null) {
      return;
    }
    if (result.location.isDocument) {
      await localController.addMediaSourceLocation(
        result.location,
        displayName: result.name,
      );
      return;
    }
    await localController.setRootDirectory(result.location.value);
  }

  Future<void> _confirmRemoveMediaSource(LocalMediaSource source) async {
    if (localController.isLoading || localController.isIndexingLibrary) return;
    var removed = false;
    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AsyncConfirmationDialog(
        title: '移除媒体源',
        content: Text(
          '确定要从媒体源列表移除“${source.name}”吗？\n\n这只会移除记录，不会删除本地文件。',
        ),
        confirmLabel: '移除',
        errorMessage: '移除媒体源失败，请重试',
        onConfirm: () async {
          removed = await localController.removeMediaSource(source.path);
        },
      ),
    );
    if (confirmed != true) return;
    if (!mounted) return;

    final messenger = ScaffoldMessenger.of(context);
    messenger.showSnackBar(
      SnackBar(
        content: Text(removed ? '已移除媒体源' : '媒体源已不存在'),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  Future<void> _confirmRemoveUnavailableMediaSources() async {
    if (localController.isLoading || localController.isIndexingLibrary) return;
    await localController.refreshSourceAvailability();
    if (!mounted || localController.isIndexingLibrary) return;
    final count = localController.unavailableMediaSourceCount();
    if (count <= 0) return;

    var removedCount = 0;
    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AsyncConfirmationDialog(
        title: '清理失效媒体源',
        content: Text(
          '发现 $count 个目录已经无法访问，确定要从媒体源列表中清理吗？\n\n'
          '这只会移除应用内记录，不会删除本地文件。',
        ),
        confirmLabel: '清理',
        errorMessage: '清理失效媒体源失败，请重试',
        onConfirm: () async {
          removedCount = await localController.removeUnavailableMediaSources();
        },
      ),
    );
    if (confirmed != true) return;
    if (!mounted) return;

    final messenger = ScaffoldMessenger.of(context);
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          removedCount > 0 ? '已清理 $removedCount 个失效媒体源' : '没有需要清理的媒体源',
        ),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  Future<void> _scrapeTmdb(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    await localController.scrapeTmdbMetadata();
    if (!mounted) return;
    messenger.showSnackBar(
      SnackBar(
        content: Text(localController.tmdbScrapeProgress),
        duration: const Duration(seconds: 3),
      ),
    );
  }

  Future<void> _fetchPosterForGroup(
    BuildContext context,
    LocalVideoGroup group,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    final result = await localController.fetchPosterForItems(group.episodes);
    if (!mounted) return;
    final success = result['success'] ?? 0;
    final failed = result['failed'] ?? 0;
    final skipped = result['skipped'] ?? 0;
    final msg = success > 0
        ? '已为“${group.title}”保存封面'
        : failed > 0
            ? '没有找到“${group.title}”的可用封面'
            : skipped > 0
                ? '这部剧已经有在线封面'
                : '没有需要刮削的视频';
    messenger.showSnackBar(
      SnackBar(content: Text(msg), duration: const Duration(seconds: 3)),
    );
  }

  Future<void> _setCustomCoverForGroup(
    BuildContext context,
    LocalVideoGroup group,
  ) async {
    final selected = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['jpg', 'jpeg', 'png', 'webp'],
      dialogTitle: '选择自定义封面',
    );
    final imagePath = selected?.files.singleOrNull?.path;
    if (imagePath == null || imagePath.isEmpty) return;
    if (!context.mounted) return;

    final messenger = ScaffoldMessenger.of(context);
    try {
      final savedPath = await LocalCustomCoverService().saveForVideo(
        videoPath: group.firstEpisode.path,
        imagePath: imagePath,
      );
      if (savedPath == null) {
        if (!mounted) return;
        messenger.showSnackBar(
          const SnackBar(content: Text('不支持该图片格式')),
        );
        return;
      }
      await localController.refresh();
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(content: Text('已为“${group.title}”设置自定义封面')),
      );
    } catch (e) {
      AppLogger().w('LocalPage: failed to set custom cover: $e');
      if (!mounted) return;
      messenger.showSnackBar(
        const SnackBar(content: Text('保存自定义封面失败')),
      );
    }
  }

  Future<void> _editGroupTitle(
    BuildContext context,
    LocalVideoGroup group,
  ) async {
    final input = TextEditingController(text: group.title);
    final title = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('修改剧名'),
        content: TextField(
          controller: input,
          autofocus: true,
          maxLength: 100,
          decoration: const InputDecoration(hintText: '输入剧名'),
          onSubmitted: (value) => Navigator.of(dialogContext).pop(value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(input.text),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    input.dispose();
    if (!context.mounted || title == null || title.trim().isEmpty) return;

    final updated = await localController.updateLocalSeriesTitle(
      group.episodes.map((item) => item.path),
      title,
    );
    if (!context.mounted || !updated) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('剧名已更新')),
    );
  }

  Future<void> _fetchMediaInfo(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    final updated = await localController.fetchMediaInfo();
    if (!mounted) return;
    messenger.showSnackBar(
      SnackBar(
        content: Text(updated == 0 ? '没有更新到媒体信息' : '已更新 $updated 个视频的媒体信息'),
        duration: const Duration(seconds: 3),
      ),
    );
  }

  Future<void> _fetchThumbnails(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    final updated = await localController.fetchThumbnails();
    if (!mounted) return;
    messenger.showSnackBar(
      SnackBar(
        content: Text(updated == 0 ? '没有需要生成的缩略图' : '已生成 $updated 个视频缩略图'),
        duration: const Duration(seconds: 3),
      ),
    );
  }

  Future<void> _refreshLocalLibraryIndex(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    final result = await localController.refreshLocalLibraryIndex();
    if (!mounted) return;
    final sources = result['sources'] ?? 0;
    final total = result['total'] ?? 0;
    final added = result['added'] ?? 0;
    final updated = result['updated'] ?? 0;
    final removed = result['removed'] ?? 0;
    final filtered = result['filteredBySize'] ?? 0;
    final failed = result['failed'] ?? 0;
    final changes = result['changes'] ?? 0;
    final cancelled = result['cancelled'] == 1;
    final message = sources == 0
        ? '没有可扫描的媒体源'
        : cancelled
            ? '媒体库扫描已取消'
            : '媒体库已更新：$total 个视频，新增 $added，更新 $updated，移除 $removed，大小过滤 $filtered，读取或处理失败 $failed，变更 $changes';
    messenger.showSnackBar(
      SnackBar(content: Text(message), duration: const Duration(seconds: 3)),
    );
  }

  Future<void> _showLibraryFailures(BuildContext context) async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (context) {
        final failures = localController.libraryIndexFailures;
        final changes = localController.libraryIndexChanges;
        return SafeArea(
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            children: [
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.error_outline),
                title: Text(
                  '扫描结果：${changes.length} 项变更，${failures.length} 项失败',
                ),
                subtitle: const Text(
                  '原有资料会保留。连接磁盘或网络后重试；目录授权失效时重新授权，目录已变更时重新选择。',
                ),
              ),
              if (changes.isNotEmpty)
                const ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.sync_alt),
                  title: Text('本次扫描变更'),
                ),
              for (final change in changes.take(20))
                ListTile(
                  dense: true,
                  contentPadding: const EdgeInsets.only(left: 16),
                  leading: Icon(switch (change.kind) {
                    LocalMediaIndexChangeKind.added => Icons.add_circle_outline,
                    LocalMediaIndexChangeKind.updated => Icons.edit_outlined,
                    LocalMediaIndexChangeKind.removed =>
                      Icons.remove_circle_outline,
                    LocalMediaIndexChangeKind.failed => Icons.error_outline,
                  }),
                  title: Text(
                    change.path,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(change.kind.name),
                ),
              for (final failure in failures.take(20))
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    failure.path,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    failure.message,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: failure.requiresAuthorization
                      ? TextButton(
                          onPressed: () {
                            Navigator.of(context).pop();
                            _pickDirectory();
                          },
                          child: const Text('重新授权'),
                        )
                      : null,
                ),
              if (failures.length > 20)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text('还有 ${failures.length - 20} 项未显示'),
                ),
              TextButton.icon(
                onPressed: () {
                  Navigator.of(context).pop();
                  _pickDirectory();
                },
                icon: const Icon(Icons.folder_open),
                label: const Text('重新选择目录'),
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: localController.isIndexingLibrary
                    ? null
                    : () {
                        Navigator.of(context).pop();
                        localController.retryFailedLocalLibraryIndexItems();
                      },
                icon: const Icon(Icons.refresh),
                label: const Text('重新扫描'),
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _showLocalLibrary(BuildContext context) async {
    await showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) {
        return LibrarySheetContent(
          controller: localController,
          onPlay: (series, episode) {
            Navigator.of(context).pop();
            _playLibraryEpisode(series, episode);
          },
          onRefresh: () => _refreshLocalLibraryIndex(context),
          headerActions: <Widget>[
            QuarkShareImportAction(
              controller: Modular.get<CloudLibraryController>(),
            ),
          ],
        );
      },
    );
  }

  Widget _localMediaMenu(BuildContext context, LocalVideoGroup group) {
    final hasTmdbMatch = _groupHasTmdbMatch(group);
    return Material(
      key: const ValueKey<String>('local-media-action-surface'),
      type: MaterialType.transparency,
      shape: const CircleBorder(),
      child: PopupMenuButton<_LocalMediaAction>(
        tooltip: '本地媒体操作',
        padding: EdgeInsets.zero,
        iconSize: 16,
        style: DesktopControls.posterMenuStyle(context),
        popUpAnimationStyle: AppMotion.menuAnimation(context),
        icon: const Icon(Icons.more_vert),
        onSelected: (action) async {
          switch (action) {
            case _LocalMediaAction.play:
              _playGroup(group);
              return;
            case _LocalMediaAction.details:
              await _showGroupDetails(group);
              return;
            case _LocalMediaAction.editTitle:
              await _editGroupTitle(context, group);
              return;
            case _LocalMediaAction.editTags:
              await _editGroupTags(context, group);
              return;
            case _LocalMediaAction.customCover:
              await _setCustomCoverForGroup(context, group);
              return;
            case _LocalMediaAction.scrapeTmdb:
              await _openLocalTmdbDialog(context, group, rematch: false);
              return;
            case _LocalMediaAction.rematchTmdb:
              await _openLocalTmdbDialog(context, group, rematch: true);
              return;
            case _LocalMediaAction.matchEpisodes:
              await openLocalManualEpisodeMatch(
                context: context,
                controller: localController,
                originalName: group.title,
                paths: group.episodes
                    .map((item) => item.path)
                    .toList(growable: false),
              );
              return;
            case _LocalMediaAction.findPoster:
              await _fetchPosterForGroup(context, group);
              return;
            case _LocalMediaAction.copyPath:
              await _copyGroupPath(context, group);
              return;
          }
        },
        itemBuilder: (_) => <PopupMenuEntry<_LocalMediaAction>>[
          PopupMenuItem<_LocalMediaAction>(
            value: _LocalMediaAction.play,
            child: Text(group.episodeCount == 1 ? '播放' : '播放剧集'),
          ),
          const PopupMenuItem<_LocalMediaAction>(
            value: _LocalMediaAction.details,
            child: Text('媒体详情'),
          ),
          const PopupMenuDivider(),
          const PopupMenuItem<_LocalMediaAction>(
            value: _LocalMediaAction.editTitle,
            child: Text('修改剧名'),
          ),
          if (_librarySeriesForGroup(group) != null)
            const PopupMenuItem<_LocalMediaAction>(
              value: _LocalMediaAction.editTags,
              child: Text('编辑分类与标签'),
            ),
          const PopupMenuItem<_LocalMediaAction>(
            value: _LocalMediaAction.customCover,
            child: Text('自定义封面'),
          ),
          PopupMenuItem<_LocalMediaAction>(
            value: hasTmdbMatch
                ? _LocalMediaAction.rematchTmdb
                : _LocalMediaAction.scrapeTmdb,
            child: Text(hasTmdbMatch ? '重新匹配' : 'TMDB 刮削'),
          ),
          const PopupMenuItem<_LocalMediaAction>(
            value: _LocalMediaAction.matchEpisodes,
            child: Text('匹配剧集'),
          ),
          const PopupMenuItem<_LocalMediaAction>(
            value: _LocalMediaAction.findPoster,
            child: Text('在线查找封面'),
          ),
          const PopupMenuItem<_LocalMediaAction>(
            value: _LocalMediaAction.copyPath,
            child: Text('复制路径'),
          ),
        ],
      ),
    );
  }

  Future<void> _copyGroupPath(
    BuildContext context,
    LocalVideoGroup group,
  ) async {
    await Clipboard.setData(ClipboardData(text: group.firstEpisode.path));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('路径已复制'),
        duration: Duration(seconds: 2),
      ),
    );
  }

  Future<void> _showGroupActions(
    BuildContext context,
    LocalVideoGroup group,
  ) async {
    final colorScheme = Theme.of(context).colorScheme;
    final pageContext = context;
    final firstEpisode = group.firstEpisode;
    final hasTmdbMatch = _groupHasTmdbMatch(group);
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (context) {
        return SafeArea(
          child: ListView(
            shrinkWrap: true,
            children: [
              ListTile(
                leading: Icon(
                  Icons.video_collection_outlined,
                  color: colorScheme.primary,
                ),
                title: Text(
                  group.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  group.episodeCount == 1
                      ? _mediaViewDataBuilder.buildItemInfoText(
                          firstEpisode,
                          includeModified: true,
                        )
                      : '${group.episodeCount} 集 · ${p.dirname(firstEpisode.path)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.info_outline),
                title: const Text('媒体详情'),
                onTap: () {
                  Navigator.of(context).pop();
                  _showGroupDetails(group);
                },
              ),
              if (_librarySeriesForGroup(group) != null)
                ListTile(
                  leading: const Icon(Icons.label_outline),
                  title: const Text('编辑分类与标签'),
                  onTap: () {
                    Navigator.of(context).pop();
                    _editGroupTags(pageContext, group);
                  },
                ),
              ListTile(
                leading: const Icon(Icons.play_arrow_outlined),
                title: Text(group.episodeCount == 1 ? '播放' : '播放剧集'),
                onTap: () {
                  Navigator.of(context).pop();
                  _playGroup(group);
                },
              ),
              ListTile(
                leading: const Icon(Icons.drive_file_rename_outline),
                title: const Text('修改剧名'),
                onTap: () {
                  final navigator = Navigator.of(context);
                  navigator.pop();
                  _editGroupTitle(pageContext, group);
                },
              ),
              ListTile(
                leading: const Icon(Icons.add_photo_alternate_outlined),
                title: const Text('自定义封面'),
                onTap: () {
                  final navigator = Navigator.of(context);
                  navigator.pop();
                  _setCustomCoverForGroup(pageContext, group);
                },
              ),
              ListTile(
                leading: const Icon(Icons.find_replace_outlined),
                title: Text(hasTmdbMatch ? '重新匹配' : 'TMDB 刮削'),
                onTap: () {
                  final navigator = Navigator.of(context);
                  navigator.pop();
                  _openLocalTmdbDialog(
                    pageContext,
                    group,
                    rematch: hasTmdbMatch,
                  );
                },
              ),
              ListTile(
                leading: const Icon(Icons.format_list_numbered_outlined),
                title: const Text('匹配剧集'),
                onTap: () {
                  Navigator.of(context).pop();
                  openLocalManualEpisodeMatch(
                    context: pageContext,
                    controller: localController,
                    originalName: group.title,
                    paths: group.episodes
                        .map((item) => item.path)
                        .toList(growable: false),
                  );
                },
              ),
              ListTile(
                leading: const Icon(Icons.image_search_outlined),
                title: const Text('在线查找封面'),
                onTap: () {
                  final navigator = Navigator.of(context);
                  navigator.pop();
                  _fetchPosterForGroup(pageContext, group);
                },
              ),
              ListTile(
                leading: const Icon(Icons.copy_outlined),
                title: const Text('复制路径'),
                onTap: () async {
                  Navigator.of(context).pop();
                  await _copyGroupPath(pageContext, group);
                },
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _openLocalTmdbDialog(
    BuildContext context,
    LocalVideoGroup group, {
    required bool rematch,
  }) async {
    final paths =
        group.episodes.map((item) => item.path).toList(growable: false);
    final seriesName = localController.indexedSeriesNameForPaths(
      paths,
    );
    if (seriesName == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('请先扫描媒体库，再进行 TMDB 刮削')),
      );
      return;
    }
    final draft = localController.localTmdbDraftForPaths(
      originalName: group.title,
      paths: paths,
    );
    final itemIds = paths.map(LocalMediaIndexItem.normalizePath).toSet();
    TmdbMetadata? seriesToReview;
    final result = await showDialog<TmdbScrapeResult>(
      context: context,
      builder: (_) => TmdbMatchDialog<TmdbScrapeResult>(
        title: rematch ? '重新匹配 TMDB' : 'TMDB 刮削',
        safetyText: '仅更新看影音中的资料，不会修改本地文件',
        draft: draft,
        initialOptions: localController.tmdbScrapeOptions,
        onIdentify: () =>
            localController.identifyLocalTmdb(seriesName, itemIds: itemIds),
        onSearch: (request) => localController.searchLocalTmdb(
          seriesName,
          request,
          itemIds: itemIds,
        ),
        onReviewSeries:
            paths.length == 1 ? (series) => seriesToReview = series : null,
        onApply: (candidate, options) async {
          final selected = await localController.selectTmdbCandidate(
            seriesName,
            candidate.metadata,
            options: options,
            itemIds: itemIds,
          );
          if (selected.status == TmdbScrapeStatus.pending) {
            throw StateError('作品与当前文件不符，请核对后重新选择');
          }
          if (selected.status != TmdbScrapeStatus.matched) {
            throw selected.error ?? StateError('保存匹配结果失败');
          }
          return selected;
        },
      ),
    );
    if (!context.mounted) return;
    if (seriesToReview case final series?) {
      await confirmLocalEpisodeMatch(
          context: context,
          controller: localController,
          paths: paths,
          selected: series);
      return;
    }
    if (result == null) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(result.posterDownloadFailures > 0
            ? 'TMDB 信息已更新，部分封面下载失败'
            : 'TMDB 信息已更新'),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            Observer(
                builder: (_) => LibraryPathBar(
                      data: _pathBarData(),
                      sourceMenu: _sourceMenu(),
                      searchController: _searchController,
                      addressController: _addressController,
                      onPickDirectory: _pickDirectory,
                      onRefresh: localController.refresh,
                      onCancelDirectoryScan:
                          localController.cancelDirectoryScan,
                      onSort: localController.toggleSort,
                      onFilterChanged: _setDirectoryFilter,
                      onSearchChanged: _applySearch,
                      onClearSearch: _clearSearch,
                      onBreadcrumbSelected: _enterDirectory,
                      onScanLibrary: () => _refreshLocalLibraryIndex(context),
                      onOpenLibrary: () => _showLocalLibrary(context),
                      onOpenMyLibrary: LibraryNavigationScope.maybeOf(context)
                                  ?.sidebarVisible ==
                              false
                          ? LibraryNavigationScope.maybeOf(context)
                              ?.openMyLibrary
                          : null,
                      onOpenRecentPath: _enterDirectory,
                      onNavigateUp: localController.navigateUp,
                      onPathSubmitted: _submitDirectoryAddress,
                      onLoadChildDirectories: _loadChildDirectories,
                      onChildDirectorySelected: (item) =>
                          _enterDirectory(item.path),
                      onFetchMediaInfo: () => _fetchMediaInfo(context),
                      onGenerateThumbnails: () => _fetchThumbnails(context),
                      onMatchMetadata: () => _scrapeTmdb(context),
                      onCancelScan: localController.cancelLocalLibraryIndex,
                      onShowFailures: () => _showLibraryFailures(context),
                      classificationControl: MediaClassificationReviewMenu(
                        mode: _classificationMode,
                        compact: true,
                        series: localController.localMediaLibrary.series,
                        userStates: _userStates,
                        onReview: _reviewClassifications,
                      ),
                    )),
            Observer(builder: _derivedMetadataStatus),
            Expanded(child: Observer(builder: (_) => _mediaGrid(context))),
          ],
        ),
      ),
    );
  }

  Widget _derivedMetadataStatus(BuildContext context) {
    final progress = localController.derivedMetadataProgress;
    if (progress == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Column(
        children: [
          Row(children: [
            Expanded(
              child: Text(
                '正在更新本地剧集信息和字幕 ${progress.current}/${progress.total} · ${progress.fileName}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
            TextButton(
              onPressed: localController.cancelDerivedMetadataRefresh,
              child: const Text('停止更新'),
            ),
          ]),
          LinearProgressIndicator(
            value:
                progress.total > 0 ? progress.current / progress.total : null,
            minHeight: 2,
          ),
        ],
      ),
    );
  }

  void _clearSearch() {
    _searchController.clear();
    _applySearch('');
  }

  void _applySearch(String value) {
    runInAction(() => _keyword.value = value.trim().toLowerCase());
  }

  void _setDirectoryFilter(LibraryDirectoryFilter filter) {
    runInAction(() => _directoryFilter.value = filter);
  }

  LibraryPathBarViewData _pathBarData() {
    final parts = p.split(localController.currentPath);
    return LibraryPathBarViewData(
      currentPath: localController.currentPath,
      mediaCount: _visibleGroups.value.length,
      breadcrumbs: [
        for (var i = 0; i < parts.length; i++)
          LibraryBreadcrumbViewData(
            label: _breadcrumbLabel(parts[i]),
            path: p.joinAll(parts.take(i + 1)),
            isCurrent: i == parts.length - 1,
          ),
      ],
      recentPaths: [
        for (final path in localController.pathHistory)
          LibraryRecentPathViewData(
            label: p.basename(path).isEmpty ? path : p.basename(path),
            path: path,
          ),
      ],
      sortBy: localController.sortBy,
      sortAscending: localController.sortAscending,
      status: _directoryStatusData(),
      searchKeyword: _searchKeyword,
      filter: _directoryFilter.value,
      isLoading: localController.isLoading,
      isIndexing: localController.isIndexingLibrary,
      isFetchingPosters: localController.isFetchingPosters,
      isFetchingMediaInfo: localController.isFetchingMediaInfo,
      isFetchingThumbnails: localController.isFetchingThumbnails,
      isMatchingMetadata: localController.isScrapingTmdb,
      canScanLibrary: !localController.isLoading &&
          !localController.isIndexingLibrary &&
          localController.mediaSources.isNotEmpty,
      canOpenLibrary: localController.mediaLibraryVideoCount > 0,
      canNavigateUp: localController.currentPath.isNotEmpty &&
          p.dirname(localController.currentPath) != localController.currentPath,
      canReadMediaInfo: !localController.isLoading &&
          !localController.isFetchingMediaInfo &&
          localController.currentPath.isNotEmpty,
      canGenerateThumbnails: !localController.isLoading &&
          !localController.isFetchingThumbnails &&
          localController.currentPath.isNotEmpty,
      canMatchMetadata: !localController.isLoading &&
          !localController.isScrapingTmdb &&
          localController.localLibraryVideoCount > 0,
    );
  }

  LibrarySourceMenu _sourceMenu() {
    return LibrarySourceMenu(
      data: LibrarySourceMenuViewData(
        enabled:
            !localController.isLoading && !localController.isIndexingLibrary,
        unavailableCount: localController.unavailableMediaSourceCount(),
        sources: [
          for (final source in localController.mediaSources)
            LibrarySourceViewData(
              id: source.path,
              name: source.name,
              path: source.path,
              subtitle: _buildMediaSourceSubtitle(source),
              isAvailable: localController.isMediaSourceAvailable(source),
              isCurrent: source.path == localController.currentPath,
            )
        ],
      ),
      onOpen: (source) => _enterDirectory(source.path),
      onRemove: (source) {
        final match = localController.mediaSources
            .where((item) => item.path == source.path)
            .firstOrNull;
        if (match != null) {
          return _confirmRemoveMediaSource(match);
        }
      },
      onRemoveUnavailable: _confirmRemoveUnavailableMediaSources,
    );
  }

  LibraryDirectoryStatusViewData _directoryStatusData() {
    if (localController.isIndexingLibrary) {
      return LibraryDirectoryStatusViewData(
        kind: LibraryDirectoryStatusKind.indexing,
        label: localController.libraryIndexProgress.isEmpty
            ? '正在扫描媒体库'
            : localController.libraryIndexProgress,
        currentFile: localController.libraryIndexCurrentFile,
        progress: localController.libraryIndexTotal > 0
            ? localController.libraryIndexProgressValue.clamp(0, 1)
            : null,
        progressLabel:
            '${(localController.libraryIndexProgressValue * 100).clamp(0, 100).round()}%',
      );
    }
    if (localController.isLoading) {
      final progress = localController.directoryScanProgress;
      return LibraryDirectoryStatusViewData(
        kind: LibraryDirectoryStatusKind.loading,
        label: progress == null
            ? '正在扫描当前目录，可随时切换文件夹'
            : '已检查 ${progress.processedEntries} 项，找到 ${progress.videoCount} 个视频',
      );
    }
    if (localController.libraryIndexFailures.isNotEmpty ||
        localController.libraryIndexChanges.isNotEmpty) {
      return LibraryDirectoryStatusViewData(
          kind: LibraryDirectoryStatusKind.indexFailures,
          label:
              '${localController.libraryIndexChanges.length} 项变更 · ${localController.libraryIndexFailures.length} 项扫描失败');
    }
    if (localController.isScrapingTmdb) {
      return LibraryDirectoryStatusViewData.matchingMetadata(
          label: localController.tmdbScrapeProgress,
          current: localController.tmdbScrapeCurrent,
          total: localController.tmdbScrapeTotal);
    }
    if (localController.isFetchingPosters) {
      return LibraryDirectoryStatusViewData(
          kind: LibraryDirectoryStatusKind.fetchingPosters,
          label: localController.posterProgress,
          currentFile: localController.posterCurrentFile,
          progress: localController.posterTotal > 0
              ? localController.posterProgressValue.clamp(0, 1)
              : null,
          progressLabel: localController.posterTotal > 0
              ? '${(localController.posterProgressValue * 100).clamp(0, 100).round()}%'
              : '');
    }
    if (localController.isFetchingMediaInfo) {
      return LibraryDirectoryStatusViewData(
          kind: LibraryDirectoryStatusKind.fetchingMediaInfo,
          label: localController.mediaInfoCurrentFile.isEmpty
              ? '正在读取媒体信息'
              : localController.mediaInfoCurrentFile,
          progressLabel: localController.mediaInfoTotal > 0
              ? '${localController.mediaInfoCurrent}/${localController.mediaInfoTotal}'
              : '');
    }
    if (localController.isFetchingThumbnails) {
      return LibraryDirectoryStatusViewData(
          kind: LibraryDirectoryStatusKind.fetchingThumbnails,
          label: localController.thumbnailCurrentFile.isEmpty
              ? '正在生成缩略图'
              : localController.thumbnailCurrentFile,
          progressLabel: localController.thumbnailTotal > 0
              ? '${localController.thumbnailCurrent}/${localController.thumbnailTotal}'
              : '');
    }
    if (localController.directoryScanStopped) {
      return const LibraryDirectoryStatusViewData(
          kind: LibraryDirectoryStatusKind.idle, label: '已停止扫描当前目录');
    }
    final groups = _visibleGroups.value;
    final videos =
        groups.fold<int>(0, (count, group) => count + group.episodeCount);
    final searchSuffix = _searchKeyword.isEmpty &&
            _directoryFilter.value == LibraryDirectoryFilter.all
        ? ''
        : ' · 已筛选';
    final librarySuffix = localController.localLibraryVideoCount == 0
        ? ''
        : ' · 媒体库 ${localController.localLibraryVideoCount} 个视频/${localController.localLibrarySeriesCount} 个系列';
    return LibraryDirectoryStatusViewData(
        kind: LibraryDirectoryStatusKind.idle,
        showInline: false,
        label: '$videos 个视频$searchSuffix$librarySuffix');
  }

  Widget _mediaGrid(BuildContext context) {
    final library = localController.localMediaLibrary;
    if (!identical(_pathLibrary, library)) {
      _pathLibrary = library;
      _librarySeriesByPath = {
        for (final series in library.series)
          for (final episode in series.episodes)
            if (episode.localItem case final item?)
              LocalMediaIndexItem.normalizePath(item.path): series,
      };
    }
    final groups = _visibleGroups.value;
    final groupById = {
      for (final group in groups) group.firstEpisode.path: group,
    };
    return LibraryMediaGrid(
      data: LibraryMediaGridViewData(
        currentPath: localController.currentPath,
        isLoading: localController.isLoading,
        scanStopped: localController.directoryScanStopped,
        hasUnscannedDirectories:
            localController.lastDirectoryScan?.hasUnscannedDirectories ?? false,
        errorMessage: localController.errorMessage,
        recognitionDescription: MediaRecognitionSettings.describeThreshold(
          localController.lastDirectoryScan?.minSizeBytes ??
              MediaRecognitionSettings.localDefaultBytes,
        ),
        filteredBySizeCount:
            localController.lastDirectoryScan?.filteredBySizeCount ?? 0,
        sourceAccessible:
            localController.lastDirectoryScan?.sourceAccessible ?? true,
        hasSearchFilter: _searchKeyword.isNotEmpty &&
            localController.items.isNotEmpty &&
            groups.isEmpty,
        items: [for (final group in groups) _mediaItemData(group)],
      ),
      scrollController: _scrollController,
      onPickDirectory: _pickDirectory,
      onRetry: localController.refresh,
      onRecognitionSettings: () =>
          Modular.to.pushNamed('/settings/media-recognition'),
      onClearSearch: _clearSearch,
      onResetDirectoryFilter:
          _directoryFilter.value == LibraryDirectoryFilter.all ||
                  _directoryGroups.value.isEmpty
              ? null
              : () => _setDirectoryFilter(LibraryDirectoryFilter.all),
      trailingBuilder: (context, item) {
        final group = groupById[item.id];
        return group == null
            ? const SizedBox.shrink()
            : _localMediaMenu(context, group);
      },
      onPlay: (item) {
        final group = groupById[item.id];
        if (group != null) _playGroup(group);
      },
      onShowActions: (item) {
        final group = groupById[item.id];
        if (group != null) return _showGroupActions(context, group);
      },
    );
  }

  LibraryMediaItemViewData _mediaItemData(LocalVideoGroup group) {
    final series = _librarySeriesForGroup(group);
    final isScraping = localController.isFetchingPosters &&
        (localController.posterCurrentFile == group.title ||
            group.episodes.any(
              (item) => localController.posterCurrentFile == item.name,
            ));
    return _mediaViewDataBuilder.build(
      group,
      watchStates: _posterStates,
      isScraping: isScraping,
      librarySeries: series,
      userState: series == null ? null : _userStates[series.key],
      classificationMode: _classificationMode,
      networkCoverUrl: localController.tmdbPosterUrlForPaths(
        group.episodes.map((item) => item.path),
      ),
    );
  }

  String _buildMediaSourceSubtitle(LocalMediaSource source) {
    return _mediaViewDataBuilder.buildMediaSourceSubtitle(
      source,
      isAvailable: localController.isMediaSourceAvailable(source),
    );
  }

  String _breadcrumbLabel(String part) {
    if (part == p.separator) {
      return p.separator;
    }
    return part.endsWith(p.separator)
        ? part.substring(0, part.length - 1)
        : part;
  }

  // 路径栏、状态行和网格共享同一份分组。只有目录或索引变化时才重建检索字段。
  late final _directoryGroups = Computed(() {
    final items = localController.items;
    return _seriesGrouper.group(items);
  });

  late final _directorySearch = Computed(() {
    final indexed = {
      for (final item in localController.localLibraryItems)
        item.location.stableId: item,
    };
    return {
      for (final group in _directoryGroups.value)
        group: MediaSearchTitles([
          ...group.searchTitles,
          for (final episode in group.episodes)
            if (indexed[episode.location.stableId] case final item?) ...[
              item.seriesName,
              ...item.originalNames,
              item.tmdb?.title,
              item.tmdb?.originalTitle,
              ...?item.tmdb?.aliases,
            ],
        ]),
    };
  });

  late final _visibleGroups = Computed(() {
    final keyword = _searchKeyword;
    final selected = _directoryFilter.value;
    final groups = keyword.isEmpty
        ? _directoryGroups.value
        : [
            for (final entry in _directorySearch.value.entries)
              if (entry.value.matchesNormalized(keyword)) entry.key,
          ];
    if (selected == LibraryDirectoryFilter.all) return groups;
    return groups
        .where((group) => switch (selected) {
              LibraryDirectoryFilter.all => true,
              LibraryDirectoryFilter.single => !group.hasMultipleEpisodes,
              LibraryDirectoryFilter.multiple => group.hasMultipleEpisodes,
              LibraryDirectoryFilter.unmatched => !_groupHasTmdbMatch(group),
            })
        .toList(growable: false);
  });
}

/// 可展开的媒体简介区块。
class _MediaSummaryBlock extends StatefulWidget {
  const _MediaSummaryBlock({required this.summary});
  final String summary;

  @override
  State<_MediaSummaryBlock> createState() => _MediaSummaryBlockState();
}

class _MediaSummaryBlockState extends State<_MediaSummaryBlock> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            widget.summary,
            maxLines: _expanded ? null : 2,
            overflow: _expanded ? null : TextOverflow.ellipsis,
            style: textTheme.bodySmall?.copyWith(
              color: colorScheme.outline,
              height: 1.4,
            ),
          ),
          GestureDetector(
            onTap: () => setState(() => _expanded = !_expanded),
            child: Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                _expanded ? '收起' : '展开简介',
                style: textTheme.labelSmall?.copyWith(
                  color: colorScheme.primary,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

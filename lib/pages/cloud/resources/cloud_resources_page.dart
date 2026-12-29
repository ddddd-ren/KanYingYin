import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kanyingyin/bean/dialog/async_confirmation_dialog.dart';
import 'package:kanyingyin/features/cloud/application/cloud_resources_toolbar.dart';
import 'package:kanyingyin/features/episode_matching/application/cloud_episode_match_service.dart';
import 'package:kanyingyin/features/episode_matching/presentation/manual_episode_match_dialog.dart';
import 'package:kanyingyin/features/library/presentation/library_media_grid.dart';
import 'package:kanyingyin/features/library/presentation/library_toolbar.dart';
import 'package:kanyingyin/features/library/application/media_library_classification.dart';
import 'package:kanyingyin/features/library/application/media_library_user_state.dart';
import 'package:kanyingyin/features/library/application/media_library_user_state_repository.dart';
import 'package:kanyingyin/features/library/presentation/media_classification_dialog.dart';
import 'package:kanyingyin/features/settings/application/typed_settings.dart';
import 'package:kanyingyin/services/media_recognition_settings.dart';
import 'package:kanyingyin/modules/cloud/cloud_file_entry.dart';
import 'package:kanyingyin/modules/cloud/cloud_resource_tmdb_record.dart';
import 'package:kanyingyin/modules/cloud/cloud_source.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resource_collection.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resource_episode_sheet.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_hidden_video_dialogs.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resource_playback_request.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resource_poster_wall.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_media_details_dialog.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resources_controller.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_tmdb_match_dialog.dart';
import 'package:kanyingyin/pages/video/local_video_controller.dart';
import 'package:kanyingyin/platform/app_platform.dart';
import 'package:kanyingyin/platform/app_platform_io.dart';
import 'package:kanyingyin/providers/cloud_library_controller.dart';
import 'package:kanyingyin/services/cloud/cloud_playback_resolver.dart';
import 'package:kanyingyin/services/cloud/cloud_media_library.dart';
import 'package:kanyingyin/services/cloud/cloud_remote_ref.dart';
import 'package:kanyingyin/services/cloud/cloud_resource_tmdb_search.dart';
import 'package:kanyingyin/services/cloud/cloud_work_tmdb_service.dart';
import 'package:kanyingyin/services/tmdb/tmdb_prepared_search.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_options.dart';
import 'package:kanyingyin/services/tmdb/tmdb_vision_model_client.dart';
import 'package:kanyingyin/services/cloud/cloud_tmdb_subject_builder.dart';
import 'package:kanyingyin/services/tmdb/tmdb_ai_search_assist.dart';
import 'package:kanyingyin/services/tmdb/tmdb_vision_model_credentials.dart';
import 'package:kanyingyin/utils/logger.dart';

String cloudPlaybackFailureDiagnostic(
  CloudSource source,
  Object error, {
  AppPlatformCapabilities? capabilities,
}) {
  final platform = capabilities ?? detectAppPlatform();
  final profile = platform.isAndroidTv
      ? 'android_tv_safe'
      : platform.isAndroid
          ? 'android'
          : 'windows';
  return 'CloudResourcesPage: playback failed '
      'provider=${source.type.name} sourceId=${source.id} '
      'stage=resolve-or-load sdk=${platform.androidSdkInt} '
      'profile=$profile errorType=${error.runtimeType}';
}

typedef CloudSourceAddCallback = FutureOr<String?> Function();

enum _CloudAddAction { quark, p115, baidu, xunlei, openList }

class CloudResourcesPage extends StatefulWidget {
  const CloudResourcesPage({
    super.key,
    this.controller,
    this.onAddQuark,
    this.onAdd115,
    this.onAddBaidu,
    this.onAddXunlei,
    this.onAddOpenList,
    this.onManageSources,
    this.onPlayRequest,
    this.onDeleteSource,
    this.capabilities,
    this.userStateRepository,
    this.settings,
  });

  final CloudResourcesController? controller;
  final CloudSourceAddCallback? onAddQuark;
  final CloudSourceAddCallback? onAdd115;
  final CloudSourceAddCallback? onAddBaidu;
  final CloudSourceAddCallback? onAddXunlei;
  final CloudSourceAddCallback? onAddOpenList;
  final VoidCallback? onManageSources;
  final FutureOr<void> Function(CloudResourcePlaybackRequest request)?
      onPlayRequest;
  final FutureOr<void> Function(String sourceId)? onDeleteSource;
  final AppPlatformCapabilities? capabilities;
  final MediaLibraryUserStateRepository? userStateRepository;
  final TypedSettings? settings;

  @override
  State<CloudResourcesPage> createState() => _CloudResourcesPageState();
}

class _CloudResourcesPageState extends State<CloudResourcesPage> {
  late final CloudResourcesController _controller;
  int _reconciledVersion = 0;
  int _classificationLoad = 0;
  late final AppPlatformCapabilities _capabilities;
  final CloudPlaybackResolver _playbackResolver = CloudPlaybackResolver();
  final CloudPlaybackNavigationCoordinator _playbackNavigation =
      CloudPlaybackNavigationCoordinator();
  final CloudResourcesToolbarPolicy _toolbarPolicy =
      const CloudResourcesToolbarPolicy();
  bool _batchScraping = false;
  int _batchCurrent = 0;
  int _batchTotal = 0;
  bool _autoOrganizing = false;
  CloudResourceAutoOrganizeProgress? _autoOrganizeProgress;
  late final MediaLibraryUserStateRepository _userStateRepository;
  late final TextEditingController _searchController;

  @override
  void initState() {
    super.initState();
    _controller = widget.controller ?? Modular.get<CloudResourcesController>();
    _capabilities = widget.capabilities ?? detectAppPlatform();
    _searchController = TextEditingController(text: _controller.query);
    _controller.addListener(_refresh);
    _userStateRepository =
        widget.userStateRepository ?? MediaLibraryUserStateRepository();
    MediaLibraryUserStateRepository.changes.addListener(_reloadClassifications);
    _controller.mediaLibrarySnapshotListenable
        .addListener(_reloadClassifications);
    _reloadClassifications();
    _controller.ensureLoaded(startScan: !_capabilities.isAndroidTv);
  }

  @override
  void dispose() {
    MediaLibraryUserStateRepository.changes
        .removeListener(_reloadClassifications);
    _controller.mediaLibrarySnapshotListenable
        .removeListener(_reloadClassifications);
    _playbackNavigation.invalidate();
    _controller.removeListener(_refresh);
    _searchController.dispose();
    super.dispose();
  }

  Future<TmdbVisionSuggestion?> _identifyCloudTitle(
    CloudResourceMediaGroup group,
  ) async {
    final config = TmdbVisionModelConfig.fromMap(
      Modular.get<TypedSettings>().get('tmdbVisionModel'),
    );
    if (!config.enabled || !config.isConfigured) {
      throw StateError('请先在我页配置 AI 识别与分类模型');
    }
    final key = await Modular.get<TmdbVisionModelCredentials>().read();
    if (key.isEmpty) throw StateError('请先在我页配置 AI 识别与分类模型 API Key');
    if (_isWorkGroup(group)) {
      return Modular.get<TmdbAiSearchAssist>().identify(
        const CloudTmdbSubjectBuilder()
            .forWork(_controller.workForGroup(group)),
      );
    }
    final paths = group.videos
        .take(3)
        .map((video) => video.remotePath
            .replaceAll('\\', '/')
            .split('/')
            .where((part) => part.isNotEmpty)
            .toList())
        .toList();
    final names = <String>{
      for (final parts in paths)
        ...parts.skip(parts.length > 3 ? parts.length - 3 : 0),
    }.toList();
    return Modular.get<TmdbVisionModelClient>().identify(
      config: config,
      apiKey: key,
      fileName: names.lastOrNull ?? '',
      sourceNames: names,
      frames: const <Uint8List>[],
    );
  }

  void _refresh() {
    if (!mounted) return;
    if (_searchController.text != _controller.query) {
      _searchController.value = TextEditingValue(
        text: _controller.query,
        selection: TextSelection.collapsed(offset: _controller.query.length),
      );
    }
    setState(() {});
  }

  Future<void> _reloadClassifications() async {
    final generation = ++_classificationLoad;
    try {
      final states = await _userStateRepository.getAll();
      if (!mounted || generation != _classificationLoad) return;
      final settings = widget.settings ?? Modular.get<TypedSettings>();
      final value = settings.readRaw(SettingBoxKey.mediaClassificationMode);
      if (!mounted) return;
      _controller.updateClassifications(
          states,
          MediaClassificationMode.values.firstWhere(
            (mode) => mode.name == value,
            orElse: () => MediaClassificationMode.conservative,
          ));
      final version = _controller.mediaLibrarySnapshotVersion;
      if (!_controller.mediaLibrarySnapshotComplete ||
          version == _reconciledVersion ||
          !states.keys.any((key) => !key.startsWith('local|'))) {
        return;
      }
      _reconciledVersion = version;
      final cached = _controller.cachedMediaLibrarySnapshot;
      await _userStateRepository.reconcile({
        for (final series in cached.series)
          series.key:
              series.episodes.map((episode) => episode.stableId).toSet(),
      },
          sourceIds: {
            for (final source in cached.filters)
              if (source.id != 'all') source.id
          },
          isCurrent: () =>
              mounted &&
              _controller.mediaLibrarySnapshotComplete &&
              version == _controller.mediaLibrarySnapshotVersion);
    } on Object {
      if (generation == _classificationLoad) _reconciledVersion = 0;
      // 暂不可读时保留当前选择，不因恢复失败清空人工分类。
    }
  }

  Future<void> _reviewClassifications(bool needsConfirmation) async {
    final source = _controller.selectedSource;
    if (source == null) return;
    try {
      await _controller.ensureMediaLibrarySnapshot();
      await _reloadClassifications();
      if (!mounted || _controller.selectedSource?.id != source.id) return;
      await showMediaClassificationReviewDialog(
        context,
        seriesProvider: () => _controller.mediaLibrarySnapshot.series
            .where((item) => item.sourceId == source.id)
            .toList(growable: false),
        sourceLabel: source.name,
        userStatesProvider: () => _controller.classificationStates,
        modeProvider: () => _controller.classificationMode,
        initialNeedsConfirmation: needsConfirmation,
        libraryListenable: _controller,
        onEdit: (series) async {
          final group = _controller.classificationGroupForSeries(series);
          if (group == null) {
            _showMessage('作品已不在当前来源中，请刷新后重试');
            return;
          }
          await _editTags(group, librarySeries: series);
        },
        onOpen: (series) async {
          final group = _controller.classificationGroupForSeries(series);
          if (group == null) {
            _showMessage('作品已不在当前来源中，请刷新后重试');
            return;
          }
          await _showMediaDetails(group);
        },
      );
    } on Object {
      if (mounted) _showMessage('分类列表加载失败，请重试');
    }
  }

  Future<void> _addCloudSource(_CloudAddAction action) async {
    final callback = switch (action) {
      _CloudAddAction.quark => widget.onAddQuark,
      _CloudAddAction.p115 => widget.onAdd115,
      _CloudAddAction.baidu => widget.onAddBaidu,
      _CloudAddAction.xunlei => widget.onAddXunlei,
      _CloudAddAction.openList => widget.onAddOpenList,
    };
    final sourceId = callback != null
        ? await callback()
        : await Modular.to.pushNamed<String>(_routeFor(action));
    if (!mounted || sourceId == null || sourceId.isEmpty) return;
    await _controller.reloadSourcesAndSnapshot(
      preferredSourceId: sourceId,
    );
    if (!mounted || _controller.errorMessage == null) return;
    _showMessage('网盘来源刷新失败，已保留当前媒体库，请重试');
  }

  String _routeFor(_CloudAddAction action) => switch (action) {
        _CloudAddAction.quark => '/settings/cloud-sources/quark/edit',
        _CloudAddAction.p115 => '/settings/cloud-sources/115/edit',
        _CloudAddAction.baidu => '/settings/cloud-sources/baidu/edit',
        _CloudAddAction.xunlei => '/settings/cloud-sources/xunlei/edit',
        _CloudAddAction.openList => '/settings/cloud-sources/openlist/edit',
      };

  Future<void> _recoverSource() async {
    final source = _controller.selectedSource;
    if (source == null) return;
    final route = switch (source.type) {
      CloudSourceType.openList => '/settings/cloud-sources/openlist/edit',
      CloudSourceType.quark => '/settings/cloud-sources/quark/edit',
      CloudSourceType.baidu => '/settings/cloud-sources/baidu/edit',
      CloudSourceType.xunlei => '/settings/cloud-sources/xunlei/edit',
      CloudSourceType.p115 => '/settings/cloud-sources/115/edit',
    };
    await Modular.to.pushNamed(route, arguments: source);
    if (!mounted) return;
    await _controller.reloadSourcesAndSnapshot(preferredSourceId: source.id);
    await _controller.refresh();
  }

  void _manageSources() {
    final callback = widget.onManageSources;
    if (callback != null) {
      callback();
    } else {
      Modular.to.pushNamed('/settings/cloud-sources');
    }
  }

  Future<void> _play(
    CloudResourceMediaGroup group,
    CloudFileEntry entry,
  ) async {
    final source = _controller.selectedSource;
    if (source == null) return;
    final generation = _playbackNavigation.tryBegin();
    if (generation == null) return;
    try {
      await _controller.ensureMediaLibrarySnapshot();
      if (!mounted ||
          !_playbackNavigation.isCurrent(generation) ||
          _controller.selectedSource?.id != source.id) {
        return;
      }
      final currentGroups = _controller.collection.groups.where((candidate) =>
          candidate.videos.any((video) =>
              video.id == entry.id && video.remotePath == entry.remotePath));
      final matches = currentGroups.take(2).toList(growable: false);
      final currentGroup = matches.length == 1 ? matches.single : group;
      final sourceSeries = _controller.mediaLibrarySnapshot.series
          .where((series) =>
              series.sourceId == source.id &&
              series.seriesKey == currentGroup.workKey)
          .firstOrNull;
      final request = buildCloudResourcePlaybackRequest(
        sourceId: source.id,
        group: currentGroup,
        selected: entry,
        subtitleFor: _matchingSubtitle,
        legacySeriesTitles: sourceSeries?.legacySeriesTitles ?? const [],
      );
      final callback = widget.onPlayRequest;
      if (callback != null) {
        await callback(request);
        return;
      }
      await Modular.get<LocalVideoController>().openCloudPlayback(
        seriesTitle: request.seriesTitle,
        workKey: request.workKey,
        legacySeriesTitles: request.legacySeriesTitles,
        targets: request.targets,
        selectedStableId: request.selectedStableId,
        resolver: _playbackResolver.resolve,
      );
      if (!mounted || !_playbackNavigation.isCurrent(generation)) return;
      await Modular.to.pushNamed('/video/');
    } on Object catch (error, stackTrace) {
      AppLogger().w(
        cloudPlaybackFailureDiagnostic(
          source,
          error,
          capabilities: _capabilities,
        ),
        stackTrace: stackTrace,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('网盘视频解析或加载失败')),
      );
    } finally {
      _playbackNavigation.finish(generation);
    }
  }

  Future<void> _openGroup(CloudResourceMediaGroup group) async {
    final isAndroidMobile =
        _capabilities.isAndroid && !_capabilities.isAndroidTv;
    if (!isAndroidMobile && !group.isSeries && group.videos.length == 1) {
      await _play(group, group.anchor);
      return;
    }
    final source = _controller.selectedSource;
    if (source == null || !mounted) return;
    var currentGroup = group;
    final selected = await showCloudResourceEpisodeSheet(
      context: context,
      sourceId: source.id,
      group: group,
      groupListenable: _controller,
      userStatesProvider: () => _controller.classificationStates,
      classificationModeProvider: () => _controller.classificationMode,
      classificationSeriesForGroup: _controller.classificationSeriesForGroup,
      groupProvider: () {
        if (_controller.selectedSource?.id != source.id) return currentGroup;
        final matches = _controller.collection.groups
            .where((candidate) => candidate.videos.any((video) =>
                currentGroup.videos.any((original) => original.id.isNotEmpty
                    ? video.id == original.id
                    : video.remotePath == original.remotePath)))
            .take(2)
            .toList(growable: false);
        if (matches.length == 1) currentGroup = matches.single;
        return currentGroup;
      },
      subtitleVideoKeys: _subtitleVideoKeys(source.id),
      sourceName: source.name,
      capabilities: _capabilities,
    );
    if (selected != null && mounted) await _play(currentGroup, selected);
  }

  Future<void> _hideVideos(CloudResourceMediaGroup group) async {
    final selected = await showCloudHideVideoDialog(
      context: context,
      videos: group.videos,
    );
    if (selected == null || selected.isEmpty || !mounted) return;
    try {
      await _controller.hideVideos(selected);
      if (mounted) _showMessage('已隐藏 ${selected.length} 个视频');
    } on Object {
      if (mounted) _showMessage('隐藏设置保存失败，请重试');
    }
  }

  CloudRemoteRef? _matchingSubtitle(CloudFileEntry video) =>
      _controller.subtitleFor(video);

  Set<String> _subtitleVideoKeys(String sourceId) => _controller.entries
      .where(_controller.hasSubtitle)
      .map(
        (entry) => cloudResourceTmdbKey(
          sourceId: sourceId,
          remoteId: entry.id,
          remotePath: entry.remotePath,
        ),
      )
      .toSet();

  Future<void> _scrapeEntry(CloudResourceMediaGroup group) async {
    await _openTmdbDialog(group, rematch: false);
  }

  Future<void> _rematchEntry(CloudResourceMediaGroup group) async {
    await _openTmdbDialog(group, rematch: true);
  }

  Future<void> _rescrapeWork(CloudResourceMediaGroup group) async {
    if (!await _confirmWholeWork(group) || !mounted) return;
    await _openTmdbDialog(group, rematch: true, wholeWork: true);
  }

  Future<bool> _confirmWholeWork(CloudResourceMediaGroup group,
      {String? newTitle}) async {
    final seasons = _controller
        .worksForGroup(group)
        .expand((work) => work.seasons.map((season) => season.seasonNumber))
        .where((number) => number > 0)
        .toSet()
        .toList()
      ..sort();
    return await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            key: const ValueKey<String>('cloud-whole-work-confirmation'),
            title: Text(newTitle == null ? '重新刮削整部剧' : '更换整部剧匹配'),
            content: Text(
              '${newTitle == null ? '将更新“${group.seriesName}”' : '将“${group.seriesName}”匹配为“$newTitle”'}'
              '，影响本地现有的 ${seasons.length} 季资料与海报。网盘原文件不会修改。',
            ),
            actions: <Widget>[
              TextButton(
                  onPressed: () => Navigator.of(context).pop(false),
                  child: const Text('取消')),
              FilledButton(
                  onPressed: () => Navigator.of(context).pop(true),
                  child: const Text('继续整剧更新')),
            ],
          ),
        ) ??
        false;
  }

  Future<void> _manualMatchEntry(CloudResourceMediaGroup group) async {
    await _openTmdbDialog(group, rematch: true);
  }

  Future<void> _matchEpisodes(CloudResourceMediaGroup group) async {
    try {
      final entry = group.anchor;
      final workGroup = _isWorkGroup(group);
      final draft = workGroup
          ? _controller.tmdbDraftForGroup(group)
          : _controller.tmdbDraftFor(entry);
      final selected = await showDialog<TmdbMetadata>(
        context: context,
        builder: (_) => TmdbMatchDialog<TmdbMetadata>(
          title: '选择 TMDB 电视剧',
          safetyText: '仅更新看影音中的资料，不会修改网盘文件',
          draft: TmdbMatchDraft(
            originalName: draft.originalName,
            searchTitle: draft.searchTitle,
            mediaTypeMode: TmdbMediaTypeMode.tv,
            year: draft.year,
            seasonNumber: draft.seasonNumber,
            episodeNumber: draft.episodeNumber,
          ),
          initialOptions: _controller.tmdbScrapeOptions.copyWith(
            mediaTypeMode: TmdbMediaTypeMode.tv,
          ),
          onIdentify: () => _identifyCloudTitle(group),
          onSearch: (request) async {
            final prepared = CloudResourceTmdbSearchRequest(
              queryTitle: request.queryTitle,
              queryYear: request.queryYear,
              mediaTypeMode: TmdbMediaTypeMode.tv,
              options: request.options.copyWith(
                mediaTypeMode: TmdbMediaTypeMode.tv,
              ),
            );
            if (workGroup) {
              return TmdbPreparedSearchOutcome(
                ranked: await _controller.searchWorkTmdb(group, prepared),
              );
            }
            return TmdbPreparedSearchOutcome(
              ranked: (await _controller.searchTmdb(entry, prepared)).ranked,
            );
          },
          onApply: (candidate, _) async {
            if (candidate.metadata.mediaType != TmdbMediaType.tv) {
              throw StateError('请选择电视剧作品');
            }
            return candidate.metadata;
          },
        ),
      );
      if (!mounted || selected == null) return;

      final matchController =
          await _controller.manualEpisodeMatchControllerForGroup(
        group: group,
        selectedSeries: selected,
      );
      if (!mounted) return;
      CloudEpisodeMatchSaveOutcome? saveOutcome;
      var saved = false;
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => ManualEpisodeMatchDialog<void>(
          controller: matchController,
          onSave: (metadata, seasonNumber, assignments) async {
            saveOutcome = await _controller.saveManualEpisodeAssignments(
              group: group,
              assignments: assignments,
              metadata: metadata,
              selectedSeasonNumber: seasonNumber,
            );
            saved = true;
          },
        ),
      );
      if (!mounted || !saved) return;
      _showMessage(saveOutcome?.indexSynced == false
          ? '剧集匹配规则已保存，将在下次扫描时生效'
          : '剧集匹配已保存');
    } on Object catch (error) {
      if (!mounted) return;
      _showMessage(_manualEpisodeErrorMessage(error));
    }
  }

  Future<void> _openTmdbDialog(
    CloudResourceMediaGroup group, {
    required bool rematch,
    bool wholeWork = false,
  }) async {
    try {
      final entry = group.anchor;
      final workGroup = _isWorkGroup(group);
      final seasonScoped =
          workGroup && group.seasonNumber != null && !wholeWork;
      final outcome = await showDialog<CloudResourceTmdbSelectionOutcome>(
        context: context,
        builder: (context) => CloudTmdbMatchDialog(
          title: seasonScoped
              ? '第 ${group.seasonNumber} 季 TMDB 刮削'
              : wholeWork
                  ? '整部剧 TMDB 刮削'
                  : rematch
                      ? '重新匹配 TMDB'
                      : 'TMDB 刮削',
          safetyText: '仅更新看影音中的资料，不会修改网盘文件',
          draft: workGroup
              ? _controller.tmdbDraftForGroup(group)
              : _controller.tmdbDraftFor(entry),
          initialOptions: _controller.tmdbScrapeOptions,
          onIdentify: () => _identifyCloudTitle(group),
          errorMessageBuilder: (error) {
            if (error is StateError && error.message == '整剧更新已取消') {
              return '整剧更新已取消，原资料未修改';
            }
            return _tmdbErrorMessage(error);
          },
          onSearch: (request) async {
            if (workGroup) {
              return CloudResourceTmdbSearchOutcome(
                ranked: await _controller.searchWorkTmdb(group, request),
              );
            }
            return _controller.searchTmdb(entry, request);
          },
          onApply: (candidate, options) async {
            if (!workGroup) {
              return _controller.applyTmdbCandidate(
                entry,
                candidate,
                options: options,
              );
            }
            CloudWorkTmdbSelectionOutcome selected;
            try {
              selected = await _controller.applyWorkTmdbCandidate(
                group,
                candidate,
                options: options,
                wholeWork: wholeWork,
              );
            } on CloudWorkTmdbIdentityChangeException {
              if (!mounted ||
                  !await _confirmWholeWork(group,
                      newTitle: candidate.metadata.title)) {
                throw StateError('整剧更新已取消');
              }
              if (!mounted) throw StateError('整剧更新已取消');
              selected = await _controller.applyWorkTmdbCandidate(
                group,
                candidate,
                options: options,
                wholeWork: true,
              );
            }
            final metadata = selected.record.metadata!;
            return CloudResourceTmdbSelectionOutcome(
              record: CloudResourceTmdbRecord.matched(
                sourceId: selected.record.sourceId,
                remoteId: entry.id,
                remotePath: entry.remotePath,
                displayName: group.displayName,
                resourceKind: CloudResourceKind.standaloneVideo,
                metadata: metadata,
                checkedAt: selected.record.checkedAt,
                posterCachePath: selected.record.posterCachePath,
              ),
              posterCached: selected.posterCached,
              indexSynced: selected.indexSynced,
            );
          },
        ),
      );
      if (!mounted || outcome == null) return;
      final title = outcome.record.title ?? entry.name;
      final propagation = outcome.seriesPropagation;
      String message;
      if (propagation.eligible && !propagation.ruleSaved) {
        message =
            '已保存“$title”，并匹配 ${propagation.propagatedCount} 个分集，但自动继承规则保存失败';
      } else if (propagation.propagatedCount > 0) {
        message = '已保存“$title”，并自动匹配同目录 ${propagation.propagatedCount} 个分集';
      } else if (!outcome.posterCached && !outcome.indexSynced) {
        message = '已保存“$title”，海报暂未缓存，媒体索引将在下次加载时重试';
      } else if (!outcome.posterCached) {
        message = '已保存“$title”，海报暂未缓存';
      } else if (!outcome.indexSynced) {
        message = '已保存“$title”，媒体索引将在下次加载时重试';
      } else {
        message = '已保存“$title”的匹配信息';
      }
      if (propagation.indexSyncFailures > 0) {
        message =
            '$message，另有 ${propagation.indexSyncFailures} 个分集的媒体索引将在下次加载时重试';
      }
      _showMessage(message);
    } on Object catch (error) {
      if (!mounted) return;
      _showMessage(_tmdbErrorMessage(error));
    }
  }

  bool _isWorkGroup(CloudResourceMediaGroup group) {
    return _controller.works.any((work) => work.workKey == group.workKey);
  }

  Future<void> _editTitle(CloudResourceMediaGroup group) async {
    final entry = group.anchor;
    final workGroup = _isWorkGroup(group);
    final workRecord = workGroup ? _controller.workRecordForGroup(group) : null;
    final record = workGroup ? null : _controller.tmdbRecordFor(entry);
    var inputValue = workGroup
        ? workRecord?.scrapeTitleOverride ??
            workRecord?.metadata?.title ??
            group.seriesName
        : record?.effectiveTitle ?? entry.name;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        String? errorText;
        var saving = false;
        return StatefulBuilder(
          builder: (context, setDialogState) => AlertDialog(
            title: Text(workGroup ? '修改刮削名称' : '修改剧名'),
            content: TextFormField(
              key: const ValueKey<String>('cloud-title-input'),
              initialValue: inputValue,
              autofocus: true,
              maxLines: 1,
              decoration: InputDecoration(
                labelText: workGroup ? 'TMDB 搜索名称' : '显示剧名',
                errorText: errorText,
                helperText:
                    workGroup ? '用于整部作品刮削，不会重命名网盘文件' : '只修改看影音中的显示，不会重命名网盘文件',
              ),
              onChanged: (value) => inputValue = value,
              onFieldSubmitted: saving
                  ? null
                  : (value) async {
                      await _saveEditedTitle(
                        group,
                        value,
                        dialogContext,
                        setDialogState,
                        (value) => errorText = value,
                        (value) => saving = value,
                      );
                    },
            ),
            actions: [
              if (workGroup
                  ? workRecord?.scrapeTitleOverride != null
                  : record?.customTitle != null)
                TextButton(
                  onPressed: saving
                      ? null
                      : () async {
                          setDialogState(() => saving = true);
                          try {
                            if (workGroup) {
                              await _controller.clearScrapeTitle(group);
                            } else {
                              await _controller.clearCustomTitle(entry);
                            }
                            if (dialogContext.mounted) {
                              Navigator.of(dialogContext).pop();
                            }
                          } on Object {
                            if (dialogContext.mounted) {
                              setDialogState(() {
                                saving = false;
                                errorText = workGroup ? '修改刮削名称失败' : '修改剧名失败';
                              });
                            }
                          }
                        },
                  child: Text(
                    workGroup ? '清除刮削名称' : '恢复 TMDB 标题',
                  ),
                ),
              TextButton(
                onPressed:
                    saving ? null : () => Navigator.of(dialogContext).pop(),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: saving
                    ? null
                    : () => _saveEditedTitle(
                          group,
                          inputValue,
                          dialogContext,
                          setDialogState,
                          (value) => errorText = value,
                          (value) => saving = value,
                        ),
                child: const Text('保存'),
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _saveEditedTitle(
    CloudResourceMediaGroup group,
    String value,
    BuildContext dialogContext,
    StateSetter setDialogState,
    void Function(String? value) setError,
    void Function(bool value) setSaving,
  ) async {
    final normalized = value.trim();
    if (normalized.isEmpty) {
      setDialogState(
        () => setError(
          _isWorkGroup(group) ? '刮削名称不能为空' : '剧名不能为空',
        ),
      );
      return;
    }
    setDialogState(() {
      setError(null);
      setSaving(true);
    });
    try {
      if (_isWorkGroup(group)) {
        await _controller.saveScrapeTitle(group, normalized);
      } else {
        await _controller.saveCustomTitle(group.anchor, normalized);
      }
      if (dialogContext.mounted) Navigator.of(dialogContext).pop();
    } on Object {
      if (!dialogContext.mounted) return;
      setDialogState(() {
        setSaving(false);
        setError(
          _isWorkGroup(group) ? '修改刮削名称失败' : '修改剧名失败',
        );
      });
    }
  }

  Future<void> _editTags(CloudResourceMediaGroup group,
      {MediaLibrarySeries? librarySeries}) async {
    final sourceId = _controller.selectedSource?.id;
    final series =
        librarySeries ?? _controller.classificationSeriesForGroup(group);
    if (series == null) return;
    final initialTags = _controller.customTagsForGroup(group);
    final initialFilters = _controller.selectedGenres;
    final saved = await showMediaClassificationDialog(
      context,
      series: series,
      state: _controller.classificationStates[series.key] ??
          MediaLibraryUserState.empty,
      mode: _controller.classificationMode,
      customTags: initialTags,
      onSave: (state, tags) async {
        if (_controller.selectedSource?.id != sourceId) {
          throw StateError('网盘来源已切换，请返回当前来源后重试');
        }
        final currentSeries = librarySeries == null
            ? _controller.classificationSeriesForGroup(group)
            : _controller.mediaLibrarySnapshot.series
                .where((item) =>
                    item.key == series.key && item.sourceId == sourceId)
                .firstOrNull;
        if (currentSeries == null) {
          throw StateError('作品已不在媒体库中，请刷新后重试');
        }
        try {
          await _controller.saveCustomTags(group, tags);
          await _userStateRepository.saveClassification(
            series.key,
            categories: state.categoryOverride,
            genres: state.genreOverride,
            mediaIds: currentSeries.episodes.map((episode) => episode.stableId),
          );
        } on Object {
          if (_controller.selectedSource?.id == sourceId) {
            await _controller.saveCustomTags(group, initialTags);
            _controller.clearGenres();
            for (final tag in initialFilters) {
              _controller.toggleGenre(tag);
            }
          }
          rethrow;
        }
        await _reloadClassifications();
      },
    );
    if (saved == true && mounted) _showMessage('标签已保存');
  }

  Future<void> _showMediaDetails(CloudResourceMediaGroup group) async {
    Future<void>? playback;
    await showCloudMediaDetailsDialog(
      context: context,
      item: _controller.detailsFor(group.anchor),
      capabilities: _capabilities,
      onPlay: () => playback ??= _openGroup(group),
      onLoadImages: (kind) => _controller.loadTmdbImagesForItem(
        _controller.detailsFor(group.anchor),
        kind: kind,
      ),
      onSaveImage: (kind, filePath) => _controller.saveTmdbImageForItem(
        _controller.detailsFor(group.anchor),
        kind: kind,
        filePath: filePath,
      ),
      onClearImage: (kind) => _controller.clearTmdbImageForItem(
        _controller.detailsFor(group.anchor),
        kind: kind,
      ),
    );
    await playback;
  }

  Future<void> _scrapeSelectedSource() async {
    if (_batchScraping || _autoOrganizing) return;
    final workGroups = <String, CloudResourceMediaGroup>{
      for (final group in _controller.collection.groups)
        if (_isWorkGroup(group)) group.workKey: group,
    }.values.toList(growable: false);
    final entries = _controller.tmdbEntriesForSelectedSource;
    if (workGroups.isEmpty && entries.isEmpty) {
      _showMessage('当前来源没有需要刮削的资源');
      return;
    }
    setState(() {
      _batchScraping = true;
      _batchCurrent = 0;
      _batchTotal = workGroups.isNotEmpty ? workGroups.length : entries.length;
    });
    var matched = 0;
    var pending = 0;
    var noResult = 0;
    var failed = 0;
    try {
      if (workGroups.isNotEmpty) {
        for (final group in workGroups) {
          if (!mounted) return;
          setState(() => _batchCurrent++);
          try {
            final outcome = await _controller.scrapeWork(group);
            if (outcome.selected != null) {
              matched++;
            } else if (outcome.candidates.isNotEmpty) {
              pending++;
            } else {
              noResult++;
            }
          } on Object {
            failed++;
            continue;
          }
        }
      } else {
        for (final entry in entries) {
          if (!mounted) return;
          setState(() => _batchCurrent++);
          try {
            final outcome = await _controller.scrapeTmdb(entry);
            if (outcome.selected != null) {
              matched++;
            } else if (outcome.candidates.isNotEmpty) {
              pending++;
            } else {
              noResult++;
            }
          } on Object {
            failed++;
            continue;
          }
        }
      }
      if (mounted) {
        _showMessage(
          '当前来源刮削完成：成功 $matched 项，待确认 $pending 项，'
          '无结果 $noResult 项，失败 $failed 项',
        );
      }
    } finally {
      if (mounted) setState(() => _batchScraping = false);
    }
  }

  Future<void> _confirmAutoOrganize() async {
    final source = _controller.selectedSource;
    if (source == null || _autoOrganizing) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('自动批量整理'),
        content: Text(
          '将递归扫描“${source.name}”配置的媒体根目录，并使用 TMDB '
          '为高置信度作品更新中文显示名、海报和简介。\n\n'
          '存在歧义的资源会保持原名，之后仍可手动匹配。'
          '本操作只更新看影音中的元数据，不会修改网盘文件、目录或播放路径。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('开始整理'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _autoOrganizeSource();
  }

  Future<void> _autoOrganizeSource() async {
    setState(() {
      _autoOrganizing = true;
      _autoOrganizeProgress = const CloudResourceAutoOrganizeProgress(
        phase: CloudResourceAutoOrganizePhase.scanning,
        scannedDirectories: 0,
        discoveredTargets: 0,
        completedTargets: 0,
        totalTargets: 0,
      );
    });
    try {
      final summary = await _controller.autoOrganizeSelectedSource(
        onProgress: (progress) {
          if (mounted) setState(() => _autoOrganizeProgress = progress);
        },
      );
      if (!mounted) return;
      _showMessage(
        '自动整理完成：成功 ${summary.matched} 项，待确认 ${summary.pending} 项，'
        '无结果 ${summary.noResult} 项，失败 ${summary.failed} 项，'
        '已跳过 ${summary.skipped} 项',
      );
    } on Object catch (error) {
      if (!mounted) return;
      final text = error.toString();
      if (text.contains('请先在设置中填写 TMDB API Key')) {
        _showMessage('请先在设置中填写 TMDB API Key');
      } else if (text.contains('正在刮削') || text.contains('正在进行')) {
        _showMessage('当前有刮削任务正在进行，请稍后再试');
      } else if (text.contains('目录深度') || text.contains('目录数量')) {
        _showMessage(text.replaceFirst('Bad state: ', ''));
      } else {
        _showMessage('自动整理失败，网盘浏览和播放不受影响');
      }
    } finally {
      if (mounted) {
        setState(() {
          _autoOrganizing = false;
          _autoOrganizeProgress = null;
        });
      }
    }
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  static String _tmdbErrorMessage(Object error) {
    final text = error.toString();
    if (text.contains('请先在设置中填写 TMDB API Key')) {
      return '请先在设置中填写 TMDB API Key';
    }
    return 'TMDB 刮削失败，本地浏览和播放不受影响';
  }

  static String _manualEpisodeErrorMessage(Object error) {
    final text = error
        .toString()
        .replaceFirst(RegExp(r'^\w+(?:Error|Exception):\s*'), '')
        .trim();
    return text.isEmpty ? '剧集匹配失败，请重试' : text;
  }

  Future<void> _confirmRemoveSource() async {
    final source = _controller.selectedSource;
    if (source == null) return;
    await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AsyncConfirmationDialog(
        title: '移除网盘来源',
        content: Text(
          '确定移除“${source.name}”吗？\n\n'
          '只会删除看影音中的来源、凭据、索引和缓存，'
          '不会删除网盘中的任何文件。',
        ),
        confirmLabel: '移除',
        errorMessage: '网盘来源移除失败，请重试',
        onConfirm: () async {
          final callback = widget.onDeleteSource;
          if (callback != null) {
            await callback(source.id);
          } else {
            await Modular.get<CloudLibraryController>().delete(source.id);
          }
          await _controller.load();
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final sources = _controller.sources;
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            _toolbar(sources),
            if (!_controller.scanning && _controller.scanSummary != null)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 4,
                ),
                child: Text(_controller.scanSummary!),
              ),
            ValueListenableBuilder<String>(
              valueListenable: TmdbVisionModelClient.activity,
              builder: (_, status, __) => status == '尚未运行 AI 识别'
                  ? const SizedBox.shrink()
                  : Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 4,
                      ),
                      child: Text(
                        status,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
            ),
            if (_controller.loading && _controller.selectedSource != null)
              const LinearProgressIndicator(),
            if (_controller.errorMessage != null)
              MaterialBanner(
                forceActionsBelow: true,
                content: Text(_controller.errorMessage!),
                actions: [
                  TextButton(
                    onPressed: _controller.loading || _controller.scanning
                        ? null
                        : () => _controller.retry(
                              startScan: !_capabilities.isAndroidTv,
                            ),
                    child: const Text('重试'),
                  ),
                  if (_controller.scanRecoveryLabel != null)
                    TextButton(
                      onPressed: _controller.loading || _controller.scanning
                          ? null
                          : _recoverSource,
                      child: Text(_controller.scanRecoveryLabel!),
                    ),
                ],
              ),
            Expanded(
              child: _controller.selectedSource == null
                  ? sources.isEmpty && !_controller.loading
                      ? _emptyState()
                      : MediaCardSkeletonGrid(
                          capabilities: widget.capabilities,
                        )
                  : _directoryContent(),
            ),
          ],
        ),
      ),
    );
  }

  Widget _toolbar(List<CloudSource> sources) {
    final selected = _controller.selectedSource;
    final toolbarState = _toolbarPolicy.evaluate(
      hasSelectedSource: selected != null,
      loading: _controller.loading,
      scanning: _controller.scanning,
      batchScraping: _batchScraping,
      autoOrganizing: _autoOrganizing,
      tmdbBusy: _controller.tmdbScrapingKeys.isNotEmpty,
    );
    final sourceSelector = DropdownButtonHideUnderline(
      child: DropdownButton<String>(
        key: const ValueKey<String>('cloud-source-selector'),
        value: selected?.id,
        isExpanded: true,
        itemHeight: null,
        selectedItemBuilder: (_) => [
          for (final source in sources)
            Align(
              alignment: Alignment.centerLeft,
              child: Text(source.name,
                  maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
        ],
        items: [
          for (final source in sources)
            DropdownMenuItem<String>(
              value: source.id,
              child: Text(source.name),
            ),
        ],
        onChanged: !toolbarState.canChangeSource
            ? null
            : (sourceId) => _controller.selectSource(sourceId),
      ),
    );
    final actions = <Widget>[
      PopupMenuButton<String>(
        key: const ValueKey<String>('cloud-resource-filter'),
        tooltip: '筛选',
        enabled: selected != null,
        constraints: _cloudFilterMenuConstraints(context),
        onSelected: _handleCloudFilterSelection,
        itemBuilder: (_) => [
          if (_controller.selectedGenres.isNotEmpty)
            const PopupMenuItem<String>(value: '__clear__', child: Text('清除')),
          ..._cloudGenreMenuEntries(canScrape: toolbarState.canScrape),
          const PopupMenuDivider(),
          ..._cloudCustomTagMenuEntries(),
        ],
        icon: _cloudFilterIcon(
            icon: Icons.filter_list, availableTags: _controller.availableTags),
      ),
      MediaClassificationReviewMenu(
        mode: _controller.classificationMode,
        compact: true,
        series: _controller.mediaLibrarySnapshot.series
            .where((item) => item.sourceId == selected?.id)
            .toList(growable: false),
        userStates: _controller.classificationStates,
        onReview: selected == null ? null : _reviewClassifications,
      ),
      IconButton(
        tooltip: '刷新当前来源',
        onPressed: toolbarState.canRefresh ? _controller.refresh : null,
        icon: const Icon(Icons.refresh),
      ),
      PopupMenuButton<CloudToolbarAction>(
        tooltip: '更多网盘操作',
        icon: const Icon(Icons.more_horiz_rounded),
        onSelected: _handleToolbarAction,
        itemBuilder: (context) => [
          for (final entry in {
            CloudToolbarAction.addQuark: '添加夸克网盘',
            if (_capabilities.isWindows) CloudToolbarAction.add115: '添加 115 网盘',
            CloudToolbarAction.addBaidu: '添加百度网盘',
            CloudToolbarAction.addXunlei: '添加迅雷网盘',
            CloudToolbarAction.addOpenList: '添加 OpenList',
          }.entries)
            PopupMenuItem(
                height: _capabilities.isWindows ? 38 : kMinInteractiveDimension,
                value: entry.key,
                enabled: toolbarState.canChangeSource,
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Text(entry.value),
                  if (entry.key == CloudToolbarAction.addOpenList) ...[
                    const SizedBox(width: 8),
                    const Text('调试中'),
                  ],
                ])),
          PopupMenuItem(
              value: CloudToolbarAction.manageSources,
              enabled: toolbarState.canChangeSource,
              child: const Text('管理网盘来源')),
          const PopupMenuDivider(),
          _cloudToolbarMenuItem(
            context: context,
            action: CloudToolbarAction.manageHiddenVideos,
            icon: Icons.visibility_outlined,
            label: '管理已隐藏视频',
            enabled: toolbarState.canManageHiddenVideos,
          ),
          const PopupMenuDivider(),
          _cloudToolbarMenuItem(
            context: context,
            action: CloudToolbarAction.autoOrganize,
            icon: Icons.auto_awesome_motion,
            label: '自动整理当前来源',
            busy: _autoOrganizing,
            enabled: toolbarState.canAutoOrganize,
          ),
          _cloudToolbarMenuItem(
            context: context,
            action: CloudToolbarAction.scrape,
            icon: Icons.auto_awesome_outlined,
            label: '刮削当前来源',
            busy: _batchScraping,
            enabled: toolbarState.canScrape,
          ),
          const PopupMenuDivider(),
          _cloudToolbarMenuItem(
            context: context,
            action: CloudToolbarAction.removeSource,
            icon: Icons.delete_outline,
            label: '移除当前来源',
            enabled: toolbarState.canRemoveSource,
            destructive: true,
          ),
        ],
      ),
    ];
    return LibraryToolbar(
      key: const ValueKey<String>('cloud-resource-toolbar'),
      title: '网盘媒体库',
      titleKey: const ValueKey<String>('cloud-resource-title'),
      icon: Icons.cloud_outlined,
      count: selected == null ? 0 : _controller.collection.groups.length,
      searchController: _searchController,
      searchKey: const ValueKey<String>('cloud-resource-search'),
      searchHint: '搜索全部网盘资源',
      onSearchChanged: _controller.setQuery,
      onClearSearch: () {
        _searchController.clear();
        _controller.setQuery('');
      },
      leading: sources.isEmpty ? null : sourceSelector,
      actions: actions,
    );
  }

  BoxConstraints _cloudFilterMenuConstraints(BuildContext context) {
    // 菜单高度控制在首屏首行海报附近，超出标签由菜单内部滚动展示。
    final maxHeight = (MediaQuery.sizeOf(context).height * 0.56)
        .clamp(320.0, 480.0)
        .toDouble();
    return BoxConstraints(
      minWidth: 112,
      maxWidth: 280,
      maxHeight: maxHeight,
    );
  }

  List<PopupMenuEntry<String>> _cloudGenreMenuEntries({
    required bool canScrape,
  }) {
    final genres = _controller.availableGenres;
    final entries = <PopupMenuEntry<String>>[];
    if (genres.isEmpty) {
      entries.add(
        const PopupMenuItem<String>(
          enabled: false,
          child: Text('暂无类型标签'),
        ),
      );
      entries.add(
        PopupMenuItem<String>(
          value: '__scrape_source__',
          enabled: canScrape,
          child: const Text('刮削当前来源生成标签'),
        ),
      );
    }
    if (genres.isNotEmpty) {
      entries.add(
        const PopupMenuItem<String>(
          enabled: false,
          child: Text('TMDB 类型'),
        ),
      );
      entries.addAll(genres.map(_checkedCloudTagItem));
    }
    return entries;
  }

  List<PopupMenuEntry<String>> _cloudCustomTagMenuEntries() {
    final customTags = _controller.availableCustomTags;
    final entries = <PopupMenuEntry<String>>[];
    if (customTags.isEmpty) {
      entries.add(
        const PopupMenuItem<String>(
          enabled: false,
          child: Text('暂无自定义标签'),
        ),
      );
    } else {
      entries.add(
        const PopupMenuItem<String>(
          enabled: false,
          child: Text('自定义标签'),
        ),
      );
      entries.addAll(customTags.map(_checkedCloudTagItem));
    }
    return entries;
  }

  void _handleCloudFilterSelection(String value) {
    if (value == '__clear__') {
      _controller.clearGenres();
    } else if (value == '__scrape_source__') {
      unawaited(_scrapeSelectedSource());
    } else {
      _controller.toggleGenre(value);
    }
  }

  Widget _cloudFilterIcon({
    required IconData icon,
    required Iterable<String> availableTags,
  }) {
    final available = availableTags.toSet();
    final selectedCount =
        _controller.selectedGenres.where(available.contains).length;
    if (selectedCount == 0) return Icon(icon);
    return Badge.count(
      count: selectedCount,
      child: Icon(icon),
    );
  }

  PopupMenuEntry<String> _checkedCloudTagItem(String value) {
    return CheckedPopupMenuItem<String>(
      value: value,
      checked: _controller.selectedGenres.contains(value),
      child: Text(value),
    );
  }

  PopupMenuItem<CloudToolbarAction> _cloudToolbarMenuItem({
    required BuildContext context,
    required CloudToolbarAction action,
    required IconData icon,
    required String label,
    required bool enabled,
    bool busy = false,
    bool destructive = false,
  }) {
    final color = destructive ? Theme.of(context).colorScheme.error : null;
    return PopupMenuItem<CloudToolbarAction>(
      value: action,
      enabled: enabled,
      child: Row(
        children: [
          if (busy)
            const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          else
            Icon(icon, size: 18, color: color),
          const SizedBox(width: 10),
          Text(label, style: TextStyle(color: color)),
        ],
      ),
    );
  }

  Future<void> _handleToolbarAction(CloudToolbarAction action) async {
    switch (action) {
      case CloudToolbarAction.addQuark:
        await _addCloudSource(_CloudAddAction.quark);
      case CloudToolbarAction.add115:
        await _addCloudSource(_CloudAddAction.p115);
      case CloudToolbarAction.addBaidu:
        await _addCloudSource(_CloudAddAction.baidu);
      case CloudToolbarAction.addXunlei:
        await _addCloudSource(_CloudAddAction.xunlei);
      case CloudToolbarAction.addOpenList:
        await _addCloudSource(_CloudAddAction.openList);
      case CloudToolbarAction.manageSources:
        _manageSources();
      case CloudToolbarAction.manageHiddenVideos:
        await _manageHiddenVideos();
      case CloudToolbarAction.autoOrganize:
        await _confirmAutoOrganize();
      case CloudToolbarAction.scrape:
        await _scrapeSelectedSource();
      case CloudToolbarAction.removeSource:
        await _confirmRemoveSource();
    }
  }

  Future<void> _manageHiddenVideos() => showCloudHiddenVideoManagerDialog(
        context: context,
        records: _controller.hiddenVideos,
        onRestore: _controller.restoreHiddenVideo,
        onRestoreAll: _controller.restoreAllHiddenVideos,
      );

  Widget _emptyState() => Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.cloud_off_outlined, size: 52),
            const SizedBox(height: 12),
            const Text('还没有可用的网盘来源'),
            const SizedBox(height: 16),
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                FilledButton.icon(
                  onPressed: () => unawaited(
                    _addCloudSource(_CloudAddAction.quark),
                  ),
                  icon: const Icon(Icons.cloud_queue_outlined),
                  label: const Text('添加夸克网盘'),
                ),
                if (_capabilities.isWindows)
                  OutlinedButton.icon(
                    onPressed: () => unawaited(
                      _addCloudSource(_CloudAddAction.p115),
                    ),
                    icon: const Icon(Icons.cloud_circle_outlined),
                    label: const Text('添加 115 网盘'),
                  ),
                OutlinedButton.icon(
                  onPressed: () => unawaited(
                    _addCloudSource(_CloudAddAction.baidu),
                  ),
                  icon: const Icon(Icons.cloud_outlined),
                  label: const Text('添加百度网盘'),
                ),
                OutlinedButton.icon(
                  onPressed: () => unawaited(
                    _addCloudSource(_CloudAddAction.xunlei),
                  ),
                  icon: const Icon(Icons.bolt_outlined),
                  label: const Text('添加迅雷网盘'),
                ),
                Tooltip(
                  message: 'OpenList（调试中）',
                  child: OutlinedButton.icon(
                    onPressed: () => unawaited(
                      _addCloudSource(_CloudAddAction.openList),
                    ),
                    icon: const Icon(Icons.cloud_outlined),
                    label: const Text('添加 OpenList'),
                  ),
                ),
              ],
            ),
          ],
        ),
      );

  Widget _directoryContent() => Column(
        children: [
          if (_autoOrganizing && _autoOrganizeProgress != null)
            _autoOrganizeIndicator(_autoOrganizeProgress!)
          else if (_batchScraping)
            Padding(
              key: const ValueKey<String>('cloud-batch-scrape-progress'),
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Row(
                children: [
                  const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 8),
                  Text('正在刮削 $_batchCurrent/$_batchTotal'),
                ],
              ),
            )
          else if (_controller.tmdbTotalCount > 0 &&
              _controller.tmdbCompletedCount < _controller.tmdbTotalCount)
            Padding(
              key: const ValueKey<String>('cloud-tmdb-progress'),
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: LinearProgressIndicator(
                value:
                    _controller.tmdbCompletedCount / _controller.tmdbTotalCount,
              ),
            ),
          if (_controller.scanning)
            Padding(
              key: const ValueKey<String>('cloud-scan-progress'),
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Row(
                children: [
                  const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 8),
                  Text('正在后台扫描 ${_controller.scannedDirectories} 个目录'),
                ],
              ),
            ),
          Expanded(
            key: const ValueKey<String>('cloud-resource-poster-surface'),
            child: _controller.collection.groups.isEmpty &&
                    (_controller.scanning || _controller.loading)
                ? MediaCardSkeletonGrid(capabilities: widget.capabilities)
                : CloudResourcePosterWall(
                    capabilities: widget.capabilities ?? detectAppPlatform(),
                    sourceId: _controller.selectedSource!.id,
                    sourceName: _controller.selectedSource!.name,
                    recognitionDescription:
                        MediaRecognitionSettings.describeThreshold(
                      _controller.minRecognizedVideoSizeBytes,
                    ),
                    filteredBySizeCount:
                        _controller.lastScanResult?.filteredBySizeCount ?? 0,
                    scanFailed: _controller.errorMessage != null,
                    hasActiveFilters: _controller.selectedGenres.isNotEmpty ||
                        _controller.currentDirectoryScope != null,
                    onRecognitionSettings: () =>
                        Modular.to.pushNamed('/settings/media-recognition'),
                    collection: _controller.collection,
                    userStates: _controller.classificationStates,
                    classificationMode: _controller.classificationMode,
                    classificationSeriesForGroup:
                        _controller.classificationSeriesForGroup,
                    scrapingKeys: _controller.tmdbScrapingKeys,
                    searchQuery: _controller.query,
                    hiddenVideoCount: _controller.hiddenVideos.length,
                    subtitleVideoKeys: _subtitleVideoKeys(
                      _controller.selectedSource!.id,
                    ),
                    onOpenGroup: _openGroup,
                    onEditTitle: _editTitle,
                    onEditTags: _editTags,
                    onScrape: _scrapeEntry,
                    onRematch: _rematchEntry,
                    onRescrapeWork: _rescrapeWork,
                    onManualMatch: _manualMatchEntry,
                    onMatchEpisodes: _matchEpisodes,
                    onDetails: _showMediaDetails,
                    onHide: _hideVideos,
                  ),
          ),
        ],
      );

  Widget _autoOrganizeIndicator(CloudResourceAutoOrganizeProgress progress) {
    return Padding(
      key: const ValueKey<String>('cloud-auto-organize-progress'),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Row(
        children: [
          const SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          const SizedBox(width: 8),
          Text(
            progress.phase == CloudResourceAutoOrganizePhase.scanning
                ? '正在扫描目录 ${progress.scannedDirectories}，'
                    '已发现 ${progress.discoveredTargets} 项'
                : '正在整理 ${progress.completedTargets}/'
                    '${progress.totalTargets}',
          ),
        ],
      ),
    );
  }
}

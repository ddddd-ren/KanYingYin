import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kanyingyin/bean/dialog/async_confirmation_dialog.dart';
import 'package:kanyingyin/features/cloud/application/cloud_refresh_scope.dart';
import 'package:kanyingyin/features/cloud/application/cloud_refresh_summary.dart';
import 'package:kanyingyin/features/cloud/presentation/openlist_playback_dialog.dart';
import 'package:kanyingyin/features/cloud/application/cloud_resources_toolbar.dart';
import 'package:kanyingyin/features/episode_matching/application/cloud_episode_match_service.dart';
import 'package:kanyingyin/features/episode_matching/presentation/episode_match_result.dart';
import 'package:kanyingyin/features/episode_matching/presentation/manual_episode_match_dialog.dart';
import 'package:kanyingyin/features/history/application/playback_history_reader.dart';
import 'package:kanyingyin/features/library/application/media_details_progress.dart';
import 'package:kanyingyin/features/library/application/media_watch_state.dart';
import 'package:kanyingyin/features/library/presentation/library_media_grid.dart';
import 'package:kanyingyin/features/library/application/library_management.dart';
import 'package:kanyingyin/features/library/application/library_versions.dart';
import 'package:kanyingyin/features/library/application/media_card_info.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resource_card_view_data.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_unified_collection.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_version_info.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_wall_controls.dart';
import 'package:kanyingyin/services/cloud/cloud_source_badge.dart';
import 'package:kanyingyin/features/library/presentation/library_toolbar.dart';
import 'package:kanyingyin/features/library/presentation/library_toolbar_controls.dart';
import 'package:kanyingyin/theme/desktop_controls.dart';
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
import 'package:kanyingyin/pages/cloud/resources/cloud_matching_dialogs.dart';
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
import 'package:kanyingyin/repositories/cloud_video_info_repository.dart';
import 'package:kanyingyin/services/cloud/cloud_drive_client.dart';
import 'package:kanyingyin/services/cloud/cloud_cache_directories.dart';
import 'package:kanyingyin/services/cloud/cloud_matching_review.dart';
import 'package:kanyingyin/services/cloud/cloud_media_name_parser.dart';
import 'package:kanyingyin/services/cloud/cloud_work_selection.dart';
import 'package:kanyingyin/services/cloud/cloud_episode_binding.dart';
import 'package:kanyingyin/services/cloud/cloud_video_info.dart';
import 'package:kanyingyin/services/cloud/cloud_video_info_probe.dart';
import 'package:kanyingyin/services/cloud/cloud_playback_resolver.dart';
import 'package:kanyingyin/services/cloud/cloud_media_library.dart';
import 'package:kanyingyin/services/cloud/cloud_resource_tmdb_search.dart';
import 'package:kanyingyin/services/cloud/cloud_work_tmdb_service.dart';
import 'package:kanyingyin/services/tmdb/tmdb_prepared_search.dart';
import 'package:kanyingyin/services/tmdb/tmdb_error.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_options.dart';
import 'package:kanyingyin/services/tmdb/tmdb_vision_model_client.dart';
import 'package:kanyingyin/services/cloud/cloud_tmdb_subject_builder.dart';
import 'package:kanyingyin/services/tmdb/tmdb_ai_search_assist.dart';
import 'package:kanyingyin/services/tmdb/tmdb_vision_model_credentials.dart';
import 'package:kanyingyin/utils/logger.dart';
import 'package:kanyingyin/utils/proxy_utils.dart';
import 'package:path/path.dart' as p;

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
      'profile=$profile ${cloudPlaybackErrorDetails(error)}';
}

typedef CloudSourceAddCallback = FutureOr<String?> Function();

enum _CloudAddAction { quark, p115, baidu, xunlei, localOpenList, openList }

enum _CloudRematchScope { season, work }

class CloudResourcesPage extends StatefulWidget {
  const CloudResourcesPage({
    super.key,
    this.controller,
    this.onAddQuark,
    this.onAdd115,
    this.onAddBaidu,
    this.onAddXunlei,
    this.onAddOpenList,
    this.onAddLocalOpenList,
    this.onManageSources,
    this.onPlayRequest,
    this.onDeleteSource,
    this.capabilities,
    this.userStateRepository,
    this.settings,
    this.playbackHistory,
    this.videoInfoProbe,
  });

  final CloudResourcesController? controller;
  final CloudSourceAddCallback? onAddQuark;
  final CloudSourceAddCallback? onAdd115;
  final CloudSourceAddCallback? onAddBaidu;
  final CloudSourceAddCallback? onAddXunlei;
  final CloudSourceAddCallback? onAddOpenList;
  final CloudSourceAddCallback? onAddLocalOpenList;
  final VoidCallback? onManageSources;
  final FutureOr<void> Function(CloudResourcePlaybackRequest request)?
      onPlayRequest;
  final FutureOr<void> Function(String sourceId)? onDeleteSource;
  final AppPlatformCapabilities? capabilities;
  final MediaLibraryUserStateRepository? userStateRepository;
  final TypedSettings? settings;
  final PlaybackHistoryReader? playbackHistory;
  final CloudVideoInfoProbe? videoInfoProbe;

  @override
  State<CloudResourcesPage> createState() => _CloudResourcesPageState();
}

class _CloudResourcesPageState extends State<CloudResourcesPage> {
  late final CloudResourcesController _controller;
  CloudUnifiedCollection? _lastWall;
  String? _provider;
  String? _connection;
  String? _category;
  CloudWallSort _sort = CloudWallSort.title;
  bool _merge = false;
  CloudWallDisplay _display = CloudWallDisplay.season;
  bool _savingDisplay = false;
  bool _savingMerge = false;
  TypedSettings? _settings;
  Map<String, MediaWatchState> _posterStates = const {};
  CloudVideoInfoRepository? _videoInfo;
  final _preferred = <String, String>{};
  final _scrollBucket = PageStorageBucket();
  int _reconciledVersion = 0;
  int _classificationLoad = 0;
  late final AppPlatformCapabilities _capabilities;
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
  late String _appliedQuery;

  @override
  void initState() {
    super.initState();
    _controller = widget.controller ?? Modular.get<CloudResourcesController>();
    _capabilities = widget.capabilities ?? detectAppPlatform();
    if (_capabilities.isWindows) {
      _controller.enableUnifiedSources();
      _merge = true;
      try {
        _settings = widget.settings ?? Modular.get<TypedSettings>();
        _videoInfo = CloudVideoInfoRepository(_settings!)
          ..addListener(_refresh);
        final saved = _settings?.readRaw(SettingBoxKey.cloudMergeWorks);
        if (saved is bool) _merge = saved;
        _display = CloudWallDisplay.restore(
            _settings?.readRaw(SettingBoxKey.cloudWallDisplay));
      } on Object {
        // 设置暂不可用时仍按默认规则展示，用户可以随时关闭合并。
      }
    }
    _posterStates = MediaDetailsProgress.readWatchStates(_settings);
    MediaWatchStateRepository.changes.addListener(_refreshPosterStates);
    _appliedQuery = _controller.query;
    _searchController = TextEditingController(text: _appliedQuery);
    _controller.addListener(_refresh);
    _userStateRepository =
        widget.userStateRepository ?? MediaLibraryUserStateRepository();
    MediaLibraryUserStateRepository.changes.addListener(_reloadClassifications);
    _controller.mediaLibrarySnapshotListenable
        .addListener(_reloadClassifications);
    _reloadClassifications();
    _controller.ensureLoaded(startScan: !_capabilities.isAndroidTv);
  }

  void _refreshPosterStates() {
    if (!mounted) return;
    setState(
        () => _posterStates = MediaDetailsProgress.readWatchStates(_settings));
  }

  @override
  void dispose() {
    MediaWatchStateRepository.changes.removeListener(_refreshPosterStates);
    _videoInfo?.removeListener(_refresh);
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
    CloudResourcesController owner,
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
    if (_isWorkGroup(owner, group)) {
      return Modular.get<TmdbAiSearchAssist>().identify(
        const CloudTmdbSubjectBuilder().forWork(owner.workForGroup(group)),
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
    // 扫描进度、刮削状态等通知不应覆盖输入法组合或尚未提交的搜索词。
    if (_appliedQuery != _controller.query) {
      _appliedQuery = _controller.query;
      if (_searchController.text != _appliedQuery) {
        _searchController.value = TextEditingValue(
          text: _appliedQuery,
          selection: TextSelection.collapsed(offset: _appliedQuery.length),
        );
      }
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

  List<MediaLibrarySeries> get _reviewItems =>
      _controller.mediaLibrarySnapshot.series
          .where((item) => _capabilities.isWindows
              ? (_provider == null || item.sourceBadge == _provider) &&
                  (_controller
                          .ownerForSource(item.sourceId)
                          ?.selectedSource
                          ?.matchesConnection(_connection) ??
                      false)
              : item.sourceId == _controller.selectedSource?.id)
          .toList();

  Future<void> _reviewClassifications(bool needsConfirmation) async {
    final source = _controller.selectedSource;
    if (source == null) return;
    try {
      await _controller.ensureMediaLibrarySnapshot();
      await _reloadClassifications();
      if (!mounted || _controller.selectedSource?.id != source.id) return;
      await showMediaClassificationReviewDialog(
        context,
        seriesProvider: () => _reviewItems,
        sourceLabel: _capabilities.isWindows && _controller.sources.length > 1
            ? _provider ?? '全部网盘'
            : source.name,
        userStatesProvider: () => _controller.classificationStates,
        modeProvider: () => _controller.classificationMode,
        initialNeedsConfirmation: needsConfirmation,
        libraryListenable: _controller,
        onEdit: (series) async {
          final owner = _controller.ownerForSource(series.sourceId);
          final group = owner?.classificationGroupForSeries(series);
          if (owner == null || group == null) {
            _showMessage('作品已不在当前来源中，请刷新后重试');
            return;
          }
          await _editTags(owner, group, librarySeries: series);
        },
        onOpen: (series) async {
          final owner = _controller.ownerForSource(series.sourceId);
          final group = owner?.classificationGroupForSeries(series);
          if (owner == null || group == null) {
            _showMessage('作品已不在当前来源中，请刷新后重试');
            return;
          }
          await _showMediaDetails(owner, group);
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
      _CloudAddAction.localOpenList => widget.onAddLocalOpenList,
    };
    final sourceId = callback != null
        ? await callback()
        : await Modular.to.pushNamed<String>(_routeFor(action),
            arguments: switch (action) {
              _CloudAddAction.localOpenList => CloudConnection.local,
              _CloudAddAction.openList when _capabilities.isWindows =>
                CloudConnection.server,
              _ => null,
            });
    if (!mounted || sourceId == null || sourceId.isEmpty) return;
    await _controller.reloadSourcesAndSnapshot(
      preferredSourceId: sourceId,
    );
    if (!mounted) return;
    if (_controller.errorMessage != null &&
        _controller.ownerForSource(sourceId) == null) {
      _showMessage('网盘来源刷新失败，已保留当前媒体库，请重试');
    } else if (_capabilities.isWindows) {
      setState(() {
        _provider = null;
        _connection = null;
      });
    }
  }

  String _routeFor(_CloudAddAction action) => switch (action) {
        _CloudAddAction.quark => '/settings/cloud-sources/quark/edit',
        _CloudAddAction.p115 => '/settings/cloud-sources/115/edit',
        _CloudAddAction.baidu => '/settings/cloud-sources/baidu/edit',
        _CloudAddAction.xunlei => '/settings/cloud-sources/xunlei/edit',
        _CloudAddAction.localOpenList ||
        _CloudAddAction.openList =>
          '/settings/cloud-sources/openlist/edit',
      };

  Future<void> _recoverSource(CloudResourcesController owner) async {
    final source = owner.selectedSource;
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
    await _controller.ownerForSource(source.id)?.refresh();
  }

  void _manageSources() {
    final callback = widget.onManageSources;
    if (callback != null) {
      callback();
    } else {
      Modular.to.pushNamed('/settings/cloud-sources');
    }
  }

  // 管理页可能在弹窗打开期间停用网盘，主控制器随后会接管另一个账号。
  bool _ownsSource(CloudResourcesController owner, String? id) =>
      mounted &&
      id != null &&
      owner.selectedSource?.id == id &&
      _controller.ownerForSource(id) == owner;

  void _requireSource(CloudResourcesController owner, String? id) {
    if (!_ownsSource(owner, id)) {
      throw StateError('网盘来源已更改，请重新选择资源');
    }
  }

  Future<CloudResourcesController?> _chooseOwner(String title,
      {bool idle = false}) async {
    final owners = _controller.sourceControllers;
    if (owners.isEmpty) return null;
    final ids = {for (final owner in owners) owner: owner.selectedSource?.id};
    final owner = await chooseCloudSource(context, owners, title,
        enabled: (owner) =>
            !owner.loading &&
            (!idle || !owner.scanning && !owner.autoOrganizing));
    if (owner == null || !_ownsSource(owner, ids[owner])) {
      return null;
    }
    return owner;
  }

  Future<CloudWallCard?> _chooseSeason(CloudWallCard card,
      {bool requireAvailable = false}) async {
    final choice = await chooseCloudTarget(
        context,
        '选择季度',
        card.parts,
        (part) =>
            '第 ${part.first.group.displaySeasonNumber} 季 · ${part.seriesTitle}',
        (part) => [
              '${part.episodeCount} 集 · ${UnifiedMediaCardInfoBuilder.formatBytes(part.totalBytes)}',
              for (final resource in part.members)
                '${resource.label} · ${resource.source.connectionName} · '
                    '${CloudResourceCardViewData.scrapeLabel(resource.group)}'
                    '${resource.owner.unavailable ? ' · 来源不可用' : ''}',
            ].join('\n'),
        enabled: (part) => !requireAvailable || !part.unavailable);
    if (choice == null ||
        !choice.members.any((m) => _ownsSource(m.owner, m.source.id))) {
      return null;
    }
    return choice;
  }

  Future<void> _openCard(CloudWallCard card) async {
    if (card.isCollection) {
      final season = await _chooseSeason(card, requireAvailable: true);
      if (mounted && season != null) await _openCard(season);
      return;
    }
    final scope = card.preferenceScope;
    final settings = _settings;
    final store = settings == null ? null : LibraryManagementStore(settings);
    String? preferred = _preferred[scope];
    try {
      preferred ??= store?.preferred(scope);
    } on Object {
      // 偏好不可读时仍允许选择。
    }
    Future<void> savePreference(String? key) async {
      if (key == null) {
        _preferred.remove(scope);
      } else {
        _preferred[scope] = key;
      }
      try {
        await store?.prefer(scope, key);
      } on Object {
        if (mounted) _showMessage('本次可以播放，未能保存版本偏好');
      }
    }

    final singleSeason = _capabilities.isWindows &&
        !card.merged &&
        !card.isEpisode &&
        card.first.group.isSeries &&
        card.versionCount > 1;
    var target = card.first;
    MediaLibraryEpisode? selected;
    CloudEpisodeVersionControls? controls;
    Future<void> Function(CloudFileEntry)? rememberEpisode;
    var changeSource = false;
    if (singleSeason) {
      final resource = target;
      final saved = resource.versions
          .where((version) => version.key == preferred && version.available)
          .firstOrNull;
      selected = saved?.episodes.firstOrNull;
      var remember = true;
      controls = CloudEpisodeVersionControls.single(
        onRememberChanged: (value) => remember = value,
        infoFor: (key) {
          final version = resource.versionForPlaybackKey(key);
          return version == null ? null : CloudVersionInfo(version, _videoInfo);
        },
        onRead: _videoInfo == null
            ? null
            : (key) async {
                final version = resource.versionForPlaybackKey(key);
                if (version == null) return '版本已更改，请重新打开选集';
                return _readVersionInfo(resource, version);
              },
      );
      rememberEpisode = (entry) async {
        final version =
            resource.versionForPlaybackKey(entry.playbackVersionKey);
        if (version != null) {
          await savePreference(
              remember ? resource.preferenceKey(version) : null);
        }
      };
    } else if (card.merged ||
        (_capabilities.isWindows && card.versionCount > 1)) {
      final choice = await chooseCloudVersion(context, card, preferred,
          cache: _videoInfo,
          onRead: _videoInfo == null ? null : _readVersionInfo);
      if (choice == null ||
          !_ownsSource(choice.resource.owner, choice.resource.source.id)) {
        return;
      }
      target = choice.resource;
      selected = choice.version.episodes.firstOrNull;
      await savePreference(
          choice.remember ? target.preferenceKey(choice.version) : null);
      if (card.merged && target.group.isSeries && !card.isEpisode) {
        controls = CloudEpisodeVersionControls.merged(
          label: [
            target.label,
            if (target.source.connectionName != target.label)
              target.source.connectionName,
            if (target.versions.length > 1) choice.version.label,
          ].join(' · '),
          onChange: () => changeSource = true,
        );
      }
    }
    if (!_ownsSource(target.owner, target.source.id)) return;
    if (_capabilities.isWindows && target.owner.unavailable) {
      _showMessage('该网盘暂时不可用，请先重试或重新授权');
      return;
    }
    final original = target.seasonResource;
    if (original != null) {
      final choice =
          selected ?? target.versions.firstOrNull?.episodes.firstOrNull;
      final entry = choice == null
          ? target.group.anchor
          : target.group.videos
              .where((v) =>
                  v.remotePath == choice.remotePath &&
                  (v.id.isEmpty ? v.remotePath : v.id) == choice.remoteId)
              .firstOrNull;
      if (entry == null) return;
      final selectedFile = CloudFileEntry(
          id: entry.id,
          remotePath: entry.remotePath,
          name: entry.name,
          size: entry.size,
          modifiedAt: entry.modifiedAt,
          isDirectory: false,
          seasonNumber: entry.seasonNumber,
          episodeNumber: entry.episodeNumber,
          playbackVersionKey: choice?.playbackVersionKey,
          releaseTags: entry.releaseTags);
      await _play(target.owner, original.group, selectedFile);
      return;
    }
    await _openGroup(target.owner, target.group,
        initialVersion: selected,
        versionControls: controls,
        rememberEpisode: rememberEpisode);
    if (mounted && changeSource) {
      // 选集页打开期间可能重新扫描。按原来源和季度找回最新候选，避免重开过期版本列表。
      final current = _lastWall?.cards.values
          .expand((item) => item.isCollection ? item.parts : [item])
          .where((item) => item.members.any((member) =>
              member.source.id == target.source.id &&
              member.group.stableKey == target.group.stableKey &&
              _ownsSource(member.owner, member.source.id)))
          .singleOrNull;
      if (current == null) {
        _showMessage('网盘来源或季度已更改，请重新打开作品');
        return;
      }
      await _openCard(current);
    }
  }

  Future<void> _readCardInfo(CloudWallCard card) async {
    if (card.isCollection) {
      final season = await _chooseSeason(card, requireAvailable: true);
      if (mounted && season != null) await _readCardInfo(season);
      return;
    }
    final options = [
      for (final resource in card.members)
        for (final version in resource.versions)
          (resource: resource, version: version),
    ];
    if (options.isEmpty) {
      _showMessage('暂时没有可以读取的视频');
      return;
    }
    final choice = options.length == 1
        ? options.single
        : await chooseCloudTarget(
            context,
            '选择要读取的版本',
            options,
            (item) => [
                  item.resource.label,
                  item.resource.source.connectionName,
                  if (item.resource.versions.length > 1) item.version.label,
                ].join(' · '),
            (item) => CloudVersionInfo(item.version, _videoInfo).summary,
            enabled: (item) =>
                item.version.available && !item.resource.owner.unavailable);
    if (choice == null || !mounted) return;
    final message = await _readVersionInfo(choice.resource, choice.version);
    if (mounted && message.isNotEmpty) _showMessage(message);
  }

  Future<String> _readVersionInfo(
      CloudWallResource resource, LibraryVersion version) async {
    final cache = _videoInfo;
    final episode = CloudVersionInfo(version, cache).representative;
    if (cache == null || episode == null) return '暂时没有可以读取的视频';
    final target = cloudVideoTarget(episode);
    final owner = resource.owner;
    bool isCurrent() =>
        _ownsSource(owner, resource.source.id) &&
        owner.selectedSource?.baseUrl == resource.source.baseUrl &&
        resource.source.id == target.sourceId &&
        !owner.unavailable &&
        owner.entries.any((video) =>
            (video.id.isEmpty ? video.remotePath : video.id) ==
                target.remoteId &&
            video.remotePath == target.remotePath &&
            video.size == target.size &&
            video.modifiedAt == target.modifiedAt &&
            owner.containsPlayableFile(video));
    if (!isCurrent()) return '来源或文件已变更，请刷新后重试';
    try {
      final proxy = _settings?.readRaw(SettingBoxKey.proxyUrl);
      final info =
          await (widget.videoInfoProbe ?? CloudVideoInfoProbe.shared).read(
        target,
        resolve: openListPlaybackResolver(context, settings: _settings).resolve,
        isCurrent: isCurrent,
        proxy: _settings?.readRaw(SettingBoxKey.proxyEnable) == true &&
                proxy is String
            ? ProxyUtils.getFormattedProxyUrl(proxy)
            : null,
      );
      if (!isCurrent()) return '来源或文件已变更，本次未保存';
      if (info.isEmpty) return '未能读取视频参数，可在播放时自动补充';
      await cache.save(target, info);
      return '${resource.label} · 媒体信息已保存';
    } on CloudPlaybackCancelled {
      return '';
    } on TimeoutException {
      return '读取超时，请稍后重试';
    } on CloudDriveException catch (error) {
      if (error.type == CloudDriveErrorType.rateLimited) return '读取过于频繁，请稍后再试';
      return '网盘暂时不可用，请检查登录状态或稍后重试';
    } on Object {
      return '读取或保存媒体信息失败，原有标签已保留';
    }
  }

  Future<void> _actOnCard(
      CloudWallCard card,
      Future<void> Function(CloudResourcesController, CloudResourceMediaGroup)
          action) async {
    if (card.isCollection) {
      final season = await _chooseSeason(card);
      if (mounted && season != null) await _actOnCard(season, action);
      return;
    }
    final target = card.merged
        ? await chooseCloudTarget(
            context,
            '选择要操作的网盘',
            card.members,
            (entry) => '${entry.label} · ${entry.source.connectionName}',
            (entry) => entry.group.anchor.remotePath)
        : card.first;
    if (target == null || !_ownsSource(target.owner, target.source.id)) {
      return;
    }
    final original = target.seasonResource;
    // 编辑作品资料需要原始身份，隐藏操作仅限当前分集。
    await action(
        target.owner,
        original != null &&
                action != _hideVideos &&
                (original.group.isWorkScoped ||
                    action == _editTags ||
                    action == _showMediaDetails ||
                    action == _matchEpisodes)
            ? original.group
            : target.group);
  }

  Future<void> _play(
    CloudResourcesController owner,
    CloudResourceMediaGroup group,
    CloudFileEntry entry,
  ) async {
    final source = owner.selectedSource;
    if (source == null || _controller.ownerForSource(source.id) != owner) {
      return;
    }
    if (_capabilities.isWindows && owner.unavailable) {
      _showMessage('该网盘暂时不可用，请先重试或重新授权');
      return;
    }
    final generation = _playbackNavigation.tryBegin();
    if (generation == null) return;
    try {
      // 海报所属来源已有可播放文件时，不等待其他网盘的分类快照。
      if (!owner.containsPlayableFile(entry)) {
        await _controller.ensureMediaLibrarySnapshot();
      }
      if (!mounted ||
          !_playbackNavigation.isCurrent(generation) ||
          owner.selectedSource?.id != source.id ||
          _controller.ownerForSource(source.id) != owner) {
        return;
      }
      final currentGroups = owner.collection.groups.where((candidate) =>
          candidate.videos.any((video) =>
              video.id == entry.id && video.remotePath == entry.remotePath));
      final matches = currentGroups.take(2).toList(growable: false);
      // 分类检查可打开被搜索条件过滤掉的资源，回退时仍要核对来源和真实文件。
      if (matches.length != 1 && !owner.containsPlayableFile(entry)) {
        _showMessage('该版本已不在当前媒体库中，请刷新后重试');
        return;
      }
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
        subtitleFor: owner.subtitleFor,
        legacySeriesTitles: sourceSeries?.legacySeriesTitles,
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
        resolver:
            openListPlaybackResolver(context, settings: _settings).resolve,
      );
      if (!mounted || !_playbackNavigation.isCurrent(generation)) return;
      await Modular.to.pushNamed('/video/');
    } on CloudPlaybackCancelled {
      return;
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
        SnackBar(content: Text(cloudPlaybackErrorMessage(error))),
      );
    } finally {
      _playbackNavigation.finish(generation);
    }
  }

  Future<void> _openGroup(
      CloudResourcesController owner, CloudResourceMediaGroup group,
      {MediaLibraryEpisode? initialVersion,
      CloudEpisodeVersionControls? versionControls,
      Future<void> Function(CloudFileEntry)? rememberEpisode}) async {
    final isAndroidMobile =
        _capabilities.isAndroid && !_capabilities.isAndroidTv;
    if (!isAndroidMobile &&
        !group.isSeries &&
        (group.videos.length == 1 || initialVersion != null)) {
      final entry = initialVersion == null
          ? group.anchor
          : group.videos
              .where((video) =>
                  video.remotePath == initialVersion.remotePath &&
                  (video.id.isEmpty ? video.remotePath : video.id) ==
                      initialVersion.remoteId)
              .firstOrNull;
      if (entry != null) await _play(owner, group, entry);
      return;
    }
    final source = owner.selectedSource;
    if (source == null || !mounted) return;
    var currentGroup = group;
    final selected = await showCloudResourceEpisodeSheet(
      context: context,
      sourceId: source.id,
      group: group,
      watchStates: MediaDetailsProgress.readWatchStates(_settings),
      groupListenable: owner,
      initialVersionKey: initialVersion?.playbackVersionKey,
      versionControls: versionControls,
      onRematchVideo: (video) async {
        await _openTmdbDialog(
          owner,
          currentGroup,
          rematch: true,
          singleVideo: video,
        );
      },
      userStatesProvider: () => owner.classificationStates,
      classificationModeProvider: () => owner.classificationMode,
      classificationSeriesForGroup: owner.classificationSeriesForGroup,
      groupProvider: () {
        if (owner.selectedSource?.id != source.id) return currentGroup;
        final matches = owner.collection.groups
            .where((candidate) => candidate.videos.any((video) =>
                currentGroup.videos.any((original) => original.id.isNotEmpty
                    ? video.id == original.id &&
                        video.remotePath == original.remotePath
                    : video.remotePath == original.remotePath)))
            .take(2)
            .toList(growable: false);
        if (matches.isNotEmpty) {
          currentGroup = matches.firstWhere(
              (candidate) => candidate.stableKey == currentGroup.stableKey,
              orElse: () => matches.first);
        }
        return currentGroup;
      },
      subtitleVideoKeys: _subtitleVideoKeys(owner, source.id),
      sourceName: source.name,
      capabilities: _capabilities,
    );
    if (selected != null && _ownsSource(owner, source.id)) {
      if (rememberEpisode != null) await rememberEpisode(selected);
      if (!_ownsSource(owner, source.id)) return;
      await _play(owner, currentGroup, selected);
    }
  }

  Future<void> _hideVideos(
      CloudResourcesController owner, CloudResourceMediaGroup group) async {
    final sourceId = owner.selectedSource?.id;
    final selected = await showCloudHideVideoDialog(
      context: context,
      videos: group.videos,
    );
    if (selected == null || selected.isEmpty || !mounted) return;
    if (!_ownsSource(owner, sourceId)) {
      _showMessage('网盘来源已更改，本次未隐藏视频');
      return;
    }
    try {
      await owner.hideVideos(selected);
      if (mounted) _showMessage('已隐藏 ${selected.length} 个视频');
    } on Object {
      if (mounted) _showMessage('隐藏设置保存失败，请重试');
    }
  }

  Set<String> _subtitleVideoKeys(
          CloudResourcesController owner, String sourceId) =>
      owner.entries
          .where(owner.hasSubtitle)
          .map(
            (entry) => cloudResourceTmdbKey(
              sourceId: sourceId,
              remoteId: entry.id,
              remotePath: entry.remotePath,
            ),
          )
          .toSet();

  Future<void> _scrapeEntry(
      CloudResourcesController owner, CloudResourceMediaGroup group) async {
    if (group.usesAbsoluteNumbers && _isWorkGroup(owner, group)) {
      final sourceId = owner.selectedSource?.id;
      try {
        final result = await owner.scrapeWork(group);
        if (!_ownsSource(owner, sourceId)) return;
        if (result.selected?.metadata case final metadata?) {
          _showMessage('已匹配《${metadata.title}》，按文件集号整理整部剧');
          return;
        }
      } on Object catch (error) {
        if (_ownsSource(owner, sourceId)) {
          _showMessage(_tmdbErrorMessage(error));
        }
        return;
      }
      // 自动匹配有歧义时，只需确认一次作品，无需逐集选择。
      await _openTmdbDialog(owner, group, rematch: false, wholeWork: true);
      return;
    }
    await _openTmdbDialog(owner, group, rematch: false);
  }

  Future<void> _rematchEntry(
      CloudResourcesController owner, CloudResourceMediaGroup group) async {
    await _openTmdbDialog(owner, group, rematch: true);
  }

  Future<void> _chooseScrapeScope(
      CloudResourcesController owner, CloudResourceMediaGroup group) async {
    final sourceId = owner.selectedSource?.id;
    try {
      final season = owner.selectionFor(group.videos);
      final work = owner.workFilesForGroup(group);
      final selection = await showCloudScrapeScope(context,
          season: season.files,
          work: [
            ...season.files,
            ...work.where((file) => !season.contains(file))
          ],
          seasonNumber: group.seasonNumber);
      if (selection == null || !_ownsSource(owner, sourceId)) return;
      await _openTmdbDialog(owner, group, rematch: true, selection: selection);
    } on StateError catch (error) {
      if (mounted) _showMessage(_tmdbErrorMessage(error));
    }
  }

  Future<void> _reviewMatching() async {
    final owner = await _chooseOwner('选择要检查的网盘');
    final source = owner?.selectedSource;
    if (owner == null || source == null || !mounted) return;
    final files = owner.reviewableFiles;
    final missing = <String>{};
    try {
      final root = CloudCacheDirectories.posterSource(
          await defaultCloudCacheRoot(), source.id);
      final paths = <String>{
        for (final item in files)
          if (item.posterCachePath case final path?) path,
      };
      for (final path in paths) {
        if (p.isWithin(root.path, path) && !await File(path).exists()) {
          missing.add(path);
        }
      }
    } on Object {
      // 缓存目录不可用时仍可核对文件名、季集和作品身份。
    }
    if (!_ownsSource(owner, source.id)) return;
    final issues = CloudMatchingReview.inspect(files, owner.workTmdbRecords,
        missingPosterPaths: missing);
    if (!mounted) return;
    final result = await showCloudMatchingReview(context, issues);
    if (result == null || !_ownsSource(owner, source.id)) return;
    final file = result.issue.file;
    final group = CloudResourceCollectionGrouper()
        .group(
          sourceId: source.id,
          items: [file],
          works: owner.works.where((w) => w.workKey == file.workKey).toList(),
          records: owner.tmdbRecords,
          recordsByWorkKey: owner.workTmdbRecords,
          query: '',
        )
        .groups
        .firstOrNull;
    if (group == null) {
      _showMessage('文件已变化，请刷新后重试');
      return;
    }
    if (result.action == CloudRepairAction.episodes) {
      await _matchEpisodes(owner, group);
    } else {
      await _openTmdbDialog(owner, group,
          rematch: true, singleVideo: group.anchor);
    }
  }

  Future<void> _rescrapeWork(
      CloudResourcesController owner, CloudResourceMediaGroup group) async {
    final sourceId = owner.selectedSource?.id;
    if (await _confirmWholeWork(owner, group) != _CloudRematchScope.work ||
        !_ownsSource(owner, sourceId)) {
      return;
    }
    await _openTmdbDialog(owner, group, rematch: true, wholeWork: true);
  }

  Future<_CloudRematchScope?> _confirmWholeWork(
      CloudResourcesController owner, CloudResourceMediaGroup group,
      {String? newTitle, int? seasonFileCount}) async {
    final files = owner.workFilesForGroup(group);
    final seasons = files
        .map((file) => file.seasonNumber)
        .nonNulls
        .where((number) => number >= 0)
        .toSet()
        .toList()
      ..sort();
    return showDialog<_CloudRematchScope>(
      context: context,
      builder: (context) => AlertDialog(
        key: const ValueKey<String>('cloud-whole-work-confirmation'),
        title: Text(newTitle == null ? '重新刮削整部剧' : '更换整部剧匹配'),
        content: Text(
          '${newTitle == null ? '将更新“${group.seriesName}”' : '将“${group.seriesName}”匹配为“$newTitle”'}'
          '，影响本地现有的 ${seasons.length} 季资料与海报，共 ${files.length} 个文件。网盘原文件不会修改。',
        ),
        actions: <Widget>[
          TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('取消')),
          if (seasonFileCount != null)
            TextButton(
                onPressed: () =>
                    Navigator.of(context).pop(_CloudRematchScope.season),
                child: Text('仅更换本季（$seasonFileCount 个文件）')),
          FilledButton(
              onPressed: () =>
                  Navigator.of(context).pop(_CloudRematchScope.work),
              child: const Text('继续整剧更新')),
        ],
      ),
    );
  }

  Future<void> _manualMatchEntry(
      CloudResourcesController owner, CloudResourceMediaGroup group) async {
    await _openTmdbDialog(owner, group, rematch: true);
  }

  Future<void> _matchEpisodes(
      CloudResourcesController owner, CloudResourceMediaGroup group) async {
    try {
      final entry = group.anchor;
      final workGroup = _isWorkGroup(owner, group);
      final sourceId = owner.selectedSource?.id;
      final draft = workGroup
          ? owner.tmdbDraftForGroup(group)
          : owner.tmdbDraftFor(entry);
      final selected = await showDialog<TmdbMetadata>(
        context: context,
        builder: (_) => TmdbMatchDialog<TmdbMetadata>(
          title: '选择 TMDB 电视剧或综艺',
          safetyText: '仅更新看影音中的资料，不会修改网盘文件',
          draft: TmdbMatchDraft(
            originalName: draft.originalName,
            searchTitle: draft.searchTitle,
            mediaTypeMode: TmdbMediaTypeMode.tv,
            year: draft.year,
            seasonNumber: draft.seasonNumber,
            episodeNumber: draft.episodeNumber,
          ),
          initialOptions: owner.tmdbScrapeOptions.copyWith(
            mediaTypeMode: TmdbMediaTypeMode.tv,
          ),
          fixedMediaTypeMode: TmdbMediaTypeMode.tv,
          onIdentify: () => _identifyCloudTitle(owner, group),
          onSearch: (request) async {
            final prepared = CloudResourceTmdbSearchRequest(
              queryTitle: request.queryTitle,
              queryTmdbId: request.queryTmdbId,
              queryYear: request.queryYear,
              mediaTypeMode: TmdbMediaTypeMode.tv,
              options: request.options.copyWith(
                mediaTypeMode: TmdbMediaTypeMode.tv,
              ),
            );
            if (workGroup) {
              return TmdbPreparedSearchOutcome(
                ranked: await owner.searchWorkTmdb(group, prepared),
              );
            }
            return TmdbPreparedSearchOutcome(
              ranked: (await owner.searchTmdb(entry, prepared)).ranked,
            );
          },
          onApply: (candidate, _) async {
            if (candidate.metadata.mediaType != TmdbMediaType.tv) {
              throw StateError('请选择电视剧或综艺节目');
            }
            return candidate.metadata;
          },
        ),
      );
      if (selected == null || !_ownsSource(owner, sourceId)) return;

      await _confirmEpisodeMatch(owner, group, selected);
    } on Object catch (error) {
      if (mounted) _showMessage(_manualEpisodeErrorMessage(error));
    }
  }

  Future<void> _confirmEpisodeMatch(CloudResourcesController owner,
      CloudResourceMediaGroup group, TmdbMetadata selected) async {
    final sourceId = owner.selectedSource?.id;
    try {
      final (:controller, :snapshot) =
          await owner.manualEpisodeMatchSessionForGroup(
        group: group,
        selectedSeries: selected,
      );
      if (!_ownsSource(owner, sourceId)) {
        controller.dispose();
        return;
      }
      CloudEpisodeMatchSaveOutcome? saveOutcome;
      var saved = false;
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => ManualEpisodeMatchDialog<void>(
          controller: controller,
          workChanges: snapshot.workChanges,
          onSave: (metadata, seasonNumber, assignments) async {
            _requireSource(owner, sourceId);
            saveOutcome = await owner.saveManualEpisodeAssignments(
              group: group,
              assignments: assignments,
              metadata: metadata,
              selectedSeasonNumber: seasonNumber,
              snapshot: snapshot,
              confirmWorkChange: true,
              automaticIds: controller.automaticIds,
              excludedIds: controller.excludedIds,
              onlyCurrent: controller.onlyCurrent,
            );
            saved = true;
          },
        ),
      );
      if (mounted && saved) {
        showEpisodeMatchResult(
          context,
          controller,
          undoAutomatic: saveOutcome?.undoAutomatic,
          warning: saveOutcome?.indexSynced == false
              ? '剧集匹配规则已保存，将在下次扫描时生效'
              : saveOutcome?.workSynced == false
                  ? '季集已保存，作品资料同步失败，请刷新媒体库'
                  : null,
        );
      }
      controller.dispose();
    } on Object catch (error) {
      if (!mounted) return;
      _showMessage(_manualEpisodeErrorMessage(error));
    }
  }

  Future<void> _openTmdbDialog(
    CloudResourcesController owner,
    CloudResourceMediaGroup group, {
    required bool rematch,
    bool wholeWork = false,
    CloudFileEntry? singleVideo,
    CloudWorkSelection? selection,
  }) async {
    try {
      final scope = selection ??
          (singleVideo != null && owner.supportsFileSelection
              ? owner.selectionFor([singleVideo])
              : null);
      final first = scope?.files.firstOrNull;
      final entry = first == null
          ? singleVideo ?? group.anchor
          : CloudFileEntry(
              id: first.remoteId,
              remotePath: first.remotePath,
              name: first.remoteName,
              size: first.size,
              modifiedAt: first.modifiedAt,
              isDirectory: false,
            );
      final workGroup =
          scope == null && singleVideo == null && _isWorkGroup(owner, group);
      final sourceId = owner.selectedSource?.id;
      final seasonScoped =
          workGroup && group.seasonNumber != null && !wholeWork;
      final allowLink = !wholeWork &&
          !seasonScoped &&
          selection == null &&
          owner.supportsFileSelection &&
          (singleVideo != null || group.videos.length == 1);
      TmdbMetadata? seriesToReview;
      final outcome = await showDialog<CloudResourceTmdbSelectionOutcome>(
        context: context,
        builder: (context) => CloudTmdbMatchDialog(
          title: scope != null && scope.files.length > 1
              ? '独立匹配 ${scope.files.length} 个文件'
              : singleVideo != null || scope != null
                  ? '重新刮削此视频'
                  : seasonScoped
                      ? '第 ${group.displaySeasonNumber} 季 TMDB 刮削'
                      : wholeWork
                          ? '整部剧 TMDB 刮削'
                          : rematch
                              ? '重新匹配 TMDB'
                              : 'TMDB 刮削',
          safetyText: allowLink
              ? '选择剧集后可预览同目录的关联结果，也可仅匹配当前文件。原文件保持不变。'
              : scope == null
                  ? '仅更新看影音中的资料，不会修改网盘文件'
                  : '只修改所选 ${scope.files.length} 个文件的匹配资料，不影响同目录其他视频',
          draft: first != null
              ? const CloudMediaNameParser()
                  .parse(originalName: first.remoteName, isDirectory: false)
              : workGroup
                  ? owner.tmdbDraftForGroup(group)
                  : owner.tmdbDraftFor(entry),
          initialOptions: owner.tmdbScrapeOptions,
          onIdentify: singleVideo == null && scope == null
              ? () => _identifyCloudTitle(owner, group)
              : null,
          errorMessageBuilder: (error) {
            if (error is StateError && error.message == '整剧更新已取消') {
              return '整剧更新已取消，原资料未修改';
            }
            return _tmdbErrorMessage(error);
          },
          onSearch: (request) async {
            if (workGroup || (scope != null && _isWorkGroup(owner, group))) {
              return CloudResourceTmdbSearchOutcome(
                ranked: await owner.searchWorkTmdb(group, request),
              );
            }
            return owner.searchTmdb(entry, request);
          },
          onReviewSeries:
              allowLink ? (series) => seriesToReview = series : null,
          onApply: (candidate, options) async {
            _requireSource(owner, sourceId);
            if (scope == null && (singleVideo != null || !workGroup)) {
              return owner.applyTmdbCandidate(
                entry,
                candidate,
                options: options,
              );
            }
            CloudWorkTmdbSelectionOutcome selected;
            if (scope != null) {
              if (candidate.metadata.mediaType == TmdbMediaType.movie &&
                  scope.files.length > 1) {
                throw CloudEpisodeCatalogConflict();
              }
              final changes = scope.files.where((file) =>
                  file.tmdbId != null &&
                  !CloudEpisodeBinding.sameWork(file, candidate.metadata));
              if (changes.isNotEmpty &&
                  (!mounted ||
                      !await _confirmSelectedChange(
                          scope, candidate.metadata, changes.length))) {
                throw StateError('已取消更换，原资料未修改');
              }
              _requireSource(owner, sourceId);
              selected = await owner.bindSelectedFiles(
                  scope, candidate.metadata,
                  options: options);
            } else {
              try {
                selected = await owner.applyWorkTmdbCandidate(
                  group,
                  candidate,
                  options: options,
                  wholeWork: wholeWork,
                );
              } on CloudWorkTmdbIdentityChangeException {
                _requireSource(owner, sourceId);
                final season = owner.selectionFor(group.videos);
                if (candidate.metadata.mediaType == TmdbMediaType.movie ||
                    group.seasonNumber == null && !group.isSeries) {
                  if (candidate.metadata.mediaType == TmdbMediaType.movie &&
                      season.files.length > 1) {
                    throw CloudEpisodeCatalogConflict();
                  }
                  final changed = season.files.where((file) =>
                      file.tmdbId != null &&
                      !CloudEpisodeBinding.sameWork(file, candidate.metadata));
                  if (!await _confirmSelectedChange(
                      season, candidate.metadata, changed.length)) {
                    throw StateError('已取消更换，原资料未修改');
                  }
                  _requireSource(owner, sourceId);
                  selected = await owner.bindSelectedFiles(
                      season, candidate.metadata,
                      options: options);
                } else {
                  final choice = await _confirmWholeWork(owner, group,
                      newTitle: candidate.metadata.title,
                      seasonFileCount:
                          seasonScoped ? season.files.length : null);
                  if (choice == null) throw StateError('整剧更新已取消');
                  _requireSource(owner, sourceId);
                  selected = choice == _CloudRematchScope.season
                      ? await owner.bindSelectedFiles(
                          season, candidate.metadata, options: options)
                      : await owner.applyWorkTmdbCandidate(group, candidate,
                          options: options, wholeWork: true);
                }
              }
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
      if (!mounted) return;
      if (seriesToReview case final series?) {
        _requireSource(owner, sourceId);
        final target = singleVideo == null
            ? group
            : CloudResourceMediaGroup(
                stableKey: group.stableKey,
                seriesName: group.seriesName,
                isSeries: true,
                videos: [singleVideo],
                seasons: const [],
                record: group.record,
                workKey: group.workKey,
                seasonNumber: group.seasonNumber,
              );
        await _confirmEpisodeMatch(owner, target, series);
        return;
      }
      if (outcome == null) return;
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
      } else if (scope != null) {
        message = '已将所选 ${scope.files.length} 个文件匹配为“$title”';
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

  Future<bool> _confirmSelectedChange(
      CloudWorkSelection selection, TmdbMetadata metadata, int changed) async {
    return await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('确认更换作品'),
            content: SingleChildScrollView(
                child: Text(
              '将所选 ${selection.files.length} 个文件匹配为《${metadata.title}》'
              '（${metadata.mediaType == TmdbMediaType.movie ? '电影' : '电视剧 / 综艺'} · TMDB ${metadata.id}）。'
              '其中 $changed 个文件会更换原作品。'
              '${selection.files.any((file) => file.manualEpisodeOverride) ? '所选文件含人工匹配，请核对后继续。' : ''}'
              '\n\n${selection.files.take(5).map((file) => file.remoteName).join('\n')}'
              '${selection.files.length > 5 ? '\n等 ${selection.files.length} 个文件' : ''}',
            )),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('取消')),
              FilledButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: const Text('确认更换')),
            ],
          ),
        ) ??
        false;
  }

  bool _isWorkGroup(
      CloudResourcesController owner, CloudResourceMediaGroup group) {
    return owner.works.any((work) => work.workKey == group.workKey);
  }

  Future<void> _editTitle(
      CloudResourcesController owner, CloudResourceMediaGroup group) async {
    final sourceId = owner.selectedSource?.id;
    final entry = group.anchor;
    final workGroup = _isWorkGroup(owner, group);
    final workRecord = workGroup ? owner.workRecordForGroup(group) : null;
    final record = workGroup ? null : owner.tmdbRecordFor(entry);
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
                        owner,
                        sourceId,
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
                            _requireSource(owner, sourceId);
                            if (workGroup) {
                              await owner.clearScrapeTitle(group);
                            } else {
                              await owner.clearCustomTitle(entry);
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
                          owner,
                          sourceId,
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
    CloudResourcesController owner,
    String? sourceId,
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
          _isWorkGroup(owner, group) ? '刮削名称不能为空' : '剧名不能为空',
        ),
      );
      return;
    }
    setDialogState(() {
      setError(null);
      setSaving(true);
    });
    try {
      _requireSource(owner, sourceId);
      if (_isWorkGroup(owner, group)) {
        await owner.saveScrapeTitle(group, normalized);
      } else {
        await owner.saveCustomTitle(group.anchor, normalized);
      }
      if (dialogContext.mounted) Navigator.of(dialogContext).pop();
    } on Object {
      if (!dialogContext.mounted) return;
      setDialogState(() {
        setSaving(false);
        setError(
          _isWorkGroup(owner, group) ? '修改刮削名称失败' : '修改剧名失败',
        );
      });
    }
  }

  Future<void> _editTags(
      CloudResourcesController owner, CloudResourceMediaGroup group,
      {MediaLibrarySeries? librarySeries}) async {
    final sourceId = owner.selectedSource?.id;
    final series = librarySeries ?? owner.classificationSeriesForGroup(group);
    if (sourceId == null || series == null) return;
    final initialTags = owner.customTagsForGroup(group);
    final initialFilters = _controller.selectedGenres;
    final saved = await showMediaClassificationDialog(
      context,
      series: series,
      state:
          owner.classificationStates[series.key] ?? MediaLibraryUserState.empty,
      mode: owner.classificationMode,
      customTags: initialTags,
      onSave: (state, tags) async {
        _requireSource(owner, sourceId);
        final currentSeries = librarySeries == null
            ? owner.classificationSeriesForGroup(group)
            : _controller.mediaLibrarySnapshot.series
                .where((item) =>
                    item.key == series.key && item.sourceId == sourceId)
                .firstOrNull;
        if (currentSeries == null) {
          throw StateError('作品已不在媒体库中，请刷新后重试');
        }
        try {
          await owner.saveCustomTags(group, tags);
          await _userStateRepository.saveClassification(
            series.key,
            categories: state.categoryOverride,
            genres: state.genreOverride,
            mediaIds: currentSeries.episodes.map((episode) => episode.stableId),
          );
        } on Object {
          if (_ownsSource(owner, sourceId)) {
            await owner.saveCustomTags(group, initialTags);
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

  Future<void> _showMediaDetails(
      CloudResourcesController owner, CloudResourceMediaGroup group) async {
    Future<void>? playback;
    final source = owner.selectedSource;
    if (source == null) return;
    final sourceId = source.id;
    final item = owner.detailsFor(group.anchor);
    final series = owner.visibleSeriesForGroup(group);
    bool sameSource() =>
        _ownsSource(owner, sourceId) &&
        source.baseUrl == owner.selectedSource?.baseUrl;
    await showCloudMediaDetailsDialog(
      context: context,
      item: item,
      series: series,
      playbackUnavailable: owner.unavailable,
      playbackHistory: widget.playbackHistory ??
          (widget.controller == null
              ? Modular.get<PlaybackHistoryReader>()
              : null),
      watchStates: MediaDetailsProgress.readWatchStates(_settings),
      userState: owner.classificationStates[series?.key],
      onFavoriteChanged: series == null
          ? null
          : (favorite) async {
              if (!sameSource() || !owner.containsPlayableFile(group.anchor)) {
                throw StateError('网盘文件已变更');
              }
              await _userStateRepository.updateMarks(
                series.key,
                favorite: favorite,
                mediaIds: series.episodes.map((episode) => episode.stableId),
              );
            },
      episodeSection: group.episodeSection,
      displayName: group.episodeSection == null ? null : group.anchor.name,
      capabilities: _capabilities,
      onPlayEpisode: series == null || owner.unavailable
          ? null
          : (work, episode) async {
              if (!sameSource() || episode.sourceId != sourceId) {
                if (mounted) _showMessage('网盘来源已更改，请重新打开作品');
                return;
              }
              if (owner.unavailable) {
                _showMessage('该网盘暂时不可用，请先重试或重新授权');
                return;
              }
              final key = episode.playbackVersionKey;
              final versions = [
                ...group.versions,
                ...group.seasons.expand((season) => season.versions),
              ];
              final files = key == null
                  ? group.videos
                  : versions.where((v) => v.key == key).firstOrNull?.videos;
              final file = files
                  ?.where((video) =>
                      (video.id.isEmpty ? video.remotePath : video.id) ==
                          episode.remoteId &&
                      video.remotePath == episode.remotePath)
                  .singleOrNull;
              if (file == null || !owner.containsPlayableFile(file)) {
                _showMessage('所选版本已变更，请刷新媒体库后重试');
                return;
              }
              final current = owner.detailsFor(file);
              if (current.remotePath != file.remotePath ||
                  current.size != file.size ||
                  current.modifiedAt?.millisecondsSinceEpoch !=
                      file.modifiedAt?.millisecondsSinceEpoch) {
                _showMessage('视频文件已变更，请重新打开作品');
                return;
              }
              await (playback ??= _play(owner, group, file));
            },
      onPlay: () async {
        if (!sameSource() || owner.unavailable) {
          if (mounted) _showMessage('该网盘暂时不可用，请先重试或重新授权');
          return;
        }
        await (playback ??= _openGroup(owner, group));
      },
      onLoadImages: (kind) {
        _requireSource(owner, sourceId);
        return owner.loadTmdbImagesForItem(item, kind: kind);
      },
      onSaveImage: (kind, filePath) {
        _requireSource(owner, sourceId);
        return owner.saveTmdbImageForItem(item, kind: kind, filePath: filePath);
      },
      onClearImage: (kind) {
        _requireSource(owner, sourceId);
        return owner.clearTmdbImageForItem(item, kind: kind);
      },
    );
    await playback;
  }

  Future<void> _scrapeSelectedSource() async {
    final owner = await _chooseOwner('选择要刮削的网盘', idle: true);
    if (owner == null || !mounted) return;
    if (_batchScraping || _autoOrganizing) return;
    final sourceId = owner.selectedSource?.id;
    final batch = owner.pendingScrapeBatch;
    var skipped = batch.skipped;
    if (batch.works.isEmpty && batch.entries.isEmpty) {
      _showMessage(
          skipped == 0 ? '当前来源没有需要刮削的资源' : '已保留 $skipped 项已有资料，当前来源没有需要刮削的资源');
      return;
    }
    setState(() {
      _batchScraping = true;
      _batchCurrent = 0;
      _batchTotal = batch.works.length + batch.entries.length;
    });
    var matched = 0;
    var pending = 0;
    var noResult = 0;
    var failed = 0;
    try {
      void count(bool preserved, bool selected, bool candidates) {
        if (preserved) {
          skipped++;
        } else if (selected) {
          matched++;
        } else if (candidates) {
          pending++;
        } else {
          noResult++;
        }
      }

      for (final work in batch.works) {
        if (!_ownsSource(owner, sourceId)) return;
        setState(() => _batchCurrent++);
        try {
          final outcome = await owner.scrapeBatchWork(work);
          count(outcome.skipped, outcome.selected != null,
              outcome.candidates.isNotEmpty);
        } on Object {
          failed++;
        }
      }
      for (final entry in batch.entries) {
        if (!_ownsSource(owner, sourceId)) return;
        setState(() => _batchCurrent++);
        try {
          final outcome = await owner.scrapeTmdb(entry);
          count(outcome.skipped, outcome.selected != null,
              outcome.candidates.isNotEmpty);
        } on Object {
          failed++;
        }
      }
      if (_ownsSource(owner, sourceId)) {
        _showMessage(
          '当前来源刮削完成：成功 $matched 项，待确认 $pending 项，'
          '无结果 $noResult 项，失败 $failed 项'
          '${skipped == 0 ? '' : '，已保留 $skipped 项已有资料'}',
        );
      }
    } finally {
      if (mounted) setState(() => _batchScraping = false);
    }
  }

  Future<void> _confirmAutoOrganize() async {
    final owner = await _chooseOwner('选择要整理的网盘', idle: true);
    if (owner == null || !mounted) return;
    final source = owner.selectedSource;
    if (source == null || _autoOrganizing) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('自动批量整理'),
        content: Text(
          '将递归扫描“${source.name}”配置的媒体根目录，并使用 TMDB '
          '为尚未匹配的作品补充中文显示名、海报和简介。'
          '已有匹配和手动设置会保留。\n\n'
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
    if (confirmed != true || !_ownsSource(owner, source.id)) return;
    await _autoOrganizeSource(owner);
  }

  Future<void> _autoOrganizeSource(CloudResourcesController owner) async {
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
      final summary = await owner.autoOrganizeSelectedSource(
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
      final text = error is StateError ? error.message : '';
      if (text.contains('请先在设置中填写 TMDB API Key')) {
        _showMessage('请先在设置中填写 TMDB API Key');
      } else if (text.contains('正在刮削') || text.contains('正在进行')) {
        _showMessage('当前有刮削任务正在进行，请稍后再试');
      } else if (text.contains('目录深度') || text.contains('目录数量')) {
        _showMessage(tmdbErrorMessage(error, fallback: '自动整理目录过多，请缩小扫描范围'));
      } else {
        _showMessage(tmdbErrorMessage(error, fallback: '自动整理失败，网盘浏览和播放不受影响'));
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
    if (error is CloudEpisodeCatalogConflict) {
      return '所选作品与分集不符，请核对季集或通过“选择刮削范围或拆分作品”单独匹配';
    }
    return tmdbErrorMessage(error, fallback: 'TMDB 刮削失败，本地浏览和播放不受影响');
  }

  static String _manualEpisodeErrorMessage(Object error) {
    return tmdbErrorMessage(error, fallback: '剧集匹配失败，请重试');
  }

  Future<void> _confirmRemoveSource() async {
    final owner = await _chooseOwner('选择要移除的网盘', idle: true);
    final source = owner?.selectedSource;
    if (source == null || !mounted) return;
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
          await _controller.reloadSourcesAndSnapshot();
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final sources = _controller.sources;
    final owners = _controller.sourceControllers;
    final connections = cloudConnectionOptions(sources);
    if (!connections.containsKey(_connection)) _connection = null;
    final visible = owners
        .where((owner) =>
            owner.selectedSource?.matchesConnection(_connection) == true)
        .toList();
    final providers = {for (final source in sources) ...source.providerBadges};
    final provider = providers.contains(_provider) ? _provider : null;
    final previous = _lastWall;
    final wall = previous != null &&
            previous.reusable(
                visible, provider, _category, _merge, _sort, _display)
        ? previous
        : CloudUnifiedCollection(visible,
            previous: previous,
            provider: provider,
            category: _category,
            merge: _merge,
            display: _display,
            sort: _sort);
    _lastWall = wall;
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            _toolbar(
              sources,
              wall.collection.groups.length,
              provider,
              filters: _capabilities.isWindows && sources.isNotEmpty
                  ? CloudWallFilters(
                      display: _display,
                      onDisplay: _savingDisplay ? null : _changeDisplay,
                      available: providers,
                      connection: _connection,
                      connections: connections,
                      onConnection: (value) =>
                          setState(() => _connection = value),
                      provider: provider,
                      category: _category,
                      onProvider: (value) => setState(() => _provider = value),
                      onCategory: (value) => setState(() => _category = value))
                  : null,
            ),
            if (owners.length > 1)
              CloudSourceActivities(owners: owners, onRecover: _recoverSource),
            if (owners.length <= 1 &&
                !_controller.scanning &&
                _controller.scanSummary != null)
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
            if (owners.length <= 1 && _controller.errorMessage != null)
              MaterialBanner(
                forceActionsBelow: true,
                content: Text(_controller.errorMessage!),
                actions: [
                  if (_controller.selectedSource?.remoteRoots.isEmpty != true)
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
                          : () => _recoverSource(_controller),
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
                  : _directoryContent(wall, owners),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _changeDisplay(CloudWallDisplay mode) async {
    if (_savingDisplay || mode == _display) return;
    final previous = _display;
    setState(() {
      _display = mode;
      _savingDisplay = true;
    });
    try {
      await _settings?.write(SettingBoxKey.cloudWallDisplay, mode.name);
    } on Object {
      if (mounted) {
        _display = previous;
        _showMessage('显示方式保存失败，已恢复原设置，请重试');
      }
    } finally {
      if (mounted) setState(() => _savingDisplay = false);
    }
  }

  Widget _toolbar(List<CloudSource> sources, int count, String? provider,
      {Widget? filters}) {
    final owners = _controller.sourceControllers;
    final multiple = owners.length > 1;
    final idle = owners.any(
        (owner) => !owner.scanning && !owner.loading && !owner.autoOrganizing);
    final selected = _controller.selectedSource;
    final refreshScope = CloudRefreshScope.resolve(
      _capabilities.isWindows ? sources : [if (selected != null) selected],
      provider: provider,
      connection: _connection,
    );
    final refreshHint = switch (refreshScope.targets.length) {
      0 when multiple => '当前筛选下没有可刷新的网盘',
      _ when !multiple && provider == null => '刷新当前来源',
      1 =>
        '刷新 ${cloudRefreshSourceLabel(refreshScope.targets.single, sources)}',
      _ when refreshScope.refreshAll => '刷新全部网盘',
      _ => '选择要刷新的网盘',
    };
    final toolbarState = _toolbarPolicy.evaluate(
      hasSelectedSource: selected != null,
      loading: !multiple && _controller.loading,
      scanning: multiple ? !idle : _controller.scanning,
      batchScraping: _batchScraping,
      autoOrganizing: _autoOrganizing,
      tmdbBusy: owners.isNotEmpty &&
          owners.every((owner) => owner.tmdbScrapingKeys.isNotEmpty),
    );
    final sourceSelector = _capabilities.isWindows
        ? DropdownButtonHideUnderline(
            child: DropdownButton<String>(
                key: const ValueKey('cloud-sort-selector'),
                value: _sort.name,
                isExpanded: true,
                isDense: true,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                borderRadius: BorderRadius.circular(12),
                style: Theme.of(context).textTheme.labelLarge,
                icon: const Icon(Icons.expand_more_rounded, size: 18),
                itemHeight: null,
                items: [
                  for (final option in CloudWallSort.values)
                    DropdownMenuItem(
                        value: option.name,
                        child: Text('排序 · ${option.label}',
                            maxLines: 1, overflow: TextOverflow.ellipsis))
                ],
                onChanged: (value) {
                  if (value != null) {
                    setState(() => _sort = CloudWallSort.values.byName(value));
                  }
                }))
        : DropdownButtonHideUnderline(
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
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    final canRefresh =
        toolbarState.canRefresh && refreshScope.targets.any(_canRefreshSource);
    final refreshing = !canRefresh &&
        refreshScope.targets.any((source) =>
            _controller.ownerForSource(source.id)?.scanning == true);
    void refresh() {
      unawaited(_refreshSources(
        refreshScope.targets,
        choose: refreshScope.needsChoice,
        provider: refreshScope.provider,
      ));
    }

    final refreshIcon = refreshing
        ? const SizedBox.square(
            dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
        : const Icon(Icons.refresh_rounded);
    final actions = <Widget>[
      LibraryMenuButton<String>(
        menuKey: const ValueKey<String>('cloud-resource-filter'),
        tooltip: '筛选',
        active: _controller.selectedGenres.isNotEmpty,
        label: MediaQuery.sizeOf(context).width >= 960 * scale ? '筛选' : null,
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
        series: _reviewItems,
        userStates: _controller.classificationStates,
        onReview: selected == null ? null : _reviewClassifications,
      ),
    ];
    final headerActions = <Widget>[
      if (multiple)
        CloudRefreshMenu(
          sources: sources,
          canRefresh: _canRefreshSource,
          onSelected: _refreshSources,
        ),
      LibraryMenuButton<CloudToolbarAction>(
        tooltip: '更多网盘操作',
        icon: const Icon(Icons.more_horiz_rounded),
        onSelected: _handleToolbarAction,
        itemBuilder: (context) => [
          if (multiple) ...[
            PopupMenuItem(
                value: CloudToolbarAction.refreshAll,
                enabled: sources.any(_canRefreshSource),
                child: const Text('刷新全部网盘')),
            PopupMenuItem(
                value: CloudToolbarAction.refreshOne,
                enabled: sources.any(_canRefreshSource),
                child: const Text('刷新指定网盘')),
            PopupMenuItem(
                value: CloudToolbarAction.addSource,
                enabled: toolbarState.canChangeSource,
                child: const Text('添加网盘')),
          ] else
            for (final entry in {
              CloudToolbarAction.addQuark: '添加夸克网盘',
              if (_capabilities.isWindows)
                CloudToolbarAction.add115: '添加 115 网盘',
              CloudToolbarAction.addBaidu: '添加百度网盘',
              CloudToolbarAction.addXunlei: '添加迅雷网盘',
              if (_capabilities.isWindows)
                CloudToolbarAction.addLocalOpenList: '添加本机 OpenList',
              CloudToolbarAction.addOpenList:
                  _capabilities.isWindows ? '添加服务器 OpenList' : '添加 OpenList',
            }.entries)
              PopupMenuItem(
                  height:
                      _capabilities.isWindows ? 38 : kMinInteractiveDimension,
                  value: entry.key,
                  enabled: toolbarState.canChangeSource,
                  child: Text(entry.value)),
          PopupMenuItem(
              value: CloudToolbarAction.manageSources,
              enabled: toolbarState.canChangeSource,
              child: const Text('管理网盘来源')),
          if (_capabilities.isWindows && selected != null)
            CheckedPopupMenuItem(
                value: CloudToolbarAction.mergeWorks,
                enabled: !_savingMerge,
                checked: _merge,
                height: 38,
                child: const Text('合并相同作品')),
          const PopupMenuDivider(),
          _cloudToolbarMenuItem(
            context: context,
            action: CloudToolbarAction.manageHiddenVideos,
            icon: Icons.visibility_outlined,
            label: '管理已隐藏视频',
            enabled: toolbarState.canManageHiddenVideos,
          ),
          _cloudToolbarMenuItem(
            context: context,
            action: CloudToolbarAction.reviewMatching,
            icon: Icons.fact_check_outlined,
            label: '检查匹配异常',
            enabled: selected != null && !_batchScraping && !_autoOrganizing,
          ),
          const PopupMenuDivider(),
          _cloudToolbarMenuItem(
            context: context,
            action: CloudToolbarAction.autoOrganize,
            icon: Icons.auto_awesome_motion,
            label: multiple ? '自动整理指定网盘' : '自动整理当前来源',
            busy: _autoOrganizing,
            enabled: toolbarState.canAutoOrganize,
          ),
          _cloudToolbarMenuItem(
            context: context,
            action: CloudToolbarAction.scrape,
            icon: Icons.auto_awesome_outlined,
            label: multiple ? '刮削指定网盘' : '刮削当前来源',
            busy: _batchScraping,
            enabled: toolbarState.canScrape,
          ),
          const PopupMenuDivider(),
          _cloudToolbarMenuItem(
            context: context,
            action: CloudToolbarAction.removeSource,
            icon: Icons.delete_outline,
            label: multiple ? '移除指定网盘' : '移除当前来源',
            enabled: toolbarState.canRemoveSource,
          ),
        ],
      ),
    ];
    return LayoutBuilder(builder: (context, constraints) {
      final showScope = _capabilities.isWindows &&
          constraints.maxWidth >= 850 * scale &&
          selected != null;
      return LibraryToolbar(
        key: const ValueKey<String>('cloud-resource-toolbar'),
        title: '网盘媒体库',
        titleKey: const ValueKey<String>('cloud-resource-title'),
        icon: Icons.cloud_outlined,
        count: count,
        countUnit: _display == CloudWallDisplay.episode ? '项' : '部',
        searchController: _searchController,
        searchKey: const ValueKey<String>('cloud-resource-search'),
        searchHint: '搜索全部网盘资源',
        onSearchChanged: _controller.setQuery,
        onClearSearch: () {
          _searchController.clear();
          _controller.setQuery('');
        },
        leading: sources.isEmpty ? null : sourceSelector,
        tabs: filters,
        actions: actions,
        extraHeaderWidth: showScope ? 168 : 0,
        headerActions: headerActions,
        refresh: showScope
            ? Tooltip(
                message: refreshHint,
                child: TextButton.icon(
                  key: const ValueKey('cloud-refresh-main'),
                  style: DesktopControls.buttonStyle(context, active: true),
                  onPressed: canRefresh ? refresh : null,
                  icon: refreshIcon,
                  label: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 156),
                    child: Text(
                        refreshing
                            ? '正在刷新'
                            : refreshScope.needsChoice
                                ? '选择网盘刷新'
                                : refreshHint,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis),
                  ),
                ),
              )
            : IconButton(
                key: const ValueKey('cloud-refresh-main'),
                tooltip: refreshHint,
                style: DesktopControls.iconStyle(context),
                onPressed: canRefresh ? refresh : null,
                icon: refreshIcon,
              ),
      );
    });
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
          child: Text(
              _controller.sources.length > 1 ? '选择网盘刮削生成标签' : '刮削当前来源生成标签'),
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
  }) {
    final color = !enabled ? Theme.of(context).disabledColor : null;
    return PopupMenuItem<CloudToolbarAction>(
      value: action,
      height: DesktopControls.extent(context),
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
          Flexible(child: Text(label, style: TextStyle(color: color))),
        ],
      ),
    );
  }

  bool _canRefreshSource(CloudSource source) {
    final owner = _controller.ownerForSource(source.id);
    return source.enabled &&
        source.remoteRoots.isNotEmpty &&
        owner != null &&
        owner.selectedSource == source &&
        !owner.loading &&
        !owner.scanning &&
        !owner.autoOrganizing;
  }

  Future<void> _refreshSources(
    List<CloudSource> sources, {
    bool choose = false,
    String? provider,
  }) async {
    if (!mounted || sources.isEmpty) return;
    if (choose && sources.length > 1) {
      final selected = await chooseCloudTarget(
        context,
        '选择要刷新的网盘',
        sources,
        (source) => cloudRefreshSourceLabel(source, _controller.sources),
        (source) => [
          provider ?? source.providerBadges.join('、'),
          if (source.remoteRoots.isEmpty)
            '未设置目录'
          else if (!_canRefreshSource(source))
            '处理中',
        ].join(' · '),
        enabled: _canRefreshSource,
      );
      if (!mounted || selected == null) return;
      sources = [selected];
    }

    // 弹出菜单后账号可能已变更，始终按原选择复核，不能改刷当前另一账号。
    final label = sources.length == 1
        ? cloudRefreshSourceLabel(sources.single, _controller.sources)
        : '';
    final results = await Future.wait(sources.map((source) async {
      if (!_canRefreshSource(source)) return null;
      final owner = _controller.ownerForSource(source.id)!;
      final result = await owner.refreshWithResult(provider: provider);
      return _ownsSource(owner, source.id) ? result : null;
    }));
    if (!mounted) return;
    final message = cloudRefreshSummary(label, results);
    if (message != null) _showMessage(message);
  }

  Future<void> _handleToolbarAction(CloudToolbarAction action) async {
    switch (action) {
      case CloudToolbarAction.refreshAll:
        await _refreshSources(_controller.sources);
      case CloudToolbarAction.reviewMatching:
        await _reviewMatching();
      case CloudToolbarAction.refreshOne:
        await _refreshSources(_controller.sources, choose: true);
      case CloudToolbarAction.mergeWorks:
        if (_savingMerge) return;
        final previous = _merge;
        setState(() {
          _merge = !previous;
          _savingMerge = true;
        });
        try {
          await _settings?.write(SettingBoxKey.cloudMergeWorks, _merge);
        } on Object {
          if (mounted) {
            _merge = previous;
            _showMessage('合并设置保存失败，已恢复原设置，请重试');
          }
        } finally {
          if (mounted) setState(() => _savingMerge = false);
        }
      case CloudToolbarAction.addSource:
        const choices = {
          _CloudAddAction.quark: '夸克网盘',
          _CloudAddAction.p115: '115 网盘',
          _CloudAddAction.baidu: '百度网盘',
          _CloudAddAction.xunlei: '迅雷网盘',
          _CloudAddAction.localOpenList: '本机 OpenList',
          _CloudAddAction.openList: '服务器 OpenList'
        };
        final choice = await showDialog<_CloudAddAction>(
            context: context,
            builder: (context) => AlertDialog(
                  title: const Text('添加网盘'),
                  scrollable: true,
                  content: SizedBox(
                      width: 404,
                      child: LayoutBuilder(
                          builder: (context, constraints) => Wrap(
                                spacing: 12,
                                runSpacing: 12,
                                children: [
                                  for (final option in choices.entries)
                                    SizedBox(
                                      width: constraints.maxWidth < 356
                                          ? constraints.maxWidth
                                          : (constraints.maxWidth - 12) / 2,
                                      height: 72,
                                      child: OutlinedButton.icon(
                                        style: OutlinedButton.styleFrom(
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 8),
                                            shape: RoundedRectangleBorder(
                                                borderRadius:
                                                    BorderRadius.circular(12))),
                                        onPressed: () =>
                                            Navigator.pop(context, option.key),
                                        icon: Icon(switch (option.key) {
                                          _CloudAddAction.localOpenList =>
                                            Icons.computer,
                                          _CloudAddAction.openList =>
                                            Icons.dns_outlined,
                                          _CloudAddAction.xunlei =>
                                            Icons.bolt_outlined,
                                          _ => Icons.cloud_outlined,
                                        }),
                                        label: Text(option.value),
                                      ),
                                    ),
                                ],
                              ))),
                ));
        if (mounted && choice != null) await _addCloudSource(choice);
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
      case CloudToolbarAction.addLocalOpenList:
        await _addCloudSource(_CloudAddAction.localOpenList);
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

  Future<void> _manageHiddenVideos() async {
    final owner = await _chooseOwner('选择要管理隐藏视频的网盘');
    if (owner == null || !mounted) return;
    final sourceId = owner.selectedSource?.id;
    await showCloudHiddenVideoManagerDialog(
      context: context,
      records: owner.hiddenVideos,
      onRestore: (record) async {
        _requireSource(owner, sourceId);
        await owner.restoreHiddenVideo(record);
      },
      onRestoreAll: () async {
        _requireSource(owner, sourceId);
        await owner.restoreAllHiddenVideos();
      },
    );
  }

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
                if (_capabilities.isWindows)
                  OutlinedButton.icon(
                    onPressed: () => unawaited(
                        _addCloudSource(_CloudAddAction.localOpenList)),
                    icon: const Icon(Icons.computer),
                    label: const Text('添加本机 OpenList'),
                  ),
                OutlinedButton.icon(
                  onPressed: () => unawaited(
                    _addCloudSource(_CloudAddAction.openList),
                  ),
                  icon: const Icon(Icons.dns_outlined),
                  label: Text(_capabilities.isWindows
                      ? '添加服务器 OpenList'
                      : '添加 OpenList'),
                ),
              ],
            ),
          ],
        ),
      );

  Widget _directoryContent(
      CloudUnifiedCollection wall, List<CloudResourcesController> owners) {
    final total =
        owners.fold<int>(0, (count, owner) => count + owner.tmdbTotalCount);
    final completed =
        owners.fold<int>(0, (count, owner) => count + owner.tmdbCompletedCount);
    CloudResourceGroupAction edit(
            Future<void> Function(
                    CloudResourcesController, CloudResourceMediaGroup)
                action) =>
        (group) async {
          final card = wall.cards[group];
          if (card == null) {
            _showMessage('媒体库已更新，请重新选择资源');
            return;
          }
          await _actOnCard(card, action);
        };
    return Column(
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
        else if (total > 0 && completed < total)
          Padding(
            key: const ValueKey<String>('cloud-tmdb-progress'),
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: LinearProgressIndicator(
              value: completed / total,
            ),
          ),
        if (owners.length == 1 && _controller.scanning)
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
                Expanded(
                    child: Text('正在后台扫描 ${_controller.scannedDirectories} 个目录',
                        maxLines: 1, overflow: TextOverflow.ellipsis)),
                if (_capabilities.isWindows)
                  TextButton(
                      onPressed:
                          _controller.stopping ? null : _controller.stopScan,
                      child: Text(_controller.stopping ? '正在停止' : '停止')),
              ],
            ),
          ),
        Expanded(
          key: const ValueKey<String>('cloud-resource-poster-surface'),
          child: wall.collection.groups.isEmpty &&
                  owners.any((owner) => owner.scanning || owner.loading)
              ? MediaCardSkeletonGrid(capabilities: widget.capabilities)
              : PageStorage(
                  bucket: _scrollBucket,
                  child: CloudResourcePosterWall(
                    watchStates: _posterStates,
                    cards: _capabilities.isWindows ? wall.cards : const {},
                    videoInfo: _videoInfo,
                    onReadMediaInfo: _videoInfo == null
                        ? null
                        : (group) async {
                            final card = wall.cards[group];
                            if (card != null) await _readCardInfo(card);
                          },
                    scrollKey: PageStorageKey(
                        'cloud:${_connection ?? 'all'}:${_provider ?? 'all'}:${_category ?? 'all'}:${_sort.name}:$_merge:${_display.name}'),
                    capabilities: widget.capabilities ?? detectAppPlatform(),
                    sourceId: _controller.selectedSource!.id,
                    sourceName: _controller.selectedSource!.name,
                    recognitionDescription:
                        MediaRecognitionSettings.describeThreshold(
                      _controller.minRecognizedVideoSizeBytes,
                    ),
                    filteredBySizeCount: owners.fold<int>(
                        0,
                        (n, owner) =>
                            n +
                            (owner.lastScanResult?.filteredBySizeCount ?? 0)),
                    scanFailed:
                        owners.any((owner) => owner.errorMessage != null),
                    hasActiveFilters: _connection != null ||
                        _provider != null ||
                        _category != null ||
                        _controller.selectedGenres.isNotEmpty ||
                        _controller.currentDirectoryScope != null,
                    onRecognitionSettings: () =>
                        Modular.to.pushNamed('/settings/media-recognition'),
                    collection: wall.collection,
                    userStates: _controller.classificationStates,
                    classificationMode: _controller.classificationMode,
                    classificationSeriesForGroup: (group) =>
                        wall.cards[group]?.first.series,
                    scrapingKeys: {
                      for (final owner in owners) ...owner.tmdbScrapingKeys
                    },
                    searchQuery: _controller.query,
                    hiddenVideoCount: owners.fold<int>(
                        0, (count, owner) => count + owner.hiddenVideos.length),
                    subtitleVideoKeys: wall.subtitleKeys,
                    onOpenGroup: (group) async {
                      final card = wall.cards[group];
                      if (card != null) await _openCard(card);
                    },
                    onEditTitle: edit(_editTitle),
                    onEditTags: edit(_editTags),
                    onScrape: edit(_scrapeEntry),
                    onRematch: edit(_rematchEntry),
                    onRescrapeWork: edit(_rescrapeWork),
                    onChooseScope: _controller.supportsFileSelection
                        ? edit(_chooseScrapeScope)
                        : null,
                    onManualMatch: edit(_manualMatchEntry),
                    onMatchEpisodes: edit(_matchEpisodes),
                    onDetails: edit(_showMediaDetails),
                    onHide: edit(_hideVideos),
                  )),
        ),
      ],
    );
  }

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

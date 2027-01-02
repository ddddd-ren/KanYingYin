import 'dart:async';

import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:kanyingyin/features/library/application/media_card_info.dart';
import 'package:kanyingyin/features/library/application/media_poster_summary.dart';
import 'package:kanyingyin/bean/widget/empty_state.dart';
import 'package:kanyingyin/features/library/application/media_library_classification.dart';
import 'package:kanyingyin/features/library/application/media_library_user_state.dart';
import 'package:kanyingyin/features/library/application/media_watch_state.dart';
import 'package:kanyingyin/features/library/presentation/immersive_media_card.dart';
import 'package:kanyingyin/modules/cloud/cloud_file_entry.dart';
import 'package:kanyingyin/modules/cloud/cloud_resource_tmdb_record.dart';
import 'package:kanyingyin/modules/cloud/cloud_work_tmdb_record.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resource_card_view_data.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resource_collection.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_unified_collection.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_version_info.dart';
import 'package:kanyingyin/repositories/cloud_video_info_repository.dart';
import 'package:kanyingyin/pages/local/tmdb_match_sheet.dart';
import 'package:kanyingyin/features/tv/presentation/tv_image_decode_policy.dart';
import 'package:kanyingyin/features/tv/presentation/tv_layout_policy.dart';
import 'package:kanyingyin/platform/app_platform.dart';
import 'package:kanyingyin/platform/app_platform_io.dart';
import 'package:kanyingyin/widgets/cloud_poster_image.dart';
import 'package:kanyingyin/widgets/poster_cover.dart';
import 'package:kanyingyin/theme/desktop_controls.dart';
import 'package:kanyingyin/utils/constants.dart';
import 'package:kanyingyin/services/cloud/cloud_media_library.dart';

typedef CloudResourceGroupAction = FutureOr<void> Function(
  CloudResourceMediaGroup group,
);

class CloudResourcePosterWall extends StatefulWidget {
  const CloudResourcePosterWall({
    super.key,
    required this.sourceId,
    this.sourceName = '',
    this.cards = const {},
    this.scrollKey,
    required this.collection,
    required this.scrapingKeys,
    this.searchQuery = '',
    this.subtitleVideoKeys = const <String>{},
    this.hiddenVideoCount = 0,
    this.recognitionDescription = '视频大小限制可在识别设置中调整',
    this.filteredBySizeCount = 0,
    this.scanFailed = false,
    this.hasActiveFilters = false,
    this.onRecognitionSettings,
    required this.onOpenGroup,
    required this.onEditTitle,
    this.onEditTags,
    required this.onScrape,
    required this.onRematch,
    this.onRescrapeWork,
    this.onChooseScope,
    this.onManualMatch,
    this.onMatchEpisodes,
    this.onDetails,
    this.videoInfo,
    this.onReadMediaInfo,
    this.onHide,
    this.capabilities,
    this.userStates = const {},
    this.watchStates = const {},
    this.classificationMode = MediaClassificationMode.conservative,
    this.classificationSeriesForGroup,
  });

  final String sourceId;
  final String sourceName;
  final Map<CloudResourceMediaGroup, CloudWallCard> cards;
  final PageStorageKey<String>? scrollKey;
  final CloudResourceCollection collection;
  final Set<String> scrapingKeys;
  final String searchQuery;
  final Set<String> subtitleVideoKeys;
  final int hiddenVideoCount;
  final String recognitionDescription;
  final int filteredBySizeCount;
  final bool scanFailed;
  final bool hasActiveFilters;
  final VoidCallback? onRecognitionSettings;
  final CloudResourceGroupAction onOpenGroup;
  final CloudResourceGroupAction onEditTitle;
  final CloudResourceGroupAction? onEditTags;
  final CloudResourceGroupAction onScrape;
  final CloudResourceGroupAction onRematch;
  final CloudResourceGroupAction? onRescrapeWork;
  final CloudResourceGroupAction? onChooseScope;
  final CloudResourceGroupAction? onManualMatch;
  final CloudResourceGroupAction? onMatchEpisodes;
  final CloudResourceGroupAction? onDetails;
  final CloudVideoInfoRepository? videoInfo;
  final CloudResourceGroupAction? onReadMediaInfo;
  final CloudResourceGroupAction? onHide;
  final AppPlatformCapabilities? capabilities;
  final Map<String, MediaLibraryUserState> userStates;
  final Map<String, MediaWatchState> watchStates;
  final MediaClassificationMode classificationMode;
  final MediaLibrarySeries? Function(CloudResourceMediaGroup)?
      classificationSeriesForGroup;

  @override
  State<CloudResourcePosterWall> createState() =>
      _CloudResourcePosterWallState();
}

class _CloudResourcePosterWallState extends State<CloudResourcePosterWall> {
  String? _warmupIdentity;
  final _menus = Expando<GlobalKey<PopupMenuButtonState<_ResourceAction>>>();

  String get sourceId => widget.sourceId;
  String get sourceName => widget.sourceName;
  CloudResourceCollection get collection => widget.collection;
  Set<String> get scrapingKeys => widget.scrapingKeys;
  String get searchQuery => widget.searchQuery;
  Set<String> get subtitleVideoKeys => widget.subtitleVideoKeys;
  int get hiddenVideoCount => widget.hiddenVideoCount;
  CloudResourceGroupAction get onOpenGroup => widget.onOpenGroup;
  CloudResourceGroupAction get onEditTitle => widget.onEditTitle;
  CloudResourceGroupAction? get onEditTags => widget.onEditTags;
  CloudResourceGroupAction get onScrape => widget.onScrape;
  CloudResourceGroupAction get onRematch => widget.onRematch;
  CloudResourceGroupAction? get onRescrapeWork => widget.onRescrapeWork;
  CloudResourceGroupAction? get onManualMatch => widget.onManualMatch;
  CloudResourceGroupAction? get onMatchEpisodes => widget.onMatchEpisodes;
  CloudResourceGroupAction? get onDetails => widget.onDetails;
  CloudResourceGroupAction? get onHide => widget.onHide;
  AppPlatformCapabilities? get capabilities => widget.capabilities;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _schedulePosterWarmup();
  }

  @override
  void didUpdateWidget(covariant CloudResourcePosterWall oldWidget) {
    super.didUpdateWidget(oldWidget);
    _schedulePosterWarmup();
  }

  void _schedulePosterWarmup() {
    if (collection.groups.isEmpty) return;
    final platform = capabilities ?? detectAppPlatform();
    final decodeSize = TvImageDecodePolicy.poster(
      platform,
      devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
    );
    final limit = cloudPosterWarmupLimit(
      MediaQuery.sizeOf(context),
      maxCrossAxisExtent: posterGridExtent,
      childAspectRatio: posterAspectRatio,
    );
    final paths = collection.groups
        .take(limit)
        .map(_cardData)
        .map((data) => data.posterCachePath)
        .toList(growable: false);
    final identity = paths.map((path) => path?.trim() ?? '').join('\u0000');
    if (_warmupIdentity == identity) return;
    _warmupIdentity = identity;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _warmupIdentity != identity) return;
      unawaited(
        precacheCloudPosterFiles(
          context,
          paths,
          limit: limit,
          cacheWidth: decodeSize?.width,
          cacheHeight: decodeSize?.height,
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    if (collection.groups.isEmpty) {
      final searching = searchQuery.trim().isNotEmpty;
      if (searching ||
          widget.hasActiveFilters ||
          hiddenVideoCount > 0 ||
          widget.scanFailed) {
        final message = searching
            ? '没有找到匹配的视频'
            : widget.scanFailed
                ? '部分目录未能读取，请先处理上方提示'
                : widget.hasActiveFilters
                    ? '当前筛选下没有匹配视频'
                    : '视频已隐藏，可从更多网盘操作中恢复';
        return Center(child: Text(message));
      }
      return EmptyState(
        icon: Icons.video_file_outlined,
        title: widget.filteredBySizeCount > 0 ? '视频已按大小过滤' : '没有发现视频文件',
        description:
            '${widget.filteredBySizeCount > 0 ? '${widget.filteredBySizeCount} 个视频未达到大小要求。' : ''}${widget.recognitionDescription}',
        actionLabel: '调整识别设置',
        actionIcon: Icons.settings_outlined,
        action: widget.onRecognitionSettings,
      );
    }
    return _mediaGrid(context);
  }

  Widget _mediaGrid(BuildContext context) {
    final platform = capabilities ?? detectAppPlatform();
    final policy = TvLayoutPolicy.forCapabilities(platform);
    final decodeSize = TvImageDecodePolicy.poster(
      platform,
      devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
    );
    return FocusTraversalGroup(
      key: const ValueKey<String>('cloud-resource-poster-focus-group'),
      child: GridView.builder(
        key: widget.scrollKey,
        padding: policy.gridPadding(posterGridInsets),
        gridDelegate: policy.posterGridDelegate(
          fallbackMaxCrossAxisExtent: posterGridExtent,
          fallbackChildAspectRatio: posterAspectRatio,
        ),
        itemCount: collection.groups.length,
        findChildIndexCallback: (key) {
          if (key is! ValueKey<String>) return null;
          final index = collection.groups.indexWhere(
            (group) => group.stableKey == key.value,
          );
          return index < 0 ? null : index;
        },
        itemBuilder: (context, index) {
          final group = collection.groups[index];
          final anchor = group.anchor;
          final data = _cardData(group);
          final range = data.unifiedSubtitle.contains(' · ')
              ? data.unifiedSubtitle.substring(
                  data.unifiedSubtitle.indexOf(' · ') + 3,
                )
              : '';
          final card = widget.cards[group];
          final multiple =
              card != null && !card.isCollection && card.versionCount > 1;
          final info = card != null && card.versionsForDisplay.length == 1
              ? CloudVersionInfo(
                  card.versionsForDisplay.single, widget.videoInfo)
              : null;
          final menuKey = _menus[group] ??=
              GlobalKey<PopupMenuButtonState<_ResourceAction>>();
          final displaySubtitle = multiple
              ? '${group.isSeries ? '${group.uniqueEpisodeCount} 集 · ' : ''}${card.versionCount} 个版本'
              : !group.isSeries && group.videos.length <= 1
                  ? anchor.name
                  : group.isSeries
                      ? '${group.uniqueEpisodeCount} 集'
                      : data.unifiedSubtitle.isNotEmpty
                          ? data.unifiedSubtitle
                          : group.videos.length > 1
                              ? '${group.videos.length} 个版本'
                              : anchor.name;
          final displayDetails = data.unifiedDetails.isNotEmpty
              ? [
                  if (range.isNotEmpty) range,
                  data.unifiedDetails,
                ].join(' · ')
              : data.details;
          return ImmersiveMediaCard(
            key: ValueKey<String>(group.stableKey),
            cover: _mediaPoster(context, group, data, decodeSize),
            posterSummary: _posterSummary(group, data, card),
            title: card?.isCollection == true
                ? card!.seriesTitle
                : card?.isEpisode == true
                    ? group.displayName
                    : data.title,
            subtitle: card?.isCollection == true
                ? '${card!.seasonCount} 季 · ${card.episodeCount} 集'
                : displaySubtitle,
            details: card?.isCollection == true
                ? UnifiedMediaCardInfoBuilder.formatBytes(card!.totalBytes)
                : multiple
                    ? card.commonDetails
                    : [
                        if (info?.sample != null) info!.sampleLabel,
                        if (displayDetails.isNotEmpty) displayDetails,
                      ].join(' · '),
            capabilities: capabilities ?? detectAppPlatform(),
            badges: _badges(group, data),
            watchProgress: multiple || card?.isCollection == true
                ? null
                : posterWatchProgress(
                    widget.watchStates,
                    group.videos.map((video) => (
                          key: mediaWatchKey(
                            sourceId: card?.first.source.id ?? sourceId,
                            remoteId:
                                video.id.isEmpty ? video.remotePath : video.id,
                          ),
                          modified: video.modifiedAt,
                        )),
                  ),
            technicalBadges: multiple || card?.isCollection == true
                ? const []
                : info?.sample != null
                    ? info!.badges
                    : data.technicalBadges,
            loading: data.isScraping,
            overlayMode: ImmersiveMediaCardOverlayMode.hover,
            trailing: _resourceMenu(context, group, menuKey),
            onSecondaryTap: () => menuKey.currentState?.showButtonMenu(),
            onTap: () => onOpenGroup(group),
          );
        },
      ),
    );
  }

  MediaPosterSummary _posterSummary(CloudResourceMediaGroup group,
      CloudResourceCardViewData data, CloudWallCard? card) {
    if (card != null && card.isCollection) {
      return MediaPosterSummary(
          description: '${card.seasonCount} 季 · ${card.episodeCount} 集');
    }
    final multiple = card != null && card.versionCount > 1;
    final episode = card?.isEpisode == true
        ? group.displayEpisodeNumber(group.anchor)
        : null;
    final summary = data.posterSummary;
    // 合并卡不借用某一版本的评分或封装格式，分集卡也不显示整季的集数。
    return MediaPosterSummary(
      seasonNumber: group.isSeries
          ? group.displaySeasonNumber ?? summary?.seasonNumber
          : null,
      description: [
        if (episode != null)
          '第 $episode 集'
        else if (group.isSeries)
          '${group.uniqueEpisodeCount} 集'
        else if (!multiple && summary != null)
          summary.description,
        if (multiple) '${card.versionCount} 个版本',
      ].join(' · '),
      rating: multiple ? null : summary?.rating,
      format: multiple ? null : summary?.format,
    );
  }

  CloudResourceCardViewData _cardData(CloudResourceMediaGroup group) {
    final card = widget.cards[group];
    final sourceId = card?.first.source.id ?? this.sourceId;
    final sourceName = card?.first.label ?? this.sourceName;
    final scraping = group.isWorkScoped
        ? group.workKeys.any((key) =>
            scrapingKeys.contains(key) ||
            (group.seasonNumber != null &&
                scrapingKeys.contains('$key|season:${group.seasonNumber}')))
        : group.videos.any(
            (video) => scrapingKeys.contains(_resourceKey(sourceId, video)),
          );
    final hasSubtitle = group.videos.any(
      (video) => subtitleVideoKeys.contains(_resourceKey(sourceId, video)),
    );
    final librarySeries = card?.isEpisode == true
        ? card!.first.series
        : widget.classificationSeriesForGroup?.call(group);
    final userState = widget.userStates[
        card?.first.seasonResource?.group.stableKey ?? group.stableKey];
    return group.isWorkScoped
        ? CloudResourceCardViewData.fromGroup(
            group: group,
            scraping: scraping,
            hasSubtitle: hasSubtitle,
            sourceName: sourceName,
            librarySeries: librarySeries,
            userState: userState,
            classificationMode: widget.classificationMode,
          )
        : CloudResourceCardViewData.fromEntry(
            entry: group.anchor,
            group: group,
            record: group.record,
            fallbackTitle: group.displayName,
            scraping: scraping,
            hasSubtitle: hasSubtitle,
            sourceName: sourceName,
            librarySeries: librarySeries,
            userState: userState,
            classificationMode: widget.classificationMode,
          );
  }

  Widget _resourceMenu(BuildContext context, CloudResourceMediaGroup group,
      GlobalKey<PopupMenuButtonState<_ResourceAction>> menuKey) {
    return Material(
      key: const ValueKey<String>('cloud-resource-action-surface'),
      type: MaterialType.transparency,
      shape: const CircleBorder(),
      child: PopupMenuButton<_ResourceAction>(
        key: menuKey,
        tooltip: '资源操作',
        padding: EdgeInsets.zero,
        iconSize: 16,
        style: DesktopControls.posterMenuStyle(context),
        popUpAnimationStyle: AppMotion.menuAnimation(context),
        icon: const Icon(Icons.more_vert),
        onSelected: (action) {
          switch (action) {
            case _ResourceAction.readMediaInfo:
              widget.onReadMediaInfo?.call(group);
              return;
            case _ResourceAction.editTitle:
              onEditTitle(group);
              return;
            case _ResourceAction.editTags:
              onEditTags?.call(group);
              return;
            case _ResourceAction.scrape:
              onScrape(group);
              return;
            case _ResourceAction.rematch:
              onRematch(group);
              return;
            case _ResourceAction.rescrapeWork:
              onRescrapeWork?.call(group);
              return;
            case _ResourceAction.chooseScope:
              widget.onChooseScope?.call(group);
              return;
            case _ResourceAction.manualMatch:
              onManualMatch?.call(group);
              return;
            case _ResourceAction.matchEpisodes:
              onMatchEpisodes?.call(group);
              return;
            case _ResourceAction.details:
              onDetails?.call(group);
              return;
            case _ResourceAction.hide:
              onHide?.call(group);
              return;
          }
        },
        itemBuilder: (context) => [
          PopupMenuItem(
            value: _ResourceAction.editTitle,
            child: Text(
              group.isWorkScoped ? '修改刮削名称' : '修改剧名',
            ),
          ),
          if (_hasClassificationSeries(group) && onEditTags != null)
            const PopupMenuItem(
              value: _ResourceAction.editTags,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.sell_outlined, size: 18),
                  SizedBox(width: 8),
                  Text('编辑分类与标签'),
                ],
              ),
            ),
          PopupMenuItem(
            value: _matchAction(group),
            child: Text(_matchActionLabel(group)),
          ),
          if (group.isWorkScoped &&
              group.seasonNumber != null &&
              onRescrapeWork != null)
            const PopupMenuItem(
              value: _ResourceAction.rescrapeWork,
              child: Text('重新刮削整部剧'),
            ),
          if (onMatchEpisodes != null)
            const PopupMenuItem(
              value: _ResourceAction.matchEpisodes,
              child: Text('匹配剧集'),
            ),
          if (widget.onChooseScope != null)
            const PopupMenuItem(
              value: _ResourceAction.chooseScope,
              child: Text('选择刮削范围或拆分作品'),
            ),
          const PopupMenuItem(
            value: _ResourceAction.details,
            child: Text('媒体详情'),
          ),
          if (widget.onReadMediaInfo != null)
            const PopupMenuItem(
              value: _ResourceAction.readMediaInfo,
              child: Text('读取媒体信息'),
            ),
          if (onHide != null) ...[
            const PopupMenuDivider(),
            const PopupMenuItem(
              value: _ResourceAction.hide,
              child: Text('隐藏视频'),
            ),
          ],
        ],
      ),
    );
  }

  List<ImmersiveMediaCardBadge> _badges(
    CloudResourceMediaGroup group,
    CloudResourceCardViewData data,
  ) {
    final card = widget.cards[group];
    final source = <ImmersiveMediaCardBadge>[
      if (card != null) ...[
        for (final label in card.labels)
          ImmersiveMediaCardBadge(
              icon: Icons.cloud_outlined,
              label: label,
              tooltip: card.tooltipFor(label)),
        if (card.unavailable)
          const ImmersiveMediaCardBadge(
              icon: Icons.cloud_off_outlined, label: '来源不可用'),
      ],
      for (final badge in data.unifiedBadges)
        if (card == null ||
            (badge.icon != Icons.cloud_outlined &&
                badge.icon != Icons.cloud_off_outlined &&
                (card.versionCount <= 1 ||
                    badge.icon != Icons.closed_caption_outlined)))
          badge,
      for (final badge in data.badges)
        if (!data.unifiedBadges.any((item) => item.label == badge.label) &&
            ((card?.versionCount ?? 0) <= 1 ||
                badge.icon != Icons.closed_caption_outlined))
          badge,
    ];
    if (card != null && card.isCollection) {
      final labels = card.resources
          .map((resource) =>
              CloudResourceCardViewData.scrapeLabel(resource.group))
          .toSet();
      source.removeWhere((b) =>
          b.icon == Icons.image_search_outlined ||
          b.icon == Icons.closed_caption_outlined);
      source.add(ImmersiveMediaCardBadge(
          icon: Icons.image_search_outlined,
          label: labels.length == 1 ? labels.single : '部分刮削'));
    }
    if (!_needsManualConfirmation(group) || onManualMatch == null) {
      return source;
    }
    return source
        .map(
          (badge) => badge.label == '需要确认'
              ? ImmersiveMediaCardBadge(
                  key: const ValueKey<String>('cloud-manual-match-badge'),
                  icon: badge.icon,
                  label: badge.label,
                  loading: badge.loading,
                  onTap: () => onManualMatch?.call(group),
                )
              : badge,
        )
        .toList(growable: false);
  }

  bool _needsManualConfirmation(CloudResourceMediaGroup group) =>
      group.hasConflictingWork ||
      (group.isWorkScoped
          ? group.workRecord?.status == CloudWorkTmdbStatus.conflict
          : group.record?.status == CloudResourceTmdbStatus.conflict);

  bool _isMatched(CloudResourceMediaGroup group) =>
      group.workRecord?.status == CloudWorkTmdbStatus.matched ||
      group.record?.status == CloudResourceTmdbStatus.matched;

  _ResourceAction _matchAction(CloudResourceMediaGroup group) {
    if (_needsManualConfirmation(group) && onManualMatch != null) {
      return _ResourceAction.manualMatch;
    }
    return _isMatched(group) ? _ResourceAction.rematch : _ResourceAction.scrape;
  }

  String _matchActionLabel(CloudResourceMediaGroup group) {
    return switch (_matchAction(group)) {
      _ResourceAction.manualMatch => '手动确认匹配',
      _ResourceAction.rematch =>
        group.isWorkScoped && group.seasonNumber != null ? '重新刮削本季' : '重新匹配',
      _ResourceAction.scrape =>
        group.usesAbsoluteNumbers ? '一键匹配整剧' : 'TMDB 刮削',
      _ => 'TMDB 刮削',
    };
  }

  bool _hasClassificationSeries(CloudResourceMediaGroup group) {
    final series = widget.classificationSeriesForGroup?.call(group);
    return series?.episodes.isNotEmpty == true;
  }

  Widget _mediaPoster(
    BuildContext context,
    CloudResourceMediaGroup group,
    CloudResourceCardViewData data,
    TvImageDecodeSize? decodeSize,
  ) {
    return CloudPosterImage(
      key: ValueKey<String>('cloud-poster-${group.stableKey}'),
      cachePath: data.posterCachePath,
      url: TmdbMatchSheet.imageUrl(data.posterUrl, size: 'w500'),
      fit: BoxFit.cover,
      width: double.infinity,
      height: double.infinity,
      cacheWidth: decodeSize?.width,
      cacheHeight: decodeSize?.height,
      filterQuality: FilterQuality.medium,
    );
  }

  String _resourceKey(String sourceId, CloudFileEntry entry) =>
      cloudResourceTmdbKey(
        sourceId: sourceId,
        remoteId: entry.id,
        remotePath: entry.remotePath,
      );
}

enum _ResourceAction {
  readMediaInfo,
  editTitle,
  editTags,
  scrape,
  rematch,
  rescrapeWork,
  chooseScope,
  manualMatch,
  matchEpisodes,
  details,
  hide,
}

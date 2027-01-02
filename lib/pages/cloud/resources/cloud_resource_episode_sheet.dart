import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:kanyingyin/features/library/application/media_library_classification.dart';
import 'package:kanyingyin/features/library/application/media_library_user_state.dart';
import 'package:kanyingyin/features/library/application/media_technical_badges.dart';
import 'package:kanyingyin/features/library/application/media_watch_state.dart';
import 'package:kanyingyin/features/library/presentation/immersive_media_card.dart';
import 'package:kanyingyin/features/library/presentation/media_details_widgets.dart';
import 'package:kanyingyin/features/tv/presentation/tv_episode_tile_surface.dart';
import 'package:kanyingyin/features/tv/presentation/tv_image_decode_policy.dart';
import 'package:kanyingyin/modules/cloud/cloud_file_entry.dart';
import 'package:kanyingyin/modules/cloud/cloud_resource_tmdb_record.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resource_card_view_data.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resource_collection.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_group_poster.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_version_info.dart';
import 'package:kanyingyin/pages/local/tmdb_match_sheet.dart';
import 'package:kanyingyin/platform/app_platform.dart';
import 'package:kanyingyin/platform/app_platform_io.dart';
import 'package:kanyingyin/services/local_episode_parser.dart';
import 'package:kanyingyin/widgets/cloud_poster_image.dart';
import 'package:kanyingyin/services/cloud/cloud_media_library.dart';
import 'package:kanyingyin/theme/desktop_controls.dart';
import 'package:kanyingyin/utils/constants.dart';

/// 单盘在选集时选版本，跨盘仅显示之前选定的来源和版本。
class CloudEpisodeVersionControls {
  const CloudEpisodeVersionControls.single({
    required this.onRememberChanged,
    required this.infoFor,
    this.onRead,
  })  : selectionLabel = null,
        onChangeSource = null;

  const CloudEpisodeVersionControls.merged({
    required String label,
    required VoidCallback onChange,
  })  : selectionLabel = label,
        onChangeSource = onChange,
        onRememberChanged = null,
        infoFor = null,
        onRead = null;

  final String? selectionLabel;
  final VoidCallback? onChangeSource;
  final ValueChanged<bool>? onRememberChanged;
  final CloudVersionInfo? Function(String)? infoFor;
  final Future<String> Function(String)? onRead;
}

Future<CloudFileEntry?> showCloudResourceEpisodeSheet({
  required BuildContext context,
  required String sourceId,
  required CloudResourceMediaGroup group,
  String? initialVersionKey,
  CloudEpisodeVersionControls? versionControls,
  CloudResourceMediaGroup Function()? groupProvider,
  Listenable? groupListenable,
  ValueChanged<CloudFileEntry>? onRematchVideo,
  Set<String> subtitleVideoKeys = const <String>{},
  Map<String, MediaWatchState> watchStates = const {},
  String sourceName = '',
  AppPlatformCapabilities? capabilities,
  Map<String, MediaLibraryUserState> userStates = const {},
  Map<String, MediaLibraryUserState> Function()? userStatesProvider,
  MediaClassificationMode classificationMode =
      MediaClassificationMode.conservative,
  MediaClassificationMode Function()? classificationModeProvider,
  MediaLibrarySeries? Function(CloudResourceMediaGroup)?
      classificationSeriesForGroup,
}) {
  return showModalBottomSheet<CloudFileEntry>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (context) {
      Widget content() {
        final currentGroup = groupProvider?.call() ?? group;
        return _CloudResourceEpisodeSheet(
          sourceId: sourceId,
          group: currentGroup,
          initialVersionKey: initialVersionKey,
          versionControls: versionControls,
          onRematchVideo: onRematchVideo,
          subtitleVideoKeys: subtitleVideoKeys,
          watchStates: watchStates,
          sourceName: sourceName,
          capabilities: capabilities,
          librarySeries: classificationSeriesForGroup?.call(currentGroup),
          userState: (userStatesProvider?.call() ??
              userStates)[currentGroup.stableKey],
          classificationMode:
              classificationModeProvider?.call() ?? classificationMode,
        );
      }

      final listenable = groupListenable;
      return listenable == null
          ? content()
          : ListenableBuilder(
              listenable: listenable,
              builder: (_, __) => content(),
            );
    },
  );
}

class _CloudResourceEpisodeSheet extends StatefulWidget {
  const _CloudResourceEpisodeSheet({
    required this.sourceId,
    required this.group,
    this.initialVersionKey,
    this.versionControls,
    this.onRematchVideo,
    required this.subtitleVideoKeys,
    required this.watchStates,
    required this.sourceName,
    required this.capabilities,
    required this.librarySeries,
    required this.userState,
    required this.classificationMode,
  });

  final String sourceId;
  final CloudResourceMediaGroup group;
  final String? initialVersionKey;
  final CloudEpisodeVersionControls? versionControls;
  final ValueChanged<CloudFileEntry>? onRematchVideo;
  final Set<String> subtitleVideoKeys;
  final Map<String, MediaWatchState> watchStates;
  final String sourceName;
  final AppPlatformCapabilities? capabilities;
  final MediaLibrarySeries? librarySeries;
  final MediaLibraryUserState? userState;
  final MediaClassificationMode classificationMode;

  @override
  State<_CloudResourceEpisodeSheet> createState() =>
      _CloudResourceEpisodeSheetState();
}

class _CloudResourceEpisodeSheetState
    extends State<_CloudResourceEpisodeSheet> {
  final Map<int?, String> _selectedVersionKeys = <int?, String>{};
  bool _remember = true;
  String? _reading;
  final _readResults = <String, String>{};
  String get sourceId => widget.sourceId;
  CloudResourceMediaGroup get group => widget.group;
  ValueChanged<CloudFileEntry>? get onRematchVideo => widget.onRematchVideo;
  Set<String> get subtitleVideoKeys => widget.subtitleVideoKeys;
  String get sourceName => widget.sourceName;
  AppPlatformCapabilities? get capabilities => widget.capabilities;

  @override
  Widget build(BuildContext context) {
    final title = group.displayName;
    final platform = capabilities ?? detectAppPlatform();
    final decodeSize = TvImageDecodePolicy.seasonThumbnail(
      platform,
      devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
    );
    final isTv = platform.isAndroidTv;
    final visibleSeasons = group.seasons.isEmpty && group.videos.isNotEmpty
        ? <CloudResourceSeasonGroup>[
            CloudResourceSeasonGroup(
              seasonNumber: null,
              videos: group.videos,
              versions: group.versions,
            ),
          ]
        : group.seasons;
    final cardData = group.isWorkScoped
        ? CloudResourceCardViewData.fromGroup(
            group: group,
            scraping: false,
            hasSubtitle: _hasSubtitle(group),
            sourceName: sourceName,
            librarySeries: widget.librarySeries,
            userState: widget.userState,
            classificationMode: widget.classificationMode,
          )
        : CloudResourceCardViewData.fromEntry(
            entry: group.anchor,
            group: group,
            record: group.record,
            scraping: false,
            hasSubtitle: _hasSubtitle(group),
            sourceName: sourceName,
            librarySeries: widget.librarySeries,
            userState: widget.userState,
            classificationMode: widget.classificationMode,
          );
    return SafeArea(
      child: SizedBox(
        key: const ValueKey<String>('cloud-resource-episode-sheet'),
        height: MediaQuery.sizeOf(context).height * 0.82,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          !group.isSeries
                              ? '${group.videos.length} 个版本'
                              : '${group.uniqueEpisodeCount} 集',
                        ),
                      ],
                    ),
                  ),
                  DesktopIconButton(
                    tooltip: '关闭选集',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: Icons.close,
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: isTv
                  ? FocusTraversalGroup(
                      policy: WidgetOrderTraversalPolicy(),
                      child: _episodeList(
                        visibleSeasons,
                        decodeSize: decodeSize,
                        isTv: true,
                        cardData: cardData,
                      ),
                    )
                  : _episodeList(
                      visibleSeasons,
                      decodeSize: decodeSize,
                      isTv: false,
                      cardData: cardData,
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _episodeList(
    List<CloudResourceSeasonGroup> visibleSeasons, {
    required TvImageDecodeSize? decodeSize,
    required bool isTv,
    required CloudResourceCardViewData cardData,
  }) {
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      itemCount: visibleSeasons.length,
      itemBuilder: (context, index) => _seasonSection(
        context,
        visibleSeasons[index],
        decodeSize,
        isTv: isTv,
        autofocusFirstEpisode: index == 0,
        cardData: cardData,
      ),
    );
  }

  Widget _seasonSection(
    BuildContext context,
    CloudResourceSeasonGroup season,
    TvImageDecodeSize? decodeSize, {
    required bool isTv,
    required bool autofocusFirstEpisode,
    required CloudResourceCardViewData cardData,
  }) {
    final seasonNumber =
        group.episodeSection?.seasonHint ?? season.seasonNumber;
    final title = !group.isSeries
        ? '可选版本'
        : switch (seasonNumber) {
            null => '未识别季度',
            0 => '特别篇',
            _ => '第 $seasonNumber 季',
          };
    final hideOnlySeasonTitle = group.isSeries &&
        seasonNumber != null &&
        seasonNumber > 0 &&
        group.seasons.length == 1 &&
        group.displayName == group.seriesName;
    final metadata = season.metadata;
    final year = _year(group.episodeSection == null
        ? metadata?.airDate
        : group.episodeSection!.items.first.episode.airDate);
    final details = <String>[
      if (year != null) year,
      group.isSeries
          ? '${season.uniqueEpisodeCount} 集'
          : '${season.videos.length} 个版本',
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Material(
        key: ValueKey<String>('cloud-season-${seasonNumber ?? 'unknown'}'),
        color: Theme.of(context).colorScheme.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.all(14),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    key: ValueKey<String>(
                      'cloud-season-poster-${seasonNumber ?? 'unknown'}',
                    ),
                    width: 92,
                    height: 138,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(9),
                      child: _seasonPoster(context, season, decodeSize),
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (!hideOnlySeasonTitle) ...[
                          Text(
                            title,
                            style: Theme.of(context).textTheme.titleLarge,
                          ),
                          const SizedBox(height: 4),
                        ],
                        Text(details),
                        if (metadata?.overview?.trim().isNotEmpty == true) ...[
                          const SizedBox(height: 10),
                          Text(
                            metadata!.overview!.trim(),
                            maxLines: 4,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                        if (cardData.unifiedDetails.isNotEmpty ||
                            cardData.details.isNotEmpty) ...[
                          const SizedBox(height: 10),
                          Text(
                            cardData.unifiedDetails.isNotEmpty
                                ? cardData.unifiedDetails
                                : cardData.details,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                        if (cardData.unifiedBadges.isNotEmpty) ...[
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: cardData.unifiedBadges
                                .map((badge) => _infoBadge(context, badge))
                                .toList(growable: false),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            _versionEpisodes(context, season,
                isTv: isTv, autofocusFirstEpisode: autofocusFirstEpisode),
          ],
        ),
      ),
    );
  }

  Widget _versionEpisodes(
    BuildContext context,
    CloudResourceSeasonGroup season, {
    required bool isTv,
    required bool autofocusFirstEpisode,
  }) {
    final controls = widget.versionControls;
    final requestedKey =
        _selectedVersionKeys[season.seasonNumber] ?? widget.initialVersionKey;
    final versionIndex =
        season.versions.indexWhere((version) => version.key == requestedKey);
    final selectedIndex = versionIndex < 0 ? 0 : versionIndex;
    final version =
        season.versions.isEmpty ? null : season.versions[selectedIndex];
    final videos = version?.videos ?? season.videos;
    final locked = controls?.onChangeSource != null;
    // 来源刷新时不能在已确认的版本消失后悄悄切换到第一份文件。
    final missing =
        locked && (requestedKey == null ? version != null : versionIndex < 0);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (locked)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 12, 6),
            child: Row(children: [
              Expanded(
                child: Text(
                  missing ? '所选版本已变更，请重新选择' : controls!.selectionLabel!,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              TextButton.icon(
                onPressed: () {
                  controls!.onChangeSource!();
                  Navigator.of(context).pop();
                },
                icon: const Icon(Icons.swap_horiz),
                label: const Text('更换来源或版本'),
              ),
            ]),
          )
        else if (version != null)
          Padding(
            padding: const EdgeInsets.all(12),
            child: Wrap(spacing: 8, runSpacing: 8, children: [
              for (var index = 0; index < season.versions.length; index++)
                ChoiceChip(
                  label: Text(season.versions[index].label),
                  selected: selectedIndex == index,
                  onSelected: (_) => setState(() =>
                      _selectedVersionKeys[season.seasonNumber] =
                          season.versions[index].key),
                ),
            ]),
          ),
        if (!locked && version != null && controls != null)
          _versionDetails(controls, version.key),
        if (!missing)
          for (var index = 0; index < videos.length; index++) ...[
            _episodeTile(context, videos[index], index,
                isTv: isTv, autofocus: autofocusFirstEpisode && index == 0),
            if (index < videos.length - 1) const Divider(height: 1),
          ],
      ],
    );
  }

  Widget _versionDetails(CloudEpisodeVersionControls controls, String key) {
    final info = controls.infoFor?.call(key);
    final onRead = controls.onRead;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (info != null) ...[
          Text([info.summary, if (info.sample != null) info.sampleLabel]
              .join(' · ')),
          MediaTechnicalBadgeRow(badges: info.badges),
        ],
        Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: [
          TextButton.icon(
            icon: Icon(_remember
                ? Icons.check_box_outlined
                : Icons.check_box_outline_blank),
            label: const Text('记住此版本'),
            onPressed: () {
              setState(() => _remember = !_remember);
              controls.onRememberChanged?.call(_remember);
            },
          ),
          if (onRead != null && info?.representative != null)
            TextButton.icon(
              icon: const Icon(Icons.info_outline),
              label: Text(_reading == key ? '正在读取…' : '读取媒体信息'),
              onPressed: _reading != null
                  ? null
                  : () async {
                      setState(() => _reading = key);
                      final message = await onRead(key);
                      if (!mounted) return;
                      setState(() {
                        _reading = null;
                        _readResults[key] = message;
                      });
                    },
            ),
        ]),
        if (_readResults[key]?.isNotEmpty == true) Text(_readResults[key]!),
      ]),
    );
  }

  Widget _infoBadge(
    BuildContext context,
    ImmersiveMediaCardBadge badge,
  ) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(badge.icon, size: 14),
            const SizedBox(width: 4),
            Flexible(child: Text(badge.label)),
          ],
        ),
      ),
    );
  }

  bool _hasSubtitle(CloudResourceMediaGroup group) => group.videos.any(
        (video) => subtitleVideoKeys.contains(
          cloudResourceTmdbKey(
            sourceId: sourceId,
            remoteId: video.id,
            remotePath: video.remotePath,
          ),
        ),
      );

  Widget _episodeTile(
    BuildContext context,
    CloudFileEntry video,
    int index, {
    required bool isTv,
    required bool autofocus,
  }) {
    final hasIndexedEpisode = video.episodeNumber != null;
    final parsed = hasIndexedEpisode || video.seasonNumber == 0
        ? null
        : LocalEpisodeParser().parse(video.remotePath);
    final episodeLabel = _episodeLabel(
      isSeries: group.isSeries,
      seasonNumber: hasIndexedEpisode
          ? group.episodeSection?.seasonHint ?? video.seasonNumber
          : video.seasonNumber ?? parsed?.seasonNumber,
      episodeNumber: group.displayEpisodeNumber(video) ?? parsed?.episodeNumber,
      index: index,
    );
    final variant = video.variantLabel ?? _variantLabel(video.name);
    final label = variant == null ? episodeLabel : '$episodeLabel · $variant';
    final hasSubtitle = subtitleVideoKeys.contains(
      cloudResourceTmdbKey(
        sourceId: sourceId,
        remoteId: video.id,
        remotePath: video.remotePath,
      ),
    );
    final technicalBadges = const MediaTechnicalBadgeResolver().resolve(
      names: [video.name, video.remotePath],
      releaseTags: [video.releaseTags],
    );
    final state = currentWatchState(
      widget.watchStates[mediaWatchKey(
        sourceId: sourceId,
        remoteId: video.id.isEmpty ? video.remotePath : video.id,
      )],
      video.modifiedAt,
    );
    final inProgress = state != null && !state.watched && state.progress > 0;
    final compact = MediaQuery.sizeOf(context).width < 440 ||
        MediaQuery.textScalerOf(context).scale(14) > 19;
    final tile = ListTile(
      selected: inProgress,
      selectedTileColor:
          Theme.of(context).colorScheme.primary.withValues(alpha: .09),
      leading: compact
          ? null
          : SizedBox(
              width: 68,
              child: Text(
                label,
                style: Theme.of(context).textTheme.labelLarge?.copyWith(
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
      title: Tooltip(
        message: video.name,
        child: Text(
          video.name,
          maxLines: compact ? 2 : 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (compact) Text(label),
          if (technicalBadges.isNotEmpty) ...[
            const SizedBox(height: 5),
            MediaTechnicalBadgeRow(badges: technicalBadges),
            const SizedBox(height: 4),
          ],
          Wrap(spacing: 12, children: [
            Text(_formatBytes(video.size)),
            if (state?.watched == true) const Text('已看完'),
            if (inProgress)
              Text(
                  '已看 ${detailsTime(state.position)} / ${detailsTime(state.duration)}'),
          ]),
          if (inProgress)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: LinearProgressIndicator(
                value: state.progress,
                semanticsLabel: '观看进度',
                minHeight: 3,
              ),
            ),
          if (video.isShared)
            Text('共享自${video.sharedFromVersionLabel ?? '其他版本'}'),
        ],
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (hasSubtitle)
            const Tooltip(
              message: '有字幕',
              child: Icon(Icons.closed_caption_outlined),
            ),
          if (onRematchVideo != null)
            PopupMenuButton<String>(
              tooltip: '单视频操作',
              style: DesktopControls.iconStyle(context),
              popUpAnimationStyle: AppMotion.menuAnimation(context),
              icon: const Icon(Icons.more_horiz, size: 20),
              onSelected: (action) {
                if (action == 'rematch') onRematchVideo?.call(video);
              },
              itemBuilder: (_) => const [
                PopupMenuItem(
                  value: 'rematch',
                  child: Text('重新刮削此视频'),
                ),
              ],
            ),
        ],
      ),
      onTap: isTv ? null : () => Navigator.of(context).pop(video),
    );
    if (!isTv) return tile;
    return TvEpisodeTileSurface(
      autofocus: autofocus,
      onPressed: () => Navigator.of(context).pop(video),
      child: tile,
    );
  }

  Widget _seasonPoster(
    BuildContext context,
    CloudResourceSeasonGroup season,
    TvImageDecodeSize? decodeSize,
  ) {
    final poster = cloudGroupPoster(group,
        season: season.metadata, seasonNumber: season.seasonNumber);
    return CloudPosterImage(
      cachePath: poster.cachePath,
      url: TmdbMatchSheet.imageUrl(poster.url, size: 'w500'),
      fit: BoxFit.cover,
      cacheWidth: decodeSize?.width,
      cacheHeight: decodeSize?.height,
      filterQuality: FilterQuality.medium,
    );
  }

  static String? _year(String? value) {
    final normalized = value?.trim();
    if (normalized == null || normalized.length < 4) return null;
    return int.tryParse(normalized.substring(0, 4)) == null
        ? null
        : normalized.substring(0, 4);
  }

  static String _episodeLabel({
    required bool isSeries,
    required int? seasonNumber,
    required int? episodeNumber,
    required int index,
  }) {
    if (!isSeries) return '版本 ${index + 1}';
    if (episodeNumber == null) return seasonNumber == 0 ? '特别篇 · 待确认' : '集号待确认';
    final episodeToken = episodeNumber.toString().padLeft(2, '0');
    if (seasonNumber == null) return 'E$episodeToken';
    return 'S${seasonNumber.toString().padLeft(2, '0')}E$episodeToken';
  }

  static String? _variantLabel(String name) {
    final matches = RegExp(r'\[([^\[\]]+)\](?=\.[^.]+$|$)').allMatches(name);
    if (matches.isEmpty) return null;
    final value = matches.last.group(1)?.trim();
    return value == null || value.isEmpty ? null : value;
  }

  static String _formatBytes(int bytes) {
    if (bytes >= 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
    }
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    if (bytes >= 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '$bytes B';
  }
}

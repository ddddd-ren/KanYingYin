import 'dart:async';

import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_mobx/flutter_mobx.dart';
import 'package:kanyingyin/features/history/application/playback_history_reader.dart';
import 'package:kanyingyin/features/library/application/library_versions.dart';
import 'package:kanyingyin/features/library/application/media_details_progress.dart';
import 'package:kanyingyin/features/library/application/media_watch_state.dart';
import 'package:kanyingyin/features/library/presentation/media_details_widgets.dart';
import 'package:kanyingyin/theme/desktop_controls.dart';
import 'package:kanyingyin/utils/constants.dart';
import 'package:kanyingyin/features/library/application/media_card_info.dart';
import 'package:kanyingyin/features/library/application/media_category_runtime.dart';
import 'package:kanyingyin/features/library/application/library_management.dart';
import 'package:kanyingyin/features/library/application/media_library_user_state.dart';
import 'package:kanyingyin/features/library/application/media_library_classification.dart';
import 'package:kanyingyin/features/library/application/media_technical_badges.dart';
import 'package:kanyingyin/features/library/presentation/immersive_media_card.dart';
import 'package:kanyingyin/features/library/presentation/library_management_panel.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/platform/app_platform.dart';
import 'package:kanyingyin/platform/app_platform_io.dart';
import 'package:path/path.dart' as p;

Future<void> showMediaLibraryDetailsDialog({
  required BuildContext context,
  required MediaLibrarySeries series,
  MediaLibrarySeries Function()? seriesProvider,
  Listenable? libraryListenable,
  bool observeLibrary = false,
  AppPlatformCapabilities? capabilities,
  FutureOr<void> Function()? onPlay,
  Iterable<MediaLibrarySeries>? allSeries,
  LibraryManagementStore? managementStore,
  MediaCategoryEpisodeAction? onPlayEpisode,
  PlaybackHistoryReader? playbackHistory,
  Map<String, MediaWatchState> watchStates = const {},
  Future<void> Function(bool favorite)? onFavoriteChanged,
  Map<String, MediaLibraryUserState> userStates = const {},
  MediaClassificationMode classificationMode =
      MediaClassificationMode.conservative,
}) {
  return showMediaDetailsSurface(
    context: context,
    capabilities: capabilities,
    builder: (asSheet) => MediaLibraryDetailsDialog(
      series: series,
      seriesProvider: seriesProvider,
      libraryListenable: libraryListenable,
      observeLibrary: observeLibrary,
      asSheet: asSheet,
      onPlay: onPlay,
      allSeries: allSeries,
      managementStore: managementStore,
      onPlayEpisode: onPlayEpisode,
      playbackHistory: playbackHistory,
      watchStates: watchStates,
      userState: userStates[series.key],
      onFavoriteChanged: onFavoriteChanged,
      classificationMode: classificationMode,
    ),
  );
}

Future<void> showMediaDetailsSurface({
  required BuildContext context,
  required Widget Function(bool asSheet) builder,
  AppPlatformCapabilities? capabilities,
}) {
  final platform = capabilities ?? detectAppPlatform();
  if (platform.isAndroid && !platform.isAndroidTv) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => builder(true),
    );
  }
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    barrierColor: Colors.black.withValues(alpha: .64),
    transitionDuration: AppMotion.duration(context, AppMotion.dialog),
    pageBuilder: (_, __, ___) => SafeArea(child: builder(false)),
    transitionBuilder: (_, animation, __, child) => FadeTransition(
      opacity: animation.drive(CurveTween(curve: AppMotion.curve)),
      child: child,
    ),
  );
}

class MediaLibraryDetailsDialog extends StatefulWidget {
  const MediaLibraryDetailsDialog({
    super.key,
    required this.series,
    this.seriesProvider,
    this.libraryListenable,
    this.observeLibrary = false,
    this.asSheet = false,
    this.onPlay,
    this.allSeries,
    this.managementStore,
    this.onPlayEpisode,
    this.userState,
    this.playbackHistory,
    this.watchStates = const {},
    this.onFavoriteChanged,
    this.resourceHeader,
    this.imageActions,
    this.backdrop,
    this.stillOverride,
    this.playbackUnavailable = false,
    this.dialogKey = const ValueKey<String>('media-details-dialog'),
    this.classificationMode = MediaClassificationMode.conservative,
  });

  final MediaLibrarySeries series;
  final MediaLibrarySeries Function()? seriesProvider;
  final Listenable? libraryListenable;
  final bool observeLibrary;
  final bool asSheet;
  final FutureOr<void> Function()? onPlay;
  final Iterable<MediaLibrarySeries>? allSeries;
  final LibraryManagementStore? managementStore;
  final MediaCategoryEpisodeAction? onPlayEpisode;
  final MediaLibraryUserState? userState;
  final MediaClassificationMode classificationMode;

  final PlaybackHistoryReader? playbackHistory;
  final Map<String, MediaWatchState> watchStates;
  final Future<void> Function(bool favorite)? onFavoriteChanged;
  final Widget? resourceHeader;
  final Widget? imageActions;
  final String? backdrop;
  final String? Function(MediaLibraryEpisode episode)? stillOverride;
  final bool playbackUnavailable;
  final Key dialogKey;

  @override
  State<MediaLibraryDetailsDialog> createState() =>
      _MediaLibraryDetailsDialogState();
}

enum _Section {
  episodes('剧集'),
  resources('资源明细'),
  versions('版本'),
  credits('演职员'),
  artwork('图片');

  const _Section(this.label);
  final String label;
}

class _MediaLibraryDetailsDialogState extends State<MediaLibraryDetailsDialog> {
  _Section? _section;
  int? _season;
  String? _version;
  bool _closing = false;
  bool _saving = false;
  bool? _favorite;
  String? _error;
  final _tabs = GlobalKey();

  @override
  void initState() {
    super.initState();
    unawaited(widget.playbackHistory?.ensureLoaded());
  }

  @override
  Widget build(BuildContext context) {
    Widget observed() => widget.observeLibrary
        ? Observer(builder: (_) => _buildDialog(context))
        : _buildDialog(context);
    if (widget.libraryListenable == null && widget.playbackHistory == null) {
      return observed();
    }
    return ListenableBuilder(
      listenable:
          Listenable.merge([widget.libraryListenable, widget.playbackHistory]),
      builder: (_, __) => observed(),
    );
  }

  Future<void> _saveFavorite(bool value) async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.onFavoriteChanged!(value);
      if (mounted) setState(() => _favorite = value);
    } on Object {
      if (mounted) setState(() => _error = '收藏状态保存失败，请重试');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _play(FutureOr<void> Function() action) async {
    if (_closing || ModalRoute.of(context)?.isCurrent == false) return;
    _closing = true;
    Navigator.of(context).pop();
    await action();
  }

  Widget _buildDialog(BuildContext context) {
    final series = widget.seriesProvider?.call() ?? widget.series;
    final content = _buildContent(context, series);
    if (widget.asSheet) {
      return SafeArea(
        top: false,
        child: SizedBox(
          key: widget.dialogKey,
          height: MediaQuery.sizeOf(context).height * .84,
          child: content,
        ),
      );
    }
    final size = MediaQuery.sizeOf(context);
    return Dialog(
      key: widget.dialogKey,
      clipBehavior: Clip.antiAlias,
      backgroundColor: Theme.of(context).colorScheme.surfaceContainerLow,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      insetPadding: EdgeInsets.all(size.width < 640 ? 12 : 28),
      child: ConstrainedBox(
        constraints: BoxConstraints(
            maxWidth: 960, maxHeight: (size.height * .88).clamp(240.0, 820.0)),
        child: content,
      ),
    );
  }

  Widget _buildContent(BuildContext context, MediaLibrarySeries series) {
    final metadata = series.tmdbMetadata;
    final movie =
        (series.mediaType ?? metadata?.mediaType) == TmdbMediaType.movie;
    final credits = metadata != null &&
        (metadata.cast.isNotEmpty || metadata.directors.isNotEmpty);
    final store = widget.managementStore;
    final onEpisode = widget.onPlayEpisode;
    final progress = MediaDetailsProgress(
        widget.playbackHistory?.entries ?? const [],
        watchStates: widget.watchStates);
    final indexedVersions = LibraryVersionIndex.versionsOf(series);
    // 未确认匹配的电影也可逐个选文件，不能推断为同一版本或跨来源合并。
    final fileChoices =
        movie && indexedVersions.any((v) => v.episodes.length > 1);
    final versions = fileChoices
        ? [
            for (final file in series.episodes)
              LibraryVersion(
                  series,
                  file.localItem?.name ??
                      p.posix.basename(file.remotePath ?? file.name),
                  [file],
                  file.stableId),
          ]
        : indexedVersions;
    final multiple = versions.length > 1;
    final episodeTab = !movie && (series.episodes.length > 1 || multiple);
    final selectedVersion = _version == null
        ? versions.singleOrNull
        : versions.where((v) => v.key == _version).singleOrNull;
    // 版本被刷新移除后不换播其他文件，明确选择后才可直接续播。
    final episodes = selectedVersion?.episodes ?? const <MediaLibraryEpisode>[];
    final resume = onEpisode == null || widget.playbackUnavailable
        ? null
        : progress.latest(series, episodes);
    final seasons = episodes
        .map((e) => e.displaySeasonNumber ?? -1)
        .toSet()
        .toList()
      ..sort();
    final season = seasons.contains(_season)
        ? _season
        : resume?.episode.displaySeasonNumber ?? seasons.firstOrNull;
    final visible = seasons.length <= 1
        ? episodes
        : episodes
            .where((e) => (e.displaySeasonNumber ?? -1) == season)
            .toList();
    final management = store != null &&
        onEpisode != null &&
        !fileChoices &&
        series.episodes.isNotEmpty &&
        (multiple || LibraryVersionIndex.trustedIdentity(series) != null);
    final sections = [
      if (episodeTab) _Section.episodes,
      _Section.resources,
      if (management || multiple || selectedVersion == null) _Section.versions,
      if (credits) _Section.credits,
      if (widget.imageActions != null) _Section.artwork,
    ];
    final section = sections.contains(_section) ? _section! : sections.first;
    final favorite = _favorite ?? widget.userState?.favorite ?? false;
    final canPlay = !widget.playbackUnavailable &&
        series.isAvailable &&
        series.episodes.any((e) => e.isAvailable);
    final isChoice = selectedVersion == null || !selectedVersion.available;
    final single = episodes.singleOrNull;
    final fullSelection = series.episodes.length > 1;
    final label = resume != null
        ? '继续播放'
        : isChoice
            ? (fileChoices ? '选择文件' : '选择版本')
            : single == null && fullSelection
                ? '选集'
                : '播放';
    void start() {
      if (resume != null) {
        _play(() => onEpisode!(series, resume.episode));
      } else if (single != null && onEpisode != null && single.isAvailable) {
        _play(() => onEpisode(series, single));
      } else if (onEpisode == null && widget.onPlay != null) {
        _play(widget.onPlay!);
      } else {
        setState(() =>
            _section = episodeTab ? _Section.episodes : _Section.versions);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          final anchor = _tabs.currentContext;
          if (!mounted || anchor == null) return;
          Scrollable.ensureVisible(anchor,
              duration: AppMotion.duration(context, AppMotion.change),
              curve: AppMotion.curve);
        });
      }
    }

    final gap = MediaQuery.sizeOf(context).width < 640 ? 14.0 : 26.0;
    final number = resume?.episode.displayEpisodeNumber;
    final resumeText = resume == null
        ? null
        : [
            if (!movie && resume.episode.displaySeasonNumber != null)
              detailsSeason(resume.episode.displaySeasonNumber),
            if (!movie && number != null) '第 $number 集',
            if (!movie && number == null && fullSelection) resume.episode.name,
            '已看 ${detailsTime(resume.history.resumePosition)}',
          ].join('  ·  ');
    return CustomScrollView(
      primary: false,
      slivers: [
        SliverToBoxAdapter(
            child: MediaDetailsHeader(
          series: series,
          type: _mediaTypeLabel(series),
          backdrop: widget.backdrop ??
              metadata?.imageOverride.backdrop ??
              metadata?.backdropUrl ??
              series.episodes.firstOrNull?.tmdbBackdropUrl,
          playLabel: label,
          onPlay: canPlay && (onEpisode != null || widget.onPlay != null)
              ? start
              : null,
          resumeText: widget.playbackUnavailable
              ? '来源暂不可用，请恢复来源后刷新'
              : !canPlay && series.isAvailable
                  ? '暂无可播放的视频'
                  : resumeText,
          favorite: favorite,
          onFavorite: widget.onFavoriteChanged == null || _saving
              ? null
              : () => _saveFavorite(!favorite),
          saving: _saving,
          error: _error,
        )),
        SliverToBoxAdapter(child: _sectionBar(context, sections, section, gap)),
        if (section == _Section.episodes) ...[
          if (multiple || seasons.length > 1 || selectedVersion == null)
            SliverToBoxAdapter(
                child: Padding(
              padding: EdgeInsets.fromLTRB(gap, 10, gap, 2),
              child: Wrap(spacing: 8, runSpacing: 6, children: [
                if (selectedVersion == null) const Text('请先选择播放版本'),
                if (multiple || selectedVersion == null)
                  for (final version in versions)
                    ChoiceChip(
                      label: Text(version.label,
                          maxLines: 1, overflow: TextOverflow.ellipsis),
                      selected: version == selectedVersion,
                      onSelected: version.available
                          ? (_) => setState(() {
                                _version = version.key;
                                _season = null;
                              })
                          : null,
                    ),
                if (seasons.length > 1)
                  for (final value in seasons)
                    ChoiceChip(
                      label: Text(detailsSeason(value < 0 ? null : value)),
                      selected: value == season,
                      onSelected: (_) => setState(() => _season = value),
                    ),
              ]),
            )),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(gap - 10, 8, gap - 10, 18),
            sliver: SliverList.builder(
              itemCount: visible.length,
              itemBuilder: (_, index) {
                final episode = visible[index];
                return MediaDetailsEpisodeTile(
                  key: ValueKey('details-episode-${episode.stableId}'),
                  episode: episode,
                  metadata: metadata,
                  stillOverride: widget.stillOverride?.call(episode),
                  state: progress.stateFor(episode),
                  current: resume?.episode.stableId == episode.stableId,
                  onPlay: !canPlay || !episode.isAvailable || onEpisode == null
                      ? null
                      : () => _play(() => onEpisode(series, episode)),
                );
              },
            ),
          ),
        ] else if (section == _Section.resources) ...[
          SliverToBoxAdapter(
              child: Padding(
            padding: EdgeInsets.fromLTRB(gap, 16, gap, 0),
            child: _resourceSummary(context, series),
          )),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(gap, 0, gap, 18),
            sliver: SliverList.builder(
              itemCount: series.episodes.length,
              itemBuilder: (_, index) => Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: _resource(context, series.episodes[index]),
              ),
            ),
          ),
        ] else
          SliverToBoxAdapter(
              child: Padding(
            padding: EdgeInsets.fromLTRB(gap, 12, gap, 20),
            child: switch (section) {
              _Section.versions => management
                  ? LibraryVersionsPanel(
                      series: series,
                      allSeries: widget.allSeries ?? [series],
                      store: store,
                      onPlay: (work, episode) =>
                          _play(() => onEpisode(work, episode)),
                    )
                  : Column(children: [
                      for (final version in versions)
                        ListTile(
                          title: Text(version.label),
                          subtitle: Text([
                            if (fileChoices)
                              version.episodes.single.localItem?.path ??
                                  version.episodes.single.remotePath,
                            version.technicalSummary,
                          ].nonNulls.join('\n')),
                          enabled:
                              canPlay && version.available && onEpisode != null,
                          onTap: () {
                            if (version.episodes.length == 1 &&
                                onEpisode != null) {
                              _play(() =>
                                  onEpisode(series, version.episodes.single));
                            } else {
                              setState(() {
                                _version = version.key;
                                _season = null;
                                _section = _Section.episodes;
                              });
                            }
                          },
                        ),
                    ]),
              _Section.credits =>
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  _detail(
                      context,
                      '导演',
                      metadata!.directors
                          .map((person) => person.name)
                          .join(' · ')),
                  _detail(
                      context,
                      '主演',
                      metadata.cast
                          .map((person) => person.character == null
                              ? person.name
                              : '${person.name}（${person.character}）')
                          .join(' · ')),
                ]),
              _Section.artwork => widget.imageActions!,
              _ => const SizedBox.shrink(),
            },
          )),
      ],
    );
  }

  Widget _sectionBar(BuildContext context, List<_Section> sections,
      _Section active, double gap) {
    final colors = Theme.of(context).colorScheme;
    return DecoratedBox(
      key: _tabs,
      decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: colors.outlineVariant))),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.symmetric(horizontal: gap - 10),
        child: Row(children: [
          for (final section in sections)
            Semantics(
                selected: active == section,
                child: AnimatedContainer(
                  duration: AppMotion.duration(context, AppMotion.change),
                  decoration: BoxDecoration(
                      border: Border(
                          bottom: BorderSide(
                              width: 2,
                              color: active == section
                                  ? colors.primary
                                  : Colors.transparent))),
                  child: TextButton(
                    style: DesktopControls.buttonStyle(context, height: 46),
                    onPressed: () => setState(() => _section = section),
                    child: Text(section.label,
                        style: TextStyle(
                            fontSize: 15,
                            fontWeight: active == section
                                ? FontWeight.w700
                                : FontWeight.w500,
                            color: active == section
                                ? colors.onSurface
                                : colors.onSurfaceVariant)),
                  ),
                )),
        ]),
      ),
    );
  }

  Widget _resourceSummary(BuildContext context, MediaLibrarySeries series) {
    final resources = series.episodes;
    final totalSize =
        resources.fold<int>(0, (sum, episode) => sum + (episode.size ?? 0));
    final release = series.tmdbReleaseDate ?? series.tmdbMetadata?.releaseDate;
    final similar = series.tmdbMetadata?.similar;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(
          [
            '${resources.length} 个视频',
            if (totalSize > 0)
              UnifiedMediaCardInfoBuilder.formatBytes(totalSize),
            if (release != null && release.isNotEmpty) release,
          ].join('  ·  '),
          style: Theme.of(context).textTheme.bodySmall),
      if (widget.resourceHeader != null) widget.resourceHeader!,
      if (similar != null && similar.isNotEmpty)
        _detail(context, '相似作品', similar.map((item) => item.title).join(' · ')),
      LibraryEpisodeAuditSummary(series: series),
    ]);
  }

  Widget _detail(BuildContext context, String label, String value) {
    if (value.trim().isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: Theme.of(context).textTheme.labelLarge),
          const SizedBox(height: 4),
          SelectableText(value),
        ],
      ),
    );
  }

  Widget _resource(BuildContext context, MediaLibraryEpisode episode) {
    final local = episode.localItem;
    final path = local?.path ?? episode.remotePath ?? '';
    final size = episode.size ?? local?.size;
    final modifiedAt = episode.modifiedAt ?? local?.modified;
    final extension =
        p.extension(episode.name).replaceFirst('.', '').toUpperCase();
    final technicalBadges = const MediaTechnicalBadgeResolver().resolve(
      names: [
        episode.name,
        if (local != null) local.path,
        if (local != null) ...local.originalNames,
        if (episode.remotePath != null) episode.remotePath!,
      ],
      releaseTags: [episode.releaseTags],
      resolution: local?.resolution,
      videoWidth: local?.videoWidth,
      videoHeight: local?.videoHeight,
    );
    final details = <String>[
      if (episode.seasonNumber != null || episode.episodeNumber != null)
        _seasonEpisode(episode),
      if (extension.isNotEmpty) extension,
      if (size != null && size > 0)
        UnifiedMediaCardInfoBuilder.formatBytes(size),
      if (modifiedAt != null)
        UnifiedMediaCardInfoBuilder.formatDate(modifiedAt),
      if (_hasSubtitle(episode)) '有字幕',
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          episode.name,
          style: Theme.of(context).textTheme.titleSmall,
        ),
        if (technicalBadges.isNotEmpty) ...[
          const SizedBox(height: 5),
          MediaTechnicalBadgeRow(badges: technicalBadges),
        ],
        if (details.isNotEmpty) ...[
          const SizedBox(height: 4),
          Text(
            details.join(' · '),
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
        if (path.isNotEmpty) ...[
          const SizedBox(height: 6),
          SelectableText(path),
        ],
      ],
    );
  }

  String _mediaTypeLabel(MediaLibrarySeries series) {
    final result = const MediaClassificationResolver().resolve(series,
        state: widget.userState, mode: widget.classificationMode);
    if (result.categories.isNotEmpty) return result.categories.join(' · ');
    if (!result.needsConfirmation) return '未分类';
    return switch (series.mediaType) {
      TmdbMediaType.movie => '电影',
      TmdbMediaType.tv => '剧集',
      null => '未知',
    };
  }

  String _seasonEpisode(MediaLibraryEpisode episode) {
    final season = episode.displaySeasonNumber;
    final number = episode.displayEpisodeNumber;
    if (season != null && number != null) {
      return 'S${season.toString().padLeft(2, '0')}'
          'E${number.toString().padLeft(2, '0')}';
    }
    if (season == 0) return '特别篇';
    if (season != null) return '第 $season 季';
    return '第 $number 集';
  }

  bool _hasSubtitle(MediaLibraryEpisode episode) =>
      episode.subtitleRemotePaths.isNotEmpty ||
      episode.subtitleRemoteRefs.isNotEmpty ||
      episode.localItem?.subtitlePath?.isNotEmpty == true;
}

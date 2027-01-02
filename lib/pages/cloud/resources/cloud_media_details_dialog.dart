import 'dart:async';

import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:kanyingyin/features/history/application/playback_history_reader.dart';
import 'package:kanyingyin/features/library/application/media_category_runtime.dart';
import 'package:kanyingyin/features/library/application/media_library_user_state.dart';
import 'package:kanyingyin/features/library/application/media_watch_state.dart';
import 'package:kanyingyin/features/library/presentation/media_library_details_dialog.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/modules/cloud/cloud_media_index_item.dart';
import 'package:kanyingyin/modules/local/tmdb_image_metadata.dart';
import 'package:kanyingyin/platform/app_platform.dart';
import 'package:kanyingyin/services/tmdb/tmdb_episode_section.dart';
import 'package:kanyingyin/widgets/tmdb_image_picker_dialog.dart';

Future<void> showCloudMediaDetailsDialog({
  required BuildContext context,
  required CloudMediaIndexItem item,
  MediaLibrarySeries? series,
  MediaCategoryEpisodeAction? onPlayEpisode,
  bool playbackUnavailable = false,
  PlaybackHistoryReader? playbackHistory,
  Map<String, MediaWatchState> watchStates = const {},
  MediaLibraryUserState? userState,
  Future<void> Function(bool favorite)? onFavoriteChanged,
  TmdbEpisodeSection? episodeSection,
  String? displayName,
  AppPlatformCapabilities? capabilities,
  FutureOr<void> Function()? onPlay,
  Future<TmdbImageSet> Function(TmdbImageKind kind)? onLoadImages,
  Future<void> Function(TmdbImageKind kind, String filePath)? onSaveImage,
  Future<void> Function(TmdbImageKind kind)? onClearImage,
}) {
  return showMediaDetailsSurface(
    context: context,
    capabilities: capabilities,
    builder: (asSheet) => CloudMediaDetailsDialog(
      item: item,
      series: series,
      episodeSection: episodeSection,
      displayName: displayName,
      asSheet: asSheet,
      onPlay: onPlay,
      onPlayEpisode: onPlayEpisode,
      playbackUnavailable: playbackUnavailable,
      playbackHistory: playbackHistory,
      watchStates: watchStates,
      userState: userState,
      onFavoriteChanged: onFavoriteChanged,
      onLoadImages: onLoadImages,
      onSaveImage: onSaveImage,
      onClearImage: onClearImage,
    ),
  );
}

class CloudMediaDetailsDialog extends StatefulWidget {
  const CloudMediaDetailsDialog({
    super.key,
    required this.item,
    this.series,
    this.onPlayEpisode,
    this.playbackUnavailable = false,
    this.playbackHistory,
    this.watchStates = const {},
    this.userState,
    this.onFavoriteChanged,
    this.episodeSection,
    this.displayName,
    this.asSheet = false,
    this.onPlay,
    this.onLoadImages,
    this.onSaveImage,
    this.onClearImage,
  });

  final CloudMediaIndexItem item;
  final MediaLibrarySeries? series;
  final MediaCategoryEpisodeAction? onPlayEpisode;
  final bool playbackUnavailable;
  final PlaybackHistoryReader? playbackHistory;
  final Map<String, MediaWatchState> watchStates;
  final MediaLibraryUserState? userState;
  final Future<void> Function(bool favorite)? onFavoriteChanged;
  final TmdbEpisodeSection? episodeSection;
  final String? displayName;
  final bool asSheet;
  final FutureOr<void> Function()? onPlay;
  final Future<TmdbImageSet> Function(TmdbImageKind kind)? onLoadImages;
  final Future<void> Function(TmdbImageKind kind, String filePath)? onSaveImage;
  final Future<void> Function(TmdbImageKind kind)? onClearImage;

  @override
  State<CloudMediaDetailsDialog> createState() =>
      _CloudMediaDetailsDialogState();
}

class _CloudMediaDetailsDialogState extends State<CloudMediaDetailsDialog> {
  final Map<TmdbImageKind, String?> _selectedPaths = <TmdbImageKind, String?>{};

  CloudMediaIndexItem get item => widget.item;
  bool get asSheet => widget.asSheet;
  FutureOr<void> Function()? get onPlay => widget.onPlay;
  Future<TmdbImageSet> Function(TmdbImageKind kind)? get onLoadImages =>
      widget.onLoadImages;
  Future<void> Function(TmdbImageKind kind, String filePath)? get onSaveImage =>
      widget.onSaveImage;
  Future<void> Function(TmdbImageKind kind)? get onClearImage =>
      widget.onClearImage;

  bool _saving = false;
  String? _imageMessage;

  MediaLibrarySeries _singleFile() {
    final id = item.remoteId.isEmpty ? item.remotePath : item.remoteId;
    return MediaLibrarySeries(
      key: item.workKey ?? '${item.sourceId}|$id',
      seriesKey: item.workKey ?? id,
      title: item.seriesName,
      sourceKind: MediaSourceKind.cloud,
      sourceId: item.sourceId,
      sourceName: '网盘',
      isAvailable: true,
      tmdbOverview: item.tmdbOverview,
      tmdbRating: item.tmdbRating,
      genres: item.tmdbGenres,
      mediaType: switch (item.mediaType) {
        CloudMediaType.movie => TmdbMediaType.movie,
        CloudMediaType.unknown => null,
        _ => TmdbMediaType.tv,
      },
      episodes: [
        MediaLibraryEpisode.cloud(
          stableId: id,
          name: item.remoteName,
          sourceId: item.sourceId,
          sourceName: '网盘',
          isAvailable: true,
          remoteId: id,
          remotePath: item.remotePath,
          seasonNumber: item.seasonNumber,
          episodeNumber: item.episodeNumber,
          episodeSection: widget.episodeSection,
          releaseTags: item.releaseTags,
          size: item.size,
          modifiedAt: item.modifiedAt,
          subtitleRemoteRefs: item.subtitleRefs,
        )
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final series = widget.series ?? _singleFile();
    final displayName = widget.displayName ?? item.displayName;
    final release = _releaseSummary(item);
    final remoteName = series.episodes.firstOrNull?.name;
    return MediaLibraryDetailsDialog(
      dialogKey: const ValueKey<String>('cloud-media-details-dialog'),
      series: series,
      asSheet: asSheet,
      onPlay: onPlay,
      onPlayEpisode: widget.onPlayEpisode,
      playbackUnavailable: widget.playbackUnavailable,
      playbackHistory: widget.playbackHistory,
      watchStates: widget.watchStates,
      userState: widget.userState,
      onFavoriteChanged: widget.onFavoriteChanged,
      backdrop: _selectedPaths.containsKey(TmdbImageKind.backdrop)
          ? _selectedPaths[TmdbImageKind.backdrop] ??
              series.tmdbMetadata?.backdropUrl ??
              ''
          : series.tmdbMetadata?.imageOverride.backdrop ?? item.tmdbBackdropUrl,
      stillOverride: (episode) {
        if (!_selectedPaths.containsKey(TmdbImageKind.still) ||
            episode.seasonNumber != item.seasonNumber ||
            episode.episodeNumber != item.episodeNumber) {
          return null;
        }
        // 空字符串表示用户刚恢复默认，不再使用打开对话框时的旧覆盖图。
        return _selectedPaths[TmdbImageKind.still] ?? '';
      },
      resourceHeader: Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (displayName != remoteName) _detail(context, '虚拟名称', displayName),
          if (item.remoteName != remoteName && item.remoteName != displayName)
            _detail(context, '网盘原名', item.remoteName),
          if (item.seasonNumber != null || item.episodeNumber != null)
            _detail(context, '季集信息', _seasonEpisode(item)),
          if (release.isNotEmpty) _detail(context, '发布规格', release),
        ]),
      ),
      imageActions: onLoadImages == null || onSaveImage == null
          ? null
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(displayName,
                    style: Theme.of(context).textTheme.titleSmall),
                const SizedBox(height: 12),
                Wrap(spacing: 8, runSpacing: 8, children: [
                  _imageButton(context, TmdbImageKind.poster,
                      item.seasonNumber == null ? '更换海报' : '更换本季海报'),
                  _imageButton(context, TmdbImageKind.backdrop, '更换背景图'),
                  if (item.seasonNumber != null && item.episodeNumber != null)
                    _imageButton(context, TmdbImageKind.still, '更换本集剧照'),
                  if (onClearImage != null)
                    _clearButton(context, TmdbImageKind.poster, '恢复海报默认'),
                  if (onClearImage != null)
                    _clearButton(context, TmdbImageKind.backdrop, '恢复背景默认'),
                  if (onClearImage != null &&
                      item.seasonNumber != null &&
                      item.episodeNumber != null)
                    _clearButton(context, TmdbImageKind.still, '恢复剧照默认'),
                ]),
                if (_imageMessage != null)
                  Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Text(_imageMessage!)),
              ],
            ),
    );
  }

  Future<void> _updateImage(Future<void> Function() action) async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _imageMessage = null;
    });
    try {
      await action();
    } on Object {
      if (mounted) setState(() => _imageMessage = '图片更新失败，请检查来源后重试');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _imageButton(
    BuildContext context,
    TmdbImageKind kind,
    String label,
  ) {
    return OutlinedButton(
      onPressed: _saving
          ? null
          : () => _updateImage(() => _pickImage(context, kind, label)),
      child: Text(label),
    );
  }

  Widget _clearButton(
    BuildContext context,
    TmdbImageKind kind,
    String label,
  ) {
    return TextButton(
      onPressed: _saving || onClearImage == null
          ? null
          : () => _updateImage(() => _clearImage(kind)),
      child: Text(label),
    );
  }

  Future<void> _clearImage(TmdbImageKind kind) async {
    final clear = onClearImage;
    if (clear == null) return;
    await clear(kind);
    if (!mounted) return;
    setState(() {
      _selectedPaths[kind] = null;
      _imageMessage = '已恢复默认图片';
    });
  }

  Future<void> _pickImage(
    BuildContext context,
    TmdbImageKind kind,
    String title,
  ) async {
    final load = onLoadImages;
    final save = onSaveImage;
    if (load == null || save == null) return;
    final candidate = await TmdbImagePickerDialog.show(
      context: context,
      title: title,
      kind: kind,
      images: () => load(kind),
      currentPath: _currentPath(kind),
    );
    if (candidate == null || !context.mounted) return;
    await save(kind, candidate.filePath);
    if (!mounted) return;
    setState(
      () {
        _selectedPaths[kind] = normalizeTmdbImagePath(candidate.filePath);
        _imageMessage = '图片已更新';
      },
    );
  }

  String? _currentPath(TmdbImageKind kind) {
    if (_selectedPaths.containsKey(kind)) return _selectedPaths[kind];
    return normalizeTmdbImagePath(
      switch (kind) {
        TmdbImageKind.backdrop => item.tmdbBackdropUrl,
        TmdbImageKind.still => widget.series?.tmdbMetadata?.imageOverride
                .episodeStills['${item.seasonNumber}:${item.episodeNumber}'] ??
            widget.episodeSection?.byEpisode[item.episodeNumber]?.episode
                .stillUrl,
        TmdbImageKind.poster => item.tmdbPosterUrl,
      },
    );
  }

  Widget _detail(BuildContext context, String label, String value) {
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

  String _seasonEpisode(CloudMediaIndexItem item) {
    final season = item.seasonNumber;
    final episode = item.episodeNumber;
    if (season != null && episode != null) {
      final standard = 'S${season.toString().padLeft(2, '0')}'
          'E${episode.toString().padLeft(2, '0')}';
      final section = widget.episodeSection;
      final ordinal = section?.byEpisode[episode]?.ordinal;
      if (section?.seasonNumber != season ||
          ordinal == null ||
          (section?.seasonHint == season && ordinal == episode)) {
        return standard;
      }
      return '第 ${section!.seasonHint} 季第 $ordinal 集（TMDB $standard）';
    }
    if (season != null) return '第 $season 季';
    return '第 $episode 集';
  }

  String _releaseSummary(CloudMediaIndexItem item) {
    final tags = item.releaseTags;
    return <String?>[
      tags.resolution,
      tags.source,
      tags.codec,
      ...tags.dynamicRange,
      ...tags.audio,
      tags.releaseGroup,
    ].whereType<String>().where((value) => value.trim().isNotEmpty).join(' · ');
  }
}

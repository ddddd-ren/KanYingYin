import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:kanyingyin/features/library/application/media_category_runtime.dart'
    show MediaLibraryEpisode, MediaLibrarySeries;
import 'package:kanyingyin/features/library/application/media_watch_state.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/theme/desktop_controls.dart';
import 'package:kanyingyin/utils/constants.dart';
import 'package:kanyingyin/widgets/tmdb_network_image.dart';

String detailsTime(Duration time) {
  String two(int value) => value.toString().padLeft(2, '0');
  return [
    if (time.inHours > 0) '${time.inHours}',
    two(time.inMinutes.remainder(60)),
    two(time.inSeconds.remainder(60)),
  ].join(':');
}

String detailsSeason(int? number) => switch (number) {
      null => '未识别季度',
      0 => '特别篇',
      _ => '第 $number 季',
    };

String? _imageUrl(String? path, String size) {
  final value = path?.trim() ?? '';
  if (value.isEmpty) return null;
  if (value.startsWith('https://') || value.startsWith('http://')) return value;
  if (!value.startsWith('/') || value.startsWith('//')) return null;
  return 'https://image.tmdb.org/t/p/$size$value';
}

class MediaDetailsHeader extends StatelessWidget {
  const MediaDetailsHeader({
    super.key,
    required this.series,
    required this.type,
    required this.backdrop,
    required this.playLabel,
    required this.onPlay,
    required this.resumeText,
    required this.favorite,
    required this.onFavorite,
    required this.saving,
    required this.error,
  });

  final MediaLibrarySeries series;
  final String type;
  final String? backdrop;
  final String playLabel;
  final VoidCallback? onPlay;
  final String? resumeText;
  final bool favorite;
  final VoidCallback? onFavorite;
  final bool saving;
  final String? error;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final art = _imageUrl(backdrop, 'w1280');
    final base = colors.surfaceContainerLow;
    final metadata = series.tmdbMetadata;
    final overview = (series.tmdbOverview ?? metadata?.overview ?? '').trim();
    final rating = series.tmdbRating ?? metadata?.rating;
    final date = series.tmdbReleaseDate ?? metadata?.releaseDate;
    final year = int.tryParse(date?.split('-').first ?? '');
    final genres = series.genres.isEmpty ? metadata?.genres : series.genres;
    final compact = MediaQuery.sizeOf(context).width < 640;
    final padding = compact ? 16.0 : 28.0;
    return ColoredBox(
      color: base,
      child: Stack(
        children: [
          if (art != null)
            Positioned.fill(
              child: ExcludeSemantics(
                child: TmdbNetworkImage(
                  url: art,
                  fit: BoxFit.cover,
                  alignment: const Alignment(.55, -.18),
                  cacheWidth: 1280,
                  errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                ),
              ),
            ),
          if (art != null)
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [
                      base,
                      base.withValues(alpha: compact ? .92 : .88),
                      base.withValues(alpha: compact ? .76 : .12),
                    ],
                    stops: const [0, .46, 1],
                  ),
                ),
              ),
            ),
          Padding(
            padding: EdgeInsets.fromLTRB(padding, 12, padding, padding),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '媒体详情',
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: colors.onSurfaceVariant,
                          letterSpacing: 1,
                        ),
                      ),
                    ),
                    if (onPlay == null)
                      FilledButton(
                        onPressed: () => Navigator.of(context).pop(),
                        child: const Text('关闭'),
                      )
                    else
                      TextButton.icon(
                        style: DesktopControls.buttonStyle(context).copyWith(
                          backgroundColor: WidgetStatePropertyAll(
                            base.withValues(alpha: .90),
                          ),
                        ),
                        onPressed: () => Navigator.of(context).pop(),
                        icon: const Icon(Icons.close_rounded, size: 18),
                        label: const Text('关闭'),
                      ),
                  ],
                ),
                LayoutBuilder(builder: (context, constraints) {
                  final narrow = constraints.maxWidth < 560;
                  return SizedBox(
                    width: !narrow && art != null
                        ? constraints.maxWidth * .62
                        : constraints.maxWidth,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Tooltip(
                          message: series.title,
                          child: Text(
                            series.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.headlineLarge?.copyWith(
                              fontSize: narrow ? 26 : 36,
                              height: 1.18,
                              fontWeight: FontWeight.w700,
                              color: colors.onSurface,
                            ),
                          ),
                        ),
                        const SizedBox(height: 10),
                        DefaultTextStyle.merge(
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                          child: Wrap(
                            spacing: 14,
                            runSpacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              if (year != null) Text('$year'),
                              Text(type),
                              if (genres != null && genres.isNotEmpty)
                                Text(genres.take(3).join(' · ')),
                              if (rating != null &&
                                  rating.isFinite &&
                                  rating > 0)
                                Text.rich(TextSpan(children: [
                                  TextSpan(
                                    text: '★ ',
                                    style: TextStyle(
                                      color: theme.brightness == Brightness.dark
                                          ? const Color(0xffffcc65)
                                          : const Color(0xff996000),
                                    ),
                                  ),
                                  TextSpan(text: rating.toStringAsFixed(1)),
                                ])),
                              Text(series.sourceName),
                            ],
                          ),
                        ),
                        if (overview.isNotEmpty) ...[
                          const SizedBox(height: 14),
                          Tooltip(
                            message: overview,
                            child: Text(
                              overview,
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                  height: 1.55, color: colors.onSurface),
                            ),
                          ),
                        ],
                      ],
                    ),
                  );
                }),
                if (onPlay != null || onFavorite != null || saving) ...[
                  const SizedBox(height: 18),
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (onPlay != null)
                        FilledButton(
                          key: const ValueKey('media-details-play'),
                          style: DesktopControls.buttonStyle(
                            context,
                            primary: true,
                            height: 44,
                          ),
                          onPressed: onPlay,
                          child: Row(mainAxisSize: MainAxisSize.min, children: [
                            Icon(
                              playLabel.startsWith('选')
                                  ? Icons.view_list_outlined
                                  : Icons.play_arrow_rounded,
                              size: 22,
                            ),
                            const SizedBox(width: 6),
                            Flexible(child: Text(playLabel)),
                          ]),
                        ),
                      if (onFavorite != null || saving)
                        SizedBox(
                          width:
                              76 + MediaQuery.textScalerOf(context).scale(46),
                          child: TextButton.icon(
                            style: DesktopControls.buttonStyle(context,
                                height: 44),
                            onPressed: onFavorite,
                            icon: AnimatedSwitcher(
                              duration:
                                  AppMotion.duration(context, AppMotion.change),
                              child: saving
                                  ? const SizedBox.square(
                                      key: ValueKey('saving'),
                                      dimension: 18,
                                      child: CircularProgressIndicator(
                                          strokeWidth: 2),
                                    )
                                  : Icon(
                                      favorite
                                          ? Icons.favorite_rounded
                                          : Icons.favorite_border_rounded,
                                      key: ValueKey(favorite),
                                      size: 18,
                                      color: favorite ? colors.primary : null,
                                    ),
                            ),
                            label: Text(favorite ? '已收藏' : '收藏'),
                          ),
                        ),
                    ],
                  ),
                ],
                if (resumeText != null || !series.isAvailable || error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Text(
                      error ??
                          (!series.isAvailable
                              ? '来源暂不可用，请恢复来源后刷新'
                              : resumeText!),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: error == null
                            ? colors.onSurfaceVariant
                            : colors.error,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class MediaDetailsEpisodeTile extends StatelessWidget {
  const MediaDetailsEpisodeTile({
    super.key,
    required this.episode,
    required this.metadata,
    required this.state,
    required this.current,
    required this.onPlay,
    this.stillOverride,
  });

  final MediaLibraryEpisode episode;
  final TmdbMetadata? metadata;
  final MediaWatchState? state;
  final bool current;
  final VoidCallback? onPlay;
  final String? stillOverride;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final number = episode.displayEpisodeNumber;
    final season = episode.seasonNumber;
    final standard = episode.episodeNumber;
    final meta = metadata ?? episode.localItem?.tmdb;
    final info = episode.episodeSection?.byEpisode[standard]?.episode ??
        meta?.seasons
            .where((item) => item.seasonNumber == season)
            .firstOrNull
            ?.episodes
            .where((item) => item.episodeNumber == standard)
            .firstOrNull;
    final overridden =
        stillOverride ?? meta?.imageOverride.episodeStills['$season:$standard'];
    final still = _imageUrl(
        overridden == null || overridden.isEmpty ? info?.stillUrl : overridden,
        'w300');
    final name = info?.name.trim() ?? '';
    final title = name.isEmpty ? episode.name : name;
    final played = state?.watched == true;
    final started = !played && (state?.progress ?? 0) > 0;
    final duration = state?.duration ?? Duration(minutes: info?.runtime ?? 0);
    final color = current ? colors.primary : colors.onSurface;
    final subtitle = [
      if (!episode.isAvailable) '暂不可用',
      if (episode.sharedFromVersionLabel != null)
        '共享自${episode.sharedFromVersionLabel}',
      if (played) '已看完',
      if (started) '已看 ${detailsTime(state!.position)}',
      if (duration > Duration.zero) detailsTime(duration),
    ].join('  ·  ');
    return Material(
      color:
          current ? colors.primary.withValues(alpha: .11) : Colors.transparent,
      borderRadius: BorderRadius.circular(8),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onPlay,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
          child: LayoutBuilder(builder: (context, constraints) {
            return Row(children: [
              if (still != null && constraints.maxWidth >= 480) ...[
                ClipRRect(
                  borderRadius: BorderRadius.circular(5),
                  child: TmdbNetworkImage(
                    url: still,
                    width: 116,
                    height: 64,
                    fit: BoxFit.cover,
                    cacheWidth: 300,
                    errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                  ),
                ),
                const SizedBox(width: 14),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Tooltip(
                      message: episode.name,
                      child: Text(
                        number == null ? title : '第 $number 集　$title',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(
                          color: color,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (subtitle.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        subtitle,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: current
                              ? colors.primary
                              : colors.onSurfaceVariant,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                    if (started) ...[
                      const SizedBox(height: 8),
                      LinearProgressIndicator(
                        value: state!.progress,
                        semanticsLabel: '观看进度',
                        minHeight: 3,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ],
                  ],
                ),
              ),
              if (onPlay != null) ...[
                const SizedBox(width: 8),
                Icon(Icons.play_arrow_rounded, size: 24, color: color),
              ],
            ]);
          }),
        ),
      ),
    );
  }
}

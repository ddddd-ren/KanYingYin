import 'dart:math' as math;

import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:kanyingyin/bean/widget/glass_surface.dart';
import 'package:kanyingyin/utils/constants.dart';
import 'package:kanyingyin/widgets/poster_cover.dart';
import 'package:kanyingyin/features/library/application/media_poster_summary.dart';
import 'package:kanyingyin/features/library/application/media_technical_badges.dart';
import 'package:kanyingyin/features/tv/presentation/tv_focus_surface.dart';
import 'package:kanyingyin/platform/app_platform.dart';
import 'package:kanyingyin/platform/app_platform_io.dart';

enum ImmersiveMediaCardOverlayMode { hover, always }

enum ImmersiveMediaCardDisplayMode { poster, compact, history }

class ImmersiveMediaCardBadge {
  const ImmersiveMediaCardBadge({
    required this.icon,
    required this.label,
    this.tooltip,
    this.loading = false,
    this.key,
    this.onTap,
  });

  final IconData icon;
  final String label;
  final String? tooltip;
  final bool loading;
  final Key? key;
  final VoidCallback? onTap;
}

class ImmersiveMediaCard extends StatefulWidget {
  const ImmersiveMediaCard({
    super.key,
    required this.cover,
    required this.title,
    required this.overlayMode,
    this.displayMode = ImmersiveMediaCardDisplayMode.poster,
    this.capabilities,
    this.subtitle = '',
    this.details = '',
    this.posterSummary,
    this.badges = const <ImmersiveMediaCardBadge>[],
    this.technicalBadges = const <MediaTechnicalBadge>[],
    this.trailing,
    this.loading = false,
    this.onTap,
    this.onLongPress,
    this.onSecondaryTap,
    this.watchProgress,
  });

  final Widget cover;
  final String title;
  final String subtitle;
  final String details;
  final MediaPosterSummary? posterSummary;
  final List<ImmersiveMediaCardBadge> badges;
  final List<MediaTechnicalBadge> technicalBadges;
  final Widget? trailing;
  final bool loading;
  final ImmersiveMediaCardOverlayMode overlayMode;
  final ImmersiveMediaCardDisplayMode displayMode;
  final AppPlatformCapabilities? capabilities;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final VoidCallback? onSecondaryTap;
  final double? watchProgress;

  @override
  State<ImmersiveMediaCard> createState() => _ImmersiveMediaCardState();
}

class _ImmersiveMediaCardState extends State<ImmersiveMediaCard> {
  bool _hovered = false;
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    if (widget.displayMode != ImmersiveMediaCardDisplayMode.poster) {
      return _buildCompactCard(context);
    }
    final colors = Theme.of(context).colorScheme;
    final platform = widget.capabilities ?? detectAppPlatform();
    final mobileAndroid = platform.isAndroid && !platform.isAndroidTv;
    final overlayVisible = !mobileAndroid &&
        (widget.overlayMode == ImmersiveMediaCardOverlayMode.always ||
            _hovered ||
            _focused);
    final progress = widget.watchProgress?.clamp(0.0, 1.0).toDouble();
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final moveDuration =
        AppMotion.duration(context, const Duration(milliseconds: 200));
    return MouseRegion(
      onEnter: mobileAndroid ? null : (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: TvFocusSurface(
        enabled: widget.onTap != null && !widget.loading,
        onPressed: widget.onTap,
        reserveFocusSpace: false,
        onFocusChange: (focused) {
          if (mounted) setState(() => _focused = focused);
        },
        child: AnimatedContainer(
          duration: moveDuration,
          curve: Curves.easeOut,
          transform: Matrix4.translationValues(
              0, _hovered && !reduceMotion ? -4 : 0, 0),
          child: Focus(
            canRequestFocus: false,
            child: Material(
              key: const ValueKey('poster-surface'),
              color: Colors.transparent,
              borderRadius: BorderRadius.circular(12),
              clipBehavior: Clip.antiAlias,
              elevation: _hovered ? 8 : 0,
              shadowColor: colors.shadow.withValues(alpha: 0.3),
              child: InkWell(
                onTap: widget.onTap,
                onLongPress: widget.onLongPress,
                onSecondaryTap: widget.onSecondaryTap,
                canRequestFocus: false,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    PosterFallbackTitle(
                        title: widget.title, child: widget.cover),
                    AnimatedOpacity(
                      key: const ValueKey('poster-overlay'),
                      opacity: overlayVisible ? 1 : 0,
                      duration: AppMotion.duration(context, AppMotion.menu),
                      curve: Curves.easeOut,
                      child: IgnorePointer(
                        ignoring: !overlayVisible,
                        child: ExcludeFocus(
                          excluding: !overlayVisible,
                          child: _buildOverlay(
                              context, overlayVisible, moveDuration, progress),
                        ),
                      ),
                    ),
                    if (_hovered)
                      IgnorePointer(
                        child: ColoredBox(
                          color: Colors.white.withValues(alpha: 0.04),
                        ),
                      ),
                    if (widget.loading)
                      IgnorePointer(
                        child: ColoredBox(
                          color: colors.scrim.withValues(alpha: 0.34),
                          child:
                              const Center(child: CircularProgressIndicator()),
                        ),
                      ),
                    if (widget.trailing != null)
                      Positioned(top: 4, right: 4, child: widget.trailing!),
                    if (progress != null && progress > 0)
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: IgnorePointer(
                          child: LinearProgressIndicator(
                            semanticsLabel: '观看进度',
                            value: progress,
                            minHeight: 4,
                            color: colors.primary,
                            backgroundColor: Colors.black54,
                            trackGap: 0,
                            stopIndicatorRadius: 0,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCompactCard(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final posterSize =
        widget.displayMode == ImmersiveMediaCardDisplayMode.history
            ? const Size(72, 108)
            : const Size(64, 88);
    final progress = widget.watchProgress?.clamp(0, 1).toDouble();
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: TvFocusSurface(
        enabled: widget.onTap != null && !widget.loading,
        onPressed: widget.onTap,
        reserveFocusSpace: false,
        onFocusChange: (focused) {
          if (mounted) setState(() => _focused = focused);
        },
        focusedScale: 1,
        child: AnimatedContainer(
          duration: AppMotion.duration(context, AppMotion.hover),
          color: _hovered || _focused
              ? colors.surfaceContainerHigh
              : colors.surfaceContainerLow,
          child: Focus(
            canRequestFocus: false,
            child: Material(
              color: Colors.transparent,
              borderRadius: BorderRadius.circular(12),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: widget.onTap,
                onLongPress: widget.onLongPress,
                onSecondaryTap: widget.onSecondaryTap,
                canRequestFocus: false,
                child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: Row(
                    children: [
                      SizedBox(
                        width: posterSize.width,
                        height: posterSize.height,
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              widget.cover,
                              if (progress case final value? when value > 0)
                                Align(
                                  alignment: Alignment.bottomCenter,
                                  child: LinearProgressIndicator(
                                    value: value,
                                    minHeight: 3,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              widget.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            if (widget.subtitle.isNotEmpty) ...[
                              const SizedBox(height: 4),
                              Text(
                                widget.subtitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: textTheme.bodySmall?.copyWith(
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                            ],
                            if (widget.details.isNotEmpty) ...[
                              const SizedBox(height: 4),
                              Text(
                                widget.details,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: textTheme.bodySmall?.copyWith(
                                  color: colors.outline,
                                ),
                              ),
                            ],
                            if (widget.badges.isNotEmpty) ...[
                              const SizedBox(height: 6),
                              Wrap(
                                spacing: 4,
                                runSpacing: 4,
                                children: widget.badges
                                    .take(widget.displayMode ==
                                            ImmersiveMediaCardDisplayMode
                                                .history
                                        ? 2
                                        : widget.badges.length)
                                    .map(
                                      (badge) => _buildCompactBadge(
                                        context,
                                        badge,
                                      ),
                                    )
                                    .toList(growable: false),
                              ),
                            ],
                          ],
                        ),
                      ),
                      if (widget.trailing != null) ...[
                        const SizedBox(width: 4),
                        widget.trailing!,
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCompactBadge(
    BuildContext context,
    ImmersiveMediaCardBadge badge,
  ) {
    return InputChip(
      key: badge.key,
      tooltip: badge.tooltip,
      avatar: badge.loading
          ? const SizedBox(
              width: 12,
              height: 12,
              child: CircularProgressIndicator(strokeWidth: 1.8),
            )
          : Icon(badge.icon, size: 14),
      label: Text(badge.label),
      labelStyle: Theme.of(context).textTheme.labelSmall,
      visualDensity: VisualDensity.compact,
      onPressed: badge.onTap,
    );
  }

  Widget _buildOverlay(
      BuildContext context, bool visible, Duration duration, double? progress) {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    return Stack(
      fit: StackFit.expand,
      children: [
        DecoratedBox(
          key: const ValueKey('poster-gradient'),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Colors.transparent,
                Colors.black.withValues(alpha: 0.3),
                Colors.black.withValues(alpha: 0.88),
              ],
              stops: const [0, 0.38, 1],
            ),
          ),
        ),
        Align(
          alignment: Alignment.bottomCenter,
          child: TweenAnimationBuilder<double>(
            tween: Tween(end: visible ? 1.0 : 0.0),
            duration: duration,
            curve: Curves.easeOut,
            builder: (context, value, child) => FractionalTranslation(
              translation: Offset(0, reduceMotion ? 0 : 0.08 * (1 - value)),
              child: Stack(
                key: const ValueKey('poster-information'),
                // 隐藏后卸下模糊滤镜，淡出时保持背景连续。
                children: [
                  if (visible || value > 0)
                    Positioned.fill(
                      child: GlassSurface(
                        borderRadius: BorderRadius.circular(10),
                        blurSigma: 12,
                        color: Colors.black.withValues(alpha: 0.32),
                        border: Border.all(
                            color: Colors.white.withValues(alpha: 0.18)),
                        child: const SizedBox.expand(),
                      ),
                    ),
                  child!,
                ],
              ),
            ),
            child: LayoutBuilder(
                builder: (context, constraints) =>
                    _buildInformation(context, constraints, progress)),
          ),
        ),
      ],
    );
  }

  Widget _buildInformation(
      BuildContext context, BoxConstraints constraints, double? progress) {
    final text = Theme.of(context).textTheme;
    final titleStyle = text.titleLarge!.copyWith(
      color: Colors.white,
      fontWeight: FontWeight.w600,
      height: 1.2,
      fontSize: 16,
      shadows: const [Shadow(color: Colors.black54, blurRadius: 4)],
    );
    final subtitleStyle = text.labelMedium!.copyWith(
      color: Colors.white.withValues(alpha: 0.9),
      fontWeight: FontWeight.w600,
    );
    final detailsStyle = text.labelSmall!.copyWith(
      color: Colors.white.withValues(alpha: 0.78),
      height: 1.3,
    );
    final badgeStyle = text.labelSmall!
        .copyWith(color: Colors.white, fontWeight: FontWeight.w500);
    final technicalStyle = MediaTechnicalBadgeRow.posterStyle(context);
    final subtitle = widget.subtitle.isNotEmpty
        ? widget.subtitle
        : widget.posterSummary?.description ?? '';
    final limit = constraints.maxHeight / 2;
    final width = math.max(0.0, constraints.maxWidth - 24);
    final scaler = MediaQuery.textScalerOf(context);
    final direction = Directionality.of(context);
    Size measure(String value, TextStyle style, {int lines = 1}) {
      final painter = TextPainter(
        text: TextSpan(text: value, style: style),
        textDirection: direction,
        textScaler: scaler,
        maxLines: lines,
      )..layout(maxWidth: lines == 1 ? double.infinity : width);
      final size = painter.size;
      painter.dispose();
      return size;
    }

    // 按原版标签的内边距和间距分行，只展示能完整容纳的行。
    List<int> rowEnds(
        Iterable<String> labels, TextStyle style, double padding, double gap) {
      final ends = <int>[];
      var used = 0.0;
      var count = 0;
      for (final label in labels) {
        final size = measure(label, style).width.ceilToDouble() + padding;
        if (used > 0 && used + size > width) {
          ends.add(count);
          used = 0;
        }
        used += size + gap;
        count++;
      }
      if (count > 0) ends.add(count);
      return ends;
    }

    final titleSize = measure(widget.title, titleStyle);
    final titleHeight = titleSize.height;
    final twoTitleLines =
        titleSize.width > width || widget.title.contains('\n');
    final subtitleHeight =
        subtitle.isEmpty ? 0.0 : measure(subtitle, subtitleStyle).height;
    final detailsHeight = widget.details.isEmpty
        ? 0.0
        : measure(widget.details, detailsStyle).height;
    final twoDetailLines = detailsHeight > 0 &&
        measure(widget.details, detailsStyle, lines: 2).height > detailsHeight;
    final badgeHeight = math.max(13.0, measure('字', badgeStyle).height) + 8;
    final technicalHeight = measure('4K', technicalStyle).height + 8;
    final technicalEnds = rowEnds(
        widget.technicalBadges.map((b) => b.label), technicalStyle, 14, 5);
    bool important(ImmersiveMediaCardBadge b) =>
        b.onTap != null ||
        b.loading ||
        b.icon == Icons.cloud_off_outlined ||
        (b.icon == Icons.image_search_outlined &&
            b.label != '已刮削' &&
            b.label != '已匹配');
    final badges = widget.badges;
    final badgeEnds = rowEnds(badges.map((b) => b.label), badgeStyle, 33, 6);
    final fullHeight = 22 +
        titleHeight * (twoTitleLines ? 2 : 1) +
        (subtitle.isEmpty ? 0 : 6 + subtitleHeight) +
        (detailsHeight == 0
            ? 0
            : 4 + detailsHeight * (twoDetailLines ? 2 : 1)) +
        (technicalEnds.isEmpty
            ? 0
            : 3 + technicalEnds.length * (technicalHeight + 5)) +
        (badgeEnds.isEmpty ? 0 : 2 + badgeEnds.length * (badgeHeight + 6));
    final compact = fullHeight > limit;
    final padding = compact
        ? const EdgeInsets.fromLTRB(12, 6, 12, 8)
        : const EdgeInsets.fromLTRB(12, 10, 12, 12);
    final subtitleGap = compact ? 3.0 : 6.0;
    final detailGap = compact ? 3.0 : 4.0;
    final badgeGap = compact ? 4.0 : 8.0;
    var space = limit - padding.vertical;
    bool reserve(double height) {
      if (space < height) return false;
      space -= height;
      return true;
    }

    // 先给确认操作、片名和集数留位，再按整行补回资料和两组标签。
    final priority = badges.where(important);
    var statusRows =
        priority.isNotEmpty && reserve(badgeHeight + badgeGap) ? 1 : 0;
    final showTitle = reserve(titleHeight);
    final showSubtitle =
        subtitle.isNotEmpty && reserve(subtitleHeight + subtitleGap);
    final titleLines = twoTitleLines && reserve(titleHeight) ? 2 : 1;
    if (statusRows == 0 &&
        badges.isNotEmpty &&
        reserve(badgeHeight + badgeGap)) {
      statusRows++;
    }
    var techRows =
        technicalEnds.isNotEmpty && reserve(technicalHeight + badgeGap) ? 1 : 0;
    var detailLines =
        detailsHeight > 0 && reserve(detailsHeight + detailGap) ? 1 : 0;
    if (detailLines > 0 && twoDetailLines && reserve(detailsHeight)) {
      detailLines++;
    }
    while (statusRows > 0 &&
        statusRows < badgeEnds.length &&
        reserve(badgeHeight + 6)) {
      statusRows++;
    }
    while (techRows > 0 &&
        techRows < technicalEnds.length &&
        reserve(technicalHeight + 5)) {
      techRows++;
    }
    var shownBadges = statusRows == 0
        ? <ImmersiveMediaCardBadge>[]
        : badges.take(badgeEnds[statusRows - 1]);
    if (statusRows > 0 && !shownBadges.toSet().containsAll(priority)) {
      final ordered = [...priority, ...badges.where((b) => !important(b))];
      final ends = rowEnds(ordered.map((b) => b.label), badgeStyle, 33, 6);
      shownBadges = ordered.take(ends[math.min(statusRows, ends.length) - 1]);
    }
    final watched = progress != null && progress > 0
        ? '已看 ${(progress * 100).round()}%'
        : '';
    final showWatched = watched.isNotEmpty &&
        titleSize.width + 8 + measure(watched, subtitleStyle).width <= width;
    // 片名刚好能放下一行时，把完整季号留在下一行，避免单独换行一个“季”字。
    var titleWidth = width;
    if (titleLines == 2) {
      final season = RegExp(r'\s+第\s*\d+\s*季$').firstMatch(widget.title);
      if (season != null && season.start > 0) {
        final name = widget.title.substring(0, season.start);
        final nameWidth = measure(name, titleStyle).width.ceilToDouble();
        final seasonWidth = measure(season[0]!.trim(), titleStyle).width;
        if (nameWidth >= seasonWidth && nameWidth < width) {
          titleWidth = nameWidth;
        }
      }
    }
    final title = Text(widget.title,
        maxLines: titleLines,
        overflow: TextOverflow.ellipsis,
        style: titleStyle);
    return ConstrainedBox(
      constraints:
          BoxConstraints(maxHeight: limit, minWidth: constraints.maxWidth),
      child: Padding(
        padding: padding,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (showTitle || statusRows == 0)
              Flexible(
                child: showWatched
                    ? Row(spacing: 8, children: [
                        Expanded(child: title),
                        Text(watched, style: subtitleStyle),
                      ])
                    : SizedBox(width: titleWidth, child: title),
              ),
            if (showSubtitle) ...[
              SizedBox(height: subtitleGap),
              Text(subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: subtitleStyle),
            ],
            if (detailLines > 0) ...[
              SizedBox(height: detailGap),
              Text(widget.details,
                  maxLines: detailLines,
                  overflow: TextOverflow.ellipsis,
                  style: detailsStyle),
            ],
            if (techRows > 0) ...[
              SizedBox(height: badgeGap),
              IgnorePointer(
                  child: MediaTechnicalBadgeRow(
                key: const ValueKey('media-technical-badges-poster'),
                badges: widget.technicalBadges
                    .take(technicalEnds[techRows - 1])
                    .toList(growable: false),
                poster: true,
              )),
            ],
            if (shownBadges.isNotEmpty) ...[
              SizedBox(height: badgeGap),
              Wrap(spacing: 6, runSpacing: 6, children: [
                for (final badge in shownBadges) _buildBadge(context, badge),
              ]),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildBadge(
    BuildContext context,
    ImmersiveMediaCardBadge badge,
  ) {
    final content = DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: Colors.white.withValues(alpha: 0.2)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (badge.loading)
              const SizedBox(
                width: 12,
                height: 12,
                child: CircularProgressIndicator(
                  strokeWidth: 1.8,
                  color: Colors.white,
                ),
              )
            else
              Icon(badge.icon, size: 13, color: Colors.white),
            const SizedBox(width: 4),
            Flexible(
                child: Text(
              badge.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: Colors.white,
                    fontWeight: FontWeight.w500,
                  ),
            )),
          ],
        ),
      ),
    );
    final onTap = badge.onTap;
    if (onTap == null) {
      return badge.tooltip == null
          ? content
          : Tooltip(message: badge.tooltip!, child: content);
    }
    return Material(
      key: badge.key,
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: onTap,
        child: content,
      ),
    );
  }
}

class MediaTechnicalBadgeRow extends StatelessWidget {
  const MediaTechnicalBadgeRow({
    super.key,
    required this.badges,
    this.poster = false,
  });

  final List<MediaTechnicalBadge> badges;
  final bool poster;

  static TextStyle posterStyle(BuildContext context) =>
      Theme.of(context).textTheme.labelSmall!.copyWith(
            color: Colors.white,
            fontWeight: FontWeight.w700,
            height: 1,
          );

  @override
  Widget build(BuildContext context) {
    if (badges.isEmpty) return const SizedBox.shrink();
    return Wrap(
      spacing: 5,
      runSpacing: 5,
      children: [
        for (final badge in badges)
          DecoratedBox(
            key: ValueKey('media-technical-badge-${badge.label}'),
            decoration: BoxDecoration(
              color: _color(badge.kind),
              borderRadius: BorderRadius.circular(5),
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.24),
              ),
            ),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: poster ? 7 : 6,
                vertical: poster ? 4 : 3,
              ),
              child: Text(
                badge.label,
                maxLines: poster ? 1 : null,
                overflow: poster ? TextOverflow.ellipsis : null,
                style: posterStyle(context),
              ),
            ),
          ),
      ],
    );
  }

  Color _color(MediaTechnicalBadgeKind kind) => switch (kind) {
        MediaTechnicalBadgeKind.resolution => const Color(0xE64338CA),
        MediaTechnicalBadgeKind.source => const Color(0xE647556B),
        MediaTechnicalBadgeKind.codec => const Color(0xE65B21B6),
        MediaTechnicalBadgeKind.bitrate => const Color(0xE6774B1B),
        MediaTechnicalBadgeKind.dolbyVision => const Color(0xE66D28D9),
        MediaTechnicalBadgeKind.hdr => const Color(0xE69A3412),
        MediaTechnicalBadgeKind.dolbyAtmos => const Color(0xE6036991),
        MediaTechnicalBadgeKind.audio => const Color(0xE616766E),
        MediaTechnicalBadgeKind.subtitles => const Color(0xE6654A1F),
        MediaTechnicalBadgeKind.frameRate => const Color(0xE64B5563),
        MediaTechnicalBadgeKind.bitDepth => const Color(0xE64D7C0F),
        MediaTechnicalBadgeKind.edition => const Color(0xE67C2D12),
        MediaTechnicalBadgeKind.releaseGroup => const Color(0xE64C1D95),
      };
}

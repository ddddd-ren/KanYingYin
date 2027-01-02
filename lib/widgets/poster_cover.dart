import 'package:flutter/material.dart'; // ignore: deprecated_member_use

const double posterAspectRatio = 2 / 3;
const double posterDarkScale = 1.06;

/// 骨架、海报和首屏预解码共用同一组宽度，字号只影响卡片内的排版。
const double posterGridExtent = 300;
const double categoryPosterGridExtent = 280;

const EdgeInsets posterGridInsets = EdgeInsets.all(12);

/// 本地文件、网盘缓存和网络封面共用同一个失败回退标题。
class PosterFallbackTitle extends InheritedWidget {
  const PosterFallbackTitle({
    super.key,
    required this.title,
    required super.child,
  });

  final String title;

  @override
  bool updateShouldNotify(PosterFallbackTitle oldWidget) =>
      title != oldWidget.title;
}

class PosterCover extends StatelessWidget {
  const PosterCover({
    super.key,
    required this.child,
  });

  const PosterCover.placeholder({super.key}) : child = null;

  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final image = child;
    if (image == null) {
      final colors = Theme.of(context).colorScheme;
      final title = context
          .dependOnInheritedWidgetOfExactType<PosterFallbackTitle>()
          ?.title
          .trim();
      final icon = Icon(Icons.movie_outlined, size: 32, color: colors.outline);
      return ColoredBox(
        key: const ValueKey<String>('poster-cover-placeholder'),
        color: colors.surfaceContainer,
        child: Center(
          child: title == null || title.isEmpty
              ? icon
              : Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      icon,
                      const SizedBox(height: 10),
                      Flexible(
                        child: RichText(
                          key: const ValueKey('poster-fallback-title'),
                          text: TextSpan(
                            text: title,
                            style: Theme.of(context)
                                .textTheme
                                .titleMedium
                                ?.copyWith(
                                    color: colors.onSurface, height: 1.35),
                          ),
                          textAlign: TextAlign.center,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          textScaler: MediaQuery.textScalerOf(context),
                        ),
                      ),
                    ],
                  ),
                ),
        ),
      );
    }
    if (Theme.of(context).brightness != Brightness.dark) return image;
    return ClipRect(
      child: Transform.scale(
        scale: posterDarkScale,
        child: image,
      ),
    );
  }
}

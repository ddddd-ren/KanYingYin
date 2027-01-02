import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:kanyingyin/features/library/application/media_poster_summary.dart';
import 'package:kanyingyin/features/library/application/media_technical_badges.dart';
import 'package:kanyingyin/features/library/presentation/immersive_media_card.dart';
import 'package:kanyingyin/features/tv/presentation/tv_image_decode_policy.dart';
import 'package:kanyingyin/features/tv/presentation/tv_layout_policy.dart';
import 'package:kanyingyin/bean/widget/skeleton_loader.dart';
import 'package:kanyingyin/bean/widget/empty_state.dart';
import 'package:kanyingyin/platform/app_platform.dart';
import 'package:kanyingyin/platform/app_platform_io.dart';
import 'package:kanyingyin/widgets/poster_cover.dart';
import 'package:kanyingyin/widgets/tmdb_network_image.dart';

typedef LibraryMediaAction = FutureOr<void> Function(
  LibraryMediaItemViewData item,
);
typedef LibraryMediaTrailingBuilder = Widget Function(
  BuildContext context,
  LibraryMediaItemViewData item,
);

class LibraryMediaItemViewData {
  const LibraryMediaItemViewData({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.infoText,
    required this.modifiedText,
    required this.hasMultipleEpisodes,
    required this.hasSubtitle,
    required this.scrapeLabel,
    this.mediaInfoText = '',
    this.unifiedSubtitle = '',
    this.unifiedDetails = '',
    this.posterSummary,
    this.unifiedBadges = const <ImmersiveMediaCardBadge>[],
    this.technicalBadges = const <MediaTechnicalBadge>[],
    this.localCoverPath,
    this.networkCoverUrl,
    this.isScraping = false,
    this.preferLocalCover = false,
    this.heroTag,
    this.networkCoverProvider,
    this.localCoverProvider,
    this.watchProgress,
  });

  final String id;
  final String title;
  final String subtitle;
  final String infoText;
  final String mediaInfoText;
  final String modifiedText;
  final bool hasMultipleEpisodes;
  final bool hasSubtitle;
  final String scrapeLabel;
  final String unifiedSubtitle;
  final String unifiedDetails;
  final MediaPosterSummary? posterSummary;
  final List<ImmersiveMediaCardBadge> unifiedBadges;
  final List<MediaTechnicalBadge> technicalBadges;
  final String? localCoverPath;
  final String? networkCoverUrl;
  final bool isScraping;
  final bool preferLocalCover;
  final Object? heroTag;
  final ImageProvider<Object>? networkCoverProvider;
  final ImageProvider<Object>? localCoverProvider;
  final double? watchProgress;
}

class LibraryMediaGridViewData {
  LibraryMediaGridViewData({
    List<LibraryMediaItemViewData> items = const [],
    this.currentPath = '',
    this.isLoading = false,
    this.scanStopped = false,
    this.hasUnscannedDirectories = false,
    this.errorMessage,
    this.hasSearchFilter = false,
    this.recognitionDescription = '视频大小限制可在识别设置中调整',
    this.filteredBySizeCount = 0,
    this.sourceAccessible = true,
  }) : items = List<LibraryMediaItemViewData>.unmodifiable(items);

  final List<LibraryMediaItemViewData> items;
  final String currentPath;
  final bool isLoading;
  final bool scanStopped;
  final bool hasUnscannedDirectories;
  final String? errorMessage;
  final bool hasSearchFilter;
  final String recognitionDescription;
  final int filteredBySizeCount;
  final bool sourceAccessible;
}

class LibraryMediaCoverFallback {
  const LibraryMediaCoverFallback._();

  static Widget build(
    LibraryMediaItemViewData item, {
    required WidgetBuilder placeholderBuilder,
    TvImageDecodeSize? decodeSize,
    TmdbImageBytesLoader? bytesLoader,
  }) {
    Widget local(BuildContext context) => buildLocal(
          item,
          placeholderBuilder: placeholderBuilder,
          decodeSize: decodeSize,
        );
    Widget network(BuildContext context) => buildNetwork(
          item,
          localBuilder: placeholderBuilder,
          decodeSize: decodeSize,
          bytesLoader: bytesLoader,
        );
    if (item.preferLocalCover) {
      return buildLocal(
        item,
        placeholderBuilder: network,
        decodeSize: decodeSize,
      );
    }
    return buildNetwork(
      item,
      localBuilder: local,
      decodeSize: decodeSize,
      bytesLoader: bytesLoader,
    );
  }

  static Widget buildLocal(
    LibraryMediaItemViewData item, {
    required WidgetBuilder placeholderBuilder,
    TvImageDecodeSize? decodeSize,
  }) {
    final provider = item.localCoverProvider;
    if (provider != null) {
      return Image(
        image: ResizeImage.resizeIfNeeded(
          decodeSize?.width,
          decodeSize?.height,
          provider,
        ),
        fit: BoxFit.cover,
        width: double.infinity,
        height: double.infinity,
        filterQuality: FilterQuality.medium,
        errorBuilder: (context, _, __) => placeholderBuilder(context),
      );
    }
    final path = item.localCoverPath;
    if (path == null || path.isEmpty) {
      return Builder(builder: placeholderBuilder);
    }
    return Image.file(
      File(path),
      fit: BoxFit.cover,
      width: double.infinity,
      height: double.infinity,
      cacheWidth: decodeSize?.width,
      cacheHeight: decodeSize?.height,
      filterQuality: FilterQuality.medium,
      errorBuilder: (context, _, __) => placeholderBuilder(context),
    );
  }

  static Widget buildNetwork(
    LibraryMediaItemViewData item, {
    required WidgetBuilder localBuilder,
    TvImageDecodeSize? decodeSize,
    TmdbImageBytesLoader? bytesLoader,
  }) {
    final provider = item.networkCoverProvider;
    if (provider != null) {
      return Image(
        image: ResizeImage.resizeIfNeeded(
          decodeSize?.width,
          decodeSize?.height,
          provider,
        ),
        fit: BoxFit.cover,
        width: double.infinity,
        height: double.infinity,
        filterQuality: FilterQuality.medium,
        errorBuilder: (context, _, __) => localBuilder(context),
      );
    }
    final url = item.networkCoverUrl;
    if (url == null || url.isEmpty) {
      return Builder(builder: localBuilder);
    }
    return TmdbNetworkImage(
      url: url,
      bytesLoader: bytesLoader,
      fit: BoxFit.cover,
      width: double.infinity,
      height: double.infinity,
      cacheWidth: decodeSize?.width,
      cacheHeight: decodeSize?.height,
      filterQuality: FilterQuality.medium,
      errorBuilder: (context, _, __) => localBuilder(context),
    );
  }
}

class MediaCardSkeletonGrid extends StatelessWidget {
  const MediaCardSkeletonGrid({
    super.key,
    this.capabilities,
    this.fallbackMaxCrossAxisExtent = posterGridExtent,
  });

  final AppPlatformCapabilities? capabilities;
  final double fallbackMaxCrossAxisExtent;

  @override
  Widget build(BuildContext context) {
    final policy = TvLayoutPolicy.forCapabilities(
      capabilities ?? detectAppPlatform(),
    );
    return FocusTraversalGroup(
      key: const ValueKey<String>('media-card-skeleton-grid'),
      child: GridView.builder(
        padding: policy.gridPadding(posterGridInsets),
        gridDelegate: policy.posterGridDelegate(
          fallbackMaxCrossAxisExtent: fallbackMaxCrossAxisExtent,
          fallbackChildAspectRatio: posterAspectRatio,
        ),
        itemCount: policy.isAndroidTv ? 10 : 8,
        itemBuilder: (context, index) => const MediaCardSkeleton(),
      ),
    );
  }
}

class LibraryMediaGrid extends StatelessWidget {
  const LibraryMediaGrid({
    super.key,
    required this.data,
    this.scrollController,
    this.onPlay,
    this.onShowActions,
    this.onPickDirectory,
    this.onRetry,
    this.onClearSearch,
    this.onResetDirectoryFilter,
    this.onRecognitionSettings,
    this.trailingBuilder,
    this.capabilities,
    this.networkImageLoader,
  });

  final LibraryMediaGridViewData data;
  final ScrollController? scrollController;
  final LibraryMediaAction? onPlay;
  final LibraryMediaAction? onShowActions;
  final FutureOr<void> Function()? onPickDirectory;
  final FutureOr<void> Function()? onRetry;
  final VoidCallback? onClearSearch;
  final VoidCallback? onResetDirectoryFilter;
  final VoidCallback? onRecognitionSettings;
  final LibraryMediaTrailingBuilder? trailingBuilder;
  final AppPlatformCapabilities? capabilities;
  final TmdbImageBytesLoader? networkImageLoader;

  @override
  Widget build(BuildContext context) {
    final content = _buildContent(context);
    if (data.items.isEmpty) return content;
    if (data.errorMessage == null) {
      if (!data.hasUnscannedDirectories || data.isLoading || data.scanStopped) {
        return content;
      }
      return Column(children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(children: [
            Expanded(
              child: Text('子文件夹仅显示已缓存的视频',
                  style: Theme.of(context).textTheme.bodySmall),
            ),
            TextButton(
              onPressed: onRetry == null ? null : () async => await onRetry!(),
              child: const Text('扫描子文件夹'),
            ),
          ]),
        ),
        Expanded(child: content),
      ]);
    }
    return Column(
      children: [
        MaterialBanner(
          forceActionsBelow: true,
          content: Text(data.errorMessage!),
          actions: [
            TextButton(
              onPressed: onRetry == null ? null : () async => await onRetry!(),
              child: const Text('重试'),
            ),
            if (!data.sourceAccessible)
              TextButton(
                onPressed: onPickDirectory == null
                    ? null
                    : () async => await onPickDirectory!(),
                child: const Text('重新选择目录'),
              ),
          ],
        ),
        Expanded(child: content),
      ],
    );
  }

  Widget _buildContent(BuildContext context) {
    final policy = TvLayoutPolicy.forCapabilities(
      capabilities ?? detectAppPlatform(),
    );
    if (data.isLoading && data.items.isEmpty) {
      return MediaCardSkeletonGrid(capabilities: capabilities);
    }
    if (data.scanStopped && data.items.isEmpty) {
      return EmptyState(
        icon: Icons.stop_circle_outlined,
        title: '已停止扫描',
        description: '可以在上方切换目录，或重新扫描当前文件夹。',
        actionLabel: '重新扫描',
        actionIcon: Icons.refresh,
        action: onRetry == null ? null : () async => await onRetry!(),
      );
    }
    if (data.errorMessage != null && data.items.isEmpty) {
      return EmptyState(
        icon: Icons.error_outline,
        title: '加载失败',
        description: data.errorMessage!,
        actionLabel: data.sourceAccessible ? '重试' : '重新选择目录',
        actionIcon: data.sourceAccessible ? Icons.refresh : Icons.folder_open,
        action: data.sourceAccessible
            ? (onRetry == null ? null : () async => await onRetry!())
            : (onPickDirectory == null
                ? null
                : () async => await onPickDirectory!()),
      );
    }
    if (data.items.isEmpty) {
      if (onResetDirectoryFilter != null) {
        return EmptyState(
          icon: Icons.filter_alt_off_outlined,
          title: '没有符合筛选条件的作品',
          description:
              data.hasSearchFilter ? '可以重置筛选，保留当前搜索内容。' : '可以更换筛选条件或显示全部作品。',
          actionLabel: '重置筛选',
          actionIcon: Icons.filter_list_off,
          action: onResetDirectoryFilter,
        );
      }
      if (data.hasSearchFilter) {
        return EmptyState(
          icon: Icons.search_off,
          title: '没有匹配的文件',
          description: '尝试使用其他关键词搜索',
          actionLabel: '清空搜索',
          actionIcon: Icons.clear,
          action: onClearSearch,
        );
      }
      if (data.currentPath.isEmpty) {
        return EmptyState(
          icon: Icons.folder_open,
          title: '请先设置本地文件目录',
          description: '在地址栏粘贴路径并回车即可浏览，点“添加文件夹”保存为媒体源。',
          actionLabel: '选择文件夹',
          actionIcon: Icons.folder_outlined,
          action: onPickDirectory == null
              ? null
              : () async => await onPickDirectory!(),
        );
      }
      if (data.hasUnscannedDirectories) {
        return EmptyState(
          icon: Icons.folder_open,
          title: '子文件夹尚未扫描',
          description: data.filteredBySizeCount > 0
              ? '当前目录有 ${data.filteredBySizeCount} 个视频未达到大小要求。可继续扫描子文件夹。'
              : '当前目录没有可显示的视频，可继续扫描子文件夹。',
          actionLabel: '扫描子文件夹',
          actionIcon: Icons.manage_search,
          action: onRetry == null ? null : () async => await onRetry!(),
        );
      }
      return EmptyState(
        icon: Icons.video_file_outlined,
        title: data.filteredBySizeCount > 0 ? '视频已按大小过滤' : '没有发现视频文件',
        description:
            '${data.filteredBySizeCount > 0 ? '${data.filteredBySizeCount} 个视频未达到大小要求。' : ''}${data.recognitionDescription}',
        actionLabel: onRecognitionSettings != null ? '调整识别设置' : '切换文件夹',
        actionIcon: Icons.folder_outlined,
        action: onRecognitionSettings ??
            (onPickDirectory == null
                ? null
                : () async => await onPickDirectory!()),
      );
    }
    final decodeSize = TvImageDecodePolicy.poster(
      capabilities ?? detectAppPlatform(),
      devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
    );
    return FocusTraversalGroup(
      key: const ValueKey<String>('library-media-grid-focus-group'),
      child: GridView.builder(
        controller: scrollController,
        padding: policy.gridPadding(posterGridInsets),
        gridDelegate: policy.posterGridDelegate(
          fallbackMaxCrossAxisExtent: posterGridExtent,
          fallbackChildAspectRatio: posterAspectRatio,
        ),
        itemCount: data.items.length,
        findChildIndexCallback: (key) {
          if (key is! ValueKey<String>) return null;
          final index = data.items.indexWhere((item) => item.id == key.value);
          return index < 0 ? null : index;
        },
        itemBuilder: (context, index) {
          final item = data.items[index];
          return _LibraryMediaTile(
            key: ValueKey<String>(item.id),
            item: item,
            capabilities: capabilities ?? detectAppPlatform(),
            decodeSize: decodeSize,
            onPlay: onPlay,
            onShowActions: onShowActions,
            trailingBuilder: trailingBuilder,
            networkImageLoader: networkImageLoader,
          );
        },
      ),
    );
  }
}

class _LibraryMediaTile extends StatefulWidget {
  const _LibraryMediaTile({
    super.key,
    required this.item,
    required this.capabilities,
    this.decodeSize,
    this.onPlay,
    this.onShowActions,
    this.trailingBuilder,
    this.networkImageLoader,
  });
  final LibraryMediaItemViewData item;
  final AppPlatformCapabilities capabilities;
  final TvImageDecodeSize? decodeSize;
  final LibraryMediaAction? onPlay;
  final LibraryMediaAction? onShowActions;
  final LibraryMediaTrailingBuilder? trailingBuilder;
  final TmdbImageBytesLoader? networkImageLoader;

  @override
  State<_LibraryMediaTile> createState() => _LibraryMediaTileState();
}

class _LibraryMediaTileState extends State<_LibraryMediaTile> {
  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final details = <String>[
      item.infoText,
      if (item.mediaInfoText.isNotEmpty) item.mediaInfoText,
      item.modifiedText,
    ].where((part) => part.isNotEmpty).join('  ·  ');
    final displaySubtitle =
        item.unifiedSubtitle.isNotEmpty ? item.unifiedSubtitle : item.subtitle;
    final displayDetails =
        item.unifiedDetails.isNotEmpty ? item.unifiedDetails : details;
    final badges = item.unifiedBadges.isNotEmpty
        ? item.unifiedBadges
        : <ImmersiveMediaCardBadge>[
            ImmersiveMediaCardBadge(
              icon: Icons.closed_caption_outlined,
              label: item.hasSubtitle ? '有字幕' : '无字幕',
            ),
            ImmersiveMediaCardBadge(
              icon: Icons.image_search_outlined,
              label: item.scrapeLabel,
              loading: item.isScraping,
            ),
          ];
    final cover = item.heroTag == null
        ? _cover()
        : Hero(tag: item.heroTag!, child: _cover());
    return ImmersiveMediaCard(
      cover: cover,
      title: item.title,
      subtitle: displaySubtitle,
      details: displayDetails,
      posterSummary: item.posterSummary,
      capabilities: widget.capabilities,
      overlayMode: ImmersiveMediaCardOverlayMode.hover,
      trailing: widget.trailingBuilder?.call(context, item),
      badges: badges,
      technicalBadges: item.technicalBadges,
      watchProgress: item.watchProgress,
      onLongPress: widget.onShowActions == null
          ? null
          : () async => await widget.onShowActions!(item),
      onSecondaryTap: widget.onShowActions == null
          ? null
          : () async => await widget.onShowActions!(item),
      onTap:
          widget.onPlay == null ? null : () async => await widget.onPlay!(item),
    );
  }

  Widget _cover() {
    return PosterCover(
      child: LibraryMediaCoverFallback.build(
        widget.item,
        placeholderBuilder: (_) => const PosterCover.placeholder(),
        decodeSize: widget.decodeSize,
        bytesLoader: widget.networkImageLoader,
      ),
    );
  }
}

import 'package:kanyingyin/features/library/application/library_versions.dart';
import 'package:kanyingyin/features/library/application/media_card_info.dart';
import 'package:kanyingyin/features/library/application/media_technical_badges.dart';
import 'package:kanyingyin/repositories/cloud_video_info_repository.dart';
import 'package:kanyingyin/services/cloud/cloud_media_library.dart';
import 'package:kanyingyin/services/cloud/cloud_video_info.dart';
import 'package:path/path.dart' as p;

/// 版本只从自己的文件中取样，不把跨版本补集的画质标给当前版本。
class CloudVersionInfo {
  CloudVersionInfo(this.version, this.cache);
  final LibraryVersion version;
  final CloudVideoInfoRepository? cache;

  late final _own = version.episodes
      .where((e) =>
          e.sharedFromVersionLabel == null && e.remotePath?.isNotEmpty == true)
      .toList(growable: false);
  MediaLibraryEpisode? get representative =>
      _own.where((e) => e.isAvailable).firstOrNull;

  late final (MediaLibraryEpisode, CloudVideoInfo)? sample = _sample();
  (MediaLibraryEpisode, CloudVideoInfo)? _sample() {
    if (cache == null) return null;
    for (final episode in _own) {
      final info = cache!.lookup(episode);
      if (info != null) return (episode, info);
    }
    return null;
  }

  String get sampleLabel {
    final measured = sample;
    if (measured == null) return '';
    final number = measured.$1.displayEpisodeNumber;
    final info = measured.$2;
    return [
      if (number != null)
        '第 $number 集实测'
      else if (version.episodes.length > 1)
        '单集实测'
      else
        '实测',
      if (info.hasDimensions) '${info.width}×${info.height}',
    ].join(' · ');
  }

  String get summary {
    final bytes = _own.fold<int>(0, (sum, e) => sum + (e.size ?? 0));
    final partial = _own.any((e) => (e.size ?? 0) <= 0);
    final extensions = _own
        .map((e) => p.posix
            .extension(e.remotePath!)
            .replaceFirst('.', '')
            .toUpperCase())
        .where((value) => value.isNotEmpty)
        .toSet();
    final shared = version.episodes.length - _own.length;
    return [
      if (version.episodes.length > 1 ||
          _own.firstOrNull?.episodeNumber != null)
        '${_own.length} 集',
      if (shared > 0) '另有 $shared 集共用',
      if (bytes > 0)
        '${partial ? '至少 ' : ''}${UnifiedMediaCardInfoBuilder.formatBytes(bytes)}',
      if (extensions.isNotEmpty) extensions.join('/'),
    ].join(' · ');
  }

  List<MediaTechnicalBadge> get badges {
    const resolver = MediaTechnicalBadgeResolver();
    final measured = sample;
    if (measured != null) {
      return resolver.withMeasurement(
          LibraryVersion.episodeBadges(measured.$1), measured.$2);
    }
    return resolver.aggregate(_own.map(LibraryVersion.episodeBadges));
  }
}

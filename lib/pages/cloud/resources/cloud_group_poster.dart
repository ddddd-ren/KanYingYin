import 'package:kanyingyin/modules/cloud/cloud_resource_tmdb_record.dart';
import 'package:kanyingyin/modules/cloud/cloud_work_tmdb_record.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resource_collection.dart';
import 'package:kanyingyin/services/cloud/cloud_episode_binding.dart';

/// 海报墙、选集和分类页使用同一组已核对作品身份的图片与缓存。
({String? url, String? cachePath}) cloudGroupPoster(
  CloudResourceMediaGroup group, {
  TmdbSeasonMetadata? season,
  int? seasonNumber,
}) {
  final work = group.workRecord;
  final file = group.record;
  final matched = work?.status == CloudWorkTmdbStatus.matched;
  final metadata = matched
      ? work?.metadata
      : file?.status == CloudResourceTmdbStatus.matched
          ? file?.toMetadata(matchConfidence: file.verifiedConfidence ?? 0)
          : null;
  final cache = matched ? work?.posterCachePath : file?.posterCachePath;
  final number = season?.seasonNumber ??
      seasonNumber ??
      group.seasonNumber ??
      group.seasonMetadata?.seasonNumber;
  final selected = season ??
      (group.seasonMetadata?.seasonNumber == number
          ? group.seasonMetadata
          : null) ??
      group.seasons
          .where((s) => s.seasonNumber == number)
          .firstOrNull
          ?.metadata;
  if (metadata == null) {
    final override = file?.imageOverride.posterForSeason(number);
    return (
      url: override ?? selected?.posterUrl ?? file?.posterUrl,
      cachePath: override == null
          ? selected?.posterCachePath ??
              (selected?.posterUrl == null ? cache : null)
          : null,
    );
  }
  return CloudEpisodeBinding.posterFor(
    selected == null ? metadata : metadata.copyWith(seasons: [selected]),
    number,
    cache,
  );
}

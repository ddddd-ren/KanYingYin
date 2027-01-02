import 'package:kanyingyin/modules/cloud/cloud_media_index_item.dart';
import 'package:kanyingyin/services/cloud/cloud_media_path_parser.dart';

class CloudMediaGroupingMetadata {
  CloudMediaGroupingMetadata._();

  static final CloudMediaPathParser _pathParser = CloudMediaPathParser();

  static int? seasonNumber(CloudMediaIndexItem item) {
    if (item.mediaType == CloudMediaType.special &&
        !item.manualEpisodeOverride) {
      return 0;
    }
    final indexedSeason = item.seasonNumber;
    if (indexedSeason != null && indexedSeason >= 0) return indexedSeason;
    if (item.manualEpisodeOverride) return null;
    final parsedSeason = _pathParser.parse(item.remotePath).seasonNumber;
    return parsedSeason != null && parsedSeason >= 0 ? parsedSeason : null;
  }
}

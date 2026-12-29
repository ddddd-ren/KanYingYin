import 'package:kanyingyin/services/cloud/core/cloud_core.dart';
import 'package:kanyingyin/modules/cloud/cloud_source.dart';

/// 将夸克转存目录持久化为可扫描的媒体目录。
abstract final class QuarkTransferTargetPolicy {
  static CloudSource apply(CloudSource source, CloudRemoteRef target) =>
      CloudSourcePathScope.includeDirectory(source, target)
          .copyWith(defaultTransferDirectory: target);
}

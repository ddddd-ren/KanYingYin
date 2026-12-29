import 'package:kanyingyin/services/cloud/core/cloud_core.dart';
import 'package:kanyingyin/services/cloud/xunlei/xunlei_request_policy.dart';

typedef XunleiRemoteMetadata = CloudRangeRemoteMetadata;
typedef XunleiRemoteResourceRefresher = SignedUrlRemoteResourceRefresher;
typedef XunleiRemoteUriValidator = SignedUrlRemoteUriValidator;
typedef XunleiHttpClientFactory = SignedUrlHttpClientFactory;
typedef XunleiRetryDelay = SignedUrlRetryDelay;

class XunleiRangeRemoteReader extends SignedUrlRangeRemoteReader {
  XunleiRangeRemoteReader({
    required super.resource,
    required super.refreshResource,
    XunleiRemoteUriValidator? uriValidator,
    super.httpClientFactory,
    super.delay,
    super.requestTimeout,
  }) : super(
          uriValidator: uriValidator ??
              const XunleiRequestPolicy().isTrustedDownloadUri,
        );
}

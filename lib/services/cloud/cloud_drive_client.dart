import 'package:kanyingyin/modules/cloud/cloud_file_entry.dart';
import 'package:kanyingyin/modules/cloud/cloud_source.dart';
import 'package:kanyingyin/services/cloud/cloud_credential_store.dart';
import 'package:kanyingyin/services/cloud/cloud_playback_transport.dart';
import 'package:kanyingyin/services/cloud/cloud_remote_ref.dart';

enum CloudDriveErrorType {
  authentication,
  invalidPassword,
  verificationRequired,
  permission,
  network,
  notFound,
  protocolUpdated,
  incompatible,
  expiredLink,
  certificate,
  invalidAddress,
  timeout,
  rateLimited,
  shareExpired,
  invalidPasscode,
  insufficientSpace,
  taskFailed,
  taskTimeout,
  cancelled,
}

enum CloudPlaybackAddressIssue {
  missingLink,
  malformedLink,
  unsupportedProtocol,
  unsupported115Source,
  unsupported115Download,
}

class CloudDriveException implements Exception {
  const CloudDriveException(this.type,
      {this.message, this.downloadHost, this.addressIssue});

  final CloudDriveErrorType type;
  final String? message;
  final String? downloadHost;
  final CloudPlaybackAddressIssue? addressIssue;

  @override
  String toString() => 'CloudDriveException(${type.name})';
}

enum PlaybackNetworkRoute { inheritProxy, direct }

class CloudPlaybackResource {
  const CloudPlaybackResource({
    required this.uri,
    this.headers = const <String, String>{},
    this.expiresAt,
    this.networkRoute = PlaybackNetworkRoute.inheritProxy,
    this.transport = CloudPlaybackTransport.direct,
  });

  final Uri uri;
  final Map<String, String> headers;
  final DateTime? expiresAt;
  final PlaybackNetworkRoute networkRoute;
  final CloudPlaybackTransport transport;
}

abstract interface class CloudDriveClient {
  Future<void> authenticate(CloudSource source, CloudCredential credential);

  Future<List<CloudFileEntry>> listDirectory(CloudRemoteRef directory);

  Future<CloudFileEntry> getFile(CloudRemoteRef file);

  Future<CloudPlaybackResource> resolvePlayback(CloudRemoteRef file);

  Future<void> close();
}

import 'package:kanyingyin/modules/cloud/cloud_source.dart';
import 'package:kanyingyin/services/cloud/cloud_credential_store.dart';
import 'package:kanyingyin/services/cloud/cloud_drive_client.dart';
import 'package:kanyingyin/services/cloud/baidu/baidu_drive_client.dart';
import 'package:kanyingyin/services/cloud/baidu/baidu_range_remote_reader.dart';
import 'package:kanyingyin/services/cloud/range/cloud_range_remote_reader.dart';
import 'package:kanyingyin/services/cloud/openlist/openlist_client.dart';
import 'package:kanyingyin/services/cloud/openlist_address.dart';
import 'package:kanyingyin/services/cloud/cloud_source_badge.dart';
import 'package:kanyingyin/services/cloud/p115/p115_api.dart';
import 'package:kanyingyin/services/cloud/p115/p115_drive_client.dart';
import 'package:kanyingyin/services/cloud/range/signed_url_range_reader.dart';
import 'package:kanyingyin/services/cloud/quark/quark_drive_client.dart';
import 'package:kanyingyin/services/cloud/quark/quark_range_remote_reader.dart';
import 'package:kanyingyin/services/cloud/xunlei/xunlei_drive_client.dart';
import 'package:kanyingyin/services/cloud/xunlei/xunlei_range_remote_reader.dart';

typedef CloudProviderClientFactory = CloudDriveClient Function(
  CloudSource source,
  CloudCredentialStore credentialStore,
  bool allowSelfSignedCertificate,
);

typedef CloudProviderRangeReaderFactory = CloudRangeRemoteReader Function({
  required CloudSource source,
  required CloudPlaybackResource resource,
  required Future<CloudPlaybackResource> Function() refreshResource,
  required CloudCredentialStore credentialStore,
});

class CloudProviderRegistry {
  CloudProviderRegistry({
    Map<CloudSourceType, CloudProviderClientFactory> clientFactories =
        const <CloudSourceType, CloudProviderClientFactory>{},
    Map<CloudSourceType, CloudProviderRangeReaderFactory> rangeReaderFactories =
        const <CloudSourceType, CloudProviderRangeReaderFactory>{},
  })  : _clientFactories = <CloudSourceType, CloudProviderClientFactory>{
          CloudSourceType.openList: _createOpenListClient,
          CloudSourceType.quark: _createQuarkClient,
          CloudSourceType.baidu: _createBaiduClient,
          CloudSourceType.xunlei: _createXunleiClient,
          CloudSourceType.p115: (source, store, _) =>
              P115DriveClient(P115Session(source.id, store)),
          ...clientFactories,
        },
        _rangeReaderFactories =
            <CloudSourceType, CloudProviderRangeReaderFactory>{
          CloudSourceType.quark: _createQuarkRangeReader,
          CloudSourceType.baidu: _createBaiduRangeReader,
          CloudSourceType.xunlei: _createXunleiRangeReader,
          CloudSourceType.p115: _create115RangeReader,
          CloudSourceType.openList: _create115RangeReader,
          ...rangeReaderFactories,
        };

  final Map<CloudSourceType, CloudProviderClientFactory> _clientFactories;
  final Map<CloudSourceType, CloudProviderRangeReaderFactory>
      _rangeReaderFactories;

  CloudDriveClient createClient(
    CloudSource source,
    CloudCredentialStore credentialStore,
  ) {
    final factory = _clientFactories[source.type];
    if (factory == null) {
      throw const CloudDriveException(CloudDriveErrorType.incompatible);
    }
    return factory(
      source,
      credentialStore,
      supportsSelfSignedCertificate(source.type) &&
          source.allowSelfSignedCertificate,
    );
  }

  CloudRangeRemoteReader createRangeReader({
    required CloudSource source,
    required CloudPlaybackResource resource,
    required Future<CloudPlaybackResource> Function() refreshResource,
    required CloudCredentialStore credentialStore,
  }) {
    final factory = _rangeReaderFactories[source.type];
    if (factory == null) {
      throw const CloudDriveException(CloudDriveErrorType.incompatible);
    }
    return factory(
      source: source,
      resource: resource,
      refreshResource: refreshResource,
      credentialStore: credentialStore,
    );
  }

  String providerName(CloudSourceType type) => switch (type) {
        CloudSourceType.openList => 'OpenList',
        CloudSourceType.quark => '夸克网盘',
        CloudSourceType.baidu => '百度网盘',
        CloudSourceType.xunlei => '迅雷网盘',
        CloudSourceType.p115 => '115 网盘',
      };

  bool supportsSelfSignedCertificate(CloudSourceType type) =>
      type == CloudSourceType.openList;

  bool supportsShareTransfer(CloudSourceType type) =>
      type == CloudSourceType.quark;

  CloudSource normalizeSource(CloudSource source) => switch (source.type) {
        CloudSourceType.openList => source.copyWith(
            baseUrl: OpenListClient.normalizeBaseUrl(source.baseUrl),
            openList115Roots: source.openList115Roots,
            openListViaTunnel: source.openListViaTunnel,
          ),
        CloudSourceType.quark => source.copyWith(
            baseUrl: 'https://pan.quark.cn',
            allowSelfSignedCertificate: false,
          ),
        CloudSourceType.baidu => source.copyWith(
            baseUrl: 'https://pan.baidu.com',
            allowSelfSignedCertificate: false,
          ),
        CloudSourceType.xunlei => source.copyWith(
            baseUrl: 'https://pan.xunlei.com',
            allowSelfSignedCertificate: false,
          ),
        CloudSourceType.p115 => source.copyWith(
            baseUrl: P115Api.origin,
            allowSelfSignedCertificate: false,
          ),
      };

  String? normalizeEndpoint(CloudSource source) {
    try {
      return normalizeSource(source).baseUrl;
    } on CloudDriveException {
      return null;
    }
  }

  CloudCredential mergeCredential({
    required CloudSource source,
    required CloudCredential form,
    required CloudCredential? existing,
    required bool endpointUnchanged,
  }) =>
      switch (source.type) {
        CloudSourceType.openList => _mergeOpenListCredential(
            form: form,
            existing: existing,
            endpointUnchanged: endpointUnchanged,
          ),
        CloudSourceType.quark => _mergeQuarkCredential(
            form: form,
            existing: existing,
          ),
        CloudSourceType.baidu => _mergeBaiduCredential(
            form: form,
            existing: existing,
          ),
        CloudSourceType.xunlei => _mergeXunleiCredential(
            form: form,
            existing: existing,
          ),
        CloudSourceType.p115 =>
          form.isEmpty && endpointUnchanged && existing != null
              ? existing
              : CloudCredential(
                  clientId: form.clientId,
                  userId: form.userId,
                  accountLabel: form.accountLabel,
                  accessToken: form.accessToken,
                  refreshToken: form.refreshToken,
                  accessTokenExpiresAt: form.accessTokenExpiresAt,
                ),
      };

  String errorMessage(
    CloudSourceType type,
    CloudDriveException error,
  ) =>
      switch ((type, error.type)) {
        (CloudSourceType.openList, CloudDriveErrorType.authentication) =>
          '用户名或密码错误',
        (CloudSourceType.quark, CloudDriveErrorType.authentication) =>
          '夸克 Cookie 无效或已失效',
        (CloudSourceType.baidu, CloudDriveErrorType.authentication) =>
          '百度网盘授权无效或已失效',
        (CloudSourceType.xunlei, CloudDriveErrorType.authentication) =>
          '迅雷登录已失效，请重新登录',
        (CloudSourceType.p115, CloudDriveErrorType.authentication) =>
          '115 授权已失效，请重新扫码',
        (CloudSourceType.p115, CloudDriveErrorType.permission) =>
          error.message ?? '请检查 115 应用授权和账号权限',
        (CloudSourceType.p115, CloudDriveErrorType.expiredLink) =>
          '115 二维码已失效，请重新获取',
        (CloudSourceType.p115, CloudDriveErrorType.notFound) => '115 目录或文件不存在',
        (CloudSourceType.p115, CloudDriveErrorType.insufficientSpace) =>
          '115 网盘空间不足',
        (CloudSourceType.p115, CloudDriveErrorType.taskFailed) =>
          '115 拒绝了云下载任务，请检查目录和链接',
        (CloudSourceType.xunlei, CloudDriveErrorType.invalidPassword) =>
          '迅雷密码错误，请重新输入',
        (CloudSourceType.xunlei, CloudDriveErrorType.verificationRequired) =>
          '迅雷需要完成设备验证',
        (CloudSourceType.xunlei, CloudDriveErrorType.protocolUpdated) =>
          '迅雷登录协议已更新，请改用 Refresh Token',
        (_, CloudDriveErrorType.permission) => '当前账号没有访问权限',
        (_, CloudDriveErrorType.network) => '连接失败，请检查网络',
        (CloudSourceType.openList, CloudDriveErrorType.notFound) =>
          '未找到 OpenList 服务',
        (CloudSourceType.quark, CloudDriveErrorType.notFound) => '夸克目录或文件不存在',
        (CloudSourceType.baidu, CloudDriveErrorType.notFound) => '百度目录或文件不存在',
        (_, CloudDriveErrorType.certificate) => '服务器证书不受信任',
        (_, CloudDriveErrorType.invalidAddress) => '服务器地址格式无效',
        (_, CloudDriveErrorType.timeout) => '网络请求超时',
        (_, CloudDriveErrorType.rateLimited) => '请求过于频繁，请稍后再试',
        (_, CloudDriveErrorType.shareExpired) => '夸克分享已失效',
        (_, CloudDriveErrorType.invalidPasscode) => '夸克分享提取码错误',
        (_, CloudDriveErrorType.insufficientSpace) => '夸克网盘空间不足',
        (_, CloudDriveErrorType.taskFailed) => '夸克转存任务失败',
        (_, CloudDriveErrorType.taskTimeout) => '夸克转存任务超时',
        (_, CloudDriveErrorType.cancelled) => '操作已取消',
        (CloudSourceType.quark, CloudDriveErrorType.incompatible) =>
          '当前版本暂不兼容夸克接口',
        (CloudSourceType.baidu, CloudDriveErrorType.incompatible) =>
          '当前版本暂不兼容百度网盘接口',
        (CloudSourceType.xunlei, CloudDriveErrorType.incompatible) =>
          '当前版本暂不兼容迅雷接口',
        (CloudSourceType.xunlei, CloudDriveErrorType.expiredLink) =>
          '迅雷原画地址已失效',
        _ => '服务响应不兼容',
      };

  static CloudCredential _mergeOpenListCredential({
    required CloudCredential form,
    required CloudCredential? existing,
    required bool endpointUnchanged,
  }) {
    // 表单已在临时存储中验证过，调用方写入或发送前还会校验绑定地址。
    if (form.openListEndpoint != null && form.token?.isNotEmpty == true) {
      return form;
    }
    if (!endpointUnchanged) existing = null;
    final username =
        form.username?.isNotEmpty == true ? form.username : existing?.username;
    final password =
        form.password?.isNotEmpty == true ? form.password : existing?.password;
    final unchanged =
        username == existing?.username && password == existing?.password;
    return CloudCredential(
      openListEndpoint: existing?.openListEndpoint,
      username: username,
      password: password,
      cookie: endpointUnchanged ? existing?.cookie : null,
      token: endpointUnchanged && unchanged ? existing?.token : null,
    );
  }

  static CloudCredential _mergeQuarkCredential({
    required CloudCredential form,
    required CloudCredential? existing,
  }) =>
      CloudCredential(
        cookie: form.cookie?.trim().isNotEmpty == true
            ? form.cookie
            : existing?.cookie,
      );

  static CloudCredential _mergeBaiduCredential({
    required CloudCredential form,
    required CloudCredential? existing,
  }) {
    final clientId = form.clientId?.trim().isNotEmpty == true
        ? form.clientId!.trim()
        : existing?.clientId;
    final clientSecret = form.clientSecret?.trim().isNotEmpty == true
        ? form.clientSecret!.trim()
        : existing?.clientSecret;
    final keysUnchanged = clientId == existing?.clientId &&
        clientSecret == existing?.clientSecret;
    final suppliedTokens = form.accessToken?.trim().isNotEmpty == true &&
        form.refreshToken?.trim().isNotEmpty == true;
    return CloudCredential(
      clientId: clientId,
      clientSecret: clientSecret,
      accessToken: suppliedTokens
          ? form.accessToken!.trim()
          : keysUnchanged
              ? existing?.accessToken
              : null,
      refreshToken: suppliedTokens
          ? form.refreshToken!.trim()
          : keysUnchanged
              ? existing?.refreshToken
              : null,
      accessTokenExpiresAt: suppliedTokens
          ? form.accessTokenExpiresAt
          : keysUnchanged
              ? existing?.accessTokenExpiresAt
              : null,
    );
  }

  static CloudCredential _mergeXunleiCredential({
    required CloudCredential form,
    required CloudCredential? existing,
  }) =>
      CloudCredential(
        refreshToken: _nonEmpty(form.refreshToken) ?? existing?.refreshToken,
        deviceId: _nonEmpty(form.deviceId) ?? existing?.deviceId,
        captchaToken: _nonEmpty(form.captchaToken) ?? existing?.captchaToken,
        userId: _nonEmpty(form.userId) ?? existing?.userId,
        accountLabel: _nonEmpty(form.accountLabel) ?? existing?.accountLabel,
      );

  static String? _nonEmpty(String? value) {
    final normalized = value?.trim();
    return normalized == null || normalized.isEmpty ? null : normalized;
  }

  static CloudDriveClient _createOpenListClient(
    CloudSource source,
    CloudCredentialStore credentialStore,
    bool allowSelfSignedCertificate,
  ) =>
      OpenListClient(
        source: source,
        credentialStore: credentialStore,
        allowSelfSignedCertificate: allowSelfSignedCertificate,
      );

  static CloudDriveClient _createQuarkClient(
    CloudSource source,
    CloudCredentialStore credentialStore,
    bool allowSelfSignedCertificate,
  ) =>
      QuarkDriveClient(
        source: source,
        credentialStore: credentialStore,
      );

  static CloudDriveClient _createBaiduClient(
    CloudSource source,
    CloudCredentialStore credentialStore,
    bool allowSelfSignedCertificate,
  ) =>
      BaiduDriveClient(
        source: source,
        credentialStore: credentialStore,
      );

  static CloudDriveClient _createXunleiClient(
    CloudSource source,
    CloudCredentialStore credentialStore,
    bool allowSelfSignedCertificate,
  ) =>
      XunleiDriveClient(
        source: source,
        credentialStore: credentialStore,
      );

  static CloudRangeRemoteReader _createQuarkRangeReader({
    required CloudSource source,
    required CloudPlaybackResource resource,
    required Future<CloudPlaybackResource> Function() refreshResource,
    required CloudCredentialStore credentialStore,
  }) =>
      QuarkRangeRemoteReader(
        resource: _toQuarkRemoteResource(resource),
        refreshResource: () async =>
            _toQuarkRemoteResource(await refreshResource()),
      );

  static CloudRangeRemoteReader _createBaiduRangeReader({
    required CloudSource source,
    required CloudPlaybackResource resource,
    required Future<CloudPlaybackResource> Function() refreshResource,
    required CloudCredentialStore credentialStore,
  }) =>
      BaiduRangeRemoteReader(
        resource: _toCloudRangeResource(resource),
        accessTokenProvider: () async {
          final credential = await credentialStore.read(source.id);
          final token = credential?.accessToken?.trim() ?? '';
          if (token.isEmpty) {
            throw const CloudRangeRemoteAuthenticationException('百度授权无效');
          }
          return token;
        },
        refreshResource: () async =>
            _toCloudRangeResource(await refreshResource()),
      );

  static CloudRangeRemoteReader _createXunleiRangeReader({
    required CloudSource source,
    required CloudPlaybackResource resource,
    required Future<CloudPlaybackResource> Function() refreshResource,
    required CloudCredentialStore credentialStore,
  }) =>
      XunleiRangeRemoteReader(
        resource: _toCloudRangeResource(resource),
        refreshResource: () async =>
            _toCloudRangeResource(await refreshResource()),
      );

  static CloudRangeRemoteReader _create115RangeReader({
    required CloudSource source,
    required CloudPlaybackResource resource,
    required Future<CloudPlaybackResource> Function() refreshResource,
    required CloudCredentialStore credentialStore,
  }) {
    final mount = source.type == CloudSourceType.openList;
    final proxy =
        mount && OpenListAddress.isProxyUrl(source.baseUrl, resource.uri);
    return SignedUrlRangeRemoteReader(
      resource: _toCloudRangeResource(resource),
      requireRanges: source.connection == CloudConnection.server,
      httpClientFactory: proxy && source.allowSelfSignedCertificate
          ? () => OpenListAddress.createHttpClient(source.baseUrl,
              allowSelfSigned: true)
          : null,
      uriValidator: proxy
          ? (uri) => OpenListAddress.isProxyUrl(source.baseUrl, uri)
          : P115DriveClient.trustedDownload,
      refreshResource: () async =>
          _toCloudRangeResource(await refreshResource()),
    );
  }

  static QuarkRemoteResource _toQuarkRemoteResource(
    CloudPlaybackResource resource,
  ) =>
      QuarkRemoteResource(
        uri: resource.uri,
        headers: resource.headers,
      );

  static CloudRangeRemoteResource _toCloudRangeResource(
    CloudPlaybackResource resource,
  ) =>
      CloudRangeRemoteResource(
        uri: resource.uri,
        headers: resource.headers,
      );
}

import 'package:kanyingyin/services/cloud/cloud_remote_ref.dart';

enum CloudSourceType { openList, quark, baidu, xunlei, p115 }

enum CloudScanStatus { never, scanning, completed, failed }

class CloudSource {
  const CloudSource({
    required this.id,
    required this.type,
    required this.name,
    required this.baseUrl,
    required this.rootPaths,
    this.rootRefs = const <CloudRemoteRef>[],
    this.defaultTransferDirectory,
    this.openList115Roots = const [],
    this.openListViaTunnel = false,
    this.enabled = true,
    this.allowSelfSignedCertificate = false,
    this.lastScannedAt,
    this.scanStatus = CloudScanStatus.never,
    this.indexedVideoCount = 0,
    this.matchedSubtitleCount = 0,
    this.lastScanFailureCount = 0,
  });

  final String id;
  final CloudSourceType type;
  final String name;
  final String baseUrl;
  final List<String> rootPaths;
  final List<CloudRemoteRef> rootRefs;
  final CloudRemoteRef? defaultTransferDirectory;

  /// 仅记录当前 OpenList 地址已经核对过提供方的目录。
  final List<String> openList115Roots;

  /// 服务在远端，客户端经本机回环地址访问。与实际网络地址的安全策略独立。
  final bool openListViaTunnel;
  final bool enabled;
  final bool allowSelfSignedCertificate;
  final DateTime? lastScannedAt;
  final CloudScanStatus scanStatus;
  final int indexedVideoCount;
  final int matchedSubtitleCount;
  final int lastScanFailureCount;

  /// 旧 OpenList 配置没有文件 ID，继续使用路径作为稳定引用。
  List<CloudRemoteRef> get remoteRoots => rootRefs.isNotEmpty
      ? rootRefs
      : rootPaths
          .map((path) => CloudRemoteRef(id: path, path: path))
          .toList(growable: false);

  factory CloudSource.fromJson(Map<String, dynamic> json) => CloudSource(
        id: _stringValue(json['id']),
        type: CloudSourceType.values.firstWhere(
          (value) => value.name == json['type'],
          orElse: () => CloudSourceType.openList,
        ),
        name: _stringValue(json['name']),
        baseUrl: _stringValue(json['baseUrl']),
        openListViaTunnel: json['openListViaTunnel'] == true,
        rootPaths: (json['rootPaths'] is List
                ? json['rootPaths'] as List
                : const <Object>[])
            .whereType<String>()
            .toList(growable: false),
        rootRefs: (json['rootRefs'] is List
                ? json['rootRefs'] as List
                : const <Object>[])
            .whereType<Map<Object?, Object?>>()
            .map((value) => CloudRemoteRef.fromJson(
                  Map<String, dynamic>.from(value),
                ))
            .toList(growable: false),
        openList115Roots: json['openList115Roots'] is List
            ? (json['openList115Roots'] as List)
                .whereType<String>()
                .toList(growable: false)
            : const [],
        defaultTransferDirectory:
            json['defaultTransferDirectory'] is Map<Object?, Object?>
                ? CloudRemoteRef.fromJson(
                    Map<String, dynamic>.from(
                      json['defaultTransferDirectory'] as Map<Object?, Object?>,
                    ),
                  )
                : null,
        enabled: json['enabled'] is bool ? json['enabled'] as bool : true,
        allowSelfSignedCertificate: json['allowSelfSignedCertificate'] is bool
            ? json['allowSelfSignedCertificate'] as bool
            : false,
        lastScannedAt: _dateValue(json['lastScannedAt']),
        scanStatus: CloudScanStatus.values.firstWhere(
          (value) => value.name == json['scanStatus'],
          orElse: () => CloudScanStatus.never,
        ),
        indexedVideoCount: _intValue(json['indexedVideoCount']),
        matchedSubtitleCount: _intValue(json['matchedSubtitleCount']),
        lastScanFailureCount: _intValue(json['lastScanFailureCount']),
      );

  static String _stringValue(Object? value) => value is String ? value : '';

  static DateTime? _dateValue(Object? value) {
    if (value is DateTime) return value;
    if (value is String) return DateTime.tryParse(value);
    return null;
  }

  static int _intValue(Object? value) => value is num ? value.toInt() : 0;

  CloudSource copyWith({
    String? name,
    String? baseUrl,
    List<String>? rootPaths,
    List<CloudRemoteRef>? rootRefs,
    CloudRemoteRef? defaultTransferDirectory,
    List<String>? openList115Roots,
    bool? openListViaTunnel,
    bool? enabled,
    bool? allowSelfSignedCertificate,
    DateTime? lastScannedAt,
    CloudScanStatus? scanStatus,
    int? indexedVideoCount,
    int? matchedSubtitleCount,
    int? lastScanFailureCount,
  }) =>
      CloudSource(
        id: id,
        type: type,
        name: name ?? this.name,
        baseUrl: baseUrl ?? this.baseUrl,
        openListViaTunnel: openListViaTunnel ??
            ((baseUrl == null || baseUrl == this.baseUrl) &&
                this.openListViaTunnel),
        rootPaths: rootPaths ?? this.rootPaths,
        rootRefs: rootRefs ?? this.rootRefs,
        openList115Roots: openList115Roots ??
            (baseUrl != null && baseUrl != this.baseUrl
                ? const []
                : this.openList115Roots),
        defaultTransferDirectory:
            defaultTransferDirectory ?? this.defaultTransferDirectory,
        enabled: enabled ?? this.enabled,
        allowSelfSignedCertificate:
            allowSelfSignedCertificate ?? this.allowSelfSignedCertificate,
        lastScannedAt: lastScannedAt ?? this.lastScannedAt,
        scanStatus: scanStatus ?? this.scanStatus,
        indexedVideoCount: indexedVideoCount ?? this.indexedVideoCount,
        matchedSubtitleCount: matchedSubtitleCount ?? this.matchedSubtitleCount,
        lastScanFailureCount: lastScanFailureCount ?? this.lastScanFailureCount,
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'type': type.name,
        'name': name,
        'baseUrl': baseUrl,
        'rootPaths': rootPaths,
        if (openList115Roots.isNotEmpty) 'openList115Roots': openList115Roots,
        if (openListViaTunnel) 'openListViaTunnel': true,
        if (rootRefs.isNotEmpty)
          'rootRefs': rootRefs.map((value) => value.toJson()).toList(),
        if (defaultTransferDirectory != null)
          'defaultTransferDirectory': defaultTransferDirectory!.toJson(),
        'enabled': enabled,
        'allowSelfSignedCertificate': allowSelfSignedCertificate,
        'lastScannedAt': lastScannedAt?.toIso8601String(),
        'scanStatus': scanStatus.name,
        'indexedVideoCount': indexedVideoCount,
        'matchedSubtitleCount': matchedSubtitleCount,
        'lastScanFailureCount': lastScanFailureCount,
      };

  @override
  bool operator ==(Object other) =>
      other is CloudSource &&
      other.id == id &&
      other.type == type &&
      other.name == name &&
      other.baseUrl == baseUrl &&
      other.openListViaTunnel == openListViaTunnel &&
      _listEquals(other.rootPaths, rootPaths) &&
      _listEquals(other.openList115Roots, openList115Roots) &&
      _listEquals(other.rootRefs, rootRefs) &&
      other.defaultTransferDirectory == defaultTransferDirectory &&
      other.enabled == enabled &&
      other.allowSelfSignedCertificate == allowSelfSignedCertificate &&
      other.lastScannedAt == lastScannedAt &&
      other.scanStatus == scanStatus &&
      other.indexedVideoCount == indexedVideoCount &&
      other.matchedSubtitleCount == matchedSubtitleCount &&
      other.lastScanFailureCount == lastScanFailureCount;

  @override
  int get hashCode => Object.hash(
        id,
        type,
        name,
        baseUrl,
        openListViaTunnel,
        Object.hashAll(rootPaths),
        Object.hashAll(openList115Roots),
        Object.hashAll(rootRefs),
        defaultTransferDirectory,
        enabled,
        allowSelfSignedCertificate,
        lastScannedAt,
        scanStatus,
        indexedVideoCount,
        matchedSubtitleCount,
        lastScanFailureCount,
      );

  static bool _listEquals<T>(List<T> first, List<T> second) {
    if (first.length != second.length) return false;
    for (var index = 0; index < first.length; index++) {
      if (first[index] != second[index]) return false;
    }
    return true;
  }
}

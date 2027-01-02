import 'package:kanyingyin/modules/cloud/cloud_episode_match_rule.dart';
import 'package:kanyingyin/repositories/cloud_match_write.dart';
import 'package:kanyingyin/utils/storage.dart';
import 'package:synchronized/synchronized.dart';

abstract interface class CloudEpisodeMatchRuleStorage {
  Object get synchronizationIdentity;

  Future<List<Map<String, Object?>>> read();

  Future<void> write(List<Map<String, Object?>> rules);
}

final class HiveCloudEpisodeMatchRuleStorage
    implements CloudEpisodeMatchRuleStorage {
  static final Object _identity = Object();

  @override
  Object get synchronizationIdentity => _identity;

  @override
  Future<List<Map<String, Object?>>> read() async {
    final value = GStorage.setting.get(
      SettingBoxKey.cloudEpisodeMatchRules,
      defaultValue: const <Map<String, Object?>>[],
    );
    if (value is! List) return const <Map<String, Object?>>[];
    return value
        .whereType<Map<Object?, Object?>>()
        .map((item) => Map<String, Object?>.from(item))
        .toList(growable: false);
  }

  @override
  Future<void> write(List<Map<String, Object?>> rules) {
    return GStorage.setting.put(SettingBoxKey.cloudEpisodeMatchRules, rules);
  }
}

final class MemoryCloudEpisodeMatchRuleStorage
    implements CloudEpisodeMatchRuleStorage {
  List<Map<String, Object?>> _rules = <Map<String, Object?>>[];

  @override
  Object get synchronizationIdentity => this;

  @override
  Future<List<Map<String, Object?>>> read() async => _rules
      .map((item) => Map<String, Object?>.from(item))
      .toList(growable: false);

  @override
  Future<void> write(List<Map<String, Object?>> rules) async {
    _rules = rules
        .map((item) => Map<String, Object?>.from(item))
        .toList(growable: false);
  }
}

final class CloudEpisodeMatchRuleRepository {
  CloudEpisodeMatchRuleRepository({CloudEpisodeMatchRuleStorage? storage})
      : _storage = storage ?? HiveCloudEpisodeMatchRuleStorage() {
    final identity = _storage.synchronizationIdentity;
    _lock = _locks[identity] ??= Lock();
  }

  static final Expando<Lock> _locks = Expando<Lock>();
  final CloudEpisodeMatchRuleStorage _storage;
  late final Lock _lock;

  Future<List<CloudEpisodeMatchRule>> getAll() => _getAll();

  Future<CloudEpisodeMatchRule?> get(String stableKey) async {
    for (final rule in await _getAll()) {
      if (rule.stableKey == stableKey) return rule;
    }
    return null;
  }

  Future<List<CloudEpisodeMatchRule>> getBySource(String sourceId) async {
    return (await _getAll())
        .where((rule) => rule.sourceId == sourceId)
        .toList(growable: false);
  }

  Future<void> upsert(CloudEpisodeMatchRule rule) {
    return replaceItems(
      targetKeys: <String>{rule.stableKey},
      replacements: <CloudEpisodeMatchRule>[rule],
    );
  }

  Future<void> remove(String stableKey) {
    return replaceItems(
      targetKeys: <String>{stableKey},
      replacements: const <CloudEpisodeMatchRule>[],
    );
  }

  Future<void> replaceItems({
    required Set<String> targetKeys,
    required Iterable<CloudEpisodeMatchRule> replacements,
    Map<String, CloudEpisodeMatchRule>? expectedRules,
    Set<String> verifyKeys = const {},
    Future<void> Function()? commit,
  }) {
    return _lock.synchronized(() async {
      final original = await _storage.read();
      final byKey = <String, CloudEpisodeMatchRule>{};
      final next = <Map<String, Object?>>[];
      for (final json in original) {
        try {
          final rule = CloudEpisodeMatchRule.fromJson(json);
          byKey[rule.stableKey] = rule;
          if (targetKeys.contains(rule.stableKey)) continue;
        } on Object {
          // 局部更新不能顺便清除暂时无法读取的其他规则。
        }
        next.add(json);
      }
      if (expectedRules != null) {
        if ({...targetKeys, ...verifyKeys}
            .any((key) => byKey[key] != expectedRules[key])) {
          throw StateError('手动匹配规则已变化，请重新打开剧集匹配');
        }
      }
      final seen = <String>{};
      for (final replacement in replacements) {
        if (!targetKeys.contains(replacement.stableKey) ||
            !seen.add(replacement.stableKey)) {
          throw StateError('匹配规则重复或超出所选文件范围');
        }
        next.add(replacement.toJson());
      }
      if (targetKeys.isEmpty || sameCloudValue(original, next)) {
        await commit?.call();
        return;
      }
      await writeCloudMatch(
        read: _storage.read,
        write: _storage.write,
        original: original,
        updated: next,
        commit: commit,
      );
    });
  }

  Future<List<CloudEpisodeMatchRule>> _getAll() async {
    final result = <CloudEpisodeMatchRule>[];
    for (final json in await _storage.read()) {
      try {
        result.add(CloudEpisodeMatchRule.fromJson(json));
      } on Object {
        // 单条规则损坏时保留其他视频的手动匹配。
      }
    }
    return result;
  }

}

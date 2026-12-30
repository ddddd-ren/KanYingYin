import 'package:flutter/foundation.dart';
import 'package:kanyingyin/features/settings/application/typed_settings.dart';
import 'package:kanyingyin/services/cloud/cloud_media_library.dart';
import 'package:kanyingyin/services/cloud/cloud_playback_resolver.dart';
import 'package:kanyingyin/services/cloud/cloud_video_info.dart';
import 'package:synchronized/synchronized.dart';

/// 播放器和海报墙共享同一设置实例的缓存，不改动扫描索引和播放记录。
class CloudVideoInfoRepository extends ChangeNotifier {
  CloudVideoInfoRepository._(this._settings);
  static final _instances = Expando<CloudVideoInfoRepository>();
  factory CloudVideoInfoRepository(TypedSettings settings) =>
      _instances[settings] ??= CloudVideoInfoRepository._(settings);

  final TypedSettings _settings;
  final _lock = Lock();
  static const capacity = 2048;
  final _keys = Expando<String>();
  late final _records = _load();

  Map<String, CloudVideoInfo> _load() {
    final records = <String, CloudVideoInfo>{};
    try {
      final saved = _settings.readRaw(SettingBoxKey.cloudVideoInfo);
      if (saved is Map<Object?, Object?>) {
        final digest = RegExp(r'^[a-f0-9]{64}$');
        for (final entry in saved.entries) {
          final key = entry.key;
          final data = entry.value;
          if (key is! String ||
              !digest.hasMatch(key) ||
              data is! Map<Object?, Object?>) {
            continue;
          }
          final info = CloudVideoInfo.fromJson(data);
          if (!info.isEmpty) records[key] = info;
          if (records.length >= capacity) break;
        }
      }
    } on Object {
      // 缓存不可用时，仍可按文件名展示并正常播放。
    }
    return records;
  }

  CloudVideoInfo? lookup(MediaLibraryEpisode episode) {
    if (_records.isEmpty || episode.remotePath == null) return null;
    final key = _keys[episode] ??= cloudVideoInfoKey(cloudVideoTarget(episode));
    return _records[key];
  }

  Future<void> save(CloudPlaybackTarget target, CloudVideoInfo info) async {
    if (info.isEmpty || target.remotePath.isEmpty || target.sourceId.isEmpty) {
      return;
    }
    final key = cloudVideoInfoKey(target);
    await _lock.synchronized(() async {
      final old = _records[key];
      final merged = info.fillMissing(old);
      if (mapEquals(old?.toJson(), merged.toJson())) return;
      final next = Map.of(_records)..remove(key);
      next[key] = merged;
      if (next.length > capacity) next.remove(next.keys.first);
      await _settings.write(SettingBoxKey.cloudVideoInfo, {
        for (final item in next.entries) item.key: item.value.toJson(),
      });
      _records
        ..clear()
        ..addAll(next);
      notifyListeners();
    });
  }
}

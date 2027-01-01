enum PlayerColorProfile { automatic, hdrPassthrough, hdrToSdr }

/// Windows 嵌入式渲染器无法直接还原 Profile 5 的 IPT 色彩。
/// 先用随播放器分发的 libplacebo 消费逐帧元数据，再交给原视频纹理。
class PlayerDolbyVisionMapper {
  PlayerDolbyVisionMapper({
    required this.read,
    required this.command,
    required this.isCurrent,
    required this.hdr,
    this.delay = Future<void>.delayed,
  });

  final Future<String> Function(String) read;
  final Future<void> Function(List<String>) command;
  final bool Function() isCurrent;
  final bool hdr;
  final Future<void> Function(Duration) delay;
  bool _attempted = false;
  bool _installed = false;
  Future<void> _pending = Future.value();
  static const _label = '@kyy-dovi';
  static const _filter = '$_label:lavfi=[libplacebo=apply_dolbyvision=1:';

  String get filter => hdr
      ? '${_filter}colorspace=bt2020nc:color_primaries=bt2020:color_trc=smpte2084:range=tv:format=yuv420p10le]'
      : '${_filter}colorspace=bt709:color_primaries=bt709:color_trc=bt709:range=tv:format=yuv420p10le]';

  Future<bool?> update({String? matrix, String? levels, String? gamma}) {
    final result = _pending.then((_) => _update(matrix, levels, gamma));
    _pending = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  Future<bool?> _update(String? matrix, String? levels, String? gamma) async {
    if (!isCurrent() || matrix == null || matrix == 'unknown') return null;
    final dolby = matrix == 'dolbyvision' || matrix == 'dolby-vision';
    if (!dolby && !_installed) return null;
    final profile = dolby
        ? int.tryParse(await read('current-tracks/video/dolby-vision-profile'))
        : null;
    if (!isCurrent()) return null;
    final needsMapping = dolby &&
        (profile == 5 ||
            (profile == null && levels == 'full' && gamma == 'pq'));
    if (!needsMapping) {
      if (_installed) await _remove();
      _attempted = false;
      return null;
    }
    if (_attempted) return null;
    _attempted = true;
    try {
      await command(['vf', 'add', filter]);
      _installed = true;
      // 接受 vf 命令不代表滤镜已成功初始化，必须核对实际输出。
      for (var i = 0; i < 40 && isCurrent(); i++) {
        await delay(const Duration(milliseconds: 150));
        if (!isCurrent()) return null;
        final output = await read('video-out-params/colormatrix');
        if (output == (hdr ? 'bt.2020-ncl' : 'bt.709') &&
            isCurrent() &&
            await read('video-out-params/primaries') ==
                (hdr ? 'bt.2020' : 'bt.709') &&
            isCurrent() &&
            await read('video-out-params/gamma') == (hdr ? 'pq' : 'bt.1886') &&
            isCurrent()) {
          return true;
        }
      }
    } on Object {
      // 图形驱动不可用时只撤销本次添加的滤镜，不清空其他用户滤镜。
    }
    if (!isCurrent()) return null;
    await _remove();
    return false;
  }

  Future<void> _remove() async {
    if (!_installed || !isCurrent()) return;
    _installed = false;
    try {
      await command(['vf', 'remove', _label]);
    } on Object {
      // 驱动拒绝初始化时 mpv 可能已经移除了滤镜。
    }
  }
}

extension PlayerColorProfileParsing on PlayerColorProfile {
  String get storageValue => name;

  String get label => switch (this) {
        PlayerColorProfile.automatic => '自动',
        PlayerColorProfile.hdrPassthrough => 'HDR 直通',
        PlayerColorProfile.hdrToSdr => 'HDR 转 SDR',
      };

  String get description => switch (this) {
        PlayerColorProfile.automatic => '跟随视频和设备默认色彩处理',
        PlayerColorProfile.hdrPassthrough => '电视支持 HDR 时保留 HDR 输出',
        PlayerColorProfile.hdrToSdr => '将 HDR 映射为 SDR，适合普通显示器',
      };

  static PlayerColorProfile fromStorage(String value) => switch (value) {
        'hdrPassthrough' => PlayerColorProfile.hdrPassthrough,
        'hdrToSdr' => PlayerColorProfile.hdrToSdr,
        _ => PlayerColorProfile.automatic,
      };
}

class PlayerColorDecision {
  const PlayerColorDecision({
    required this.requested,
    required this.effective,
    required this.properties,
    this.fallbackReason,
  });

  final PlayerColorProfile requested;
  final PlayerColorProfile effective;
  final Map<String, String> properties;
  final String? fallbackReason;

  bool get isFallback => fallbackReason != null;
}

class PlayerColorProfilePolicy {
  const PlayerColorProfilePolicy._();

  static PlayerColorDecision resolve(
    PlayerColorProfile profile, {
    required bool hdrOutputSupported,
  }) {
    if (profile == PlayerColorProfile.hdrPassthrough && !hdrOutputSupported) {
      return const PlayerColorDecision(
        requested: PlayerColorProfile.hdrPassthrough,
        effective: PlayerColorProfile.automatic,
        properties: <String, String>{},
        fallbackReason: '当前设备未报告 HDR 输出能力',
      );
    }
    return PlayerColorDecision(
      requested: profile,
      effective: profile,
      properties: _propertiesFor(profile),
    );
  }

  static Map<String, String> _propertiesFor(PlayerColorProfile profile) {
    return switch (profile) {
      PlayerColorProfile.automatic => const <String, String>{},
      PlayerColorProfile.hdrPassthrough => const <String, String>{
          'target-colorspace-hint': 'yes',
        },
      PlayerColorProfile.hdrToSdr => const <String, String>{
          'tone-mapping': 'bt.2390',
          'target-prim': 'bt.709',
          'target-trc': 'bt.1886',
          'target-peak': '100',
        },
    };
  }
}

typedef PlayerColorPropertySetter = Future<void> Function(
  String property,
  String value,
);

class PlayerColorProfileApplier {
  const PlayerColorProfileApplier(this._setProperty);

  final PlayerColorPropertySetter _setProperty;

  static const Map<String, String> _automaticValues = <String, String>{
    'target-colorspace-hint': 'no',
    'tone-mapping': 'auto',
    'target-prim': 'auto',
    'target-trc': 'auto',
    'target-peak': 'auto',
  };

  Future<PlayerColorDecision> apply(
    PlayerColorProfile profile, {
    required bool hdrOutputSupported,
  }) async {
    final decision = PlayerColorProfilePolicy.resolve(
      profile,
      hdrOutputSupported: hdrOutputSupported,
    );
    if (decision.properties.isEmpty) return decision;

    try {
      for (final property in decision.properties.entries) {
        await _setProperty(property.key, property.value);
      }
      return decision;
    } on Object catch (error) {
      for (final property in _automaticValues.entries) {
        try {
          await _setProperty(property.key, property.value);
        } on Object {
          // 某个重置属性不受当前 libmpv 支持时继续恢复其他属性。
        }
      }
      return PlayerColorDecision(
        requested: profile,
        effective: PlayerColorProfile.automatic,
        properties: const <String, String>{},
        fallbackReason: '播放器不支持所选色彩方案：${error.runtimeType}',
      );
    }
  }
}

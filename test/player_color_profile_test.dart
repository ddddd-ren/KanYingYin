import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/features/player/application/player_color_profile.dart';

void main() {
  test('只有杜比视界 P5 使用兼容转换，不重复挂载或影响 HDR10、P8 和 SDR', () async {
    final calls = <List<String>>[];
    var profile = '5';
    final mapper = PlayerDolbyVisionMapper(
        read: (key) async => key.contains('profile')
            ? profile
            : key.endsWith('gamma')
                ? 'bt.1886'
                : 'bt.709',
        command: (args) async => calls.add(args),
        delay: (_) async {},
        hdr: false,
        isCurrent: () => true);
    expect(await mapper.update(matrix: 'bt.709'), isNull);
    expect(await mapper.update(matrix: 'bt.2020-ncl', gamma: 'pq'), isNull);
    expect(
        await mapper.update(matrix: 'dolbyvision', levels: 'full', gamma: 'pq'),
        isTrue);
    await mapper.update(matrix: 'dolbyvision', levels: 'full', gamma: 'pq');
    expect(calls, hasLength(1));
    expect(calls.single.last, contains('apply_dolbyvision=1:colorspace=bt709'));
    profile = '8';
    await mapper.update(matrix: 'dolbyvision', levels: 'full', gamma: 'pq');
    expect(calls.last, ['vf', 'remove', '@kyy-dovi']);
    await mapper.update(matrix: 'bt.709');
    expect(calls, hasLength(2));
  });

  test('P5 直通选择 PQ，输出核对失败回退且不循环重试', () async {
    final calls = <List<String>>[];
    final mapper = PlayerDolbyVisionMapper(
        read: (key) async => key.contains('profile') ? '5' : 'dolbyvision',
        command: (args) async => calls.add(args),
        delay: (_) async {},
        hdr: true,
        isCurrent: () => true);
    expect(await mapper.update(matrix: 'dolbyvision'), isFalse);
    expect(calls.first.last, contains('color_trc=smpte2084'));
    expect(calls.last, ['vf', 'remove', '@kyy-dovi']);
    expect(await mapper.update(matrix: 'dolbyvision'), isNull);
    expect(calls, hasLength(2));
  });

  test('切集后丢弃延迟到达的 P5 轨道信息，不修改新的播放器', () async {
    var active = true;
    final calls = <List<String>>[];
    final mapper = PlayerDolbyVisionMapper(
      read: (_) async {
        active = false;
        return '5';
      },
      command: (args) async => calls.add(args),
      isCurrent: () => active,
      hdr: false,
    );
    expect(await mapper.update(matrix: 'dolbyvision'), isNull);
    expect(calls, isEmpty);
  });

  test('无法读取档次时仅兼容全范围 PQ 杜比视界，核对输出原色', () async {
    final calls = <List<String>>[];
    final mapper = PlayerDolbyVisionMapper(
      read: (key) async => switch (key) {
        'video-out-params/colormatrix' => 'bt.709',
        'video-out-params/primaries' => 'bt.2020',
        'video-out-params/gamma' => 'bt.1886',
        _ => '',
      },
      command: (args) async {
        calls.add(args);
        if (args[1] == 'remove') throw StateError('滤镜已经卸载');
      },
      isCurrent: () => true,
      hdr: false,
      delay: (_) async {},
    );
    expect(
        await mapper.update(
            matrix: 'dolbyvision', levels: 'limited', gamma: 'pq'),
        isNull);
    expect(calls, isEmpty);
    expect(
        await mapper.update(matrix: 'dolbyvision', levels: 'full', gamma: 'pq'),
        isFalse);
    expect(calls, hasLength(2));
  });

  test('自动方案不覆盖源视频色彩属性', () {
    final decision = PlayerColorProfilePolicy.resolve(
      PlayerColorProfile.automatic,
      hdrOutputSupported: true,
    );

    expect(decision.effective, PlayerColorProfile.automatic);
    expect(decision.properties, isEmpty);
    expect(decision.isFallback, isFalse);
  });

  test('HDR 直通只在设备报告 HDR 输出时启用', () {
    final supported = PlayerColorProfilePolicy.resolve(
      PlayerColorProfile.hdrPassthrough,
      hdrOutputSupported: true,
    );
    final unsupported = PlayerColorProfilePolicy.resolve(
      PlayerColorProfile.hdrPassthrough,
      hdrOutputSupported: false,
    );

    expect(supported.properties['target-colorspace-hint'], 'yes');
    expect(supported.effective, PlayerColorProfile.hdrPassthrough);
    expect(unsupported.effective, PlayerColorProfile.automatic);
    expect(unsupported.fallbackReason, isNotEmpty);
  });

  test('HDR 转 SDR 使用 BT.709 和 BT.2390 映射', () {
    final decision = PlayerColorProfilePolicy.resolve(
      PlayerColorProfile.hdrToSdr,
      hdrOutputSupported: false,
    );

    expect(decision.effective, PlayerColorProfile.hdrToSdr);
    expect(decision.properties, <String, String>{
      'tone-mapping': 'bt.2390',
      'target-prim': 'bt.709',
      'target-trc': 'bt.1886',
      'target-peak': '100',
    });
  });

  test('无效存储值回退自动方案', () {
    expect(
      PlayerColorProfileParsing.fromStorage('unknown'),
      PlayerColorProfile.automatic,
    );
    expect(
      PlayerColorProfile.hdrToSdr.storageValue,
      'hdrToSdr',
    );
  });

  test('libmpv 属性不受支持时恢复自动方案且不抛出', () async {
    final calls = <String>[];
    final applier = PlayerColorProfileApplier((property, value) async {
      calls.add('$property=$value');
      if (property == 'target-trc' && value == 'bt.1886') {
        throw UnsupportedError(property);
      }
    });

    final decision = await applier.apply(
      PlayerColorProfile.hdrToSdr,
      hdrOutputSupported: false,
    );

    expect(decision.effective, PlayerColorProfile.automatic);
    expect(decision.fallbackReason, contains('UnsupportedError'));
    expect(calls, contains('tone-mapping=auto'));
    expect(calls, contains('target-prim=auto'));
  });
}

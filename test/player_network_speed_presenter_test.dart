import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/features/player/presentation/player_network_speed_presenter.dart';

void main() {
  test('115 线路使用实际倍速换算剩余缓存，跳转或空闲时不产生负数', () {
    expect(
        PlayerNetworkSpeedPresenter.present(9437184,
            route: '115 直连', buffered: const Duration(seconds: 15), speed: 1.5),
        '115 直连 · 网速 9.0 MB/s · 缓存 10 秒');
    expect(
        PlayerNetworkSpeedPresenter.present(null,
            route: '服务器 OpenList 中转',
            buffered: const Duration(seconds: -1),
            speed: 0),
        '服务器 OpenList 中转 · 网速 0.0 MB/s · 缓存 0 秒');
  });

  test('有效中转速度格式化为 MB 每秒', () {
    final result = PlayerNetworkSpeedPresenter.present(
      4.3 * 1024 * 1024,
    );

    expect(result, '网速 4.3 MB/s');
  });

  test('无效中转速度不展示', () {
    expect(PlayerNetworkSpeedPresenter.present(null), isNull);

    for (final speed in <double>[
      0,
      -1,
      double.nan,
      double.infinity,
      double.negativeInfinity,
    ]) {
      expect(
        PlayerNetworkSpeedPresenter.present(speed),
        isNull,
        reason: '$speed 不应生成网速文字',
      );
    }
  });
}

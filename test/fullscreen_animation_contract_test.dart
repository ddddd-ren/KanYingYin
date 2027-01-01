import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Windows 全屏过渡使用非阻塞原生定时器和缓动', () {
    final source =
        File('windows/runner/fullscreen_utils.cpp').readAsStringSync();

    expect(source, contains('DwmGetCompositionTimingInfo'));
    expect(source, contains('DwmRegisterThumbnail'));
    expect(source, contains('DwmUnregisterThumbnail'));
    expect(source, contains('preview.Update(next)'));
    expect(source, contains('waiting_for_frame'));
    final channel =
        File('windows/runner/platform_channels.cpp').readAsStringSync();
    expect(channel, contains('SetNextFrameCallback'));
    expect(channel, contains('ForceRedraw'));
    expect(channel, contains('FullscreenUtils::LastReport()'));
    expect(source, contains('CREATE_WAITABLE_TIMER_HIGH_RESOLUTION'));
    expect(source, contains('pending.exchange(true)'));
    expect(source, contains('EqualRect(&last_rect, &next)'));
    expect(source, contains('QueryPerformanceCounter'));
    expect(source, isNot(contains('SetTimer(window, kTransitionTimerId, 16')));
    expect(source, contains('std::pow(-2.0 * linear + 2.0'));
    expect(source, contains('SWP_NOACTIVATE | SWP_NOOWNERZORDER'));
    expect(source, isNot(contains('Sleep(')));
  });
}

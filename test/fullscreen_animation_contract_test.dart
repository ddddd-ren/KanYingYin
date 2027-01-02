import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Windows 只提交一次窗口目标尺寸，不创建预览窗或等待额外帧', () {
    final source =
        File('windows/runner/fullscreen_utils.cpp').readAsStringSync();
    final channel =
        File('windows/runner/platform_channels.cpp').readAsStringSync();

    expect('::SetWindowPos('.allMatches(source), hasLength(1));
    for (final token in [
      'DwmRegisterThumbnail',
      'CreateWindowEx',
      'SetTimer(',
      'CreateWaitableTimer',
      'WaitForSingleObject',
      'Sleep(',
      'SetNextFrameCallback',
      'ForceRedraw',
    ]) {
      expect('$source\n$channel'.contains(token), isFalse, reason: token);
    }
    expect(source, contains('SWP_FRAMECHANGED'));
    expect(channel, contains('fullscreen_failed'));
  });

  test('全屏时优先铺满客户区，退出后恢复原有标题栏处理', () {
    final runner = File('windows/runner/flutter_window.cpp').readAsStringSync();
    final frame = runner.indexOf('message == WM_NCCALCSIZE');
    expect(frame, isNonNegative);
    expect(frame, lessThan(runner.indexOf('HandleTopLevelWindowProc(')));
    expect(runner, contains('fullscreen_.is_fullscreen()'));
  });
}

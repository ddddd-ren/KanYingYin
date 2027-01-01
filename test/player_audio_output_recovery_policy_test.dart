import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/features/player/application/player_audio_output_recovery_policy.dart';
import 'package:media_kit/media_kit.dart';

void main() {
  group('PlayerAudioOutputRecoveryPolicy', () {
    test('仅 Windows 对 WASAPI 不支持格式错误尝试一次立体声回退', () {
      final policy = PlayerAudioOutputRecoveryPolicy();

      expect(
        policy.shouldAttemptStereoFallback(
          'AUDCLNT_E_UNSUPPORTED_FORMAT',
          isWindows: false,
        ),
        isFalse,
      );
      expect(
        policy.shouldAttemptStereoFallback(
          'AUDCLNT_E_UNSUPPORTED_FORMAT',
          isWindows: true,
        ),
        isTrue,
      );
      expect(
        policy.shouldAttemptStereoFallback(
          'AUDCLNT_E_UNSUPPORTED_FORMAT',
          isWindows: true,
        ),
        isFalse,
      );
    });

    test('识别 WASAPI HRESULT 数值并忽略普通音频解码错误', () {
      final policy = PlayerAudioOutputRecoveryPolicy();

      expect(
        policy.shouldAttemptStereoFallback(
          'WASAPI failed with HRESULT 0x88890008',
          isWindows: true,
        ),
        isTrue,
      );
      policy.reset();
      expect(
        policy.shouldAttemptStereoFallback(
          'Error decoding audio frame',
          isWindows: true,
        ),
        isFalse,
      );
    });

    test('上层错误为通用文本时关联最近的 WASAPI 格式错误日志', () {
      final policy = PlayerAudioOutputRecoveryPolicy();
      final now = DateTime.utc(2026, 12, 31);
      policy.recordLog(
        const PlayerLog(
          prefix: 'ao/wasapi',
          level: 'error',
          text: 'Initialize failed: AUDCLNT_E_UNSUPPORTED_FORMAT',
        ),
        now: now,
      );

      expect(
        policy.shouldAttemptStereoFallback(
          'Error opening/initializing the selected audio device',
          isWindows: true,
          now: now.add(const Duration(milliseconds: 100)),
        ),
        isTrue,
      );
    });

    test('忽略非音频输出日志和过期的 WASAPI 错误日志', () {
      final policy = PlayerAudioOutputRecoveryPolicy();
      final now = DateTime.utc(2026, 12, 31);
      policy.recordLog(
        const PlayerLog(
          prefix: 'ad',
          level: 'error',
          text: 'AUDCLNT_E_UNSUPPORTED_FORMAT',
        ),
        now: now,
      );
      policy.recordLog(
        const PlayerLog(
          prefix: 'ao/wasapi',
          level: 'error',
          text: 'AUDCLNT_E_UNSUPPORTED_FORMAT',
        ),
        now: now,
      );

      expect(
        policy.shouldAttemptStereoFallback(
          'Error opening audio device',
          isWindows: true,
          now: now.add(const Duration(seconds: 2)),
        ),
        isFalse,
      );
    });

    test('更换媒体后允许再次尝试', () {
      final policy = PlayerAudioOutputRecoveryPolicy();
      expect(
        policy.shouldAttemptStereoFallback(
          'AUDCLNT_E_UNSUPPORTED_FORMAT',
          isWindows: true,
        ),
        isTrue,
      );
      policy.reset();
      expect(
        policy.shouldAttemptStereoFallback(
          'AUDCLNT_E_UNSUPPORTED_FORMAT',
          isWindows: true,
        ),
        isTrue,
      );
    });
  });
}

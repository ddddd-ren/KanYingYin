import 'dart:collection';

import 'package:media_kit/media_kit.dart';

class PlayerAudioOutputRecoveryPolicy {
  PlayerAudioOutputRecoveryPolicy({
    this.correlationWindow = const Duration(seconds: 2),
  });

  static const String exclusiveOutputProperty = 'audio-exclusive';
  static const String exclusiveOutputDisabled = 'no';
  static const String channelLayoutProperty = 'audio-channels';
  static const String fallbackChannelLayout = 'stereo';
  static const List<String> reloadAudioCommand = <String>['audio-reload'];

  final Duration correlationWindow;
  final Queue<DateTime> _unsupportedFormatLogs = Queue<DateTime>();
  bool _fallbackAttempted = false;

  void recordLog(PlayerLog log, {DateTime? now}) {
    if (log.level.toLowerCase() != 'error' ||
        !log.prefix.toLowerCase().startsWith('ao') ||
        !_isUnsupportedFormat(log.text)) {
      return;
    }
    final timestamp = now ?? DateTime.now();
    _prune(timestamp);
    _unsupportedFormatLogs.add(timestamp);
  }

  bool shouldAttemptStereoFallback(
    String error, {
    required bool isWindows,
    DateTime? now,
  }) {
    if (!isWindows || _fallbackAttempted) return false;
    final timestamp = now ?? DateTime.now();
    _prune(timestamp);
    if (!_isUnsupportedFormat(error) && _unsupportedFormatLogs.isEmpty) {
      return false;
    }
    _fallbackAttempted = true;
    return true;
  }

  void reset() {
    _unsupportedFormatLogs.clear();
    _fallbackAttempted = false;
  }

  void _prune(DateTime now) {
    while (_unsupportedFormatLogs.isNotEmpty &&
        now.difference(_unsupportedFormatLogs.first) >= correlationWindow) {
      _unsupportedFormatLogs.removeFirst();
    }
  }

  bool _isUnsupportedFormat(String value) {
    final normalized = value.toLowerCase();
    return normalized.contains('audclnt_e_unsupported_format') ||
        RegExp(r'\b0x0*88890008\b').hasMatch(normalized);
  }
}

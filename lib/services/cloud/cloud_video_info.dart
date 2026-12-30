import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:kanyingyin/services/cloud/cloud_media_library.dart';
import 'package:kanyingyin/services/cloud/cloud_playback_resolver.dart';
import 'package:media_kit/media_kit.dart';

enum CloudVideoRange { sdr, hdr, dolbyVision }

/// 只保存原始视频流能够证明的技术参数，未知值不参与覆盖。
class CloudVideoInfo {
  const CloudVideoInfo({
    this.width,
    this.height,
    this.codec,
    this.bitDepth,
    this.range,
    this.hasAac,
  });

  final int? width;
  final int? height;
  final String? codec;
  final int? bitDepth;
  final CloudVideoRange? range;

  /// 音轨暂未列出或编码不全时保留未知状态，不覆盖文件名中的 AAC。
  final bool? hasAac;
  bool get hasDimensions => width != null && height != null;
  bool get isEmpty =>
      !hasDimensions &&
      codec == null &&
      bitDepth == null &&
      range == null &&
      hasAac == null;

  static const _codecs = {
    'h264': 'H264',
    'avc': 'H264',
    'avc1': 'H264',
    'hevc': 'H265',
    'h265': 'H265',
    'hev1': 'H265',
    'hvc1': 'H265',
    'av1': 'AV1',
    'vp9': 'VP9',
    'vp8': 'VP8',
    'mpeg2video': 'MPEG-2',
    'mpeg4': 'MPEG-4',
    'vc1': 'VC-1',
  };
  static int? _dimension(int? value) =>
      value != null && value > 0 && value <= 65536 ? value : null;

  static bool? _hasAac(Iterable<AudioTrack> tracks) {
    var known = false;
    var incomplete = false;
    for (final track in tracks) {
      if (track.uri || track.id == 'auto' || track.id == 'no') continue;
      final codec = track.codec?.trim().toLowerCase();
      if (codec == 'aac' || codec == 'aac_latm') return true;
      if (codec == null || codec.isEmpty || codec == 'unknown') {
        incomplete = true;
      } else {
        known = true;
      }
    }
    return known && !incomplete ? false : null;
  }

  static int? _depth(String? pixelFormat) {
    final format = pixelFormat?.toLowerCase() ?? '';
    if (const {'nv12', 'nv21', 'yuyv422', 'uyvy422'}.contains(format)) {
      return 8;
    }
    final match = RegExp(
      r'^(?:yuva?j?\d{3}p|gbrap|gbrp|p[024])(?:0?(10|12|16)(?:le|be)?)?$',
    ).firstMatch(format);
    if (match == null) return null;
    return int.tryParse(match.group(1) ?? '') ?? 8;
  }

  /// mpv 可能为缺失的传递函数补一个显示默认值，优先读取原始解码参数。
  static Future<CloudVideoInfo> capture(Player player) async {
    final state = player.state;
    final native = player.platform;
    if (native is! NativePlayer) return CloudVideoInfo.fromPlayer(state);
    final gamma = await native.getProperty('video-dec-params/gamma');
    final matrix = await native.getProperty('video-dec-params/colormatrix');
    final trackId = state.track.video.id == 'auto'
        ? await native.getProperty('vid')
        : state.track.video.id;
    return CloudVideoInfo.fromPlayer(state,
        originalGamma: gamma, originalMatrix: matrix, trackId: trackId);
  }

  factory CloudVideoInfo.fromPlayer(PlayerState state,
      {String? originalGamma, String? originalMatrix, String? trackId}) {
    final params = state.videoParams;
    final selected =
        trackId?.isNotEmpty == true ? trackId : state.track.video.id;
    final video = state.tracks.video
        .where((item) =>
            item.id != 'auto' &&
            item.id != 'no' &&
            item.image != true &&
            item.albumart != true)
        .toList();
    final track = video.where((v) => v.id == selected).firstOrNull ??
        (selected == 'auto' && video.length == 1 ? video.single : null);
    if (track == null) return const CloudVideoInfo();
    final dimensions =
        _dimension(params.w) != null && _dimension(params.h) != null;
    final dolby = [originalMatrix, params.colormatrix].any((matrix) =>
        const {'dolbyvision', 'dolby-vision'}.contains(matrix?.toLowerCase()));
    final gamma = (originalGamma ?? params.gamma)?.toLowerCase();
    final range = dolby
        ? CloudVideoRange.dolbyVision
        : switch (gamma) {
            'pq' || 'hlg' || 'st2084' || 'smpte2084' => CloudVideoRange.hdr,
            'bt.1886' ||
            'bt.709' ||
            'srgb' ||
            'gamma2.2' ||
            'gamma2.4' =>
              CloudVideoRange.sdr,
            _ => null,
          };
    return CloudVideoInfo(
      width: dimensions ? params.w : _dimension(track.w),
      height: dimensions ? params.h : _dimension(track.h),
      codec: _codecs[track.codec?.toLowerCase()],
      bitDepth: _depth(params.hwPixelformat) ?? _depth(params.pixelformat),
      range: range,
      hasAac: _hasAac(state.tracks.audio),
    );
  }

  CloudVideoInfo fillMissing(CloudVideoInfo? previous) => CloudVideoInfo(
        width: hasDimensions ? width : previous?.width,
        height: hasDimensions ? height : previous?.height,
        codec: codec ?? previous?.codec,
        bitDepth: bitDepth ?? previous?.bitDepth,
        range: range ?? previous?.range,
        hasAac: hasAac ?? previous?.hasAac,
      );

  Map<String, Object> toJson() => {
        if (hasDimensions) 'w': width!,
        if (hasDimensions) 'h': height!,
        if (codec != null) 'codec': codec!,
        if (bitDepth != null) 'depth': bitDepth!,
        if (range != null) 'range': range!.name,
        if (hasAac != null) 'aac': hasAac!,
      };

  factory CloudVideoInfo.fromJson(Map<Object?, Object?> value) =>
      CloudVideoInfo(
        width: value['w'] is int ? _dimension(value['w'] as int) : null,
        height: value['h'] is int ? _dimension(value['h'] as int) : null,
        codec:
            _codecs.values.where((item) => item == value['codec']).firstOrNull,
        bitDepth:
            const [8, 10, 12, 16].where((d) => d == value['depth']).firstOrNull,
        range: CloudVideoRange.values
            .where((r) => r.name == value['range'])
            .firstOrNull,
        hasAac: value['aac'] is bool ? value['aac'] as bool : null,
      );
}

/// 以原文件身份和修订信息隔离同名文件，不持久化网盘地址、路径或请求头。
String cloudVideoInfoKey(CloudPlaybackTarget target) => sha256
    .convert(
      utf8.encode(jsonEncode([
        target.sourceId,
        target.remoteId.isEmpty ? target.remotePath : target.remoteId,
        target.remotePath,
        target.size ?? 0,
        target.modifiedAt?.microsecondsSinceEpoch,
      ])),
    )
    .toString();

CloudPlaybackTarget cloudVideoTarget(MediaLibraryEpisode episode) =>
    CloudPlaybackTarget(
      sourceId: episode.sourceId,
      remoteId: episode.remoteId ?? '',
      remotePath: episode.remotePath!,
      stableId:
          '${episode.sourceId}:${episode.remoteId ?? ''}:${episode.remotePath}',
      title: episode.name,
      episodeNumber: episode.episodeNumber,
      size: episode.size,
      modifiedAt: episode.modifiedAt,
    );

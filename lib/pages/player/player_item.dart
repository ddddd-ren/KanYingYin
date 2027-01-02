import 'dart:async';
import 'package:kanyingyin/utils/window_utils.dart';
import 'package:kanyingyin/pages/player/widgets/stream_diagnostics_tile.dart';
import 'package:file_picker/file_picker.dart';
import 'package:audio_video_progress_bar/audio_video_progress_bar.dart';
import 'package:kanyingyin/pages/player/player_item_panel.dart';
import 'package:kanyingyin/pages/player/smallest_player_item_panel.dart';
import 'package:kanyingyin/utils/constants.dart';
import 'package:kanyingyin/utils/logger.dart';
import 'package:kanyingyin/utils/utils.dart';
import 'package:kanyingyin/utils/pip_utils.dart';
import 'package:flutter/services.dart';
import 'package:flutter/gestures.dart';
import 'package:kanyingyin/pages/player/player_controller.dart';
import 'package:kanyingyin/pages/player/models/embedded_track_info.dart';
import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_mobx/flutter_mobx.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kanyingyin/features/settings/application/typed_settings.dart';
import 'package:kanyingyin/pages/video/video_page_controller_interface.dart';
import 'package:window_manager/window_manager.dart';
import 'package:kanyingyin/bean/dialog/dialog_helper.dart';
import 'package:kanyingyin/pages/player/player_item_surface.dart';
import 'package:mobx/mobx.dart' as mobx;
import 'package:kanyingyin/services/audio_controller.dart';
import 'package:kanyingyin/services/local_subtitle_importer.dart';
import 'package:kanyingyin/pages/player/widgets/player_gestures.dart';
import 'package:kanyingyin/pages/player/widgets/subtitle_settings_overlay.dart';
import 'package:kanyingyin/pages/player/widgets/track_language_confirmation_dialog.dart';
import 'package:kanyingyin/features/player/presentation/player_overlay_coordinator.dart';
import 'package:kanyingyin/features/player/presentation/fullscreen_controls.dart';
import 'package:kanyingyin/features/player/presentation/player_shortcut_handler.dart';
import 'package:kanyingyin/features/player/presentation/tv_remote_key_policy.dart';
import 'package:kanyingyin/features/player/presentation/player_exit_coordinator.dart';
import 'package:kanyingyin/features/player/application/anime4k_policy.dart';
import 'package:kanyingyin/features/player/application/player_bookmark.dart';
import 'package:kanyingyin/features/player/application/player_chapter.dart';
import 'package:kanyingyin/features/player/application/player_timeline_segments.dart';
import 'package:kanyingyin/features/player/presentation/player_timeline_segment_editor.dart';
import 'package:kanyingyin/features/player/application/player_audio_service_coordinator.dart';
import 'package:kanyingyin/pages/player/widgets/anime4k_confirm_dialog.dart';
import 'package:path/path.dart' as p;
import 'package:kanyingyin/platform/app_platform.dart';
import 'package:kanyingyin/platform/app_platform_io.dart';

class PlayerItem extends StatefulWidget {
  const PlayerItem({
    super.key,
    required this.openMenu,
    required this.closeMenu,
    required this.locateEpisode,
    required this.changeEpisode,
    required this.onBackPressed,
    required this.keyboardFocus,
    required this.pauseForTimedShutdown,
    required this.exitCoordinator,
    this.disableAnimations = false,
    this.capabilities,
  });

  final VoidCallback openMenu;
  final VoidCallback closeMenu;
  final VoidCallback locateEpisode;
  final Future<void> Function(int episode, {int currentRoad, int offset})
      changeEpisode;
  final void Function(BuildContext) onBackPressed;
  final FocusNode keyboardFocus;
  final bool disableAnimations;
  final VoidCallback pauseForTimedShutdown;
  final PlayerExitCoordinator exitCoordinator;
  final AppPlatformCapabilities? capabilities;

  @override
  State<PlayerItem> createState() => PlayerItemState();
}

class PlayerItemState extends State<PlayerItem>
    with
        WindowListener,
        WidgetsBindingObserver,
        SingleTickerProviderStateMixin {
  final TypedSettings setting = Modular.get<TypedSettings>();
  late final PlayerBookmarkRepository _bookmarkRepository =
      PlayerBookmarkRepository(
    TypedSettingsPlayerBookmarkStorage(setting),
  );
  String? _bookmarkSheetMediaKey;
  List<PlayerChapter> _bookmarkSheetChapters = const [];
  final PlayerController playerController = Modular.get<PlayerController>();
  final IVideoPageController videoPageController =
      Modular.get<IVideoPageController>();
  late final PlayerAudioServiceCoordinator _audioServiceCoordinator =
      PlayerAudioServiceCoordinator(
    service: AudioControllerPlayerAudioService(AudioController()),
  );
  late PlayerShortcutHandler _shortcutHandler;
  late Map<PlayerShortcutAction, PlayerShortcutCallback> keyboardActions;
  final PlayerOverlayCoordinator _overlayCoordinator =
      PlayerOverlayCoordinator();
  late final PlayerExitCoordinator _exitCoordinator;
  late final AppPlatformCapabilities _capabilities;
  final FocusScopeNode _tvControlsFocusNode = FocusScopeNode(
    debugLabel: 'tv-player-controls',
  );
  PlayerOverlay _lastOverlay = PlayerOverlay.none;
  bool _acceptingInput = true;

  // 硬件解码
  late bool haEnable;
  late bool autoPlayNext;
  late bool backgroundPlayback;
  late bool brightnessVolumeGesture;

  Timer? hideTimer;
  Timer? playerTimer;
  Timer? mouseScrollerTimer;
  Timer? hideVolumeUITimer;

  double lastVolume = 0;
  // 过渡动画控制器
  AnimationController? animationController;

  double lastPlayerSpeed = 1.0;
  int episodeNum = 0;
  late mobx.ReactionDisposer _playerSizeListener;

  late mobx.ReactionDisposer _fullscreenListener;
  late mobx.ReactionDisposer _anime4kStateReaction;
  bool _anime4kFailureShown = false;
  bool? _fullscreenRequested;
  int _fullscreenRequest = 0;

  bool get _isAndroidTv => _capabilities.isAndroidTv;

  bool get _canUsePlayer =>
      mounted && _acceptingInput && playerController.hasActivePlayer;

  Future<void> _showTrackLanguageConfirmationForTrack(
    EmbeddedTrackInfo track,
  ) async {
    if (!_canUsePlayer) return;
    final pending = playerController.pendingTrackLanguageFor(track);
    if (pending == null) return;
    final revision = playerController.trackLanguageConfirmationRevision;
    final warning = await showDialog<String?>(
      context: context,
      barrierDismissible: true,
      builder: (_) => TrackLanguageConfirmationDialog(
        tracks: [pending],
        onConfirm: (choices) {
          final choice = choices[pending.fingerprint];
          if (choice == null) return Future.value('请选择语言');
          return playerController.confirmTrackLanguage(
            revision,
            pending.fingerprint,
            choice,
          );
        },
      ),
    );
    if (!mounted || !_canUsePlayer) return;
    if (warning != null && warning.isNotEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(warning)),
      );
    }
  }

  void _stopInteractiveWorkForExit() {
    if (!_acceptingInput) return;
    _acceptingInput = false;
    playerTimer?.cancel();
    playerTimer = null;
    hideTimer?.cancel();
    hideTimer = null;
    mouseScrollerTimer?.cancel();
    mouseScrollerTimer = null;
    hideVolumeUITimer?.cancel();
    hideVolumeUITimer = null;
    AppLogger().i('PlayerItem: timers and input stopped for route exit');
  }

  /// 处理应用进入后台。
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) async {
    super.didChangeAppLifecycleState(state);
    if (PipUtils.shouldAutoEnterPip(
      lifecycleState: state,
      enabled: playerController.androidAutoEnterPip,
      playing: _canUsePlayer && playerController.playerPlaying,
      videoWidth: playerController.playerWidth,
      videoHeight: playerController.playerHeight,
    )) {
      final entered = await PipUtils.enterPIPWindow(
        width: playerController.playerWidth,
        height: playerController.playerHeight,
      );
      if (entered) videoPageController.isPip = true;
      return;
    }
    if (state == AppLifecycleState.paused &&
        !videoPageController.isPip &&
        !backgroundPlayback &&
        _canUsePlayer &&
        playerController.playerPlaying) {
      try {
        await playerController.pause(enableSync: false);
      } catch (e) {
        AppLogger().d('暂停播放失败', error: e);
      }
      return;
    }
  }

  Future<void> _syncPIPAspectWhenVideoSizeReady() async {
    if (playerController.playerWidth <= 0 ||
        playerController.playerHeight <= 0) {
      return;
    }
    if (videoPageController.isPip) {
      await PipUtils.enterPIPWindow(
        width: playerController.playerWidth,
        height: playerController.playerHeight,
      );
    }
  }

  void _loadShortcuts() {
    final shortcuts = <String, Object?>{};
    defaultShortcuts.forEach((key, defaultValue) {
      shortcuts[key] = setting.get('shortcut_$key', defaultValue: defaultValue);
    });
    _shortcutHandler = PlayerShortcutHandler.fromConfig(
      shortcuts: shortcuts,
      actions: keyboardActions,
      onError: (error, stackTrace) {
        AppLogger().e(
          'PlayerItem: shortcut action failed',
          error: error,
          stackTrace: stackTrace,
        );
      },
    );
  }

  void _initKeyboardActions() {
    //快捷键功能对应表
    keyboardActions = {
      PlayerShortcutAction.playOrPause: () => playerController.playOrPause(),
      PlayerShortcutAction.forward: () async => handleShortcutForwardDown(),
      PlayerShortcutAction.rewind: () async => handleShortcutRewind(),
      PlayerShortcutAction.next: () async => handlePreNextEpisode('next'),
      PlayerShortcutAction.prev: () async => handlePreNextEpisode('prev'),
      PlayerShortcutAction.volumeUp: () async =>
          handleShortcutVolumeChange('up'),
      PlayerShortcutAction.volumeDown: () async =>
          handleShortcutVolumeChange('down'),
      PlayerShortcutAction.toggleMute: () async =>
          handleShortcutVolumeChange('mute'),
      PlayerShortcutAction.fullscreen: () => handleShortcutFullscreen(),
      PlayerShortcutAction.screenshot: () async => handleScreenshot(),
      PlayerShortcutAction.skip: () async => skipOP(),
      PlayerShortcutAction.exitFullscreen: () => handleShortcutExitFullscreen(),
      PlayerShortcutAction.speed1: () async => setPlaybackSpeed(1.0),
      PlayerShortcutAction.speed2: () async => setPlaybackSpeed(2.0),
      PlayerShortcutAction.speed3: () async => setPlaybackSpeed(3.0),
      PlayerShortcutAction.speedUp: () async => handleSpeedChange('up'),
      PlayerShortcutAction.speedDown: () async => handleSpeedChange('down'),
      // 开始对应长按功能
      // 如需对应长按功能，例如对功能'func'对应长按，请分别添加'funcRepeat'和'funcUp'。
      PlayerShortcutAction.forwardRepeat: () async =>
          handleShortcutForwardRepeat(),
      PlayerShortcutAction.forwardUp: () async => handleShortcutForwardUp(),
    };
  }

  //上一集下一集动作
  Future<void> handlePreNextEpisode(String direction) async {
    if (videoPageController.loading) return;
    final currentRoad = videoPageController.currentRoad;
    final episodes = videoPageController.roadList[currentRoad].data;
    int targetEpisode;
    if (direction == 'next') {
      targetEpisode = videoPageController.currentEpisode + 1;
    } else if (direction == 'prev') {
      targetEpisode = videoPageController.currentEpisode - 1;
    } else {
      return;
    }

    if (targetEpisode > episodes.length) {
      AppDialog.showToast(message: '已经是最新一集');
      return;
    }
    if (targetEpisode <= 0) {
      AppDialog.showToast(message: '已经是第一集');
      return;
    }

    final identifier =
        videoPageController.roadList[currentRoad].identifier[targetEpisode - 1];
    AppDialog.showToast(message: '正在加载$identifier');
    widget.changeEpisode(targetEpisode, currentRoad: currentRoad);
  }

  //快退快捷键动作
  Future<void> handleShortcutRewind() async {
    if (!_canUsePlayer) return;
    int skipTime = playerController.arrowKeySkipTime;
    int current = playerController.currentPosition.inSeconds;
    int targetPosition;

    targetPosition = current - skipTime;
    if (targetPosition < 0) targetPosition = 0;

    try {
      playerTimer?.cancel();
      await playerController.seek(Duration(seconds: targetPosition));
      if (!_canUsePlayer) return;
      playerTimer = getPlayerTimer();
    } catch (e) {
      AppLogger().e('PlayerController: seek failed', error: e);
    }
  }

  // 快进快捷键动作
  Future<void> handleShortcutForwardDown() async {
    lastPlayerSpeed = playerController.playerSpeed;
  }

  Future<void> handleShortcutForwardRepeat() async {
    final double defaultShortcutForwardPlaySpeed = setting.getTyped<double>(
      SettingBoxKey.defaultShortcutForwardPlaySpeed,
      defaultValue: 2.0,
    );
    if (playerController.playerSpeed < defaultShortcutForwardPlaySpeed) {
      playerController.showPlaySpeed = true;
      setPlaybackSpeed(defaultShortcutForwardPlaySpeed);
    }
  }

  Future<void> handleShortcutForwardUp() async {
    if (!_canUsePlayer) return;
    int skipTime = playerController.arrowKeySkipTime;
    int current = playerController.currentPosition.inSeconds;
    int total = playerController.duration.inSeconds;
    int targetPosition;

    targetPosition = current + skipTime;
    if (targetPosition > total) targetPosition = total;
    if (playerController.showPlaySpeed) {
      playerController.showPlaySpeed = false;
      setPlaybackSpeed(lastPlayerSpeed);
    } else {
      try {
        playerTimer?.cancel();
        await playerController.seek(Duration(seconds: targetPosition));
        if (!_canUsePlayer) return;
        playerTimer = getPlayerTimer();
      } catch (e) {
        AppLogger().e('PlayerController: seek failed', error: e);
      }
    }
  }

  //全屏快捷键动作
  void handleShortcutFullscreen() {
    if (!_acceptingInput) return;
    if (!videoPageController.isPip) handleFullscreen();
  }

  //退出全屏快捷键动作
  void handleShortcutExitFullscreen() {
    if (!_acceptingInput) return;
    if (_fullscreenRequested == false) return;
    if ((_fullscreenRequested ?? videoPageController.isFullscreen) && !Utils.isTablet()) {
      handleFullscreen();
    } else {
      playerController.pause();
      if (Utils.isDesktop()) {
        windowManager.hide();
      }
    }
  }

  void _handleTap() {
    if (!_canUsePlayer) return;
    if (_overlayCoordinator.visible == PlayerOverlay.subtitleSettings) {
      closeSubtitleSettingsOverlay();
      return;
    }
    if (Utils.isDesktop()) {
      playerController.playOrPause();
    } else {
      if (playerController.showVideoController) {
        hideVideoController();
      } else {
        displayVideoController();
      }
    }
  }

  void _handleDoubleTap() {
    if (!_canUsePlayer) return;
    if (Utils.isDesktop() && !videoPageController.isPip) {
      handleFullscreen();
    } else {
      playerController.playOrPause();
    }
  }

  void _handleHove() {
    if (!_acceptingInput) return;
    if (!playerController.showVideoController) {
      displayVideoController();
    }
    hideTimer?.cancel();
    startHideTimer();
  }

  KeyEventResult _handlePlayerKeyEvent(KeyEvent event) {
    if (!_acceptingInput) return KeyEventResult.ignored;
    final keyLabel = event.logicalKey.keyLabel.isNotEmpty
        ? event.logicalKey.keyLabel
        : event.logicalKey.debugName ?? '';
    if (_isAndroidTv) {
      final route = TvRemoteKeyPolicy.routeFor(
        keyLabel,
        controlsVisible: playerController.showVideoController,
        controlsFocused: _tvControlsFocusNode.hasFocus,
      );
      if (route == TvRemoteRoute.ignored) return KeyEventResult.ignored;
      if (event is KeyUpEvent) return KeyEventResult.handled;
      if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
        return KeyEventResult.ignored;
      }
      if (event is KeyRepeatEvent &&
          route != TvRemoteRoute.seekBackward &&
          route != TvRemoteRoute.seekForward &&
          route != TvRemoteRoute.volumeUp &&
          route != TvRemoteRoute.volumeDown) {
        return KeyEventResult.handled;
      }
      _dispatchTvRemoteRoute(route);
      return KeyEventResult.handled;
    }

    final phase = switch (event) {
      KeyDownEvent() => PlayerShortcutPhase.down,
      KeyRepeatEvent() => PlayerShortcutPhase.repeat,
      KeyUpEvent() => PlayerShortcutPhase.up,
      _ => null,
    };
    if (phase == null) return KeyEventResult.ignored;
    return _shortcutHandler.handleKey(keyLabel, phase)
        ? KeyEventResult.handled
        : KeyEventResult.ignored;
  }

  void _dispatchTvRemoteRoute(TvRemoteRoute route) {
    switch (route) {
      case TvRemoteRoute.ignored:
        return;
      case TvRemoteRoute.playPause:
        if (_canUsePlayer) playerController.playOrPause();
        return;
      case TvRemoteRoute.seekBackward:
        unawaited(handleShortcutRewind());
        return;
      case TvRemoteRoute.seekForward:
        unawaited(handleShortcutForwardUp());
        return;
      case TvRemoteRoute.volumeUp:
        unawaited(handleShortcutVolumeChange('up'));
        return;
      case TvRemoteRoute.volumeDown:
        unawaited(handleShortcutVolumeChange('down'));
        return;
      case TvRemoteRoute.focusControls:
        _focusTvControls();
        return;
      case TvRemoteRoute.hideControls:
        hideVideoController();
        return;
      case TvRemoteRoute.back:
        _handleTvBack();
        return;
      case TvRemoteRoute.menu:
        widget.openMenu();
        return;
    }
  }

  void _handleTvBack() {
    if (_overlayCoordinator.visible == PlayerOverlay.subtitleSettings) {
      closeSubtitleSettingsOverlay();
      return;
    }
    if (playerController.showVideoController) {
      hideVideoController();
      return;
    }
    widget.onBackPressed(context);
  }

  void _focusTvControls() {
    if (!_isAndroidTv) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !playerController.showVideoController ||
          playerController.lockPanel) {
        return;
      }
      _tvControlsFocusNode.requestFocus();
      if (_tvControlsFocusNode.hasPrimaryFocus) {
        _tvControlsFocusNode.nextFocus();
      }
    });
  }

  void _focusTvVideoSurface() {
    if (!_isAndroidTv || !mounted) return;
    _tvControlsFocusNode.unfocus();
    widget.keyboardFocus.requestFocus();
  }

  Widget _wrapTvControlFocus(Widget child) {
    if (!_isAndroidTv) return child;
    return ExcludeFocus(
      excluding:
          !playerController.showVideoController || playerController.lockPanel,
      child: FocusScope(
        node: _tvControlsFocusNode,
        child: child,
      ),
    );
  }

  void _handleMouseScroller() {
    if (!_canUsePlayer) return;
    playerController.showVolume = true;
    mouseScrollerTimer?.cancel();
    mouseScrollerTimer = Timer(const Duration(seconds: 2), () {
      if (mounted && _acceptingInput) {
        playerController.showVolume = false;
      }
      mouseScrollerTimer = null;
    });
  }

  //跳过指定秒数
  Future<void> skipOP() async {
    if (!_canUsePlayer) return;
    await playerController.seek(playerController.currentPosition +
        Duration(seconds: playerController.buttonSkipTime));
  }

  Future<void> _bindAudioService() async {
    await _audioServiceCoordinator.bindCallbacks(
      onPlay: () => playerController.play(),
      onPause: () => playerController.pause(),
      onSkipToNext: () => handlePreNextEpisode('next'),
      onSkipToPrevious: () => handlePreNextEpisode('prev'),
      onSeek: (position) => playerController.seek(position),
      isActive: () => _acceptingInput && mounted,
      snapshotProvider: _audioServiceSnapshot,
    );
  }

  void _syncAudioServiceState() {
    if (!_acceptingInput) return;
    unawaited(_audioServiceCoordinator.sync(_audioServiceSnapshot()));
  }

  PlayerAudioServiceSnapshot? _audioServiceSnapshot() {
    final currentRoad = videoPageController.currentRoad;
    final currentEpisode = videoPageController.currentEpisode;
    if (videoPageController.roadList.isEmpty ||
        currentRoad < 0 ||
        currentRoad >= videoPageController.roadList.length) {
      return null;
    }
    final currentRoadData = videoPageController.roadList[currentRoad];
    if (currentEpisode <= 0 || currentRoadData.identifier.isEmpty) return null;
    final safeEpisodeIndex = currentEpisode - 1;
    if (safeEpisodeIndex >= currentRoadData.identifier.length) return null;

    final mediaItem = videoPageController.mediaItem;
    final artworkUrl = mediaItem.artworkUrl;
    return PlayerAudioServiceSnapshot(
      mediaId: '${mediaItem.id}_${currentRoad}_$currentEpisode',
      title: mediaItem.effectiveTitle,
      album: '本地文件',
      artist: currentRoadData.identifier[safeEpisodeIndex],
      artUri: artworkUrl == null || artworkUrl.isEmpty
          ? null
          : Uri.tryParse(artworkUrl),
      duration: playerController.duration,
      playing: playerController.playing,
      loading: playerController.loading,
      buffering: playerController.isBuffering,
      completed: playerController.completed,
      updatePosition: playerController.currentPosition,
      bufferedPosition: playerController.buffer,
      speed: playerController.playerSpeed,
      queueIndex: safeEpisodeIndex,
      canSkipToNext: currentEpisode < currentRoadData.data.length,
      canSkipToPrevious: currentEpisode > 1,
    );
  }

  void _handleGestureDragStart() {
    playerTimer?.cancel();
    playerController.pause(enableSync: false);
    _syncAudioServiceState();
    hideTimer?.cancel();
    playerController.showVideoController = true;
  }

  void handleProgressBarDragStart(ThumbDragDetails details) {
    playerTimer?.cancel();
    playerController.pause(enableSync: false);
    _syncAudioServiceState();
    hideTimer?.cancel();
    playerController.showVideoController = true;
  }

  void handleProgressBarDragEnd() {
    playerController.play(enableSync: false);
    _syncAudioServiceState();
    startHideTimer();
    playerTimer?.cancel();
    playerTimer = getPlayerTimer();
  }

  //截图
  Future<void> handleScreenshot() async {
    if (!_canUsePlayer) return;
    AppDialog.showToast(message: '截图中...');
    try {
      Uint8List? screenshot =
          await playerController.screenshot(format: 'image/png');
      if (!_canUsePlayer) return;

      if (screenshot == null) {
        AppDialog.showToast(message: '截图失败：未获取到图像');
        return;
      }

      final target = await PipUtils.saveScreenshot(screenshot);
      if (target == null || !_acceptingInput || !mounted) return;
      if (!_acceptingInput || !mounted) return;
      AppDialog.showToast(message: '截图已保存');
    } catch (e) {
      AppDialog.showToast(message: '截图失败：$e');
    }
  }

  // 启用超分辨率（质量档）时弹出提示
  Future<void> handleSuperResolutionChange(
    Anime4kPreference preference,
  ) async {
    if (!_canUsePlayer) return;

    final bool isHighMode = preference == Anime4kPreference.quality;
    final bool alreadyShown = setting.getTyped<bool>(
      SettingBoxKey.superResolutionWarn,
      defaultValue: false,
    );

    if (isHighMode && !alreadyShown) {
      final bool confirmed = await showSuperResolutionConfirmDialog(
        setting: setting,
      );

      if (!_canUsePlayer) return;

      if (confirmed) {
        _anime4kFailureShown = false;
        await playerController.setAnime4kPreference(preference);
      }
    } else {
      if (preference != Anime4kPreference.off) {
        _anime4kFailureShown = false;
      }
      await playerController.setAnime4kPreference(preference);
    }
  }

  void handleFullscreen() {
    if (!_acceptingInput) return;
    final entering = !(_fullscreenRequested ?? videoPageController.isFullscreen);
    _fullscreenRequested = entering;
    unawaited(_toggleFullscreen(entering, ++_fullscreenRequest));
  }

  Future<void> _toggleFullscreen(bool entering, int request) async {
    playerController.setWindowTransition(true);
    try {
      if (entering) {
        widget.closeMenu();
        await videoPageController.enterFullScreen();
      } else {
        await videoPageController.exitFullScreen();
      }
      if (!_acceptingInput || !mounted || request != _fullscreenRequest) return;
      if (!videoPageController.isFullscreen && !Utils.isDesktop()) {
        widget.locateEpisode();
        videoPageController.showTabBody = true;
      }
    } catch (error, stackTrace) {
      AppLogger().e(
        '${entering ? '进入' : '退出'}全屏失败',
        error: error,
        stackTrace: stackTrace,
      );
    } finally {
      if (request == _fullscreenRequest) {
        _fullscreenRequested = null;
        playerController.setWindowTransition(false);
      }
    }
  }

  void displayVideoController({bool fullscreenChanged = false}) {
    if (!_acceptingInput) return;
    final controller = animationController;
    if (fullscreenChanged && _capabilities.isWindows && controller != null) {
      revealFullscreenControls(
        controller,
        animate: WindowUtils.liveFullscreen.value &&
            !widget.disableAnimations &&
            !MediaQuery.disableAnimationsOf(context),
      );
    } else {
      controller?.forward();
    }
    hideTimer?.cancel();
    startHideTimer();
    playerController.showVideoController = true;
    _focusTvControls();
  }

  void hideVideoController() {
    if (!_acceptingInput) return;
    animationController?.reverse();
    hideTimer?.cancel();
    playerController.showVideoController = false;
    _focusTvVideoSurface();
  }

  Future<void> setPlaybackSpeed(double speed) async {
    if (!_canUsePlayer) return;
    await playerController.setPlaybackSpeed(speed);
  }

  Future<void> handleSpeedChange(String type) async {
    if (!_canUsePlayer) return;
    try {
      final currentSpeed = playerController.playerSpeed;
      int index = defaultPlaySpeedList.indexOf(currentSpeed);
      if (type == "up") {
        if (index < defaultPlaySpeedList.length - 1) {
          index++;
          setPlaybackSpeed(defaultPlaySpeedList[index]);
        } else {
          AppDialog.showToast(message: '已达倍速上限');
        }
      } else if (type == "down") {
        if (index > 0) {
          index--;
          setPlaybackSpeed(defaultPlaySpeedList[index]);
        } else {
          AppDialog.showToast(message: '已达倍速下限');
        }
      }
    } catch (e) {
      AppLogger().e('PlayerController: speed change failed', error: e);
    }
  }

  Future<void> handleShortcutVolumeChange(String type) async {
    if (!_canUsePlayer) return;
    try {
      switch (type) {
        case 'up':
          await playerController.setVolume(playerController.volume + 10);
          break;
        case 'down':
          await playerController.setVolume(playerController.volume - 10);
          break;
        case 'mute':
          if (playerController.volume > 0) {
            lastVolume = playerController.volume;
            await playerController.setVolume(0);
          } else {
            await playerController.setVolume(lastVolume);
          }
          break;
        default:
          return;
      }
      if (!_canUsePlayer) return;
      playerController.showVolume = true;
      hideVolumeUITimer?.cancel();
      hideVolumeUITimer = Timer(const Duration(seconds: 2), () {
        if (mounted && _acceptingInput) {
          playerController.showVolume = false;
        }
        hideVolumeUITimer = null;
      });
    } catch (e) {
      AppLogger().e('PlayerController: volume change failed', error: e);
    }
  }

  void startHideTimer() {
    if (!_acceptingInput) return;
    hideTimer = Timer(const Duration(seconds: 4), () {
      if (mounted && playerController.canHidePlayerPanel) {
        playerController.showVideoController = false;
        animationController?.reverse();
        _focusTvVideoSurface();
      }
      hideTimer = null;
    });
  }

  // Used to pass hideTimer operation to panel layer
  void cancelHideTimer() {
    hideTimer?.cancel();
  }

  Timer getPlayerTimer() {
    return Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!_acceptingInput || !mounted) {
        timer.cancel();
        if (identical(playerTimer, timer)) playerTimer = null;
        return;
      }
      final snapshot = playerController.readRuntimeSnapshot();
      if (snapshot == null) {
        timer.cancel();
        if (identical(playerTimer, timer)) playerTimer = null;
        return;
      }
      playerController.playing = snapshot.playing;
      playerController.isBuffering = snapshot.buffering;
      playerController.currentPosition = snapshot.position;
      playerController.buffer = snapshot.buffer;
      final durationChanged = playerController.duration != snapshot.duration;
      playerController.duration = snapshot.duration;
      if (durationChanged) playerController.refreshTimelineSegments();
      playerController.completed = snapshot.completed;
      _syncAudioServiceState();
      // 音量相关
      if (!playerController.volumeSeeking) {
        playerController.volume = snapshot.volume;
      }
      // 自动播放下一集
      if (playerController.completed &&
          videoPageController.currentEpisode <
              videoPageController
                  .roadList[videoPageController.currentRoad].data.length &&
          !videoPageController.loading &&
          autoPlayNext) {
        AppDialog.showToast(
            message:
                '正在加载${videoPageController.roadList[videoPageController.currentRoad].identifier[videoPageController.currentEpisode]}');
        try {
          playerTimer!.cancel();
        } catch (e) {
          AppLogger().d('取消播放定时器失败', error: e);
        }
        widget.changeEpisode(videoPageController.currentEpisode + 1,
            currentRoad: videoPageController.currentRoad);
      }
    });
  }

  Widget get videoInfoBody {
    return Observer(builder: (context) {
      final relay = videoPageController.relayStatus;
      final safeSource = playerController.playerDebugSource;
      final safePlaylist = playerController.playerDebugPlaylist;
      return ListView(
        children: [
          ListTile(
            leading: const Icon(Icons.closed_caption_outlined),
            title: Text(playerController.isLocalPlayback ? '字幕设置' : '选择字幕'),
            subtitle: Text(
              playerController.currentSubtitlePath.isEmpty
                  ? (playerController.isLocalPlayback
                      ? '未加载字幕'
                      : '支持 ass / ssa / srt / vtt / sup')
                  : p.basename(playerController.currentSubtitlePath),
            ),
            onTap: playerController.isLocalPlayback
                ? () {
                    Navigator.of(context).maybePop();
                    openSubtitleSettingsOverlay();
                  }
                : () {
                    Navigator.of(context).maybePop();
                    openSubtitleSettingsOverlay();
                  },
          ),
          if (playerController.playbackDiagnostics.value case final sample?)
            PlaybackDiagnosticsTile(sample: sample),
          if (relay != null && relay.diagnostics != null)
            StreamDiagnosticsTile(status: relay),
          if (_capabilities.isWindows)
            ValueListenableBuilder<bool>(
              valueListenable: WindowUtils.liveFullscreen,
              builder: (context, enabled, _) => SwitchListTile(
                title: const Text('全屏控制栏动效'),
                subtitle: const Text('进入或退出全屏时，播放控制栏轻滑出现。'),
                value: enabled,
                onChanged: (value) async {
                  await setting.put(SettingBoxKey.liveFullscreen, value);
                  WindowUtils.liveFullscreen.value = value;
                },
              ),
            ),
          if (_capabilities.isWindows)
            ValueListenableBuilder<String?>(
              valueListenable: WindowUtils.lastFullscreenReport,
              builder: (context, report, _) => report == null
                  ? const SizedBox.shrink()
                  : ListTile(
                      title: const Text('上次全屏切换'),
                      subtitle: Text(report.substring('Fullscreen '.length)),
                    ),
            ),
          ListTile(
            title: const Text("Source"),
            subtitle: Text(safeSource),
            onTap: () {
              AppDialog.showToast(message: '已复制到剪贴板');
              Clipboard.setData(
                ClipboardData(text: safeSource),
              );
            },
          ),
          ListTile(
            title: const Text("Resolution"),
            subtitle: Text(
                '${playerController.playerWidth}x${playerController.playerHeight}'),
            onTap: () {
              AppDialog.showToast(message: '已复制到剪贴板');
              Clipboard.setData(
                ClipboardData(
                  text:
                      "Resolution\n${playerController.playerWidth}x${playerController.playerHeight}",
                ),
              );
            },
          ),
          ListTile(
            title: const Text("VideoParams"),
            subtitle: Text(playerController.playerVideoParams.toString()),
            onTap: () {
              AppDialog.showToast(message: '已复制到剪贴板');
              Clipboard.setData(
                ClipboardData(
                  text:
                      "VideoParams\n${playerController.playerVideoParams.toString()}",
                ),
              );
            },
          ),
          ListTile(
            title: const Text("AudioParams"),
            subtitle: Text(playerController.playerAudioParams.toString()),
            onTap: () {
              AppDialog.showToast(message: '已复制到剪贴板');
              Clipboard.setData(
                ClipboardData(
                  text:
                      "AudioParams\n${playerController.playerAudioParams.toString()}",
                ),
              );
            },
          ),
          ListTile(
            title: const Text("Media"),
            subtitle: Text(safePlaylist),
            onTap: () {
              AppDialog.showToast(message: '已复制到剪贴板');
              Clipboard.setData(
                ClipboardData(
                  text: "Media\n$safePlaylist",
                ),
              );
            },
          ),
          ListTile(
            title: const Text("AudioTrack"),
            subtitle: Text(playerController.playerAudioTracks.toString()),
            onTap: () {
              AppDialog.showToast(message: '已复制到剪贴板');
              Clipboard.setData(
                ClipboardData(
                  text:
                      "AudioTrack\n${playerController.playerAudioTracks.toString()}",
                ),
              );
            },
          ),
          ListTile(
            title: const Text("VideoTrack"),
            subtitle: Text(playerController.playerVideoTracks.toString()),
            onTap: () {
              AppDialog.showToast(message: '已复制到剪贴板');
              Clipboard.setData(
                ClipboardData(
                  text:
                      "VideoTrack\n${playerController.playerVideoTracks.toString()}",
                ),
              );
            },
          ),
          ListTile(
            title: const Text("AudioBitrate"),
            subtitle: Text(playerController.playerAudioBitrate.toString()),
            onTap: () {
              AppDialog.showToast(message: '已复制到剪贴板');
              Clipboard.setData(
                ClipboardData(
                  text:
                      "AudioBitrate\n${playerController.playerAudioBitrate.toString()}",
                ),
              );
            },
          ),
        ],
      );
    });
  }

  Future<String?> _pickSubtitlePath({String title = '选择字幕文件'}) async {
    if (!_acceptingInput) return null;
    final result = await FilePicker.pickFiles(
      dialogTitle: title,
      type: FileType.custom,
      allowedExtensions: const ['ass', 'ssa', 'srt', 'vtt', 'sup'],
      allowMultiple: false,
    );
    if (!_acceptingInput || !mounted) return null;
    final path = result?.files.single.path;
    if (path == null || path.isEmpty) return null;
    return path;
  }

  Future<void> _pickAndLoadSubtitle() async {
    final path = await _pickSubtitlePath();
    if (path == null || !_canUsePlayer) return;
    final loaded = await playerController.selectSubtitle(path);
    if (!_acceptingInput || !mounted) return;
    AppDialog.showToast(message: loaded ? '字幕已加载' : '字幕加载失败');
  }

  Future<void> _importSubtitle(LocalSubtitleImportTarget target) async {
    final path = await _pickSubtitlePath(title: '导入字幕文件');
    if (path == null || !_canUsePlayer) return;
    try {
      final result = await playerController.importSubtitle(
        path,
        target: target,
      );
      if (!_acceptingInput || !mounted) return;
      if (result == null) {
        AppDialog.showToast(message: '当前不是本地播放');
        return;
      }
      AppDialog.showToast(
        message: result.renamed ? '字幕已导入并自动重命名' : '字幕已导入',
      );
    } on LocalSubtitleImportException catch (e) {
      AppDialog.showToast(message: e.message);
    } catch (_) {
      AppDialog.showToast(message: '字幕导入失败');
    }
  }

  void _handleOverlayChanged() {
    if (!_acceptingInput) return;
    final current = _overlayCoordinator.visible;
    if (_lastOverlay == PlayerOverlay.subtitleSettings &&
        current != PlayerOverlay.subtitleSettings) {
      playerController.canHidePlayerPanel = true;
      startHideTimer();
    }
    _lastOverlay = current;
    if (mounted) setState(() {});
  }

  void openSubtitleSettingsOverlay() {
    if (!_acceptingInput) return;
    if (playerController.isLocalPlayback) {
      playerController.refreshSubtitleCandidates();
    }
    if (!mounted) return;
    cancelHideTimer();
    playerController.canHidePlayerPanel = false;
    playerController.showVideoController = true;
    animationController?.forward();
    _overlayCoordinator.openSubtitleSettings();
  }

  void closeSubtitleSettingsOverlay() {
    if (_overlayCoordinator.visible != PlayerOverlay.subtitleSettings) return;
    _overlayCoordinator.closeSubtitleSettings();
  }

  void toggleSubtitleSettingsOverlay() {
    if (_overlayCoordinator.visible == PlayerOverlay.subtitleSettings) {
      closeSubtitleSettingsOverlay();
    } else {
      openSubtitleSettingsOverlay();
    }
  }

  void showSubtitleSettings() {
    toggleSubtitleSettingsOverlay();
  }

  Widget get videoDebugLogBody {
    return Scaffold(
      body: Padding(
        padding: const EdgeInsets.fromLTRB(8.0, 8.0, 8.0, 0),
        child: Observer(builder: (context) {
          return ListView.builder(
            itemCount: playerController.playerLog.length,
            itemBuilder: (context, index) {
              return Text(
                playerController.sanitizePlayerDiagnostic(
                  playerController.playerLog[index],
                ),
              );
            },
          );
        }),
      ),
      floatingActionButton: FloatingActionButton(
          child: const Icon(Icons.copy),
          onPressed: () {
            final safeLog = playerController.playerLog
                .map(
                  playerController.sanitizePlayerDiagnostic,
                )
                .join('\n');
            Clipboard.setData(
              ClipboardData(text: safeLog),
            );
          }),
    );
  }

  void showVideoInfo() {
    _overlayCoordinator.openVideoInfo();
  }

  Future<void> showPlayerBookmarks() async {
    if (!_canUsePlayer) return;
    final mediaKey = playerController.currentStableMediaKey;
    if (mediaKey == null) {
      AppDialog.showToast(message: '当前媒体暂不支持书签');
      return;
    }
    final chapters = await playerController.loadEmbeddedChapters();
    if (!_canUsePlayer || mediaKey != playerController.currentStableMediaKey) {
      return;
    }
    _bookmarkSheetMediaKey = mediaKey;
    _bookmarkSheetChapters = chapters;
    _overlayCoordinator.open(PlayerOverlay.other);
  }

  Widget _buildPlayerBookmarks(BuildContext context) {
    final mediaKey = _bookmarkSheetMediaKey;
    if (mediaKey == null) return const SizedBox.shrink();
    final chapters = _bookmarkSheetChapters;
    var bookmarks = _bookmarkRepository.load(mediaKey);
    return StatefulBuilder(
      builder: (context, setState) {
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 520),
            child: ListView(
              shrinkWrap: true,
              children: [
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('片头/片尾区间'),
                  subtitle: Text(playerController.timelineSegmentRepository
                              .load(mediaKey)
                              ?.matches(
                                  playerController.timelineMediaFingerprint,
                                  playerController.duration) ==
                          false
                      ? '视频身份或时长已变化，原区间已保留，请重新确认'
                      : '按当前视频设置，仅显示标记，不自动跳过或切集'),
                  trailing: TextButton(
                      onPressed: () async {
                        if (mediaKey !=
                                playerController.currentStableMediaKey ||
                            playerController.duration <= Duration.zero) {
                          return;
                        }
                        final fingerprint =
                            playerController.timelineMediaFingerprint;
                        final duration = playerController.duration;
                        await showDialog<void>(
                            context: context,
                            builder: (_) => PlayerTimelineSegmentEditor(
                                  duration: duration,
                                  position: () =>
                                      playerController.playerPosition,
                                  initial: playerController
                                          .timelineSegmentRepository
                                          .load(mediaKey)
                                          ?.segments ??
                                      const [],
                                  chapters: chapters,
                                  onSave: (segments) async {
                                    if (mediaKey !=
                                            playerController
                                                .currentStableMediaKey ||
                                        fingerprint !=
                                            playerController
                                                .timelineMediaFingerprint ||
                                        duration != playerController.duration) {
                                      throw const FormatException(
                                          '视频已切换或时长变化，请重新打开区间编辑器');
                                    }
                                    await playerController
                                        .timelineSegmentRepository
                                        .save(mediaKey,
                                            fingerprint: fingerprint,
                                            duration: duration,
                                            segments: segments);
                                    playerController.refreshTimelineSegments();
                                  },
                                ));
                        if (context.mounted) setState(() {});
                      },
                      child: const Text('管理')),
                ),
                for (final segment in playerController.timelineSegmentRepository
                        .load(mediaKey)
                        ?.segments ??
                    <PlayerTimelineSegment>[])
                  ListTile(
                      dense: true,
                      title: Text(
                          '${segment.label}：${formatPlayerTimelineTime(segment.start)} — ${formatPlayerTimelineTime(segment.end)}')),
                if (chapters.isNotEmpty) ...[
                  const ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.menu_book_outlined),
                    title: Text('内嵌章节'),
                    subtitle: Text('来自当前媒体文件，点击时间跳转'),
                  ),
                  for (final chapter in chapters)
                    ListTile(
                      leading: const Icon(Icons.bookmark_border),
                      title: Text(_formatBookmarkPosition(chapter.position)),
                      subtitle: Text(chapter.title),
                      onTap: () {
                        Navigator.of(context).pop();
                        playerController.seek(chapter.position);
                      },
                    ),
                ],
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.bookmark_outline),
                  title: const Text('手动书签'),
                  subtitle: Text(
                    chapters.isEmpty
                        ? '当前媒体没有可用的内嵌章节，可在当前位置添加书签'
                        : '在内嵌章节之外保存自己的定位点',
                  ),
                  trailing: FilledButton.tonalIcon(
                    onPressed: () async {
                      bookmarks = await _bookmarkRepository.add(
                        mediaKey,
                        playerController.playerPosition,
                        label: '手动书签',
                      );
                      if (context.mounted) setState(() {});
                    },
                    icon: const Icon(Icons.add),
                    label: const Text('添加'),
                  ),
                ),
                if (bookmarks.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 32),
                    child: Center(child: Text('暂无书签')),
                  ),
                for (final bookmark in bookmarks)
                  ListTile(
                    leading: const Icon(Icons.bookmark),
                    title: Text(_formatBookmarkPosition(bookmark.position)),
                    subtitle: Text(
                      bookmark.label.isEmpty ? '手动书签' : bookmark.label,
                    ),
                    onTap: () {
                      Navigator.of(context).pop();
                      playerController.seek(bookmark.position);
                    },
                    trailing: IconButton(
                      tooltip: '删除书签',
                      icon: const Icon(Icons.delete_outline),
                      onPressed: () async {
                        bookmarks = await _bookmarkRepository.remove(
                          mediaKey,
                          bookmark,
                        );
                        if (context.mounted) setState(() {});
                      },
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  String _formatBookmarkPosition(Duration position) {
    final hours = position.inHours;
    final minutes = position.inMinutes.remainder(60).toString().padLeft(2, '0');
    final seconds = position.inSeconds.remainder(60).toString().padLeft(2, '0');
    return hours > 0 ? '$hours:$minutes:$seconds' : '$minutes:$seconds';
  }

  Widget _buildVideoInfo(BuildContext context) {
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        body: Column(
          children: [
            const PreferredSize(
              preferredSize: Size.fromHeight(kToolbarHeight),
              child: Material(
                child: TabBar(
                  tabs: [
                    Tab(text: '状态'),
                    Tab(text: '日志'),
                  ],
                ),
              ),
            ),
            Expanded(
              child: TabBarView(
                children: [
                  videoInfoBody,
                  videoDebugLogBody,
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _controlPanel(BuildContext context) {
    return _wrapTvControlFocus(
                      (needFullPanel(context))
                          ? PlayerItemPanel(
                              onBackPressed: widget.onBackPressed,
                              setPlaybackSpeed: setPlaybackSpeed,
                              changeEpisode: widget.changeEpisode,
                              openMenu: widget.openMenu,
                              handleFullscreen: handleFullscreen,
                              handleProgressBarDragStart:
                                  handleProgressBarDragStart,
                              handleProgressBarDragEnd:
                                  handleProgressBarDragEnd,
                              handleSuperResolutionChange:
                                  handleSuperResolutionChange,
                              handlePreNextEpisode: handlePreNextEpisode,
                              animationController: animationController!,
                              keyboardFocus: widget.keyboardFocus,
                              startHideTimer: startHideTimer,
                              cancelHideTimer: cancelHideTimer,
                              showVideoInfo: showVideoInfo,
                              showSubtitleSettings: showSubtitleSettings,
                              showBookmarks: showPlayerBookmarks,
                              onConfirmTrackLanguage:
                                  _showTrackLanguageConfirmationForTrack,
                              pauseForTimedShutdown:
                                  widget.pauseForTimedShutdown,
                              disableAnimations: widget.disableAnimations,
                              handleScreenShot: handleScreenshot,
                              skipOP: skipOP,
                              tvMode: _isAndroidTv,
                              onTvBack: _handleTvBack,
                            )
                          : SmallestPlayerItemPanel(
                              onBackPressed: widget.onBackPressed,
                              setPlaybackSpeed: setPlaybackSpeed,
                              handleFullscreen: handleFullscreen,
                              handleProgressBarDragStart:
                                  handleProgressBarDragStart,
                              handleProgressBarDragEnd:
                                  handleProgressBarDragEnd,
                              handleSuperResolutionChange:
                                  handleSuperResolutionChange,
                              animationController: animationController!,
                              keyboardFocus: widget.keyboardFocus,
                              handleHove: _handleHove,
                              startHideTimer: startHideTimer,
                              cancelHideTimer: cancelHideTimer,
                              showVideoInfo: showVideoInfo,
                              showSubtitleSettings: showSubtitleSettings,
                              showBookmarks: showPlayerBookmarks,
                              onConfirmTrackLanguage:
                                  _showTrackLanguageConfirmationForTrack,
                              pauseForTimedShutdown:
                                  widget.pauseForTimedShutdown,
                              disableAnimations: widget.disableAnimations,
                              skipOP: skipOP,
                              openMenu: widget.openMenu,
                              tvMode: _isAndroidTv,
                              onTvBack: _handleTvBack,
                            ),
                    );
  }

  /// Used to decide which panel is used.
  /// It's too complicated to write these in conditional sentence.
  /// * true: use [PlayerItemPanel]
  /// * false: use [SmallestPlayerItemPanel]
  bool needFullPanel(BuildContext context) {
    // windows too small, workaround for ohos floating window
    if (MediaQuery.sizeOf(context).width < LayoutBreakpoint.compact['width']!) {
      return false;
    }
    // in desktop pip mode
    if (videoPageController.isPip) {
      return false;
    }
    // does not meet Google's phone landscape height and tablet landscape width requirements.
    if (!Utils.isDesktop() &&
        (MediaQuery.sizeOf(context).height >
                LayoutBreakpoint.compact['height']! &&
            MediaQuery.sizeOf(context).width <
                LayoutBreakpoint.medium['width']!)) {
      return false;
    }
    if (Utils.isDesktop() &&
        (MediaQuery.sizeOf(context).height >
                LayoutBreakpoint.compact['height']! &&
            MediaQuery.sizeOf(context).width <
                LayoutBreakpoint.compact['width']!)) {
      return false;
    }
    return true;
  }

  @override
  void onWindowRestore() {}

  void _refreshTimelineSegments() {
    if (mounted) playerController.refreshTimelineSegments();
  }

  @override
  void initState() {
    super.initState();
    PlayerTimelineSegmentRepository.changes
        .addListener(_refreshTimelineSegments);
    _capabilities = widget.capabilities ?? detectAppPlatform();
    if (_capabilities.isWindows) {
      WindowUtils.liveFullscreen.value = setting.getTyped<bool>(
        SettingBoxKey.liveFullscreen, defaultValue: true,
      );
    }
    _exitCoordinator = widget.exitCoordinator;
    _exitCoordinator.addListener(_stopInteractiveWorkForExit);
    _initKeyboardActions();
    _loadShortcuts();
    _overlayCoordinator.addListener(_handleOverlayChanged);
    _fullscreenListener = mobx.reaction<bool>(
      (_) => videoPageController.isFullscreen,
      (_) {
        playerController.lockPanel = false;
        displayVideoController(fullscreenChanged: true);
      },
    );
    _playerSizeListener = mobx.reaction<String>(
      (_) => '${playerController.playerWidth}:${playerController.playerHeight}',
      (_) {
        unawaited(_syncPIPAspectWhenVideoSizeReady());
      },
    );
    _anime4kStateReaction = mobx.reaction<Anime4kRuntimeState>(
      (_) => playerController.anime4kRuntimeState,
      (state) {
        if (state != Anime4kRuntimeState.failedDisabled ||
            _anime4kFailureShown ||
            !_canUsePlayer) {
          return;
        }
        _anime4kFailureShown = true;
        AppDialog.showToast(message: '当前显卡或渲染器无法启用超分辨率');
      },
    );
    WidgetsBinding.instance.addObserver(this);
    animationController ??= AnimationController(
      duration: StyleString.animationDuration,
      vsync: this,
    );
    haEnable =
        setting.getTyped<bool>(SettingBoxKey.hAenable, defaultValue: true);
    autoPlayNext = setting.getTyped<bool>(
      SettingBoxKey.autoPlayNext,
      defaultValue: true,
    );
    backgroundPlayback = setting.getTyped<bool>(
      SettingBoxKey.backgroundPlayback,
      defaultValue: false,
    );
    brightnessVolumeGesture = setting.getTyped<bool>(
      SettingBoxKey.brightnessVolumeGesture,
      defaultValue: true,
    );
    unawaited(_bindAudioService());
    playerTimer = getPlayerTimer();
    if (Utils.isDesktop()) {
      windowManager.addListener(this);
    }
    displayVideoController();
  }

  @override
  void dispose() {
    PlayerTimelineSegmentRepository.changes
        .removeListener(_refreshTimelineSegments);
    // Don't dispose player here
    // We need to reuse the player after episode is changed and player item is disposed
    // We dispose player after video page disposed
    _exitCoordinator.removeListener(_stopInteractiveWorkForExit);
    _stopInteractiveWorkForExit();
    _fullscreenListener();
    if (_fullscreenRequested != null) playerController.setWindowTransition(false);
    _playerSizeListener();
    _anime4kStateReaction();
    WidgetsBinding.instance.removeObserver(this);
    if (Utils.isDesktop()) {
      windowManager.removeListener(this);
    }
    playerTimer?.cancel();
    hideTimer?.cancel();
    mouseScrollerTimer?.cancel();
    hideVolumeUITimer?.cancel();
    animationController?.dispose();
    animationController = null;
    _overlayCoordinator
      ..removeListener(_handleOverlayChanged)
      ..dispose();
    // Reset player panel state
    playerController.lockPanel = false;
    playerController.showVideoController = true;
    playerController.showSeekTime = false;
    playerController.showBrightness = false;
    playerController.showVolume = false;
    playerController.showPlaySpeed = false;
    playerController.brightnessSeeking = false;
    playerController.volumeSeeking = false;
    playerController.canHidePlayerPanel = true;
    _tvControlsFocusNode.dispose();
    unawaited(_audioServiceCoordinator.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Observer(
      builder: (context) {
        return ClipRect(
          child: Container(
            color: Colors.black,
            child: MouseRegion(
              cursor: (videoPageController.isFullscreen &&
                      !playerController.showVideoController)
                  ? SystemMouseCursors.none
                  : SystemMouseCursors.basic,
              onHover: (PointerEvent pointerEvent) {
                if (!_acceptingInput) return;
                // workaround for android.
                // I don't know why, but android tap event will trigger onHover event.
                if (Utils.isDesktop()) {
                  if (pointerEvent.position.dy > 50 &&
                      pointerEvent.position.dy <
                          MediaQuery.of(context).size.height - 70) {
                    _handleHove();
                  } else {
                    if (!playerController.showVideoController) {
                      animationController?.forward();
                      playerController.showVideoController = true;
                    }
                  }
                }
              },
              child: Listener(
                onPointerSignal: (pointerSignal) {
                  if (!_canUsePlayer) return;
                  if (pointerSignal is PointerScrollEvent) {
                    if (_overlayCoordinator.blocksPlayerMouseWheelVolume) {
                      return;
                    }
                    _handleMouseScroller();
                    final scrollDelta = pointerSignal.scrollDelta;
                    final double volume =
                        playerController.volume - scrollDelta.dy / 60;
                    playerController.setVolume(volume);
                  }
                },
                child: SizedBox.expand(
                  child: Stack(alignment: Alignment.center, children: [
                    PlayerOverlayPresenter(
                      coordinator: _overlayCoordinator,
                      videoInfoBuilder: _buildVideoInfo,
                      otherBuilder: _buildPlayerBookmarks,
                      otherShowDragHandle: true,
                      otherUseSafeArea: true,
                      constraints: BoxConstraints(
                        maxHeight: MediaQuery.of(context).size.height * 3 / 4,
                        maxWidth: (Utils.isDesktop() || Utils.isTablet())
                            ? MediaQuery.of(context).size.width * 9 / 16
                            : MediaQuery.of(context).size.width,
                      ),
                      child: const SizedBox.shrink(),
                    ),
                    Center(
                        child: Focus(
                            // workaround for #461
                            // I don't know why, but the focus node will break popscope.
                            focusNode: widget.keyboardFocus,
                            autofocus: true,
                            onKeyEvent: (_, event) =>
                                _handlePlayerKeyEvent(event),
                            child: const PlayerItemSurface())),
                    (playerController.isBuffering ||
                            videoPageController.loading)
                        ? Positioned.fill(
                            child: Center(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const CircularProgressIndicator(),
                                  if (!videoPageController.loading) ...[
                                    const SizedBox(height: 12),
                                    const Text('缓冲中',
                                        style: TextStyle(color: Colors.white)),
                                  ],
                                ],
                              ),
                            ),
                          )
                        : Container(),
                    GestureDetector(
                      onTap: () {
                        _handleTap();
                      },
                      onDoubleTap: (playerController.lockPanel)
                          ? null
                          : () {
                              _handleDoubleTap();
                            },
                      onLongPressStart: (_) {
                        if (!_canUsePlayer || playerController.lockPanel) {
                          return;
                        }
                        setState(() {
                          playerController.showPlaySpeed = true;
                        });
                        lastPlayerSpeed = playerController.playerSpeed;
                        setPlaybackSpeed(2.0);
                      },
                      onLongPressEnd: (_) {
                        if (!_canUsePlayer || playerController.lockPanel) {
                          return;
                        }
                        setState(() {
                          playerController.showPlaySpeed = false;
                        });
                        setPlaybackSpeed(lastPlayerSpeed);
                      },
                      child: Container(
                        color: Colors.transparent,
                        width: double.infinity,
                        height: double.infinity,
                      ),
                    ),
                    // 播放器控制面板
                    _controlPanel(context),
                    // 播放器手势控制
                    PlayerGestures(
                      playerController: playerController,
                      animationController: animationController!,
                      brightnessVolumeGesture: brightnessVolumeGesture,
                      onDragStart: () {
                        if (_canUsePlayer) _handleGestureDragStart();
                      },
                      onDragEnd: () {
                        if (_canUsePlayer) handleProgressBarDragEnd();
                      },
                      onSeek: (pos) {
                        if (_canUsePlayer) playerController.seek(pos);
                      },
                      onSetBrightness: PipUtils.setBrightness,
                      startHideTimer: startHideTimer,
                    ),
                    if (_overlayCoordinator.visible ==
                        PlayerOverlay.subtitleSettings)
                      SubtitleSettingsOverlay(
                        playerController: playerController,
                        onClose: closeSubtitleSettingsOverlay,
                        onPickSubtitle: _pickAndLoadSubtitle,
                        onImportSubtitle: _importSubtitle,
                      ),
                  ]),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

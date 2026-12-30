import 'package:flutter/material.dart';
import 'package:flutter_mobx/flutter_mobx.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kanyingyin/bean/widget/embedded_native_control_area.dart';
import 'package:kanyingyin/utils/utils.dart';
import 'package:kanyingyin/utils/pip_utils.dart';
import 'package:kanyingyin/pages/video/video_page_controller_interface.dart';
import 'package:kanyingyin/bean/dialog/dialog_helper.dart';
import 'package:kanyingyin/pages/player/player_controller.dart';
import 'package:kanyingyin/pages/player/models/embedded_track_info.dart';
import 'package:flutter/services.dart';
import 'package:kanyingyin/bean/appbar/drag_to_move_bar.dart' as dtb;
import 'package:kanyingyin/utils/constants.dart';
import 'package:kanyingyin/features/settings/application/typed_settings.dart';
import 'package:audio_video_progress_bar/audio_video_progress_bar.dart';
import 'package:kanyingyin/services/timed_shutdown_service.dart';
import 'package:kanyingyin/pages/player/widgets/embedded_track_menus.dart';
import 'package:kanyingyin/features/player/application/anime4k_policy.dart';
import 'package:kanyingyin/pages/player/widgets/anime4k_status_label.dart';
import 'package:kanyingyin/features/player/presentation/player_network_speed_presenter.dart';
import 'package:kanyingyin/features/player/presentation/tv_remote_key_policy.dart';
import 'package:kanyingyin/features/player/presentation/player_timeline_progress_bar.dart';

class PlayerItemPanel extends StatefulWidget {
  const PlayerItemPanel({
    super.key,
    required this.onBackPressed,
    required this.setPlaybackSpeed,
    required this.changeEpisode,
    required this.handleFullscreen,
    required this.handleScreenShot,
    required this.handlePreNextEpisode,
    required this.handleProgressBarDragStart,
    required this.handleProgressBarDragEnd,
    required this.handleSuperResolutionChange,
    required this.animationController,
    required this.openMenu,
    required this.keyboardFocus,
    required this.startHideTimer,
    required this.cancelHideTimer,
    required this.skipOP,
    required this.showVideoInfo,
    required this.showSubtitleSettings,
    this.showBookmarks,
    required this.onConfirmTrackLanguage,
    required this.pauseForTimedShutdown,
    this.disableAnimations = false,
    this.tvMode = false,
    this.onTvBack,
  });

  final void Function(BuildContext) onBackPressed;
  final Future<void> Function(double) setPlaybackSpeed;
  final Future<void> Function(int, {int currentRoad, int offset}) changeEpisode;
  final void Function() openMenu;
  final void Function() handleFullscreen;
  final void Function() handleScreenShot;
  final void Function(ThumbDragDetails details) handleProgressBarDragStart;
  final void Function() handleProgressBarDragEnd;
  final Future<void> Function(Anime4kPreference preference)
      handleSuperResolutionChange;
  final AnimationController animationController;
  final FocusNode keyboardFocus;
  final void Function() startHideTimer;
  final void Function() cancelHideTimer;
  final void Function(String direction) handlePreNextEpisode;
  final void Function() skipOP;
  final void Function() showVideoInfo;
  final VoidCallback showSubtitleSettings;
  final VoidCallback? showBookmarks;
  final void Function(EmbeddedTrackInfo track) onConfirmTrackLanguage;
  final VoidCallback pauseForTimedShutdown;
  final bool disableAnimations;
  final bool tvMode;
  final VoidCallback? onTvBack;

  @override
  State<PlayerItemPanel> createState() => _PlayerItemPanelState();
}

class _PlayerItemPanelState extends State<PlayerItemPanel> {
  final TypedSettings setting = Modular.get<TypedSettings>();
  late bool haEnable;
  late Animation<Offset> topOffsetAnimation;
  late Animation<Offset> bottomOffsetAnimation;
  late Animation<Offset> leftOffsetAnimation;
  final IVideoPageController videoPageController =
      Modular.get<IVideoPageController>();
  final PlayerController playerController = Modular.get<PlayerController>();
  final TextEditingController textController = TextEditingController();
  final FocusNode textFieldFocus = FocusNode();
  // SVG Caches
  String? cachedSvgString;

  // 选择倍速
  void showSetSpeedSheet() {
    final double currentSpeed = playerController.playerSpeed;
    AppDialog.show<void>(builder: (context) {
      return AlertDialog(
        title: const Text('播放速度'),
        content: StatefulBuilder(
            builder: (BuildContext context, StateSetter setState) {
          return Wrap(
            spacing: 8,
            runSpacing: Utils.isDesktop() ? 8 : 0,
            children: [
              for (final double i in defaultPlaySpeedList) ...<Widget>[
                if (i == currentSpeed)
                  FilledButton(
                    onPressed: () async {
                      await widget.setPlaybackSpeed(i);
                      AppDialog.dismiss<void>();
                    },
                    child: Text(i.toString()),
                  )
                else
                  FilledButton.tonal(
                    onPressed: () async {
                      await widget.setPlaybackSpeed(i);
                      AppDialog.dismiss<void>();
                    },
                    child: Text(i.toString()),
                  ),
              ]
            ],
          );
        }),
        actions: <Widget>[
          TextButton(
            onPressed: () => AppDialog.dismiss<void>(),
            child: Text(
              '取消',
              style: TextStyle(color: Theme.of(context).colorScheme.outline),
            ),
          ),
          TextButton(
            onPressed: () async {
              await widget.setPlaybackSpeed(1.0);
              AppDialog.dismiss<void>();
            },
            child: const Text('默认速度'),
          ),
        ],
      );
    });
  }

  void showForwardChange() {
    AppDialog.show<void>(builder: (context) {
      String input = "";
      return AlertDialog(
        title: const Text('跳过秒数'),
        content: StatefulBuilder(
            builder: (BuildContext context, StateSetter setState) {
          return TextField(
            inputFormatters: [
              FilteringTextInputFormatter.digitsOnly, // 只允许输入数字
            ],
            decoration: InputDecoration(
              floatingLabelBehavior:
                  FloatingLabelBehavior.never, // 控制label的显示方式
              labelText: playerController.buttonSkipTime.toString(),
            ),
            onChanged: (value) {
              input = value;
            },
          );
        }),
        actions: <Widget>[
          TextButton(
            onPressed: () => AppDialog.dismiss<void>(),
            child: Text(
              '取消',
              style: TextStyle(color: Theme.of(context).colorScheme.outline),
            ),
          ),
          TextButton(
            onPressed: () async {
              if (input != "") {
                playerController.setButtonForwardTime(int.parse(input));
                AppDialog.dismiss<void>();
              } else {
                AppDialog.dismiss<void>();
              }
            },
            child: const Text('确定'),
          ),
        ],
      );
    });
  }

  @override
  void initState() {
    super.initState();
    topOffsetAnimation = Tween<Offset>(
      begin: const Offset(0.0, -1.0),
      end: const Offset(0.0, 0.0),
    ).animate(CurvedAnimation(
      parent: widget.animationController,
      curve: Curves.easeInOut,
    ));
    bottomOffsetAnimation = Tween<Offset>(
      begin: const Offset(0.0, 1.0),
      end: const Offset(0.0, 0.0),
    ).animate(CurvedAnimation(
      parent: widget.animationController,
      curve: Curves.easeInOut,
    ));
    leftOffsetAnimation = Tween<Offset>(
      begin: const Offset(1.0, 0.0),
      end: const Offset(0.0, 0.0),
    ).animate(CurvedAnimation(
      parent: widget.animationController,
      curve: Curves.easeInOut,
    ));
    haEnable =
        setting.getTyped<bool>(SettingBoxKey.hAenable, defaultValue: true);
    cacheSvgIcons();
  }

  void cacheSvgIcons() {}

  @override
  void dispose() {
    textController.dispose();
    textFieldFocus.dispose();
    super.dispose();
  }

  Widget forwardIcon() {
    return Tooltip(
      message: '快进${playerController.buttonSkipTime}秒，长按修改时间',
      child: GestureDetector(
        onLongPress: () => showForwardChange(),
        child: IconButton(
          icon: Image.asset(
            'assets/images/forward_80.png',
            color: Colors.white,
            height: 24,
          ),
          onPressed: () {
            widget.skipOP();
          },
        ),
      ),
    );
  }

  KeyEventResult _handleTvControlKey(BuildContext context, KeyEvent event) {
    if (!widget.tvMode || event is! KeyDownEvent) {
      return KeyEventResult.ignored;
    }
    final keyLabel = event.logicalKey.keyLabel.isNotEmpty
        ? event.logicalKey.keyLabel
        : event.logicalKey.debugName ?? '';
    switch (TvRemoteKeyPolicy.actionFor(keyLabel)) {
      case TvRemoteAction.playPause:
        playerController.playOrPause();
        return KeyEventResult.handled;
      case TvRemoteAction.back:
        final onTvBack = widget.onTvBack;
        if (onTvBack != null) {
          onTvBack();
        } else {
          widget.onBackPressed(context);
        }
        return KeyEventResult.handled;
      case TvRemoteAction.menu:
        widget.openMenu();
        return KeyEventResult.handled;
      default:
        return KeyEventResult.ignored;
    }
  }

  Widget _wrapTvControls(BuildContext context, Widget child) {
    if (!widget.tvMode) return child;
    return FocusTraversalGroup(
      key: const ValueKey<String>('player-tv-controls-focus-group'),
      child: Focus(
        onKeyEvent: (_, event) => _handleTvControlKey(context, event),
        child: child,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Observer(builder: (context) {
      final panel = Stack(
        alignment: Alignment.center,
        children: [
          //顶部渐变区域
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: Visibility(
              visible: !playerController.lockPanel &&
                  (widget.disableAnimations
                      ? playerController.showVideoController
                      : true),
              child: widget.disableAnimations
                  ? Container(
                      height: 50,
                      decoration: const BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            Colors.black45,
                            Colors.transparent,
                          ],
                        ),
                      ),
                    )
                  : SlideTransition(
                      position: topOffsetAnimation,
                      child: Container(
                        height: 50,
                        decoration: const BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [
                              Colors.black45,
                              Colors.transparent,
                            ],
                          ),
                        ),
                      ),
                    ),
            ),
          ),

          //底部渐变区域
          Positioned(
            bottom: 0,
            left: 0,
            right: 0,
            child: Visibility(
              visible: !playerController.lockPanel &&
                  (widget.disableAnimations
                      ? playerController.showVideoController
                      : true),
              child: widget.disableAnimations
                  ? Container(
                      height: 100,
                      decoration: const BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            Colors.transparent,
                            Colors.black45,
                          ],
                        ),
                      ),
                    )
                  : SlideTransition(
                      position: bottomOffsetAnimation,
                      child: Container(
                        height: 100,
                        decoration: const BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [
                              Colors.transparent,
                              Colors.black45,
                            ],
                          ),
                        ),
                      ),
                    ),
            ),
          ),
          // 顶部进度条
          Positioned(
              top: 25,
              child: playerController.showSeekTime
                  ? Wrap(
                      alignment: WrapAlignment.center,
                      children: <Widget>[
                        Container(
                          padding: const EdgeInsets.all(8.0),
                          decoration: BoxDecoration(
                            color: Colors.black54,
                            borderRadius: BorderRadius.circular(8.0), // 圆角
                          ),
                          child: Text(
                            playerController.currentPosition.compareTo(
                                        playerController.playerPosition) >
                                    0
                                ? '快进 ${playerController.currentPosition.inSeconds - playerController.playerPosition.inSeconds} 秒'
                                : '快退 ${playerController.playerPosition.inSeconds - playerController.currentPosition.inSeconds} 秒',
                            style: const TextStyle(
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ],
                    )
                  : Container()),
          // 顶部播放速度条
          Positioned(
              top: 25,
              child: playerController.showPlaySpeed
                  ? Wrap(
                      alignment: WrapAlignment.center,
                      children: <Widget>[
                        Container(
                          padding: const EdgeInsets.all(8.0),
                          decoration: BoxDecoration(
                            color: Colors.black54,
                            borderRadius: BorderRadius.circular(8.0), // 圆角
                          ),
                          child: const Row(
                            children: <Widget>[
                              Icon(Icons.fast_forward, color: Colors.white),
                              Text(
                                ' 倍速播放',
                                style: TextStyle(
                                  color: Colors.white,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    )
                  : Container()),
          // 亮度条
          Positioned(
              top: 25,
              child: playerController.showBrightness
                  ? Wrap(
                      alignment: WrapAlignment.center,
                      children: <Widget>[
                        Container(
                            padding: const EdgeInsets.all(8.0),
                            decoration: BoxDecoration(
                              color: Colors.black54,
                              borderRadius: BorderRadius.circular(8.0), // 圆角
                            ),
                            child: Row(
                              children: <Widget>[
                                const Icon(Icons.brightness_7,
                                    color: Colors.white),
                                Text(
                                  ' ${(playerController.brightness * 100).toInt()} %',
                                  style: const TextStyle(
                                    color: Colors.white,
                                  ),
                                ),
                              ],
                            )),
                      ],
                    )
                  : Container()),
          // 音量条
          Positioned(
              top: 25,
              child: playerController.showVolume
                  ? Wrap(
                      alignment: WrapAlignment.center,
                      children: <Widget>[
                        Container(
                            padding: const EdgeInsets.all(8.0),
                            decoration: BoxDecoration(
                              color: Colors.black54,
                              borderRadius: BorderRadius.circular(8.0), // 圆角
                            ),
                            child: Row(
                              children: <Widget>[
                                const Icon(Icons.volume_down,
                                    color: Colors.white),
                                Text(
                                  ' ${playerController.volume.toInt()}%',
                                  style: const TextStyle(
                                    color: Colors.white,
                                  ),
                                ),
                              ],
                            )),
                      ],
                    )
                  : Container()),
          // 右侧锁定按钮
          (Utils.isDesktop() || !videoPageController.isFullscreen)
              ? Container()
              : Positioned(
                  right: 0,
                  top: 0,
                  bottom: 0,
                  child: Visibility(
                    visible: widget.disableAnimations
                        ? playerController.showVideoController
                        : true,
                    child: widget.disableAnimations
                        ? leftControlWidget
                        : SlideTransition(
                            position: leftOffsetAnimation,
                            child: leftControlWidget),
                  ),
                ),
          // 自定义顶部组件
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: Visibility(
              visible: !playerController.lockPanel &&
                  (widget.disableAnimations
                      ? playerController.showVideoController
                      : true),
              child: widget.disableAnimations
                  ? topControlWidget
                  : SlideTransition(
                      position: topOffsetAnimation, child: topControlWidget),
            ),
          ),
          // 自定义播放器底部组件
          Positioned(
            bottom: 0,
            left: 0,
            right: 0,
            child: Visibility(
              visible: !playerController.lockPanel &&
                  (widget.disableAnimations
                      ? playerController.showVideoController
                      : true),
              child: widget.disableAnimations
                  ? bottomControlWidget
                  : SlideTransition(
                      position: bottomOffsetAnimation,
                      child: bottomControlWidget),
            ),
          ),
        ],
      );
      return _wrapTvControls(context, panel);
    });
  }

  Widget get bottomControlWidget {
    return Observer(builder: (context) {
      final networkSpeedText = PlayerNetworkSpeedPresenter.present(
          videoPageController.relayStatus?.bytesPerSecond,
          route: playerController.cloudSubtitleSession.value?.route,
          buffered: playerController.buffer - playerController.currentPosition,
          speed: playerController.playerSpeed);
      return SafeArea(
        top: false,
        bottom: videoPageController.isFullscreen,
        left: videoPageController.isFullscreen,
        right: videoPageController.isFullscreen,
        child: MouseRegion(
          cursor: (videoPageController.isFullscreen &&
                  !playerController.showVideoController)
              ? SystemMouseCursors.none
              : SystemMouseCursors.basic,
          onEnter: (_) {
            widget.cancelHideTimer();
          },
          onExit: (_) {
            widget.cancelHideTimer();
            widget.startHideTimer();
          },
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (!Utils.isDesktop() && !Utils.isTablet())
                Container(
                  padding: const EdgeInsets.only(left: 10.0, bottom: 10),
                  child: Text(
                    "${Utils.durationToString(playerController.currentPosition)} / ${Utils.durationToString(playerController.duration)}",
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12.0,
                      fontFeatures: [
                        FontFeature.tabularFigures(),
                      ],
                    ),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: PlayerTimelineProgressBar(
                  segments: playerController.timelineSegments.toList(),
                  thumbRadius: 8,
                  thumbGlowRadius: 18,
                  timeLabelLocation: Utils.isTablet()
                      ? TimeLabelLocation.sides
                      : TimeLabelLocation.none,
                  timeLabelTextStyle: const TextStyle(
                    color: Colors.white,
                    fontSize: 12.0,
                    fontFeatures: [
                      FontFeature.tabularFigures(),
                    ],
                  ),
                  progress: playerController.currentPosition,
                  buffered: playerController.buffer,
                  total: playerController.duration,
                  videoPath: playerController.isLocalPlayback
                      ? playerController.videoUrl
                      : null,
                  enablePreview: !playerController.lowMemoryMode,
                  onSeek: (duration) {
                    playerController.seek(duration);
                  },
                  onDragStart: (details) {
                    widget.handleProgressBarDragStart(details);
                  },
                  onDragUpdate: (details) =>
                      {playerController.currentPosition = details.timeStamp},
                  onDragEnd: () {
                    widget.handleProgressBarDragEnd();
                  },
                ),
              ),
              if (networkSpeedText != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(10, 4, 10, 0),
                  child: Text(
                    networkSpeedText,
                    maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white70,
                      fontSize: 12,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: Row(
                  children: [
                    IconButton(
                      color: Colors.white,
                      icon: Icon(playerController.playing
                          ? Icons.pause_rounded
                          : Icons.play_arrow_rounded),
                      tooltip: playerController.playing ? '暂停' : '播放',
                      onPressed: () {
                        playerController.playOrPause();
                      },
                    ),
                    // 更换选集
                    if (videoPageController.isFullscreen ||
                        Utils.isTablet() ||
                        Utils.isDesktop())
                      IconButton(
                        color: Colors.white,
                        icon: const Icon(Icons.skip_next_rounded),
                        tooltip: '下一集',
                        onPressed: () => widget.handlePreNextEpisode('next'),
                      ),
                    if (Utils.isDesktop())
                      Container(
                        padding: const EdgeInsets.only(left: 10.0),
                        child: Text(
                          "${Utils.durationToString(playerController.currentPosition)} / ${Utils.durationToString(playerController.duration)}",
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 16.0,
                            fontFeatures: [
                              FontFeature.tabularFigures(),
                            ],
                          ),
                        ),
                      ),

                    // 超分辨率
                    MenuAnchor(
                      consumeOutsideTap: true,
                      onOpen: () {
                        widget.cancelHideTimer();
                        playerController.canHidePlayerPanel = false;
                      },
                      onClose: () {
                        widget.cancelHideTimer();
                        widget.startHideTimer();
                        playerController.canHidePlayerPanel = true;
                      },
                      builder: (BuildContext context, MenuController controller,
                          Widget? child) {
                        return TextButton(
                          onPressed: () {
                            if (controller.isOpen) {
                              controller.close();
                            } else {
                              controller.open();
                            }
                          },
                          child: Anime4kStatusLabel(
                            preference: playerController.anime4kPreference,
                            runtimeState: playerController.anime4kRuntimeState,
                            style: const TextStyle(color: Colors.white),
                          ),
                        );
                      },
                      menuChildren: List<MenuItemButton>.generate(
                        3,
                        (int index) => MenuItemButton(
                          onPressed: () async {
                            await widget.handleSuperResolutionChange(
                              Anime4kPreference.values[index],
                            );
                          },
                          child: Container(
                            height: 48,
                            constraints: BoxConstraints(minWidth: 112),
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: Text(
                                switch (Anime4kPreference.values[index]) {
                                  Anime4kPreference.off => '关闭',
                                  Anime4kPreference.efficiency => '效率档',
                                  Anime4kPreference.quality => '质量档',
                                },
                                style: TextStyle(
                                  color: playerController.anime4kPreference ==
                                          Anime4kPreference.values[index]
                                      ? Theme.of(context).colorScheme.primary
                                      : null,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    // 倍速播放
                    MenuAnchor(
                      consumeOutsideTap: true,
                      onOpen: () {
                        widget.cancelHideTimer();
                        playerController.canHidePlayerPanel = false;
                      },
                      onClose: () {
                        widget.cancelHideTimer();
                        widget.startHideTimer();
                        playerController.canHidePlayerPanel = true;
                      },
                      builder: (BuildContext context, MenuController controller,
                          Widget? child) {
                        return TextButton(
                          onPressed: () {
                            if (controller.isOpen) {
                              controller.close();
                            } else {
                              controller.open();
                            }
                          },
                          child: Text(
                            playerController.playerSpeed == 1.0
                                ? '倍速'
                                : '${playerController.playerSpeed}x',
                            style: const TextStyle(color: Colors.white),
                          ),
                        );
                      },
                      menuChildren: [
                        for (final double i
                            in defaultPlaySpeedList) ...<MenuItemButton>[
                          MenuItemButton(
                            onPressed: () async {
                              await widget.setPlaybackSpeed(i);
                            },
                            child: Container(
                              height: 48,
                              constraints: BoxConstraints(minWidth: 112),
                              child: Align(
                                alignment: Alignment.centerLeft,
                                child: Text(
                                  '${i}x',
                                  style: TextStyle(
                                    color: i == playerController.playerSpeed
                                        ? Theme.of(context).colorScheme.primary
                                        : null,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    EmbeddedTrackMenus(
                      playerController: playerController,
                      showSubtitleSettings: widget.showSubtitleSettings,
                      onConfirmTrackLanguage: widget.onConfirmTrackLanguage,
                      onMenuOpen: () {
                        widget.cancelHideTimer();
                        playerController.canHidePlayerPanel = false;
                      },
                      onMenuClose: () {
                        widget.startHideTimer();
                        playerController.canHidePlayerPanel = true;
                      },
                    ),
                    MenuAnchor(
                      consumeOutsideTap: true,
                      onOpen: () {
                        widget.cancelHideTimer();
                        playerController.canHidePlayerPanel = false;
                      },
                      onClose: () {
                        widget.cancelHideTimer();
                        widget.startHideTimer();
                        playerController.canHidePlayerPanel = true;
                      },
                      builder: (BuildContext context, MenuController controller,
                          Widget? child) {
                        return IconButton(
                          onPressed: () {
                            if (controller.isOpen) {
                              controller.close();
                            } else {
                              controller.open();
                            }
                          },
                          icon: const Icon(
                            Icons.aspect_ratio_rounded,
                            color: Colors.white,
                          ),
                          tooltip: '视频比例',
                        );
                      },
                      menuChildren: [
                        for (final entry in aspectRatioTypeMap.entries)
                          MenuItemButton(
                            onPressed: () =>
                                playerController.setAspectRatioType(entry.key),
                            child: Container(
                              height: 48,
                              constraints: BoxConstraints(minWidth: 112),
                              child: Align(
                                alignment: Alignment.centerLeft,
                                child: Text(
                                  entry.value,
                                  style: TextStyle(
                                    color: entry.key ==
                                            playerController.aspectRatioType
                                        ? Theme.of(context).colorScheme.primary
                                        : null,
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                    (!videoPageController.isFullscreen &&
                            !Utils.isTablet() &&
                            !Utils.isDesktop())
                        ? Container()
                        : IconButton(
                            color: Colors.white,
                            icon: const Icon(Icons.menu_open_rounded),
                            tooltip: '选集面板',
                            onPressed: () {
                              videoPageController.showTabBody =
                                  !videoPageController.showTabBody;
                              widget.openMenu();
                            },
                          ),
                    (Utils.isTablet() &&
                            videoPageController.isFullscreen &&
                            MediaQuery.of(context).size.height <
                                MediaQuery.of(context).size.width)
                        ? Container()
                        : IconButton(
                            color: Colors.white,
                            icon: Icon(videoPageController.isFullscreen
                                ? Icons.fullscreen_exit_rounded
                                : Icons.fullscreen_rounded),
                            tooltip: videoPageController.isFullscreen
                                ? '退出全屏'
                                : '全屏',
                            onPressed: () {
                              widget.handleFullscreen();
                            },
                          ),
                  ],
                ),
              ),
              if (Utils.isTablet() || Utils.isDesktop())
                const SizedBox(height: 6),
            ],
          ),
        ),
      );
    });
  }

  Widget get topControlWidget {
    return Observer(builder: (context) {
      return EmbeddedNativeControlArea(
        requireOffset: !videoPageController.isFullscreen,
        child: SafeArea(
          top: false,
          bottom: false,
          left: videoPageController.isFullscreen,
          right: videoPageController.isFullscreen,
          child: MouseRegion(
            cursor: (videoPageController.isFullscreen &&
                    !playerController.showVideoController)
                ? SystemMouseCursors.none
                : SystemMouseCursors.basic,
            onEnter: (_) {
              widget.cancelHideTimer();
            },
            onExit: (_) {
              widget.cancelHideTimer();
              widget.startHideTimer();
            },
            child: Row(
              children: [
                IconButton(
                  autofocus: widget.tvMode,
                  color: Colors.white,
                  icon: const Icon(Icons.arrow_back_rounded),
                  tooltip: '返回',
                  onPressed: () {
                    widget.onBackPressed(context);
                  },
                ),
                // 拖动条
                Expanded(
                  child: dtb.DragToMoveArea(
                    child: Text(
                      ' ${_buildPlaybackTitle()}',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize:
                            Theme.of(context).textTheme.titleMedium!.fontSize,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                ),
                // 跳过
                forwardIcon(),
                if (!videoPageController.isFullscreen)
                  IconButton(
                    onPressed: () async {
                      if (videoPageController.isPip) {
                        await PipUtils.exitPIPWindow();
                      } else {
                        await PipUtils.enterPIPWindow(
                          width: playerController.playerWidth,
                          height: playerController.playerHeight,
                        );
                      }
                      videoPageController.isPip = !videoPageController.isPip;
                    },
                    tooltip: '画中画',
                    icon: const Icon(
                      Icons.picture_in_picture,
                      color: Colors.white,
                    ),
                  ),
                MenuAnchor(
                  consumeOutsideTap: true,
                  onOpen: () {
                    widget.cancelHideTimer();
                    playerController.canHidePlayerPanel = false;
                  },
                  onClose: () {
                    widget.cancelHideTimer();
                    widget.startHideTimer();
                    playerController.canHidePlayerPanel = true;
                  },
                  builder: (BuildContext context, MenuController controller,
                      Widget? child) {
                    return IconButton(
                      onPressed: () {
                        if (controller.isOpen) {
                          controller.close();
                        } else {
                          controller.open();
                        }
                      },
                      tooltip: '更多选项',
                      icon: const Icon(
                        Icons.more_vert,
                        color: Colors.white,
                      ),
                    );
                  },
                  menuChildren: [
                    if (widget.showBookmarks != null)
                      MenuItemButton(
                        onPressed: widget.showBookmarks,
                        child: Container(
                          height: 48,
                          constraints: const BoxConstraints(minWidth: 112),
                          alignment: Alignment.centerLeft,
                          child: const Text('书签/章节'),
                        ),
                      ),
                    MenuItemButton(
                      onPressed: widget.showSubtitleSettings,
                      child: Container(
                        height: 48,
                        constraints: BoxConstraints(minWidth: 112),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: Text(
                            "字幕",
                            style: TextStyle(
                              color: playerController
                                          .currentSubtitlePath.isNotEmpty ||
                                      playerController
                                          .lastSubtitlePath.isNotEmpty
                                  ? Theme.of(context).colorScheme.primary
                                  : null,
                            ),
                          ),
                        ),
                      ),
                    ),
                    MenuItemButton(
                      onPressed: () {
                        widget.showVideoInfo();
                      },
                      child: Container(
                        height: 48,
                        constraints: BoxConstraints(minWidth: 112),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: Text("视频详情"),
                        ),
                      ),
                    ),
                    MenuItemButton(
                      onPressed: () {
                        playerController.lanunchExternalPlayer();
                      },
                      child: Container(
                        height: 48,
                        constraints: BoxConstraints(minWidth: 112),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: Text("外部播放"),
                        ),
                      ),
                    ),
                    // 定时关闭
                    SubmenuButton(
                      menuChildren: [
                        MenuItemButton(
                          onPressed: () {
                            TimedShutdownService().cancel();
                          },
                          child: Container(
                            height: 48,
                            constraints: BoxConstraints(minWidth: 112),
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: Text(
                                "不开启",
                                style: TextStyle(
                                  color: !TimedShutdownService().isActive
                                      ? Theme.of(context).colorScheme.primary
                                      : null,
                                ),
                              ),
                            ),
                          ),
                        ),
                        for (final int minutes in [15, 30, 60])
                          MenuItemButton(
                            onPressed: () {
                              TimedShutdownService().start(minutes,
                                  onExpired: widget.pauseForTimedShutdown);
                              AppDialog.showToast(
                                  message:
                                      '已设置 ${TimedShutdownService().formatMinutesToDisplay(minutes)} 后定时关闭');
                            },
                            child: Container(
                              height: 48,
                              constraints: BoxConstraints(minWidth: 112),
                              child: Align(
                                alignment: Alignment.centerLeft,
                                child: Text(
                                  "$minutes 分钟",
                                  style: TextStyle(
                                    color: TimedShutdownService().setMinutes ==
                                            minutes
                                        ? Theme.of(context).colorScheme.primary
                                        : null,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        MenuItemButton(
                          onPressed: () {
                            TimedShutdownService.showCustomTimerDialog(
                              onExpired: widget.pauseForTimedShutdown,
                            );
                          },
                          child: Container(
                            height: 48,
                            constraints: BoxConstraints(minWidth: 112),
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: Text("自定义"),
                            ),
                          ),
                        ),
                      ],
                      child: Container(
                        height: 48,
                        constraints: BoxConstraints(minWidth: 112),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: ValueListenableBuilder<int>(
                            valueListenable:
                                TimedShutdownService().remainingSecondsNotifier,
                            builder: (context, remainingSeconds, child) {
                              return Text(
                                remainingSeconds > 0
                                    ? "定时关闭 (${TimedShutdownService().formatRemainingTime()})"
                                    : "定时关闭",
                              );
                            },
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      );
    });
  }

  String _buildPlaybackTitle() {
    final title = videoPageController.title.trim();
    final road = videoPageController.roadList;
    if (road.isEmpty) return title;

    final currentRoad = videoPageController.currentRoad;
    if (currentRoad < 0 || currentRoad >= road.length) return title;

    final identifiers = road[currentRoad].identifier;
    final currentEpisode = videoPageController.currentEpisode;
    if (currentEpisode <= 0 || currentEpisode > identifiers.length) {
      return title;
    }

    final episodeTitle = identifiers[currentEpisode - 1].trim();
    if (episodeTitle.isEmpty) return title;
    if (title.isEmpty) return episodeTitle;

    final normalizedTitle = _normalizeTitle(title);
    final normalizedEpisode = _normalizeTitle(episodeTitle);
    if (normalizedTitle.isNotEmpty &&
        normalizedEpisode.startsWith(normalizedTitle)) {
      return episodeTitle;
    }
    return '$title $episodeTitle';
  }

  String _normalizeTitle(String value) {
    return value
        .toLowerCase()
        .replaceAll(RegExp(r'[\s._\-\[\]\(\)\u3000]+'), '');
  }

  Widget get leftControlWidget {
    return Observer(builder: (context) {
      return SafeArea(
        top: false,
        bottom: false,
        left: videoPageController.isFullscreen,
        right: videoPageController.isFullscreen,
        child: Column(
          children: [
            const Spacer(),
            (playerController.lockPanel)
                ? Container()
                : IconButton(
                    icon: const Icon(
                      Icons.photo_camera_outlined,
                      color: Colors.white,
                    ),
                    tooltip: '截图',
                    onPressed: () {
                      widget.handleScreenShot();
                    },
                  ),
            IconButton(
              icon: Icon(
                playerController.lockPanel
                    ? Icons.lock_outline
                    : Icons.lock_open,
                color: Colors.white,
              ),
              tooltip: playerController.lockPanel ? '解锁面板' : '锁定面板',
              onPressed: () {
                playerController.lockPanel = !playerController.lockPanel;
              },
            ),
            const Spacer(),
          ],
        ),
      );
    });
  }
}

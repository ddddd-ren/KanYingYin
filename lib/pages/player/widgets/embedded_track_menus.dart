import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter/services.dart' show KeyUpEvent, LogicalKeyboardKey;
import 'package:flutter_mobx/flutter_mobx.dart';
import 'package:kanyingyin/features/player/presentation/player_control_style.dart';
import 'package:kanyingyin/pages/player/models/embedded_track_info.dart';
import 'package:kanyingyin/pages/player/player_controller.dart';
import 'package:kanyingyin/pages/player/widgets/cloud_subtitle_picker.dart';
import 'package:path/path.dart' as p;

class EmbeddedTrackMenus extends StatelessWidget {
  const EmbeddedTrackMenus({
    super.key,
    required this.playerController,
    required this.showSubtitleSettings,
    required this.onConfirmTrackLanguage,
    required this.onMenuOpen,
    required this.onMenuClose,
  });

  final PlayerController playerController;
  final VoidCallback showSubtitleSettings;
  final void Function(EmbeddedTrackInfo track) onConfirmTrackLanguage;
  final VoidCallback onMenuOpen;
  final VoidCallback onMenuClose;

  @override
  Widget build(BuildContext context) => Observer(
        builder: (_) => Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _subtitleMenu(context),
            _audioMenu(context),
          ],
        ),
      );

  Widget _subtitleMenu(BuildContext context) => MenuAnchor(
        style: PlayerControlStyle.trackMenu,
        consumeOutsideTap: true,
        onOpen: onMenuOpen,
        onClose: onMenuClose,
        builder: (_, controller, __) => _keyboardDismissibleTrigger(
          controller: controller,
          child: TextButton(
            style: PlayerControlStyle.trigger(controller.isOpen),
            onPressed: () =>
                controller.isOpen ? controller.close() : controller.open(),
            child: Text(
              '字幕',
              style: PlayerControlStyle.label.copyWith(
                color: !controller.isOpen &&
                        (playerController
                                .selectedEmbeddedSubtitleTrackId.isNotEmpty ||
                            playerController.currentSubtitlePath.isNotEmpty)
                    ? PlayerControlStyle.progress(context)
                    : Colors.white,
              ),
            ),
          ),
        ),
        menuChildren: [
          _menuItem(
            context,
            title: '关闭字幕',
            selected:
                playerController.selectedEmbeddedSubtitleTrackId.isEmpty &&
                    playerController.currentSubtitlePath.isEmpty,
            onPressed: playerController.clearSubtitle,
          ),
          for (final track
              in playerController.availableEmbeddedSubtitleTracks) ...[
            _trackItem(
              context,
              track,
              selected:
                  playerController.selectedEmbeddedSubtitleTrackId == track.id,
              onPressed: () =>
                  playerController.selectEmbeddedSubtitleTrack(track.id),
            ),
            if (!track.isLanguageResolved)
              _menuItem(
                context,
                title: '确认语言',
                onPressed: () => onConfirmTrackLanguage(track),
              ),
          ],
          if (playerController.cloudSubtitleSession.value
              case final session?) ...[
            const Divider(
                height: 1, indent: 12, endIndent: 12, color: Colors.white24),
            for (final sub in playerController.cloudSubtitleCandidates)
              _menuItem(context,
                  title: p.posix.basename(sub.path),
                  subtitle:
                      '网盘外挂 · ${p.posix.extension(sub.path).substring(1).toUpperCase()}',
                  selected:
                      playerController.selectedCloudSubtitle.value == sub.path,
                  onPressed: () => playerController.selectCloudSubtitle(sub)),
            _menuItem(context, title: '选择网盘字幕或关联文件夹', onPressed: () async {
              final choice = await showDialog<CloudSubtitlePick>(
                  context: context,
                  builder: (_) => CloudSubtitlePicker(session));
              if (choice == null ||
                  !identical(
                      session, playerController.cloudSubtitleSession.value)) {
                return;
              }
              if (choice.file case final file?) {
                await playerController.selectCloudSubtitle(file);
              } else {
                await playerController.refreshCloudSubtitles(
                    link: choice.folder, unlink: choice.folder == null);
              }
            }),
            _menuItem(context,
                title: playerController.cloudSubtitleBusy.value
                    ? '正在读取网盘字幕…'
                    : '重新匹配网盘字幕',
                onPressed: playerController.cloudSubtitleBusy.value
                    ? null
                    : () => playerController.refreshCloudSubtitles()),
          ],
          const Divider(
              height: 1, indent: 12, endIndent: 12, color: Colors.white24),
          _menuItem(
            context,
            title: '外部字幕与字幕设置',
            selected: playerController.currentSubtitlePath.isNotEmpty &&
                playerController.selectedCloudSubtitle.value == null,
            actionIcon: Icons.settings_outlined,
            onPressed: showSubtitleSettings,
          ),
        ],
      );

  Widget _audioMenu(BuildContext context) => MenuAnchor(
        style: PlayerControlStyle.trackMenu,
        consumeOutsideTap: true,
        onOpen: onMenuOpen,
        onClose: onMenuClose,
        builder: (_, controller, __) => Tooltip(
          message: '选择影片配音语言和音轨',
          child: _keyboardDismissibleTrigger(
            controller: controller,
            child: TextButton(
              style: PlayerControlStyle.trigger(controller.isOpen),
              onPressed: () =>
                  controller.isOpen ? controller.close() : controller.open(),
              child: const Text('配音/音轨', style: PlayerControlStyle.label),
            ),
          ),
        ),
        menuChildren: playerController.availableAudioTracks.isEmpty
            ? [
                _menuItem(context, title: '未检测到音轨', onPressed: null),
              ]
            : [
                for (final track in playerController.availableAudioTracks) ...[
                  _trackItem(
                    context,
                    track,
                    selected: playerController.selectedAudioTrackId == track.id,
                    onPressed: () =>
                        playerController.selectAudioTrack(track.id),
                  ),
                  if (!track.isLanguageResolved)
                    _menuItem(
                      context,
                      title: '确认语言',
                      onPressed: () => onConfirmTrackLanguage(track),
                    ),
                ],
              ],
      );

  Widget _keyboardDismissibleTrigger({
    required MenuController controller,
    required Widget child,
  }) =>
      Focus(
        onKeyEvent: (_, event) {
          if (event is KeyUpEvent &&
              event.logicalKey == LogicalKeyboardKey.escape &&
              controller.isOpen) {
            controller.close();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: child,
      );

  MenuItemButton _trackItem(
    BuildContext context,
    EmbeddedTrackInfo track, {
    required bool selected,
    required VoidCallback onPressed,
  }) =>
      _menuItem(
        context,
        title: track.primaryLabel,
        subtitle: track.detailLabel,
        selected: selected,
        onPressed: onPressed,
      );

  MenuItemButton _menuItem(
    BuildContext context, {
    required String title,
    String subtitle = '',
    bool selected = false,
    IconData? actionIcon,
    required VoidCallback? onPressed,
  }) =>
      MenuItemButton(
        onPressed: onPressed,
        style: PlayerControlStyle.choice(context, selected, onVideo: true),
        trailingIcon: actionIcon != null && !selected
            ? Icon(actionIcon, size: 18, color: PlayerControlStyle.detail)
            : PlayerControlStyle.check(context, selected, onVideo: true),
        child: Tooltip(
          message: subtitle.isEmpty ? title : '$title\n$subtitle',
          excludeFromSemantics: true,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 190, maxWidth: 300),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  ),
                ),
                if (subtitle.isNotEmpty)
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: PlayerControlStyle.detail,
                        ),
                  ),
              ],
            ),
          ),
        ),
      );
}

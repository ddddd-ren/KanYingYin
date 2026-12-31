import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:kanyingyin/features/episode_matching/application/manual_episode_match_controller.dart';
import 'package:kanyingyin/features/episode_matching/domain/manual_episode_match.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';

typedef ManualEpisodeSaveCallback = Future<void> Function(
  TmdbMetadata metadata,
  int seasonNumber,
  List<ManualEpisodeAssignment> assignments,
);

final class ManualEpisodeMatchDialog<TResult> extends StatefulWidget {
  const ManualEpisodeMatchDialog({
    super.key,
    required this.controller,
    required this.onSave,
    this.workChanges,
  });

  final ManualEpisodeMatchController controller;
  final ManualEpisodeSaveCallback onSave;
  final List<String> Function(TmdbMetadata, List<ManualEpisodeAssignment>)?
      workChanges;

  @override
  State<ManualEpisodeMatchDialog<TResult>> createState() =>
      _ManualEpisodeMatchDialogState<TResult>();
}

final class _ManualEpisodeMatchDialogState<TResult>
    extends State<ManualEpisodeMatchDialog<TResult>> {
  bool _saving = false;
  bool _confirming = false;
  String? _saveError;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_refresh);
    unawaited(_loadCatalog());
  }

  @override
  void dispose() {
    widget.controller.removeListener(_refresh);
    super.dispose();
  }

  Future<void> _loadCatalog([int? season]) async {
    try {
      _saveError = null;
      if (season == null) {
        await widget.controller.initialize();
      } else {
        await widget.controller.selectSeason(season);
      }
    } on Object {
      // 控制器已经保存可展示的错误文本。
    }
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  Future<void> _save() async {
    final seasonNumber = widget.controller.selectedSeasonNumber;
    if (_confirming ||
        _saving ||
        seasonNumber == null ||
        !widget.controller.canComplete) {
      return;
    }
    try {
      final metadata = widget.controller.metadata;
      final assignments = widget.controller.assignments;
      final changes = widget.workChanges?.call(metadata, assignments);
      if (changes != null && changes.isNotEmpty) {
        _confirming = true;
        try {
          final confirmed =
              await _confirmWorkChange(metadata, changes, assignments.length);
          if (!mounted || !confirmed) return;
        } finally {
          _confirming = false;
        }
      }
      setState(() {
        _saving = true;
        _saveError = null;
      });
      await widget.onSave(metadata, seasonNumber, assignments);
      if (mounted) Navigator.of(context).pop<TResult>();
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _saveError = error is StateError
            ? error.message
            : error.toString().replaceFirst(
                  RegExp(r'^\w+(?:Error|Exception):\s*'),
                  '',
                );
      });
    }
  }

  Future<bool> _confirmWorkChange(
    TmdbMetadata metadata,
    List<String> changes,
    int total,
  ) async {
    return await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('确认更换作品'),
            scrollable: true,
            content: SizedBox(
              width: 480,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (total > changes.length) Text('本次共保存 $total 个文件的匹配结果。'),
                  Text('将以下 ${changes.length} 个文件改为《${metadata.title}》'
                      '（TMDB ${metadata.id}），并替换这些文件原有的匹配规则。'),
                  const SizedBox(height: 12),
                  for (final change in changes)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Text(change,
                          style: Theme.of(context).textTheme.bodySmall),
                    ),
                  const Text('未选择的文件和网盘原文件不会改变。'),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(false),
                child: const Text('返回检查'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(context).pop(true),
                child: const Text('确认更换'),
              ),
            ],
          ),
        ) ??
        false;
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.sizeOf(context);
    final width = math.min(980.0, math.max(300.0, media.width - 48));
    final height = math.min(720.0, math.max(440.0, media.height - 48));
    return Dialog(
      key: const ValueKey<String>('manual-episode-match-dialog'),
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        width: width,
        height: height,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            _header(context),
            const Divider(height: 1),
            _seasonSelector(context),
            const Divider(height: 1),
            Expanded(child: _body(context)),
            const Divider(height: 1),
            _actions(context),
          ],
        ),
      ),
    );
  }

  Widget _header(BuildContext context) {
    final metadata = widget.controller.metadata;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 12, 14),
      child: Row(
        children: <Widget>[
          const Icon(Icons.video_collection_outlined),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text('匹配剧集', style: Theme.of(context).textTheme.titleLarge),
                const SizedBox(height: 3),
                Text(
                  metadata.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: '关闭',
            onPressed: _saving ? null : () => Navigator.of(context).pop(),
            icon: const Icon(Icons.close),
          ),
        ],
      ),
    );
  }

  Widget _seasonSelector(BuildContext context) {
    final controller = widget.controller;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
      child: Row(
        children: <Widget>[
          const Text('季度'),
          const SizedBox(width: 12),
          Flexible(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 220),
              child: DropdownButtonFormField<int>(
                key: ValueKey((
                  controller.selectedSeasonNumber,
                  controller.operationError
                )),
                initialValue: controller.selectedSeasonNumber,
                isExpanded: true,
                decoration: const InputDecoration(
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
                hint: const Text('选择季度'),
                items: controller.availableSeasons
                    .map(
                      (season) => DropdownMenuItem<int>(
                        value: season.seasonNumber,
                        child: Text(
                          season.seasonNumber == 0
                              ? '特别篇（第 0 季）'
                              : season.name.trim().isEmpty
                                  ? '第 ${season.seasonNumber} 季'
                                  : season.name,
                        ),
                      ),
                    )
                    .toList(growable: false),
                onChanged: controller.loadingDetails ||
                        controller.loadingSeason ||
                        _saving
                    ? null
                    : (value) {
                        if (value != null) {
                          unawaited(_loadCatalog(value));
                        }
                      },
              ),
            ),
          ),
          if (controller.loadingDetails || controller.loadingSeason) ...[
            const SizedBox(width: 12),
            const SizedBox.square(
              dimension: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ],
        ],
      ),
    );
  }

  Widget _body(BuildContext context) {
    final controller = widget.controller;
    final error = _saveError ?? controller.operationError;
    if (controller.loadingDetails && controller.availableSeasons.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (controller.selectedSeasonNumber == null) {
      return _message(error ?? '请选择季度');
    }
    if (controller.episodes.isEmpty) {
      return _message(error ?? '当前季度没有可匹配的剧集');
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (error != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
            child: Text(
              error,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        Expanded(
          child: ListView.separated(
            padding: const EdgeInsets.all(20),
            itemCount: controller.items.length,
            separatorBuilder: (_, __) => const SizedBox(height: 10),
            itemBuilder: (context, index) =>
                _resourceRow(context, controller.items[index]),
          ),
        ),
      ],
    );
  }

  Widget _resourceRow(
    BuildContext context,
    ManualEpisodeMatchItem item,
  ) {
    final controller = widget.controller;
    final title =
        Text(item.originalName, maxLines: 2, overflow: TextOverflow.ellipsis);
    final dropdown = _episodeDropdown(controller, item);
    return LayoutBuilder(builder: (context, constraints) {
      if (constraints.maxWidth < 500) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [title, const SizedBox(height: 6), dropdown],
        );
      }
      return Row(children: [
        Expanded(child: title),
        const SizedBox(width: 16),
        SizedBox(width: 330, child: dropdown),
      ]);
    });
  }

  Widget _episodeDropdown(
      ManualEpisodeMatchController controller, ManualEpisodeMatchItem item) {
    final assignment = controller.assignmentFor(item.resourceId);
    final selected = switch (assignment?.mode) {
      ManualEpisodeAssignmentMode.mapped =>
        'episode:${assignment!.episodeNumber}',
      ManualEpisodeAssignmentMode.keepOriginal => 'keep',
      ManualEpisodeAssignmentMode.restoreAutomatic => 'restore',
      null => null,
    };
    return DropdownButtonFormField<String>(
      key: ValueKey<String>(
        '${item.resourceId}:${controller.selectedSeasonNumber}:$selected',
      ),
      initialValue: selected,
      isExpanded: true,
      decoration: const InputDecoration(
        isDense: true,
        border: OutlineInputBorder(),
      ),
      hint: Text(item.manualOverride && item.existingEpisodeNumber != null
          ? '已指定第 ${item.existingSeasonNumber} 季第 ${item.existingEpisodeNumber} 集'
          : '未匹配'),
      items: <DropdownMenuItem<String>>[
        for (final episode in controller.episodes)
          DropdownMenuItem<String>(
            value: 'episode:${episode.episodeNumber}',
            child: Text(
              '第 ${episode.episodeNumber} 集 ${episode.name}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        const DropdownMenuItem<String>(
          value: 'keep',
          child: Text('保留原名'),
        ),
        const DropdownMenuItem<String>(
          value: 'restore',
          child: Text('恢复自动识别'),
        ),
        if (assignment != null)
          const DropdownMenuItem<String>(
            value: 'clear',
            child: Text('取消本次选择'),
          ),
      ],
      onChanged: _saving || controller.loadingSeason
          ? null
          : (value) {
              if (value == null || value == 'clear') {
                controller.clearAssignment(item.resourceId);
              } else if (value == 'keep') {
                controller.keepOriginal(item.resourceId);
              } else if (value == 'restore') {
                controller.restoreAutomatic(item.resourceId);
              } else {
                controller.assignEpisode(
                  item.resourceId,
                  int.parse(value.substring('episode:'.length)),
                );
              }
            },
    );
  }

  Widget _message(String message) => Center(child: Text(message));

  Widget _actions(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: <Widget>[
          TextButton(
            onPressed: _saving ? null : () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          const SizedBox(width: 10),
          FilledButton(
            onPressed: widget.controller.canComplete && !_saving ? _save : null,
            child: _saving
                ? const SizedBox.square(
                    dimension: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Text('完成'),
          ),
        ],
      ),
    );
  }
}

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:kanyingyin/features/episode_matching/application/manual_episode_match_controller.dart';
import 'package:kanyingyin/features/episode_matching/domain/manual_episode_match.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/services/tmdb/tmdb_episode_section.dart';
import 'package:kanyingyin/services/tmdb/tmdb_error.dart';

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

  Future<void> _loadCatalog([int? season, TmdbEpisodeSection? section]) async {
    try {
      _saveError = null;
      if (section != null) {
        await widget.controller.selectSection(section);
      } else if (season == null) {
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
      // 先让保存状态绘制出来，再执行较大的索引更新。
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
      await widget.onSave(metadata, seasonNumber, assignments);
      if (mounted) Navigator.of(context).pop<TResult>();
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _saveError = tmdbErrorMessage(error, fallback: '保存匹配失败，请重试');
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
    final seasons = controller.availableSeasons;
    final sections = controller.availableSections;
    final current = controller.selectedSection;
    // 下拉值只在当前菜单中定位，提交时始终使用对应的标准季号和集号。
    final selected = current == null
        ? seasons.indexWhere(
            (s) => s.seasonNumber == controller.selectedSeasonNumber)
        : seasons.length + sections.indexWhere((s) => s.key == current.key);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            const Text('季度'),
            const SizedBox(width: 12),
            Flexible(
              child: DropdownButtonFormField<int>(
                key: ValueKey((selected, controller.operationError)),
                initialValue: selected < 0 ? null : selected,
                isExpanded: true,
                decoration: const InputDecoration(
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
                hint: const Text('选择季度'),
                items: [
                  for (final (index, season) in seasons.indexed)
                    DropdownMenuItem<int>(
                      value: index,
                      child: Text(
                        _seasonLabel(season),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  for (final (index, section) in sections.indexed)
                    DropdownMenuItem<int>(
                      value: seasons.length + index,
                      child: Text(
                        _sectionLabel(section),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: controller.loadingDetails ||
                        controller.loadingSeason ||
                        _saving
                    ? null
                    : (value) {
                        if (value == null) return;
                        if (value < seasons.length) {
                          unawaited(_loadCatalog(seasons[value].seasonNumber));
                        } else {
                          unawaited(_loadCatalog(
                              null, sections[value - seasons.length]));
                        }
                      },
              ),
            ),
            if (controller.loadingDetails || controller.loadingSeason) ...[
              const SizedBox(width: 12),
              const SizedBox.square(
                dimension: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ],
          ]),
          if (current != null) ...[
            const SizedBox(height: 6),
            Text(
              '按分组顺序显示，保存为 TMDB 标准第 ${current.seasonNumber} 季的集号。',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ],
      ),
    );
  }

  String _seasonLabel(TmdbSeasonMetadata season) {
    if (season.seasonNumber == 0) return '特别篇（第 0 季）';
    final label = '第 ${season.seasonNumber} 季';
    final name = season.name.trim();
    return name.isEmpty || name == label ? label : '$label · $name';
  }

  String _sectionLabel(TmdbEpisodeSection section) {
    final name =
        section.name.trim().isEmpty ? '分组 ${section.groupOrder}' : section.name;
    final group = section.group.name.trim();
    return '分组 · $name（${section.items.length} 集）'
        ' · 标准第 ${section.seasonNumber} 季'
        '${group.isEmpty ? '' : ' · $group'}';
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
    final visible = controller.onlyCurrent
        ? controller.items
            .where((item) => item.resourceId == controller.focusId)
            .toList()
        : controller.items;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (error != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
            child: _message(error),
          ),
        if (controller.hasLinkPreview)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 12,
              children: [
                Text(
                    '匹配预览 · 已选 ${controller.assignments.length} / ${controller.items.length} 个文件'),
                if (controller.hasUnselectedProposals)
                  TextButton(
                    onPressed: _saving ? null : controller.includeProposals,
                    child: const Text('勾选本组建议'),
                  ),
                if (controller.focusId != null)
                  FilterChip(
                    label: const Text('仅匹配当前文件'),
                    selected: controller.onlyCurrent,
                    onSelected: _saving ? null : controller.setOnlyCurrent,
                  ),
              ],
            ),
          ),
        Expanded(
          child: ListView.separated(
            padding: const EdgeInsets.all(20),
            itemCount: visible.length,
            separatorBuilder: (_, __) => const SizedBox(height: 10),
            itemBuilder: (context, index) =>
                _resourceRow(context, visible[index]),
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
    final id = item.resourceId;
    final checked = controller.isSelected(id);
    final label = item.manualOverride && !checked
        ? '已人工匹配，保留原结果'
        : !checked
            ? controller.isProposal(id)
                ? '待确认 · 勾选后应用建议'
                : controller.isPending(id)
                    ? '待确认 · 请选择对应集号'
                    : '未选择'
            : controller.isConfirmedProposal(id)
                ? '已确认建议'
                : controller.isEdited(id)
                    ? '人工确认'
                    : '自动匹配';
    final details = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(item.originalName, maxLines: 2, overflow: TextOverflow.ellipsis),
        if (controller.hasLinkPreview)
          Text(label,
              style: Theme.of(context)
                  .textTheme
                  .labelMedium
                  ?.copyWith(color: Theme.of(context).colorScheme.primary)),
        if (item.parentName case final directory? when directory.isNotEmpty)
          Text(directory,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall),
      ],
    );
    final title = controller.hasLinkPreview
        ? Row(children: [
            Checkbox(
              key: ValueKey('episode-include-$id'),
              value: checked,
              onChanged: !_saving && controller.canToggle(id)
                  ? (value) => controller.setIncluded(id, value == true)
                  : null,
            ),
            Expanded(child: details),
          ])
        : details;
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
        '${item.resourceId}:${controller.selectedSeasonNumber}:'
        '${controller.selectedSection?.key}:$selected',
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
              _episodeLabel(controller.selectedSection, episode),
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

  String _episodeLabel(
      TmdbEpisodeSection? section, TmdbEpisodeMetadata episode) {
    if (section == null) return '第 ${episode.episodeNumber} 集 ${episode.name}';
    final ordinal = section.byEpisode[episode.episodeNumber]!.ordinal;
    final s = section.seasonNumber.toString().padLeft(2, '0');
    final e = episode.episodeNumber.toString().padLeft(2, '0');
    return '第 $ordinal 集 · S${s}E$e ${episode.name}';
  }

  Widget _message(String message) => Center(
        child: Wrap(
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          children: [
            Text(message),
            if (widget.controller.canRetry && _saveError == null)
              TextButton(
                onPressed: () => unawaited(widget.controller.retry()),
                child: const Text('重试'),
              ),
          ],
        ),
      );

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

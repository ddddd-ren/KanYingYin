import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:kanyingyin/features/library/application/library_episode_audit.dart';
import 'package:kanyingyin/features/library/application/library_management.dart';
import 'package:kanyingyin/features/library/application/library_versions.dart';
import 'package:kanyingyin/features/library/application/media_category_runtime.dart'
    show MediaLibraryEpisode, MediaLibrarySeries;
import 'package:kanyingyin/features/library/application/media_library_classification.dart';
import 'package:kanyingyin/features/library/application/media_library_query.dart';
import 'package:kanyingyin/features/library/application/media_library_user_state.dart';

typedef SmartCollectionOpen = void Function(SmartCollection collection);

Future<SmartCollection?> showSmartCollectionEditor({
  required BuildContext context,
  required Iterable<MediaLibrarySeries> series,
  SmartCollection? initial,
  Map<String, MediaLibraryUserState> userStates = const {},
  MediaClassificationMode mode = MediaClassificationMode.conservative,
}) {
  final genres = const MediaLibraryQuery().availableGenres(series,
      userStates: userStates, classificationMode: mode);
  return showDialog<SmartCollection>(
      context: context,
      builder: (_) => _SmartCollectionEditor(
          initial: initial, genres: genres, id: initial?.id));
}

class _SmartCollectionEditor extends StatefulWidget {
  const _SmartCollectionEditor({required this.genres, this.initial, this.id});
  final List<String> genres;
  final SmartCollection? initial;
  final String? id;

  @override
  State<_SmartCollectionEditor> createState() => _SmartCollectionEditorState();
}

class _SmartCollectionEditorState extends State<_SmartCollectionEditor> {
  late final _name = TextEditingController(text: widget.initial?.name);
  late final _from =
      TextEditingController(text: widget.initial?.fromYear?.toString());
  late final _to =
      TextEditingController(text: widget.initial?.toYear?.toString());
  late final _rating =
      TextEditingController(text: widget.initial?.minRating?.toString());
  late String? _genre = widget.initial?.genre;
  late SmartWatch _watch = widget.initial?.watch ?? SmartWatch.any;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _from.dispose();
    _to.dispose();
    _rating.dispose();
    super.dispose();
  }

  void _save() {
    int? year(TextEditingController input) =>
        input.text.trim().isEmpty ? null : int.tryParse(input.text.trim());
    final rating = _rating.text.trim().isEmpty
        ? null
        : double.tryParse(_rating.text.trim());
    if (_from.text.trim().isNotEmpty && year(_from) == null ||
        _to.text.trim().isNotEmpty && year(_to) == null ||
        _rating.text.trim().isNotEmpty && rating == null) {
      setState(() => _error = '年份请填四位数字，评分请填 0 到 10');
      return;
    }
    final rule = SmartCollection(
        id: widget.initial?.id ??
            DateTime.now().microsecondsSinceEpoch.toString(),
        name: _name.text,
        fromYear: year(_from),
        toYear: year(_to),
        minRating: rating,
        genre: _genre,
        watch: _watch);
    try {
      rule.validate();
      Navigator.of(context).pop(rule);
    } on FormatException catch (error) {
      setState(() => _error = error.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.initial == null ? '新建智能合集' : '编辑智能合集'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420, maxHeight: 520),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: _name,
                autofocus: true,
                maxLength: MediaLibraryUserState.maxCollectionLength,
                decoration: const InputDecoration(labelText: '合集名称'),
              ),
              const SizedBox(height: 10),
              Text('发行年份', style: Theme.of(context).textTheme.titleSmall),
              Row(children: [
                Expanded(
                    child: TextField(
                        controller: _from,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(labelText: '从年份'))),
                const SizedBox(width: 12),
                Expanded(
                    child: TextField(
                        controller: _to,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(labelText: '到年份'))),
              ]),
              TextField(
                  controller: _rating,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(labelText: '最低 TMDB 评分')),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: _genre,
                decoration: const InputDecoration(labelText: '题材'),
                items: [
                  const DropdownMenuItem(value: null, child: Text('不限题材')),
                  for (final genre in widget.genres)
                    DropdownMenuItem(value: genre, child: Text(genre)),
                ],
                onChanged: (value) => setState(() => _genre = value),
              ),
              DropdownButtonFormField<SmartWatch>(
                initialValue: _watch,
                decoration: const InputDecoration(labelText: '观看状态'),
                items: [
                  for (final value in SmartWatch.values)
                    DropdownMenuItem(value: value, child: Text(value.label)),
                ],
                onChanged: (value) =>
                    setState(() => _watch = value ?? SmartWatch.any),
              ),
              if (_error != null) ...[
                const SizedBox(height: 10),
                Text(_error!,
                    style:
                        TextStyle(color: Theme.of(context).colorScheme.error)),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context), child: const Text('取消')),
        FilledButton(onPressed: _save, child: const Text('保存')),
      ],
    );
  }
}

class SmartCollectionTile extends StatelessWidget {
  const SmartCollectionTile({
    super.key,
    required this.collection,
    required this.count,
    required this.onOpen,
    required this.onEdit,
    required this.onDelete,
  });

  final SmartCollection collection;
  final int count;
  final VoidCallback onOpen;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) => ListTile(
        leading: const Icon(Icons.auto_awesome_outlined),
        title:
            Text(collection.name, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Text(
            [
              if (collection.description.isNotEmpty) collection.description,
              '$count 部作品',
            ].join(' · '),
            maxLines: 2,
            overflow: TextOverflow.ellipsis),
        onTap: onOpen,
        trailing: PopupMenuButton<String>(
          tooltip: '智能合集操作',
          onSelected: (value) => value == 'edit' ? onEdit() : onDelete(),
          itemBuilder: (_) => const [
            PopupMenuItem(value: 'edit', child: Text('编辑规则')),
            PopupMenuItem(value: 'delete', child: Text('删除智能合集')),
          ],
        ),
      );
}

class LibraryVersionsPanel extends StatefulWidget {
  const LibraryVersionsPanel({
    super.key,
    required this.series,
    required this.allSeries,
    required this.store,
    required this.onPlay,
  });

  final MediaLibrarySeries series;
  final Iterable<MediaLibrarySeries> allSeries;
  final LibraryManagementStore store;
  final Future<void> Function(MediaLibrarySeries, MediaLibraryEpisode) onPlay;

  @override
  State<LibraryVersionsPanel> createState() => _LibraryVersionsPanelState();
}

class _LibraryVersionsPanelState extends State<LibraryVersionsPanel> {
  bool _expanded = false;
  bool _busy = false;

  LibraryVersionIndex get _index => LibraryVersionIndex(widget.allSeries);
  String get _scope => _index.scopeFor(widget.series);

  @override
  Widget build(BuildContext context) {
    final index = _index;
    final options = index.optionsFor(widget.series);
    final preferred = index.preferredFor(widget.series, widget.store.preferred);
    final available = options.firstWhere(
      (option) => option.key == preferred && option.available,
      orElse: () => options.firstWhere((option) => option.available,
          orElse: () => options.first),
    );
    return Card(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        ListTile(
          title: const Text('版本比较与选择'),
          subtitle: Text('${options.length} 个可切换版本'),
          trailing: Icon(_expanded ? Icons.expand_less : Icons.expand_more),
          onTap: () => setState(() => _expanded = !_expanded),
        ),
        if (!_expanded)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
            child: Text(
                '当前优先：${available.label} · ${available.series.sourceName}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis),
          ),
        if (_expanded)
          for (final option in options)
            _versionOption(context, option, preferred),
      ]),
    );
  }

  Widget _versionOption(
      BuildContext context, LibraryVersion option, String? preferred) {
    final selected = option.key == preferred;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
      child: Card(
        color: selected
            ? Theme.of(context).colorScheme.secondaryContainer
            : Theme.of(context).colorScheme.surfaceContainerLow,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 6),
              leading:
                  Icon(selected ? Icons.check_circle : Icons.movie_outlined),
              title: Text('${option.label} · ${option.series.sourceName}',
                  maxLines: 2, overflow: TextOverflow.ellipsis),
              subtitle: Text(
                  [
                    option.technicalSummary,
                    '${option.episodes.length} 个视频',
                    if (!option.available) '来源暂不可用',
                  ].join('\n'),
                  maxLines: 4,
                  overflow: TextOverflow.ellipsis),
              onTap: _busy ? null : () => _setPreferred(option),
            ),
            Align(
              alignment: Alignment.centerRight,
              child: Wrap(spacing: 4, children: [
                TextButton(
                  onPressed:
                      _busy || selected ? null : () => _setPreferred(option),
                  child: Text(selected ? '当前优先' : '设为优先'),
                ),
                TextButton.icon(
                  onPressed:
                      _busy || !option.available ? null : () => _play(option),
                  icon: const Icon(Icons.play_arrow),
                  label: const Text('选择并播放'),
                ),
              ]),
            ),
          ]),
        ),
      ),
    );
  }

  Future<void> _setPreferred(LibraryVersion option) async {
    setState(() => _busy = true);
    try {
      await widget.store.prefer(_scope, option.key);
    } on Object {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('版本偏好保存失败，请重试')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _play(LibraryVersion option) async {
    final episodes =
        option.episodes.where((episode) => episode.isAvailable).toList();
    if (episodes.isEmpty) return;
    final selected = episodes.length == 1
        ? episodes.single
        : await showModalBottomSheet<MediaLibraryEpisode>(
            context: context,
            isScrollControlled: true,
            builder: (context) => SafeArea(
              child: FractionallySizedBox(
                heightFactor: 0.72,
                child: ListView(children: [
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text('${option.series.title} · ${option.label}',
                        style: Theme.of(context).textTheme.titleMedium),
                  ),
                  for (final episode in episodes)
                    ListTile(
                      leading: const Icon(Icons.play_circle_outline),
                      title: Text(episode.name),
                      onTap: () => Navigator.pop(context, episode),
                    ),
                ]),
              ),
            ),
          );
    if (selected == null || !mounted) return;
    try {
      await _setPreferred(option);
      await widget.onPlay(option.series, selected);
    } on Object {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('所选来源暂不可用，可切换其他版本')));
      }
    }
  }
}

class LibraryEpisodeAuditSummary extends StatelessWidget {
  const LibraryEpisodeAuditSummary({super.key, required this.series});
  final MediaLibrarySeries series;

  @override
  Widget build(BuildContext context) {
    final audit = LibraryEpisodeAudit.inspect(series);
    if (!audit.isSeries || !audit.hasProblems) return const SizedBox.shrink();
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('季集检查', style: Theme.of(context).textTheme.titleMedium),
          if (series.tmdbMetadata == null)
            const Text('缺少 TMDB 季集资料，只能检查文件编号中的异常，其他缺口可能待核实。'),
          if (audit.invalidCount > 0)
            Text('${audit.invalidCount} 个文件的季集编号不完整或异常'),
          if (audit.specialCount > 0) Text('${audit.specialCount} 个特别篇，单独统计'),
          for (final season in audit.seasons)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text([
                '第 ${season.number} 季',
                if (season.expected != null) '资料共 ${season.expected} 集',
                if (season.missing.isNotEmpty)
                  '缺失已播 ${_numbers(season.missing)}',
                if (season.unaired.isNotEmpty)
                  '尚未播出 ${_numbers(season.unaired)}',
                if (season.uncertain.isNotEmpty)
                  '待核实 ${_numbers(season.uncertain)}',
                if (season.duplicates.isNotEmpty)
                  '重复集号 ${_numbers(season.duplicates)}',
                if (season.shared.isNotEmpty)
                  '由其他版本补集 ${_numbers(season.shared)}',
                if (!season.hasProblems && season.shared.isEmpty) '未发现缺集',
              ].join(' · ')),
            ),
        ]),
      ),
    );
  }

  String _numbers(List<int> numbers) =>
      numbers.map((n) => n.toString().padLeft(2, '0')).join(', ');
}

import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:kanyingyin/features/episode_matching/application/episode_repair_service.dart';
import 'package:kanyingyin/features/settings/presentation/settings_presentation.dart';

class EpisodeRepairPage extends StatefulWidget {
  const EpisodeRepairPage({super.key, required this.service, this.onApplied});

  final EpisodeRepairService service;
  final Future<void> Function(EpisodeRepairResult result)? onApplied;

  @override
  State<EpisodeRepairPage> createState() => _EpisodeRepairPageState();
}

class _EpisodeRepairPageState extends State<EpisodeRepairPage> {
  EpisodeRepairInventory? _inventory;
  EpisodeRepairPreview? _preview;
  int? _show;
  EpisodeRepairDirectory? _directory;
  bool _loading = true;
  bool _analyzing = false;
  bool _saving = false;
  String? _message;
  int _generation = 0;
  int _done = 0;
  int _total = 0;

  @override
  void initState() {
    super.initState();
    _readIndex();
  }

  Future<void> _readIndex() async {
    try {
      final inventory = await widget.service.inventory();
      if (!mounted) return;
      setState(() {
        _inventory = inventory;
        _loading = false;
        _message = null;
      });
    } on Object {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _message = '读取媒体库失败，请重试';
      });
    }
  }

  Future<void> _select<T extends Object>(
      Map<T, String> labels, void Function(T value) select) async {
    var query = '';
    final entries = labels.entries.toList()
      ..sort((a, b) => a.value.compareTo(b.value));
    final result = await showDialog<T>(
      context: context,
      builder: (context) => StatefulBuilder(builder: (context, rebuild) {
        final matches = entries
            .where((entry) => entry.value.toLowerCase().contains(query))
            .toList();
        return AlertDialog(
          title: Text(T == int ? '选择作品' : '选择目录'),
          content: SizedBox(
            width: 520,
            height: 420,
            child: Column(children: [
              TextField(
                autofocus: true,
                decoration: const InputDecoration(
                  hintText: '搜索',
                  prefixIcon: Icon(Icons.search),
                ),
                onChanged: (value) =>
                    rebuild(() => query = value.trim().toLowerCase()),
              ),
              Expanded(
                  child: matches.isEmpty
                      ? const Center(child: Text('没有匹配的条目'))
                      : ListView.builder(
                          itemCount: matches.length,
                          itemBuilder: (context, i) => ListTile(
                            title: Text(matches[i].value),
                            onTap: () => Navigator.pop(context, matches[i].key),
                          ),
                        )),
            ]),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('取消')),
          ],
        );
      }),
    );
    if (result == null || !mounted) return;
    setState(() {
      _clearScope();
      select(result);
    });
  }

  void _clearScope() {
    _show = null;
    _directory = null;
    _preview = null;
    _message = null;
  }

  Future<void> _analyze() async {
    final generation = ++_generation;
    bool cancelled() => !mounted || generation != _generation;
    setState(() {
      _analyzing = true;
      _message = null;
      _preview = null;
      _done = _total = 0;
    });
    try {
      final inventory = await widget.service.inventory();
      if (cancelled()) return;
      final preview = await widget.service.preview(
        inventory,
        tmdbId: _show,
        directory: _directory,
        cancelled: cancelled,
        progress: (done, total) {
          if (cancelled()) return;
          setState(() {
            _done = done;
            _total = total;
          });
        },
      );
      if (cancelled()) return;
      setState(() {
        _inventory = inventory;
        _preview = preview;
        if (preview?.rows.isEmpty == true) _message = '所选范围内没有可分析的剧集';
      });
    } on EpisodeRepairMissingKey {
      if (!cancelled()) {
        setState(() => _message = '请先返回 TMDB 刮削设置，填写并保存 API Key');
      }
    } on Object {
      if (!cancelled()) setState(() => _message = '分析失败，请重新读取媒体库');
    } finally {
      if (!cancelled()) setState(() => _analyzing = false);
    }
  }

  Future<void> _apply(EpisodeRepairPreview preview) async {
    final count = preview.count(EpisodeRepairStatus.change);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('确认调整剧集归属？'),
        content: Text('将更新 $count 个文件的媒体库季集信息。原始视频会保留，预览后有改动的条目会跳过。'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context), child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('确认应用')),
        ],
      ),
    );
    if (!mounted || confirmed != true || _saving) return;
    setState(() => _saving = true);
    String? message;
    try {
      final result = await widget.service.apply(preview);
      message = '已更新 ${result.local + result.cloud} 个文件'
          '，跳过 ${result.skipped} 个已变化的文件，失败 ${result.failed} 个';
      if (result.failed > 0) message += '。请重新分析后重试';
      try {
        await widget.onApplied?.call(result);
      } on Object {
        message += '。媒体库刷新失败，请手动刷新';
      }
    } on Object {
      message = '写入中断，请重新分析并核对结果';
    } finally {
      if (mounted) {
        setState(() {
          _preview = null;
          _saving = false;
          _message = message;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final inventory = _inventory;
    final preview = _preview;
    final busy = _saving || _analyzing;
    final count = preview?.count(EpisodeRepairStatus.change) ?? 0;
    final length = (preview?.rows.length ?? 0) -
        (preview?.count(EpisodeRepairStatus.unchanged) ?? 0);
    return KSettingsScaffold(
      title: '重新分析剧集归属',
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView.builder(
              padding: const EdgeInsets.all(20),
              itemCount: 1 + length,
              itemBuilder: (context, i) {
                if (i > 0) return _row(preview!.rows[i - 1]);
                return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (inventory != null) ...[
                        Text('分析范围',
                            style: Theme.of(context).textTheme.titleMedium),
                        const SizedBox(height: 8),
                        Wrap(spacing: 8, runSpacing: 4, children: [
                          ChoiceChip(
                            label: const Text('整个媒体库'),
                            selected: _show == null && _directory == null,
                            onSelected:
                                busy ? null : (_) => setState(_clearScope),
                          ),
                          ChoiceChip(
                            label: const Text('单部作品'),
                            selected: _show != null,
                            onSelected: busy || inventory.shows.isEmpty
                                ? null
                                : (_) => _select<int>({
                                      for (final entry
                                          in inventory.shows.entries)
                                        entry.key:
                                            '${entry.value} · TMDB ${entry.key}'
                                    }, (id) => _show = id),
                          ),
                          ChoiceChip(
                            label: const Text('单个目录'),
                            selected: _directory != null,
                            onSelected: busy || inventory.directories.isEmpty
                                ? null
                                : (_) => _select(inventory.directories,
                                    (value) => _directory = value),
                          ),
                        ]),
                        const SizedBox(height: 8),
                        Text(inventory.shows[_show] ??
                            inventory.directories[_directory] ??
                            '本地及网盘共 ${inventory.count} 个文件'),
                        const SizedBox(height: 16),
                        if (busy) ...[
                          LinearProgressIndicator(
                              value: _analyzing && _total > 0
                                  ? _done / _total
                                  : null),
                          const SizedBox(height: 8),
                          Text(_saving
                              ? '正在应用调整…'
                              : '正在核对 TMDB 季集资料  $_done / $_total 部'),
                        ],
                        Wrap(spacing: 12, runSpacing: 8, children: [
                          if (_analyzing)
                            TextButton(
                                onPressed: () => setState(() {
                                      _generation++;
                                      _analyzing = false;
                                      _message = '已取消分析';
                                    }),
                                child: const Text('取消分析'))
                          else if (!_saving) ...[
                            OutlinedButton(
                              onPressed: inventory.count == 0 ? null : _analyze,
                              child: Text(preview == null ? '开始分析' : '重新分析'),
                            ),
                            if (preview != null && count > 0)
                              FilledButton(
                                  onPressed: () => _apply(preview),
                                  child: Text('应用 $count 项调整')),
                          ],
                        ]),
                      ] else
                        TextButton(
                            onPressed: _readIndex, child: const Text('重新读取')),
                      if (_message != null)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          child: Text(_message!),
                        ),
                      if (preview != null) ...[
                        const Divider(height: 32),
                        Text(
                            '拟调整 $count 项，待确认 ${preview.count(EpisodeRepairStatus.pending)} 项，'
                            '保留人工选择 ${preview.count(EpisodeRepairStatus.protected)} 项，'
                            '资料获取失败 ${preview.count(EpisodeRepairStatus.failed)} 项，'
                            '归属一致 ${preview.count(EpisodeRepairStatus.unchanged)} 项'),
                        const SizedBox(height: 8),
                      ],
                    ]);
              },
            ),
    );
  }

  Widget _row(EpisodeRepairRow row) {
    final decision = row.decision;
    final label = switch (row.status) {
      EpisodeRepairStatus.change =>
        '${_position(row.oldSeason, row.oldEpisode)} → '
            '${_position(decision?.seasonNumber, decision?.episodeNumber)}',
      EpisodeRepairStatus.pending => '待确认',
      EpisodeRepairStatus.protected => '人工指定',
      EpisodeRepairStatus.failed => '资料获取失败',
      EpisodeRepairStatus.unchanged => '归属一致',
    };
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(row.name),
      subtitle: Text([
        row.directory,
        [label, row.title, decision?.episode?.name ?? '', row.reason]
            .where((text) => text.isNotEmpty)
            .join(' · '),
      ].join('\n')),
    );
  }

  String _position(int? season, int? episode) {
    if (season == null && episode == null) return '未识别';
    final s = season?.toString().padLeft(2, '0') ?? '?';
    final e = episode?.toString().padLeft(2, '0') ?? '?';
    return 'S${s}E$e';
  }
}

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter/services.dart';
import 'package:kanyingyin/features/resource_search/magnet_transfers.dart';
import 'package:kanyingyin/features/resource_search/seedhub.dart';
import 'package:kanyingyin/modules/cloud/cloud_source.dart';
import 'package:kanyingyin/modules/cloud/quark/quark_magnet.dart';
import 'package:kanyingyin/services/cloud/cloud_remote_ref.dart';
import 'package:kanyingyin/services/cloud/cloud_source_badge.dart';
import 'package:kanyingyin/services/cloud/openlist/openlist_client.dart';

Future<void> copyMagnet(BuildContext context, MagnetLink link) async {
  var message = '已复制磁力链接';
  try {
    await Clipboard.setData(ClipboardData(text: link.url));
  } on Object {
    message = '无法写入剪贴板，请重试';
  }
  if (context.mounted) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }
}

Future<MagnetJob?> reviewMagnet(
  BuildContext context, {
  required MagnetTransfers transfers,
  required MagnetLink link,
  required CloudSource source,
  required CloudRemoteRef directory,
  required bool autoIndex,
  String title = '',
  int bytes = 0,
  MagnetJob? retry,
}) =>
    showDialog<MagnetJob>(
      context: context,
      barrierDismissible: false,
      builder: (_) => source.type == CloudSourceType.p115 ||
              source.type == CloudSourceType.openList
          ? _PackageReview(
              transfers: transfers,
              source: source,
              directory: directory,
              link: link,
              title: title,
              bytes: bytes,
              autoIndex: autoIndex,
              retry: retry)
          : _MagnetReview(
              transfers: transfers,
              link: link,
              source: source,
              directory: directory,
              autoIndex: autoIndex,
              retry: retry,
            ),
    );

class _PackageReview extends StatefulWidget {
  const _PackageReview({
    required this.transfers,
    required this.source,
    required this.directory,
    required this.link,
    required this.title,
    required this.bytes,
    required this.autoIndex,
    this.retry,
  });
  final MagnetTransfers transfers;
  final CloudSource source;
  final CloudRemoteRef directory;
  final MagnetLink link;
  final String title;
  final int bytes;
  final bool autoIndex;
  final MagnetJob? retry;

  @override
  State<_PackageReview> createState() => _PackageReviewState();
}

class _PackageReviewState extends State<_PackageReview> {
  bool _submitting = false;
  bool _checked = false;
  String? _error;
  bool get _openList => widget.source.type == CloudSourceType.openList;
  late Future<int?> _quota = _check();

  Future<int?> _check() async {
    if (!_openList) return widget.transfers.quota115(widget.source.id);
    await widget.transfers.checkOpenList115(widget.source, widget.directory);
    return null;
  }

  Future<void> _submit() async {
    if (_submitting) return;
    setState(() => _submitting = true);
    try {
      final job = await widget.transfers.submit115(
        source: widget.source,
        directory: widget.directory,
        link: widget.link,
        title: widget.title,
        autoIndex: widget.autoIndex,
        retry: widget.retry,
      );
      if (mounted) Navigator.of(context).pop(job);
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = error is FormatException
            ? error.message
            : magnetError(error, widget.source.type);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final check = widget.retry?.stage == MagnetStage.uncertain;
    return FutureBuilder<int?>(
      future: _quota,
      builder: (context, quota) {
        final loading = quota.connectionState != ConnectionState.done;
        return PopScope(
          canPop: !_submitting,
          child: AlertDialog(
            title: const Text('115 整包云下载'),
            scrollable: true,
            content: SizedBox(
                width: 450,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(widget.title,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleMedium),
                    if (widget.bytes > 0)
                      Text('标注大小 ${mediaSize(widget.bytes)}'),
                    const SizedBox(height: 12),
                    Text(
                        '${widget.source.connectionName}  ›  ${widget.directory.path}'),
                    Row(children: [
                      Expanded(
                          child: Text(_openList
                              ? loading
                                  ? '正在检查 115 目录、下载工具和任务权限…'
                                  : quota.hasError
                                      ? magnetError(
                                          quota.error!, widget.source.type)
                                      : '可通过 OpenList 整包下载，剩余配额请在 115 查看。'
                              : loading
                                  ? '正在查询剩余配额…'
                                  : quota.hasData
                                      ? '云下载剩余配额 ${quota.data} 次'
                                      : '配额查询失败，${magnetError(quota.error!, widget.source.type)}')),
                      IconButton(
                          tooltip: _openList ? '重新检查' : '刷新配额',
                          icon: const Icon(Icons.refresh),
                          onPressed: loading || _submitting
                              ? null
                              : () => setState(() {
                                    _quota = _check();
                                  })),
                    ]),
                    const Divider(),
                    const Text('确认后将提交整条磁力链接，包含包内所有文件，可能消耗云下载配额。'),
                    if (widget.autoIndex) ...[
                      const SizedBox(height: 10),
                      Text(widget.directory.path == '/'
                          ? '已开启自动入库，核对成功后将扫描整个网盘。'
                          : _openList
                              ? '核对文件后，只刷新这个目录及其子目录。'
                              : '完成后将核对文件，并将目标目录纳入媒体库扫描范围。'),
                    ],
                    if (check)
                      CheckboxListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('我已在 115 核对，上次没有创建任务'),
                        value: _checked,
                        onChanged: _submitting
                            ? null
                            : (v) => setState(() => _checked = v == true),
                      ),
                    if (_error != null)
                      Text(_error!,
                          style: TextStyle(
                              color: Theme.of(context).colorScheme.error)),
                  ],
                )),
            actions: [
              if (_openList)
                TextButton(
                    onPressed: _submitting
                        ? null
                        : () => copyMagnet(context, widget.link),
                    child: const Text('复制磁力链接')),
              TextButton(
                  onPressed: _submitting ? null : () => Navigator.pop(context),
                  child: const Text('取消')),
              FilledButton(
                  onPressed: _submitting ||
                          loading ||
                          _openList && quota.hasError ||
                          quota.data == 0 ||
                          check && !_checked
                      ? null
                      : _submit,
                  child: Text(_submitting ? '提交中…' : '确认云下载')),
            ],
          ),
        );
      },
    );
  }
}

class _MagnetReview extends StatefulWidget {
  const _MagnetReview(
      {required this.transfers,
      required this.link,
      required this.source,
      required this.directory,
      required this.autoIndex,
      this.retry});
  final MagnetTransfers transfers;
  final MagnetLink link;
  final CloudSource source;
  final CloudRemoteRef directory;
  final bool autoIndex;
  final MagnetJob? retry;

  @override
  State<_MagnetReview> createState() => _MagnetReviewState();
}

class _MagnetReviewState extends State<_MagnetReview> {
  final _numbers = <int>{};
  MagnetPreview? _preview;
  QuarkMagnetApi? _api;
  String? _error;
  bool _submitting = false;
  bool _checked = false;

  @override
  void initState() {
    super.initState();
    _parse();
  }

  Future<void> _parse() async {
    setState(() {
      _preview = null;
      _error = null;
      _numbers.clear();
    });
    try {
      final api = await widget.transfers.connect(widget.source.id);
      if (!mounted) {
        await api.close();
        return;
      }
      _api = api;
      final result = await api.preview(widget.link, cancelled: () => !mounted);
      if (!mounted) return;
      final previous = widget.retry?.files.map((f) => f.number).toSet();
      setState(() {
        _preview = result;
        for (final file in result.files) {
          if (file.isMedia && (previous?.contains(file.number) ?? true)) {
            _numbers.add(file.number);
          }
        }
      });
    } on Object catch (error) {
      if (mounted) setState(() => _error = magnetError(error));
    } finally {
      await _api?.close();
      _api = null;
    }
  }

  Future<void> _submit() async {
    if (_submitting || _preview == null || _numbers.isEmpty) return;
    setState(() => _submitting = true);
    try {
      final job = await widget.transfers.submit(
        source: widget.source,
        directory: widget.directory,
        preview: _preview!,
        numbers: _numbers,
        autoIndex: widget.autoIndex,
        retry: widget.retry,
      );
      if (mounted) Navigator.of(context).pop(job);
    } on Object catch (error) {
      if (mounted) {
        setState(() {
          _submitting = false;
          _error =
              error is FormatException ? error.message : magnetError(error);
        });
      }
    }
  }

  @override
  void dispose() {
    unawaited(_api?.close());
    _api = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final preview = _preview;
    final colors = Theme.of(context).colorScheme;
    final size = MediaQuery.sizeOf(context);
    final checking = widget.retry?.stage == MagnetStage.uncertain;
    final files = preview?.files ?? const <MagnetFile>[];
    final bytes = files
        .where((f) => _numbers.contains(f.number))
        .fold<int>(0, (sum, f) => sum + f.size);
    return PopScope(
      canPop: !_submitting,
      child: Dialog(
        insetPadding: const EdgeInsets.all(16),
        child: SizedBox(
          width: 640,
          height: math.min(size.height - 40, 610),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('选择转存文件', style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 8),
              Text(
                  '${widget.source.connectionName}  ›  ${widget.directory.path}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis),
              if (preview != null) ...[
                const SizedBox(height: 8),
                Row(children: [
                  Expanded(
                      child: Text(
                          '已选 ${_numbers.length} / ${files.length} 项 · ${mediaSize(bytes)}',
                          overflow: TextOverflow.ellipsis)),
                  TextButton(
                      onPressed: _submitting
                          ? null
                          : () => setState(() {
                                if (_numbers.length == files.length) {
                                  _numbers.clear();
                                } else {
                                  _numbers.addAll(files.map((f) => f.number));
                                }
                              }),
                      child: Text(
                          _numbers.length == files.length ? '取消全选' : '全选')),
                ]),
              ],
              const Divider(),
              Expanded(
                  child: preview == null
                      ? Center(
                          child: _error == null
                              ? const Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                      CircularProgressIndicator(),
                                      SizedBox(height: 16),
                                      Text('夸克正在解析磁力链接…'),
                                      Text('确认前不会创建下载任务'),
                                    ])
                              : Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                      Text(_error!,
                                          textAlign: TextAlign.center),
                                      const SizedBox(height: 12),
                                      OutlinedButton.icon(
                                          onPressed: _parse,
                                          icon: const Icon(Icons.refresh),
                                          label: const Text('重新解析')),
                                    ]))
                      : ListView.builder(
                          itemCount: files.length,
                          itemBuilder: (context, index) {
                            final file = files[index];
                            return CheckboxListTile(
                              contentPadding: EdgeInsets.zero,
                              controlAffinity: ListTileControlAffinity.leading,
                              value: _numbers.contains(file.number),
                              onChanged: _submitting
                                  ? null
                                  : (value) => setState(() {
                                        if (value == true) {
                                          _numbers.add(file.number);
                                        } else {
                                          _numbers.remove(file.number);
                                        }
                                      }),
                              title: Tooltip(
                                  message: file.path.isEmpty
                                      ? file.name
                                      : '${file.path} / ${file.name}',
                                  child: Text(file.name,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis)),
                              subtitle: Text(
                                  '${file.isVideo ? '视频' : '字幕'}  ·  ${mediaSize(file.size)}'),
                            );
                          },
                        )),
              const Divider(),
              if (preview != null && _error != null)
                Text(_error!, style: TextStyle(color: colors.error)),
              if (checking)
                CheckboxListTile(
                  value: _checked,
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('我已在夸克核对，上次没有创建任务'),
                  onChanged: (v) => setState(() => _checked = v == true),
                ),
              if (widget.autoIndex)
                Text(
                    widget.directory.path == '/'
                        ? '已选择网盘根目录，自动入库将扫描整个网盘。可取消并更改目录或关闭自动入库。'
                        : '保存后将按媒体库设置扫描，尚未收录的目标目录会加入扫描范围。',
                    style: Theme.of(context).textTheme.bodySmall),
              const SizedBox(height: 10),
              Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                TextButton(
                    onPressed:
                        _submitting ? null : () => Navigator.of(context).pop(),
                    child: const Text('取消')),
                const SizedBox(width: 12),
                FilledButton.icon(
                  onPressed:
                      _submitting || _numbers.isEmpty || checking && !_checked
                          ? null
                          : _submit,
                  icon: const Icon(Icons.cloud_download_outlined, size: 19),
                  label: Text(_submitting ? '提交中…' : '确认转存'),
                ),
              ]),
            ]),
          ),
        ),
      ),
    );
  }
}

Future<void> showMagnetTasks(BuildContext context, MagnetTransfers transfers,
    {CloudSource? source}) {
  late final quota = source?.type == CloudSourceType.p115
      ? transfers.quota115(source!.id)
      : null;
  return showDialog<void>(
    context: context,
    builder: (context) => Dialog(
      insetPadding: const EdgeInsets.all(16),
      child: SizedBox(
          width: 700,
          height: 580,
          child: Column(children: [
            ListTile(
              title:
                  Text('转存任务', style: Theme.of(context).textTheme.titleLarge),
              trailing: IconButton(
                  tooltip: '关闭',
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close)),
            ),
            const Divider(height: 1),
            if (quota != null)
              FutureBuilder<int>(
                  future: quota,
                  builder: (_, result) => Padding(
                        padding: const EdgeInsets.all(8),
                        child: Text(result.hasData
                            ? '${source!.name} · 云下载剩余配额 ${result.data} 次'
                            : result.hasError
                                ? '暂时无法查询 115 配额'
                                : '正在查询 115 配额…'),
                      )),
            Expanded(
                child: ListenableBuilder(
                    listenable: transfers,
                    builder: (context, _) {
                      final jobs = transfers.jobs;
                      if (jobs.isEmpty) {
                        return const Center(child: Text('还没有磁力转存任务'));
                      }
                      return Column(children: [
                        if (transfers.storageError)
                          const Text('保存本地进度失败，请先在对应网盘核实任务状态。'),
                        Expanded(
                            child: ListView.separated(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 8),
                          separatorBuilder: (_, index) =>
                              const Divider(height: 1),
                          itemCount: jobs.length,
                          itemBuilder: (context, index) =>
                              _JobTile(job: jobs[index], transfers: transfers),
                        )),
                      ]);
                    })),
          ])),
    ),
  );
}

class _JobTile extends StatelessWidget {
  const _JobTile({required this.job, required this.transfers});
  final MagnetJob job;
  final MagnetTransfers transfers;

  Future<void> _retry(BuildContext context) async {
    try {
      final source = await transfers.sources.getById(job.sourceId);
      if (!context.mounted) return;
      if (source == null ||
          !source.enabled ||
          source.type != job.provider ||
          source.type == CloudSourceType.openList &&
              OpenListReceipt.endpoint(source) != job.endpoint) {
        throw StateError('来源不可用');
      }
      await reviewMagnet(context,
          transfers: transfers,
          link: job.link,
          title: job.displayTitle,
          source: source,
          directory: job.directory,
          autoIndex: job.autoIndex,
          retry: job);
    } on Object {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('原网盘来源不可用，请检查网盘设置')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final busy = transfers.busy(job);
    final stage = job.stage;
    final message = job.notice ??
        (stage == MagnetStage.uncertain
            ? '请先在${job.providerLabel}确认上次是否已提交'
            : null);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 14),
      child: Row(children: [
        Icon(
            stage == MagnetStage.saved || stage == MagnetStage.indexed
                ? Icons.check_circle_outline
                : stage.poll || busy
                    ? Icons.cloud_download_outlined
                    : Icons.info_outline,
            color: Theme.of(context).colorScheme.primary),
        const SizedBox(width: 14),
        Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(job.displayTitle,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 4),
          Text(
              '${job.destinationLabel}  ›  ${job.directory.path}  ·  ${job.wholePackage ? '整包' : '${job.files.length} 项'}',
              maxLines: 2,
              overflow: TextOverflow.ellipsis),
          Text(
              '${stage.label}${job.percent != null ? ' ${job.percent}%' : ''}  ·  ${job.created.toLocal().toString().substring(0, 16)}',
              style: TextStyle(color: Theme.of(context).colorScheme.primary)),
          if (job.wholePackage && stage == MagnetStage.running)
            LinearProgressIndicator(
                value: job.percent == null ? null : job.percent! / 100),
          if (message != null) Text(message),
        ])),
        if (busy)
          const SizedBox.square(
              dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))
        else if (stage.canRetry)
          TextButton(
              onPressed: () => _retry(context),
              child: Text(job.wholePackage ? '重试' : '重新选择'))
        else if (stage.poll ||
            stage == MagnetStage.paused ||
            stage == MagnetStage.indexFailed)
          TextButton(
              onPressed: () => transfers.refresh(job),
              child: Text(stage == MagnetStage.indexFailed ? '重试入库' : '刷新')),
      ]),
    );
  }
}

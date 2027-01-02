import 'dart:io';

import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:kanyingyin/features/settings/presentation/settings_presentation.dart';
import 'package:kanyingyin/modules/cloud/cloud_source.dart';
import 'package:kanyingyin/pages/cloud/openlist_source_editor.dart';
import 'package:kanyingyin/pages/cloud/p115/p115_directory_picker.dart';
import 'package:kanyingyin/platform/app_platform_io.dart';
import 'package:kanyingyin/providers/cloud_library_controller.dart';
import 'package:kanyingyin/services/cloud/cloud_provider_registry.dart';
import 'package:kanyingyin/services/cloud/cloud_source_badge.dart';
import 'package:kanyingyin/services/cloud/core/cloud_core.dart';
import 'package:kanyingyin/services/cloud/p115/p115_api.dart';
import 'package:qr_flutter/qr_flutter.dart';

class P115SourceEditorPage extends StatefulWidget {
  const P115SourceEditorPage({
    super.key,
    required this.controller,
    required this.credentialStore,
    this.source,
    this.onRootSelectionChanged,
    this.apiFactory = P115Api.new,
  });

  final CloudLibraryController controller;
  final CloudCredentialStore credentialStore;
  final CloudSource? source;
  final Future<void> Function(String sourceId)? onRootSelectionChanged;
  final P115Api Function() apiFactory;

  @override
  State<P115SourceEditorPage> createState() => _P115SourceEditorPageState();
}

class _P115SourceEditorPageState extends State<P115SourceEditorPage> {
  late final _id =
      widget.source?.id ?? 'p115-${DateTime.now().microsecondsSinceEpoch}';
  late final _name =
      TextEditingController(text: widget.source?.name ?? '115 网盘');
  final _appId = TextEditingController(
      text: Platform.environment['KANYINGYIN_115_APP_ID'] ?? '');
  late var _roots = widget.source?.remoteRoots.toList() ?? <CloudRemoteRef>[];
  late var _enabled = widget.source?.enabled ?? true;
  CloudCredential? _existing;
  CloudCredential? _draft;
  P115Api? _api;
  String? _qr;
  String? _error;
  bool _scanned = false;
  bool _busy = false;

  CloudCredential? get _current => _draft ?? _existing;
  bool get _authorized =>
      hasP115Credential(_current) && _current?.clientId == _appId.text.trim();

  @override
  void initState() {
    super.initState();
    if (widget.source != null) _load();
  }

  Future<void> _load() async {
    _busy = true;
    try {
      final existing = await widget.credentialStore.read(_id);
      if (!mounted) return;
      _existing = existing;
      if (existing?.clientId != null) _appId.text = existing!.clientId!;
      if (!hasP115Credential(existing)) _error = '请重新扫码授权 115 网盘';
    } on Object {
      _error = '读取 115 授权失败，请重新扫码';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _cancel() {
    _api?.close();
    _api = null;
    _qr = null;
    _scanned = false;
  }

  Future<void> _authorize() async {
    if (_api != null || _busy) return;
    final api = widget.apiFactory();
    bool active() => mounted && identical(_api, api);
    setState(() {
      _api = api;
      _error = null;
    });
    try {
      final device = await api.begin(_appId.text);
      if (!active()) return;
      setState(() => _qr = device.qrCode);
      final started = Stopwatch()..start();
      while (active() && started.elapsed < const Duration(minutes: 5)) {
        var status = 0;
        try {
          status = await api.poll(device);
        } on CloudDriveException catch (error) {
          if (error.type != CloudDriveErrorType.timeout) rethrow;
        }
        if (!active()) return;
        if (status == 2) {
          final credential = await api.exchange(device);
          if (!active()) return;
          final bound = _current?.userId;
          if (bound != null && bound != credential.userId) {
            _error = '请用原 115 账号授权。其他账号请单独添加来源，以免转存到错误的目录。';
            return;
          }
          _draft = credential;
          return;
        }
        if (status == 1 && !_scanned) setState(() => _scanned = true);
        await Future<void>.delayed(const Duration(seconds: 1));
      }
      if (active()) _error = '扫码已超时，请重新获取二维码';
    } on CloudDriveException catch (error) {
      if (active()) {
        _error =
            CloudProviderRegistry().errorMessage(CloudSourceType.p115, error);
      }
    } on Object {
      if (active()) _error = '115 授权失败，请稍后重试';
    } finally {
      if (active()) setState(_cancel);
    }
  }

  CloudSource get _source => (widget.source ??
              CloudSource(
                id: _id,
                type: CloudSourceType.p115,
                name: '115 网盘',
                baseUrl: P115Api.origin,
                rootPaths: const [],
              ))
          .copyWith(
        name: _name.text.trim(),
        rootPaths: _roots.map((root) => root.path).toList(),
        rootRefs: _roots,
        enabled: _enabled,
      );

  Future<void> _choose() async {
    final selected = await Navigator.of(context).push<List<CloudRemoteRef>>(
      MaterialPageRoute(
          builder: (_) => P115DirectoryPickerPage(
                source: _source,
                controller: widget.controller,
                initialSelection: _roots,
                // 已保存账号交给安全存储续期，避免表单快照覆盖后台刷新后的凭据。
                draftCredential: () => _draft,
                onCredentialRefreshed: (updated) => _draft = updated,
              )),
    );
    if (!mounted) return;
    setState(() {
      if (selected != null) _roots = selected;
      if (!_authorized) _error = '请重新扫码授权 115 网盘';
    });
  }

  Future<void> _openList(CloudConnection connection) async {
    setState(() => _busy = true);
    final loaded = await widget.controller.load();
    if (!mounted) return;
    setState(() => _busy = false);
    if (!loaded) {
      setState(() => _error = '无法读取已有网盘连接，请重试');
      return;
    }
    final id = await Navigator.of(context).push<String>(MaterialPageRoute(
      builder: (_) => OpenListSourceEditorPage(
        connection: connection,
        require115: true,
        connections: widget.controller.sources
            .where((s) =>
                s.enabled &&
                s.connection == connection &&
                OpenListAddress.supports115(s.baseUrl))
            .toList(),
        controller: widget.controller,
        onRootSelectionChanged: widget.onRootSelectionChanged,
      ),
    ));
    if (mounted && id != null) Navigator.of(context).pop(id);
  }

  Future<void> _save() async {
    if (!_authorized || _busy || _api != null) return;
    final source = _source;
    if (source.name.isEmpty || _roots.isEmpty) {
      setState(() => _error = source.name.isEmpty ? '请填写来源名称' : '请至少选择一个媒体目录');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    var saved = false;
    try {
      await widget.controller.save(source, credential: _draft);
      saved = true;
      _existing = _current;
      _draft = null;
      if (source.enabled &&
          (widget.source?.enabled == false ||
              CloudSourcePathScope.hasRootSelectionChanged(
                  widget.source, source))) {
        await widget.onRootSelectionChanged?.call(source.id);
      }
      if (mounted) Navigator.of(context).pop(source.id);
    } on Object {
      _error = saved ? '目录已保存，媒体库更新失败，请重试扫描' : '保存失败，请检查本机凭据存储后重试';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _cancel();
    _appId.dispose();
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final locked = _busy || _api != null;
    final label = _current?.accountLabel ?? '';
    return KSettingsScaffold(
      title: '115 网盘数据源',
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (detectAppPlatform().isWindows && widget.source == null) ...[
            Wrap(spacing: 12, runSpacing: 8, children: [
              for (final connection in [
                CloudConnection.local,
                CloudConnection.server
              ])
                OutlinedButton.icon(
                  onPressed: locked ? null : () => _openList(connection),
                  icon: Icon(connection == CloudConnection.local
                      ? Icons.computer
                      : Icons.dns_outlined),
                  label: Text('通过${connection.label} 添加'),
                ),
            ]),
            const Text('已挂载 115 可复用已有连接，无需填写 AppID。两端请分别授权。'),
            const Divider(height: 32),
            Text('115 官方扫码直连', style: Theme.of(context).textTheme.titleMedium),
          ],
          TextField(
              controller: _name,
              enabled: !locked,
              decoration: const InputDecoration(labelText: '来源名称')),
          const SizedBox(height: 16),
          TextField(
            controller: _appId,
            enabled: !locked,
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            decoration: const InputDecoration(
              labelText: '115 开放平台 AppID',
              helperText: '需要已获批的应用 AppID，会员账号不能代替。无需填写密码或 AppSecret。',
              helperMaxLines: 3,
            ),
            onChanged: (_) => setState(() => _error = null),
          ),
          const SizedBox(height: 16),
          if (_api != null) ...[
            if (_qr == null)
              const LinearProgressIndicator()
            else
              Center(
                  child: QrImageView(
                      data: _qr!,
                      backgroundColor: Colors.white,
                      size: 210,
                      semanticsLabel: '115 手机授权二维码')),
            const SizedBox(height: 8),
            Center(child: Text(_scanned ? '已扫码，请在手机上确认授权' : '请使用 115 手机客户端扫码')),
            Center(
                child: TextButton(
                    onPressed: () => setState(_cancel),
                    child: const Text('取消扫码'))),
          ] else
            Wrap(
                spacing: 12,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  OutlinedButton.icon(
                      onPressed: _busy ? null : _authorize,
                      icon: const Icon(Icons.qr_code_2),
                      label: Text(_authorized ? '重新扫码' : '扫码授权')),
                  if (_authorized)
                    Text(label.isEmpty ? '115 已授权' : '已授权 $label'),
                ]),
          if (_error != null)
            Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(_error!,
                    style:
                        TextStyle(color: Theme.of(context).colorScheme.error))),
          SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('启用此来源'),
              value: _enabled,
              onChanged:
                  locked ? null : (value) => setState(() => _enabled = value)),
          const Divider(),
          Row(children: [
            Expanded(
                child: Text('媒体根目录',
                    style: Theme.of(context).textTheme.titleMedium)),
            OutlinedButton.icon(
                onPressed: locked || !_authorized ? null : _choose,
                icon: const Icon(Icons.folder_open_outlined),
                label: const Text('选择目录')),
          ]),
          if (_roots.isEmpty) const Text('尚未选择目录'),
          for (final root in _roots)
            ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.folder_outlined),
                title: Text(root.path),
                trailing: IconButton(
                    tooltip: '移出扫描范围',
                    onPressed: locked
                        ? null
                        : () => setState(() => _roots.remove(root)),
                    icon: const Icon(Icons.close))),
          const SizedBox(height: 20),
          Align(
              alignment: Alignment.centerRight,
              child: FilledButton.icon(
                  onPressed: locked || !_authorized ? null : _save,
                  icon: const Icon(Icons.save_outlined),
                  label: Text(_busy ? '处理中…' : '保存'))),
        ]),
      ),
    );
  }
}

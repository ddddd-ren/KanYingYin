import 'dart:async';

import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:kanyingyin/features/settings/presentation/settings_presentation.dart';
import 'package:kanyingyin/modules/cloud/cloud_source.dart';
import 'package:kanyingyin/pages/cloud/openlist_directory_picker.dart';
import 'package:kanyingyin/providers/cloud_library_controller.dart';
import 'package:kanyingyin/services/cloud/cloud_credential_store.dart';
import 'package:kanyingyin/services/cloud/cloud_drive_client.dart';
import 'package:kanyingyin/services/cloud/cloud_source_badge.dart';
import 'package:kanyingyin/services/cloud/cloud_source_path_scope.dart';
import 'package:kanyingyin/services/cloud/openlist/openlist_client.dart';
import 'package:kanyingyin/services/cloud/openlist_address.dart';
import 'package:url_launcher/url_launcher.dart';

class OpenListSourceEditorPage extends StatefulWidget {
  const OpenListSourceEditorPage({
    super.key,
    this.source,
    this.controller,
    this.onRootSelectionChanged,
    this.onSourceChanged,
    this.connection,
    this.require115 = false,
    this.connections = const [],
    this.ping = OpenListAddress.pingLocal,
  });

  final CloudSource? source;
  final CloudConnection? connection;
  final bool require115;
  final List<CloudSource> connections;
  final Future<bool> Function(String) ping;
  final CloudLibraryController? controller;
  final Future<void> Function(String sourceId)? onRootSelectionChanged;
  final Future<void> Function()? onSourceChanged;

  @override
  State<OpenListSourceEditorPage> createState() =>
      _OpenListSourceEditorPageState();
}

class _OpenListSourceEditorPageState extends State<OpenListSourceEditorPage> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _nameController;
  late final TextEditingController _urlController;
  late final TextEditingController _usernameController;
  late final TextEditingController _passwordController;
  late final CloudLibraryController _controller;
  late final bool _ownsController;
  late final String _newId;
  CloudSource? _reuse;
  CloudSource? get _existing => _reuse ?? widget.source;
  late final CloudConnection? _connection =
      widget.source?.openListViaTunnel == true &&
              OpenListAddress.isLocal(widget.source!.baseUrl)
          ? CloudConnection.local
          : widget.source?.connection ?? widget.connection;
  bool get _local => _connection == CloudConnection.local;
  bool get _server => _connection == CloudConnection.server;
  late bool _viaTunnel = widget.source?.openListViaTunnel ?? false;
  String get _label =>
      _viaTunnel ? '服务器 OpenList（本机隧道）' : _connection?.label ?? 'OpenList 数据源';
  bool? _online;
  bool _checking = false;
  int _probeGeneration = 0;
  Timer? _debounce;
  late bool _enabled = widget.source?.enabled ?? true;
  late List<String> _rootPaths;
  bool _allowSelfSignedCertificate = false;
  bool _updatingLibrary = false;
  CloudCredential? _session;

  bool get _busy =>
      _controller.saving || _controller.testing || _updatingLibrary;

  void _rememberSession(CloudCredential updated) {
    if (mounted && updated.token?.isNotEmpty == true) _session = updated;
  }

  @override
  void initState() {
    super.initState();
    _ownsController = widget.controller == null;
    _controller = widget.controller ?? CloudLibraryController();
    _newId = 'openlist-${DateTime.now().microsecondsSinceEpoch}';
    _controller.addListener(_refresh);
    _nameController =
        TextEditingController(text: widget.source?.name ?? _defaultName);
    _urlController = TextEditingController(
        text: widget.source?.baseUrl ?? (_local ? OpenListAddress.local : ''));
    _usernameController = TextEditingController();
    _passwordController = TextEditingController();
    _allowSelfSignedCertificate =
        widget.source?.allowSelfSignedCertificate ?? false;
    _rootPaths = widget.source?.remoteRoots.map((r) => r.path).toList() ??
        (_connection == null ? ['/'] : []);
    if (_local) unawaited(_detect());
  }

  String get _defaultName => _connection == null
      ? ''
      : widget.require115
          ? '115 网盘 · $_label'
          : _label;

  Future<void> _detect() async {
    final generation = ++_probeGeneration;
    final address = _urlController.text;
    setState(() => _checking = true);
    final online = await widget.ping(address);
    if (!mounted || generation != _probeGeneration) return;
    setState(() {
      _checking = false;
      _online = online;
    });
  }

  void _changeConnection(String id) {
    setState(() {
      _reuse = widget.connections.where((s) => s.id == id).firstOrNull;
      _viaTunnel = _reuse?.openListViaTunnel ?? false;
      _nameController.text = _reuse?.name ?? _defaultName;
      _urlController.text =
          _reuse?.baseUrl ?? (_local ? OpenListAddress.local : '');
      _allowSelfSignedCertificate = _reuse?.allowSelfSignedCertificate ?? false;
      _usernameController.clear();
      _passwordController.clear();
      _session = null;
      _rootPaths = [];
    });
    if (_local) unawaited(_detect());
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  CloudSource? _sourceFromForm() {
    if (!(_formKey.currentState?.validate() ?? false)) return null;
    final existing = _existing;
    final endpoint = OpenListAddress.normalize(_urlController.text);
    final unchanged = existing != null &&
        OpenListAddress.normalize(existing.baseUrl) == endpoint;
    return CloudSource(
      id: existing?.id ?? _newId,
      type: CloudSourceType.openList,
      name: _nameController.text.trim(),
      baseUrl: endpoint,
      openListViaTunnel: _viaTunnel && OpenListAddress.isLocal(endpoint),
      rootPaths: _rootPaths,
      openList115Roots: widget.require115
          ? List.unmodifiable(_rootPaths)
          : unchanged && _credential.isEmpty
              ? existing.openList115Roots.where(_rootPaths.contains).toList()
              : const [],
      defaultTransferDirectory:
          unchanged ? existing.defaultTransferDirectory : null,
      enabled: _enabled,
      allowSelfSignedCertificate: _allowSelfSignedCertificate,
      lastScannedAt: widget.source?.lastScannedAt,
      scanStatus: widget.source?.scanStatus ?? CloudScanStatus.never,
      indexedVideoCount: widget.source?.indexedVideoCount ?? 0,
      matchedSubtitleCount: widget.source?.matchedSubtitleCount ?? 0,
      lastScanFailureCount: widget.source?.lastScanFailureCount ?? 0,
    );
  }

  CloudCredential get _credential => CloudCredential(
        username: _usernameController.text.trim(),
        password: _passwordController.text,
      );

  Future<void> _test() async {
    final source = _sourceFromForm();
    if (source == null) return;
    try {
      await _controller.testConnection(
        source: source,
        credential: _session ?? _credential,
        allowSelfSignedCertificate: _allowSelfSignedCertificate,
        onCredentialRefreshed: _rememberSession,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('OpenList 连接成功')),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_controller.errorMessage ?? '连接失败')),
      );
    }
  }

  Future<void> _save() async {
    final source = _sourceFromForm();
    if (source == null) return;
    if (widget.require115 && _rootPaths.isEmpty) {
      _showMessage('请先选择已挂载的 115 媒体目录');
      return;
    }
    if (widget.source == null && _connection != null && _rootPaths.isEmpty) {
      _showMessage('请先选择扫描目录，避免误扫整个网盘');
      return;
    }
    final endpointChanged = widget.source != null &&
        OpenListAddress.normalize(widget.source!.baseUrl) != source.baseUrl;
    var rootsChanged = CloudSourcePathScope.hasRootSelectionChanged(
          widget.source,
          source,
        ) ||
        endpointChanged ||
        !_credential.isEmpty ||
        widget.source?.enabled == false && source.enabled;
    if (widget.require115 ||
        endpointChanged ||
        _connection != null && widget.source == null ||
        !_credential.isEmpty) {
      try {
        await _controller.testConnection(
          source: source,
          credential: _session ?? _credential,
          allowSelfSignedCertificate: _allowSelfSignedCertificate,
          verifyOpenList115: widget.require115,
          onCredentialRefreshed: _rememberSession,
        );
        if (!mounted) return;
      } on Object {
        if (mounted) _showMessage(_controller.errorMessage ?? '无法核对连接和目录');
        return;
      }
    }
    try {
      if (_reuse != null) {
        rootsChanged = await _controller.addVerified115Roots(source);
      } else {
        await _controller.save(source,
            credential: _session ?? (_credential.isEmpty ? null : _credential));
      }
    } on Object {
      if (mounted) _showMessage('保存失败，请检查连接地址和本机凭据存储');
      return;
    }
    if (!mounted) return;
    final scan =
        source.enabled && rootsChanged && widget.onRootSelectionChanged != null;
    if (scan || widget.onSourceChanged != null) {
      setState(() => _updatingLibrary = true);
      try {
        if (scan) {
          await widget.onRootSelectionChanged!(source.id);
        } else {
          await widget.onSourceChanged!();
        }
      } on Object {
        if (!mounted) return;
        _showMessage('目录已保存，但媒体库更新失败，请稍后手动重试');
        return;
      } finally {
        if (mounted) setState(() => _updatingLibrary = false);
      }
    }
    if (!mounted) return;
    Navigator.of(context).maybePop(source.id);
  }

  Future<void> _openManagement() async {
    try {
      final url = OpenListAddress.normalize(_urlController.text);
      if ((_local || _viaTunnel) == OpenListAddress.isLocal(url) &&
          OpenListAddress.supports115(url) &&
          await launchUrl(Uri.parse('$url/@manage/'),
              mode: LaunchMode.externalApplication)) {
        return;
      }
    } on Object {
      // 不向界面输出带地址或用户信息的系统错误。
    }
    if (mounted) _showMessage('请检查地址并确认 $_label 已启动');
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  Future<void> _chooseDirectories() async {
    final source = _sourceFromForm();
    if (source == null) return;
    try {
      final formCredential =
          _usernameController.text.isEmpty && _passwordController.text.isEmpty
              ? null
              : _credential;
      final selected = await Navigator.of(context).push<List<String>>(
        MaterialPageRoute(
          builder: (_) => OpenListDirectoryPickerPage(
            source: source,
            controller: _controller,
            credential: _session ?? formCredential,
            onCredentialRefreshed: _rememberSession,
          ),
        ),
      );
      if (!mounted || selected == null || selected.isEmpty) return;
      setState(() => _rootPaths = selected.toList());
    } on Object {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_controller.errorMessage ?? '扫描目录加载失败')),
      );
    }
  }

  void _clearDirectories() {
    if (_rootPaths.isEmpty) return;
    setState(_rootPaths.clear);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.removeListener(_refresh);
    if (_ownsController) _controller.dispose();
    _nameController.dispose();
    _urlController.dispose();
    _usernameController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return KSettingsScaffold(
      title: _label,
      body: Form(
        key: _formKey,
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (widget.require115)
              Text('先在$_label 的「管理 → 存储」中挂载 115，再选择媒体目录。无需填写 115 AppID。'),
            if (widget.require115 && widget.connections.isNotEmpty)
              DropdownButtonFormField<String>(
                key: const ValueKey('openlist-reuse'),
                initialValue: '',
                isExpanded: true,
                decoration: const InputDecoration(labelText: '连接'),
                items: [
                  const DropdownMenuItem(value: '', child: Text('新建连接')),
                  for (final source in widget.connections)
                    DropdownMenuItem(
                        value: source.id,
                        child: Text(
                            '使用已有连接 · ${source.name} · ${source.baseUrl}',
                            overflow: TextOverflow.ellipsis)),
                ],
                onChanged: _busy ? null : (id) => _changeConnection(id!),
              ),
            if (_connection != null)
              Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: [
                if (_local && !_viaTunnel) ...[
                  Text(_checking
                      ? '正在检测本机服务…'
                      : _online == true
                          ? '本机服务已启动'
                          : '未检测到本机服务，请启动 OpenList'),
                  IconButton(
                      tooltip: '重新检测本机服务',
                      onPressed: _checking ? null : _detect,
                      icon: const Icon(Icons.refresh)),
                ],
                TextButton.icon(
                  onPressed: _busy ? null : _openManagement,
                  icon: const Icon(Icons.open_in_new),
                  label: Text('打开$_label'),
                ),
              ]),
            if (_reuse != null)
              const Text('沿用已保存的账号。所选目录会追加到此连接，原有目录会保留。')
            else ...[
              TextFormField(
                controller: _nameController,
                enabled: !_busy,
                decoration: const InputDecoration(labelText: '名称'),
                validator: (value) =>
                    value == null || value.trim().isEmpty ? '请填写名称' : null,
              ),
              const SizedBox(height: 8),
              TextFormField(
                controller: _urlController,
                enabled: !_busy,
                onChanged: (_) {
                  _session = null;
                  _usernameController.clear();
                  _passwordController.clear();
                  _allowSelfSignedCertificate = false;
                  if (_local) {
                    _probeGeneration++;
                    _debounce?.cancel();
                    _debounce =
                        Timer(const Duration(milliseconds: 400), _detect);
                  }
                  setState(() {
                    if (!OpenListAddress.isLocal(_urlController.text)) {
                      _viaTunnel = false;
                    }
                    _online = null;
                    _rootPaths = [];
                  });
                },
                decoration: InputDecoration(
                  labelText: '地址',
                  hintText: _local ? null : 'https://drive.example.com',
                ),
                keyboardType: TextInputType.url,
                validator: (value) {
                  final text = value?.trim() ?? '';
                  final uri = Uri.tryParse(text);
                  if (uri != null && uri.userInfo.isNotEmpty) {
                    return '地址不能包含用户名或密码';
                  }
                  try {
                    final address = OpenListClient.normalizeBaseUrl(text);
                    if (_local && !OpenListAddress.isLocal(address)) {
                      return '请填写本机 OpenList 回环地址';
                    }
                    if (_server &&
                        !_viaTunnel &&
                        OpenListAddress.isLocal(address)) {
                      return '本机地址请从「本机 OpenList」添加';
                    }
                    if (_server &&
                        !OpenListAddress.isLocal(address) &&
                        !address.startsWith('https://') &&
                        widget.source?.baseUrl != address) {
                      return '服务器 OpenList 需要 HTTPS 地址';
                    }
                    if (address.startsWith('http://') &&
                        !OpenListAddress.isLocal(address) &&
                        !_credential.isEmpty) {
                      return '远程账号登录需要 HTTPS 地址';
                    }
                    return null;
                  } on CloudDriveException catch (error) {
                    return error.type == CloudDriveErrorType.invalidAddress
                        ? '仅支持 HTTP 或 HTTPS 地址'
                        : '请填写完整地址';
                  }
                },
              ),
              if (OpenListAddress.isLocal(_urlController.text))
                SwitchListTile(
                  key: const ValueKey('openlist-via-tunnel'),
                  contentPadding: EdgeInsets.zero,
                  title: const Text('通过本机隧道连接服务器'),
                  subtitle:
                      const Text('使用 SSH 等端口转发时开启。保留当前地址和目录，播放时按服务器线路处理。'),
                  value: _viaTunnel,
                  onChanged: _busy
                      ? null
                      : (value) => setState(() {
                            _viaTunnel = value;
                          }),
                ),
              const SizedBox(height: 8),
              LayoutBuilder(builder: (context, constraints) {
                final width = constraints.maxWidth;
                final fieldWidth = width >= 580 ? (width - 16) / 2 : width;
                return Wrap(spacing: 16, runSpacing: 8, children: [
                  SizedBox(
                      width: fieldWidth,
                      child: TextFormField(
                        controller: _usernameController,
                        enabled: !_busy,
                        onChanged: (_) => _session = null,
                        decoration: const InputDecoration(labelText: '用户名'),
                      )),
                  SizedBox(
                      width: fieldWidth,
                      child: TextFormField(
                        controller: _passwordController,
                        enabled: !_busy,
                        onChanged: (_) => _session = null,
                        obscureText: true,
                        autocorrect: false,
                        enableSuggestions: false,
                        validator: (_) {
                          if ((widget.source == null ||
                                  widget.source!.baseUrl !=
                                      _urlController.text.trim()) &&
                              _usernameController.text.trim().isEmpty !=
                                  _passwordController.text.isEmpty) {
                            return '请同时填写 OpenList 用户名和密码';
                          }
                          return null;
                        },
                        decoration: InputDecoration(
                          labelText: '密码',
                          helperText: widget.source == null
                              ? '填写 OpenList 密码，远程登录须使用 HTTPS'
                              : '同一地址留空将保留原密码，更换地址需重新填写账号',
                        ),
                      )),
                ]);
              }),
              const SizedBox(height: 8),
              if (!_local)
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Tooltip(
                      message: '仅在你信任此 OpenList 服务器时开启',
                      child: Text('允许自签名证书')),
                  dense: true,
                  value: _allowSelfSignedCertificate,
                  onChanged: _busy
                      ? null
                      : (value) => setState(() {
                            _session = null;
                            _allowSelfSignedCertificate = value;
                          }),
                ),
              if (widget.source != null)
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('启用此来源'),
                  dense: true,
                  value: _enabled,
                  onChanged: _busy
                      ? null
                      : (value) => setState(() => _enabled = value),
                ),
            ],
            const SizedBox(height: 8),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: 12,
              children: [
                OutlinedButton.icon(
                  onPressed: _controller.testing || _busy ? null : _test,
                  icon: const Icon(Icons.network_check_outlined),
                  label: Text(_controller.testing ? '正在测试' : '测试连接'),
                ),
                FilledButton.icon(
                  onPressed: _busy ? null : _save,
                  icon: const Icon(Icons.save_outlined),
                  label: Text(_updatingLibrary ? '正在更新媒体库' : '保存'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                const Expanded(
                  child: Text('扫描目录', style: TextStyle(fontSize: 16)),
                ),
                TextButton.icon(
                  key: const ValueKey<String>('clear-cloud-media-roots'),
                  onPressed: _busy || _controller.browsing || _rootPaths.isEmpty
                      ? null
                      : _clearDirectories,
                  icon: const Icon(Icons.clear_all_rounded),
                  label: const Text('清除'),
                ),
                const SizedBox(width: 8),
                OutlinedButton.icon(
                  onPressed:
                      _busy || _controller.browsing ? null : _chooseDirectories,
                  icon: const Icon(Icons.folder_open_outlined),
                  label: const Text('选择扫描目录'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (_rootPaths.isEmpty)
              const Text('尚未选择')
            else
              for (final path in _rootPaths)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.folder_outlined),
                  title: Text(path),
                ),
          ]),
        ),
      ),
    );
  }
}

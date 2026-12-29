import 'package:flutter/material.dart';
import 'package:kanyingyin/features/settings/presentation/settings_presentation.dart';
import 'package:kanyingyin/modules/cloud/cloud_source.dart';
import 'package:kanyingyin/pages/cloud/openlist_directory_picker.dart';
import 'package:kanyingyin/providers/cloud_library_controller.dart';
import 'package:kanyingyin/services/cloud/cloud_credential_store.dart';
import 'package:kanyingyin/services/cloud/cloud_drive_client.dart';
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
    this.local115 = false,
  });

  final CloudSource? source;
  final bool local115;
  final CloudLibraryController? controller;
  final Future<void> Function(String sourceId)? onRootSelectionChanged;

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
  late final String _sourceId;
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
    _sourceId = widget.source?.id ??
        'openlist-${DateTime.now().microsecondsSinceEpoch}';
    _controller.addListener(_refresh);
    _nameController = TextEditingController(
        text: widget.source?.name ??
            (widget.local115 ? '115 网盘 · OpenList' : ''));
    _urlController = TextEditingController(
        text: widget.source?.baseUrl ??
            (widget.local115 ? OpenListAddress.local : ''));
    _usernameController = TextEditingController();
    _passwordController = TextEditingController();
    _allowSelfSignedCertificate =
        widget.source?.allowSelfSignedCertificate ?? false;
    _rootPaths = List<String>.from(
        widget.source?.rootPaths ?? (widget.local115 ? const [] : const ['/']));
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  CloudSource? _sourceFromForm() {
    if (!(_formKey.currentState?.validate() ?? false)) return null;
    return CloudSource(
      id: _sourceId,
      type: CloudSourceType.openList,
      name: _nameController.text.trim(),
      baseUrl: _urlController.text.trim().replaceFirst(RegExp(r'/+$'), ''),
      rootPaths: _rootPaths,
      enabled: widget.source?.enabled ?? true,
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
    if (widget.local115 && _rootPaths.isEmpty) {
      _showMessage('请先选择已挂载的 115 媒体目录');
      return;
    }
    final rootsChanged = CloudSourcePathScope.hasRootSelectionChanged(
          widget.source,
          source,
        ) ||
        widget.source != null && widget.source!.baseUrl != source.baseUrl;
    if (widget.local115) {
      try {
        await _controller.testConnection(
          source: source,
          credential: _session ?? _credential,
          allowSelfSignedCertificate: false,
          verifyLocal115: true,
          onCredentialRefreshed: _rememberSession,
        );
        if (!mounted) return;
      } on Object {
        if (mounted) _showMessage(_controller.errorMessage ?? '无法核对 115 目录');
        return;
      }
    }
    try {
      await _controller.save(source,
          credential: _session ?? (_credential.isEmpty ? null : _credential));
    } on Object {
      if (mounted) _showMessage('保存失败，请检查连接地址和本机凭据存储');
      return;
    }
    if (!mounted) return;
    if (rootsChanged && widget.onRootSelectionChanged != null) {
      setState(() => _updatingLibrary = true);
      try {
        await widget.onRootSelectionChanged!(source.id);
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

  Future<void> _openLocal() async {
    try {
      final url = OpenListAddress.normalize(_urlController.text);
      if (OpenListAddress.isLocal(url) &&
          await launchUrl(Uri.parse(url),
              mode: LaunchMode.externalApplication)) {
        return;
      }
    } on Object {
      // 不向界面输出带地址或用户信息的系统错误。
    }
    if (mounted) _showMessage('请检查本机地址，确认 OpenList 已启动');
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
      setState(() => _rootPaths = selected);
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
      title: 'OpenList 数据源',
      body: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            if (widget.local115) ...[
              const Text(
                  '先在本机 OpenList 的「管理 → 存储」中添加 115 网盘，再用 OpenList 账号连接并选择媒体目录。这里无需填写 115 AppID。'),
              Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                      onPressed: _openLocal,
                      icon: const Icon(Icons.open_in_new),
                      label: const Text('打开本机 OpenList'))),
            ],
            TextFormField(
              controller: _nameController,
              decoration: const InputDecoration(labelText: '名称'),
              validator: (value) =>
                  value == null || value.trim().isEmpty ? '请填写名称' : null,
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _urlController,
              enabled: !_busy,
              onChanged: (_) {
                _session = null;
                if (widget.local115 && _rootPaths.isNotEmpty) {
                  _clearDirectories();
                }
              },
              decoration: InputDecoration(
                labelText: '地址',
                hintText: 'https://drive.example.com',
                suffixIcon: widget.source != null || widget.local115
                    ? null
                    : TextButton(
                        onPressed: () => setState(() {
                              _session = null;
                              _urlController.text = OpenListAddress.local;
                              if (_nameController.text.trim().isEmpty) {
                                _nameController.text = '本机 OpenList';
                              }
                              _rootPaths.clear();
                            }),
                        child: const Text('使用本机 OpenList')),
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
                  if (widget.local115 && !OpenListAddress.isLocal(address)) {
                    return '请填写本机 OpenList 回环地址';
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
            const SizedBox(height: 16),
            TextFormField(
              controller: _usernameController,
              enabled: !_busy,
              onChanged: (_) => _session = null,
              decoration: const InputDecoration(labelText: '用户名'),
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _passwordController,
              enabled: !_busy,
              onChanged: (_) => _session = null,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              validator: (_) {
                if (widget.source == null &&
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
            ),
            const SizedBox(height: 8),
            if (!widget.local115)
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('允许自签名证书'),
                subtitle: const Text('仅在你信任此 OpenList 服务器时开启'),
                value: _allowSelfSignedCertificate,
                onChanged: (value) =>
                    setState(() => _allowSelfSignedCertificate = value),
              ),
            const SizedBox(height: 24),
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
            const SizedBox(height: 16),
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
          ],
        ),
      ),
    );
  }
}

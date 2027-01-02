import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter/services.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kanyingyin/features/device_sync/device_sync_runtime.dart';
import 'package:kanyingyin/features/device_sync/device_sync_store.dart';
import 'package:kanyingyin/features/settings/application/typed_settings.dart';
import 'package:kanyingyin/pages/local/local_controller.dart';

class DeviceSyncSettingsPage extends StatefulWidget {
  const DeviceSyncSettingsPage({super.key});

  @override
  State<DeviceSyncSettingsPage> createState() => _DeviceSyncSettingsPageState();
}

class _DeviceSyncSettingsPageState extends State<DeviceSyncSettingsPage> {
  final DeviceSyncRuntime _runtime = DeviceSyncRuntime.instance;
  final TextEditingController _name = TextEditingController(
    text: Platform.localHostname.isEmpty ? '看影音设备' : Platform.localHostname,
  );
  final TextEditingController _host = TextEditingController();
  final TextEditingController _port = TextEditingController();
  final TextEditingController _inviteInput = TextEditingController();
  final TextEditingController _generatedInvite = TextEditingController();
  late final DeviceSyncStore _store;
  List<String> _addresses = const <String>[];
  String? _error;
  bool _loading = false;
  bool _autoSync = false;

  @override
  void initState() {
    super.initState();
    final settings = Modular.get<TypedSettings>();
    final localController = Modular.get<LocalController>();
    _store = DeviceSyncStore(
      settings,
      () async => localController.combinedMediaLibrary.series,
    );
    _runtime.addListener(_onRuntimeChanged);
    unawaited(_runtime.restore());
    unawaited(_loadAddresses());
  }

  @override
  void dispose() {
    _runtime.removeListener(_onRuntimeChanged);
    _name.dispose();
    _host.dispose();
    _port.dispose();
    _inviteInput.dispose();
    _generatedInvite.dispose();
    super.dispose();
  }

  void _onRuntimeChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _loadAddresses() async {
    try {
      final interfaces = await NetworkInterface.list(
        includeLoopback: false,
        includeLinkLocal: false,
        type: InternetAddressType.IPv4,
      );
      final addresses = <String>{
        for (final interface in interfaces)
          for (final address in interface.addresses)
            if (LanSyncAddressPolicy.isAllowed(address.address))
              address.address,
      }.toList()
        ..sort();
      if (mounted) setState(() => _addresses = addresses);
    } on Object catch (error) {
      if (mounted) setState(() => _error = '读取本机网络地址失败：$error');
    }
  }

  Future<void> _enable() async {
    if (_name.text.trim().isEmpty) {
      _showMessage('请填写设备名称');
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await _runtime.enable(
        name: _name.text.trim(),
        exchange: _store.exchange,
        address: InternetAddress.anyIPv4,
        autoSync: _autoSync,
      );
      await _loadAddresses();
      if (mounted) _showMessage('局域网同步已启用');
    } on Object catch (error) {
      if (mounted) setState(() => _error = '启用失败：$error');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _disable() async {
    await _runtime.disable();
    if (mounted) {
      setState(() {
        _inviteInput.clear();
        _generatedInvite.clear();
        _error = null;
      });
      _showMessage('局域网同步已关闭');
    }
  }

  Future<void> _toggleAutoSync(bool enabled) async {
    setState(() => _autoSync = enabled);
    await _runtime.setAutoSync(enabled);
  }

  void _createInvite() {
    try {
      final token = _runtime.createPairingCode(_confirmPairing);
      setState(() {
        _generatedInvite.text = token;
        _error = null;
      });
    } on Object catch (error) {
      setState(() => _error = '生成邀请失败：$error');
    }
  }

  Future<bool> _confirmPairing(Map<String, Object?> request) async {
    if (!mounted) return false;
    final name = request['name']?.toString().trim();
    final address = request['address']?.toString().trim();
    return await showDialog<bool>(
          context: context,
          barrierDismissible: false,
          builder: (context) => AlertDialog(
            title: const Text('确认设备配对'),
            content: Text(
              '${name?.isNotEmpty == true ? name : '未知设备'}'
              '${address?.isNotEmpty == true ? '（$address）' : ''}'
              '请求与本机配对。\n\n'
              '允许后，对方可以同步本地媒体的收藏、待看标记、观看进度和观看记录。'
              '影片文件、文件路径、网盘账号和 API 密钥不会通过此功能传输。',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(false),
                child: const Text('拒绝'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(context).pop(true),
                child: const Text('允许配对'),
              ),
            ],
          ),
        ) ??
        false;
  }

  Future<void> _pair() async {
    final host = _host.text.trim();
    final port = int.tryParse(_port.text.trim());
    if (port == null || port < 1 || port > 65535) {
      _showMessage('请填写有效的端口号');
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await _runtime.pair(host, port, _inviteInput.text);
      _inviteInput.clear();
      if (mounted) _showMessage('配对成功');
    } on Object catch (error) {
      if (mounted) setState(() => _error = '配对失败：$error');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _sync(String peerId) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await _runtime.sync(peerId);
      if (mounted) _showMessage('同步完成');
    } on Object catch (error) {
      if (mounted) setState(() => _error = '同步失败：$error');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _unpair(String peerId, String name) async {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('移除已配对设备'),
        content: Text('从本机移除“$name”的配对信息？另一台设备也需要单独移除本机。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('移除'),
          ),
        ],
      ),
    );
    if (accepted == true) await _runtime.unpair(peerId);
  }

  Future<void> _copy(String value, String label) async {
    await Clipboard.setData(ClipboardData(text: value));
    if (mounted) _showMessage('$label已复制');
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final enabled = _runtime.isEnabled;
    final peers = _runtime.peers.toList(growable: false);
    return Scaffold(
      appBar: AppBar(title: const Text('设备同步')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 900),
          child: ListView(
            padding: const EdgeInsets.all(20),
            children: [
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(18),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('局域网同步',
                          style: Theme.of(context).textTheme.titleLarge),
                      const SizedBox(height: 8),
                      const Text(
                        '仅同步已刮削作品的收藏、待看、观看进度和观看记录。'
                        '不会上传影片、路径、网盘账号或 API 密钥。'
                        '配对信息仅保存在本次应用运行期间，关闭应用后需要重新配对。',
                      ),
                      const SizedBox(height: 16),
                      TextField(
                        controller: _name,
                        enabled: !enabled,
                        maxLength: 64,
                        decoration: const InputDecoration(
                          labelText: '本机设备名称',
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 8),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('每 5 分钟自动同步'),
                        subtitle: const Text('仅对已配对设备发起局域网连接'),
                        value: _autoSync,
                        onChanged: (value) => unawaited(_toggleAutoSync(value)),
                      ),
                      const SizedBox(height: 8),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: enabled
                            ? OutlinedButton.icon(
                                onPressed: _loading ? null : _disable,
                                icon: const Icon(Icons.stop_circle_outlined),
                                label: const Text('关闭同步'),
                              )
                            : FilledButton.icon(
                                onPressed: _loading ? null : _enable,
                                icon: const Icon(Icons.wifi_tethering_rounded),
                                label: const Text('启用本机同步'),
                              ),
                      ),
                      if (enabled) ...[
                        const Divider(height: 28),
                        Text(
                          '本机端口 ${_runtime.port}',
                          style: Theme.of(context).textTheme.titleSmall,
                        ),
                        const SizedBox(height: 6),
                        if (_addresses.isEmpty)
                          const Text('没有找到可用的局域网 IPv4 地址')
                        else
                          for (final address in _addresses)
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: const Icon(Icons.lan_outlined),
                              title: SelectableText(address),
                              subtitle: const Text('在另一台设备上填写此地址'),
                              trailing: IconButton(
                                tooltip: '复制地址',
                                onPressed: () => _copy(address, '地址'),
                                icon: const Icon(Icons.copy_rounded),
                              ),
                            ),
                      ],
                    ],
                  ),
                ),
              ),
              if (enabled) ...[
                const SizedBox(height: 12),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(18),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('配对新设备',
                            style: Theme.of(context).textTheme.titleLarge),
                        const SizedBox(height: 8),
                        const Text(
                          '两台设备都先启用同步。在一台设备上生成邀请，将地址、端口和邀请令牌交给另一台设备。'
                          '令牌 5 分钟后失效，配对时本机会弹出确认。',
                        ),
                        const SizedBox(height: 12),
                        if (_generatedInvite.text.isEmpty)
                          OutlinedButton.icon(
                            onPressed: _createInvite,
                            icon: const Icon(Icons.key_rounded),
                            label: const Text('生成一次性邀请令牌'),
                          )
                        else
                          TextField(
                            controller: _generatedInvite,
                            readOnly: true,
                            maxLines: 2,
                            decoration: InputDecoration(
                              labelText: '一次性邀请令牌',
                              helperText: '有效期 5 分钟，成功配对后立即失效',
                              border: const OutlineInputBorder(),
                              suffixIcon: IconButton(
                                tooltip: '复制邀请令牌',
                                onPressed: () =>
                                    _copy(_generatedInvite.text, '邀请令牌'),
                                icon: const Icon(Icons.copy_rounded),
                              ),
                            ),
                          ),
                        if (_generatedInvite.text.isNotEmpty)
                          Align(
                            alignment: Alignment.centerLeft,
                            child: TextButton.icon(
                              onPressed: _createInvite,
                              icon: const Icon(Icons.refresh_rounded),
                              label: const Text('重新生成邀请令牌'),
                            ),
                          ),
                        const Divider(height: 32),
                        Text('加入另一台设备',
                            style: Theme.of(context).textTheme.titleMedium),
                        const SizedBox(height: 8),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              flex: 3,
                              child: TextField(
                                controller: _host,
                                keyboardType: TextInputType.url,
                                decoration: const InputDecoration(
                                  labelText: '对方局域网地址',
                                  hintText: '例如 192.168.1.20',
                                  border: OutlineInputBorder(),
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: TextField(
                                controller: _port,
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(
                                  labelText: '端口',
                                  border: OutlineInputBorder(),
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        TextField(
                          controller: _inviteInput,
                          minLines: 1,
                          maxLines: 2,
                          autocorrect: false,
                          enableSuggestions: false,
                          decoration: const InputDecoration(
                            labelText: '对方提供的一次性邀请令牌',
                            border: OutlineInputBorder(),
                          ),
                        ),
                        const SizedBox(height: 10),
                        FilledButton.icon(
                          onPressed: _loading ? null : _pair,
                          icon: const Icon(Icons.link_rounded),
                          label: const Text('配对'),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(18),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('已配对设备',
                            style: Theme.of(context).textTheme.titleLarge),
                        const SizedBox(height: 8),
                        if (peers.isEmpty)
                          const Text('还没有配对设备')
                        else
                          for (final peer in peers)
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: const Icon(Icons.devices_other_rounded),
                              title: Text(peer.name),
                              subtitle: Text(peer.id),
                              trailing: Wrap(
                                spacing: 4,
                                children: [
                                  IconButton(
                                    tooltip: '立即同步',
                                    onPressed:
                                        _loading ? null : () => _sync(peer.id),
                                    icon: const Icon(Icons.sync_rounded),
                                  ),
                                  IconButton(
                                    tooltip: '移除设备',
                                    onPressed: () =>
                                        _unpair(peer.id, peer.name),
                                    icon: const Icon(Icons.link_off_rounded),
                                  ),
                                ],
                              ),
                            ),
                      ],
                    ),
                  ),
                ),
              ],
              if (_loading) ...[
                const SizedBox(height: 12),
                const LinearProgressIndicator(),
              ],
              if (_error case final error?) ...[
                const SizedBox(height: 12),
                Card(
                  color: Theme.of(context).colorScheme.errorContainer,
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Text(
                      error,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.onErrorContainer,
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

abstract final class LanSyncAddressPolicy {
  static bool isAllowed(String address) {
    final parsed = InternetAddress.tryParse(address);
    if (parsed == null || parsed.type != InternetAddressType.IPv4) return false;
    final parts = parsed.address.split('.').map(int.parse).toList();
    return parts[0] == 10 ||
        parts[0] == 192 && parts[1] == 168 ||
        parts[0] == 172 && parts[1] >= 16 && parts[1] <= 31;
  }
}

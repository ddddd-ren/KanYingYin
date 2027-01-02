import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:kanyingyin/features/resource_search/seedhub.dart';
import 'package:kanyingyin/features/resource_search/seedhub_script.dart';
import 'package:kanyingyin/modules/cloud/quark/quark_magnet.dart';
import 'package:kanyingyin/utils/app_identity.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

typedef SeedRead = Future<Map<String, Object?>?> Function(Uri uri);

enum SeedStartupError implements Exception { missing, profile, initialization }

/// 仅在用户搜索时初始化独立的 WebView2 资料目录，不共享网盘页面或登录环境。
class SeedSession extends ValueNotifier<Uri?> {
  SeedSession(
      {Future<String?> Function()? availableVersion,
      Future<Directory> Function()? supportDirectory})
      : _version = availableVersion ??
            (() => WebViewEnvironment.getAvailableVersion()),
        _support = supportDirectory ?? getApplicationSupportDirectory,
        super(null);
  final Future<String?> Function() _version;
  final Future<Directory> Function() _support;
  Completer<Map<String, Object?>?>? _pending;
  Future<WebViewEnvironment>? _environment;
  bool _alternate = false;
  int generation = 0;

  Future<WebViewEnvironment> environment() async {
    final pending = _environment ??= _create();
    try {
      return await pending.timeout(const Duration(seconds: 15));
    } on Object {
      if (identical(_environment, pending)) {
        _environment = null;
        _alternate = !_alternate;
        _release(pending);
      }
      rethrow;
    }
  }

  void _release(Future<WebViewEnvironment> env) {
    unawaited(env.then((value) => value.dispose()).catchError((Object _) {}));
  }

  Future<WebViewEnvironment> _create() async {
    final version = await _version();
    if (version == null || version.trim().isEmpty) {
      throw SeedStartupError.missing;
    }
    final Directory dir;
    try {
      final support = await _support();
      dir = Directory(p.join(support.path, AppIdentity.storageNamespace,
          'webview', _alternate ? 'seedhub-recovery' : 'seedhub'));
      await dir.create(recursive: true);
    } on Object {
      throw SeedStartupError.profile;
    }
    try {
      return await WebViewEnvironment.create(
        settings: WebViewEnvironmentSettings(userDataFolder: dir.path),
      );
    } on Object {
      throw SeedStartupError.initialization;
    }
  }

  Future<Map<String, Object?>?> read(Uri uri) {
    if (SeedHub.page(uri) == null) {
      throw const FormatException('无效的 SeedHub 地址');
    }
    finish(null);
    generation++;
    final pending = _pending = Completer<Map<String, Object?>?>();
    value = uri;
    return pending.future;
  }

  void finish(Map<String, Object?>? result) {
    final pending = _pending;
    _pending = null;
    value = null;
    if (pending != null && !pending.isCompleted) pending.complete(result);
  }

  @override
  void dispose() {
    _pending?.complete(null);
    _pending = null;
    final environment = _environment;
    if (environment != null) _release(environment);
    super.dispose();
  }
}

class SeedHubSurface extends StatefulWidget {
  const SeedHubSurface({super.key, required this.session, required this.uri});
  final SeedSession session;
  final Uri uri;

  @override
  State<SeedHubSurface> createState() => _SeedHubSurfaceState();
}

class _SeedHubSurfaceState extends State<SeedHubSurface> {
  WebViewEnvironment? _environment;
  InAppWebViewController? _controller;
  final _paste = TextEditingController();
  Timer? _timeout;
  int _reading = 0;
  int _attempt = 0;
  bool _missing = false;
  bool _loadFailed = false;
  late final int _generation;
  String? _help;
  String? _invalid;
  bool get _active =>
      mounted &&
      widget.session.generation == _generation &&
      widget.uri == widget.session.value;
  bool get _relay => SeedHub.page(widget.uri) == SeedPage.relay;

  @override
  void initState() {
    super.initState();
    _generation = widget.session.generation;
    _initialize();
  }

  void _watchPage() {
    _timeout?.cancel();
    _timeout = Timer(const Duration(seconds: 24), () {
      _showHelp(_controller == null
          ? 'WebView2 窗口启动超时，请重新加载。'
          : '站点响应较慢，可以重新加载或在浏览器中查看。');
    });
  }

  Future<void> _initialize() async {
    final attempt = ++_attempt;
    try {
      final env = await widget.session.environment();
      if (!_active || attempt != _attempt) return;
      setState(() => _environment = env);
      _watchPage();
    } on Object catch (error) {
      if (!_active || attempt != _attempt) return;
      _missing = error == SeedStartupError.missing;
      _showHelp(switch (error) {
        SeedStartupError.missing => '未检测到 WebView2 运行时，请安装后重试，也可直接粘贴磁力链接。',
        SeedStartupError.profile => '无法创建搜索资料目录，请检查磁盘空间和写入权限后重试。',
        _ => 'WebView2 初始化失败，可重试启动，或在浏览器中搜索后粘贴磁力链接。',
      });
    }
  }

  void _retry() {
    if (!_active) return;
    setState(() {
      _reading++;
      _controller = null;
      _missing = false;
      _loadFailed = false;
      _help = null;
    });
    // 页面错误时只重建页面，初始化失败时重新检测运行时和独立资料目录。
    _initialize();
  }

  Future<void> _open(Uri uri) async {
    try {
      if (await launchUrl(uri, mode: LaunchMode.externalApplication)) return;
    } on Object {
      // 不展示系统错误详情。
    }
    _showHelp('无法打开浏览器，请稍后重试。');
  }

  void _showHelp(String text) {
    if (!_active) return;
    _timeout?.cancel();
    setState(() => _help = text);
  }

  Future<void> _extract() async {
    final controller = _controller;
    if (!_active || controller == null) return;
    final round = ++_reading;
    Map<String, Object?>? pendingResults;
    var posterWaits = 0;
    try {
      for (var i = 0; i < 9 && _active && round == _reading; i++) {
        if (i > 0) {
          await Future<void>.delayed(const Duration(milliseconds: 400));
        }
        if (!_active || round != _reading) return;
        Object? raw =
            await controller.evaluateJavascript(source: seedHubSnapshotScript);
        if (!_active || round != _reading) return;
        if (raw is String) raw = jsonDecode(raw);
        if (raw is! Map) continue;
        final data = Map<String, Object?>.from(raw);
        final uri = Uri.tryParse('${data['href']}');
        if (uri == null || !SeedHub.allowsNavigation(widget.uri, uri)) break;
        if (data['state'] == 'verify') {
          _showHelp('请在下方完成 SeedHub 的站点验证，再点击「重新读取」。');
          return;
        }
        if (!SeedHub.matchesPage(widget.uri, uri)) break;
        final state = data['state'];
        if (_relay) {
          final link = SeedHub.relayMagnet(data);
          if (link != null) {
            widget.session.finish({'state': 'magnet', 'link': link.url});
            return;
          }
          if (state == 'copy' && i >= 2) {
            _showHelp('请点击网页中的「复制磁力」，再将链接粘贴到下方。');
            return;
          }
          continue;
        }
        final expected = SeedHub.page(widget.uri) == SeedPage.search
            ? 'results'
            : 'releases';
        if (state != expected) {
          if (pendingResults != null) break;
          continue;
        }
        // 只给延迟写入的地址留两轮时间，图片下载不阻塞磁力列表。
        if (state == 'results' &&
            i < 8 &&
            posterWaits < 2 &&
            SeedMovie.read(data['rows']).any((movie) => movie.poster == null)) {
          pendingResults = data;
          posterWaits++;
          continue;
        }
        // 分组计数可能先于列表出现，等候期间保留已读取的版本。
        final total = data['total'];
        if (state == 'releases' && total is int) {
          final rows = data['rows'];
          if (rows is List && rows.length < total && rows.length < 500) {
            final previous = pendingResults?['rows'];
            if (previous is! List || previous.length <= rows.length) {
              pendingResults = data;
            }
            continue;
          }
        }
        widget.session.finish(data);
        return;
      }
    } on Object {
      if (pendingResults == null && _active && round == _reading) {
        _showHelp('读取站点失败，请重新读取或粘贴磁力链接。');
        return;
      }
    }
    if (!_active || round != _reading) return;
    if (pendingResults != null) {
      widget.session.finish(pendingResults);
    } else {
      _showHelp('没有读到可用结果，请核对站点内容，或复制磁力链接后粘贴。');
    }
  }

  void _acceptPaste() {
    final link = MagnetLink.tryParse(_paste.text);
    if (link == null) {
      setState(() => _invalid = '仅支持一条有效的 magnet:?xt=urn:btih: 链接');
      return;
    }
    widget.session.finish({'state': 'magnet', 'link': link.url});
  }

  @override
  Widget build(BuildContext context) {
    final help = _help;
    final attempt = _attempt;
    bool current() => _active && attempt == _attempt;
    final web = _environment == null
        ? const SizedBox.shrink()
        : InAppWebView(
            key: ValueKey(attempt),
            webViewEnvironment: _environment,
            initialUrlRequest: URLRequest(url: WebUri(widget.uri.toString())),
            initialSettings: InAppWebViewSettings(
              useShouldOverrideUrlLoading: true,
              useOnDownloadStart: true,
              javaScriptBridgeEnabled: false,
              javaScriptCanOpenWindowsAutomatically: false,
              supportMultipleWindows: false,
              disableContextMenu: true,
              isInspectable: false,
              geolocationEnabled: false,
              allowFileAccessFromFileURLs: false,
              allowUniversalAccessFromFileURLs: false,
            ),
            onWebViewCreated: (controller) {
              if (current()) _controller = controller;
            },
            shouldOverrideUrlLoading: (_, action) async {
              final uri = Uri.tryParse('${action.request.url}');
              if (uri != null &&
                  (SeedHub.allowsNavigation(widget.uri, uri) ||
                      !action.isForMainFrame && uri.originSafeChallenge)) {
                return NavigationActionPolicy.ALLOW;
              }
              return NavigationActionPolicy.CANCEL;
            },
            onCreateWindow: (_, action) async => false,
            onDownloadStarting: (_, request) => DownloadStartResponse(
                handled: true, action: DownloadStartResponseAction.CANCEL),
            onPermissionRequest: (_, request) async => PermissionResponse(
                resources: request.resources,
                action: PermissionResponseAction.DENY),
            onLoadStart: (_, url) {
              if (!current()) return;
              _reading++;
              _loadFailed = false;
            },
            onLoadStop: (_, url) {
              if (current() && !_loadFailed) unawaited(_extract());
            },
            onReceivedError: (_, request, error) {
              if (current() && request.isForMainFrame == true) {
                _reading++;
                _loadFailed = true;
                _showHelp('SeedHub 页面加载失败，请检查网络后重新加载。');
              }
            },
            onReceivedHttpError: (_, request, response) {
              if (current() && request.isForMainFrame == true) {
                final code = response.statusCode;
                // 部分验证页面也会返回 403 或 503，保留网页供用户完成验证。
                if (code == 403 || code == 503) {
                  _showHelp('站点暂时拒绝访问。如有验证，请完成后点击「重新读取」。');
                  return;
                }
                _reading++;
                _loadFailed = true;
                _showHelp(code == 429
                    ? '站点请求过于频繁，请稍后再试。'
                    : 'SeedHub 页面加载失败，请稍后重新加载。');
              }
            },
          );
    return IgnorePointer(
        ignoring: help == null,
        child: Opacity(
            opacity: help == null ? 0 : 1,
            child: Material(
              color: Theme.of(context).colorScheme.surface,
              child: Column(children: [
                Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  child: Row(children: [
                    Expanded(
                        child: Text(help ?? '正在读取 SeedHub…',
                            maxLines: 3, overflow: TextOverflow.ellipsis)),
                    if (help != null) ...[
                      IconButton(
                          tooltip: '在浏览器中打开',
                          icon: const Icon(Icons.open_in_new),
                          onPressed: () => _open(widget.uri)),
                    ],
                    IconButton(
                        tooltip: '取消读取',
                        icon: const Icon(Icons.close),
                        onPressed: () => widget.session.finish(null)),
                  ]),
                ),
                if (help != null)
                  Wrap(spacing: 8, children: [
                    if (_missing)
                      TextButton(
                          onPressed: () => _open(Uri.parse(
                              'https://developer.microsoft.com/microsoft-edge/webview2/#download-section')),
                          child: const Text('获取 WebView2')),
                    TextButton(
                        onPressed: _retry,
                        child: Text(_environment == null ? '重试启动' : '重新加载')),
                    if (_controller != null && !_loadFailed)
                      TextButton(
                          onPressed: _extract, child: const Text('重新读取')),
                  ]),
                Expanded(
                    child: ExcludeFocus(excluding: help == null, child: web)),
                if (help != null)
                  Padding(
                      padding: const EdgeInsets.all(12),
                      child: Row(children: [
                        Expanded(
                            child: TextField(
                          controller: _paste,
                          decoration: InputDecoration(
                              hintText: '粘贴磁力链接',
                              errorText: _invalid,
                              border: const OutlineInputBorder(),
                              isDense: true),
                          onSubmitted: (_) => _acceptPaste(),
                        )),
                        const SizedBox(width: 8),
                        FilledButton(
                            onPressed: _acceptPaste, child: const Text('使用磁力')),
                      ])),
              ]),
            )));
  }

  @override
  void dispose() {
    _timeout?.cancel();
    _paste.dispose();
    super.dispose();
  }
}

extension on Uri {
  bool get originSafeChallenge =>
      scheme == 'https' &&
      port == 443 &&
      userInfo.isEmpty &&
      host == 'challenges.cloudflare.com';
}

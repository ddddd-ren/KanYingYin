import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:kanyingyin/features/resource_search/seedhub.dart';
import 'package:kanyingyin/features/resource_search/seedhub_script.dart';
import 'package:kanyingyin/modules/cloud/quark/quark_magnet.dart';
import 'package:kanyingyin/utils/app_identity.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

typedef SeedRead = Future<Map<String, Object?>?> Function(Uri uri);

/// 仅在用户搜索时初始化独立的 WebView2 资料目录，不共享网盘页面或登录环境。
class SeedSession extends ValueNotifier<Uri?> {
  SeedSession() : super(null);
  Completer<Map<String, Object?>?>? _pending;
  Future<WebViewEnvironment>? _environment;
  int generation = 0;

  Future<WebViewEnvironment> environment() => _environment ??= _create();

  Future<WebViewEnvironment> _create() async {
    try {
      final support = await getApplicationSupportDirectory();
      final dir = Directory(p.join(
          support.path, AppIdentity.storageNamespace, 'webview', 'seedhub'));
      await dir.create(recursive: true);
      return await WebViewEnvironment.create(
        settings: WebViewEnvironmentSettings(userDataFolder: dir.path),
      );
    } on Object {
      _environment = null;
      rethrow;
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
    if (environment != null) {
      unawaited(
          environment.then((env) => env.dispose()).catchError((Object _) {}));
    }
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
    _timeout = Timer(
        const Duration(seconds: 24), () => _showHelp('站点响应较慢，可以重新读取或在浏览器中查看。'));
    _initialize();
  }

  Future<void> _initialize() async {
    try {
      final env = await widget.session.environment();
      if (_active) setState(() => _environment = env);
    } on Object {
      _showHelp('未能启动 WebView2，请修复运行环境，或在浏览器中搜索后粘贴磁力链接。');
    }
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
    final web = _environment == null
        ? const SizedBox.shrink()
        : InAppWebView(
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
            onWebViewCreated: (controller) => _controller = controller,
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
            onLoadStart: (_, url) => _reading++,
            onLoadStop: (_, url) => unawaited(_extract()),
            onReceivedError: (_, request, error) {
              if (request.isForMainFrame == true) {
                _showHelp('SeedHub 连接失败，请检查网络或稍后再试。');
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
                          onPressed: () async {
                            try {
                              if (await launchUrl(widget.uri,
                                  mode: LaunchMode.externalApplication)) {
                                return;
                              }
                            } on Object {
                              // 使用原来的页面继续，避免向用户展示系统异常。
                            }
                            _showHelp('无法打开浏览器，请稍后重试。');
                          }),
                      if (_controller != null)
                        TextButton(
                            onPressed: _extract, child: const Text('重新读取')),
                    ],
                    IconButton(
                        tooltip: '取消读取',
                        icon: const Icon(Icons.close),
                        onPressed: () => widget.session.finish(null)),
                  ]),
                ),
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

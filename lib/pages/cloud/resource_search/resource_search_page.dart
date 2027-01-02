import 'dart:async';

import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kanyingyin/app/startup_landing.dart';
import 'package:kanyingyin/features/library/application/media_library_category.dart';
import 'package:kanyingyin/features/resource_search/magnet_transfers.dart';
import 'package:kanyingyin/features/resource_search/seed_artwork.dart';
import 'package:kanyingyin/features/resource_search/seedhub.dart';
import 'package:kanyingyin/features/settings/application/typed_settings.dart';
import 'package:kanyingyin/modules/cloud/cloud_source.dart';
import 'package:kanyingyin/modules/cloud/quark/quark_magnet.dart';
import 'package:kanyingyin/pages/cloud/p115/p115_directory_picker.dart';
import 'package:kanyingyin/pages/cloud/quark/quark_directory_picker.dart';
import 'package:kanyingyin/pages/cloud/resource_search/magnet_dialogs.dart';
import 'package:kanyingyin/pages/cloud/resource_search/seedhub_surface.dart';
import 'package:kanyingyin/pages/cloud/widgets/cloud_directory_picker_page.dart';
import 'package:kanyingyin/providers/cloud_library_controller.dart';
import 'package:kanyingyin/services/cloud/cloud_remote_ref.dart';
import 'package:kanyingyin/services/cloud/cloud_source_badge.dart';

part 'search_results.dart';

class ResourceSearchModule extends Module {
  @override
  void routes(r) {
    r.child('/',
        child: (_) => const StartupLanding(child: ResourceSearchPage()));
  }
}

class ResourceSearchPage extends StatefulWidget {
  const ResourceSearchPage(
      {super.key, this.controller, this.transfers, this.read, this.artwork});
  final CloudLibraryController? controller;
  final MagnetTransfers? transfers;
  final SeedRead? read;
  final SeedArtwork? artwork;

  @override
  State<ResourceSearchPage> createState() => _ResourceSearchPageState();
}

class _ResourceSearchPageState extends State<ResourceSearchPage> {
  final _query = TextEditingController();
  final _session = SeedSession();
  late final _cloud =
      widget.controller ?? Modular.get<CloudLibraryController>();
  late final _transfers = widget.transfers ?? Modular.get<MagnetTransfers>();
  late final _artwork = widget.artwork ?? Modular.get<SeedArtwork>();
  late bool _enabled = _transfers.settings.read<bool>(
    SettingBoxKey.resourceSearchEnabled,
    defaultValue: true,
  );
  List<CloudSource> _sources = [];
  CloudSource? _source;
  CloudRemoteRef? _directory;
  MediaLibraryCategory _category = MediaLibraryCategory.movie;
  bool _autoIndex = true;
  bool _loadingSources = true;
  int _generation = 0;
  String? _loading;
  String? _error;
  String _searchText = '';
  int _page = 1;
  bool _more = false;
  bool _detailOnly = false;
  List<SeedMovie> _movies = [];
  SeedMovie? _movie;
  List<SeedRelease> _releases = [];
  int? _reportedTotal;
  SeedRelease? _release;
  int? _quality;
  SizeFilter _size = SizeFilter.any;
  UpdateFilter _update = UpdateFilter.any;
  MagnetSort _sort = MagnetSort.size;
  bool _descending = true;

  List<SeedRelease> get _visible => SeedRelease.filter(
        _releases,
        quality: _quality,
        size: _size,
        update: _update,
        sort: _sort,
        descending: _descending,
      );

  @override
  void initState() {
    super.initState();
    _loadSources();
  }

  Future<void> _loadSources() async {
    final loaded = await _cloud.load();
    if (!mounted) return;
    setState(() {
      _loadingSources = false;
      _sources = loaded
          ? _cloud.sources.where(_cloud.isMagnetSourceUsable).toList()
          : [];
      final old = _source?.id;
      _source = _sources.where((s) => s.id == old).firstOrNull ??
          _sources.firstOrNull;
      _resetDirectory();
      if (!loaded) _error = '网盘来源加载失败，请检查网盘设置。';
    });
  }

  void _resetDirectory() {
    _directory =
        _source == null ? null : _transfers.directoryFor(_source!, _category);
  }

  Future<void> _pickDirectory() async {
    final source = _source;
    if (source == null) {
      await Modular.to.pushNamed('/settings/cloud-sources');
      if (mounted) await _loadSources();
      return;
    }
    final selected = await Navigator.of(context).push<List<CloudRemoteRef>>(
      MaterialPageRoute(
          builder: (_) => source.type == CloudSourceType.openList
              ? CloudDirectoryPickerPage<List<CloudRemoteRef>>(
                  title: '选择挂载的 115 保存目录',
                  root: const CloudRemoteRef(id: '/', path: '/'),
                  initialSelection: [if (_directory != null) _directory!],
                  loader: (dir) => _cloud.browseRemoteDirectories(source, dir),
                  refreshLoader: (dir) => _cloud
                      .browseRemoteDirectories(source, dir, refresh: true),
                  errorBuilder: () => _cloud.errorMessage,
                  singleSelection: true,
                  resultBuilder: (selected) => selected,
                )
              : source.type == CloudSourceType.p115
                  ? P115DirectoryPickerPage(
                      source: source,
                      controller: _cloud,
                      initialSelection: [if (_directory != null) _directory!],
                      singleSelection: true,
                    )
                  : QuarkDirectoryPickerPage(
                      source: source,
                      controller: _cloud,
                      initialSelection: [if (_directory != null) _directory!],
                      singleSelection: true,
                      title: '选择磁力转存目录',
                    )),
    );
    if (mounted && selected?.length == 1 && source.id == _source?.id) {
      setState(() => _directory = selected!.single);
    }
  }

  void _notice(String text, {bool tasks = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(text),
        action: tasks
            ? SnackBarAction(
                label: '查看任务',
                onPressed: () {
                  if (mounted) {
                    showMagnetTasks(context, _transfers, source: _source);
                  }
                })
            : null,
      ));
  }

  Future<void> _remember() async {
    final source = _source;
    final directory = _directory;
    final category = _category;
    if (source == null || directory == null) return;
    try {
      await _transfers.remember(source, category, directory);
      _notice('已将 ${directory.path} 设为${category.label}默认目录');
    } on Object {
      _notice('未能记住默认目录，本次仍可使用');
    }
  }

  void _cancel() {
    _generation++;
    _session.finish(null);
    setState(() => _loading = null);
  }

  Future<Map<String, Object?>?> _read(Uri uri, String loading) async {
    final generation = ++_generation;
    setState(() {
      _loading = loading;
      _error = null;
    });
    try {
      final result = await (widget.read ?? _session.read)(uri);
      if (!mounted || generation != _generation) return null;
      if (result?['state'] == 'magnet' && SeedHub.page(uri) != SeedPage.relay) {
        final link = MagnetLink.tryParse('${result?['link']}');
        if (link != null) _manual(link);
        return null;
      }
      return result;
    } on Object {
      if (mounted && generation == _generation) {
        setState(() => _error = '站点读取失败，请重试或直接粘贴磁力链接。');
      }
      return null;
    } finally {
      if (mounted && generation == _generation) setState(() => _loading = null);
    }
  }

  void _manual(MagnetLink link) {
    _cancel();
    final release = SeedRelease(
      name: '磁力链接 · ${link.hash.substring(0, 8)}…${link.hash.substring(34)}',
      link: link,
    );
    setState(() {
      _searchText = '';
      _query.clear();
      _movies = [];
      _movie = null;
      _more = false;
      _error = null;
      _detailOnly = true;
      _showReleases([release]);
    });
  }

  Future<void> _search({int page = 1}) async {
    final input = page == 1 ? _query.text.trim() : _searchText;
    if (input.isEmpty) {
      _notice('输入片名或粘贴磁力链接');
      return;
    }
    if (input.toLowerCase().startsWith('magnet:')) {
      final link = MagnetLink.tryParse(input);
      if (link == null) {
        _notice('请输入一条有效的 BTIH 磁力链接');
      } else {
        _manual(link);
      }
      return;
    }
    if (!_enabled) {
      _notice('站点搜索已关闭，仍可直接粘贴磁力链接');
      return;
    }
    if (input.contains('://') || input.toLowerCase().contains('magnet:')) {
      _notice('仅接受片名或磁力链接，不支持网盘分享和网页链接');
      return;
    }
    final Uri uri;
    try {
      uri = SeedHub.search(input, page: page);
    } on FormatException catch (error) {
      _notice(error.message);
      return;
    }
    final data = await _read(uri, '正在搜索 SeedHub');
    if (!mounted || data == null) return;
    final results = SeedMovie.read(data['rows']);
    setState(() {
      _searchText = input;
      _page = page;
      _more = data['more'] == true;
      _movies = results;
      _movie = null;
      _release = null;
      _releases = [];
      _detailOnly = false;
    });
    if (results.isNotEmpty && MediaQuery.sizeOf(context).width >= 1000) {
      await _chooseMovie(results.first, expand: false);
    }
  }

  void _showReleases(List<SeedRelease> list, {int? reportedTotal}) {
    _quality = null;
    _size = SizeFilter.any;
    _update = UpdateFilter.any;
    _releases = list;
    _reportedTotal = reportedTotal;
    _release = _visible.firstOrNull;
  }

  Future<void> _chooseMovie(SeedMovie movie, {bool expand = true}) async {
    setState(() {
      _movie = movie;
      _detailOnly = expand;
      if (_category != movie.category) {
        _category = movie.category;
        _resetDirectory();
      }
      _showReleases([]);
    });
    final data = await _read(movie.uri, '正在读取磁力版本');
    if (!mounted || data == null || _movie != movie) return;
    final releases = SeedRelease.read(data['rows']);
    final total = data['total'];
    setState(() => _showReleases(releases,
        reportedTotal: total is int && total >= 0 ? total : null));
  }

  Future<void> _review({bool copy = false}) async {
    final release = _release;
    if (release == null || _loading != null) return;
    if (!copy && (_source == null || _directory == null)) {
      await _pickDirectory();
      if (!mounted) return;
    }
    final source = _source;
    final directory = _directory;
    if (!copy && (source == null || directory == null)) return;
    var link = release.link;
    if (link == null && release.uri != null) {
      final data = await _read(release.uri!, '正在读取所选磁力链接');
      if (!mounted || data == null || _release != release) return;
      link = MagnetLink.tryParse('${data['link']}');
    }
    if (link == null) {
      _notice('未获得有效磁力链接，请在搜索框粘贴磁力链接');
      return;
    }
    if (copy) return copyMagnet(context, link);
    if (source == null ||
        directory == null ||
        source.id != _source?.id ||
        directory != _directory) {
      return;
    }
    final job = await reviewMagnet(context,
        transfers: _transfers,
        link: link,
        title: release.name,
        bytes: release.bytes,
        source: source,
        directory: directory,
        autoIndex: _autoIndex);
    if (job == null || !mounted) return;
    _notice(job.notice ?? '已提交到${job.providerLabel}，完成后将核对网盘文件', tasks: true);
  }

  Future<void> _toggle() async {
    try {
      await _transfers.settings
          .put(SettingBoxKey.resourceSearchEnabled, !_enabled);
      if (!mounted) return;
      _cancel();
      setState(() {
        _enabled = !_enabled;
        _error = null;
        _movies = [];
        _movie = null;
        _searchText = '';
        _showReleases([]);
      });
    } on Object {
      _notice('未能保存站点搜索设置');
    }
  }

  void _filter(VoidCallback change) {
    setState(() {
      change();
      final visible = _visible;
      if (!visible.contains(_release)) _release = visible.firstOrNull;
    });
  }

  @override
  void dispose() {
    _generation++;
    _session.dispose();
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.surface,
      child: Stack(fit: StackFit.expand, children: [
        Column(children: [
          _header(),
          const Divider(height: 1),
          if (_loading != null) const LinearProgressIndicator(minHeight: 2),
          if (_error != null)
            ListTile(
                leading: Icon(Icons.info_outline, color: colors.error),
                title: Text(_error!),
                trailing: IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => setState(() => _error = null))),
          Expanded(child: LayoutBuilder(builder: (context, constraints) {
            final wide = constraints.maxWidth >= 790;
            if (_movie == null && _movies.isEmpty && _releases.isEmpty) {
              return _empty();
            }
            if (_movies.isEmpty) return _details(false);
            if (!wide) return _detailOnly ? _details(true) : _results();
            return Row(children: [
              SizedBox(
                  width:
                      (constraints.maxWidth * .42).clamp(300, 610).toDouble(),
                  child: _results()),
              const VerticalDivider(width: 1),
              Expanded(child: _details(false)),
            ]);
          })),
        ]),
        ValueListenableBuilder<Uri?>(
            valueListenable: _session,
            builder: (context, uri, child) => uri == null
                ? const SizedBox.shrink()
                : SeedHubSurface(
                    key: ValueKey(_session.generation),
                    session: _session,
                    uri: uri)),
      ]),
    );
  }

  Widget _header() => LayoutBuilder(builder: (context, constraints) {
        final narrow = constraints.maxWidth < 670;
        final search = TextField(
          controller: _query,
          textInputAction: TextInputAction.search,
          onSubmitted: (_) => _search(),
          decoration: InputDecoration(
            prefixIcon: const Icon(Icons.search),
            suffixIcon: ValueListenableBuilder<TextEditingValue>(
              valueListenable: _query,
              builder: (_, value, child) => value.text.isEmpty
                  ? const SizedBox.shrink()
                  : IconButton(
                      tooltip: '清空',
                      onPressed: _query.clear,
                      icon: const Icon(Icons.close, size: 18)),
            ),
            hintText: _enabled ? '搜索片名或粘贴磁力链接' : '粘贴磁力链接',
            filled: true,
            fillColor: Theme.of(context)
                .colorScheme
                .surfaceContainerHighest
                .withValues(alpha: .48),
            border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(26),
                borderSide: BorderSide.none),
            isDense: true,
          ),
        );
        final controls = Row(children: [
          Expanded(child: search),
          const SizedBox(width: 8),
          if (_loading == null)
            FilledButton(
                onPressed: _search, child: Text(_enabled ? '搜索' : '识别'))
          else
            IconButton(
                tooltip: '停止读取',
                onPressed: _cancel,
                icon: const Icon(Icons.stop_circle_outlined)),
        ]);
        return Padding(
            padding: EdgeInsets.symmetric(
                horizontal: narrow ? 12 : 20, vertical: 12),
            child: Column(children: [
              Row(children: [
                Text('资源搜索',
                    style: Theme.of(context)
                        .textTheme
                        .titleLarge
                        ?.copyWith(fontWeight: FontWeight.w700)),
                if (narrow)
                  const Spacer()
                else ...[
                  const SizedBox(width: 24),
                  Expanded(child: controls),
                  const SizedBox(width: 18),
                ],
                ListenableBuilder(
                    listenable: _transfers,
                    builder: (context, child) {
                      final count =
                          _transfers.jobs.where((job) => job.stage.poll).length;
                      return TextButton.icon(
                        onPressed: () => showMagnetTasks(context, _transfers,
                            source: _source),
                        icon: Badge(
                            isLabelVisible: count > 0,
                            label: Text('$count'),
                            child: const Icon(Icons.checklist_rounded)),
                        label: const Text('转存任务'),
                      );
                    }),
                PopupMenuButton<String>(
                    tooltip: '搜索设置',
                    onSelected: (_) => _toggle(),
                    itemBuilder: (_) => [
                          CheckedPopupMenuItem(
                              value: 'enabled',
                              checked: _enabled,
                              child: const Text('启用 SeedHub 搜索'))
                        ]),
              ]),
              if (narrow) ...[const SizedBox(height: 8), controls],
            ]));
      });

  Widget _empty() {
    final colors = Theme.of(context).colorScheme;
    final message = _loading ??
        (!_enabled
            ? 'SeedHub 搜索已关闭'
            : _searchText.isEmpty
                ? '在 SeedHub 搜索作品'
                : '没有找到「$_searchText」');
    return Center(
        child: SingleChildScrollView(
      primary: false,
      padding: const EdgeInsets.all(24),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.manage_search_rounded, size: 62, color: colors.primary),
        const SizedBox(height: 14),
        Text(message,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 10),
        Text(
            _searchText.isNotEmpty && _loading == null
                ? '换个片名试试，或直接粘贴磁力链接'
                : '仅支持磁力链接，由夸克或 115 网盘下载到指定目录',
            textAlign: TextAlign.center),
        const SizedBox(height: 6),
        Text('请仅保存你有权使用的资源', style: TextStyle(color: colors.onSurfaceVariant)),
        if (!_enabled)
          TextButton(onPressed: _toggle, child: const Text('启用站点搜索')),
        if (!_loadingSources && _source == null)
          TextButton.icon(
              onPressed: _pickDirectory,
              icon: const Icon(Icons.cloud_outlined),
              label: const Text('设置夸克或 115 网盘')),
      ]),
    ));
  }

  Widget _results() => _MovieWall(
        artwork: _artwork,
        movies: _movies,
        selected: _movie,
        onSelect: _chooseMovie,
        page: _page,
        more: _more,
        onPage: (page) => _search(page: page),
      );

  String get _emptyReleaseMessage {
    if (_releases.isNotEmpty) return '没有符合筛选条件的磁力版本';
    return switch (_reportedTotal) {
      0 => '没有可用的磁力版本',
      null => '未读到磁力列表，请重新读取',
      final count => '站点显示 $count 条磁力资源，暂未读到有效链接',
    };
  }

  Widget _details(bool back) {
    final movie = _movie;
    if (movie == null && _release == null) {
      return const Center(child: Text('选择一部作品查看磁力版本'));
    }
    final visible = _visible;
    final list = visible.isEmpty
        ? SingleChildScrollView(
            primary: false,
            padding: const EdgeInsets.all(16),
            child: Column(children: [
              Text(_loading ?? _emptyReleaseMessage),
              if (_loading == null && movie != null)
                TextButton(
                  onPressed: () => _chooseMovie(movie),
                  child: const Text('重新读取'),
                ),
            ]),
          )
        : ListView.builder(
            primary: false,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            itemCount: visible.length,
            itemBuilder: (_, index) => _ReleaseRow(
              release: visible[index],
              selected: _release == visible[index],
              onTap: () => setState(() => _release = visible[index]),
            ),
          );
    if (movie == null) {
      return Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: SingleChildScrollView(
            primary: false,
            padding: const EdgeInsets.only(top: 12),
            child: Column(children: [
              _releaseHeader(),
              SizedBox(height: 70, child: list),
              _destination(),
            ]),
          ),
        ),
      );
    }
    return LayoutBuilder(builder: (context, constraints) {
      final height = constraints.maxHeight;
      final textScale = MediaQuery.textScalerOf(context).scale(14) / 14;
      final compact = height < (back ? 550 : 500) ||
          constraints.maxWidth < 380 ||
          textScale > 1.25;
      final bannerHeight = compact
          ? 104.0
          : (height * .305)
              .clamp(104, (height - (back ? 440 : 390)).clamp(104, 300))
              .toDouble();
      final panel = Column(
        key: ValueKey(movie.uri),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (back)
            Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                    onPressed: () {
                      _cancel();
                      setState(() => _detailOnly = false);
                    },
                    icon: const Icon(Icons.arrow_back),
                    label: const Text('返回搜索结果'))),
          _MovieBanner(movie: movie, height: bannerHeight, artwork: _artwork),
          _releaseHeader(),
          if (compact)
            SizedBox(
                height: visible.isEmpty
                    ? 104
                    : (visible.length * 66.0).clamp(66, 198).toDouble(),
                child: list)
          else
            Expanded(child: list),
          _destination(),
        ],
      );
      return compact
          ? SingleChildScrollView(primary: false, child: panel)
          : panel;
    });
  }

  Widget _releaseHeader() => Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 10, 6),
        child: Row(children: [
          const Icon(Icons.link, size: 21),
          const SizedBox(width: 7),
          Expanded(
              child: Text(
                  _releases.isEmpty && _reportedTotal != 0
                      ? '磁力资源'
                      : '磁力资源 · ${_visible.length}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context)
                      .textTheme
                      .titleMedium
                      ?.copyWith(fontWeight: FontWeight.bold))),
          if (_release != null)
            IconButton(
                tooltip: '复制磁力链接',
                onPressed: _loading == null ? () => _review(copy: true) : null,
                icon: const Icon(Icons.copy_outlined, size: 19)),
          if (_movie != null) ...[
            Badge(
                isLabelVisible: _quality != null ||
                    _size != SizeFilter.any ||
                    _update != UpdateFilter.any,
                child: IconButton(
                    tooltip: '筛选版本',
                    onPressed: _filters,
                    icon: const Icon(Icons.tune))),
            PopupMenuButton<MagnetSort>(
                tooltip: '排序方式',
                initialValue: _sort,
                onSelected: (s) => _filter(() => _sort = s),
                itemBuilder: (_) => [
                      for (final sort in MagnetSort.values)
                        PopupMenuItem(value: sort, child: Text(sort.label))
                    ],
                child: Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 5, vertical: 10),
                    child: Text(_sort.label))),
            IconButton(
                tooltip: _descending ? '改为升序' : '改为降序',
                onPressed: () => _filter(() => _descending = !_descending),
                icon: Icon(
                    _descending ? Icons.arrow_downward : Icons.arrow_upward,
                    size: 18)),
          ],
        ]),
      );

  Future<void> _filters() async {
    var quality = _quality;
    var size = _size;
    var update = _update;
    final qualities = _releases.map((r) => r.quality).toSet().toList()
      ..sort((a, b) => b.compareTo(a));
    final applied = await showDialog<bool>(
        context: context,
        builder: (context) => StatefulBuilder(
            builder: (context, change) => AlertDialog(
                  title: const Text('筛选磁力版本'),
                  content: SizedBox(
                      width: 430,
                      child: SingleChildScrollView(
                          child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text('清晰度'),
                          Wrap(spacing: 6, children: [
                            for (final q in <int?>[null, ...qualities])
                              ChoiceChip(
                                  label: Text(q == null
                                      ? '全部'
                                      : _releases
                                          .firstWhere((r) => r.quality == q)
                                          .qualityLabel),
                                  selected: quality == q,
                                  onSelected: (_) => change(() => quality = q)),
                          ]),
                          const SizedBox(height: 14),
                          const Text('文件大小'),
                          Wrap(spacing: 6, children: [
                            for (final s in SizeFilter.values)
                              ChoiceChip(
                                  label: Text(s.label),
                                  selected: size == s,
                                  onSelected: (_) => change(() => size = s)),
                          ]),
                          const SizedBox(height: 14),
                          const Text('更新时间'),
                          Wrap(spacing: 6, children: [
                            for (final u in UpdateFilter.values)
                              ChoiceChip(
                                  label: Text(u.label),
                                  selected: update == u,
                                  onSelected: (_) => change(() => update = u)),
                          ]),
                        ],
                      ))),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(context, false),
                        child: const Text('取消')),
                    FilledButton(
                        onPressed: () => Navigator.pop(context, true),
                        child: const Text('应用筛选')),
                  ],
                )));
    if (mounted && applied == true) {
      _filter(() {
        _quality = quality;
        _size = size;
        _update = update;
      });
    }
  }

  Widget _destination() {
    final source = _source;
    final directory = _directory;
    final connections =
        _sources.where((s) => s.type != CloudSourceType.quark).toList();
    final split = connections.length > 1;
    final through115 = source != null && source.type != CloudSourceType.quark;
    void select(CloudSource next) {
      setState(() {
        _source = next;
        _resetDirectory();
      });
    }

    final colors = Theme.of(context).colorScheme;
    return Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Divider(height: 12),
          Row(children: [
            Text('保存到', style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(width: 12),
            Expanded(
                child: source == null
                    ? const Text('选择网盘', overflow: TextOverflow.ellipsis)
                    : DropdownButtonHideUnderline(
                        child: DropdownButton<String>(
                        isExpanded: true,
                        key: const ValueKey('magnet-provider'),
                        value: split && through115 ? 'provider/115' : source.id,
                        items: [
                          for (final s in _sources)
                            if (!split || s.type == CloudSourceType.quark)
                              DropdownMenuItem(
                                  value: s.id,
                                  child: Text(_sourceLabel(s),
                                      overflow: TextOverflow.ellipsis)),
                          if (split)
                            const DropdownMenuItem(
                                value: 'provider/115', child: Text('115 网盘')),
                        ],
                        onChanged: (id) => select(split && id == 'provider/115'
                            ? connections.first
                            : _sources.firstWhere((s) => s.id == id)),
                      ))),
            const SizedBox(width: 10),
            DropdownButtonHideUnderline(
                child: DropdownButton<MediaLibraryCategory>(
              value: _category,
              onChanged: (category) => setState(() {
                _category = category!;
                _resetDirectory();
              }),
              items: [
                for (final category in MediaLibraryCategory.values)
                  DropdownMenuItem(value: category, child: Text(category.label))
              ],
            )),
          ]),
          if (split && through115)
            Row(children: [
              const Text('连接'),
              const SizedBox(width: 12),
              Expanded(
                  child: DropdownButtonHideUnderline(
                      child: DropdownButton<String>(
                key: const ValueKey('magnet-connection'),
                isExpanded: true,
                value: source.id,
                items: [
                  for (final s in connections)
                    DropdownMenuItem(
                        value: s.id,
                        child: Text(
                            s.type == CloudSourceType.openList
                                ? s.connectionName
                                : '官方直连 · ${s.name}',
                            overflow: TextOverflow.ellipsis))
                ],
                onChanged: (id) =>
                    select(connections.firstWhere((s) => s.id == id)),
              ))),
            ]),
          DecoratedBox(
              decoration: BoxDecoration(
                  color: colors.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                      color: colors.outlineVariant.withValues(alpha: .6))),
              child: Row(children: [
                const SizedBox(width: 12),
                const Icon(Icons.folder_outlined, size: 19),
                const SizedBox(width: 10),
                Expanded(
                    child: Tooltip(
                        message: directory?.path ?? '选择网盘目录',
                        child: Text(
                            directory?.path ??
                                (_loadingSources
                                    ? '读取中…'
                                    : source == null
                                        ? '未连接网盘'
                                        : '请选择目录'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis))),
                if (directory != null)
                  IconButton(
                      tooltip: '设为${_category.label}默认目录',
                      onPressed: _remember,
                      icon: const Icon(Icons.bookmark_add_outlined, size: 20)),
                TextButton(
                    onPressed: _loadingSources ? null : _pickDirectory,
                    child: Text(source == null
                        ? '网盘设置'
                        : directory == null
                            ? '选择目录'
                            : '更改目录')),
              ])),
          const SizedBox(height: 12),
          Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 10,
              runSpacing: 6,
              children: [
                InkWell(
                    onTap: () => setState(() => _autoIndex = !_autoIndex),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Checkbox(
                          value: _autoIndex,
                          onChanged: (v) =>
                              setState(() => _autoIndex = v == true)),
                      const Text('完成后自动入库'),
                      const SizedBox(width: 4),
                    ])),
                FilledButton.icon(
                  style:
                      FilledButton.styleFrom(minimumSize: const Size(150, 46)),
                  icon: const Icon(Icons.cloud_download_outlined, size: 20),
                  label: Text(source?.type == CloudSourceType.openList
                      ? '检查 115 云下载'
                      : source?.type == CloudSourceType.p115
                          ? '整包云下载'
                          : '解析并选择文件'),
                  onPressed:
                      _release == null || _loading != null || _loadingSources
                          ? null
                          : _review,
                ),
              ]),
          const SizedBox(height: 8),
          Text(
              source?.type == CloudSourceType.openList
                  ? '请选择已挂载的 115 目录。未启用云下载时，可复制磁力链接。'
                  : source?.type == CloudSourceType.p115
                      ? '115 将下载整包，无法逐文件勾选。请仅保存有权使用的资源。'
                      : '仅转存磁力链接，请确认你有权保存所选内容。',
              style: Theme.of(context).textTheme.bodySmall),
        ]));
  }

  String _sourceLabel(CloudSource source) {
    if (source.type == CloudSourceType.openList) {
      return source.openList115Label;
    }
    final provider = source.type == CloudSourceType.p115 ? '115' : '夸克';
    return source.name.contains(provider)
        ? source.name
        : '$provider · ${source.name}';
  }
}

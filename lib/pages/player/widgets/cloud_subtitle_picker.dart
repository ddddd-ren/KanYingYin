import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:kanyingyin/modules/cloud/cloud_file_entry.dart';
import 'package:kanyingyin/services/cloud/cloud_remote_ref.dart';
import 'package:kanyingyin/services/cloud/cloud_subtitle_cache.dart';
import 'package:kanyingyin/services/cloud/cloud_subtitle_session.dart';
import 'package:kanyingyin/services/local_subtitle_matcher.dart';
import 'package:path/path.dart' as p;

typedef CloudSubtitlePick = ({CloudRemoteRef? file, CloudRemoteRef? folder});

class CloudSubtitlePicker extends StatefulWidget {
  const CloudSubtitlePicker(this.session, {super.key});
  final CloudSubtitleSession session;
  @override
  State<CloudSubtitlePicker> createState() => _CloudSubtitlePickerState();
}

class _CloudSubtitlePickerState extends State<CloudSubtitlePicker> {
  CloudRemoteRef? _current;
  late Future<List<CloudFileEntry>> _entries;
  CloudSubtitleSession get _session => widget.session;

  @override
  void initState() {
    super.initState();
    _open(_session.folder(_session.directory));
  }

  void _open(CloudRemoteRef? dir, {bool refresh = false}) {
    _current = dir;
    _entries = dir == null
        ? Future.value([
            for (final root in _session.source.remoteRoots)
              CloudFileEntry(
                  id: root.id,
                  remotePath: root.path,
                  name: root.path,
                  size: 0,
                  modifiedAt: null,
                  isDirectory: true)
          ])
        : _session.browse(dir, refresh: refresh);
  }

  @override
  Widget build(BuildContext context) {
    final dir = _current;
    return AlertDialog(
      title: const Text('选择网盘字幕'),
      content: SizedBox(
        width: 560,
        height: 380,
        child: Column(children: [
          Row(children: [
            IconButton(
                tooltip: '上一级',
                icon: const Icon(Icons.arrow_upward),
                onPressed: dir == null
                    ? null
                    : () => setState(() => _open(dir.path == '/'
                        ? null
                        : _session.folder(p.posix.dirname(dir.path))))),
            Expanded(
                child: Text(dir?.path ?? '媒体库目录',
                    maxLines: 2, overflow: TextOverflow.ellipsis)),
            IconButton(
                tooltip: '刷新目录',
                icon: const Icon(Icons.refresh),
                onPressed: () => setState(() => _open(dir, refresh: true))),
          ]),
          Expanded(
              child: FutureBuilder<List<CloudFileEntry>>(
            future: _entries,
            builder: (context, snapshot) {
              if (snapshot.connectionState != ConnectionState.done) {
                return const Center(child: CircularProgressIndicator());
              }
              if (snapshot.hasError) {
                return const Center(child: Text('目录读取失败，请刷新重试'));
              }
              final entries = snapshot.requireData
                  .where((e) =>
                      e.isDirectory ||
                      LocalSubtitleMatcher.isSupportedSubtitlePath(e.name))
                  .toList()
                ..sort((a, b) => a.isDirectory == b.isDirectory
                    ? a.name.compareTo(b.name)
                    : (a.isDirectory ? -1 : 1));
              if (entries.isEmpty) {
                return const Center(child: Text('此目录下没有可用字幕'));
              }
              return ListView.builder(
                  itemCount: entries.length,
                  itemBuilder: (_, i) {
                    final entry = entries[i];
                    final ref = CloudSubtitleSession.ref(entry);
                    final tooLarge = !entry.isDirectory &&
                        entry.size > CloudSubtitleCache.limit(entry.name);
                    return ListTile(
                      leading: Icon(entry.isDirectory
                          ? Icons.folder_outlined
                          : Icons.subtitles_outlined),
                      title: Text(entry.name,
                          maxLines: 2, overflow: TextOverflow.ellipsis),
                      subtitle: tooLarge ? const Text('字幕文件过大') : null,
                      enabled: !tooLarge,
                      onTap: () {
                        if (entry.isDirectory) {
                          setState(() => _open(ref));
                        } else {
                          Navigator.pop<CloudSubtitlePick>(
                              context, (file: ref, folder: null));
                        }
                      },
                    );
                  });
            },
          )),
        ]),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context), child: const Text('取消')),
        TextButton(
            onPressed: () => Navigator.pop<CloudSubtitlePick>(
                context, (file: null, folder: null)),
            child: const Text('取消目录关联')),
        FilledButton(
            onPressed: dir == null
                ? null
                : () => Navigator.pop<CloudSubtitlePick>(
                    context, (file: null, folder: dir)),
            child: const Text('按集数关联此目录')),
      ],
    );
  }
}

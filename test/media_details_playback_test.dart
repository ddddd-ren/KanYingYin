import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter/services.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/app/bindings/history_bindings.dart';
import 'package:kanyingyin/features/history/application/playback_history_controller.dart';
import 'package:kanyingyin/features/history/application/playback_history_reader.dart';
import 'package:kanyingyin/features/history/application/playback_history_repository.dart';
import 'package:kanyingyin/features/history/domain/playback_history_entry.dart';
import 'package:kanyingyin/features/library/application/media_details_progress.dart';
import 'package:kanyingyin/features/library/application/media_watch_state.dart';
import 'package:kanyingyin/features/library/presentation/media_library_details_dialog.dart';
import 'package:kanyingyin/modules/local/local_media_index_item.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/platform/app_platform.dart';
import 'package:kanyingyin/services/cloud/cloud_media_library.dart';
import 'package:kanyingyin/theme/app_theme.dart';

class _HistoryModule extends Module {
  @override
  void binds(Injector i) => registerHistoryBindings(i);
}

MediaLibraryEpisode _episode(int n,
        {bool available = true, String? version, String? shared}) =>
    MediaLibraryEpisode.cloud(
      stableId: '${version ?? ''}e$n',
      name: '海边的来信 $n.mkv',
      sourceId: 'drive',
      sourceName: '个人网盘',
      isAvailable: available,
      remoteId: '${version ?? ''}e$n',
      remotePath: '/视频/${version ?? ''}e$n.mkv',
      seasonNumber: 1,
      episodeNumber: n,
      playbackVersionKey: version,
      sharedFromVersionLabel: shared,
    );

MediaLibrarySeries _series(
  List<MediaLibraryEpisode> episodes, {
  List<MediaLibraryVersionGroup> versions = const [],
  bool movie = false,
  bool available = true,
  String title = '潮汐以北',
}) =>
    MediaLibrarySeries(
      key: 'work',
      seriesKey: 'work',
      title: title,
      sourceKind: MediaSourceKind.cloud,
      sourceId: 'drive',
      sourceName: '个人网盘',
      isAvailable: available,
      mediaType: movie ? TmdbMediaType.movie : TmdbMediaType.tv,
      tmdbOverview: '守塔人失踪后，林遥重返故乡。一封没有署名的信，揭开了十年前的风暴。',
      tmdbReleaseDate: '2026-01-02',
      genres: const ['悬疑'],
      tmdbRating: 8.6,
      versions: versions,
      episodes: episodes,
    );

PlaybackHistoryEntry _history(int n,
        {String version = '',
        int position = 1122,
        int? minute,
        String? path,
        String sourceId = 'drive'}) =>
    PlaybackHistoryEntry(
      stableKey: '$sourceId|$version-$n',
      source: PlaybackHistorySource.cloud,
      sourceId: sourceId,
      seriesTitle: '潮汐以北',
      episodeTitle: '第 $n 集',
      mediaPath: path ?? '/视频/${version}e$n.mkv',
      remoteId: '${version}e$n',
      episodeIndex: n,
      positionSeconds: position,
      durationSeconds: 2700,
      updatedAt: DateTime(2026, 10, 11, 14, minute ?? n),
    );

Future<void> _open(
  WidgetTester tester,
  MediaLibrarySeries series, {
  List<PlaybackHistoryEntry> entries = const [],
  Future<void> Function(bool)? onFavorite,
  ValueChanged<MediaLibraryEpisode>? onPlay,
  double scale = 1,
  bool reduceMotion = false,
}) async {
  final history = PlaybackHistoryController(
    repository: PlaybackHistoryRepository(
      storage: MemoryPlaybackHistoryStorage(
          entries.map((entry) => entry.toJson()).toList()),
    ),
  );
  addTearDown(history.dispose);
  await tester.pumpWidget(MaterialApp(
    theme: AppTheme.dark(),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(
        textScaler: TextScaler.linear(scale),
        disableAnimations: reduceMotion,
      ),
      child: child!,
    ),
    home: Scaffold(
      body: Builder(
        builder: (context) => TextButton(
          onPressed: () => showMediaLibraryDetailsDialog(
            context: context,
            capabilities: AppPlatformCapabilities.windows,
            series: series,
            playbackHistory: history,
            onFavoriteChanged: onFavorite,
            onPlayEpisode: (_, episode) async => onPlay?.call(episode),
          ),
          child: const Text('查看详情'),
        ),
      ),
    ),
  ));
  await tester.tap(find.text('查看详情'));
  await tester.pumpAndSettle();
}

void main() {
  test('片库的只读历史接口与播放器共用同一个历史实例', () {
    Modular.init(_HistoryModule());
    addTearDown(Modular.destroy);
    expect(Modular.get<PlaybackHistoryReader>(),
        same(Modular.get<PlaybackHistoryController>()));
  });

  test('本地续播按播放器的文件身份核实，文件被替换后不能套用旧进度', () {
    final modified = DateTime(2026, 10, 10);
    final item = LocalMediaIndexItem(
      path: 'C:/Movies/Film.mkv',
      name: 'Film.mkv',
      parentPath: 'C:/Movies',
      sourcePath: 'C:/Movies',
      size: 3000,
      modified: modified,
      seriesName: '影片',
      indexedAt: modified,
    );
    final episode = MediaLibraryEpisode.local(
      stableId: item.id,
      name: item.name,
      localItem: item,
    );
    final entry = PlaybackHistoryEntry(
      stableKey: 'local|${item.location.stableId}',
      source: PlaybackHistorySource.local,
      sourceId: 'local',
      seriesTitle: '影片',
      episodeTitle: '影片',
      mediaPath: item.path,
      episodeIndex: 1,
      positionSeconds: 120,
      durationSeconds: 1200,
      updatedAt: modified.add(const Duration(days: 1)),
    );
    expect(MediaDetailsProgress([entry]).historyFor(episode), same(entry));
    expect(
      MediaDetailsProgress([
        entry.copyWith(
          updatedAt: modified.subtract(const Duration(days: 1)),
        )
      ]).historyFor(episode),
      isNull,
    );
    for (final watched in [true, false]) {
      final oldStates = {
        mediaWatchKeyForEpisode(episode): MediaWatchState(
          watched: watched,
          position: const Duration(minutes: 5),
          duration: const Duration(minutes: 15),
          updatedAt: modified.subtract(const Duration(hours: 2)),
        ),
      };
      expect(
        MediaDetailsProgress([], watchStates: oldStates).stateFor(episode),
        isNull,
      );
      final current = MediaDetailsProgress([entry], watchStates: oldStates);
      expect(current.stateFor(episode)?.watched, isFalse);
      expect(current.stateFor(episode)?.position, entry.resumePosition);
    }
  });

  test('按来源和路径核对未看完的真实历史，跳过已看、失联、共享与跨来源文件', () {
    final series = _series([
      _episode(1),
      _episode(2),
      _episode(3, available: false),
      _episode(4, shared: '其他版本'),
      _episode(5),
      _episode(6),
      _episode(7),
    ]);
    final progress = MediaDetailsProgress([
      _history(1),
      _history(2, position: 2695),
      _history(3),
      _history(4),
      _history(5, sourceId: 'other'),
      _history(6, path: '/other/e6.mkv'),
      _history(7),
    ], watchStates: {
      'drive|e7': MediaWatchState(
        watched: true,
        position: Duration.zero,
        duration: Duration.zero,
        updatedAt: DateTime(2026, 10, 12),
      ),
    });
    expect(progress.latest(series, series.episodes)?.episode,
        same(series.episodes.first));
    expect(
        progress.latest(
            _series(series.episodes, available: false), series.episodes),
        isNull);
    expect(
        progress.latest(series, [series.episodes.first, _episode(1)]), isNull);
    expect(
        MediaDetailsProgress([_history(1), _history(2, minute: 1)])
            .latest(series, series.episodes),
        isNull);
  });

  testWidgets('详情选择最近的有效进度，单击直接返回对应单集', (tester) async {
    final series = _series([_episode(3), _episode(4), _episode(5)]);
    final played = <MediaLibraryEpisode>[];
    await _open(tester, series,
        entries: [_history(3), _history(4), _history(5, position: 2700)],
        onPlay: played.add);
    expect(find.text('继续播放'), findsOneWidget);
    expect(find.textContaining('第 4 集  ·  已看 18:42'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNWidgets(2));
    await tester.tap(find.byKey(const ValueKey('media-details-play')));
    await tester.pumpAndSettle();
    expect(played, [series.episodes[1]]);
    expect(find.byType(Dialog), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('多版本先明确选择，同集不互借进度，不猜测下一集', (tester) async {
    final a = _episode(1, version: 'a');
    final b = _episode(1, version: 'b');
    final series = _series([
      a,
      b
    ], versions: [
      MediaLibraryVersionGroup(key: 'a', label: '版本 A', episodes: [a]),
      MediaLibraryVersionGroup(key: 'b', label: '版本 B', episodes: [b]),
    ]);
    final played = <MediaLibraryEpisode>[];
    await _open(tester, series,
        entries: [_history(1, version: 'b')], onPlay: played.add);
    expect(find.text('选择版本'), findsOneWidget);
    expect(find.text('继续播放'), findsNothing);
    await tester.tap(find.text('版本 A'));
    await tester.pumpAndSettle();
    expect(find.text('继续播放'), findsNothing);
    await tester.tap(find.text('版本 B'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('继续播放'));
    await tester.pumpAndSettle();
    expect(played, [b]);
  });

  testWidgets('没有历史可手选单集并切换资源明细，保存失败恢复收藏状态', (tester) async {
    final series = _series([_episode(1), _episode(2)]);
    final played = <MediaLibraryEpisode>[];
    var fail = true;
    await _open(tester, series, onPlay: played.add, onFavorite: (value) async {
      if (fail) throw StateError('模拟写入失败');
    });
    expect(find.text('选集'), findsOneWidget);
    await tester.tap(find.text('收藏'));
    await tester.pumpAndSettle();
    expect(find.text('收藏状态保存失败，请重试'), findsOneWidget);
    expect(find.text('已收藏'), findsNothing);
    fail = false;
    await tester.tap(find.text('收藏'));
    await tester.pumpAndSettle();
    expect(find.text('已收藏'), findsOneWidget);
    await tester.tap(find.text('资源明细'));
    await tester.pumpAndSettle();
    expect(find.text('/视频/e2.mkv'), findsOneWidget);
    await tester.tap(find.text('剧集').last);
    await tester.pumpAndSettle();
    await tester.tap(find
        .byKey(ValueKey('details-episode-${series.episodes.last.stableId}')));
    await tester.pumpAndSettle();
    expect(played, [series.episodes.last]);
  });

  testWidgets('未匹配的多文件电影明确选文件，主操作不会误播第一份', (tester) async {
    final series = _series([_episode(1), _episode(2)], movie: true);
    final played = <MediaLibraryEpisode>[];
    await _open(tester, series, entries: [_history(1)], onPlay: played.add);
    expect(find.text('剧集'), findsNothing);
    expect(find.text('继续播放'), findsNothing);
    await tester.tap(find.text('选择文件'));
    await tester.pumpAndSettle();
    expect(played, isEmpty);
    expect(find.text('e1.mkv'), findsOneWidget);
    await tester.ensureVisible(find.text('e2.mkv'));
    await tester.tap(find.text('e2.mkv'));
    await tester.pumpAndSettle();
    expect(played, [series.episodes.last]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('手选版本后没有播放历史，主操作仍然播放明确选中的单集', (tester) async {
    final a = _episode(1, version: 'a');
    final b = _episode(1, version: 'b');
    final series = _series([
      a,
      b
    ], versions: [
      MediaLibraryVersionGroup(key: 'a', label: '版本 A', episodes: [a]),
      MediaLibraryVersionGroup(key: 'b', label: '版本 B', episodes: [b]),
    ]);
    final played = <MediaLibraryEpisode>[];
    await _open(tester, series, onPlay: played.add);
    await tester.tap(find.text('版本 B'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('media-details-play')));
    await tester.pumpAndSettle();
    expect(played, [b]);
  });

  testWidgets('窄窗双倍字号无图离线电影保留可读信息，不显示剧集和播放', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await _open(
        tester,
        _series([_episode(1)],
            movie: true, available: false, title: '标题很长的电影名称' * 10),
        scale: 2,
        reduceMotion: true);
    expect(find.text('剧集'), findsNothing);
    expect(find.byKey(const ValueKey('media-details-play')), findsNothing);
    expect(find.text('来源暂不可用，请恢复来源后刷新'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
  });
}

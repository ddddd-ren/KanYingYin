import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/bean/widget/glass_surface.dart';
import 'package:kanyingyin/features/library/application/media_library_category.dart';
import 'package:kanyingyin/features/library/presentation/immersive_media_card.dart';
import 'package:kanyingyin/features/library/presentation/media_category_page.dart';
import 'package:kanyingyin/modules/local/local_media_index_item.dart';
import 'package:kanyingyin/modules/media/media_name_analysis.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/platform/app_platform.dart';
import 'package:kanyingyin/services/cloud/cloud_media_library.dart';
import 'package:kanyingyin/features/library/application/media_library_user_state.dart';
import 'package:kanyingyin/features/library/application/media_watch_state.dart';
import 'package:kanyingyin/widgets/cloud_poster_image.dart';

void main() {
  testWidgets('电视剧分类排除已识别动漫和综艺', (tester) async {
    final anime = _series(
      key: 'local|anime',
      title: '已识别动漫',
      sourceKind: MediaSourceKind.local,
      sourceId: 'local',
      sourceName: '本地',
      mediaType: TmdbMediaType.tv,
      genres: const ['动画'],
    );
    final variety = _series(
      key: 'quark|show',
      title: '周末舞台',
      sourceKind: MediaSourceKind.cloud,
      sourceId: 'quark',
      sourceName: '夸克网盘',
      mediaType: TmdbMediaType.tv,
      genres: const ['真人秀'],
    );
    await tester.pumpWidget(MaterialApp(
      home: MediaCategoryPage(
        category: MediaLibraryCategory.tvSeries,
        initialize: () async {},
        libraryProvider: () => CloudMediaLibrary(
          series: [anime, variety],
          filters: const [MediaLibrarySourceFilter('all', '全部', null)],
        ),
        onPlayEpisode: (_, __) async {},
        observeLibrary: false,
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.byType(ImmersiveMediaCard), findsNothing);
  });

  testWidgets('综艺聚合本地和网盘，可搜索、筛选来源、查看人工分类和播放所选集', (tester) async {
    final local = _series(
        key: 'local|talk',
        title: '周末访谈',
        sourceKind: MediaSourceKind.local,
        sourceId: 'local',
        sourceName: '本地',
        mediaType: TmdbMediaType.tv,
        genres: const ['Talk']);
    final show = _series(
        key: 'cloud|show',
        title: '周末舞台',
        sourceKind: MediaSourceKind.cloud,
        sourceId: 'cloud',
        sourceName: '网盘',
        mediaType: TmdbMediaType.tv,
        seasonNumber: 2,
        extraEpisodes: [
          MediaLibraryEpisode.cloud(
              stableId: 'show-2',
              name: '第二季第二集',
              sourceId: 'cloud',
              sourceName: '网盘',
              isAvailable: true,
              remoteId: 'episode2',
              remotePath: '/综艺/周末舞台/S02E02.mkv',
              seasonNumber: 2,
              episodeNumber: 2),
        ]);
    final drama = _series(
        key: 'cloud|drama',
        title: '普通剧集',
        sourceKind: MediaSourceKind.cloud,
        sourceId: 'cloud',
        sourceName: '网盘',
        mediaType: TmdbMediaType.tv);
    final library = CloudMediaLibrary(series: [
      local,
      show,
      drama
    ], filters: const [
      MediaLibrarySourceFilter('all', '全部', null),
      MediaLibrarySourceFilter('local', '本地', MediaSourceKind.local),
      MediaLibrarySourceFilter('cloud', '网盘', MediaSourceKind.cloud),
    ]);
    MediaLibraryEpisode? played;
    await tester.pumpWidget(MaterialApp(
      home: MediaCategoryPage(
        category: MediaLibraryCategory.variety,
        initialize: () async {},
        libraryProvider: () => library,
        userStatesProvider: () => {
          show.key: const MediaLibraryUserState(
              favorite: true, categoryOverride: ['综艺']),
        },
        onPlayEpisode: (_, episode) async => played = episode,
        observeLibrary: false,
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.byType(ImmersiveMediaCard), findsNWidgets(2));
    expect(find.text(drama.title), findsNothing);
    final search = find.byKey(const ValueKey('media-category-search'));
    await tester.enterText(search, '访谈');
    await tester.pump(const Duration(milliseconds: 280));
    await tester.pumpAndSettle();
    expect(find.text(local.title), findsOneWidget);
    expect(find.text(show.title), findsNothing);
    await tester.enterText(search, '');
    await tester
        .tap(find.byKey(const ValueKey('media-category-source-filter')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('网盘').last);
    await tester.pumpAndSettle();
    final card = find.byType(ImmersiveMediaCard);
    expect(tester.widget<ImmersiveMediaCard>(card).title, show.title);
    await tester.tap(find.byTooltip('媒体操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('媒体详情'));
    await tester.pumpAndSettle();
    final details = find.byKey(const ValueKey('media-details-dialog'));
    expect(find.descendant(of: details, matching: find.text('综艺')),
        findsOneWidget);
    expect(
        find.descendant(of: details, matching: find.text('电视剧')), findsNothing);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    await tester.tap(card);
    await tester.pumpAndSettle();
    await tester.tap(find.text('第二季第二集'));
    await tester.pumpAndSettle();
    expect(played, same(show.episodes.last));
  });

  for (final category in MediaLibraryCategory.values) {
    testWidgets('${category.label}移除状态筛选和分类检查并保留搜索刷新', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: MediaCategoryPage(
          category: category,
          initialize: () async {},
          libraryProvider: () => const CloudMediaLibrary(
            series: [],
            filters: [MediaLibrarySourceFilter('all', '全部', null)],
          ),
          onPlayEpisode: (_, __) async {},
          observeLibrary: false,
        ),
      ));
      await tester.pumpAndSettle();

      expect(find.byType(ChoiceChip), findsNothing);
      expect(find.byTooltip('检查分类'), findsNothing);
      expect(find.byKey(const ValueKey('media-classification-menu')),
          findsNothing);
      expect(
          find.byKey(const ValueKey('media-category-search')), findsOneWidget);
      expect(find.byKey(const ValueKey('media-category-source-filter')),
          findsOneWidget);
      expect(find.byTooltip('刷新分类'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  for (final (title, season) in const [
    ('光阴之外', 1),
    ('光阴之外 第 2 季', 2),
  ]) {
    testWidgets('动漫分类悬停时保留原片名和已有季号：$title', (tester) async {
      final series = _series(
        key: 'quark|source-title',
        title: title,
        sourceKind: MediaSourceKind.cloud,
        sourceId: 'quark',
        sourceName: '夸克网盘',
        mediaType: TmdbMediaType.tv,
        genres: const ['动画'],
        seasonNumber: season,
      );
      await tester.pumpWidget(MaterialApp(
        home: MediaCategoryPage(
          category: MediaLibraryCategory.anime,
          initialize: () async {},
          libraryProvider: () => CloudMediaLibrary(
            series: [series],
            filters: const [MediaLibrarySourceFilter('all', '全部', null)],
          ),
          onPlayEpisode: (_, __) async {},
          observeLibrary: false,
          capabilities: AppPlatformCapabilities.windows,
        ),
      ));
      await tester.pumpAndSettle();

      final card = find.byType(ImmersiveMediaCard);
      final overlay = find.descendant(
        of: card,
        matching: find.byKey(const ValueKey('poster-overlay')),
      );
      expect(tester.widget<AnimatedOpacity>(overlay).opacity, 0);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(tester.getCenter(card));
      await tester.pumpAndSettle();

      expect(tester.widget<AnimatedOpacity>(overlay).opacity, 1);
      expect(tester.widget<ImmersiveMediaCard>(card).title, title);
      expect(find.descendant(of: overlay, matching: find.text(title)),
          findsOneWidget);
      expect(tester.getRect(find.byKey(const ValueKey('poster-surface'))).top,
          tester.getRect(card).top - 4);
      final grid = tester.widget<GridView>(find.byType(GridView));
      expect(
          (grid.gridDelegate as SliverGridDelegateWithMaxCrossAxisExtent)
              .maxCrossAxisExtent,
          280);
      expect(find.text('$title S0$season'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('详情打开期间来源改名后立即显示新名且播放使用当前作品', (tester) async {
    final notifier = ChangeNotifier();
    addTearDown(notifier.dispose);
    MediaLibrarySeries current = _series(
      key: 'source|details-refresh',
      title: '旧来源剧名',
      sourceKind: MediaSourceKind.cloud,
      sourceId: 'source',
      sourceName: '来源',
      mediaType: TmdbMediaType.movie,
    );
    MediaLibrarySeries? played;
    var sourceExists = true;
    await tester.pumpWidget(MaterialApp(
      home: MediaCategoryPage(
        category: MediaLibraryCategory.movie,
        initialize: () async {},
        libraryProvider: () => CloudMediaLibrary(
          series: sourceExists ? [current] : [],
          filters: const [MediaLibrarySourceFilter('all', '全部', null)],
        ),
        libraryListenable: notifier,
        onPlayEpisode: (series, _) async => played = series,
        observeLibrary: false,
        capabilities: AppPlatformCapabilities.android,
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(ImmersiveMediaCard));
    await tester.pumpAndSettle();
    final dialog = find.byKey(const ValueKey<String>('media-details-dialog'));
    expect(find.descendant(of: dialog, matching: find.text('旧来源剧名')),
        findsOneWidget);

    current = _series(
      key: 'source|details-refresh',
      title: '光阴之外',
      sourceKind: MediaSourceKind.cloud,
      sourceId: 'source',
      sourceName: '来源',
      mediaType: TmdbMediaType.movie,
    );
    notifier.notifyListeners();
    await tester.pumpAndSettle();
    expect(find.descendant(of: dialog, matching: find.text('光阴之外')),
        findsOneWidget);
    expect(find.descendant(of: dialog, matching: find.text('旧来源剧名')),
        findsNothing);
    sourceExists = false;
    notifier.notifyListeners();
    await tester.pumpAndSettle();
    expect(find.descendant(of: dialog, matching: find.text('光阴之外')),
        findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '播放'));
    await tester.pumpAndSettle();
    expect(played, same(current));
    expect(tester.takeException(), isNull);
  });

  testWidgets('选集打开期间继承新剧名单集名并保留所选版本', (tester) async {
    final notifier = ChangeNotifier();
    addTearDown(notifier.dispose);
    MediaLibrarySeries series(String title, {bool reverseVersions = false}) {
      final episodes = [
        for (final version in ['a', 'b'])
          MediaLibraryEpisode.cloud(
            stableId: 'episode-$version',
            name: '$title 来源版本 $version',
            sourceId: 'source',
            sourceName: '来源',
            isAvailable: true,
            remoteId: 'episode-$version',
            remotePath: '/work/$version.mkv',
            playbackVersionKey: version,
          ),
      ];
      final versions = [
        for (var index = 0; index < episodes.length; index++)
          MediaLibraryVersionGroup(
            key: ['a', 'b'][index],
            label: ['版本 A', '版本 B'][index],
            episodes: [episodes[index]],
          ),
      ];
      return MediaLibrarySeries(
        key: 'work',
        seriesKey: 'work',
        title: title,
        sourceKind: MediaSourceKind.cloud,
        sourceId: 'source',
        sourceName: '来源',
        isAvailable: true,
        mediaType: TmdbMediaType.tv,
        genres: const ['剧情'],
        tmdbMetadata: TmdbMetadata(
          id: 77,
          mediaType: TmdbMediaType.tv,
          title: title,
          language: 'zh-CN',
          matchedAt: DateTime.utc(2026, 10, 11),
          matchConfidence: 1,
          genres: const ['剧情'],
        ),
        episodes: episodes,
        versions: reverseVersions ? versions.reversed.toList() : versions,
      );
    }

    var current = series('旧来源剧名');
    var sourceExists = true;
    MediaLibrarySeries? playedSeries;
    MediaLibraryEpisode? playedEpisode;
    await tester.pumpWidget(MaterialApp(
      home: MediaCategoryPage(
        category: MediaLibraryCategory.tvSeries,
        initialize: () async {},
        libraryProvider: () => CloudMediaLibrary(
          series: sourceExists ? [current] : [],
          filters: const [MediaLibrarySourceFilter('all', '全部', null)],
        ),
        libraryListenable: notifier,
        onPlayEpisode: (series, episode) async {
          playedSeries = series;
          playedEpisode = episode;
        },
        observeLibrary: false,
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(ImmersiveMediaCard));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ChoiceChip, '版本 B'));
    await tester.pumpAndSettle();
    expect(find.text('旧来源剧名 来源版本 b'), findsOneWidget);

    current = series('光阴之外', reverseVersions: true);
    notifier.notifyListeners();
    await tester.pumpAndSettle();
    final sheet = find
        .byKey(const ValueKey<String>('media-category-episode-focus-group'));
    expect(find.descendant(of: sheet, matching: find.text('光阴之外')),
        findsOneWidget);
    expect(find.text('光阴之外 来源版本 b'), findsOneWidget);
    expect(
        tester
            .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, '版本 B'))
            .selected,
        isTrue);
    sourceExists = false;
    notifier.notifyListeners();
    await tester.pumpAndSettle();
    expect(find.text('光阴之外 来源版本 b'), findsOneWidget);
    await tester.tap(find.text('光阴之外 来源版本 b'));
    await tester.pumpAndSettle();
    expect(playedSeries, same(current));
    expect(playedEpisode, same(current.versions.first.episodes.single));
    expect(tester.takeException(), isNull);
  });

  testWidgets('整页海报共用一次进度读取，替换后的文件不继承旧进度', (tester) async {
    final movies = List.generate(
        8,
        (i) => _series(
            key: 'local|$i',
            title: '电影$i',
            sourceKind: MediaSourceKind.local,
            sourceId: 'local',
            sourceName: '本地',
            mediaType: TmdbMediaType.movie));
    final library = CloudMediaLibrary(
        series: movies,
        filters: const [MediaLibrarySourceFilter('all', '全部', null)]);
    final states = {
      for (final (i, movie) in movies.indexed)
        mediaWatchKeyForEpisode(movie.episodes.single): MediaWatchState(
          watched: true,
          position: Duration.zero,
          duration: Duration.zero,
          updatedAt: DateTime.utc(2026, 8, i == 0 ? 4 : 6),
        ),
    };
    var builds = 0;
    var reads = 0;
    await tester.pumpWidget(MaterialApp(
        home: MediaCategoryPage(
      category: MediaLibraryCategory.movie,
      initialize: () async {},
      libraryProvider: () {
        builds++;
        return library;
      },
      observeLibrary: false,
      watchStatesProvider: () {
        reads++;
        return states;
      },
      onPlayEpisode: (_, __) async {},
    )));
    await tester.pumpAndSettle();
    final cards =
        tester.widgetList<ImmersiveMediaCard>(find.byType(ImmersiveMediaCard));
    expect(cards.length, greaterThan(2));
    expect(reads, builds);
    expect(cards.firstWhere((card) => card.title == '电影0').watchProgress, 0);
    expect(cards.firstWhere((card) => card.title == '电影1').watchProgress, 1);
    expect(mediaSeriesWatched(movies.first, states), isFalse);
    expect(mediaSeriesWatched(movies.last, states), isTrue);
  });

  testWidgets('移除筛选后仍可标记已看并刷新卡片进度', (tester) async {
    final movie = _series(
        key: 'local|done',
        title: '待看电影',
        sourceKind: MediaSourceKind.local,
        sourceId: 'local',
        sourceName: '本地',
        mediaType: TmdbMediaType.movie);
    final states = <String, MediaWatchState>{};
    await tester.pumpWidget(MaterialApp(
        home: MediaCategoryPage(
      category: MediaLibraryCategory.movie,
      initialize: () async {},
      libraryProvider: () => CloudMediaLibrary(
          series: [movie],
          filters: const [MediaLibrarySourceFilter('all', '全部', null)]),
      onPlayEpisode: (_, __) async {},
      observeLibrary: false,
      watchStatesProvider: () => states,
      onWatchedChanged: (episodes, watched) async {
        for (final e in episodes) {
          states[mediaWatchKeyForEpisode(e)] = MediaWatchState(
              watched: watched,
              position: Duration.zero,
              duration: Duration.zero,
              updatedAt: DateTime.now());
        }
      },
    )));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('媒体操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('标记已看'));
    await tester.pumpAndSettle();
    expect(states.values.single.watched, isTrue);
    expect(
        tester
            .widget<ImmersiveMediaCard>(find.byType(ImmersiveMediaCard))
            .watchProgress,
        1);
    expect(find.widgetWithText(ChoiceChip, '未看'), findsNothing);
    expect(find.byType(ImmersiveMediaCard), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets('分类页只显示类型匹配的待关联项并显示作品名', (tester) async {
    const oldTvKey = 'quark-old|tmdb|tv|300668';
    const oldMovieKey = 'drive-old|tmdb|movie|701';
    const unknownKey = 'legacy-record-without-type';
    final targetTv = _series(
        key: 'current-quark|tmdb|tv|300668|season:0',
        title: '目标电视剧',
        sourceKind: MediaSourceKind.cloud,
        sourceId: 'current-quark',
        sourceName: '夸克网盘',
        mediaType: TmdbMediaType.tv,
        tmdbId: 300668);
    final targetMovie = _series(
      key: 'current-drive|tmdb|movie|701',
      title: '目标电影',
      sourceKind: MediaSourceKind.cloud,
      sourceId: 'current-drive',
      sourceName: '本地网盘',
      mediaType: TmdbMediaType.movie,
      tmdbId: 701,
    );
    final states = {
      oldTvKey: const MediaLibraryUserState(favorite: true),
      oldMovieKey: const MediaLibraryUserState(watchLater: true),
      unknownKey: const MediaLibraryUserState(favorite: true),
    };
    final linked = <String>[];
    await tester.pumpWidget(MaterialApp(
        home: MediaCategoryPage(
      category: MediaLibraryCategory.tvSeries,
      initialize: () async {},
      libraryProvider: () => CloudMediaLibrary(
          series: [targetTv, targetMovie],
          filters: const [MediaLibrarySourceFilter('all', '全部', null)]),
      onPlayEpisode: (_, __) async {},
      observeLibrary: false,
      userStatesProvider: () => states,
      onRelinkUserState: (old, target) async {
        linked.addAll([old, target]);
      },
    )));
    await tester.pumpAndSettle();
    expect(find.text('1 项收藏/待看记录待关联'), findsOneWidget);
    await tester.tap(find.text('1 项收藏/待看记录待关联'));
    await tester.pumpAndSettle();
    final pendingDialog = find.byType(SimpleDialog);
    expect(
      find.descendant(of: pendingDialog, matching: find.text('目标电视剧')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: pendingDialog, matching: find.text(oldTvKey)),
      findsNothing,
    );
    expect(
      find.descendant(of: pendingDialog, matching: find.textContaining('收藏')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: pendingDialog,
        matching: find.textContaining('历史来源未知'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: pendingDialog,
        matching: find.textContaining('保存时间未知'),
      ),
      findsOneWidget,
    );
    await tester.tap(find.descendant(
      of: pendingDialog,
      matching: find.text('目标电视剧'),
    ));
    await tester.pumpAndSettle();
    final targetDialog = find.byType(SimpleDialog);
    expect(
      find.descendant(of: targetDialog, matching: find.text('目标电影')),
      findsNothing,
    );
    await tester.tap(find.descendant(
      of: targetDialog,
      matching: find.textContaining('目标电视剧 · 夸克网盘'),
    ));
    await tester.pumpAndSettle();
    expect(linked, [oldTvKey, targetTv.key]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('旧电视剧收藏匹配到综艺后可在综艺中关联，已人工确认的分类优先', (tester) async {
    final target = _series(
        key: 'local|tmdb|tv|42',
        title: '周末舞台',
        sourceKind: MediaSourceKind.local,
        sourceId: 'local',
        sourceName: '本地',
        mediaType: TmdbMediaType.tv,
        tmdbId: 42,
        genres: ['真人秀']);
    final origin = MediaLibraryUserStateOrigin(
        title: target.title,
        category: '电视剧',
        sourceId: 'old',
        sourceName: '原网盘',
        savedAt: DateTime.utc(2026));
    final states = {
      'old|tmdb|tv|42': MediaLibraryUserState(favorite: true, origin: origin),
      'edited': MediaLibraryUserState(
          watchLater: true, origin: origin, categoryOverride: ['综艺']),
      'drama': MediaLibraryUserState(
          favorite: true,
          mediaIds: [target.episodes.single.stableId],
          origin: origin,
          categoryOverride: ['电视剧']),
    };
    Widget page(MediaLibraryCategory category) => MaterialApp(
          home: MediaCategoryPage(
            category: category,
            initialize: () async {},
            libraryProvider: () => CloudMediaLibrary(
                series: [target],
                filters: const [MediaLibrarySourceFilter('all', '全部', null)]),
            onPlayEpisode: (_, __) async {},
            observeLibrary: false,
            userStatesProvider: () => states,
            onRelinkUserState: (_, __) async {},
          ),
        );
    await tester.pumpWidget(page(MediaLibraryCategory.variety));
    await tester.pumpAndSettle();
    expect(find.text('2 项收藏/待看记录待关联'), findsOneWidget);
    await tester.pumpWidget(page(MediaLibraryCategory.tvSeries));
    await tester.pumpAndSettle();
    expect(find.text('1 项收藏/待看记录待关联'), findsOneWidget);
    expect(origin.category, '电视剧');
  });

  testWidgets('明确标记为电影的旧记录不被媒体ID关联误判为电视剧', (tester) async {
    const oldMovieKey = 'quark-1784431606717013|tmdb|movie|300668';
    final targetTv = _series(
      key: 'current-quark|tmdb|tv|300668|season:0',
      title: '不应显示的电视剧名',
      sourceKind: MediaSourceKind.cloud,
      sourceId: 'current-quark',
      sourceName: '夸克网盘',
      mediaType: TmdbMediaType.tv,
      tmdbId: 300668,
    );
    final states = {
      oldMovieKey: MediaLibraryUserState(
        favorite: true,
        mediaIds: [targetTv.episodes.single.stableId],
      ),
    };
    final library = CloudMediaLibrary(
      series: [targetTv],
      filters: const [MediaLibrarySourceFilter('all', '全部', null)],
    );

    Widget page(MediaLibraryCategory category) => MaterialApp(
          home: MediaCategoryPage(
            category: category,
            initialize: () async {},
            libraryProvider: () => library,
            onPlayEpisode: (_, __) async {},
            observeLibrary: false,
            userStatesProvider: () => states,
            onRelinkUserState: (_, __) async {},
          ),
        );

    await tester.pumpWidget(page(MediaLibraryCategory.tvSeries));
    await tester.pumpAndSettle();
    expect(find.textContaining('待关联'), findsNothing);

    await tester.pumpWidget(page(MediaLibraryCategory.movie));
    await tester.pumpAndSettle();
    expect(find.text('1 项收藏/待看记录待关联'), findsOneWidget);
    await tester.tap(find.text('1 项收藏/待看记录待关联'));
    await tester.pumpAndSettle();

    final pendingDialog = find.byType(SimpleDialog);
    expect(
      find.descendant(
        of: pendingDialog,
        matching: find.text('不应显示的电视剧名'),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: pendingDialog,
        matching: find.text('片名暂不可用'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(of: pendingDialog, matching: find.text(oldMovieKey)),
      findsNothing,
    );
    expect(
      find.descendant(
        of: pendingDialog,
        matching: find.textContaining('电影'),
      ),
      findsOneWidget,
    );
    await tester.tap(find.descendant(
      of: pendingDialog,
      matching: find.text('片名暂不可用'),
    ));
    await tester.pumpAndSettle();
    expect(
      find.text('没有符合此类型的作品，请到“我的片库”选择目标'),
      findsOneWidget,
    );
    expect(find.text('不应显示的电视剧名'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('类型未知的旧记录只在我的片库显示并标明来源未知', (tester) async {
    const oldKey = 'legacy-record-without-type';
    final states = {
      oldKey: const MediaLibraryUserState(favorite: true),
    };
    final library = CloudMediaLibrary(
      series: [
        _series(
          key: 'current-movie',
          title: '当前电影',
          sourceKind: MediaSourceKind.cloud,
          sourceId: 'current',
          sourceName: '夸克网盘',
          mediaType: TmdbMediaType.movie,
        ),
      ],
      filters: const [MediaLibrarySourceFilter('all', '全部', null)],
    );
    Widget page(MediaLibraryCategory? category) => MaterialApp(
          home: MediaCategoryPage(
            category: category,
            initialize: () async {},
            libraryProvider: () => library,
            onPlayEpisode: (_, __) async {},
            observeLibrary: false,
            userStatesProvider: () => states,
            onRelinkUserState: (_, __) async {},
          ),
        );

    await tester.pumpWidget(page(MediaLibraryCategory.movie));
    await tester.pumpAndSettle();
    expect(find.textContaining('待关联'), findsNothing);

    await tester.pumpWidget(page(null));
    await tester.pumpAndSettle();
    await tester.tap(find.text('1 项待关联记录'));
    await tester.pumpAndSettle();
    final pendingDialog = find.byType(SimpleDialog);
    expect(
      find.descendant(
        of: pendingDialog,
        matching: find.textContaining('历史来源未知'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: pendingDialog,
        matching: find.textContaining('保存时间未知'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(of: pendingDialog, matching: find.textContaining('收藏')),
      findsOneWidget,
    );
    expect(find.text(oldKey), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('取消目标作品选择会保留待关联状态', (tester) async {
    const oldKey = 'old-source|series|旧片名';
    final states = {
      oldKey: const MediaLibraryUserState(favorite: true),
    };
    var relinked = false;
    await tester.pumpWidget(MaterialApp(
      home: MediaCategoryPage(
        category: null,
        initialize: () async {},
        libraryProvider: () => CloudMediaLibrary(
          series: [
            _series(
              key: 'current|movie',
              title: '当前电影',
              sourceKind: MediaSourceKind.cloud,
              sourceId: 'current',
              sourceName: '夸克网盘',
              mediaType: TmdbMediaType.movie,
            ),
          ],
          filters: const [MediaLibrarySourceFilter('all', '全部', null)],
        ),
        onPlayEpisode: (_, __) async {},
        observeLibrary: false,
        userStatesProvider: () => states,
        onRelinkUserState: (_, __) async => relinked = true,
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('1 项待关联记录'));
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(
      of: find.byType(SimpleDialog),
      matching: find.text('旧片名'),
    ));
    await tester.pumpAndSettle();
    expect(find.text('当前电影 · 夸克网盘 · 1 个视频'), findsOneWidget);

    Navigator.of(tester.element(find.byType(SimpleDialog))).pop();
    await tester.pumpAndSettle();

    expect(relinked, isFalse);
    expect(states[oldKey]?.favorite, isTrue);
    expect(find.text('1 项待关联记录'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('云媒体库快照通知后分类页立即刷新', (tester) async {
    final notifier = ChangeNotifier();
    addTearDown(notifier.dispose);
    final cloudMovie = _series(
      key: 'cloud|refresh',
      title: '待刷新电影',
      sourceKind: MediaSourceKind.cloud,
      sourceId: 'quark',
      sourceName: '夸克网盘',
      mediaType: TmdbMediaType.movie,
    );
    var currentLibrary = CloudMediaLibrary(
      series: <MediaLibrarySeries>[cloudMovie],
      filters: const <MediaLibrarySourceFilter>[
        MediaLibrarySourceFilter('all', '全部', null),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: MediaCategoryPage(
          category: MediaLibraryCategory.movie,
          initialize: () async {},
          libraryProvider: () => currentLibrary,
          libraryListenable: notifier,
          onPlayEpisode: (_, __) async {},
          observeLibrary: false,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('待刷新电影'), findsOneWidget);

    currentLibrary = const CloudMediaLibrary(
      series: <MediaLibrarySeries>[],
      filters: <MediaLibrarySourceFilter>[
        MediaLibrarySourceFilter('all', '全部', null),
      ],
    );
    notifier.notifyListeners();
    await tester.pump();

    expect(find.text('待刷新电影'), findsNothing);
  });

  testWidgets('分类页仅网盘资源使用统一海报组件', (tester) async {
    final local = _series(
      key: 'local|tv',
      title: '本地电视剧',
      sourceKind: MediaSourceKind.local,
      sourceId: 'local',
      sourceName: '本地',
      mediaType: TmdbMediaType.tv,
      posterUrl: '/local.jpg',
    );
    final cloud = _series(
      key: 'cloud|tv',
      title: '网盘电视剧',
      sourceKind: MediaSourceKind.cloud,
      sourceId: 'cloud',
      sourceName: '网盘',
      mediaType: TmdbMediaType.tv,
      posterCachePath: r'C:\cache\cloud.jpg',
      posterUrl: '/cloud.jpg',
    );

    await tester.pumpWidget(
      MaterialApp(
        home: MediaCategoryPage(
          category: MediaLibraryCategory.tvSeries,
          initialize: () async {},
          libraryProvider: () => CloudMediaLibrary(
            series: <MediaLibrarySeries>[local, cloud],
            filters: const <MediaLibrarySourceFilter>[
              MediaLibrarySourceFilter('all', '全部', null),
            ],
          ),
          onPlayEpisode: (_, __) async {},
          observeLibrary: false,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.descendant(
        of: find.byKey(
          const ValueKey<String>('media-category-card-cloud|tv'),
        ),
        matching: find.byType(CloudPosterImage),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(
          const ValueKey<String>('media-category-card-local|tv'),
        ),
        matching: find.byType(CloudPosterImage),
      ),
      findsNothing,
    );
  });

  testWidgets('电影入口只显示电影并可按来源筛选和打开', (tester) async {
    final localMovie = _series(
      key: 'local|movie',
      title: '本地电影',
      sourceKind: MediaSourceKind.local,
      sourceId: 'local',
      sourceName: '本地',
      mediaType: TmdbMediaType.movie,
    );
    final cloudMovie = _series(
      key: 'quark|movie',
      title: '网盘电影',
      sourceKind: MediaSourceKind.cloud,
      sourceId: 'quark',
      sourceName: '夸克网盘',
      mediaType: TmdbMediaType.movie,
    );
    final tv = _series(
      key: 'quark|tv',
      title: '网盘电视剧',
      sourceKind: MediaSourceKind.cloud,
      sourceId: 'quark',
      sourceName: '夸克网盘',
      mediaType: TmdbMediaType.tv,
    );
    MediaLibraryEpisode? played;

    await tester.pumpWidget(
      MaterialApp(
        home: MediaCategoryPage(
          category: MediaLibraryCategory.movie,
          initialize: () async {},
          libraryProvider: () => CloudMediaLibrary(
            series: <MediaLibrarySeries>[localMovie, cloudMovie, tv],
            filters: const <MediaLibrarySourceFilter>[
              MediaLibrarySourceFilter('all', '全部', null),
              MediaLibrarySourceFilter(
                'local',
                '本地',
                MediaSourceKind.local,
              ),
              MediaLibrarySourceFilter(
                'quark',
                '夸克网盘',
                MediaSourceKind.cloud,
              ),
            ],
          ),
          onPlayEpisode: (series, episode) async => played = episode,
          observeLibrary: false,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey<String>('media-category-title')),
      findsOneWidget,
    );
    expect(find.text('本地电影'), findsOneWidget);
    expect(find.text('网盘电影'), findsOneWidget);
    expect(find.text('网盘电视剧'), findsNothing);

    await tester.tap(
      find.byKey(const ValueKey<String>('media-category-source-filter')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('夸克网盘').last);
    await tester.pumpAndSettle();

    expect(find.text('本地电影'), findsNothing);
    expect(find.text('网盘电影'), findsOneWidget);
    await tester.tap(
      find.byKey(
        const ValueKey<String>('media-category-card-quark|movie'),
      ),
    );
    await tester.pumpAndSettle();
    expect(played?.stableId, cloudMovie.episodes.single.stableId);
  });

  testWidgets('窄屏下较长的网盘来源名称不会挤出分类页头部', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final cloudMovie = _series(
      key: 'quark|movie',
      title: '网盘电影',
      sourceKind: MediaSourceKind.cloud,
      sourceId: 'quark',
      sourceName: '家庭共享夸克网盘媒体资料库',
      mediaType: TmdbMediaType.movie,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: MediaCategoryPage(
          category: MediaLibraryCategory.movie,
          initialize: () async {},
          libraryProvider: () => CloudMediaLibrary(
            series: <MediaLibrarySeries>[cloudMovie],
            filters: const <MediaLibrarySourceFilter>[
              MediaLibrarySourceFilter('all', '全部', null),
              MediaLibrarySourceFilter(
                'quark',
                '家庭共享夸克网盘媒体资料库',
                MediaSourceKind.cloud,
              ),
            ],
          ),
          onPlayEpisode: (_, __) async {},
          observeLibrary: false,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(
      find.byKey(const ValueKey<String>('media-category-source-filter')),
      findsOneWidget,
    );
  });

  for (final category in MediaLibraryCategory.values) {
    testWidgets('${category.label}入口的每张海报都显示媒体操作菜单', (tester) async {
      final mediaType = category == MediaLibraryCategory.movie
          ? TmdbMediaType.movie
          : TmdbMediaType.tv;
      final genres = switch (category) {
        MediaLibraryCategory.anime => const ['动画'],
        MediaLibraryCategory.variety => const ['真人秀'],
        _ => const ['剧情'],
      };
      final item = _series(
        key: 'local|${category.name}',
        title: '${category.label}测试资源',
        sourceKind: MediaSourceKind.local,
        sourceId: 'local',
        sourceName: '本地',
        mediaType: mediaType,
        genres: genres,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: MediaCategoryPage(
            category: category,
            initialize: () async {},
            libraryProvider: () => CloudMediaLibrary(
              series: <MediaLibrarySeries>[item],
              filters: const <MediaLibrarySourceFilter>[
                MediaLibrarySourceFilter('all', '全部', null),
                MediaLibrarySourceFilter(
                  'local',
                  '本地',
                  MediaSourceKind.local,
                ),
              ],
            ),
            onPlayEpisode: (_, __) async {},
            observeLibrary: false,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byTooltip('媒体操作'), findsOneWidget);
      await tester.tap(find.byTooltip('媒体操作'));
      await tester.pumpAndSettle();
      expect(find.text('媒体详情'), findsOneWidget);
      await tester.tap(find.text('媒体详情'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('media-details-dialog')),
        findsOneWidget,
      );
      expect(
        find.text('C:\\Media\\${category.label}测试资源.mkv'),
        findsOneWidget,
      );
    });
  }

  testWidgets('网盘分类的媒体详情显示来源和远程路径', (tester) async {
    final cloudMovie = _series(
      key: 'quark|details',
      title: '网盘详情电影',
      sourceKind: MediaSourceKind.cloud,
      sourceId: 'quark',
      sourceName: '夸克网盘',
      mediaType: TmdbMediaType.movie,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: MediaCategoryPage(
          category: MediaLibraryCategory.movie,
          initialize: () async {},
          libraryProvider: () => CloudMediaLibrary(
            series: <MediaLibrarySeries>[cloudMovie],
            filters: const <MediaLibrarySourceFilter>[
              MediaLibrarySourceFilter('all', '全部', null),
              MediaLibrarySourceFilter(
                'quark',
                '夸克网盘',
                MediaSourceKind.cloud,
              ),
            ],
          ),
          onPlayEpisode: (_, __) async {},
          observeLibrary: false,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('媒体操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('媒体详情'));
    await tester.pumpAndSettle();

    expect(
      find.descendant(
        of: find.byKey(const ValueKey<String>('media-details-dialog')),
        matching: find.text('夸克网盘'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey<String>('media-details-dialog')),
        matching: find.text('/网盘详情电影.mkv'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('Android 手机海报默认隐藏信息浮窗并先打开详情', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final cloudMovie = _series(
      key: 'quark|android-details',
      title: '安卓详情电影',
      sourceKind: MediaSourceKind.cloud,
      sourceId: 'quark',
      sourceName: '夸克网盘',
      mediaType: TmdbMediaType.movie,
      releaseTags: const MediaReleaseTags(
        resolution: '2160p',
        source: 'Netflix',
        codec: 'H265',
      ),
    );
    var played = false;

    await tester.pumpWidget(
      MaterialApp(
        home: MediaCategoryPage(
          category: MediaLibraryCategory.movie,
          initialize: () async {},
          libraryProvider: () => CloudMediaLibrary(
            series: <MediaLibrarySeries>[cloudMovie],
            filters: const <MediaLibrarySourceFilter>[
              MediaLibrarySourceFilter('all', '全部', null),
            ],
          ),
          capabilities: AppPlatformCapabilities.android,
          onPlayEpisode: (_, __) async => played = true,
          observeLibrary: false,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      tester
          .widget<ImmersiveMediaCard>(find.byType(ImmersiveMediaCard))
          .overlayMode,
      ImmersiveMediaCardOverlayMode.hover,
    );
    expect(
      tester
          .widget<AnimatedOpacity>(
            find.descendant(
              of: find.byType(ImmersiveMediaCard),
              matching: find.byType(AnimatedOpacity),
            ),
          )
          .opacity,
      0,
    );
    expect(find.text('夸克网盘'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(ImmersiveMediaCard),
        matching: find.byType(GlassSurface),
      ),
      findsNothing,
    );

    await tester.tap(
      find.byKey(
        const ValueKey<String>('media-category-card-quark|android-details'),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey<String>('media-details-dialog')),
      findsOneWidget,
    );
    expect(find.text('媒体详情'), findsOneWidget);
    final detailsDialog = find.byKey(
      const ValueKey<String>('media-details-dialog'),
    );
    expect(
      find.descendant(of: detailsDialog, matching: find.text('4K')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: detailsDialog, matching: find.text('Netflix')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: detailsDialog, matching: find.text('H265')),
      findsOneWidget,
    );
    await tester.tap(find.widgetWithText(FilledButton, '播放'));
    await tester.pumpAndSettle();
    expect(played, isTrue);
  });

  testWidgets('网盘分类菜单隐藏视频后立即移除海报', (tester) async {
    final cloudMovie = _series(
      key: 'quark|hidden-movie',
      title: '待隐藏网盘电影',
      sourceKind: MediaSourceKind.cloud,
      sourceId: 'quark',
      sourceName: '夸克网盘',
      mediaType: TmdbMediaType.movie,
    );
    var currentLibrary = CloudMediaLibrary(
      series: <MediaLibrarySeries>[cloudMovie],
      filters: const <MediaLibrarySourceFilter>[
        MediaLibrarySourceFilter('all', '全部', null),
        MediaLibrarySourceFilter('quark', '夸克网盘', MediaSourceKind.cloud),
      ],
    );
    List<MediaLibraryEpisode>? hiddenEpisodes;

    await tester.pumpWidget(
      MaterialApp(
        home: MediaCategoryPage(
          category: MediaLibraryCategory.movie,
          initialize: () async {},
          libraryProvider: () => currentLibrary,
          onPlayEpisode: (_, __) async {},
          onHideEpisodes: (series, episodes) async {
            hiddenEpisodes = episodes;
            currentLibrary = CloudMediaLibrary(
              series: const <MediaLibrarySeries>[],
              filters: currentLibrary.filters,
            );
          },
          observeLibrary: false,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('媒体操作'));
    await tester.pumpAndSettle();
    expect(find.text('隐藏视频'), findsOneWidget);
    await tester.tap(find.text('隐藏视频'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '隐藏'));
    await tester.pumpAndSettle();

    expect(hiddenEpisodes, isNotNull);
    expect(hiddenEpisodes, hasLength(1));
    expect(find.text('待隐藏网盘电影'), findsNothing);
  });

  testWidgets('本地作品菜单可以自定义已刮削剧名', (tester) async {
    final show = _series(
      key: 'local|rename',
      title: 'TMDB 标题',
      sourceKind: MediaSourceKind.local,
      sourceId: 'local',
      sourceName: '本地',
      mediaType: TmdbMediaType.tv,
    );
    String? savedKey;
    String? savedTitle;
    await tester.pumpWidget(
      MaterialApp(
        home: MediaCategoryPage(
          category: MediaLibraryCategory.tvSeries,
          initialize: () async {},
          libraryProvider: () => CloudMediaLibrary(
            series: <MediaLibrarySeries>[show],
            filters: const <MediaLibrarySourceFilter>[
              MediaLibrarySourceFilter('all', '全部', null),
            ],
          ),
          onPlayEpisode: (_, __) async {},
          onRenameSeriesTitle: (series, title) async {
            savedKey = series.key;
            savedTitle = title;
            return true;
          },
          observeLibrary: false,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('媒体操作'));
    await tester.pumpAndSettle();
    expect(find.text('修改剧名'), findsOneWidget);
    await tester.tap(find.text('修改剧名'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('media-category-rename-title')),
      '自定义剧名',
    );
    await tester.tap(find.widgetWithText(FilledButton, '保存'));
    await tester.pumpAndSettle();

    expect(savedKey, show.key);
    expect(savedTitle, '自定义剧名');
    expect(find.text('剧名已更新'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

MediaLibrarySeries _series({
  required String key,
  required String title,
  required MediaSourceKind sourceKind,
  required String sourceId,
  required String sourceName,
  required TmdbMediaType mediaType,
  List<String> genres = const <String>['剧情'],
  String? posterCachePath,
  String? posterUrl,
  int? tmdbId,
  int? seasonNumber,
  List<MediaLibraryEpisode> extraEpisodes = const [],
  MediaReleaseTags releaseTags = const MediaReleaseTags(),
}) {
  final episode = sourceKind == MediaSourceKind.local
      ? MediaLibraryEpisode.local(
          stableId: key,
          name: '$title.mkv',
          localItem: LocalMediaIndexItem(
            path: 'C:\\Media\\$title.mkv',
            name: '$title.mkv',
            parentPath: r'C:\Media',
            sourcePath: r'C:\Media',
            size: 10,
            modified: DateTime.utc(2026, 8, 5),
            seriesName: title,
            seasonNumber: seasonNumber,
            indexedAt: DateTime.utc(2026, 8, 5),
            tmdb: TmdbMetadata(
              id: tmdbId ?? key.hashCode,
              mediaType: mediaType,
              title: title,
              language: 'zh-CN',
              matchedAt: DateTime.utc(2026, 8, 5),
              matchConfidence: 1,
              genres: genres,
            ),
          ),
        )
      : MediaLibraryEpisode.cloud(
          stableId: '$key-episode',
          name: '$title.mkv',
          sourceId: sourceId,
          sourceName: sourceName,
          isAvailable: true,
          remoteId: '$key-episode',
          remotePath: '/$title.mkv',
          seasonNumber: seasonNumber,
          releaseTags: releaseTags,
        );
  return MediaLibrarySeries(
    key: key,
    seriesKey: title,
    title: title,
    sourceKind: sourceKind,
    sourceId: sourceId,
    sourceName: sourceName,
    isAvailable: true,
    episodes: <MediaLibraryEpisode>[episode, ...extraEpisodes],
    mediaType: mediaType,
    genres: genres,
    tmdbMetadata: TmdbMetadata(
      id: tmdbId ?? key.hashCode,
      mediaType: mediaType,
      title: title,
      language: 'zh-CN',
      matchedAt: DateTime.utc(2026, 10, 11),
      matchConfidence: 1,
      genres: genres,
    ),
    posterCachePath: posterCachePath,
    tmdbPosterUrl: posterUrl,
  );
}

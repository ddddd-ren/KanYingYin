import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/features/tv/presentation/tv_episode_tile_surface.dart';
import 'package:kanyingyin/modules/cloud/cloud_file_entry.dart';
import 'package:kanyingyin/modules/cloud/cloud_resource_tmdb_record.dart';
import 'package:kanyingyin/modules/media/media_name_analysis.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resource_collection.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resource_episode_sheet.dart';
import 'package:kanyingyin/platform/app_platform.dart';
import 'package:kanyingyin/widgets/cloud_poster_image.dart';

CloudResourceMediaGroup _episodeGroup({
  TmdbSeasonMetadata? seasonMetadata,
  CloudResourceTmdbRecord? record,
  String displayName = '示例 第 1 季',
  String seriesName = '示例',
}) {
  const videos = <CloudFileEntry>[
    CloudFileEntry(
      id: 'episode-1',
      remotePath: '/影视/示例/S01E01.2160p.DV.Atmos.mkv',
      name: '示例 S01E01.2160p.DV.Atmos.mkv',
      size: 1024,
      modifiedAt: null,
      isDirectory: false,
    ),
    CloudFileEntry(
      id: 'episode-2',
      remotePath: '/影视/示例/S01E02.mkv',
      name: '示例 S01E02.mkv',
      size: 1024,
      modifiedAt: null,
      isDirectory: false,
    ),
  ];
  return CloudResourceMediaGroup(
    stableKey: 'source|example',
    seriesName: seriesName,
    displayName: displayName,
    isSeries: true,
    videos: videos,
    seasons: <CloudResourceSeasonGroup>[
      CloudResourceSeasonGroup(
        seasonNumber: 1,
        videos: videos,
        metadata: seasonMetadata,
      ),
    ],
    record: record,
    seasonNumber: 1,
  );
}

void main() {
  testWidgets('来源选集打开期间刷新剧名单集名并保留版本选择', (tester) async {
    final notifier = ChangeNotifier();
    addTearDown(notifier.dispose);
    CloudResourceMediaGroup group(String title,
        {bool reverseVersions = false}) {
      final videos = [
        for (final key in ['a', 'b'])
          CloudFileEntry(
            id: 'episode-$key',
            remotePath: '/work/$key.mkv',
            name: '$title $key.mkv',
            size: 1024,
            modifiedAt: null,
            isDirectory: false,
            seasonNumber: 1,
            episodeNumber: 1,
            playbackVersionKey: key,
          ),
      ];
      final versions = [
        for (var index = 0; index < videos.length; index++)
          CloudResourceVersionGroup(
            key: ['a', 'b'][index],
            label: ['版本 A', '版本 B'][index],
            videos: [videos[index]],
          ),
      ];
      final ordered = reverseVersions ? versions.reversed.toList() : versions;
      return CloudResourceMediaGroup(
        stableKey: 'source|$title',
        seriesName: title,
        displayName: title,
        isSeries: true,
        videos: videos,
        seasons: [
          CloudResourceSeasonGroup(
            seasonNumber: 1,
            videos: videos,
            versions: ordered,
          ),
        ],
        versions: ordered,
        record: null,
      );
    }

    var current = group('旧来源剧名');
    CloudFileEntry? selected;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
            builder: (context) => FilledButton(
                  onPressed: () async {
                    selected = await showCloudResourceEpisodeSheet(
                      context: context,
                      sourceId: 'source',
                      group: current,
                      groupProvider: () => current,
                      groupListenable: notifier,
                    );
                  },
                  child: const Text('打开选集'),
                )),
      ),
    ));
    await tester.tap(find.text('打开选集'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ChoiceChip, '版本 B'));
    await tester.pumpAndSettle();
    expect(find.text('旧来源剧名 b.mkv'), findsOneWidget);

    current = group('光阴之外', reverseVersions: true);
    notifier.notifyListeners();
    await tester.pumpAndSettle();
    expect(find.text('光阴之外'), findsOneWidget);
    expect(find.text('光阴之外 b.mkv'), findsOneWidget);
    expect(
        tester
            .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, '版本 B'))
            .selected,
        isTrue);
    await tester.tap(find.text('光阴之外 b.mkv'));
    await tester.pumpAndSettle();
    expect(selected, same(current.videos.last));
    expect(tester.takeException(), isNull);
  });

  testWidgets('已刮削剧集的单个视频菜单可单独重新刮削', (tester) async {
    final group = _episodeGroup(
      record: CloudResourceTmdbRecord(
        sourceId: 'source',
        remoteId: 'series',
        remotePath: '/影视/示例',
        displayName: '示例',
        resourceKind: CloudResourceKind.directory,
        status: CloudResourceTmdbStatus.matched,
        checkedAt: DateTime.utc(2026, 8, 23),
        tmdbId: 42,
        mediaType: TmdbMediaType.tv,
        title: '示例',
      ),
    );
    CloudFileEntry? selectedForRematch;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => FilledButton(
              onPressed: () => showCloudResourceEpisodeSheet(
                context: context,
                sourceId: 'source',
                group: group,
                onRematchVideo: (video) => selectedForRematch = video,
              ),
              child: const Text('打开选集'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开选集'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('单视频操作'), findsNWidgets(2));
    await tester.tap(find.byTooltip('单视频操作').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('重新刮削此视频'));
    await tester.pumpAndSettle();

    expect(selectedForRematch?.id, 'episode-1');
    expect(find.byKey(const ValueKey<String>('cloud-resource-episode-sheet')),
        findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('单季作品选集页不显示第一季标题', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => FilledButton(
              onPressed: () => showCloudResourceEpisodeSheet(
                context: context,
                sourceId: 'source',
                group: _episodeGroup(
                  displayName: '古灵精探B',
                  seriesName: '古灵精探B',
                ),
              ),
              child: const Text('打开选集'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开选集'));
    await tester.pumpAndSettle();

    expect(find.text('古灵精探B'), findsOneWidget);
    expect(find.text('第 1 季'), findsNothing);
  });

  testWidgets('网盘选集优先使用季度缓存并回退到作品缓存', (tester) async {
    Future<CloudPosterImage> open(CloudResourceMediaGroup group) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => FilledButton(
                onPressed: () => showCloudResourceEpisodeSheet(
                  context: context,
                  sourceId: 'source',
                  group: group,
                ),
                child: const Text('打开选集'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开选集'));
      await tester.pumpAndSettle();
      expect(find.byType(CloudPosterImage), findsOneWidget);
      expect(find.text('4K'), findsOneWidget);
      expect(find.text('杜比视界'), findsOneWidget);
      expect(find.text('杜比全景声'), findsOneWidget);
      final title = tester.getRect(
        find.text('示例 S01E01.2160p.DV.Atmos.mkv'),
      );
      final badges = tester.getRect(find.text('4K'));
      expect(badges.top, greaterThan(title.bottom));
      expect(
        tester.getSize(
          find.byKey(const ValueKey<String>('cloud-season-poster-1')),
        ),
        const Size(92, 138),
      );
      return tester.widget<CloudPosterImage>(find.byType(CloudPosterImage));
    }

    final seasonPoster = await open(
      _episodeGroup(
        seasonMetadata: const TmdbSeasonMetadata(
          id: 1,
          seasonNumber: 1,
          name: '第 1 季',
          episodeCount: 2,
          posterUrl: '/season.jpg',
          posterCachePath: r'C:\cache\season.jpg',
        ),
      ),
    );
    expect(seasonPoster.cachePath, r'C:\cache\season.jpg');
    expect(seasonPoster.url, contains('/w500/season.jpg'));

    await tester.tap(find.byTooltip('关闭选集'));
    await tester.pumpAndSettle();
    final seriesPoster = await open(
      _episodeGroup(
        record: CloudResourceTmdbRecord(
          sourceId: 'source',
          remoteId: 'series',
          remotePath: '/影视/示例',
          displayName: '示例',
          resourceKind: CloudResourceKind.directory,
          status: CloudResourceTmdbStatus.matched,
          checkedAt: DateTime.utc(2026, 8, 23),
          posterUrl: '/series.jpg',
          posterCachePath: r'C:\cache\series.jpg',
        ),
      ),
    );
    expect(seriesPoster.cachePath, r'C:\cache\series.jpg');
    expect(seriesPoster.url, contains('/w500/series.jpg'));
  });

  testWidgets('选集面板显示已保存的结构化技术标签', (tester) async {
    const video = CloudFileEntry(
      id: 'structured-tags-episode',
      remotePath: '/影视/示例/S01E01.mkv',
      name: '示例 S01E01.mkv',
      size: 1024,
      modifiedAt: null,
      isDirectory: false,
      releaseTags: MediaReleaseTags(
        resolution: '2160p',
        source: 'Netflix',
        codec: 'H265',
      ),
    );
    final group = CloudResourceMediaGroup(
      stableKey: 'source|structured-tags',
      seriesName: '示例',
      displayName: '示例',
      isSeries: true,
      videos: const [video],
      seasons: [
        CloudResourceSeasonGroup(
          seasonNumber: 1,
          videos: [video],
        ),
      ],
      record: null,
      seasonNumber: 1,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => FilledButton(
              onPressed: () => showCloudResourceEpisodeSheet(
                context: context,
                sourceId: 'source',
                group: group,
              ),
              child: const Text('打开选集'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开选集'));
    await tester.pumpAndSettle();

    expect(find.text('4K'), findsOneWidget);
    expect(find.text('Netflix'), findsOneWidget);
    expect(find.text('H265'), findsOneWidget);
  });

  testWidgets('Android TV 选集下键移动并确认只返回一次', (tester) async {
    CloudFileEntry? selected;
    final group = _episodeGroup();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => FilledButton(
              onPressed: () async {
                selected = await showCloudResourceEpisodeSheet(
                  context: context,
                  sourceId: 'source',
                  group: group,
                  capabilities: AppPlatformCapabilities.android.copyWith(
                    television: true,
                    androidSdkInt: 28,
                  ),
                );
              },
              child: const Text('打开选集'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开选集'));
    await tester.pumpAndSettle();

    expect(find.byType(TvEpisodeTileSurface), findsNWidgets(2));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();

    expect(selected?.id, 'episode-2');
    expect(find.byType(TvEpisodeTileSurface), findsNothing);
  });
}

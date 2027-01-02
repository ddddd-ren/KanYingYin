import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/features/episode_matching/application/manual_episode_match_controller.dart';
import 'package:kanyingyin/features/episode_matching/domain/manual_episode_match.dart';
import 'package:kanyingyin/features/episode_matching/presentation/manual_episode_match_dialog.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';

void main() {
  testWidgets('更换作品列出影响文件，返回检查不会保存，确认后只保存一次', (tester) async {
    await tester.binding.setSurfaceSize(const Size(380, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final controller = _controller();
    var saved = 0;
    await tester.pumpWidget(MaterialApp(
      home: ManualEpisodeMatchDialog<void>(
        controller: controller,
        workChanges: (_, assignments) => [
          for (final assignment in assignments)
            '/作品/${assignment.resourceId}.mkv（原 TMDB 剧集 19612）',
        ],
        onSave: (_, __, ___) async => saved++,
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(find.textContaining('1 个文件'), findsOneWidget);
    expect(find.textContaining('TMDB 196285'), findsOneWidget);
    expect(find.textContaining('video-1.mkv'), findsOneWidget);
    expect(saved, 0);
    await tester.tap(find.text('返回检查'));
    await tester.pumpAndSettle();
    expect(saved, 0);
    expect(find.text('匹配剧集'), findsOneWidget);
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认更换'));
    await tester.pumpAndSettle();
    expect(saved, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄屏切换第 0 季失败可以重试，错误在对话框内展示', (tester) async {
    await tester.binding.setSurfaceSize(const Size(380, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final base = _controller().metadata;
    final show = base.copyWith(seasons: [
      ...base.seasons,
      const TmdbSeasonMetadata(
        id: 2,
        seasonNumber: 0,
        name: '特别篇',
        episodeCount: 1,
      ),
    ]);
    var attempts = 0;
    final controller = ManualEpisodeMatchController(
      selectedSeries: show,
      items: const [
        ManualEpisodeMatchItem(
          resourceId: '1',
          originalName: 'Show.S00E01.mkv',
          automaticSeasonNumber: 0,
          automaticEpisodeNumber: 1,
        ),
      ],
      loadDetails: (_, __, ___) async => show,
      loadSeason: (_, n, __) async {
        if (++attempts == 1) throw StateError('获取特别篇失败');
        return show.seasons.last.copyWith(episodes: const [
          TmdbEpisodeMetadata(id: 3, episodeNumber: 1, name: '特别篇标题'),
        ]);
      },
    );
    await tester.pumpWidget(MaterialApp(
        home: ManualEpisodeMatchDialog<void>(
      controller: controller,
      onSave: (_, __, ___) async {},
    )));
    await tester.pumpAndSettle();
    for (var i = 0; i < 2; i++) {
      await tester.tap(find.byType(DropdownButtonFormField<int>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('特别篇（第 0 季）').last);
      await tester.pumpAndSettle();
      if (i == 0) expect(find.textContaining('获取特别篇失败'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
    expect(find.textContaining('特别篇标题'), findsOneWidget);
    expect(controller.canComplete, isTrue);
  });

  testWidgets('显示原始视频和 TMDB 集名并批量完成', (tester) async {
    final controller = _controller();
    List<ManualEpisodeAssignment>? saved;
    await tester.pumpWidget(
      MaterialApp(
        home: ManualEpisodeMatchDialog<void>(
          controller: controller,
          onSave: (metadata, seasonNumber, assignments) async {
            saved = assignments;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('匹配剧集'), findsOneWidget);
    expect(find.text('Show.S01E01.mkv'), findsOneWidget);
    expect(find.textContaining('第 1 集 万能农具'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, '完成'));
    await tester.pumpAndSettle();

    expect(saved, isNotNull);
    expect(saved!.single.episodeNumber, 1);
  });

  testWidgets('取消不会调用保存回调', (tester) async {
    final controller = _controller();
    var saved = false;
    await tester.pumpWidget(
      MaterialApp(
        home: ManualEpisodeMatchDialog<void>(
          controller: controller,
          onSave: (_, __, ___) async => saved = true,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(TextButton, '取消'));
    await tester.pumpAndSettle();

    expect(saved, isFalse);
  });
}

ManualEpisodeMatchController _controller() {
  final metadata = TmdbMetadata(
    id: 196285,
    mediaType: TmdbMediaType.tv,
    title: '异世界悠闲农家',
    language: 'zh-CN',
    matchedAt: DateTime.utc(2026, 8, 6),
    matchConfidence: 1,
    seasons: const <TmdbSeasonMetadata>[
      TmdbSeasonMetadata(
        id: 1,
        seasonNumber: 1,
        name: '第 1 季',
        episodeCount: 1,
      ),
    ],
  );
  return ManualEpisodeMatchController(
    selectedSeries: metadata,
    items: const <ManualEpisodeMatchItem>[
      ManualEpisodeMatchItem(
        resourceId: 'video-1',
        originalName: 'Show.S01E01.mkv',
        automaticSeasonNumber: 1,
        automaticEpisodeNumber: 1,
      ),
    ],
    loadDetails: (_, __, ___) async => metadata,
    loadSeason: (_, __, ___) async => const TmdbSeasonMetadata(
      id: 1,
      seasonNumber: 1,
      name: '第 1 季',
      episodeCount: 1,
      episodes: <TmdbEpisodeMetadata>[
        TmdbEpisodeMetadata(id: 11, episodeNumber: 1, name: '万能农具'),
      ],
    ),
  );
}

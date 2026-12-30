import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/features/episode_matching/application/manual_episode_match_controller.dart';
import 'package:kanyingyin/features/episode_matching/domain/manual_episode_match.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';

void main() {
  test('同剧单目录按特别篇标题和 OVA 编号预选，冲突身份不能自动带入', () async {
    final show = _metadata(TmdbMediaType.tv).copyWith(seasons: [
      _season(1),
      const TmdbSeasonMetadata(
        id: 8,
        seasonNumber: 0,
        name: '特别篇',
        episodeCount: 2,
        episodes: [
          TmdbEpisodeMetadata(id: 81, episodeNumber: 1, name: '序幕'),
          TmdbEpisodeMetadata(id: 82, episodeNumber: 2, name: '最终章'),
        ],
      ),
    ]);
    final controller = ManualEpisodeMatchController(
      selectedSeries: show,
      items: [
        for (final (id, name, tmdbId) in [
          ('a', '[OVA][01].mkv', null),
          ('b', '[最终章].mkv', show.id),
          ('c', 'S00E01.mkv', 12345),
        ])
          ManualEpisodeMatchItem(
            resourceId: id,
            originalName: name,
            originalPath: '/动画/$name',
            seriesKey: '动画',
            tmdbId: tmdbId,
          ),
      ],
      loadDetails: (_, __, ___) async => show,
      loadSeason: (_, __, ___) async => throw StateError('不应重复拉取'),
    );
    await controller.initialize();
    await controller.selectSeason(0);
    expect(controller.assignments.map((a) => (a.resourceId, a.episodeNumber)),
        [('a', 1), ('b', 2)]);
    controller.dispose();
  });

  test('等待目录期间关闭，回调结束后不再通知已释放的界面', () async {
    final request = Completer<TmdbMetadata>();
    final show = _metadata(TmdbMediaType.tv);
    final controller = ManualEpisodeMatchController(
      selectedSeries: show,
      items: const [],
      loadDetails: (_, __, ___) => request.future,
      loadSeason: (_, n, __) async => _season(n),
    );
    final loading = controller.initialize();
    controller.dispose();
    request.complete(show);
    await expectLater(loading, completes);
  });

  test('第 0 季直接复用目录，点选和撤销只影响同目录同剧且未锁定的文件', () async {
    final complete = _metadata(TmdbMediaType.tv).copyWith(seasons: [
      _season(1).copyWith(),
      const TmdbSeasonMetadata(
        id: 8,
        seasonNumber: 0,
        name: '特别篇',
        episodeCount: 2,
        episodes: [
          TmdbEpisodeMetadata(id: 81, episodeNumber: 1, name: '序幕'),
          TmdbEpisodeMetadata(id: 82, episodeNumber: 2, name: '终幕'),
        ],
      ),
    ]);
    final controller = ManualEpisodeMatchController(
      selectedSeries: complete,
      items: [
        for (final (id, dir, series, number) in [
          ('first', 'A', '动画', 1),
          ('second', 'A', '动画', 2),
          ('elsewhere', 'B', '动画', 2),
          ('other', 'A', '别剧', 2),
          ('locked', 'A', '动画', 2),
        ])
          ManualEpisodeMatchItem(
            resourceId: id,
            originalName: '[OVA][0$number].mkv',
            originalPath: '/$dir/[$id][OVA][0$number].mkv',
            seriesKey: series,
            manualOverride: id == 'locked',
            existingSeasonNumber: 1,
            existingEpisodeNumber: number,
          ),
      ],
      loadDetails: (_, __, ___) async => complete,
      loadSeason: (_, __, ___) async => throw StateError('不应重复拉取'),
    );
    await controller.initialize();
    await controller.selectSeason(0);
    expect(controller.canComplete, isFalse);
    controller.assignEpisode('first', 1);
    expect(
        controller.assignments.map((a) => a.resourceId), ['first', 'second']);
    expect(controller.assignmentFor('second')?.seasonNumber, 0);
    expect(controller.assignmentFor('second')?.episodeNumber, 2);
    controller.clearAssignment('first');
    expect(controller.assignments, isEmpty);
    controller.assignEpisode('first', 1);
    controller.keepOriginal('second');
    controller.clearAssignment('first');
    expect(controller.assignments.single.mode,
        ManualEpisodeAssignmentMode.keepOriginal);
    controller.dispose();
  });

  test('只接受电视剧候选且电影不会发起详情请求', () async {
    var detailsCalls = 0;
    final controller = ManualEpisodeMatchController(
      selectedSeries: _metadata(TmdbMediaType.movie),
      items: const <ManualEpisodeMatchItem>[],
      loadDetails: (id, type, language) async {
        detailsCalls++;
        return _metadata(type);
      },
      loadSeason: (_, __, ___) async => _season(1),
    );

    await expectLater(controller.initialize(), throwsStateError);
    expect(detailsCalls, 0);
  });

  test('只按需加载所选季度并缓存已加载季度', () async {
    var detailsCalls = 0;
    final seasonCalls = <int>[];
    final controller = ManualEpisodeMatchController(
      selectedSeries: _metadata(TmdbMediaType.tv),
      items: const <ManualEpisodeMatchItem>[],
      loadDetails: (id, type, language) async {
        detailsCalls++;
        return _metadata(type);
      },
      loadSeason: (id, seasonNumber, language) async {
        seasonCalls.add(seasonNumber);
        return _season(seasonNumber);
      },
    );

    await controller.initialize();
    await controller.selectSeason(2);
    await controller.selectSeason(1);
    await controller.selectSeason(2);

    expect(detailsCalls, 1);
    expect(seasonCalls, <int>[2, 1]);
    expect(controller.selectedSeasonNumber, 2);
    expect(controller.episodes.single.name, '第 2 季第 1 集');
    expect(
      controller.metadata.seasons
          .firstWhere((season) => season.seasonNumber == 2)
          .episodes,
      isNotEmpty,
    );
  });

  test('自动预选、手动修改、保留原名和恢复自动识别状态独立', () async {
    final controller = ManualEpisodeMatchController(
      selectedSeries: _metadata(TmdbMediaType.tv),
      items: const <ManualEpisodeMatchItem>[
        ManualEpisodeMatchItem(
          resourceId: 'auto',
          originalName: 'Show.S01E01.mkv',
          automaticSeasonNumber: 1,
          automaticEpisodeNumber: 1,
        ),
        ManualEpisodeMatchItem(
          resourceId: 'manual',
          originalName: 'Show.1080p.mkv',
        ),
        ManualEpisodeMatchItem(
          resourceId: 'kept',
          originalName: 'Show.S01E03.mkv',
          manualOverride: true,
        ),
      ],
      loadDetails: (id, type, language) async => _metadata(type),
      loadSeason: (_, seasonNumber, __) async => _season(seasonNumber),
    );
    await controller.initialize();
    await controller.selectSeason(1);

    expect(controller.assignmentFor('auto')?.episodeNumber, 1);
    expect(
      controller.assignmentFor('kept')?.mode,
      ManualEpisodeAssignmentMode.keepOriginal,
    );

    controller.assignEpisode('manual', 1);
    controller.keepOriginal('auto');
    controller.restoreAutomatic('kept');

    expect(controller.assignmentFor('manual')?.episodeNumber, 1);
    expect(
      controller.assignmentFor('auto')?.mode,
      ManualEpisodeAssignmentMode.keepOriginal,
    );
    expect(
      controller.assignmentFor('kept')?.mode,
      ManualEpisodeAssignmentMode.restoreAutomatic,
    );
    expect(controller.assignments, hasLength(3));
  });
}

TmdbMetadata _metadata(TmdbMediaType type) {
  return TmdbMetadata(
    id: 196285,
    mediaType: type,
    title: '异世界悠闲农家',
    language: 'zh-CN',
    matchedAt: DateTime.utc(2026, 8, 6),
    matchConfidence: 1,
    seasons: type == TmdbMediaType.tv
        ? const <TmdbSeasonMetadata>[
            TmdbSeasonMetadata(
              id: 1,
              seasonNumber: 1,
              name: '第 1 季',
              episodeCount: 2,
            ),
            TmdbSeasonMetadata(
              id: 2,
              seasonNumber: 2,
              name: '第 2 季',
              episodeCount: 1,
            ),
          ]
        : const <TmdbSeasonMetadata>[],
  );
}

TmdbSeasonMetadata _season(int seasonNumber) {
  return TmdbSeasonMetadata(
    id: seasonNumber,
    seasonNumber: seasonNumber,
    name: '第 $seasonNumber 季',
    episodeCount: seasonNumber == 1 ? 2 : 1,
    episodes: <TmdbEpisodeMetadata>[
      TmdbEpisodeMetadata(
        id: seasonNumber * 10 + 1,
        episodeNumber: 1,
        name: '第 $seasonNumber 季第 1 集',
      ),
      if (seasonNumber == 1)
        const TmdbEpisodeMetadata(
          id: 12,
          episodeNumber: 2,
          name: '第一位村民',
        ),
    ],
  );
}

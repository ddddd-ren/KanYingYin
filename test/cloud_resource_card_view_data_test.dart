import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/modules/cloud/cloud_file_entry.dart';
import 'package:kanyingyin/modules/cloud/cloud_resource_tmdb_record.dart';
import 'package:kanyingyin/modules/cloud/cloud_work_tmdb_record.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/modules/local/tmdb_image_override.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resource_card_view_data.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resource_collection.dart';
import 'package:kanyingyin/services/cloud/cloud_media_library.dart';

void main() {
  const directory = CloudFileEntry(
    id: 'folder',
    remotePath: '/影视/目录原名',
    name: '目录原名',
    size: 0,
    modifiedAt: null,
    isDirectory: true,
  );
  const video = CloudFileEntry(
    id: 'video',
    remotePath: '/影视/电影.mkv',
    name: '电影.mkv',
    size: 2 * 1024 * 1024 * 1024,
    modifiedAt: null,
    isDirectory: false,
  );

  test('已匹配目录使用媒体卡并按优先级组合完整信息', () {
    final data = CloudResourceCardViewData.fromEntry(
      entry: directory,
      record: _matchedRecord().withCustomTitle('自定义片名'),
      scraping: false,
      hasSubtitle: false,
    );

    expect(data.kind, CloudResourceCardKind.media);
    expect(data.title, '自定义片名');
    expect(data.subtitle, '目录原名');
    expect(data.details, '8.7 ★  ·  剧集  ·  2025');
    expect(data.posterCachePath, r'C:\cache\poster.jpg');
    expect(data.posterUrl, '/poster.jpg');
    expect(data.badges.map((badge) => badge.label), <String>['已刮削']);
  });

  test('规则冲突目录保留旧海报和标题并提示需要确认', () {
    final data = CloudResourceCardViewData.fromEntry(
      entry: directory,
      record: _matchedRecord().asConflict(DateTime.utc(2026, 7, 20)),
      scraping: false,
      hasSubtitle: false,
    );

    expect(data.kind, CloudResourceCardKind.media);
    expect(data.title, 'TMDB 中文片名');
    expect(data.posterCachePath, r'C:\cache\poster.jpg');
    expect(data.badges.single.label, '需要确认');
    expect(data.unifiedBadges.map((badge) => badge.label), contains('需要确认'));
    expect(
        data.unifiedBadges.map((badge) => badge.label), isNot(contains('已刮削')));
  });

  test('季度卡优先使用季度海报和季度名称', () {
    final workRecord = CloudWorkTmdbRecord.matched(
      sourceId: 'source',
      workKey: 'source|work|show',
      workRootId: 'show',
      workRootPath: '/影视/Show',
      remoteName: 'Show',
      metadata: TmdbMetadata(
        id: 42,
        mediaType: TmdbMediaType.tv,
        title: '中文剧名',
        rating: 8.7,
        releaseDate: '2025-01-01',
        posterUrl: '/work.jpg',
        language: 'zh-CN',
        matchedAt: DateTime.utc(2026, 7, 20),
        matchConfidence: 1,
        seasons: const <TmdbSeasonMetadata>[
          TmdbSeasonMetadata(
            id: 300,
            seasonNumber: 3,
            name: '第 3 季',
            episodeCount: 6,
            posterUrl: '/season-3.jpg',
            posterCachePath: r'C:\cache\season-3.jpg',
          ),
        ],
      ),
      posterCachePath: r'C:\cache\work.jpg',
      checkedAt: DateTime.utc(2026, 7, 20),
    );
    final group = CloudResourceMediaGroup(
      stableKey: 'source|work|show|season:3',
      workKey: 'source|work|show',
      displayName: '中文剧名 第 3 季',
      seriesName: '中文剧名',
      isSeries: true,
      seasonNumber: 3,
      videos: const <CloudFileEntry>[video],
      seasons: const <CloudResourceSeasonGroup>[],
      record: null,
      workRecord: workRecord,
      seasonMetadata: workRecord.seasons.single,
      isWorkScoped: true,
    );

    final data = CloudResourceCardViewData.fromGroup(
      group: group,
      scraping: false,
    );

    expect(data.title, '中文剧名 第 3 季');
    expect(data.details, contains('6 集'));
    expect(data.posterCachePath, r'C:\cache\season-3.jpg');
    expect(data.posterUrl, '/season-3.jpg');
  });

  test('卡片显示手动季度海报并跳过旧缓存', () {
    final workRecord = CloudWorkTmdbRecord.matched(
      sourceId: 'source',
      workKey: 'source|work|show',
      workRootId: 'show',
      workRootPath: '/影视/Show',
      remoteName: 'Show',
      metadata: TmdbMetadata(
        id: 42,
        mediaType: TmdbMediaType.tv,
        title: '中文剧名',
        posterUrl: '/work.jpg',
        language: 'zh-CN',
        matchedAt: DateTime.utc(2026, 7, 20),
        matchConfidence: 1,
        imageOverride: const TmdbImageOverride(
          seasonPosters: <int, String>{3: '/picked-season.jpg'},
        ),
        seasons: const <TmdbSeasonMetadata>[
          TmdbSeasonMetadata(
            id: 300,
            seasonNumber: 3,
            name: '第 3 季',
            episodeCount: 6,
            posterUrl: '/season-3.jpg',
            posterCachePath: r'C:\cache\season-3.jpg',
          ),
        ],
      ),
      posterCachePath: r'C:\cache\work.jpg',
      checkedAt: DateTime.utc(2026, 7, 20),
    );
    final data = CloudResourceCardViewData.fromGroup(
      group: CloudResourceMediaGroup(
        stableKey: 'source|work|show|season:3',
        workKey: 'source|work|show',
        displayName: '中文剧名 第 3 季',
        seriesName: '中文剧名',
        isSeries: true,
        seasonNumber: 3,
        videos: const <CloudFileEntry>[video],
        seasons: const <CloudResourceSeasonGroup>[],
        record: null,
        workRecord: workRecord,
        seasonMetadata: workRecord.seasons.single,
        isWorkScoped: true,
      ),
      scraping: false,
    );

    expect(data.posterUrl, '/picked-season.jpg');
    expect(data.posterCachePath, isNull);
  });

  test('未匹配、失败和未检查目录保持普通目录卡', () {
    final records = <CloudResourceTmdbRecord>[
      CloudResourceTmdbRecord.unmatched(
        sourceId: 'source',
        remoteId: directory.id,
        remotePath: directory.remotePath,
        displayName: directory.name,
        resourceKind: CloudResourceKind.directory,
        checkedAt: DateTime.utc(2026, 7, 19),
      ),
      CloudResourceTmdbRecord.failed(
        sourceId: 'source',
        remoteId: directory.id,
        remotePath: directory.remotePath,
        displayName: directory.name,
        resourceKind: CloudResourceKind.directory,
        checkedAt: DateTime.utc(2026, 7, 19),
      ),
      CloudResourceTmdbRecord.unchecked(
        sourceId: 'source',
        remoteId: directory.id,
        remotePath: directory.remotePath,
        displayName: directory.name,
        resourceKind: CloudResourceKind.directory,
        checkedAt: DateTime.utc(2026, 7, 19),
      ),
    ];

    for (final record in records) {
      final data = CloudResourceCardViewData.fromEntry(
        entry: directory,
        record: record,
        scraping: false,
        hasSubtitle: false,
      );
      expect(data.kind, CloudResourceCardKind.directory);
      expect(data.badges, isEmpty);
    }
  });

  test('独立视频始终使用媒体卡并显示大小和已确认字幕', () {
    final data = CloudResourceCardViewData.fromEntry(
      entry: video,
      record: null,
      scraping: false,
      hasSubtitle: true,
    );

    expect(data.kind, CloudResourceCardKind.media);
    expect(data.title, '电影.mkv');
    expect(data.subtitle, isEmpty);
    expect(data.details, '2.0 GB');
    expect(
      data.badges.map((badge) => badge.label),
      <String>['有字幕', '未刮削'],
    );
    expect(data.badges.map((badge) => badge.label), isNot(contains('无字幕')));
  });

  test('文件记录尚未加载时可用索引海报，明确失败后不再显示旧匹配', () {
    CloudResourceCardViewData build(CloudResourceTmdbRecord? record) =>
        CloudResourceCardViewData.fromEntry(
          entry: video,
          record: record,
          scraping: false,
          hasSubtitle: false,
          fallbackTitle: '文件名',
          librarySeries: const MediaLibrarySeries(
            key: 'source|video',
            seriesKey: 'source|video',
            title: '文件名',
            sourceKind: MediaSourceKind.cloud,
            sourceId: 'source',
            sourceName: '网盘',
            isAvailable: true,
            episodes: [],
            tmdbTitle: '索引片名',
            tmdbPosterUrl: '/cached.jpg',
            posterCachePath: 'cached.jpg',
          ),
        );
    final cached = build(null);
    expect(cached.title, '索引片名');
    expect(cached.posterCachePath, 'cached.jpg');
    expect(cached.posterUrl, '/cached.jpg');
    expect(cached.unifiedBadges.last, same(cached.badges.single));
    expect(cached.badges.single.label, '已刮削');
    final failed = build(CloudResourceTmdbRecord.failed(
      sourceId: 'source',
      remoteId: video.id,
      remotePath: video.remotePath,
      displayName: video.name,
      resourceKind: CloudResourceKind.standaloneVideo,
      checkedAt: DateTime.utc(2026),
    ));
    expect(failed.title, '文件名');
    expect(failed.posterCachePath, isNull);
    expect(failed.posterUrl, isNull);
    expect(failed.unifiedBadges.last.label, '刮削失败');
  });

  test('网盘卡片汇总真实文件名中的最高技术规格', () {
    const taggedVideos = <CloudFileEntry>[
      CloudFileEntry(
        id: 'video-1',
        remotePath: '/影视/S01E01.1080p.HDR.mkv',
        name: 'S01E01.1080p.HDR.mkv',
        size: 1024,
        modifiedAt: null,
        isDirectory: false,
      ),
      CloudFileEntry(
        id: 'video-2',
        remotePath: '/影视/S01E02.2160p.DV.Atmos.mkv',
        name: 'S01E02.2160p.DV.Atmos.mkv',
        size: 1024,
        modifiedAt: null,
        isDirectory: false,
      ),
    ];
    final data = CloudResourceCardViewData.fromGroup(
      group: CloudResourceMediaGroup(
        stableKey: 'source|show',
        seriesName: '示例',
        displayName: '示例',
        isSeries: true,
        videos: taggedVideos,
        seasons: <CloudResourceSeasonGroup>[],
        record: null,
      ),
      scraping: false,
    );

    expect(
      data.technicalBadges.map((badge) => badge.label),
      ['4K', '杜比视界', 'HDR', '杜比全景声'],
    );
  });

  test('独立视频显示未匹配、失败、未检查和刮削中状态', () {
    CloudResourceCardViewData build(
      CloudResourceTmdbRecord? record, {
      bool scraping = false,
    }) {
      return CloudResourceCardViewData.fromEntry(
        entry: video,
        record: record,
        scraping: scraping,
        hasSubtitle: false,
      );
    }

    final unmatched = CloudResourceTmdbRecord.unmatched(
      sourceId: 'source',
      remoteId: video.id,
      remotePath: video.remotePath,
      displayName: video.name,
      resourceKind: CloudResourceKind.standaloneVideo,
      checkedAt: DateTime.utc(2026, 7, 19),
    );
    final failed = CloudResourceTmdbRecord.failed(
      sourceId: 'source',
      remoteId: video.id,
      remotePath: video.remotePath,
      displayName: video.name,
      resourceKind: CloudResourceKind.standaloneVideo,
      checkedAt: DateTime.utc(2026, 7, 19),
    );
    final unchecked = CloudResourceTmdbRecord.unchecked(
      sourceId: 'source',
      remoteId: video.id,
      remotePath: video.remotePath,
      displayName: video.name,
      resourceKind: CloudResourceKind.standaloneVideo,
      checkedAt: DateTime.utc(2026, 7, 19),
    );

    expect(build(unmatched).badges.single.label, '未匹配');
    expect(build(failed).badges.single.label, '刮削失败');
    expect(build(unchecked).badges.single.label, '未刮削');
    expect(build(null).badges.single.label, '未刮削');
    for (final record in [unmatched, failed, unchecked, null]) {
      final data = build(record);
      expect(data.unifiedBadges.last, same(data.badges.single));
    }
    final scraping = build(failed, scraping: true);
    expect(scraping.badges.single.label, '刮削中');
    expect(scraping.badges.single.loading, isTrue);
  });

  test('缺失或非法元数据会被省略且不产生多余分隔符', () {
    final record = CloudResourceTmdbRecord.matched(
      sourceId: 'source',
      remoteId: directory.id,
      remotePath: directory.remotePath,
      displayName: directory.name,
      resourceKind: CloudResourceKind.directory,
      metadata: TmdbMetadata(
        id: 42,
        mediaType: TmdbMediaType.movie,
        title: '目录原名',
        releaseDate: '日期未知',
        language: 'zh-CN',
        matchedAt: DateTime.utc(2026, 7, 19),
        matchConfidence: 1,
      ),
      checkedAt: DateTime.utc(2026, 7, 19),
    );

    final data = CloudResourceCardViewData.fromEntry(
      entry: directory,
      record: record,
      scraping: false,
      hasSubtitle: false,
    );

    expect(data.title, '目录原名');
    expect(data.subtitle, isEmpty);
    expect(data.details, '影片');
    expect(data.details, isNot(contains('··')));
  });
}

CloudResourceTmdbRecord _matchedRecord() {
  return CloudResourceTmdbRecord.matched(
    sourceId: 'source',
    remoteId: 'folder',
    remotePath: '/影视/目录原名',
    displayName: '目录原名',
    resourceKind: CloudResourceKind.directory,
    metadata: TmdbMetadata(
      id: 42,
      mediaType: TmdbMediaType.tv,
      title: 'TMDB 中文片名',
      rating: 8.7,
      releaseDate: '2025-01-01',
      posterUrl: '/poster.jpg',
      language: 'zh-CN',
      matchedAt: DateTime.utc(2026, 7, 19),
      matchConfidence: 1,
    ),
    posterCachePath: r'C:\cache\poster.jpg',
    checkedAt: DateTime.utc(2026, 7, 19),
  );
}

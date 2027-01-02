import 'dart:io';

import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/features/library/presentation/immersive_media_card.dart';
import 'package:kanyingyin/modules/cloud/cloud_file_entry.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resource_collection.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resource_poster_wall.dart';

void main() {
  test('本地和分类海报把汇总标签传给统一卡片', () {
    final expectations = <String, String>{
      'lib/features/library/presentation/library_media_grid.dart':
          'technicalBadges: item.technicalBadges',
      'lib/features/library/presentation/media_category_page.dart':
          'technicalBadges: info.technicalBadges',
    };
    for (final entry in expectations.entries) {
      expect(
        File(entry.key).readAsStringSync(),
        contains(entry.value),
        reason: entry.key,
      );
    }
  });

  testWidgets('单版本网盘海报在没有实测结果时把文件名标签传给统一卡片', (tester) async {
    const name = '云海.4K.WEB-DL.H265.10bit.AAC.mkv';
    final group = CloudResourceMediaGroup(
      stableKey: 'movie',
      seriesName: '云海',
      isSeries: false,
      videos: const [
        CloudFileEntry(
          id: '1',
          remotePath: '/电影/$name',
          name: name,
          size: 1 << 30,
          modifiedAt: null,
          isDirectory: false,
        ),
      ],
      seasons: const [],
      record: null,
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: CloudResourcePosterWall(
          sourceId: 'cloud',
          collection: CloudResourceCollection(groups: [group]),
          scrapingKeys: const {},
          onOpenGroup: (_) {},
          onEditTitle: (_) {},
          onScrape: (_) {},
          onRematch: (_) {},
        ),
      ),
    ));
    await tester.pumpAndSettle();
    final card =
        tester.widget<ImmersiveMediaCard>(find.byType(ImmersiveMediaCard));
    expect(card.technicalBadges.map((badge) => badge.label),
        containsAll(['4K', 'Web-DL', 'H265', '10bit', 'AAC']));
    expect(tester.takeException(), isNull);
  });
}

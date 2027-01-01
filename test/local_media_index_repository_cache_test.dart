import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kanyingyin/features/settings/application/typed_settings.dart';
import 'package:kanyingyin/modules/local/local_media_index_item.dart';
import 'package:kanyingyin/modules/local/media_location.dart';
import 'package:kanyingyin/modules/local/tmdb_image_override.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/repositories/local_media_index_repository.dart';

void main() {
  test('重复查询复用不可变索引快照且只读取存储一次', () {
    final storage = _CountingStorage(<String, Object?>{
      SettingBoxKey.localMediaIndex: [_item().toJson()],
    });
    final repository = LocalMediaIndexRepository(storage: storage);

    final first = repository.getAll();
    final second = repository.getAll();

    expect(storage.readCountFor(SettingBoxKey.localMediaIndex), 1);
    expect(identical(first, second), isTrue);
    expect(
      () => first.add(_item(path: r'D:\Media\Other.mkv')),
      throwsUnsupportedError,
    );
  });

  test('更新与清空同步刷新缓存且不会重新读取索引存储', () async {
    final storage = _CountingStorage(<String, Object?>{
      SettingBoxKey.localMediaIndex: [_item().toJson()],
    });
    final repository = LocalMediaIndexRepository(storage: storage);
    repository.getAll();

    await repository.updateItem(_item().copyWith(seriesName: '新标题'));
    expect(repository.getAll().single.seriesName, '新标题');
    expect(storage.readCountFor(SettingBoxKey.localMediaIndex), 1);

    await repository.clear();
    expect(repository.getAll(), isEmpty);
    expect(storage.readCountFor(SettingBoxKey.localMediaIndex), 1);
  });

  test('千集作品在同一快照中只保存一份全季目录，重排并重新读取后复用同一对象', () async {
    final storage = _CountingStorage({});
    final repository = LocalMediaIndexRepository(storage: storage);
    final metadata = _catalog(1000);
    final files = [
      for (var i = 1; i <= 1000; i++)
        _item(path: 'D:/Media/$i.mkv').copyWith(
          seasonNumber: 1,
          episodeNumber: i,
          tmdb: i == 2 ? metadata.copyWith() : metadata,
        ),
    ];
    await repository.saveForSource(r'D:\Media', files);
    final rows = storage.values[SettingBoxKey.localMediaIndex] as List;
    expect(rows, hasLength(1000));
    expect(rows.where((row) => row['tmdb']['seasons'] != null), hasLength(1));
    expect(rows.where((row) => row['tmdbRef'] != null), hasLength(999));
    expect(jsonEncode(rows).length, lessThan(2000000));
    final restored = _reload(rows.reversed.toList());
    expect(restored.last.tmdbEpisodeName, '第 1000 集');
    expect(restored.last.tmdb, same(restored.first.tmdb));
    expect(restored.first.tmdb, same(restored[1].tmdb));
    expect(restored[1].toJson()['tmdb']['seasons'], hasLength(1));
  });

  test('兼容旧逐条内嵌的目录，锁定标题和不同语言不共用资料', () async {
    final metadata = _catalog(2);
    final legacy = [
      _item(path: 'D:/Media/1.mkv').copyWith(tmdb: metadata).toJson(),
      _item(path: 'D:/Media/2.mkv').copyWith(tmdb: metadata).toJson(),
      _item(path: 'D:/Media/3.mkv')
          .copyWith(tmdb: metadata.copyWith(title: '人工标题'), titleLocked: true)
          .toJson(),
      _item(path: 'D:/Media/4.mkv')
          .copyWith(tmdb: metadata.copyWith(language: 'ja-JP'))
          .toJson(),
    ];
    final storage = _CountingStorage({SettingBoxKey.localMediaIndex: legacy});
    final repository = LocalMediaIndexRepository(storage: storage);
    final items = repository.getAll();
    expect(items.first.tmdb, same(items[1].tmdb));
    await repository.patchItem(
        items.first, items.first.copyWith(cover: 'a.jpg'));
    final rows = storage.values[SettingBoxKey.localMediaIndex] as List;
    expect(rows.where((row) => row['tmdbRef'] != null), hasLength(1));
    final restored = _reload(rows);
    expect(restored[2].titleLocked, isTrue);
    expect(restored[2].tmdb?.title, '人工标题');
    expect(restored[3].tmdb?.language, 'ja-JP');
  });

  test('自定义图顺序不同也可共用同一目录，Hive 重开后保留特别篇海报与剧照', () async {
    final root = await Directory.systemTemp.createTemp('kyy_local_catalog_');
    addTearDown(() async {
      await Hive.close();
      await root.delete(recursive: true);
    });
    Hive.init(root.path);
    final storage = _CountingStorage({});
    final repository = LocalMediaIndexRepository(storage: storage);
    final first = _catalog(2).copyWith(
      imageOverride: const TmdbImageOverride(
        seasonPosters: {0: 'special.jpg', 1: 'regular.jpg'},
        episodeStills: {'0:1': 'special-still.jpg', '1:1': 'regular-still.jpg'},
      ),
    );
    final second = first.copyWith(
      imageOverride: const TmdbImageOverride(
        seasonPosters: {1: 'regular.jpg', 0: 'special.jpg'},
        episodeStills: {'1:1': 'regular-still.jpg', '0:1': 'special-still.jpg'},
      ),
    );
    expect(first, second);
    expect(first.hashCode, second.hashCode);
    await repository.saveForSource(r'D:\Media', [
      _item(path: 'D:/Media/1.mkv').copyWith(tmdb: first),
      _item(path: 'D:/Media/2.mkv').copyWith(tmdb: second),
    ]);
    final rows = storage.values[SettingBoxKey.localMediaIndex] as List;
    expect(rows.last['tmdbRef'], isNotNull);
    var box = await Hive.openBox<Object?>('index');
    await box.put('rows', rows);
    await box.close();
    box = await Hive.openBox<Object?>('index');
    final restored = _reload(box.get('rows') as List);
    expect(restored.first.tmdb, same(restored.last.tmdb));
    expect(restored.last.tmdb, first);
    expect(restored.last.tmdb!.imageOverride.seasonPosters[0], 'special.jpg');
    expect(restored.last.tmdb!.imageOverride.episodeStills['0:1'],
        'special-still.jpg');
    final modified = Map<String, dynamic>.of(rows.last as Map<String, dynamic>);
    modified['tmdb'] = {
      ...Map<String, dynamic>.from(modified['tmdb'] as Map),
      'overview': '人工简介',
    };
    final different = _reload([rows.first, modified]).last;
    expect(different.tmdb?.overview, '人工简介');
    expect(different.tmdb?.seasons, isEmpty);
  });

  test('缺失、损坏或跨作品的资料引用只回退到本条摘要，文件与人工季集仍可读取', () async {
    final storage = _CountingStorage({});
    final repository = LocalMediaIndexRepository(storage: storage);
    final metadata = _catalog(2);
    final first = _item(path: 'D:/Media/1.mkv').copyWith(tmdb: metadata);
    final next = _item(path: 'D:/Media/2.mkv').copyWith(
      seasonNumber: 1,
      episodeNumber: 2,
      manualOverride: true,
      tmdb: metadata,
    );
    await repository.saveForSource(r'D:\Media', [first, next]);
    final rows = storage.values[SettingBoxKey.localMediaIndex] as List;
    final owner = rows.first as Map<String, dynamic>;
    final reference = rows.last as Map<String, dynamic>;
    expect(_reload(rows).last.tmdbEpisodeName, '第 2 集');
    final damaged = {
      ...owner,
      'tmdb': {...metadata.toJson(), 'title': '其他作品'}
    };
    for (final broken in [
      [reference],
      [damaged, reference],
      [
        owner,
        {...reference, 'tmdbRef': 99}
      ],
      [
        owner,
        {...reference, 'tmdbRef': '已失效'}
      ],
    ]) {
      final restored = _reload(broken);
      expect(restored, hasLength(broken.length));
      expect(restored.last.path, next.path);
      expect(restored.last.tmdb?.title, metadata.title);
      expect(restored.last.manualOverride, isTrue);
      expect(restored.last.episodeNumber, 2);
      expect(restored.last.tmdb?.seasons, isEmpty);
    }
    await repository.saveForSource(r'D:\Media', [next]);
    final rewritten = storage.values[SettingBoxKey.localMediaIndex] as List;
    expect(rewritten.single['tmdbRef'], isNull);
    expect(_reload(rewritten).single.tmdbEpisodeName, '第 2 集');
  });

  test('修复快照跳过并发手工修改，删除后重新添加同一对象也不会复活旧任务', () async {
    final storage = _CountingStorage({});
    final repository = LocalMediaIndexRepository(storage: storage);
    final a = _item(path: 'D:/Media/1.mkv');
    final b = _item(path: 'D:/Media/2.mkv');
    await repository.saveForSource(r'D:\Media', [a, b]);
    final originals = {a.id: a, b.id: b};
    final updates = {
      a.id: a.copyWith(seasonNumber: 2),
      b.id: b.copyWith(seasonNumber: 2)
    };
    await repository.patchItem(
        a, a.copyWith(manualOverride: true, seasonNumber: 3));
    expect(
        await repository.patchUnchangedItems(updates, originals: originals), 1);
    expect(repository.getByPath(a.path)?.seasonNumber, 3);
    expect(repository.getByPath(b.path)?.seasonNumber, 2);
    await repository.removeSourceLocation(a.sourceLocation);
    await repository.saveForSourceLocation(a.sourceLocation, [a, b]);
    expect(
        await repository.patchUnchangedItems(updates, originals: originals), 0);
    final current = repository.getByPath(a.path)!;
    await repository.patchItem(current, current.copyWith(cover: 'new.jpg'));
    expect(repository.getByPath(a.path)?.cover, 'new.jpg');
  });

  test('文档 URI 按大小写敏感稳定 ID 保存、查询和删除', () async {
    final storage = _CountingStorage(<String, Object?>{});
    final repository = LocalMediaIndexRepository(storage: storage);
    final source = MediaLocation.document(
      uri: 'content://provider/document/Root',
      treeUri: 'content://provider/tree/Root',
    );
    final parent = MediaLocation.document(
      uri: 'content://provider/document/Season',
      treeUri: source.treeUri!,
    );
    final media = MediaLocation.document(
      uri: 'content://provider/document/Video%3A1',
      treeUri: source.treeUri!,
    );
    final item = LocalMediaIndexItem(
      location: media,
      parentLocation: parent,
      sourceLocation: source,
      name: '01.mkv',
      size: 100,
      modified: DateTime(2026),
      seriesName: '剧集',
      indexedAt: DateTime(2026),
    );

    await repository.saveForSourceLocation(source, [item]);

    expect(repository.getByLocation(media), same(item));
    expect(repository.getBySourceLocation(source), [item]);
    expect(
      repository.getByLocation(
        MediaLocation.document(
          uri: 'content://provider/document/video%3A1',
          treeUri: source.treeUri!,
        ),
      ),
      isNull,
    );

    await repository.removeSourceLocation(source);
    expect(repository.getAll(), isEmpty);
  });
}

List<LocalMediaIndexItem> _reload(List<Object?> rows) =>
    LocalMediaIndexRepository(
      storage: _CountingStorage({SettingBoxKey.localMediaIndex: rows}),
    ).getAll();

TmdbMetadata _catalog(int count) => TmdbMetadata(
      id: 42,
      mediaType: TmdbMediaType.tv,
      title: '长篇剧集',
      language: 'zh-CN',
      matchedAt: DateTime.utc(2026),
      matchConfidence: 1,
      seasons: [
        TmdbSeasonMetadata(
          id: 10,
          seasonNumber: 1,
          name: '第一季',
          episodeCount: count,
          episodes: [
            for (var i = 1; i <= count; i++)
              TmdbEpisodeMetadata(id: i, episodeNumber: i, name: '第 $i 集'),
          ],
        ),
      ],
    );

LocalMediaIndexItem _item({String path = r'D:\Media\Movie.mkv'}) {
  return LocalMediaIndexItem(
    path: path,
    name: path.split(r'\').last,
    parentPath: r'D:\Media',
    sourcePath: r'D:\Media',
    size: 100,
    modified: DateTime(2026, 7, 24),
    seriesName: '影片',
    indexedAt: DateTime(2026, 7, 24),
  );
}

class _CountingStorage implements LocalMediaIndexStorage {
  _CountingStorage(this.values);

  final Map<String, Object?> values;
  final Map<String, int> _reads = {};

  int readCountFor(String key) => _reads[key] ?? 0;

  @override
  Object? read(String key, {Object? defaultValue}) {
    _reads.update(key, (count) => count + 1, ifAbsent: () => 1);
    return values[key] ?? defaultValue;
  }

  @override
  Future<void> write(String key, Object? value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

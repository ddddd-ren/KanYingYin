import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/features/library/application/media_watch_state.dart';
import 'package:kanyingyin/features/player/application/player_bookmark.dart';

void main() {
  test('海报仅显示相同来源且尚未被替换的文件进度，缺少记录的集数按零计入', () {
    final now = DateTime(2027, 1, 1);
    final states = {
      'a|1': MediaWatchState(
        watched: false,
        position: const Duration(seconds: 45),
        duration: const Duration(seconds: 90),
        updatedAt: now,
      ),
      'a|2': MediaWatchState(
        watched: true,
        position: Duration.zero,
        duration: Duration.zero,
        updatedAt: now,
      ),
      'a|3': MediaWatchState(
        watched: false,
        position: Duration.zero,
        duration: Duration.zero,
        updatedAt: now,
      ),
    };
    expect(posterWatchProgress(states, const []), isNull);
    expect(posterWatchProgress(states, [(key: 'b|1', modified: now)]), isNull);
    expect(posterWatchProgress(states, [(key: 'a|3', modified: null)]), isNull);
    expect(
        posterWatchProgress(states, [
          (key: 'a|2', modified: now.add(const Duration(seconds: 1))),
        ]),
        isNull);
    expect(
        posterWatchProgress(states, [
          (key: 'a|1', modified: now),
          (key: 'a|2', modified: null),
          (key: 'a|4', modified: null),
        ]),
        0.5);
  });

  test('临近末尾不推断已看，真实完播持久保存且重播不清除', () async {
    final storage = _Storage();
    final repo = MediaWatchStateRepository(storage);
    await repo.record('local|a',
        position: const Duration(seconds: 98),
        duration: const Duration(seconds: 100),
        completed: false);
    expect(repo.loadAll()['local|a']!.watched, isFalse);
    await repo.record('local|a',
        position: const Duration(seconds: 100),
        duration: const Duration(seconds: 100),
        completed: true);
    await repo.record('local|a',
        position: const Duration(seconds: 10),
        duration: const Duration(seconds: 100),
        completed: false);
    expect(MediaWatchStateRepository(storage).loadAll()['local|a']!.watched,
        isTrue);
    await repo.setWatched(['local|a'], false);
    expect(repo.loadAll()['local|a']!.progress, 0);
    expect(repo.loadAll()['local|a']!.watched, isFalse);
  });
  test('并发手动标记不丢失且不限制为历史的一百项', () async {
    final repo = MediaWatchStateRepository(_Storage());
    await Future.wait(
        List.generate(105, (i) => repo.setWatched(['source|$i'], true)));
    expect(repo.loadAll(), hasLength(105));
    expect(mediaWatchKey(localPath: r'D:\Videos\A.mkv'),
        'local|d:\\videos\\a.mkv');
    expect(mediaWatchKey(sourceId: 'disk', remoteId: 'file'), 'disk|file');
  });
}

class _Storage implements PlayerBookmarkStorage {
  Object? value;
  @override
  Object? read() => value;
  @override
  Future<void> write(Object value) async {
    this.value = value;
  }
}

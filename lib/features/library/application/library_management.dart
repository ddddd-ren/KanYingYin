import 'package:kanyingyin/features/library/application/media_library_classification.dart';
import 'package:kanyingyin/features/library/application/media_library_query.dart';
import 'package:kanyingyin/features/library/application/media_library_user_state.dart';
import 'package:kanyingyin/features/library/application/media_watch_state.dart';
import 'package:kanyingyin/features/settings/application/typed_settings.dart';
import 'package:kanyingyin/services/cloud/cloud_media_library.dart';
import 'package:kanyingyin/utils/user_data_mutation_lock.dart';

enum SmartWatch {
  any('不限'),
  unwatched('未开始'),
  inProgress('观看中'),
  watched('已看完');

  const SmartWatch(this.label);
  final String label;
}

/// 只保存筛选规则。作品和观看状态始终从当前片库取值。
class SmartCollection {
  const SmartCollection({
    required this.id,
    required this.name,
    this.fromYear,
    this.toYear,
    this.minRating,
    this.genre,
    this.watch = SmartWatch.any,
  });

  final String id;
  final String name;
  final int? fromYear;
  final int? toYear;
  final double? minRating;
  final String? genre;
  final SmartWatch watch;

  String get description => [
        if (fromYear != null || toYear != null)
          '${fromYear ?? '不限'} 年至 ${toYear ?? '不限'} 年',
        if (minRating != null) '评分 ≥ $minRating',
        if (genre != null) genre!,
        if (watch != SmartWatch.any) watch.label,
      ].join(' · ');

  void validate() {
    if (id.trim().isEmpty ||
        name.trim().isEmpty ||
        name.length > MediaLibraryUserState.maxCollectionLength) {
      throw const FormatException('请填写 1 至 32 个字的合集名称');
    }
    if ([fromYear, toYear].whereType<int>().any((y) => y < 1000 || y > 9999) ||
        (fromYear != null && toYear != null && fromYear! > toYear!)) {
      throw const FormatException('请输入四位年份，起始年份不能晚于结束年份');
    }
    if (minRating != null &&
        (!minRating!.isFinite || minRating! < 0 || minRating! > 10)) {
      throw const FormatException('最低评分应在 0 到 10 之间');
    }
    if (genre?.trim().isEmpty == true || description.isEmpty) {
      throw const FormatException('请至少设置一项筛选条件');
    }
  }

  bool matches(
    MediaLibrarySeries series, {
    MediaLibraryUserState? userState,
    Map<String, MediaWatchState> watchStates = const {},
    MediaClassificationMode mode = MediaClassificationMode.conservative,
  }) {
    if (fromYear != null || toYear != null) {
      final date = series.tmdbReleaseDate ?? series.tmdbMetadata?.releaseDate;
      final year = int.tryParse(date?.split('-').first.trim() ?? '');
      if (year == null ||
          year < (fromYear ?? 1000) ||
          year > (toYear ?? 9999)) {
        return false;
      }
    }
    if (minRating != null) {
      final rating = series.tmdbRating ?? series.tmdbMetadata?.rating;
      if (rating == null ||
          !rating.isFinite ||
          rating < minRating! ||
          rating > 10) {
        return false;
      }
    }
    if (genre != null &&
        !const MediaLibraryQuery()
            .genresForSeries(series, state: userState, mode: mode)
            .contains(genre)) {
      return false;
    }
    if (watch == SmartWatch.any) return true;
    if (mediaSeriesWatched(series, watchStates)) {
      return watch == SmartWatch.watched;
    }
    final started = series.episodes.any((episode) =>
        (mediaWatchStateForEpisode(episode, watchStates)?.progress ?? 0) > 0);
    return watch == (started ? SmartWatch.inProgress : SmartWatch.unwatched);
  }

  Map<String, Object> toJson() => {
        'id': id,
        'name': name.trim(),
        if (fromYear != null) 'fromYear': fromYear!,
        if (toYear != null) 'toYear': toYear!,
        if (minRating != null) 'minRating': minRating!,
        if (genre != null) 'genre': genre!,
        'watch': watch.name,
      };

  factory SmartCollection.fromJson(Map<Object?, Object?> json) {
    final rule = SmartCollection(
      id: json['id'] as String,
      name: json['name'] as String,
      fromYear: json['fromYear'] as int?,
      toYear: json['toYear'] as int?,
      minRating: (json['minRating'] as num?)?.toDouble(),
      genre: json['genre'] as String?,
      watch: SmartWatch.values.byName(json['watch'] as String),
    );
    rule.validate();
    return rule;
  }
}

class LibraryManagementStore {
  const LibraryManagementStore(this._settings);
  final TypedSettings _settings;
  static const rulesKey = 'librarySmartCollections';
  static const versionsKey = 'libraryPreferredVersions';

  Map<Object?, Object?> _read(String key) {
    final data = _settings.readRaw(key);
    if (data == null) return {};
    if (data is! Map) throw const FormatException('片库设置读取失败，原有设置已保留');
    return Map<Object?, Object?>.of(data);
  }

  Iterable<SmartCollection> _decode(Map<Object?, Object?> data) sync* {
    for (final entry in data.entries) {
      final raw = entry.value;
      if (raw is! Map) continue;
      try {
        final rule = SmartCollection.fromJson(raw);
        if (rule.id == entry.key) yield rule;
      } on Object {
        // 单条损坏不影响其他规则，后续编辑也保留原始记录。
      }
    }
  }

  List<SmartCollection> get rules =>
      _decode(_read(rulesKey)).toList(growable: false);

  Future<void> save(SmartCollection rule) =>
      userDataMutationLock.synchronized(() async {
        rule.validate();
        final data = _read(rulesKey);
        if (_decode(data).any((item) =>
            item.id != rule.id &&
            item.name.trim().toLowerCase() == rule.name.trim().toLowerCase())) {
          throw const FormatException('已有同名智能合集，请换一个名称');
        }
        data[rule.id] = rule.toJson();
        await _settings.write(rulesKey, data);
      });

  Future<void> remove(String id) => userDataMutationLock.synchronized(() async {
        final data = _read(rulesKey)..remove(id);
        await _settings.write(rulesKey, data);
      });

  String? preferred(String scope) {
    final data = _settings.readRaw(versionsKey);
    final value = data is Map ? data[scope] : null;
    return value is String ? value : null;
  }

  Future<void> prefer(String scope, String? key) =>
      userDataMutationLock.synchronized(() async {
        final data = _read(versionsKey);
        if (key == null) {
          data.remove(scope);
        } else {
          data[scope] = key;
        }
        await _settings.write(versionsKey, data);
      });
}

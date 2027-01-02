import 'package:flutter/foundation.dart';
import 'package:kanyingyin/features/episode_matching/domain/episode_link_plan.dart';
import 'package:kanyingyin/features/episode_matching/domain/manual_episode_match.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/services/tmdb/tmdb_episode_matcher.dart';
import 'package:kanyingyin/services/tmdb/tmdb_episode_section.dart';
import 'package:kanyingyin/services/tmdb/tmdb_error.dart';
import 'package:kanyingyin/services/tmdb/tmdb_metadata_merge_policy.dart';
import 'package:path/path.dart' as p;

typedef ManualEpisodeDetailsLoader = Future<TmdbMetadata> Function(
  int id,
  TmdbMediaType mediaType,
  String language,
);
typedef ManualEpisodeSeasonLoader = Future<TmdbSeasonMetadata> Function(
  int id,
  int seasonNumber,
  String language,
);

final class ManualEpisodeMatchController extends ChangeNotifier {
  ManualEpisodeMatchController({
    required TmdbMetadata selectedSeries,
    required List<ManualEpisodeMatchItem> items,
    required ManualEpisodeDetailsLoader loadDetails,
    required ManualEpisodeSeasonLoader loadSeason,
    this.requestedIds = const {},
  })  : _metadata = selectedSeries,
        _items = List<ManualEpisodeMatchItem>.unmodifiable(items),
        _loadDetails = loadDetails,
        _loadSeason = loadSeason;

  TmdbMetadata _metadata;
  final List<ManualEpisodeMatchItem> _items;
  final Set<String> requestedIds;
  final _linked = <String, ManualEpisodeAssignment>{};
  final _review = <String>{};
  final _pending = <String>{};
  final _unchecked = <String>{};
  final _excludedAssignments = <String, ManualEpisodeAssignment>{};
  ManualEpisodeAssignment? _initialAnchor;
  String? _focusId;
  bool _onlyCurrent = false;

  bool get onlyCurrent => _onlyCurrent;
  String? get focusId => requestedIds.singleOrNull ?? _focusId;
  bool get hasLinkPreview => requestedIds.isNotEmpty;
  Set<String> get automaticIds => _onlyCurrent
      ? const {}
      : {
          for (final id in _linked.keys)
            if (!_unchecked.contains(id) &&
                !_review.contains(id) &&
                _assignments.containsKey(id))
              id,
        };
  Set<String> get excludedIds =>
      _onlyCurrent ? const {} : Set.unmodifiable(_unchecked);
  bool isEdited(String id) => _edited.contains(id) || !_linked.containsKey(id);
  bool isProposal(String id) => _review.contains(id);
  bool isConfirmedProposal(String id) =>
      _review.contains(id) && _assignments.containsKey(id);
  bool isPending(String id) => _pending.contains(id);
  bool isSelected(String id) =>
      (!_onlyCurrent || id == focusId) &&
      !_unchecked.contains(id) &&
      _assignments.containsKey(id) &&
      (!_requireItem(id).manualOverride || _edited.contains(id));
  bool canToggle(String id) =>
      (!_onlyCurrent || id == focusId) &&
      (!_requireItem(id).manualOverride || _edited.contains(id)) &&
      (_assignments.containsKey(id) ||
          _linked.containsKey(id) ||
          _excludedAssignments.containsKey(id));

  void setOnlyCurrent(bool value) {
    if (value && focusId == null) return;
    _onlyCurrent = value;
    notifyListeners();
  }

  void setIncluded(String id, bool value) {
    if (!canToggle(id)) return;
    ManualEpisodeAssignment? restored;
    if (value) {
      _unchecked.remove(id);
      if (_linked[id] case final assignment?) _assignments[id] = assignment;
      restored = _excludedAssignments[id];
      if (restored != null) _assignments[id] = restored;
    } else {
      _unchecked.add(id);
      final assignment = _assignments[id] ?? _linked[id];
      if (assignment != null) _excludedAssignments[id] = assignment;
    }
    _rebuildLinks(acceptedAdditional: restored == null ? const [] : [restored]);
    if (value) _excludedAssignments.remove(id);
    notifyListeners();
  }

  bool get hasUnselectedProposals =>
      !_onlyCurrent &&
      _review.any(
          (id) => !_unchecked.contains(id) && !_assignments.containsKey(id));

  void includeProposals() {
    if (!hasUnselectedProposals) return;
    for (final id in _review) {
      if (!_unchecked.contains(id)) _assignments[id] = _linked[id]!;
    }
    notifyListeners();
  }

  final ManualEpisodeDetailsLoader _loadDetails;
  final ManualEpisodeSeasonLoader _loadSeason;
  final Map<int, TmdbSeasonMetadata> _loadedSeasons =
      <int, TmdbSeasonMetadata>{};
  final Map<String, ManualEpisodeAssignment> _assignments =
      <String, ManualEpisodeAssignment>{};
  final Set<String> _edited = {};
  final Map<String, String> _suggestedBy = {};
  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  bool loadingDetails = false;
  bool loadingSeason = false;
  String? operationError;
  Future<void> Function()? _retry;
  bool get canRetry =>
      !_disposed && !loadingDetails && !loadingSeason && _retry != null;

  Future<void> retry() async {
    if (!canRetry) return;
    try {
      await _retry!();
    } on Object {
      // 加载方法已记录提示及下一次重试所需的季度。
    }
  }

  int? selectedSeasonNumber;
  TmdbEpisodeSection? _selectedSection;

  TmdbEpisodeSection? get selectedSection => _selectedSection;
  List<TmdbEpisodeSection> get availableSections =>
      TmdbEpisodeSection.verified(_metadata);

  TmdbMetadata get metadata => _metadata;
  List<ManualEpisodeMatchItem> get items => _items;

  List<TmdbSeasonMetadata> get availableSeasons {
    final seasons = _metadata.seasons
        .where((season) =>
            season.seasonNumber >= 0 &&
            (season.needsRetry ||
                season.episodeCount > 0 ||
                season.episodes.isNotEmpty))
        .toList(growable: false)
      ..sort(
          (first, second) => first.seasonNumber.compareTo(second.seasonNumber));
    return seasons;
  }

  List<TmdbEpisodeMetadata> get episodes {
    final section = _selectedSection;
    if (section != null) {
      return section.items.map((item) => item.episode).toList(growable: false);
    }
    final seasonNumber = selectedSeasonNumber;
    if (seasonNumber == null) return const <TmdbEpisodeMetadata>[];
    return _loadedSeasons[seasonNumber]?.episodes ??
        const <TmdbEpisodeMetadata>[];
  }

  List<ManualEpisodeAssignment> get assignments {
    final protected = {
      for (final item in _items)
        if (item.manualOverride) item.resourceId,
    };
    return List.unmodifiable(_assignments.values.where((assignment) =>
        (!_onlyCurrent || assignment.resourceId == focusId) &&
        !_unchecked.contains(assignment.resourceId) &&
        (!protected.contains(assignment.resourceId) ||
            _edited.contains(assignment.resourceId))));
  }

  bool get canComplete =>
      selectedSeasonNumber != null &&
      episodes.isNotEmpty &&
      !loadingSeason &&
      !loadingDetails &&
      assignments.isNotEmpty;

  ManualEpisodeAssignment? assignmentFor(String resourceId) {
    return _assignments[resourceId] ?? _linked[resourceId];
  }

  Future<void> initialize() async {
    if (_disposed || loadingDetails || loadingSeason) return;
    if (_metadata.mediaType != TmdbMediaType.tv) {
      throw StateError('剧集匹配只支持 TMDB 电视剧');
    }
    loadingDetails = true;
    operationError = null;
    _retry = null;
    notifyListeners();
    try {
      final details = await _loadDetails(
        _metadata.id,
        TmdbMediaType.tv,
        _metadata.language,
      );
      if (_disposed) return;
      if (details.mediaType != TmdbMediaType.tv || details.id != _metadata.id) {
        throw StateError('TMDB 返回的剧集与所选作品不符');
      }
      _metadata = details;
      if (availableSeasons.isEmpty) {
        operationError = tmdbIncompleteSeasonMessage;
      }
    } on Object catch (error) {
      operationError = tmdbErrorMessage(error, fallback: 'TMDB 剧集资料加载失败，请重试');
      if (isRetryableTmdbError(error)) _retry = initialize;
      rethrow;
    } finally {
      loadingDetails = false;
      if (!_disposed) notifyListeners();
    }
    if (_disposed) return;
    final seasons = availableSeasons;
    if (seasons.length == 1) {
      await selectSeason(seasons.single.seasonNumber);
    }
  }

  Future<void> selectSeason(int seasonNumber) => _select(seasonNumber, null);

  Future<void> selectSection(TmdbEpisodeSection section) =>
      _select(section.seasonNumber, section);

  Future<void> _select(int seasonNumber, TmdbEpisodeSection? section) async {
    if (_disposed || loadingDetails || loadingSeason) return;
    final summary = availableSeasons
        .where((season) => season.seasonNumber == seasonNumber)
        .singleOrNull;
    operationError = null;
    _retry = null;
    loadingSeason = true;
    notifyListeners();
    try {
      if (summary == null) throw StateError(tmdbNotFoundMessage);
      final complete = !summary.needsRetry &&
              summary.episodes.isNotEmpty &&
              summary.episodes.length >= summary.episodeCount
          ? summary
          : null;
      final season = _loadedSeasons[seasonNumber] ??
          complete ??
          await _loadSeason(
            _metadata.id,
            seasonNumber,
            _metadata.language,
          );
      if (_disposed) return;
      if (season.seasonNumber != seasonNumber ||
          summary.id > 0 && season.id > 0 && season.id != summary.id ||
          season.needsRetry ||
          season.episodes.isEmpty ||
          season.episodes.length < summary.episodeCount ||
          season.episodes.length < season.episodeCount ||
          season.episodes.any((item) => item.episodeNumber <= 0) ||
          season.episodes.map((item) => item.episodeNumber).toSet().length !=
              season.episodes.length) {
        throw StateError(tmdbIncompleteSeasonMessage);
      }
      final merged = identical(summary, season)
          ? summary
          : const TmdbMetadataMergePolicy().mergeSeason(season, summary);
      final updated = identical(summary, merged)
          ? _metadata
          : _mergeSeason(_metadata, merged);
      final verified = section == null
          ? null
          : TmdbEpisodeSection.verified(updated)
              .where((item) => item.key == section.key)
              .singleOrNull;
      if (section != null && verified == null) {
        throw StateError('该分组与 TMDB 标准剧集不符，请重新加载');
      }
      _loadedSeasons[seasonNumber] = merged;
      _metadata = updated;
      _selectedSection = verified;
      selectedSeasonNumber = seasonNumber;
      _applyInitialAssignments(merged);
    } on Object catch (error) {
      operationError = tmdbErrorMessage(
        error,
        fallback: tmdbIncompleteSeasonMessage,
      );
      if (isTmdbNotFound(error)) {
        _loadedSeasons.remove(seasonNumber);
        _metadata = _metadata.copyWith(seasons: [
          for (final season in _metadata.seasons)
            if (season.seasonNumber != seasonNumber) season,
        ]);
      } else if (summary != null && isRetryableTmdbError(error)) {
        _retry = () => _select(seasonNumber, section);
      }
      rethrow;
    } finally {
      loadingSeason = false;
      if (!_disposed) notifyListeners();
    }
  }

  void assignEpisode(String resourceId, int episodeNumber) {
    final seasonNumber = selectedSeasonNumber;
    if (seasonNumber == null ||
        !episodes.any((episode) => episode.episodeNumber == episodeNumber)) {
      throw StateError('选择的集不属于当前季度');
    }
    final selected = _requireItem(resourceId);
    _markEdited(resourceId);
    _assignments[resourceId] = ManualEpisodeAssignment.mapped(
      resourceId: resourceId,
      seasonNumber: seasonNumber,
      episodeNumber: episodeNumber,
    );
    if (requestedIds.isNotEmpty &&
        seasonNumber > 0 &&
        _selectedSection == null) {
      if (requestedIds.contains(resourceId)) {
        _focusId = resourceId;
      }
      _rebuildLinks();
    } else {
      _suggestSiblings(selected, seasonNumber, episodeNumber);
    }
    notifyListeners();
  }

  void _rebuildLinks({
    Iterable<ManualEpisodeAssignment> acceptedAdditional = const [],
  }) {
    if (!hasLinkPreview ||
        (selectedSeasonNumber ?? 0) <= 0 ||
        _selectedSection != null) {
      return;
    }
    final accepted = {
      for (final id in _review)
        if (_assignments[id] case final assignment?)
          (id, assignment.seasonNumber, assignment.episodeNumber),
      for (final assignment in acceptedAdditional)
        (
          assignment.resourceId,
          assignment.seasonNumber,
          assignment.episodeNumber
        ),
    };
    for (final id in _linked.keys) {
      _assignments.remove(id);
    }
    _linked.clear();
    _review.clear();
    _pending.clear();
    // 预选项不是第二条人工证据。修改任意集后只按仍勾选的人工集号推算。
    final anchors = [
      for (final a in _assignments.values)
        if (_edited.contains(a.resourceId) &&
            !_unchecked.contains(a.resourceId) &&
            a.mode == ManualEpisodeAssignmentMode.mapped)
          a,
    ];
    final initial = _initialAnchor;
    if (initial != null && !_edited.contains(initial.resourceId)) {
      if (anchors.isEmpty) {
        _assignments[initial.resourceId] = initial;
        if (!_unchecked.contains(initial.resourceId)) anchors.add(initial);
      } else {
        _assignments.remove(initial.resourceId);
      }
    }
    if (anchors.isEmpty) return;
    final plan = const EpisodeLinkPlanner().plan(
      metadata: _metadata,
      items: _items,
      anchors: anchors,
      excludedIds: {
        ..._unchecked,
        for (final id in _edited)
          if (_unchecked.contains(id) ||
              _assignments[id]?.mode != ManualEpisodeAssignmentMode.mapped)
            id,
      },
    );
    _pending.addAll(plan.pendingIds);
    for (final a in plan.automatic) {
      _linked[a.resourceId] = a;
      _assignments[a.resourceId] = a;
    }
    for (final a in plan.proposals) {
      _linked[a.resourceId] = a;
      _review.add(a.resourceId);
      if (accepted.contains((a.resourceId, a.seasonNumber, a.episodeNumber))) {
        _assignments[a.resourceId] = a;
      }
    }
  }

  // 预选只作用于用户实际点选的那组文件。其他目录即使在同一张作品卡片内也要独立确认。
  void _suggestSiblings(
      ManualEpisodeMatchItem selected, int season, int number) {
    final path = selected.originalPath;
    if (path == null || path.isEmpty) return;
    final parent = p.posix.dirname(path.replaceAll('\\', '/'));
    if (parent == '.' || parent.isEmpty) return;
    final files = <TmdbEpisodeSource>[];
    for (final item in _items) {
      final original = item.originalPath;
      if (item.sourceId != selected.sourceId ||
          original == null ||
          p.posix.dirname(original.replaceAll('\\', '/')) != parent ||
          item.seriesKey != selected.seriesKey ||
          item.tmdbId != null && item.tmdbId != _metadata.id ||
          (item.seriesKey ?? '').trim().isEmpty && item.tmdbId == null) {
        continue;
      }
      final anchor = item.resourceId == selected.resourceId;
      if (!anchor &&
          (_edited.contains(item.resourceId) || item.manualOverride)) {
        continue;
      }
      files.add(TmdbEpisodeSource(
        id: item.resourceId,
        path: original,
        manual: anchor,
        seasonNumber: anchor ? season : item.automaticSeasonNumber,
        episodeNumber: anchor ? number : item.automaticEpisodeNumber,
        absoluteEpisodeNumber: item.absoluteEpisodeNumber,
      ));
    }
    if (!files.any((file) => file.manual)) return;
    final decisions = const TmdbEpisodeMatcher()
        .match(_metadata, files, section: _selectedSection);
    for (final entry in decisions.entries) {
      final decision = entry.value;
      if (_edited.contains(entry.key) ||
          !decision.matched ||
          decision.seasonNumber != season ||
          _selectedSection?.byEpisode.containsKey(decision.episodeNumber) ==
              false ||
          decision.episode == null) {
        continue;
      }
      _suggestedBy[entry.key] = selected.resourceId;
      _assignments[entry.key] = ManualEpisodeAssignment.mapped(
        resourceId: entry.key,
        seasonNumber: season,
        episodeNumber: decision.episodeNumber!,
      );
    }
  }

  void _markEdited(String resourceId) {
    _edited.add(resourceId);
    _excludedAssignments.remove(resourceId);
    _unchecked.remove(resourceId);
    _linked.remove(resourceId);
    _review.remove(resourceId);
    _pending.remove(resourceId);
    _suggestedBy.remove(resourceId);
    _suggestedBy.removeWhere((id, anchor) {
      if (anchor != resourceId) return false;
      _assignments.remove(id);
      return true;
    });
  }

  void keepOriginal(String resourceId) {
    _requireItem(resourceId);
    _markEdited(resourceId);
    _assignments[resourceId] = ManualEpisodeAssignment.keepOriginal(resourceId);
    _rebuildLinks();
    notifyListeners();
  }

  void restoreAutomatic(String resourceId) {
    _requireItem(resourceId);
    _markEdited(resourceId);
    _assignments[resourceId] =
        ManualEpisodeAssignment.restoreAutomatic(resourceId);
    _rebuildLinks();
    notifyListeners();
  }

  void clearAssignment(String resourceId) {
    _requireItem(resourceId);
    _markEdited(resourceId);
    _assignments.remove(resourceId);
    _unchecked.add(resourceId);
    _rebuildLinks();
    notifyListeners();
  }

  void _applyInitialAssignments(TmdbSeasonMetadata season) {
    _assignments.clear();
    _edited.clear();
    _suggestedBy.clear();
    _linked.clear();
    _review.clear();
    _pending.clear();
    _unchecked.clear();
    _excludedAssignments.clear();
    _initialAnchor = null;
    _focusId = null;
    if (requestedIds.length != 1) _onlyCurrent = false;
    final scopes = <(String, String, String?), List<ManualEpisodeMatchItem>>{};
    for (final item in _items) {
      final path = item.originalPath;
      if (path == null || path.isEmpty) continue;
      final directory = p.posix.dirname(path.replaceAll('\\', '/'));
      (scopes[(item.sourceId, directory, item.seriesKey)] ??= []).add(item);
    }
    final validEpisodes =
        episodes.map((episode) => episode.episodeNumber).toSet();
    final matches = <String, TmdbEpisodeDecision>{};
    for (final scope in scopes.values) {
      final sources = [
        for (final item in scope)
          if (_canSuggest(item, multiple: scopes.length > 1))
            TmdbEpisodeSource(
              id: item.resourceId,
              path: item.originalPath!,
              manual: item.manualOverride,
              seasonNumber: item.manualOverride
                  ? item.existingSeasonNumber
                  : item.automaticSeasonNumber,
              episodeNumber: item.manualOverride
                  ? item.existingEpisodeNumber
                  : item.automaticEpisodeNumber,
              absoluteEpisodeNumber: item.absoluteEpisodeNumber,
            ),
      ];
      // 多目录只采用各自路径能核实的分组。不能将当前选择套到其他目录的 01。
      matches.addAll(const TmdbEpisodeMatcher().match(
        _metadata,
        sources,
        section: _selectedSection,
        requireSectionEvidence: scopes.length > 1,
      ));
    }
    for (final item in _items) {
      if (item.manualOverride) {
        final episodeNumber = item.existingEpisodeNumber;
        if (item.existingSeasonNumber == season.seasonNumber &&
            episodeNumber != null &&
            validEpisodes.contains(episodeNumber)) {
          _assignments[item.resourceId] = ManualEpisodeAssignment.mapped(
            resourceId: item.resourceId,
            seasonNumber: season.seasonNumber,
            episodeNumber: episodeNumber,
          );
        } else if (episodeNumber == null) {
          _assignments[item.resourceId] =
              ManualEpisodeAssignment.keepOriginal(item.resourceId);
        }
        continue;
      }
      if (requestedIds.isNotEmpty && !requestedIds.contains(item.resourceId)) {
        continue;
      }
      if (item.tmdbId != null && item.tmdbId != _metadata.id) continue;
      final match = matches[item.resourceId];
      if (match == null && (item.originalPath ?? '').isNotEmpty) continue;
      if (match != null && (!match.matched || match.episode == null)) continue;
      final episodeNumber = match?.episodeNumber ?? item.automaticEpisodeNumber;
      if ((match?.seasonNumber ?? item.automaticSeasonNumber) ==
              season.seasonNumber &&
          episodeNumber != null &&
          validEpisodes.contains(episodeNumber)) {
        _assignments[item.resourceId] = ManualEpisodeAssignment.mapped(
          resourceId: item.resourceId,
          seasonNumber: season.seasonNumber,
          episodeNumber: episodeNumber,
        );
      }
    }
    if (requestedIds.isEmpty ||
        season.seasonNumber <= 0 ||
        _selectedSection != null) {
      return;
    }
    final anchor = _items
        .where((item) =>
            requestedIds.contains(item.resourceId) &&
            !item.manualOverride &&
            _assignments[item.resourceId]?.mode ==
                ManualEpisodeAssignmentMode.mapped)
        .firstOrNull;
    if (anchor != null) {
      _focusId = anchor.resourceId;
      _initialAnchor = _assignments[anchor.resourceId];
      for (final item in _items) {
        if (!item.manualOverride && item.resourceId != _focusId) {
          _assignments.remove(item.resourceId);
        }
      }
      _rebuildLinks();
    }
  }

  bool _canSuggest(ManualEpisodeMatchItem item, {required bool multiple}) {
    final path = item.originalPath;
    if (path == null || path.isEmpty) return false;
    if (item.tmdbId != null) return item.tmdbId == _metadata.id;
    if (item.manualOverride || (item.seriesKey ?? '').trim().isEmpty) {
      return false;
    }
    final identity = _titleKey(item.seriesKey!);
    final normalizedPath = _titleKey(path);
    for (final title in [
      _metadata.title,
      ..._metadata.aliases,
      if (_metadata.originalTitle case final name?) name,
    ]) {
      final key = _titleKey(title);
      if (key.length >= 2 &&
          (key == identity || normalizedPath.contains(key))) {
        return true;
      }
    }
    return !multiple &&
        (_selectedSection != null ||
            item.automaticSeasonNumber != null ||
            TmdbEpisodeMatcher.isSpecial(path));
  }

  static final _separators = RegExp(r'[^\p{L}\p{N}]', unicode: true);

  static String _titleKey(String text) =>
      text.toLowerCase().replaceAll(_separators, '');

  ManualEpisodeMatchItem _requireItem(String resourceId) {
    final item =
        _items.where((item) => item.resourceId == resourceId).firstOrNull;
    if (item == null) {
      throw StateError('不存在的匹配资源：$resourceId');
    }
    return item;
  }

  TmdbMetadata _mergeSeason(
    TmdbMetadata metadata,
    TmdbSeasonMetadata loaded,
  ) {
    final seasons = <TmdbSeasonMetadata>[
      for (final season in metadata.seasons)
        if (season.seasonNumber != loaded.seasonNumber) season,
      loaded,
    ]..sort(
        (first, second) => first.seasonNumber.compareTo(second.seasonNumber),
      );
    return metadata.copyWith(seasons: seasons);
  }
}

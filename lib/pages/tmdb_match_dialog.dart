import 'dart:math' as math;

import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter/services.dart';
import 'package:kanyingyin/bean/widget/glass_surface.dart';
import 'package:kanyingyin/modules/local/tmdb_metadata.dart';
import 'package:kanyingyin/pages/local/tmdb_match_sheet.dart';
import 'package:kanyingyin/services/tmdb/tmdb_error.dart';
import 'package:kanyingyin/services/tmdb/tmdb_prepared_search.dart';
import 'package:kanyingyin/services/tmdb/tmdb_matcher.dart';
import 'package:kanyingyin/services/tmdb/tmdb_scrape_options.dart';
import 'package:kanyingyin/services/tmdb/tmdb_vision_model_client.dart';
import 'package:kanyingyin/widgets/poster_cover.dart';
import 'package:kanyingyin/widgets/tmdb_network_image.dart';

typedef TmdbMatchSearchCallback = Future<TmdbPreparedSearchOutcome> Function(
  TmdbPreparedSearchRequest request,
);
typedef TmdbMatchApplyCallback<TResult> = Future<TResult> Function(
  TmdbRankedCandidate candidate,
  TmdbScrapeOptions options,
);
typedef TmdbMatchIdentifyCallback = Future<TmdbVisionSuggestion?> Function();

class TmdbMatchDialog<TResult> extends StatefulWidget {
  const TmdbMatchDialog({
    super.key,
    required this.title,
    required this.safetyText,
    required this.draft,
    required this.initialOptions,
    required this.onSearch,
    required this.onApply,
    this.fixedMediaTypeMode,
    this.onReviewSeries,
    this.onIdentify,
    this.errorMessageBuilder,
  });

  final String title;
  final String safetyText;
  final TmdbMatchDraft draft;
  final TmdbScrapeOptions initialOptions;
  final TmdbMatchSearchCallback onSearch;
  final TmdbMatchApplyCallback<TResult> onApply;

  /// 选集流程在本对话框关闭后继续。只有真正保存的作品才通过 onApply 返回。
  final ValueChanged<TmdbMetadata>? onReviewSeries;
  final TmdbMediaTypeMode? fixedMediaTypeMode;
  final TmdbMatchIdentifyCallback? onIdentify;
  final String Function(Object error)? errorMessageBuilder;

  @override
  State<TmdbMatchDialog<TResult>> createState() =>
      _TmdbMatchDialogState<TResult>();
}

class _TmdbMatchDialogState<TResult> extends State<TmdbMatchDialog<TResult>> {
  late final TextEditingController _titleController;
  late final TextEditingController _tmdbIdController;
  late final TextEditingController _yearController;
  late TmdbMediaTypeMode _mediaTypeMode;
  late TmdbScrapeOptions _options;
  TmdbPreparedSearchOutcome? _outcome;
  TmdbRankedCandidate? _selected;
  String? _titleError;
  String? _tmdbIdError;
  String? _yearError;
  String? _operationError;
  var _searching = false;
  var _saving = false;
  var _requestGeneration = 0;
  var _identifying = false;
  var _identifiedByVision = false;

  @override
  void initState() {
    super.initState();
    _titleController = TextEditingController(text: widget.draft.searchTitle);
    _tmdbIdController = TextEditingController();
    _yearController = TextEditingController(
      text: widget.draft.year?.toString() ?? '',
    );
    _mediaTypeMode = widget.fixedMediaTypeMode ?? widget.draft.mediaTypeMode;
    _options = widget.initialOptions.copyWith(
      mediaTypeMode: _mediaTypeMode,
    );
  }

  @override
  void dispose() {
    _requestGeneration++;
    _titleController.dispose();
    _tmdbIdController.dispose();
    _yearController.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    if (_searching || _saving) return;
    final query = _titleController.text.trim();
    final tmdbIdText = _tmdbIdController.text.trim();
    final tmdbId = tmdbIdText.isEmpty ? null : int.tryParse(tmdbIdText);
    final yearText = _yearController.text.trim();
    final year = yearText.isEmpty ? null : int.tryParse(yearText);
    final invalidYear = tmdbId == null &&
        yearText.isNotEmpty &&
        (yearText.length != 4 || year == null || year < 1000 || year > 9999);
    final invalidTmdbId =
        tmdbIdText.isNotEmpty && (tmdbId == null || tmdbId <= 0);
    final mediaTypeMode = widget.fixedMediaTypeMode ?? _mediaTypeMode;
    if (invalidTmdbId ||
        invalidYear ||
        (query.isEmpty && tmdbIdText.isEmpty) ||
        (tmdbId != null && mediaTypeMode == TmdbMediaTypeMode.auto)) {
      setState(() {
        _titleError =
            query.isEmpty && tmdbIdText.isEmpty ? '请输入搜索词或 TMDB ID' : null;
        _tmdbIdError = invalidTmdbId
            ? '请输入大于 0 的 TMDB ID'
            : tmdbId != null && mediaTypeMode == TmdbMediaTypeMode.auto
                ? '按 ID 搜索时请先选择电影或电视剧 / 综艺'
                : null;
        _yearError = invalidYear ? '请输入四位年份' : null;
      });
      return;
    }
    final generation = ++_requestGeneration;
    setState(() {
      _titleError = null;
      _tmdbIdError = null;
      _yearError = null;
      _operationError = null;
      _searching = true;
      _selected = null;
    });
    try {
      // 先绘制搜索中的状态，再构造候选请求并访问索引。
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || generation != _requestGeneration) return;
      final effectiveOptions = _options.copyWith(
        mediaTypeMode: mediaTypeMode,
      );
      final outcome = await widget.onSearch(
        TmdbPreparedSearchRequest(
          queryTitle: query,
          queryYear: year,
          queryTmdbId: tmdbId,
          mediaTypeMode: mediaTypeMode,
          options: effectiveOptions,
          skipVisionAssist: _identifiedByVision,
        ),
      );
      if (!mounted || generation != _requestGeneration) return;
      setState(() => _outcome = outcome);
    } on Object catch (error) {
      if (!mounted || generation != _requestGeneration) return;
      setState(() => _operationError = _errorMessage(error));
    } finally {
      if (mounted && generation == _requestGeneration) {
        setState(() => _searching = false);
      }
    }
  }

  Future<void> _identify() async {
    final identify = widget.onIdentify;
    if (identify == null || _identifying || _searching || _saving) return;
    if (_tmdbIdController.text.trim().isNotEmpty) {
      setState(() => _operationError = '按 TMDB ID 查询时请直接搜索');
      return;
    }
    final previousTitle = _titleController.text;
    final previousYear = _yearController.text;
    final previousType = _mediaTypeMode;
    final previousTmdbId = _tmdbIdController.text;
    final generation = _requestGeneration;
    setState(() {
      _identifying = true;
      _operationError = null;
    });
    try {
      final suggestion = await identify();
      if (!mounted) return;
      if (generation != _requestGeneration ||
          _titleController.text != previousTitle ||
          _yearController.text != previousYear ||
          _mediaTypeMode != previousType ||
          _tmdbIdController.text != previousTmdbId) {
        return;
      }
      if (suggestion == null) {
        setState(() => _operationError = 'AI 未能可靠识别，已保留当前搜索资料');
        return;
      }
      _titleController.text = suggestion.title;
      _yearController.text = suggestion.year?.toString() ?? '';
      _identifiedByVision = true;
      if (widget.fixedMediaTypeMode == null &&
          _mediaTypeMode == widget.draft.mediaTypeMode) {
        if (suggestion.mediaType == 'tv') {
          _mediaTypeMode = TmdbMediaTypeMode.tv;
        }
        if (suggestion.mediaType == 'movie') {
          _mediaTypeMode = TmdbMediaTypeMode.movie;
        }
      }
      await _search();
    } on Object catch (error) {
      if (!mounted) return;
      const fallback = 'AI 识别失败，已保留当前搜索资料';
      final message = error is TmdbVisionException
          ? tmdbErrorMessage(StateError(error.message), fallback: fallback)
          : error is StateError &&
                  error.message.startsWith('请先在我页配置 AI 识别与分类模型')
              ? '请先在我页配置 AI 识别与分类模型和 API Key'
              : fallback;
      setState(() => _operationError = message);
    } finally {
      if (mounted) setState(() => _identifying = false);
    }
  }

  Future<void> _apply() async {
    final candidate = _selected;
    if (candidate == null || _saving || _searching) return;
    setState(() {
      _saving = true;
      _operationError = null;
    });
    try {
      final review = widget.onReviewSeries;
      if (review != null && candidate.metadata.mediaType == TmdbMediaType.tv) {
        review(candidate.metadata);
        Navigator.of(context).pop();
        return;
      }
      // 先显示保存状态，避免大量剧集资料更新挤掉当前帧。
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
      final outcome = await widget.onApply(
        candidate,
        _options.copyWith(mediaTypeMode: _mediaTypeMode),
      );
      if (!mounted) return;
      Navigator.of(context).pop<TResult>(outcome);
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _operationError = _errorMessage(error);
      });
    }
  }

  void _close() {
    if (!_saving) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.sizeOf(context);
    final width = math.min(960.0, math.max(280.0, media.width - 64));
    final height = math.min(720.0, math.max(420.0, media.height - 64));
    return Dialog(
      key: const ValueKey<String>('tmdb-match-dialog'),
      clipBehavior: Clip.antiAlias,
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      child: GlassSurface(
        borderRadius: BorderRadius.circular(12),
        blurSigma: 24,
        color: Theme.of(context).colorScheme.surfaceContainerHigh.withValues(
              alpha: 0.72,
            ),
        border: Border.all(
          color: Theme.of(context)
              .colorScheme
              .outlineVariant
              .withValues(alpha: 0.48),
        ),
        child: CallbackShortcuts(
          bindings: <ShortcutActivator, VoidCallback>{
            const SingleActivator(LogicalKeyboardKey.escape): _close,
          },
          child: Focus(
            autofocus: true,
            child: SizedBox(
              width: width,
              height: height,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _header(context),
                  const Divider(height: 1),
                  Expanded(
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        if (constraints.maxWidth < 720) {
                          return SingleChildScrollView(
                            key: const ValueKey<String>('tmdb-stacked'),
                            padding: const EdgeInsets.all(20),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                _preparation(context),
                                const SizedBox(height: 20),
                                SizedBox(height: 300, child: _results(context)),
                              ],
                            ),
                          );
                        }
                        return Row(
                          key: const ValueKey<String>('tmdb-two-column'),
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            SizedBox(
                              width: 340,
                              child: SingleChildScrollView(
                                padding: const EdgeInsets.all(20),
                                child: _preparation(context),
                              ),
                            ),
                            const VerticalDivider(width: 1),
                            Expanded(
                              child: Padding(
                                padding: const EdgeInsets.all(20),
                                child: _results(context),
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                  const Divider(height: 1),
                  _actions(),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _header(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 12, 14),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(widget.title,
                    style: Theme.of(context).textTheme.titleLarge),
                const SizedBox(height: 4),
                Text(
                  widget.draft.originalName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: '关闭',
            onPressed: _saving ? null : _close,
            icon: const Icon(Icons.close),
          ),
        ],
      ),
    );
  }

  Widget _preparation(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          key: const ValueKey<String>('tmdb-search-title'),
          controller: _titleController,
          autofocus: true,
          textInputAction: TextInputAction.search,
          decoration: InputDecoration(
            labelText: '搜索词',
            errorText: _titleError,
          ),
          onChanged: (_) {
            if (_titleError != null) setState(() => _titleError = null);
          },
          onSubmitted: (_) => _search(),
        ),
        const SizedBox(height: 10),
        TextField(
          key: const ValueKey<String>('tmdb-search-id'),
          controller: _tmdbIdController,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(
            labelText: 'TMDB ID（可选）',
            helperText: '填写后按 ID 直接读取详情',
            errorText: _tmdbIdError,
          ),
          onChanged: (_) {
            if (_tmdbIdError != null) setState(() => _tmdbIdError = null);
          },
          onSubmitted: (_) => _search(),
        ),
        if (widget.onIdentify != null) ...[
          const SizedBox(height: 10),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed:
                  _identifying || _searching || _saving ? null : _identify,
              icon: _identifying
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.auto_awesome),
              label: const Text('AI 识别剧名'),
            ),
          ),
        ],
        const SizedBox(height: 14),
        if (widget.fixedMediaTypeMode case final fixedMode?)
          InputDecorator(
            decoration: const InputDecoration(labelText: '媒体类型'),
            child: Text(_mediaTypeLabel(fixedMode)),
          )
        else
          DropdownButtonFormField<TmdbMediaTypeMode>(
            key: const ValueKey<String>('tmdb-media-type'),
            initialValue: _mediaTypeMode,
            decoration: const InputDecoration(labelText: '媒体类型'),
            items: const [
              DropdownMenuItem(
                value: TmdbMediaTypeMode.auto,
                child: Text('自动判断'),
              ),
              DropdownMenuItem(
                value: TmdbMediaTypeMode.movie,
                child: Text('电影'),
              ),
              DropdownMenuItem(
                value: TmdbMediaTypeMode.tv,
                child: Text('电视剧 / 综艺'),
              ),
            ],
            onChanged: _searching || _saving
                ? null
                : (value) {
                    if (value != null) {
                      setState(() {
                        _mediaTypeMode = value;
                        _tmdbIdError = null;
                      });
                    }
                  },
          ),
        const SizedBox(height: 14),
        TextField(
          key: const ValueKey<String>('tmdb-year'),
          controller: _yearController,
          keyboardType: TextInputType.number,
          maxLength: 4,
          decoration: InputDecoration(
            labelText: '年份（可选）',
            errorText: _yearError,
            counterText: '',
          ),
          onChanged: (_) {
            if (_yearError != null) setState(() => _yearError = null);
          },
          onSubmitted: (_) => _search(),
        ),
        if (widget.draft.seasonNumber != null ||
            widget.draft.episodeNumber != null) ...[
          const SizedBox(height: 14),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (widget.draft.seasonNumber case final season?)
                Chip(label: Text('第 $season 季')),
              if (widget.draft.episodeNumber case final episode?)
                Chip(label: Text('第 $episode 集')),
            ],
          ),
        ],
        const SizedBox(height: 12),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(Icons.info_outline, size: 18),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                widget.safetyText,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          childrenPadding: EdgeInsets.zero,
          title: const Text('本次刮削选项'),
          children: [
            _optionSwitch(
              '覆盖已有标题',
              _options.overwriteTitle,
              (value) => _options = _options.copyWith(overwriteTitle: value),
            ),
            _optionSwitch(
              '覆盖已有简介',
              _options.overwriteOverview,
              (value) => _options = _options.copyWith(overwriteOverview: value),
            ),
            _optionSwitch(
              '覆盖已有海报',
              _options.overwritePoster,
              (value) => _options = _options.copyWith(overwritePoster: value),
            ),
            _optionSwitch(
              '刮削剧集名称',
              _options.scrapeEpisodeNames,
              (value) =>
                  _options = _options.copyWith(scrapeEpisodeNames: value),
            ),
            _optionSwitch(
              '获取海报',
              _options.fetchPoster,
              (value) => _options = _options.copyWith(fetchPoster: value),
            ),
            _optionSwitch(
              '获取背景图',
              _options.fetchBackdrop,
              (value) => _options = _options.copyWith(fetchBackdrop: value),
            ),
          ],
        ),
      ],
    );
  }

  Widget _optionSwitch(
    String title,
    bool value,
    void Function(bool value) update,
  ) {
    return SwitchListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      title: Text(title),
      value: value,
      onChanged:
          _searching || _saving ? null : (next) => setState(() => update(next)),
    );
  }

  Widget _results(BuildContext context) {
    if (_searching) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_operationError case final error?) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.error_outline, size: 40),
            const SizedBox(height: 12),
            Text(error, textAlign: TextAlign.center),
            const SizedBox(height: 12),
            OutlinedButton(onPressed: _search, child: const Text('重试')),
          ],
        ),
      );
    }
    final outcome = _outcome;
    if (outcome == null) {
      return const Center(child: Text('确认左侧识别信息后搜索 TMDB 候选'));
    }
    final candidates = outcome.ranked.candidates;
    if (candidates.isEmpty) {
      return const Center(
        child:
            Text('TMDB 没有返回可用候选\n请修改搜索词或媒体类型后重试', textAlign: TextAlign.center),
      );
    }
    return RadioGroup<TmdbRankedCandidate>(
      groupValue: _selected,
      onChanged:
          _saving ? (_) {} : (value) => setState(() => _selected = value),
      child: ListView.separated(
        itemCount: candidates.length,
        separatorBuilder: (_, __) => const SizedBox(height: 10),
        itemBuilder: (context, index) {
          final candidate = candidates[index];
          return _candidateCard(
            context,
            candidate,
            recommended: index == 0 && outcome.ranked.shouldAutoMatch,
          );
        },
      ),
    );
  }

  Widget _candidateCard(
    BuildContext context,
    TmdbRankedCandidate candidate, {
    required bool recommended,
  }) {
    final metadata = candidate.metadata;
    final selected = identical(_selected, candidate);
    final colors = Theme.of(context).colorScheme;
    final poster = TmdbMatchSheet.imageUrl(metadata.posterUrl);
    final year =
        metadata.releaseDate != null && metadata.releaseDate!.length >= 4
            ? metadata.releaseDate!.substring(0, 4)
            : '年份未知';
    return Material(
      color: selected ? colors.primaryContainer : colors.surfaceContainerLow,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: _saving ? null : () => setState(() => _selected = candidate),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                key: ValueKey<String>('tmdb-candidate-poster-${metadata.id}'),
                width: 56,
                height: 84,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: poster == null
                      ? const PosterCover.placeholder()
                      : PosterCover(
                          child: TmdbNetworkImage(
                            url: poster,
                            fit: BoxFit.cover,
                            errorBuilder: (_, __, ___) =>
                                const PosterCover.placeholder(),
                          ),
                        ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            metadata.title,
                            style: Theme.of(context).textTheme.titleSmall,
                          ),
                        ),
                        if (recommended) const Chip(label: Text('推荐')),
                      ],
                    ),
                    if (metadata.originalTitle?.trim().isNotEmpty == true)
                      Text(metadata.originalTitle!),
                    const SizedBox(height: 4),
                    Text(
                      '$year · ${metadata.mediaType == TmdbMediaType.movie ? '电影' : '剧集'}'
                      '${metadata.rating == null ? '' : ' · ${metadata.rating!.toStringAsFixed(1)} ★'}',
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        if (candidate.titleMatched) const Text('标题匹配'),
                        if (candidate.aliasMatched) const Text('别名匹配'),
                        if (candidate.yearMatched) const Text('年份匹配'),
                        if (candidate.typeMatched) const Text('类型匹配'),
                        if (candidate.seasonEvidenceMatched)
                          const Text('季集证据匹配'),
                      ],
                    ),
                    if (candidate.matchReason.trim().isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        candidate.matchReason,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ],
                ),
              ),
              Radio<TmdbRankedCandidate>(value: candidate, enabled: !_saving),
            ],
          ),
        ),
      ),
    );
  }

  Widget _actions() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          TextButton(
              onPressed: _saving ? null : _close, child: const Text('取消')),
          const SizedBox(width: 8),
          FilledButton.tonal(
            onPressed: _searching || _saving ? null : _search,
            child: _searching
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Text('搜索 TMDB'),
          ),
          const SizedBox(width: 8),
          FilledButton(
            onPressed:
                _selected == null || _searching || _saving ? null : _apply,
            child: _saving
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Text('应用匹配'),
          ),
        ],
      ),
    );
  }

  static String _mediaTypeLabel(TmdbMediaTypeMode mode) => switch (mode) {
        TmdbMediaTypeMode.movie => '电影',
        TmdbMediaTypeMode.tv => '电视剧 / 综艺',
        TmdbMediaTypeMode.auto => '自动判断',
      };

  String _errorMessage(Object error) =>
      widget.errorMessageBuilder?.call(error) ?? tmdbErrorMessage(error);
}

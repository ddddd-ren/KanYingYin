part of 'resource_search_page.dart';

class _MovieWall extends StatelessWidget {
  const _MovieWall(
      {required this.artwork,
      required this.movies,
      required this.selected,
      required this.onSelect,
      required this.page,
      required this.more,
      required this.onPage});
  final SeedArtwork artwork;
  final List<SeedMovie> movies;
  final SeedMovie? selected;
  final ValueChanged<SeedMovie> onSelect;
  final int page;
  final bool more;
  final ValueChanged<int> onPage;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Column(children: [
      Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
          child: Row(children: [
            Expanded(
                child: Text('搜索结果  ${movies.length} 部',
                    style: theme.textTheme.titleMedium
                        ?.copyWith(fontWeight: FontWeight.w600))),
            Text('SeedHub',
                style: theme.textTheme.labelLarge
                    ?.copyWith(color: colors.onSurfaceVariant)),
          ])),
      Expanded(
          child: GridView.builder(
        key: ValueKey(movies.first.uri),
        primary: false,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 290,
          mainAxisSpacing: 14,
          crossAxisSpacing: 14,
          childAspectRatio: .665,
        ),
        itemCount: movies.length,
        itemBuilder: (context, i) {
          final movie = movies[i];
          final active = movie == selected;
          return Semantics(
            selected: active,
            button: true,
            child: InkWell(
              onTap: () => onSelect(movie),
              borderRadius: BorderRadius.circular(11),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                        child: Stack(fit: StackFit.expand, children: [
                      ClipRRect(
                          borderRadius: BorderRadius.circular(11),
                          child: _Poster(movie: movie, artwork: artwork)),
                      if (active)
                        DecoratedBox(
                            decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(11),
                                border: Border.all(
                                    width: 3, color: colors.primary))),
                      if (active)
                        Positioned(
                            top: 8,
                            right: 8,
                            child: CircleAvatar(
                                radius: 14,
                                backgroundColor: colors.primary,
                                child: Icon(Icons.check,
                                    color: colors.onPrimary, size: 19))),
                      if (movie.rating.isNotEmpty)
                        Positioned(
                            left: 8,
                            bottom: 8,
                            child: DecoratedBox(
                                decoration: BoxDecoration(
                                    color: Colors.black.withValues(alpha: .72),
                                    borderRadius: BorderRadius.circular(5)),
                                child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 6, vertical: 3),
                                    child: Text('★ ${movie.rating}',
                                        style: const TextStyle(
                                            color: Color(0xffffd67c),
                                            fontSize: 12))))),
                    ])),
                    const SizedBox(height: 6),
                    Row(children: [
                      Expanded(
                          child: Tooltip(
                              message: movie.title,
                              child: Text(movie.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.titleSmall?.copyWith(
                                      color: active ? colors.primary : null,
                                      fontWeight: FontWeight.w600)))),
                      const SizedBox(width: 4),
                      Text(movie.year,
                          style: theme.textTheme.bodySmall
                              ?.copyWith(color: colors.onSurfaceVariant)),
                    ]),
                  ]),
            ),
          );
        },
      )),
      if (more || page > 1)
        Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          IconButton(
              tooltip: '上一页',
              onPressed: page == 1 ? null : () => onPage(page - 1),
              icon: const Icon(Icons.chevron_left)),
          Text('第 $page 页'),
          IconButton(
              tooltip: '下一页',
              onPressed: !more ? null : () => onPage(page + 1),
              icon: const Icon(Icons.chevron_right)),
        ]),
    ]);
  }
}

class _Poster extends StatefulWidget {
  _Poster({required this.movie, required this.artwork, this.banner = false})
      : super(key: ObjectKey(movie));

  final SeedMovie movie;
  final SeedArtwork artwork;
  final bool banner;

  @override
  State<_Poster> createState() => _PosterState();
}

class _PosterState extends State<_Poster> {
  ImageProvider? _image;

  @override
  void initState() {
    super.initState();
    unawaited(_show(widget.artwork.poster(widget.movie)));
    if (widget.banner) {
      unawaited(_show(widget.artwork.backdrop(widget.movie), wide: true));
    }
  }

  Future<void> _show(Future<ImageProvider?> request,
      {bool wide = false}) async {
    final image = await request;
    // 同一作品先显示可用海报，横图优先。切换作品后由 ObjectKey 隔离旧请求。
    if (mounted && image != null && (wide || _image == null)) {
      setState(() => _image = image);
    }
  }

  @override
  Widget build(BuildContext context) {
    final movie = widget.movie;
    final banner = widget.banner;
    final tint = const [
      Color(0xff294768),
      Color(0xff574038),
      Color(0xff225050),
      Color(0xff4a425f),
    ][(int.tryParse(movie.uri.pathSegments[1]) ?? 0) % 4];
    final fallback = DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topRight,
          end: Alignment.bottomLeft,
          colors: [tint, Color.lerp(tint, const Color(0xff0d1420), .7)!],
        ),
      ),
      child: ExcludeSemantics(
        child: banner
            ? Align(
                alignment: Alignment.centerRight,
                child: Padding(
                    padding: const EdgeInsets.only(right: 30),
                    child: Icon(Icons.local_movies_outlined,
                        size: 104, color: Colors.white.withValues(alpha: .12))))
            : Center(
                child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  const Icon(Icons.theaters_outlined,
                      size: 28, color: Colors.white60),
                  const SizedBox(height: 12),
                  Text(movie.original.isNotEmpty ? movie.original : movie.title,
                      style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w600,
                          color: Colors.white,
                          height: 1.2),
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis),
                ]),
              )),
      ),
    );
    final image = _image;
    if (image == null) return fallback;
    return Image(
        image: image,
        fit: BoxFit.cover,
        alignment: const Alignment(0, -.35),
        gaplessPlayback: true,
        excludeFromSemantics: true,
        errorBuilder: (context, error, stack) => fallback);
  }
}

class _MovieBanner extends StatelessWidget {
  const _MovieBanner(
      {required this.movie, required this.height, required this.artwork});
  final SeedMovie movie;
  final double height;
  final SeedArtwork artwork;

  @override
  Widget build(BuildContext context) {
    final details = [
      movie.original,
      movie.year,
      movie.category.label,
      movie.genres
    ].where((s) => s.isNotEmpty).join('  ·  ');
    return SizedBox(
        height: height,
        child: Stack(fit: StackFit.expand, children: [
          _Poster(movie: movie, artwork: artwork, banner: true),
          const DecoratedBox(
              decoration: BoxDecoration(
                  gradient: LinearGradient(
            begin: Alignment.topRight,
            end: Alignment.bottomLeft,
            colors: [Color(0x22080D13), Color(0xA6090E16), Color(0xF5080D13)],
          ))),
          Positioned(
              left: 20,
              right: 16,
              bottom: 14,
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(movie.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            color: Colors.white,
                            fontSize: height < 130 ? 24 : 32,
                            fontWeight: FontWeight.bold)),
                    const SizedBox(height: 4),
                    Text(details,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            color: Color(0xffe0e7f2), fontSize: 15)),
                  ])),
        ]));
  }
}

class _ReleaseRow extends StatelessWidget {
  const _ReleaseRow(
      {required this.release, required this.selected, required this.onTap});
  final SeedRelease release;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final tags = [
      if (release.quality != 0) release.qualityLabel,
      if (RegExp(r'blu-?ray|蓝光', caseSensitive: false).hasMatch(release.name))
        '蓝光',
      if (RegExp(r'\bhdr', caseSensitive: false).hasMatch(release.name)) 'HDR',
      if (RegExp('中字|中文字幕|双语').hasMatch(release.name)) '中字',
      if (release.updated.isNotEmpty) release.updated,
    ];
    return Semantics(
        selected: selected,
        inMutuallyExclusiveGroup: true,
        child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Material(
              color: selected
                  ? colors.primary.withValues(alpha: .11)
                  : Colors.transparent,
              shape: RoundedRectangleBorder(
                  side: BorderSide(
                      color: selected ? colors.primary : Colors.transparent),
                  borderRadius: BorderRadius.circular(9)),
              child: InkWell(
                  onTap: onTap,
                  borderRadius: BorderRadius.circular(9),
                  child: SizedBox(
                      height: 62,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        child: Row(children: [
                          Icon(
                              selected
                                  ? Icons.radio_button_checked
                                  : Icons.radio_button_unchecked,
                              color: selected ? colors.primary : colors.outline,
                              size: 19),
                          const SizedBox(width: 10),
                          Expanded(
                              child: Tooltip(
                                  message: release.name,
                                  child: Column(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(release.name,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                                fontWeight: selected
                                                    ? FontWeight.w600
                                                    : FontWeight.w400)),
                                        if (tags.isNotEmpty)
                                          Text(tags.join('  ·  '),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: Theme.of(context)
                                                  .textTheme
                                                  .bodySmall),
                                      ]))),
                          const SizedBox(width: 8),
                          Text(mediaSize(release.bytes),
                              style:
                                  const TextStyle(fontWeight: FontWeight.w600)),
                        ]),
                      ))),
            )));
  }
}

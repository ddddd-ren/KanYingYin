enum MediaLibraryCategory {
  movie('电影'),
  anime('动漫'),
  tvSeries('电视剧'),
  variety('综艺');

  const MediaLibraryCategory(this.label);

  final String label;

  static final labels =
      List<String>.unmodifiable(values.map((item) => item.label));

  // 保留已有的多选组合，综艺单独归类。空列表表示人工清空。
  static bool isValidSelection(Iterable<String> selected) {
    if (!selected.every(labels.contains)) return false;
    if (selected.contains(variety.label)) return selected.length == 1;
    return !(selected.contains(anime.label) &&
        selected.contains(tvSeries.label));
  }

  // 旧索引只保存题材名称。仅在比对时合并同义标签，保留展示用的原文。
  static String? varietyGenreKey(String value) =>
      switch (value.trim().toLowerCase()) {
        '综艺' ||
        '綜藝' ||
        '综艺节目' ||
        '綜藝節目' ||
        'variety' ||
        'variety show' =>
          'variety',
        '真人秀' ||
        '实境秀' ||
        '實境秀' ||
        '真人实境秀' ||
        '真人實境秀' ||
        'reality' ||
        'reality tv' ||
        'reality show' =>
          'reality',
        '脱口秀' ||
        '脫口秀' ||
        '访谈' ||
        '訪談' ||
        '访谈节目' ||
        '訪談節目' ||
        '谈话' ||
        '談話' ||
        '谈话节目' ||
        '談話節目' ||
        'talk' ||
        'talk show' =>
          'talk',
        _ => null,
      };

  static bool isVarietyGenre(String value) => varietyGenreKey(value) != null;
}

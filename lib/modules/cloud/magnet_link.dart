/// 只保留 BTIH。站点附带的追踪地址、网页地址和其他参数不交给网盘。
final class MagnetLink {
  const MagnetLink._(this.hash);

  final String hash;
  String get url => 'magnet:?xt=urn:btih:$hash';

  static MagnetLink? tryParse(String input) {
    final text = input.trim();
    if (text.length > 16384 ||
        !text.toLowerCase().startsWith('magnet:?') ||
        text.contains(RegExp(r'[\x00-\x1f\x7f]'))) {
      return null;
    }
    try {
      final uri = Uri.parse(text);
      if (uri.hasAuthority || uri.path.isNotEmpty || uri.hasFragment) {
        return null;
      }
      final ids = <String>{};
      for (final entry in uri.queryParametersAll.entries) {
        if (entry.key.toLowerCase() != 'xt') continue;
        for (final xt in entry.value) {
          if (!xt.toLowerCase().startsWith('urn:btih:')) continue;
          final hash = xt.substring(9).toLowerCase();
          if (RegExp('^[0-9a-f]{40}\$').hasMatch(hash)) {
            ids.add(hash);
          } else if (RegExp('^[a-z2-7]{32}\$').hasMatch(hash)) {
            const alphabet = 'abcdefghijklmnopqrstuvwxyz234567';
            var bits = 0;
            var buffer = 0;
            final hex = StringBuffer();
            for (final char in hash.split('')) {
              buffer = (buffer << 5) | alphabet.indexOf(char);
              bits += 5;
              while (bits >= 4) {
                bits -= 4;
                hex.write(((buffer >> bits) & 15).toRadixString(16));
              }
              buffer &= (1 << bits) - 1;
            }
            ids.add(hex.toString());
          } else {
            return null;
          }
        }
      }
      return ids.length == 1 ? MagnetLink._(ids.single) : null;
    } on FormatException {
      return null;
    }
  }

  @override
  String toString() => 'MagnetLink(<redacted>)';
}

enum MagnetRemoteState { queued, running, completed, failed, cancelled }

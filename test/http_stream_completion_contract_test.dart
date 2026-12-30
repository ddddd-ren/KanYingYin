import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('TMDB 图片使用统一客户端且字幕响应读取完成后才关闭原生客户端', () {
    final sources = <String>[
      File('lib/app/bindings/cloud_bindings.dart').readAsStringSync(),
      File('lib/pages/local/local_controller.dart').readAsStringSync() +
          File('lib/pages/local/local_library_application_coordinator.dart')
              .readAsStringSync(),
    ];
    for (final source in sources) {
      expect(source, contains('TmdbImageClient.shared.downloadBytes'));
      expect(source, isNot(contains('HttpClient()')));
    }

    final subtitleCache = File(
      'lib/services/cloud/cloud_subtitle_cache.dart',
    ).readAsStringSync();
    final responseRead = subtitleCache.indexOf('await sink.addStream(response');
    final sinkClose = subtitleCache.indexOf('await sink.close()', responseRead);
    final clientClose = subtitleCache.indexOf('http.close(force: true)');
    expect(responseRead, isNonNegative);
    expect(sinkClose, greaterThan(responseRead));
    expect(clientClose, greaterThan(sinkClose));
  });
}

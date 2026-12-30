import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/modules/cloud/cloud_media_index_item.dart';
import 'package:kanyingyin/modules/cloud/cloud_source.dart';
import 'package:kanyingyin/pages/cloud/resources/cloud_resources_controller.dart';
import 'package:kanyingyin/repositories/cloud_hidden_video_repository.dart';
import 'package:kanyingyin/repositories/cloud_media_index_repository.dart';
import 'package:kanyingyin/repositories/cloud_media_tag_repository.dart';
import 'package:kanyingyin/repositories/cloud_source_repository.dart';
import 'package:kanyingyin/services/cloud/cloud_credential_store.dart';
import 'package:kanyingyin/services/cloud/cloud_drive_client.dart';
import 'package:kanyingyin/services/cloud/cloud_provider_registry.dart';
import 'package:kanyingyin/utils/windows_startup_trace.dart';

void main() {
  testWidgets('窗口显示后先恢复各盘海报，随后才扫描，网盘离线也保留缓存', (tester) async {
    final credentials = MemoryCloudCredentialStore();
    final sources = CloudSourceRepository(
        storage: MemoryCloudSourceStorage(), credentialStore: credentials);
    final index =
        CloudMediaIndexRepository(storage: MemoryCloudMediaIndexStorage());
    for (final id in ['a', 'b', 'c']) {
      await sources.save(CloudSource(
          id: id,
          name: id,
          type: CloudSourceType.quark,
          baseUrl: 'https://example.invalid',
          rootPaths: const ['/影视']));
      await index.replaceSource(id, [
        CloudMediaIndexItem(
            sourceId: id,
            remoteId: id,
            remotePath: '/影视/$id.mkv',
            name: '$id.mkv',
            size: 1 << 30,
            modifiedAt: null,
            seriesName: id),
      ], const {}, const {}, const [
        '/影视'
      ]);
    }
    final requests = <String>[];
    final countsAtScan = <int>[];
    late final CloudResourcesController controller;
    controller = CloudResourcesController(
        repository: sources,
        credentialStore: credentials,
        mediaIndexRepository: index,
        hiddenVideoRepository: CloudHiddenVideoRepository(
            storage: MemoryCloudHiddenVideoStorage()),
        mediaTagRepository:
            CloudMediaTagRepository(storage: MemoryCloudMediaTagStorage()),
        providerRegistry: CloudProviderRegistry(clientFactories: {
          CloudSourceType.quark: (source, _, __) {
            requests.add(source.id);
            countsAtScan.add(controller.sourceControllers
                .where((owner) => owner.entries.isNotEmpty)
                .length);
            throw const CloudDriveException(CloudDriveErrorType.network);
          }
        }));
    addTearDown(controller.dispose);
    controller.enableUnifiedSources();
    await tester.pumpWidget(const SizedBox.shrink());
    WindowsStartupTrace.begin();
    WindowsStartupTrace.waitForWindow();
    final ready = controller.ensureLoaded();
    await tester.pump();
    expect(controller.sources, isEmpty);
    WindowsStartupTrace.windowShown();
    await tester.pump();
    expect(controller.entries, hasLength(1));
    expect(requests, isEmpty);
    for (var i = 0; i < 16; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    await ready;
    expect(requests, unorderedEquals(['a', 'b', 'c']));
    expect(countsAtScan, everyElement(3));
    expect(
        controller.sourceControllers
            .every((c) => c.entries.length == 1 && !c.scanning && !c.loading),
        isTrue);
    expect(tester.takeException(), isNull);
  });
}

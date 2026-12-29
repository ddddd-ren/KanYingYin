import 'package:flutter_test/flutter_test.dart';
import 'package:kanyingyin/features/resource_search/magnet_transfers.dart';
import 'package:kanyingyin/features/settings/application/typed_settings.dart';
import 'package:kanyingyin/modules/cloud/cloud_file_entry.dart';
import 'package:kanyingyin/modules/cloud/cloud_source.dart';
import 'package:kanyingyin/modules/cloud/quark/quark_magnet.dart';
import 'package:kanyingyin/providers/cloud_library_controller.dart';
import 'package:kanyingyin/repositories/cloud_source_repository.dart';
import 'package:kanyingyin/services/cloud/core/cloud_core.dart';

const fixtureHash = '0123456789abcdef0123456789abcdef01234567';
final fixtureLink = MagnetLink.tryParse('magnet:?xt=urn:btih:$fixtureHash')!;
const fixtureRoot = CloudRemoteRef(id: 'movies', path: '/电影');
const fixtureDirectory = CloudRemoteRef(id: 'dest', path: '/电影/经典');
const fixtureSource = CloudSource(
  id: 'fixture',
  name: '夸克网盘',
  type: CloudSourceType.quark,
  rootPaths: ['/电影'],
  rootRefs: [fixtureRoot],
  baseUrl: '',
  defaultTransferDirectory: fixtureDirectory,
);

class FixtureSettings extends Fake implements TypedSettings {
  final values = <String, Object?>{};
  bool failWrite = false;

  @override
  Object? readRaw(String key, {Object? defaultValue}) =>
      values[key] ?? defaultValue;

  @override
  T read<T>(String key, {required T defaultValue}) =>
      (values[key] ?? defaultValue) as T;

  @override
  Future<void> put<T>(String key, T value) async {
    if (failWrite) throw StateError('fixture write failure');
    values[key] = value;
  }
}

class FixtureMagnetApi implements QuarkMagnetApi {
  int submissions = 0;
  int previews = 0;
  int queries = 0;
  int verifications = 0;
  String? destination;
  Set<int>? selected;
  Object? submitError;
  Object? queryError;
  MagnetRemoteState remote = MagnetRemoteState.queued;
  bool visible = false;
  final previewValue = MagnetPreview(
    link: fixtureLink,
    token: 'temporary-fixture-token',
    title: '大都会',
    files: const [
      MagnetFile(number: 8, name: '样片.mkv', size: 1580000000),
      MagnetFile(number: 2, name: '样片.srt', size: 1200),
    ],
  );

  @override
  Future<MagnetPreview> preview(MagnetLink link,
      {bool Function()? cancelled}) async {
    previews++;
    expect(link.hash, fixtureHash);
    return previewValue;
  }

  @override
  Future<String> submit(
      {required MagnetPreview preview,
      required Set<int> numbers,
      required String directoryId}) async {
    submissions++;
    destination = directoryId;
    selected = numbers;
    if (submitError != null) throw submitError!;
    return 'fixture-$submissions';
  }

  @override
  Future<MagnetRemoteState> status(String taskId) async {
    queries++;
    if (queryError != null) throw queryError!;
    return remote;
  }

  @override
  Future<bool> saved(
      {required String directoryId,
      required String title,
      required List<MagnetFile> files}) async {
    verifications++;
    return visible;
  }

  @override
  Future<void> close() async {}
}

class _FixtureDirectoryClient extends Fake implements CloudDriveClient {
  @override
  Future<List<CloudFileEntry>> listDirectory(CloudRemoteRef directory) async =>
      directory.id == '0'
          ? const [
              CloudFileEntry(
                  id: 'chosen',
                  remotePath: '/本次目录',
                  name: '本次目录',
                  size: 0,
                  modifiedAt: null,
                  isDirectory: true),
            ]
          : [];

  @override
  Future<void> close() async {}
}

class MagnetFixture {
  final settings = FixtureSettings();
  final credentials = MemoryCloudCredentialStore();
  final api = FixtureMagnetApi();
  late final sources = CloudSourceRepository(
      storage: MemoryCloudSourceStorage(), credentialStore: credentials);
  late final controller = CloudLibraryController(
      repository: sources,
      credentialStore: credentials,
      clientFactory: (_, store, allowSelfSigned) => _FixtureDirectoryClient());
  late MagnetTransfers transfers;
  final scans = <String>[];
  bool failIndex = false;

  Future<void> initialize() async {
    await sources.save(fixtureSource);
    await credentials.write(fixtureSource.id,
        const CloudCredential(cookie: 'local-fixture-cookie'));
    transfers = createTransfers();
  }

  MagnetTransfers createTransfers() => MagnetTransfers(
        settings: settings,
        credentials: credentials,
        sources: sources,
        clientFactory: (_) => api,
        refreshSource: (sourceId) async {
          scans.add(sourceId);
          if (failIndex) throw StateError('fixture scan failure');
        },
      );

  Future<MagnetJob> submit(
          {CloudRemoteRef directory = fixtureDirectory,
          bool auto = true,
          Set<int> selection = const {8, 2},
          MagnetJob? retry}) =>
      transfers.submit(
          source: fixtureSource,
          directory: directory,
          preview: api.previewValue,
          numbers: selection,
          autoIndex: auto,
          retry: retry);

  void dispose() {
    controller.dispose();
    transfers.dispose();
  }
}

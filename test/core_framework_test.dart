import 'dart:async';
import 'dart:io';

import 'package:shonenx_extension_runtime/shonenx_extension_runtime.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

class _FakeTransport implements RuntimeTransport {
  final List<String> calls = [];
  bool cancelled = false;

  @override
  Future<bool> cancel(String tokenId) async {
    cancelled = true;
    return true;
  }

  @override
  Future<dynamic> invoke(
    String method,
    Map<String, dynamic> arguments, {
    Duration timeout = const Duration(minutes: 2),
    CancellationToken? cancellationToken,
  }) async {
    cancellationToken?.throwIfCancelled();
    calls.add(method);
    return null;
  }

  @override
  Stream<dynamic> invokeStream(
    String method,
    Map<String, dynamic> arguments, {
    CancellationToken? cancellationToken,
  }) {
    return const Stream.empty();
  }
}

class _FakeRuntimeProvider extends RuntimeProvider {
  @override
  final String id;
  final _transport = _FakeTransport();
  final _statusController = StreamController<RuntimeStatus>.broadcast();
  RuntimeStatus _status;
  bool disposed = false;
  bool uninstalled = false;

  _FakeRuntimeProvider(this.id)
      : _status = RuntimeStatus(runtimeId: id, state: RuntimeState.uninitialized);

  @override
  String get displayName => 'Fake $id';

  @override
  Set<HostPlatform> get supportedPlatforms => HostPlatform.values.toSet();

  @override
  RuntimeStatus get status => _status;

  @override
  Stream<RuntimeStatus> get statusStream => _statusController.stream;

  @override
  Future<bool> isAvailable() async => true;

  @override
  Future<void> provision({
    bool force = false,
    void Function(RuntimeProvisionProgress progress)? onProgress,
  }) async {}

  @override
  Future<RuntimeTransport> initializeRuntime() async {
    _status = RuntimeStatus(runtimeId: id, state: RuntimeState.ready);
    _statusController.add(_status);
    return _transport;
  }

  @override
  RuntimeTransport? get transport => _status.isReady ? _transport : null;

  @override
  Future<void> uninstall() async {
    uninstalled = true;
    await dispose();
  }

  @override
  Future<void> dispose() async {
    disposed = true;
    _status = RuntimeStatus(runtimeId: id, state: RuntimeState.disposed);
    await _statusController.close();
  }
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('ext_fw_core_test_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('Default engines and opt-outs are owned by the framework', () async {
    final dir = await Directory.systemTemp.createTemp();
    final framework = await ExtensionFramework.initialize(
      config: FrameworkConfig(
        storageDirectory: dir,
        registerDefaultRuntimes: false,
        registerDefaultAddons: false,
        disabledEngineIds: {'sora'},
      ),
    );
    try {
      expect(framework.engines.all.map((e) => e.id), contains('lnreader'));
      expect(framework.engines.find('sora'), isNull);
      expect(AniyomiEngine().sourceCategories, {MediaType.video, MediaType.manga});
      expect(SoraEngine().sourceCategories, {MediaType.video, MediaType.manga, MediaType.novel});
      expect(SoraEngine().mediaTypesForCategory(MediaType.video), {MediaType.anime, MediaType.video});
    } finally {
      await framework.dispose();
      await dir.delete(recursive: true);
    }
  });

  test('Framework initializes, registers engines, and disposes cleanly', () async {
    final fakeRuntime = _FakeRuntimeProvider('jvm');
    final framework = await ExtensionFramework.initialize(
      config: FrameworkConfig(
        storageDirectory: tempDir,
        registerDefaultRuntimes: false,
        runtimes: [fakeRuntime],
        engines: [AniyomiEngine(), MihonEngine()],
      ),
    );

    expect(framework.engines.find('aniyomi'), isNotNull);
    expect(framework.engines.find('mihon'), isNotNull);
    expect(framework.engines.supporting(MediaType.anime).map((e) => e.id), ['aniyomi']);
    expect(
      framework.engines.supporting(MediaType.manga).map((e) => e.id),
      containsAll(['aniyomi', 'mihon']),
    );

    await framework.dispose();
    expect(fakeRuntime.disposed, isTrue);
    expect(
      () => framework.fetchInstalled(),
      throwsA(isA<FrameworkLifecycleException>()),
    );
  });

  test('removeRuntime uninstalls dependent extensions and removes runtime', () async {
    final fakeRuntime = _FakeRuntimeProvider('jvm');
    final framework = await ExtensionFramework.initialize(
      config: FrameworkConfig(
        storageDirectory: tempDir,
        registerDefaultRuntimes: false,
        runtimes: [fakeRuntime],
        engines: [AniyomiEngine()],
      ),
    );

    final extDir = Directory(p.join(tempDir.path, 'extensions', 'aniyomi'));
    await extDir.create(recursive: true);
    final apk = File(p.join(extDir.path, 'example.apk'));
    await apk.writeAsString('stub');

    final report = await framework.removeRuntime('jvm');

    expect(report.dependentEngineIds, contains('aniyomi'));
    expect(report.extensionsRemoved, 1);
    expect(report.runtimeRemoved, isTrue);
    expect(report.warnings, isEmpty);
    expect(await apk.exists(), isFalse);
    expect(fakeRuntime.uninstalled, isTrue);

    await framework.dispose();
  });

  test('JsonFileStorage persists and reloads key-value pairs', () async {
    final store1 = JsonFileStorage(tempDir);
    await store1.setString('alpha', '123');
    await store1.setString('beta', '456');
    await store1.remove('alpha');

    final store2 = JsonFileStorage(tempDir);
    expect(await store2.getString('alpha'), isNull);
    expect(await store2.getString('beta'), '456');
  });

  test('CancellationToken notifies listeners and throws when cancelled', () async {
    final token = CancellationToken('t1');
    var called = false;
    token.onCancel(() {
      called = true;
    });

    await token.cancel();
    expect(called, isTrue);
    expect(token.isCancelled, isTrue);
    expect(() => token.throwIfCancelled(), throwsA(isA<ExtensionCancelledException>()));
  });

  test('JreProvisioner discovers custom java executable path', () async {
    final binDir = Directory(p.join(tempDir.path, 'custom_jre', 'bin'));
    await binDir.create(recursive: true);
    final exeName = Platform.isWindows ? 'java.exe' : 'java';
    final fakeJava = File(p.join(binDir.path, exeName));
    await fakeJava.writeAsString('stub');

    final provisioner = JreProvisioner(
      runtimeDirectory: tempDir,
      httpClient: MockClient((_) async => http.Response('', 500)),
      logger: FrameworkLogger(minLevel: LogLevel.error),
      customJavaPath: p.join(tempDir.path, 'custom_jre'),
    );

    final found = await provisioner.findJavaExecutable();
    expect(found, fakeJava.path);
  });

  test('ExtensionPackage grouping and source enable/disable persist across restarts', () async {
    final sAll = ExtensionSource(
      id: '101',
      engineId: 'fake',
      name: 'Manga18fx',
      mediaType: MediaType.manga,
      lang: 'all',
      isInstalled: true,
      metadata: {'pkgName': 'eu.kanade.tachiyomi.extension.all.manga18fx'},
    );
    final sEn = ExtensionSource(
      id: '102',
      engineId: 'fake',
      name: 'Manga18fx',
      mediaType: MediaType.manga,
      lang: 'en',
      isInstalled: true,
      metadata: {'pkgName': 'eu.kanade.tachiyomi.extension.all.manga18fx'},
    );

    final engine = _FakeEngine(installed: [sEn, sAll]);
    final fw1 = await ExtensionFramework.initialize(
      config: FrameworkConfig(
        storageDirectory: tempDir,
        registerDefaultRuntimes: false,
        registerDefaultAddons: false,
        engines: [engine],
      ),
    );

    final groups = await fw1.fetchInstalledSourceGroups();
    expect(groups, hasLength(2));
    expect(groups.every((group) => group.sources.length == 1), isTrue);
    await fw1.setSourceGroupEnabled(groups.first, false);
    expect(await fw1.fetchInstalledSourceGroups(includeDisabled: false),
        hasLength(1));
    await fw1.setSourceGroupEnabled(groups.first, true);

    final packages = await fw1.fetchInstalledPackages();
    expect(packages, hasLength(1));
    expect(packages.first.isMultiSource, isTrue);
    expect(packages.first.sources.map((s) => s.lang), ['all', 'en']);
    expect(packages.first.enabledCount, 2);

    await fw1.setSourceEnabled(sEn, false);
    final activeOnly = await fw1.fetchInstalled(includeDisabled: false);
    expect(activeOnly.map((s) => s.id), ['101']);
    await fw1.dispose();

    final fw2 = await ExtensionFramework.initialize(
      config: FrameworkConfig(
        storageDirectory: tempDir,
        registerDefaultRuntimes: false,
        registerDefaultAddons: false,
        engines: [_FakeEngine(installed: [sEn, sAll])],
      ),
    );
    final reloaded = await fw2.fetchInstalledPackages();
    expect(reloaded.first.enabledCount, 1);
    expect(reloaded.first.enabledSources.single.id, '101');

    await fw2.uninstall(sEn);
    expect(await fw2.isSourceEnabled(sEn), isTrue);
    await fw2.dispose();
  });
}

class _FakeEngine extends ExtensionEngine {
  final List<ExtensionSource> installed;

  _FakeEngine({required this.installed});

  @override
  String get id => 'fake';

  @override
  String get displayName => 'Fake';

  @override
  Set<MediaType> get supportedMediaTypes => {MediaType.manga};

  @override
  Set<HostPlatform> get supportedPlatforms => HostPlatform.values.toSet();

  @override
  Future<void> initialize(EngineContext context) async {}

  @override
  Future<List<ExtensionRepository>> getRepositories() async => const [];

  @override
  Future<ExtensionRepository> addRepository(
    String url, {
    String? name,
    Set<MediaType>? mediaTypes,
  }) async =>
      ExtensionRepository(engineId: id, url: url, name: name);

  @override
  Future<void> removeRepository(String url, {bool force = false}) async {}

  @override
  Future<List<ExtensionSource>> fetchAvailable({
    MediaType? mediaType,
    bool forceRefresh = false,
  }) async =>
      const [];

  @override
  Future<List<ExtensionSource>> fetchInstalled({MediaType? mediaType}) async =>
      installed;

  @override
  Future<void> install(
    ExtensionSource source, {
    void Function(double progress)? onProgress,
  }) async {}

  @override
  Future<void> uninstall(ExtensionSource source) async {}

  @override
  Future<int> uninstallAll() async => 0;

  @override
  ExtensionSession openSession(ExtensionSource source) =>
      throw UnimplementedError();

  @override
  Future<void> dispose() async {}
}


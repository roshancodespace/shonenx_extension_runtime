import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:shonenx_extension_runtime/shonenx_extension_runtime.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class _MockJvmTransport implements RuntimeTransport {
  final dynamic Function(String method, Map<String, dynamic> args) onInvoke;

  _MockJvmTransport(this.onInvoke);

  @override
  Future<bool> cancel(String tokenId) async => true;

  @override
  Future<dynamic> invoke(
    String method,
    Map<String, dynamic> arguments, {
    Duration timeout = const Duration(minutes: 2),
    CancellationToken? cancellationToken,
  }) async {
    cancellationToken?.throwIfCancelled();
    return onInvoke(method, arguments);
  }

  @override
  Stream<dynamic> invokeStream(
    String method,
    Map<String, dynamic> arguments, {
    CancellationToken? cancellationToken,
  }) async* {
    if (method == 'csGetVideoListStream') {
      yield {'url': 'https://cs.example.com/stream.m3u8', 'quality': '1080p'};
    }
  }
}

class _MockJvmProvider extends RuntimeProvider {
  final _MockJvmTransport _transport;
  final _ctrl = StreamController<RuntimeStatus>.broadcast();
  RuntimeStatus _status = const RuntimeStatus(
    runtimeId: 'jvm',
    state: RuntimeState.ready,
  );

  _MockJvmProvider(this._transport);

  @override
  String get id => 'jvm';

  @override
  String get displayName => 'Mock JVM';

  @override
  Set<HostPlatform> get supportedPlatforms => HostPlatform.values.toSet();

  @override
  RuntimeStatus get status => _status;

  @override
  Stream<RuntimeStatus> get statusStream => _ctrl.stream;

  @override
  Future<bool> isAvailable() async => true;

  @override
  Future<void> provision({
    bool force = false,
    void Function(RuntimeProvisionProgress progress)? onProgress,
  }) async {}

  @override
  Future<RuntimeTransport> initializeRuntime() async => _transport;

  @override
  RuntimeTransport? get transport => _transport;

  @override
  Future<void> dispose() async {
    _status = const RuntimeStatus(runtimeId: 'jvm', state: RuntimeState.disposed);
    await _ctrl.close();
  }
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('ext_fw_p2_test_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('KotatsuEngine and CloudStreamEngine integrate without core changes', () async {
    final transport = _MockJvmTransport((method, args) {
      return switch (method) {
        'kotatsuLoadExtensions' => [
            {'id': 'MANGADEX', 'name': 'MangaDex', 'lang': 'en', 'version': '1.0'}
          ],
        'kotatsuGetDetail' => {
            'title': 'Sample',
            'url': '/sample',
            'episodes': [
              {'name': 'Ch 1', 'url': '/c1'},
              {'name': 'Ch 2', 'url': '/c2'},
            ],
          },
        'csGetInstalledPlugins' => [
            {
              'id': 'cs-provider',
              'name': 'CS Provider',
              'internalName': 'CSProvider',
              'version': '2.0.0',
            }
          ],
        'csSearch' => {
            'list': [
              {'title': 'CS Show', 'url': '/show/1'}
            ],
            'hasNextPage': false,
          },
        _ => null,
      };
    });

    final httpClient = MockClient((req) async {
      if (req.url.toString().endsWith('plugin.jar')) {
        return http.Response.bytes([0x50, 0x4B, 0x03, 0x04], 200);
      }
      if (req.url.toString().endsWith('repo.json')) {
        return http.Response(
          jsonEncode({
            'pluginLists': ['https://example.com/plugins.json'],
          }),
          200,
        );
      }
      return http.Response(
        jsonEncode([
          {
            'name': 'CS Provider',
            'internalName': 'CSProvider',
            'version': '2.1.0',
            'url': 'https://example.com/cs.cs3',
          }
        ]),
        200,
      );
    });

    final framework = await ExtensionFramework.initialize(
      config: FrameworkConfig(
        storageDirectory: tempDir,
        httpClient: httpClient,
        registerDefaultRuntimes: false,
        runtimes: [_MockJvmProvider(transport)],
        engines: [
          AniyomiEngine(),
          MihonEngine(),
          KotatsuEngine(),
          CloudStreamEngine(),
        ],
      ),
    );

    // Kotatsu flow
    await framework.engines
        .require('kotatsu')
        .addRepository('https://example.com/plugin.jar');
    final kotatsuAvailable = await framework.fetchAvailable(
      engineId: 'kotatsu',
      forceRefresh: true,
    );
    expect(kotatsuAvailable, hasLength(1));
    expect(kotatsuAvailable.first.metadata.containsKey('pkgName'), isFalse);
    expect(await framework.fetchInstalled(engineId: 'kotatsu'), isEmpty);

    await framework.install(kotatsuAvailable.first);
    final kotatsuInstalled = await framework.fetchInstalled(engineId: 'kotatsu');
    expect(kotatsuInstalled, hasLength(1));

    final kotatsuSession = framework.openSession(kotatsuInstalled.first);
    final kotatsuDetail = await kotatsuSession.getDetail(
      const MediaItem(url: '/sample', title: 'Sample'),
    );
    // Kotatsu reverses chapter order to oldest-first.
    expect(kotatsuDetail.episodes.map((e) => e.name), ['Ch 2', 'Ch 1']);

    // CloudStream flow
    await framework.engines
        .require('cloudstream')
        .addRepository('cloudstreamrepo://https://example.com/repo.json');
    final csAvailable = await framework.fetchAvailable(
      engineId: 'cloudstream',
      forceRefresh: true,
    );
    expect(csAvailable, hasLength(1));

    final csInstalled = await framework.fetchInstalled(engineId: 'cloudstream');
    expect(csInstalled.first.hasUpdate, isTrue);

    final csSession = framework.openSession(csInstalled.first);
    final csSearch = await csSession.search('test', 1);
    expect(csSearch.items.single.title, 'CS Show');

    final csVideos = await csSession
        .getVideoStream(const MediaEpisode(url: '/ep/1', name: 'Ep 1'))!
        .toList();
    expect(csVideos.single.url, 'https://cs.example.com/stream.m3u8');

    await framework.dispose();
  });

  test('Kotatsu JSON repo parses sites and repo removal clears cached catalog', () async {
    final tempDir = await Directory.systemTemp.createTemp('kotatsu_json_test');
    addTearDown(() => tempDir.delete(recursive: true));

    final transport = _MockJvmTransport((method, args) => const []);
    final httpClient = MockClient((req) async {
      if (req.url.toString().endsWith('kototoro-parsers.json')) {
        return http.Response(
          jsonEncode({
            'sites': [
              {
                'name': 'MangaOne',
                'lang': 'en',
                'url': 'https://mangaone.example',
                'icon': 'https://mangaone.example/icon.png',
                'contentType': 'MANGA',
                'isBroken': false,
              },
              {
                'name': 'BrokenSite',
                'lang': 'en',
                'url': 'https://broken.example',
                'contentType': 'MANGA',
                'isBroken': true,
              },
              {
                'name': 'VideoSite',
                'lang': 'zh',
                'url': 'https://video.example',
                'contentType': 'VIDEO',
                'isBroken': false,
              },
            ],
          }),
          200,
        );
      }
      return http.Response(
        jsonEncode([
          {
            'id': 'moviebox',
            'name': 'MovieBox',
            'internalName': 'MovieBox',
            'url': 'https://example.com/moviebox.cs3',
            'version': '1.0.0',
          },
        ]),
        200,
      );
    });

    final framework = await ExtensionFramework.initialize(
      config: FrameworkConfig(
        storageDirectory: tempDir,
        httpClient: httpClient,
        registerDefaultRuntimes: false,
        runtimes: [_MockJvmProvider(transport)],
        engines: [KotatsuEngine(), CloudStreamEngine()],
      ),
    );

    final kotatsu = framework.engines.require('kotatsu');
    await kotatsu.addRepository('https://kotatsu.example/kototoro-parsers.json');
    final kotatsuAvail = await framework.fetchAvailable(engineId: 'kotatsu');
    expect(kotatsuAvail, hasLength(1));
    expect(kotatsuAvail.single.name, 'MangaOne');
    expect(kotatsuAvail.single.mediaType, MediaType.manga);

    await kotatsu.removeRepository('https://kotatsu.example/kototoro-parsers.json');
    expect(await framework.fetchAvailable(engineId: 'kotatsu'), isEmpty);

    final cs = framework.engines.require('cloudstream');
    await cs.addRepository('https://cs.example/plugins.json');
    expect(await framework.fetchAvailable(engineId: 'cloudstream'), hasLength(1));
    await cs.removeRepository('https://cs.example/plugins.json');
    expect(await framework.fetchAvailable(engineId: 'cloudstream'), isEmpty);

    await framework.dispose();
  });

  test('CloudStream preserves iconUrl when runtime renames provider and uninstalls cleanly', () async {
    final tempDir = await Directory.systemTemp.createTemp('cs_icon_uninstall_test');
    addTearDown(() => tempDir.delete(recursive: true));

    var installedOnDisk = false;
    var unloadedCalled = false;
    final transport = _MockJvmTransport((method, args) {
      if (method == 'csLoadPlugin') {
        installedOnDisk = true;
        return '[]';
      }
      if (method == 'csUnloadPlugin') {
        unloadedCalled = true;
        installedOnDisk = false;
        return true;
      }
      if (method == 'csGetInstalledPlugins') {
        if (!installedOnDisk) return const [];
        return [
          {
            'id': 'cs_moviebox',
            'name': 'Moviebox',
            'iconUrl': '',
            'jarName': 'MovieBoxProvider',
            'version': '1.0.0',
          }
        ];
      }
      return null;
    });

    final httpClient = MockClient((req) async {
      if (req.url.toString().endsWith('MovieBoxProvider.cs3')) {
        return http.Response.bytes([0x50, 0x4B, 0x03, 0x04], 200);
      }
      return http.Response(
        jsonEncode([
          {
            'name': 'MovieBoxProvider',
            'internalName': 'MovieBoxProvider',
            'version': '1.0.0',
            'iconUrl': 'https://www.google.com/s2/favicons?domain=moviebox.ph&sz=%size%',
            'url': 'https://cs.example/MovieBoxProvider.cs3',
          }
        ]),
        200,
      );
    });

    final framework = await ExtensionFramework.initialize(
      config: FrameworkConfig(
        storageDirectory: tempDir,
        httpClient: httpClient,
        registerDefaultRuntimes: false,
        runtimes: [_MockJvmProvider(transport)],
        engines: [CloudStreamEngine()],
      ),
    );

    final cs = framework.engines.require('cloudstream');
    await cs.addRepository('https://cs.example/plugins.json');
    final avail = await framework.fetchAvailable(engineId: 'cloudstream', forceRefresh: true);
    expect(avail, hasLength(1));
    expect(
      avail.single.iconUrl,
      'https://www.google.com/s2/favicons?domain=moviebox.ph&sz=128',
    );

    await framework.install(avail.single);
    final extFile = File('${tempDir.path}/extensions/cloudstream/MovieBoxProvider.cs3');
    expect(await extFile.exists(), isTrue);

    final installed = await framework.fetchInstalled(engineId: 'cloudstream');
    expect(installed, hasLength(1));
    expect(installed.single.name, 'Moviebox');
    expect(
      installed.single.iconUrl,
      'https://www.google.com/s2/favicons?domain=moviebox.ph&sz=128',
    );

    await framework.uninstall(installed.single);
    expect(unloadedCalled, isTrue);
    expect(await extFile.exists(), isFalse);
    expect(await framework.fetchInstalled(engineId: 'cloudstream'), isEmpty);

    await framework.dispose();
  });
}

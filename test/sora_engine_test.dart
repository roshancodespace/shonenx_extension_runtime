import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:shonenx_extension_runtime/shonenx_extension_runtime.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class _MockJsTransport implements RuntimeTransport {
  final Map<String, String> loadedModules = {};
  List<dynamic>? lastParams;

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
    if (method == 'loadModule') {
      loadedModules[arguments['moduleName'] as String] =
          arguments['sourceCode'] as String;
      return true;
    }
    if (method == 'callMethod') {
      final fn = arguments['fn'] as String;
      lastParams = arguments['params'] as List<dynamic>?;
      return switch (fn) {
        'searchNovels' || 'popularNovels' => [
          {
            'name': 'Novel',
            'path': '/novel',
            'cover': 'https://example.org/cover.jpg',
          },
        ],
        'parseNovel' => {
          'name': 'Novel',
          'path': '/novel',
          'summary': 'Summary',
          'chapters': [
            {'name': 'Chapter 1', 'path': '/chapter', 'chapterNumber': 1},
          ],
        },
        'parseChapter' => '<p>Novel chapter</p>',
        'searchResults' => [
          {
            'title': 'Sora Anime',
            'href': 'https://sora.example/anime/1',
            'image': 'https://sora.example/cover.jpg',
          },
        ],
        'extractEpisodes' => [
          {
            'number': 1,
            'href': 'https://sora.example/ep/1',
            'title': 'Episode 1',
          },
        ],
        'extractChapters' => [
          {
            'number': 1,
            'href': 'https://sora.example/ch/1',
            'title': 'Chapter 1',
          },
        ],
        'extractText' => '<p>Chapter text.</p>',
        'extractDetails' => [
          {'description': 'Great show', 'author': 'Author X'},
        ],
        'extractStreamUrl' when lastParams?.length == 6 => [
          {'url': 'https://cdn.example/video.mp4', 'name': 'HD'},
        ],
        'extractStreamUrl' => {
          'streams': [
            {
              'streamUrl': 'https://cdn.example/master.m3u8',
              'title': '1080p',
              'headers': {'Referer': 'https://sora.example/'},
            },
          ],
        },
        _ => null,
      };
    }
    return null;
  }

  @override
  Stream<dynamic> invokeStream(
    String method,
    Map<String, dynamic> arguments, {
    CancellationToken? cancellationToken,
  }) => const Stream.empty();
}

class _MockJsProvider extends RuntimeProvider {
  final _transport = _MockJsTransport();
  final _ctrl = StreamController<RuntimeStatus>.broadcast();

  @override
  String get id => 'quickjs';

  @override
  String get displayName => 'Mock QuickJS';

  @override
  Set<HostPlatform> get supportedPlatforms => HostPlatform.values.toSet();

  @override
  RuntimeStatus get status =>
      const RuntimeStatus(runtimeId: 'quickjs', state: RuntimeState.ready);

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
  Future<void> dispose() async => _ctrl.close();
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('ext_fw_sora_test_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test(
    'LNReader catalog, install, novel details and chapter mapping',
    () async {
      final framework = await ExtensionFramework.initialize(
        config: FrameworkConfig(
          storageDirectory: tempDir,
          registerDefaultRuntimes: false,
          registerDefaultAddons: false,
          runtimes: [_MockJsProvider()],
          engines: [LnReaderEngine()],
          httpClient: MockClient(
            (req) async => req.url.path.endsWith('.json')
                ? http.Response(
                    jsonEncode([
                      {
                        'id': 'sample',
                        'name': 'Sample',
                        'lang': 'en',
                        'version': '1.0.0',
                        'site': 'https://example.org',
                        'url': 'sample.js',
                      },
                    ]),
                    200,
                  )
                : http.Response('module.exports.default = {};', 200),
          ),
        ),
      );
      try {
        await framework.engines
            .require('lnreader')
            .addRepository('https://example.org/plugins.json');
        final source = (await framework.fetchAvailable(engineId: 'lnreader'))
            .single;
        expect(source.mediaType, MediaType.novel);
        expect(source.packageUrl, 'https://example.org/sample.js');
        await framework.install(source);
        final session = framework.openSession(
          (await framework.fetchInstalled(engineId: 'lnreader')).single,
        );
        final result = await session.search('novel', 1);
        final detail = await session.getDetail(result.items.single);
        expect(detail.item.description, 'Summary');
        expect(detail.episodes.single.number, 1);
        expect(
          await session.getChapterText(detail.episodes.single),
          '<p>Novel chapter</p>',
        );
        await session.dispose();
      } finally {
        await framework.dispose();
      }
    },
  );

  test(
    'Nuvio installs and passes movie and series IDs to the JS runtime',
    () async {
      final provider = _MockJsProvider();
      final framework = await ExtensionFramework.initialize(
        config: FrameworkConfig(
          storageDirectory: tempDir,
          registerDefaultRuntimes: false,
          registerDefaultAddons: false,
          runtimes: [provider],
          engines: [NuvioEngine()],
          httpClient: MockClient((req) async {
            if (req.url.path.endsWith('manifest.json')) {
              return http.Response(
                jsonEncode({
                  'scrapers': [
                    {'id': 'demo', 'name': 'Demo', 'filename': 'demo.js'},
                  ],
                }),
                200,
              );
            }
            if (req.url.path.endsWith('.js')) {
              return http.Response(
                'module.exports.getStreams = () => [];',
                200,
              );
            }
            if (req.url.path.contains('/catalog/')) {
              final idx = req.url.pathSegments.indexOf('catalog');
              return http.Response(
                jsonEncode({
                  'metas': [
                    {
                      'id': 'tt1',
                      'name': 'Demo',
                      'type': req.url.pathSegments[idx + 1],
                    },
                  ],
                }),
                200,
              );
            }
            final metaIdx = req.url.pathSegments.indexOf('meta');
            return http.Response(
              jsonEncode({
                'meta': {
                  'name': 'Demo',
                  'moviedb_id': 42,
                  'videos': [
                    if (req.url.pathSegments[metaIdx + 1] != 'movie')
                      {'id': 'tt1:2:4', 'season': 2, 'episode': 4},
                  ],
                },
              }),
              200,
            );
          }),
        ),
      );
      try {
        final engine = framework.engines.require('nuvio');
        await engine.addRepository('https://example.org/plugins');
        final source = (await engine.fetchAvailable()).single;
        await engine.install(source);
        final session = engine.openSession(
          (await engine.fetchInstalled()).single,
        );
        final results = await session.search('demo', 1);
        final series = results.items.singleWhere(
          (item) => item.url.startsWith('series/'),
        );
        final detail = await session.getDetail(series);
        final streams = await session.getVideoList(detail.episodes.single);
        expect(provider._transport.lastParams!.take(4), ['42', 'tv', 2, 4]);
        expect(streams.single.url, 'https://cdn.example/video.mp4');
        final movie = results.items.singleWhere(
          (item) => item.url.startsWith('movie/'),
        );
        final movieDetail = await session.getDetail(movie);
        await session.getVideoList(movieDetail.episodes.single);
        expect(provider._transport.lastParams!.take(4), [
          '42',
          'movie',
          null,
          null,
        ]);
        expect(
          provider._transport.loadedModules.values.single,
          contains('module.exports.getStreams'),
        );
      } finally {
        await framework.dispose();
      }
    },
  );

  test('SoraEngine discovers, installs, and executes JS modules', () async {
    var version = '1.0.0';
    final httpClient = MockClient((req) async {
      if (req.url.toString().endsWith('repo.json')) {
        return http.Response(
          jsonEncode([
            {
              'sourceName': 'SampleSora',
              'type': 'anime',
              'language': 'en',
              'version': version,
              'scriptUrl': 'https://sora.example/sample.js',
            },
          ]),
          200,
        );
      }
      return http.Response('function searchResults(q) { return []; }', 200);
    });

    final framework = await ExtensionFramework.initialize(
      config: FrameworkConfig(
        storageDirectory: tempDir,
        httpClient: httpClient,
        registerDefaultRuntimes: false,
        runtimes: [_MockJsProvider()],
        engines: [SoraEngine()],
      ),
    );

    await framework.engines
        .require('sora')
        .addRepository('https://sora.example/repo.json');
    final avail = await framework.fetchAvailable(
      engineId: 'sora',
      forceRefresh: true,
    );
    expect(avail, hasLength(1));
    expect(avail.first.mediaType, MediaType.anime);

    await framework.install(avail.first);
    final installed = await framework.fetchInstalled(engineId: 'sora');
    expect(installed, hasLength(1));

    version = '1.1.0';
    await framework.fetchAvailable(engineId: 'sora', forceRefresh: true);
    final outdated = (await framework.fetchInstalled(engineId: 'sora')).single;
    expect(outdated.hasUpdate, isTrue);
    expect(outdated.latestVersion, '1.1.0');
    await framework.update(outdated);
    final updated = (await framework.fetchInstalled(engineId: 'sora')).single;
    expect(updated.version, '1.1.0');
    expect(updated.hasUpdate, isFalse);

    final session = framework.openSession(updated);
    final search = await session.search('test', 1);
    expect(search.items.single.title, 'Sora Anime');

    final detail = await session.getDetail(search.items.single);
    expect(detail.item.description, 'Great show');
    expect(detail.episodes.single.name, 'Episode 1');

    final videos = await session.getVideoList(detail.episodes.single);
    expect(videos.single.url, 'https://cdn.example/master.m3u8');
    expect(videos.single.headers['Referer'], 'https://sora.example/');

    final novel = updated.copyWith(mediaType: MediaType.novel);
    final novelSession = framework.openSession(novel);
    final novelDetail = await novelSession.getDetail(search.items.single);
    expect(novelDetail.episodes.single.name, 'Chapter 1');
    expect(
      await novelSession.getChapterText(novelDetail.episodes.single),
      '<p>Chapter text.</p>',
    );
    await novelSession.dispose();
    await session.dispose();
    await framework.dispose();
  });
}

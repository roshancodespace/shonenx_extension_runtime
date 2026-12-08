import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:shonenx_extension_runtime/shonenx_extension_runtime.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class _MockJvmTransport implements RuntimeTransport {
  final List<(String, Map<String, dynamic>)> invocations = [];
  final dynamic Function(String method, Map<String, dynamic> args)? onInvoke;

  _MockJvmTransport({this.onInvoke});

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
    invocations.add((method, arguments));
    if (onInvoke != null) {
      return onInvoke!(method, arguments);
    }
    return null;
  }

  @override
  Stream<dynamic> invokeStream(
    String method,
    Map<String, dynamic> arguments, {
    CancellationToken? cancellationToken,
  }) async* {
    invocations.add((method, arguments));
    if (method == 'aniyomiGetVideoListStream') {
      yield {
        'url': 'https://cdn.example.com/1080p.m3u8',
        'quality': '1080p',
        'subtitles': [
          {'file': 'https://cdn.example.com/en.vtt', 'label': 'English'}
        ],
      };
      yield {'url': 'https://cdn.example.com/720p.m3u8', 'quality': '720p'};
    }
  }
}

class _MockJvmProvider extends RuntimeProvider {
  final _MockJvmTransport mockTransport;
  final _ctrl = StreamController<RuntimeStatus>.broadcast();
  RuntimeStatus _status = const RuntimeStatus(
    runtimeId: 'jvm',
    state: RuntimeState.ready,
  );

  _MockJvmProvider(this.mockTransport);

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
  Future<RuntimeTransport> initialize() async => mockTransport;

  @override
  RuntimeTransport? get transport => mockTransport;

  @override
  Future<void> dispose() async {
    _status = const RuntimeStatus(runtimeId: 'jvm', state: RuntimeState.disposed);
    await _ctrl.close();
  }
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('ext_fw_p1_test_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('TachiyomiRepoParser parses JSON repo entries for Aniyomi and Mihon', () {
    const sampleJson = '''
    [
      {
        "name": "Aniyomi: SampleAnime",
        "pkg": "eu.kanade.tachiyomi.animeextension.en.sample",
        "apk": "aniyomi-en.sample-v1.4.2.apk",
        "lang": "en",
        "version": "1.4.2",
        "nsfw": 0,
        "sources": [{"id": "123456", "name": "SampleAnime"}]
      },
      {
        "name": "Tachiyomi: SampleManga",
        "pkg": "eu.kanade.tachiyomi.extension.en.samplemanga",
        "apk": "tachiyomi-en.samplemanga-v1.2.0.apk",
        "lang": "en",
        "version": "1.2.0",
        "nsfw": 1,
        "sources": [{"id": "789012", "name": "SampleManga"}]
      }
    ]
    ''';

    final entries = TachiyomiRepoParser.parseJson(
      sampleJson,
      repoUrl: 'https://example.com/repo/index.min.json',
      prefixes: const {
        'Aniyomi: ': MediaType.anime,
        'Tachiyomi: ': MediaType.manga,
      },
    );

    expect(entries, hasLength(2));
    expect(entries[0].name, 'SampleAnime');
    expect(entries[0].mediaType, MediaType.anime);
    expect(entries[0].apkUrl, 'https://example.com/repo/apk/aniyomi-en.sample-v1.4.2.apk');
    expect(entries[1].name, 'SampleManga');
    expect(entries[1].mediaType, MediaType.manga);
    expect(entries[1].isNsfw, isTrue);
  });

  test('AniyomiEngine and MihonEngine stay isolated and execute sessions', () async {
    final transport = _MockJvmTransport(
      onInvoke: (method, args) {
        if (method == 'loadExtensions') {
          final folder = args['folderPath'] as String;
          if (folder.endsWith('aniyomi')) {
            return [
              {
                'id': 'ani-1',
                'name': 'AnimeExt',
                'pkgName': 'eu.kanade.ani.test',
                'type': 'anime',
                'version': '1.0.0',
              }
            ];
          }
          return [
            {
              'id': 'mihon-1',
              'name': 'MangaExt',
              'pkgName': 'eu.kanade.manga.test',
              'type': 'manga',
              'version': '1.0.0',
            }
          ];
        }
        if (method == 'getPopular') {
          return {
            'list': [
              {'title': 'Item A', 'url': '/a', 'thumbnail_url': 'https://img/a.jpg'}
            ],
            'hasNextPage': true,
          };
        }
        if (method == 'getDetail') {
          return {
            'title': 'Item A',
            'url': '/a',
            'episodes': [
              {'name': 'Ep 1', 'url': '/ep/1', 'episode_number': 1}
            ],
          };
        }
        if (method == 'getPageList') {
          return [
            {'index': 0, 'url': 'https://img/1.jpg', 'imageUrl': 'https://img/1.jpg'}
          ];
        }
        return null;
      },
    );

    final httpClient = MockClient((request) async {
      return http.Response(
        jsonEncode([
          {
            'name': 'Tachiyomi: MangaExt',
            'pkg': 'eu.kanade.manga.test',
            'apk': 'manga.apk',
            'lang': 'en',
            'version': '1.2.0',
            'nsfw': 0,
            'sources': [{'id': 'mihon-1'}],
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
        engines: [AniyomiEngine(), MihonEngine()],
      ),
    );

    await framework.engines.require('mihon').addRepository('https://repo.example.com');
    final availMihon = await framework.fetchAvailable(engineId: 'mihon', forceRefresh: true);
    expect(availMihon, hasLength(1));
    expect(availMihon.first.engineId, 'mihon');

    final installedMihon = await framework.fetchInstalled(engineId: 'mihon');
    expect(installedMihon, hasLength(1));
    expect(installedMihon.first.hasUpdate, isTrue);
    expect(installedMihon.first.latestVersion, '1.2.0');

    final installedAniyomi = await framework.fetchInstalled(engineId: 'aniyomi');
    expect(installedAniyomi, hasLength(1));
    expect(installedAniyomi.first.mediaType, MediaType.anime);

    final mihonSession = framework.openSession(installedMihon.first);
    final popular = await mihonSession.getPopular(1);
    expect(popular.items.first.title, 'Item A');
    expect(popular.hasNextPage, isTrue);

    final detail = await mihonSession.getDetail(popular.items.first);
    expect(detail.episodes, hasLength(1));

    final pages = await mihonSession.getPageList(detail.episodes.first);
    expect(pages.single.effectiveUrl, 'https://img/1.jpg');

    final aniyomiSession = framework.openSession(installedAniyomi.first);
    final videos = await aniyomiSession.getVideoStream(detail.episodes.first)!.toList();
    expect(videos.map((v) => v.quality), ['1080p', '720p']);
    expect(videos.first.subtitles.single.url, 'https://cdn.example.com/en.vtt');
    expect(videos.first.subtitles.single.label, 'English');

    await framework.dispose();
  });
}

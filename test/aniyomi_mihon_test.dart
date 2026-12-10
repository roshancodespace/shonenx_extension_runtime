import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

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
  Future<RuntimeTransport> initializeRuntime() async => mockTransport;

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

  test('TachiyomiRepoParser parses gzipped ExtensionStore index.pb', () {
    List<int> varint(int value) {
      final out = <int>[];
      var v = value;
      while (true) {
        final b = v & 0x7f;
        v = (v >> 7) & 0x01ffffffffffffff;
        if (v == 0) {
          out.add(b);
          break;
        }
        out.add(b | 0x80);
      }
      return out;
    }

    List<int> bytesField(int field, List<int> payload) => [
          ...varint((field << 3) | 2),
          ...varint(payload.length),
          ...payload,
        ];

    List<int> stringField(int field, String value) =>
        bytesField(field, utf8.encode(value));

    List<int> intField(int field, int value) => [
          ...varint((field << 3) | 0),
          ...varint(value),
        ];

    final resources = [
      ...stringField(1, 'https://example.com/tachiyomi-en.foo-v1.6.1.apk'),
      ...stringField(2, 'https://example.com/icon.png'),
      ...stringField(501, 'https://example.com/tachiyomi-en.foo-v1.6.1.jar'),
    ];
    final source = [
      ...intField(1, 9124545289),
      ...stringField(3, 'en'),
    ];
    final ext = [
      ...stringField(1, 'FooManga'),
      ...stringField(2, 'eu.kanade.tachiyomi.extension.en.foo'),
      ...bytesField(3, resources),
      ...intField(5, 106001),
      ...stringField(6, '1.6.1'),
      ...intField(7, 2),
      ...bytesField(8, source),
    ];
    final extList = bytesField(1, ext);
    final store = Uint8List.fromList(bytesField(101, extList));
    final gzipped = Uint8List.fromList(gzip.encode(store));

    final entries = TachiyomiRepoParser.parseProtobuf(
      gzipped,
      repoUrl: 'https://raw.githubusercontent.com/keiyoushi/extensions/repo/index.pb',
      prefixes: const {
        'Aniyomi: ': MediaType.anime,
        'Tachiyomi: ': MediaType.manga,
      },
      defaultMediaType: MediaType.anime,
    );

    expect(entries, hasLength(1));
    final entry = entries.first;
    expect(entry.id, '9124545289');
    expect(entry.name, 'FooManga');
    expect(entry.pkgName, 'eu.kanade.tachiyomi.extension.en.foo');
    expect(entry.lang, 'en');
    expect(entry.version, '1.6.1');
    expect(entry.isNsfw, isTrue);
    expect(entry.mediaType, MediaType.manga);
    expect(entry.iconUrl, 'https://example.com/icon.png');
    expect(entry.apkUrl, 'https://example.com/tachiyomi-en.foo-v1.6.1.apk');
    expect(entry.jarUrl, 'https://example.com/tachiyomi-en.foo-v1.6.1.jar');
  });

  test('AniyomiEngine migrates legacy mihon repos and apks on initialize', () async {
    final tempDir = await Directory.systemTemp.createTemp('shonenx_migrate_');
    try {
      final storage = MemoryExtensionStorage();
      await storage.setString(
        'repos_mihon',
        jsonEncode([
          {
            'engineId': 'mihon',
            'url': 'https://raw.githubusercontent.com/keiyoushi/extensions/repo/index.pb',
            'mediaTypes': ['manga'],
          },
        ]),
      );
      final legacyDir = Directory('${tempDir.path}/extensions/mihon');
      await legacyDir.create(recursive: true);
      await File('${legacyDir.path}/sample.apk').writeAsString('apk');

      final framework = await ExtensionFramework.initialize(
        config: FrameworkConfig(
          storageDirectory: tempDir,
          storage: storage,
          registerDefaultRuntimes: false,
          engines: [AniyomiEngine()],
        ),
      );
      try {
        final aniyomi = framework.engines.require('aniyomi');
        final repos = await aniyomi.getRepositories();
        expect(repos, hasLength(1));
        expect(repos.first.engineId, 'aniyomi');
        expect(
          repos.first.url,
          'https://raw.githubusercontent.com/keiyoushi/extensions/repo/index.pb',
        );
        expect(await storage.getString('repos_mihon'), isNull);
        expect(
          await File('${tempDir.path}/extensions/aniyomi/sample.apk').exists(),
          isTrue,
        );
      } finally {
        await framework.dispose();
      }
    } finally {
      await tempDir.delete(recursive: true);
    }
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

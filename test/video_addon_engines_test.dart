import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shonenx_extension_runtime/shonenx_extension_runtime.dart';

void main() {
  test(
    'Stremio manifest, catalog, episode IDs, streams and persistence',
    () async {
      final dir = await Directory.systemTemp.createTemp();
      final calls = <Uri>[];
      final client = MockClient((request) async {
        calls.add(request.url);
        final path = request.url.path;
        final Map<String, dynamic> body;
        if (path.endsWith('/manifest.json')) {
          body = {
            'id': 'sample.addon',
            'name': 'Sample',
            'version': '1.0.0',
            'types': ['series'],
            'resources': ['catalog', 'meta', 'stream'],
            'catalogs': [
              {
                'type': 'series',
                'id': 'demo',
                'extra': [
                  {'name': 'search'},
                ],
              },
            ],
          };
        } else if (path.contains('/catalog/')) {
          body = {
            'metas': [
              {'type': 'series', 'id': 'tt123', 'name': 'Test'},
            ],
          };
        } else if (path.contains('/meta/')) {
          body = {
            'meta': {
              'id': 'tt123',
              'name': 'Test',
              'videos': [
                {
                  'id': 'tt123:2:3',
                  'name': 'Episode 3',
                  'season': 2,
                  'episode': 3,
                },
              ],
            },
          };
        } else {
          body = {
            'streams': [
              {
                'url': 'https://example.org/video.mp4',
                'name': 'HD',
                'behaviorHints': {
                  'proxyHeaders': {
                    'request': {'Referer': 'https://example.org'},
                  },
                },
                'subtitles': [
                  {'url': 'https://example.org/en.vtt', 'lang': 'en'},
                ],
              },
              {'externalUrl': 'https://example.org/page'},
              {'infoHash': List.filled(40, 'a').join(), 'fileIdx': 2},
            ],
          };
        }
        return http.Response(jsonEncode(body), 200);
      });
      final framework = await ExtensionFramework.initialize(
        config: FrameworkConfig(
          storageDirectory: dir,
          httpClient: client,
          registerDefaultRuntimes: false,
          registerDefaultAddons: false,
        ),
      );
      try {
        final engine = framework.engines.require('stremio');
        expect(engine.requiredRuntimeId, isNull);
        final repo = await engine.addRepository('stremio://example.org/config');
        expect(repo.url, 'https://example.org/config/manifest.json');
        final source = (await engine.fetchAvailable()).single;
        await engine.install(source);
        final installed = (await engine.fetchInstalled()).single;
        expect(installed.isInstalled, isTrue);
        final session = engine.openSession(installed);
        final search = await session.search('a/b & c', 1);
        expect(calls.last.toString(), contains('search=a%2Fb%20%26%20c.json'));
        expect(search.items.single.title, 'Test');
        final detail = await session.getDetail(search.items.single);
        expect(detail.episodes.single.season, 2);
        expect(detail.episodes.single.number, 3);
        final videos = await session.getVideoList(detail.episodes.single);
        expect(calls.last.pathSegments.last, 'tt123:2:3.json');
        expect(videos.first.headers['Referer'], 'https://example.org');
        expect(videos.first.subtitles.single.label, 'en');
        expect(videos.first.subtitles.single.lang, 'en');
        expect(videos[1].kind, StreamKind.external);
        expect(videos.last.url, endsWith('&so=2'));
        expect(videos.where((v) => v.isPlayableDirectly), hasLength(2));
        expect(videos, hasLength(3));
        await engine.uninstall(installed);
        expect(await engine.fetchInstalled(), isEmpty);
      } finally {
        await framework.dispose();
        client.close();
        await dir.delete(recursive: true);
      }
    },
  );

  test('Nuvio manifest maps plugins and preserves repository identity', () {
    final engine = NuvioEngine();
    final body = jsonEncode({
      'scrapers': [
        {
          'id': 'example',
          'name': 'Example',
          'filename': 'providers/example.js',
          'supportedTypes': ['movie', 'tv'],
          'version': '2',
        },
        {'id': 'disabled', 'filename': 'disabled.js', 'enabled': false},
      ],
    });
    final parsed = engine.parseCatalog(
      body,
      'https://example.org/plugins/manifest.json',
    );
    expect(parsed, hasLength(2));
    final source = parsed.first;
    expect(source.mediaType, MediaType.video);
    expect(source.isEnabled, isTrue);
    expect(
      source.packageUrl,
      'https://example.org/plugins/providers/example.js',
    );
    expect(source.capabilities.supportedTypes, ['movie', 'series']);
    expect(source.capabilities.directById, isTrue);
    expect(source.capabilities.catalog, isFalse);
    expect(parsed.last.isEnabled, isFalse);
    expect(engine.requiredRuntimeId, 'quickjs');
    final other = engine
        .parseCatalog(body, 'https://other.example/manifest.json')
        .first;
    expect(other.id, isNot(source.id));
  });

  test('detectAddonManifestKind distinguishes Nuvio plugins from Stremio addons', () {
    expect(
      detectAddonManifestKind(jsonEncode({'scrapers': []})),
      AddonManifestKind.nuvio,
    );
    expect(
      detectAddonManifestKind(
        jsonEncode([
          {'id': 'tmpl', 'filename': 'providers/tmpl.js'},
        ]),
      ),
      AddonManifestKind.nuvio,
    );
    expect(
      detectAddonManifestKind(
        jsonEncode({
          'id': 'org.demo',
          'name': 'Demo',
          'version': '1.0.0',
          'resources': ['stream'],
        }),
      ),
      AddonManifestKind.stremio,
    );
  });
}

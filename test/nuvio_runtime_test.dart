import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shonenx_extension_runtime/shonenx_extension_runtime.dart';
import 'package:shonenx_extension_runtime/src/runtime/js/js_isolation_pool.dart';

void main() {
  test('normalizeNuvioManifestUri preserves custom JSON filenames', () {
    expect(
      normalizeNuvioManifestUri('https://example.org/custom-index.json').toString(),
      'https://example.org/custom-index.json',
    );
    expect(
      normalizeNuvioManifestUri('https://example.org/repo/').toString(),
      'https://example.org/repo/manifest.json',
    );
  });

  test('parseCatalog handles object/array manifests, disabled entries, and platform filters',
      () {
    final engine = NuvioEngine();
    final objectManifest = jsonEncode({
      'name': 'Demo Repo',
      'version': '1.0.0',
      'scrapers': [
        {
          'id': 'multi',
          'name': 'Multi',
          'filename': 'providers/multi.js',
          'supportedTypes': ['movie', 'tv'],
          'contentLanguage': ['en', 'fr'],
          'formats': ['m3u8', 'mp4'],
          'hasSettings': true,
          'enabled': false,
        },
        {
          'id': 'blocked',
          'name': 'Blocked',
          'filename': 'providers/blocked.js',
          'disabledPlatforms': [HostPlatform.current.name],
        },
      ],
    });
    final sources = engine.parseCatalog(
      objectManifest,
      'https://repo.example/manifest.json',
    );
    expect(sources, hasLength(1));
    final s = sources.single;
    expect(s.isEnabled, isFalse);
    expect(s.capabilities.configurable, isTrue);
    expect(s.capabilities.directById, isTrue);
    expect(s.capabilities.catalog, isFalse);
    expect(s.metadata['contentLanguage'], ['en', 'fr']);
    expect(s.metadata['formats'], ['m3u8', 'mp4']);

    final arrayManifest = jsonEncode([
      {'id': 'arr', 'name': 'Arr', 'filename': 'providers/arr.js'},
    ]);
    expect(
      engine.parseCatalog(arrayManifest, 'https://repo.example/manifest.json'),
      hasLength(1),
    );

    final stremioManifest = jsonEncode({
      'id': 'org.stremio.demo',
      'name': 'Stremio',
      'version': '1.0.0',
      'resources': ['stream'],
    });
    expect(
      () => engine.parseCatalog(
        stremioManifest,
        'https://stremio.example/manifest.json',
      ),
      throwsFormatException,
    );
  });

  test('parseNuvioStreams maps url objects, types, clearKeys, torrent stats, and subtitles',
      () {
    final streams = parseNuvioStreams([
      {
        'name': 'DashServer',
        'title': '1080p DASH',
        'url': {'url': 'https://cdn.example/manifest.mpd'},
        'type': 'dash',
        'quality': '1080p',
        'size': '2.1 GB',
        'language': 'fr',
        'provider': 'wave',
        'headers': {'Referer': 'https://origin.example'},
        'behaviorHints': {'clearKeys': {'kid1': 'key1'}, 'notWebReady': true},
        'subtitles': [
          {
            'url': 'https://cdn.example/fr.ass',
            'language': 'fr',
            'name': 'French ASS',
            'headers': {'User-Agent': 'Custom'},
          },
        ],
      },
      {
        'name': 'Torrent',
        'infoHash': 'b' * 40,
        'seeders': 42,
        'peers': 12,
      },
    ]);
    expect(streams, hasLength(2));
    expect(streams[0].kind, StreamKind.dash);
    expect(streams[0].requiresProxy, isTrue);
    expect(streams[0].size, '2.1 GB');
    expect(streams[0].language, 'fr');
    expect(streams[0].provider, 'wave');
    expect(streams[0].clearKeys, 'kid1:key1');
    expect(streams[0].subtitles.single.lang, 'fr');
    expect(streams[0].subtitles.single.label, 'French ASS');
    expect(streams[0].subtitles.single.headers['User-Agent'], 'Custom');
    expect(streams[1].kind, StreamKind.torrent);
    expect(streams[1].seeders, 42);
    expect(streams[1].peers, 12);
  });

  test('NuvioSession invokes dynamic onSettings and caches IMDb-to-TMDB lookup',
      () async {
    final dir = await Directory.systemTemp.createTemp();
    final tmdbCalls = <Uri>[];
    final jsCalls = <IsolatedJsRequest>[];
    final nuvio = NuvioEngine(
      jsRunner: (
        req, {
        required httpClient,
        required logger,
        cancellationToken,
      }) async {
        jsCalls.add(req);
        if (req.entryFunction == 'onSettings') {
          return [
            {
              'key': 'quality',
              'label': 'Preferred Quality',
              'type': 'select',
              'defaultValue': '1080p',
              'options': [
                {'label': '1080p', 'value': '1080p'},
                {'label': '720p', 'value': '720p'},
              ],
            },
          ];
        }
        return [
          {
            'name': 'OK',
            'url': 'https://cdn.example/${req.args.first}.m3u8',
            'quality': req.settings['quality'] ?? 'auto',
          },
        ];
      },
    );
    final client = MockClient((request) async {
      if (request.url.path.endsWith('/manifest.json')) {
        return http.Response(
          jsonEncode({
            'scrapers': [
              {
                'id': 'dynamic',
                'name': 'Dynamic',
                'filename': 'providers/dynamic.js',
                'hasSettings': true,
              },
            ],
          }),
          200,
        );
      }
      if (request.url.path.endsWith('.js')) {
        return http.Response('module.exports = { getStreams(){}, onSettings(){} };', 200);
      }
      if (request.url.host == 'api.themoviedb.org') {
        tmdbCalls.add(request.url);
        return http.Response(
          jsonEncode({
            'movie_results': [
              {'id': 550},
            ],
          }),
          200,
        );
      }
      return http.Response('unexpected', 404);
    });

    final framework = await ExtensionFramework.initialize(
      config: FrameworkConfig(
        storageDirectory: dir,
        httpClient: client,
        engines: [nuvio],
        registerDefaultRuntimes: false,
        registerDefaultAddons: false,
      ),
    );
    try {
      final engine = framework.engines.require('nuvio');
      await engine.addRepository('https://repo.example/manifest.json');
      final source = (await engine.fetchAvailable()).single;
      await engine.install(source);
      final session = engine.openSession((await engine.fetchInstalled()).single);

      final prefs = await session.getPreferences();
      expect(prefs.map((p) => p.key), containsAll(['runtime.tmdbApiKey', 'quality']));
      await session.setPreference(prefs.first, 'test-key');
      await session.setPreference(prefs.last, '720p');

      // First call resolves tt0137523 -> 550 via TMDB; second call hits cache.
      final first = await session.getStreamsForIdentity(
        const MediaIdentity(type: 'movie', imdbId: 'tt0137523'),
      );
      final second = await session.getStreamsForIdentity(
        const MediaIdentity(type: 'movie', imdbId: 'tt0137523'),
      );
      expect(tmdbCalls, hasLength(1));
      expect(first.single.url, 'https://cdn.example/550.m3u8');
      expect(first.single.quality, '720p');
      expect(first.single.kind, StreamKind.hls);
      expect(second.single.url, 'https://cdn.example/550.m3u8');
    } finally {
      await framework.dispose();
      client.close();
      await dir.delete(recursive: true);
    }
  });

  test('normalizeNuvioManifestUri converts GitHub blob/tree URLs to raw', () {
    expect(
      normalizeNuvioManifestUri(
        'https://github.com/user/repo/blob/main/manifest.json',
      ).toString(),
      'https://raw.githubusercontent.com/user/repo/main/manifest.json',
    );
    expect(
      normalizeNuvioManifestUri(
        'https://github.com/user/repo/tree/main',
      ).toString(),
      'https://raw.githubusercontent.com/user/repo/main/manifest.json',
    );
  });

  test('parseNuvioStreams unwraps streams object and resolves protocol-relative URLs', () {
    final parsed = parseNuvioStreams({
      'streams': [
        {'url': '//cdn.example/video.m3u8', 'quality': '1080p'},
      ],
    });
    expect(parsed, hasLength(1));
    expect(parsed.single.url, 'https://cdn.example/video.m3u8');
    expect(parsed.single.kind, StreamKind.hls);
  });
}

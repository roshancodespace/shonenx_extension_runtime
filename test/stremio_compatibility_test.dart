import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shonenx_extension_runtime/shonenx_extension_runtime.dart';

void main() {
  test('normalizeAddonManifestUri rejects unsupported transports', () {
    expect(
      normalizeAddonManifestUri('stremio://example.org/cfg/').toString(),
      'https://example.org/cfg/manifest.json',
    );
    expect(
      () => normalizeAddonManifestUri('ipfs://QmHash/manifest.json'),
      throwsFormatException,
    );
    expect(
      () => normalizeAddonManifestUri('https://example.org/stremio/v1'),
      throwsFormatException,
    );
  });

  test('stream-only addon works directly by ID with no Cinemeta call',
      () async {
    final dir = await Directory.systemTemp.createTemp();
    final calls = <Uri>[];
    final client = MockClient((request) async {
      calls.add(request.url);
      if (request.url.path.endsWith('/manifest.json')) {
        return http.Response(
          jsonEncode({
            'id': 'org.torrentio.like',
            'name': 'Stream Only',
            'version': '1.0.0',
            'types': ['movie', 'series', 'anime'],
            'resources': [
              {
                'name': 'stream',
                'types': ['movie', 'series'],
                'idPrefixes': ['tt', 'kitsu'],
              },
            ],
            'behaviorHints': {'p2p': true},
          }),
          200,
        );
      }
      return http.Response(
        jsonEncode({
          'streams': [
            {
              'name': 'Torrentio\n4k',
              'description': 'Movie.2026.2160p.mkv',
              'infoHash': 'A' * 40,
              'fileIdx': 1,
              'sources': ['tracker:udp://tracker.example:80/announce'],
              'behaviorHints': {
                'bingeGroup': 'torrentio|4k',
                'filename': 'Movie.2026.2160p.mkv',
                'videoSize': 4096,
              },
            },
            {
              'name': 'HLS Proxy',
              'url': 'https://cdn.example/master.m3u8',
              'headers': {
                'User-Agent': 'fixture-agent',
                'referer': 'https://old.example'
              },
              'behaviorHints': {
                'notWebReady': true,
                'proxyHeaders': {
                  'request': {'Referer': 'https://origin.example'},
                  'response': {'Access-Control-Allow-Origin': '*'},
                },
              },
            },
            {'ytId': 'dQw4w9WgXcQ', 'name': 'Trailer'},
            {'externalUrl': 'https://watch.example/item'},
            {'nzbUrl': 'https://nzb.example/file.nzb'},
          ],
        }),
        200,
        headers: {'cache-control': 'max-age=60'},
      );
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
      await engine.addRepository('https://streams.example/cfg/manifest.json');
      final source = (await engine.fetchAvailable()).single;
      expect(source.capabilities.catalog, isFalse);
      expect(source.capabilities.metadata, isFalse);
      expect(source.capabilities.streams, isTrue);
      expect(source.capabilities.directById, isTrue);
      expect(source.capabilities.p2p, isTrue);

      await engine.install(source);
      final session = engine.openSession(source);

      // No Cinemeta calls when browsing a stream-only addon.
      final browse = await session.getPopular(1);
      expect(browse.items, isEmpty);
      expect(calls.every((u) => !u.host.contains('cinemeta')), isTrue);

      final identity = const MediaIdentity(
        type: 'series',
        imdbId: 'tt0903747',
        season: 1,
        episode: 2,
      );
      final streams = await session.getStreamsForIdentity(identity);
      expect(calls.last.pathSegments.last, 'tt0903747:1:2.json');
      expect(streams, hasLength(5));
      expect(streams[0].kind, StreamKind.torrent);
      expect(streams[0].url, contains('so=1'));
      expect(streams[0].infoHash, 'A' * 40);
      expect(streams[0].bingeGroup, 'torrentio|4k');
      expect(streams[0].description, 'Movie.2026.2160p.mkv');
      expect(streams[0].title, 'Torrentio\n4k');
      expect(streams[1].kind, StreamKind.hls);
      expect(streams[1].requiresProxy, isTrue);
      expect(streams[1].headers['Referer'], 'https://origin.example');
      expect(streams[1].headers['User-Agent'], 'fixture-agent');
      expect(streams[1].headers.containsKey('referer'), isFalse);
      expect(streams[1].responseHeaders['Access-Control-Allow-Origin'], '*');
      expect(streams[2].kind, StreamKind.youtube);
      expect(streams[3].kind, StreamKind.external);
      expect(streams[4].kind, StreamKind.usenet);

      // Cached GET should not issue a duplicate network call.
      final beforeCount = calls.length;
      final cached = await session.getStreamsForIdentity(identity);
      expect(cached, hasLength(5));
      expect(calls.length, beforeCount);
    } finally {
      await framework.dispose();
      client.close();
      await dir.delete(recursive: true);
    }
  });

  test(
      'subtitle-only addon sends hash/size/filename extras and preserves lang/label',
      () async {
    final dir = await Directory.systemTemp.createTemp();
    final calls = <Uri>[];
    final client = MockClient((request) async {
      calls.add(request.url);
      if (request.url.path.endsWith('/manifest.json')) {
        return http.Response(
          jsonEncode({
            'id': 'org.opensubs.like',
            'name': 'Subs Only',
            'version': '1.0.0',
            'types': ['movie'],
            'idPrefixes': ['tt'],
            'resources': ['subtitles'],
          }),
          200,
        );
      }
      return http.Response(
        jsonEncode({
          'subtitles': [
            {
              'id': 'sub-1',
              'url': 'https://subs.example/en.srt',
              'lang': 'eng',
              'label': 'English [CC]',
              'headers': {'Referer': 'https://subs.example'},
            },
          ],
        }),
        200,
      );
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
      await engine.addRepository('https://subs.example/manifest.json');
      final source = (await engine.fetchAvailable()).single;
      expect(source.capabilities.subtitles, isTrue);
      expect(source.capabilities.streams, isFalse);

      final session = engine.openSession(source);
      final tracks = await session.getSubtitles(
        const MediaIdentity(
          type: 'movie',
          imdbId: 'tt1254207',
          videoHash: 'abc123',
          videoSize: 999,
          filename: 'bbb.mp4',
        ),
      );
      expect(
        calls.last.toString(),
        contains('videoHash=abc123&videoSize=999&filename=bbb.mp4.json'),
      );
      expect(tracks.single.id, 'sub-1');
      expect(tracks.single.lang, 'eng');
      expect(tracks.single.label, 'English [CC]');
      expect(tracks.single.headers['Referer'], 'https://subs.example');
    } finally {
      await framework.dispose();
      client.close();
      await dir.delete(recursive: true);
    }
  });

  test(
      'catalog filtering, pagination, and reconfiguration preserve addon identity',
      () async {
    final dir = await Directory.systemTemp.createTemp();
    final calls = <Uri>[];
    final client = MockClient((request) async {
      calls.add(request.url);
      if (request.url.path.endsWith('/manifest.json')) {
        return http.Response(
          jsonEncode({
            'id': 'org.cat.demo',
            'name': 'Catalog Demo',
            'version': '1.0.0',
            'types': ['movie'],
            'resources': ['catalog'],
            'catalogs': [
              {
                'type': 'movie',
                'id': 'top',
                'name': 'Top Movies',
                'extra': [
                  {
                    'name': 'genre',
                    'options': ['Action', 'Drama']
                  },
                  {'name': 'skip'},
                ],
              },
              {
                'type': 'movie',
                'id': 'search-only',
                'name': 'Search Only',
                'extra': [
                  {'name': 'search', 'isRequired': true},
                ],
              },
            ],
            'behaviorHints': {
              'configurable': true,
              'configurationRequired': true,
            },
          }),
          200,
        );
      }
      return http.Response(
        jsonEncode({
          'metas': [
            for (var i = 0; i < 100; i++)
              {'id': 'tt$i', 'type': 'movie', 'name': 'Movie $i'},
          ],
        }),
        200,
      );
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
      final id1 = stremioSourceId(
        'org.cat.demo',
        'https://cat.example/cfg1/manifest.json',
      );
      final id2 = stremioSourceId(
        'org.cat.demo',
        'https://cat.example/cfg2/manifest.json',
      );
      expect(id1, id2);
      expect(
        stremioConfigureUrl('https://cat.example/cfg1/manifest.json'),
        'https://cat.example/cfg1/configure',
      );

      await engine.addRepository('https://cat.example/cfg1/manifest.json');
      final source = (await engine.fetchAvailable()).single;
      expect(source.capabilities.configurable, isTrue);
      expect(source.capabilities.configurationRequired, isTrue);

      final session = engine.openSession(source);
      final catalogs = await session.getCatalogs();
      expect(catalogs, hasLength(2));
      expect(catalogs[1].searchRequired, isTrue);

      final page2 = await session.getCatalog(
        catalogs.first,
        page: 2,
        extras: {'genre': 'Action'},
      );
      expect(calls.last.toString(), contains('genre=Action&skip=100.json'));
      expect(page2.items, hasLength(100));
      expect(page2.hasNextPage, isTrue);
    } finally {
      await framework.dispose();
      client.close();
      await dir.delete(recursive: true);
    }
  });

  test(
      'hybrid live-TV catalog addon exposes searchableTypes and validates URLs',
      () async {
    final dir = await Directory.systemTemp.createTemp();
    final client = MockClient((request) async {
      if (request.url.path.endsWith('/missing/manifest.json')) {
        return http.Response('not found', 404);
      }
      if (request.url.path.endsWith('/manifest.json')) {
        return http.Response(
          jsonEncode({
            'id': 'com.hybrid.example',
            'name': 'Hybrid Addon',
            'version': '1.0.0',
            'types': ['movie', 'series', 'tv'],
            'resources': [
              {
                'name': 'stream',
                'types': ['movie', 'series', 'tv'],
                'idPrefixes': ['tt', 'tmdb:'],
              },
              {
                'name': 'meta',
                'types': ['movie', 'series', 'tv'],
                'idPrefixes': ['tt', 'tmdb:'],
              },
              {
                'name': 'catalog',
                'types': ['tv'],
              },
            ],
            'catalogs': [
              {
                'type': 'tv',
                'id': 'live-now',
                'name': 'Live Now',
                'extra': [
                  {'name': 'search', 'isRequired': false},
                ],
              },
            ],
          }),
          200,
        );
      }
      return http.Response('{}', 404);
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
      final engine = framework.engines.require('stremio') as StremioEngine;
      await expectLater(
        engine.addRepository('https://hybrid.example/missing/manifest.json'),
        throwsA(isA<RuntimeExecutionException>()),
      );

      final repo = await engine.addRepository(
        'https://hybrid.example/%7B%22token%22%3A%22a%22%7D/manifest.json',
      );
      expect(repo.name, 'Hybrid Addon');
      final first = (await engine.fetchAvailable()).single;
      expect(first.capabilities.searchableTypes, ['tv']);
      expect(first.capabilities.supportsSearchFor('movie'), isFalse);
      expect(first.capabilities.supportsSearchFor('series'), isFalse);
      expect(first.capabilities.supportsSearchFor('anime'), isFalse);
      expect(first.capabilities.supportsSearchFor('tv'), isTrue);

      await engine.install(first);
      await engine.replaceConfiguration(
        first,
        'https://hybrid.example/%7B%22token%22%3A%22b%22%7D/manifest.json',
      );
      final repos = await engine.getRepositories();
      expect(repos, hasLength(1));
      expect(
        repos.single.url,
        'https://hybrid.example/%7B%22token%22%3A%22b%22%7D/manifest.json',
      );
    } finally {
      await framework.dispose();
      client.close();
      await dir.delete(recursive: true);
    }
  });

  test(
      'live tv meta without videos yields a playable episode and fetches stream',
      () async {
    final dir = await Directory.systemTemp.createTemp();
    final client = MockClient((request) async {
      if (request.url.path.endsWith('/manifest.json')) {
        return http.Response(
          jsonEncode({
            'id': 'com.live.example',
            'name': 'Live Addon',
            'version': '1.0.0',
            'types': ['tv'],
            'resources': [
              {
                'name': 'stream',
                'types': ['tv'],
                'idPrefixes': ['pp-live:'],
              },
              {
                'name': 'meta',
                'types': ['tv'],
                'idPrefixes': ['pp-live:'],
              },
            ],
          }),
          200,
        );
      }
      if (request.url.path.endsWith('/meta/tv/pp-live%3Aespn1.json')) {
        return http.Response(
          jsonEncode({
            'meta': {
              'id': 'pp-live:espn1',
              'type': 'tv',
              'name': 'ESPN+ Live',
            },
          }),
          200,
        );
      }
      if (request.url.path.endsWith('/stream/tv/pp-live%3Aespn1.json')) {
        return http.Response(
          jsonEncode({
            'streams': [
              {'name': 'Promo', 'externalUrl': 'https://example.org/donate'},
              {
                'name': '720p Live',
                'url': 'https://example.org/live/index.m3u8',
              },
            ],
          }),
          200,
        );
      }
      return http.Response('{}', 404);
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
      await engine.addRepository('https://live.example/manifest.json');
      final source = (await engine.fetchAvailable()).single;
      await engine.install(source);
      final session =
          engine.openSession((await engine.fetchInstalled()).single);
      final detail = await session.getDetail(
        const MediaItem(url: 'tv/pp-live%3Aespn1', title: 'ESPN+ Live'),
      );
      expect(detail.episodes, hasLength(1));
      expect(detail.episodes.single.url, 'tv/pp-live%3Aespn1');

      final streams = await session.getVideoList(detail.episodes.single);
      expect(streams, hasLength(2));
      expect(streams.first.isPlayableDirectly, isFalse);
      expect(streams.last.isPlayableDirectly, isTrue);
      expect(streams.last.kind, StreamKind.hls);
    } finally {
      await framework.dispose();
      client.close();
      await dir.delete(recursive: true);
    }
  });
}

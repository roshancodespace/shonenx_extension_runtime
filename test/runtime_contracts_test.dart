import 'package:flutter_test/flutter_test.dart';
import 'package:shonenx_extension_runtime/shonenx_extension_runtime.dart';

void main() {
  test('MediaIdentity formats candidate IDs and matches prefixes', () {
    const series = MediaIdentity(
      type: 'series',
      imdbId: 'tt0903747',
      kitsuId: '1234',
      tmdbId: '1396',
      season: 2,
      episode: 5,
    );
    expect(series.candidateIds(), [
      'tt0903747:2:5',
      'kitsu:1234:5',
      'tmdb:1396:2:5',
    ]);
    expect(series.matchForPrefixes(['kitsu']), 'kitsu:1234:5');
    expect(series.matchForPrefixes(['tt']), 'tt0903747:2:5');
    expect(series.matchForPrefixes([]), 'tt0903747:2:5');
    expect(series.matchForPrefixes(['custom:']), isNull);

    const movie = MediaIdentity(
      type: 'movie',
      imdbId: '1254207',
      tmdbId: '550',
    );
    expect(movie.candidateIds(), ['tt1254207', 'tmdb:550']);
  });

  test('SourceCapabilities enforces resource types and idPrefixes', () {
    const caps = SourceCapabilities(
      streams: true,
      subtitles: true,
      directById: true,
      supportedTypes: ['movie', 'series'],
      resourceTypes: {
        'stream': ['movie'],
        'subtitles': [],
      },
      resourceIdPrefixes: {
        'stream': ['tt'],
      },
    );
    const movie = MediaIdentity(type: 'movie', imdbId: 'tt1254207');
    const series = MediaIdentity(
      type: 'series',
      imdbId: 'tt0903747',
      season: 1,
      episode: 1,
    );
    const kitsuMovie = MediaIdentity(type: 'movie', kitsuId: '42');

    expect(caps.supportsIdentity('stream', movie), isTrue);
    expect(caps.supportsIdentity('stream', series), isFalse);
    expect(caps.supportsIdentity('stream', kitsuMovie), isFalse);
    // Empty declared resourceTypes matches nothing per stremio-core semantics.
    expect(caps.supportsIdentity('subtitles', movie), isFalse);
  });

  test('ExtensionSource falls back to traditional capabilities', () {
    const source = ExtensionSource(
      id: 'legacy',
      engineId: 'aniyomi',
      name: 'Legacy',
      mediaType: MediaType.anime,
    );
    final caps = source.capabilities;
    expect(caps.catalog, isTrue);
    expect(caps.search, isTrue);
    expect(caps.metadata, isTrue);
    expect(caps.streams, isTrue);
    expect(caps.directById, isFalse);
    expect(caps.subtitles, isFalse);
  });

  test('CatalogDescriptor validates required extras and browse defaults', () {
    const searchOnly = CatalogDescriptor(
      id: 'search_cat',
      type: 'movie',
      name: 'Search',
      sourceId: 's',
      extras: [CatalogExtra(name: 'search', isRequired: true)],
    );
    expect(searchOnly.searchRequired, isTrue);
    expect(searchOnly.defaultBrowseExtras(), isNull);
    expect(searchOnly.supportsExtras({'search': 'dune'}), isTrue);
    expect(searchOnly.supportsExtras({}), isFalse);

    const genreRequired = CatalogDescriptor(
      id: 'top',
      type: 'movie',
      name: 'Top',
      sourceId: 's',
      extras: [
        CatalogExtra(name: 'genre', isRequired: true, options: ['Action', 'Drama']),
        CatalogExtra(name: 'skip'),
      ],
    );
    expect(genreRequired.defaultBrowseExtras(), {'genre': 'Action'});
    expect(genreRequired.supportsSkip, isTrue);
  });

  test('VideoStream keeps defaults and classifies direct playability', () {
    const httpStream = VideoStream(url: 'https://example.com/a.mp4', quality: 'HD');
    expect(httpStream.kind, StreamKind.http);
    expect(httpStream.isPlayableDirectly, isTrue);
    expect(httpStream.requiresProxy, isFalse);

    const external = VideoStream(
      url: 'https://netflix.com/title/1',
      quality: 'Web',
      kind: StreamKind.external,
      externalUrl: 'https://netflix.com/title/1',
    );
    expect(external.isPlayableDirectly, isFalse);
  });
}

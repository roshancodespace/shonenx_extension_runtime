import 'package:flutter_test/flutter_test.dart';
import 'package:shonenx_extension_runtime/shonenx_extension_runtime.dart';

class _MemoryStorage implements ExtensionStorage {
  final Map<String, String> _data = {};

  @override
  Future<void> clear() async => _data.clear();

  @override
  Future<String?> getString(String key) async => _data[key];

  @override
  Future<void> remove(String key) async => _data.remove(key);

  @override
  Future<void> setString(String key, String value) async => _data[key] = value;
}

class _FakeSession extends ExtensionSession {
  @override
  final ExtensionSource source;
  final List<VideoStream> streams;
  final List<MediaTrack> subtitles;
  final List<CatalogDescriptor> catalogs;
  final MediaPage catalogPage;
  final Object? streamError;
  final List<ActivityEvent> events = [];
  int disposedCount = 0;

  _FakeSession({
    required this.source,
    this.streams = const [],
    this.subtitles = const [],
    this.catalogs = const [],
    this.catalogPage = const MediaPage(items: []),
    this.streamError,
  });

  @override
  Future<MediaPage> getPopular(
    int page, {
    CancellationToken? cancellationToken,
  }) async =>
      const MediaPage(items: []);

  @override
  Future<MediaPage> getLatest(
    int page, {
    CancellationToken? cancellationToken,
  }) async =>
      const MediaPage(items: []);

  @override
  Future<MediaPage> search(
    String query,
    int page, {
    List<dynamic> filters = const [],
    CancellationToken? cancellationToken,
  }) async =>
      const MediaPage(items: []);

  @override
  Future<MediaDetail> getDetail(
    MediaItem item, {
    CancellationToken? cancellationToken,
  }) async =>
      throw UnsupportedError('not used');

  @override
  Future<List<VideoStream>> getStreamsForIdentity(
    MediaIdentity identity, {
    CancellationToken? cancellationToken,
  }) async {
    cancellationToken?.throwIfCancelled();
    if (streamError != null) throw streamError!;
    return streams;
  }

  @override
  Future<List<MediaTrack>> getSubtitles(
    MediaIdentity identity, {
    CancellationToken? cancellationToken,
  }) async {
    cancellationToken?.throwIfCancelled();
    return subtitles;
  }

  @override
  Future<List<CatalogDescriptor>> getCatalogs() async => catalogs;

  @override
  Future<MediaPage> getCatalog(
    CatalogDescriptor catalog, {
    int page = 1,
    Map<String, String> extras = const {},
    CancellationToken? cancellationToken,
  }) async =>
      catalogPage;

  @override
  Future<void> emitActivityEvent(
    ActivityEvent event, {
    CancellationToken? cancellationToken,
  }) async {
    events.add(event);
  }

  @override
  Future<void> dispose() async => disposedCount++;
}

ExtensionSource _source(
  String id,
  SourceCapabilities caps, {
  bool isEnabled = true,
}) =>
    ExtensionSource(
      id: id,
      engineId: 'stremio',
      name: id,
      mediaType: MediaType.video,
      isEnabled: isEnabled,
      metadata: {'capabilities': caps.toJson()},
    );

void main() {
  test('SourceCapabilities convenience getters match contract', () {
    const streamOnly = SourceCapabilities(
      streams: true,
      directById: true,
      supportedTypes: ['movie'],
    );
    expect(streamOnly.isStreamOnly, isTrue);
    expect(streamOnly.requiresDirectIdentity, isTrue);
    expect(streamOnly.lacksMetadata, isTrue);

    const catalogAndStream = SourceCapabilities(
      catalog: true,
      search: true,
      metadata: true,
      streams: true,
      directById: true,
    );
    expect(catalogAndStream.isStreamOnly, isFalse);
    expect(catalogAndStream.requiresDirectIdentity, isFalse);
    expect(catalogAndStream.lacksMetadata, isFalse);
  });

  test('CatalogRef encodes and parses safely', () {
    const ref = CatalogRef(
      sourceId: 'addon-1',
      type: 'movie',
      catalogId: 'top|hd',
    );
    expect(ref.encode(), 'addon-1|movie|top|hd');
    expect(CatalogRef.tryParse(ref.encode()), ref);
    expect(CatalogRef.tryParse('invalid'), isNull);
    expect(CatalogRef.tryParse('||'), isNull);
  });

  test('AddonCoordinator resolves streams progressively with error isolation', () async {
    final fast = _source(
      'fast',
      const SourceCapabilities(streams: true, directById: true),
    );
    final failing = _source(
      'failing',
      const SourceCapabilities(streams: true, directById: true),
    );
    final sessions = <String, _FakeSession>{
      'fast': _FakeSession(
        source: fast,
        streams: const [
          VideoStream(url: 'https://cdn.test/fast.m3u8', quality: '1080p'),
        ],
      ),
      'failing': _FakeSession(
        source: failing,
        streamError: StateError('boom'),
      ),
    };

    final coordinator = AddonCoordinator(
      storage: _MemoryStorage(),
      logger: FrameworkLogger(minLevel: LogLevel.error),
      loadSources: () async => [fast, failing],
      openSession: (s) => sessions[s.id]!,
    );

    final batches = await coordinator
        .resolveStreamsProgressive(
          const MediaIdentity(type: 'movie', imdbId: 'tt0133093'),
          maxConcurrency: 2,
        )
        .toList();

    expect(batches, hasLength(2));
    expect(batches.where((b) => !b.hasError).single.streams, hasLength(1));
    expect(batches.where((b) => b.hasError).single.source.id, 'failing');
    expect(sessions['fast']!.disposedCount, 1);
    expect(sessions['failing']!.disposedCount, 1);
  });

  test('AddonCoordinator deduplicates subtitles and fetches CatalogRef', () async {
    final subA = _source('subA', const SourceCapabilities(subtitles: true));
    final subB = _source('subB', const SourceCapabilities(subtitles: true));
    final cat = _source('cat', const SourceCapabilities(catalog: true));
    final sessions = <String, _FakeSession>{
      'subA': _FakeSession(
        source: subA,
        subtitles: const [
          MediaTrack(url: 'https://sub.test/en.vtt', label: 'English'),
        ],
      ),
      'subB': _FakeSession(
        source: subB,
        subtitles: const [
          MediaTrack(url: 'https://sub.test/en.vtt', label: 'English dup'),
          MediaTrack(url: 'https://sub.test/fr.vtt', label: 'French'),
        ],
      ),
      'cat': _FakeSession(
        source: cat,
        catalogs: const [
          CatalogDescriptor(
            id: 'top',
            type: 'movie',
            name: 'Top Movies',
            sourceId: 'cat',
          ),
        ],
        catalogPage: const MediaPage(
          items: [MediaItem(url: 'movie/tt1', title: 'Movie 1')],
        ),
      ),
    };

    final coordinator = AddonCoordinator(
      storage: _MemoryStorage(),
      logger: FrameworkLogger(minLevel: LogLevel.error),
      loadSources: () async => [subA, subB, cat],
      openSession: (s) => sessions[s.id]!,
    );

    final tracks = await coordinator.resolveSubtitles(
      const MediaIdentity(type: 'movie', imdbId: 'tt0133093'),
    );
    expect(tracks.map((t) => t.url), [
      'https://sub.test/en.vtt',
      'https://sub.test/fr.vtt',
    ]);

    final page = await coordinator.fetchCatalogRef(
      const CatalogRef(sourceId: 'cat', type: 'movie', catalogId: 'top'),
    );
    expect(page.items, hasLength(1));
    expect(page.items.single.title, 'Movie 1');
    expect(sessions['cat']!.disposedCount, 1);
  });

  test('AddonCoordinator enforces explicit opt-in consent and caches keys', () async {
    final s = _source(
      'tracker',
      const SourceCapabilities(playerEvents: true, libraryEvents: true),
    );
    final session = _FakeSession(source: s);
    final coordinator = AddonCoordinator(
      storage: _MemoryStorage(),
      logger: FrameworkLogger(minLevel: LogLevel.error),
      loadSources: () async => [s],
      openSession: (_) => session,
    );

    const event = ActivityEvent(
      type: ActivityEventType.start,
      identity: MediaIdentity(type: 'movie', imdbId: 'tt0133093'),
    );

    expect(await coordinator.hasActivityConsent(s), isFalse);
    await coordinator.dispatchActivityEvent(event);
    await Future<void>.delayed(Duration.zero);
    expect(session.events, isEmpty);

    await coordinator.setActivityConsent(s, true);
    expect(await coordinator.hasActivityConsent(s), isTrue);
    await coordinator.dispatchActivityEvent(event);
    await Future<void>.delayed(Duration.zero);
    expect(session.events, hasLength(1));

    await coordinator.setActivityConsent(s, false);
    expect(await coordinator.hasActivityConsent(s), isFalse);
  });

  test('probeDirectCapabilities respects CapabilityTestPlan', () async {
    final s = _source(
      'stream-only',
      const SourceCapabilities(streams: true, directById: true),
    );
    final session = _FakeSession(
      source: s,
      streams: const [
        VideoStream(url: 'https://cdn.test/1.mp4', quality: '720p'),
      ],
      subtitles: const [MediaTrack(url: 'https://sub.test/1.vtt', label: 'EN')],
    );
    final coordinator = AddonCoordinator(
      storage: _MemoryStorage(),
      logger: FrameworkLogger(minLevel: LogLevel.error),
      loadSources: () async => [s],
      openSession: (_) => session,
    );

    final plan = CapabilityTestPlan.forSource(s);
    expect(plan.runSearch, isFalse);
    expect(plan.runStreamsDirect, isTrue);
    expect(plan.runSubtitlesDirect, isFalse);

    final result = await coordinator.probeDirectCapabilities(
      s,
      const MediaIdentity(type: 'movie', imdbId: 'tt0133093'),
    );
    expect(result.streamCount, 1);
    expect(result.subtitleCount, 0);
    expect(session.disposedCount, 1);
  });
}

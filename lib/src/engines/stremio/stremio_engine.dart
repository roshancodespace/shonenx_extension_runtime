import 'dart:convert';

import '../../core/cancellation.dart';
import '../../core/engine_context.dart';
import '../../core/engine_contract.dart';
import '../../core/errors.dart';
import '../../models/extension_source.dart';
import '../../models/media_models.dart';
import '../../models/media_type.dart';
import '../../models/source_capabilities.dart';
import '../shared/js_catalog_engine.dart';
import 'stremio_models.dart';
import 'stremio_stream_parser.dart';
import 'stremio_transport.dart';

export 'stremio_models.dart'
    show
        StremioBehaviorHints,
        StremioCatalog,
        StremioConfigField,
        StremioManifest,
        StremioResource;
export 'stremio_stream_parser.dart'
    show parseStremioStreams, parseStremioSubtitles;
export 'stremio_transport.dart'
    show
        encodeStremioExtraArgs,
        normalizeAddonManifestUri,
        stremioConfigureUrl,
        stremioSourceId;

/// Pure-Dart engine implementing the official Stremio addon HTTP protocol.
///
/// Never performs implicit requests to third-party metadata addons (such as
/// Cinemeta). Stream-only and subtitle-only addons operate strictly on the
/// resources and ID prefixes declared in their manifest.
class StremioEngine extends CatalogEngine {
  StremioTransport? _transport;

  @override
  String get id => 'stremio';

  @override
  String get displayName => 'Stremio';

  @override
  Set<MediaType> get supportedMediaTypes => const {MediaType.video};

  @override
  bool get isConfigurable => true;

  @override
  String normalizeRepositoryUrl(String rawUrl) =>
      normalizeAddonManifestUri(rawUrl).toString();

  @override
  String? configurationUrl(ExtensionSource source) {
    final url = source.repoUrl;
    if (url == null || url.isEmpty) return null;
    if (!source.capabilities.configurable) return null;
    try {
      return stremioConfigureUrl(url);
    } on FormatException {
      return null;
    }
  }

  StremioTransport get transport => _transport ??= StremioTransport(
        context.httpClient,
      );

  @override
  Future<ExtensionRepository> addRepository(
    String url, {
    String? name,
    Set<MediaType>? mediaTypes,
  }) async {
    final normalized = normalizeAddonManifestUri(url).toString();
    final parsed = await validateRepository(normalized);
    return super.addRepository(
      normalized,
      name: name ?? parsed.first.name,
      mediaTypes: mediaTypes,
    );
  }

  /// Validates [newManifestUrl], installs the updated addon, and removes the
  /// previous repository URL if it changed so no duplicate entry remains.
  Future<ExtensionSource> replaceConfiguration(
    ExtensionSource current,
    String newManifestUrl,
  ) async {
    final normalized = normalizeAddonManifestUri(newManifestUrl).toString();
    final parsed = await validateRepository(normalized);
    final updated = parsed.first;
    await super.addRepository(
      normalized,
      name: updated.name,
      mediaTypes: {current.mediaType},
    );
    await install(updated);
    final oldUrl = current.repoUrl?.trim();
    if (oldUrl != null && oldUrl.isNotEmpty && oldUrl != normalized) {
      await removeRepository(oldUrl);
    }
    return updated;
  }

  @override
  List<ExtensionSource> parseCatalog(String body, String repoUrl) {
    final decoded = jsonDecode(body);
    if (decoded is! Map) {
      throw const FormatException('Invalid Stremio manifest');
    }
    final manifest = StremioManifest.fromJson(decoded);
    if (manifest.resources.isEmpty) {
      throw const FormatException('Stremio manifest declares no resources');
    }

    final sourceId = stremioSourceId(manifest.id, repoUrl);
    final caps = manifest.toCapabilities();
    return [
      ExtensionSource(
        id: sourceId,
        engineId: id,
        name: manifest.name,
        version: manifest.version,
        mediaType: MediaType.video,
        repoUrl: repoUrl,
        iconUrl: manifest.logo,
        isNsfw: manifest.behaviorHints.adult,
        supportsPopular: caps.catalog,
        supportsLatest: manifest.catalogs.length > 1,
        metadata: {
          'manifest': manifest.raw,
          'capabilities': caps.toJson(),
          if (manifest.description != null) 'description': manifest.description,
          if (manifest.background != null) 'background': manifest.background,
          if (manifest.config.isNotEmpty)
            'configFields': manifest.config.map((f) => f.toJson()).toList(),
        },
      ),
    ];
  }

  @override
  ExtensionSession openSession(ExtensionSource source) =>
      StremioSession(source, context, transport: transport);

  @override
  Future<void> dispose() async {
    _transport?.clearCache();
    _transport = null;
    await super.dispose();
  }
}

class StremioSession extends ExtensionSession {
  @override
  final ExtensionSource source;
  final EngineContext context;
  final StremioTransport _transport;
  StremioManifest? _cachedManifest;

  StremioSession(
    this.source,
    this.context, {
    StremioTransport? transport,
  }) : _transport = transport ?? StremioTransport(context.httpClient);

  StremioManifest get manifest {
    final existing = _cachedManifest;
    if (existing != null) return existing;
    final raw = source.metadata['manifest'];
    if (raw is Map && raw['id'] is String && raw['name'] is String) {
      return _cachedManifest = StremioManifest.fromJson(raw);
    }
    return _cachedManifest = StremioManifest(
      id: source.id,
      name: source.name,
      version: source.version,
    );
  }

  String get manifestUrl {
    final url = source.repoUrl;
    if (url == null || url.isEmpty) {
      throw const RuntimeExecutionException(
        'Missing manifest URL for Stremio addon',
      );
    }
    return url;
  }

  bool supports(
    String resource,
    String type,
    String id, {
    Map<String, String> extras = const {},
  }) =>
      manifest.isResourceSupported(resource, type, id, extras: extras);

  Future<Map<String, dynamic>> _requestResource({
    required String resource,
    required String type,
    required String id,
    Map<String, String> extras = const {},
    CancellationToken? cancellationToken,
    bool cacheable = true,
  }) {
    final uri = _transport.buildResourceUri(
      manifestUrl,
      resource: resource,
      type: type,
      id: id,
      extras: extras,
    );
    return _transport.getJson(
      uri,
      cancellationToken: cancellationToken,
      cacheable: cacheable,
    );
  }

  String key(String type, String id) => '$type/${Uri.encodeComponent(id)}';

  (String, String) parseKey(String value) {
    final index = value.indexOf('/');
    if (index < 1) throw const FormatException('Invalid addon media ID');
    return (
      value.substring(0, index),
      Uri.decodeComponent(value.substring(index + 1)),
    );
  }

  MediaItem itemFrom(Map<dynamic, dynamic> meta, String type, String id) {
    final tmdbId = meta['moviedb_id']?.toString();
    final imdbId = meta['imdb_id']?.toString() ?? (id.startsWith('tt') ? id : null);
    return MediaItem(
      url: key(type, id),
      title: (meta['name'] ?? meta['title'] ?? id).toString(),
      coverUrl: meta['poster']?.toString(),
      description: meta['description']?.toString(),
      genres: stringList(meta['genres'] ?? meta['genre']),
      metadata: {
        'type': type,
        'id': id,
        if (tmdbId != null && tmdbId.isNotEmpty) 'tmdbId': tmdbId,
        if (imdbId != null && imdbId.isNotEmpty) 'imdbId': imdbId,
        if (meta['background'] != null)
          'background': meta['background'].toString(),
        if (meta['logo'] != null) 'logo': meta['logo'].toString(),
        if (meta['banner'] != null) 'banner': meta['banner'].toString(),
        if (meta['posterShape'] != null)
          'posterShape': meta['posterShape'].toString(),
        if (meta['releaseInfo'] != null)
          'releaseInfo': meta['releaseInfo'].toString(),
        if (meta['imdbRating'] != null)
          'imdbRating': meta['imdbRating'].toString(),
        if (meta['runtime'] != null) 'runtime': meta['runtime'].toString(),
        if (meta['behaviorHints'] is Map)
          'behaviorHints': Map<String, dynamic>.from(
            meta['behaviorHints'] as Map,
          ),
        if (meta['links'] is List) 'links': meta['links'],
        if (meta['trailers'] is List) 'trailers': meta['trailers'],
      },
    );
  }

  @override
  Future<List<CatalogDescriptor>> getCatalogs() async =>
      manifest.toCatalogDescriptors(source.id);

  @override
  Future<MediaPage> getCatalog(
    CatalogDescriptor catalog, {
    int page = 1,
    Map<String, String> extras = const {},
    CancellationToken? cancellationToken,
  }) async {
    final requestExtras = <String, String>{...extras};
    if (page > 1) {
      if (!catalog.supportsSkip) {
        return const MediaPage(items: []);
      }
      requestExtras['skip'] = '${(page - 1) * catalog.skipStep}';
    }
    if (!supports(
      'catalog',
      catalog.type,
      catalog.id,
      extras: requestExtras,
    )) {
      return const MediaPage(items: []);
    }

    final data = await _requestResource(
      resource: 'catalog',
      type: catalog.type,
      id: catalog.id,
      extras: requestExtras,
      cancellationToken: cancellationToken,
    );
    final metas = mapList(data['metas'] ?? data['metasDetailed']);
    final items = <String, MediaItem>{};
    for (final meta in metas) {
      final metaId = meta['id']?.toString();
      if (metaId == null || metaId.isEmpty) continue;
      final item = itemFrom(
        meta,
        meta['type']?.toString() ?? catalog.type,
        metaId,
      );
      items[item.url] = item;
    }
    return MediaPage(
      items: items.values.toList(),
      hasNextPage: catalog.supportsSkip && metas.length >= catalog.skipStep,
    );
  }

  Future<MediaPage> _browseDefaultCatalog(
    int page, {
    String? query,
    required bool latest,
    CancellationToken? cancellationToken,
  }) async {
    if (manifest.catalogs.isEmpty) {
      return const MediaPage(items: []);
    }
    final isSearch = query != null && query.isNotEmpty;
    final items = <String, MediaItem>{};
    var hasNext = false;

    final grouped = <String, List<StremioCatalog>>{};
    for (final catalog in manifest.catalogs) {
      grouped.putIfAbsent(catalog.type, () => []).add(catalog);
    }

    for (final entry in grouped.entries) {
      final candidates = entry.value.where((c) {
        final descriptor = c.toDescriptor(source.id, manifest.behaviorHints);
        if (isSearch) {
          return descriptor.supportsSearch &&
              descriptor.extras
                  .where((e) => e.isRequired)
                  .every((e) => e.name == 'search');
        }
        return !descriptor.searchRequired &&
            descriptor.defaultBrowseExtras() != null;
      }).toList();
      if (candidates.isEmpty) continue;

      final chosen = candidates[latest && candidates.length > 1 ? 1 : 0];
      final descriptor = chosen.toDescriptor(source.id, manifest.behaviorHints);
      final extras = <String, String>{
        if (isSearch) 'search': query,
        if (!isSearch) ...?descriptor.defaultBrowseExtras(),
      };
      final result = await getCatalog(
        descriptor,
        page: page,
        extras: extras,
        cancellationToken: cancellationToken,
      );
      hasNext |= result.hasNextPage;
      for (final item in result.items) {
        items[item.url] = item;
      }
    }
    return MediaPage(items: items.values.toList(), hasNextPage: hasNext);
  }

  @override
  Future<MediaPage> getPopular(
    int page, {
    CancellationToken? cancellationToken,
  }) =>
      _browseDefaultCatalog(
        page,
        latest: false,
        cancellationToken: cancellationToken,
      );

  @override
  Future<MediaPage> getLatest(
    int page, {
    CancellationToken? cancellationToken,
  }) =>
      _browseDefaultCatalog(
        page,
        latest: true,
        cancellationToken: cancellationToken,
      );

  @override
  Future<MediaPage> search(
    String query,
    int page, {
    List<dynamic> filters = const [],
    CancellationToken? cancellationToken,
  }) =>
      _browseDefaultCatalog(
        page,
        query: query,
        latest: false,
        cancellationToken: cancellationToken,
      );

  @override
  Future<MediaDetail> getDetail(
    MediaItem item, {
    CancellationToken? cancellationToken,
  }) async {
    final (type, id) = parseKey(item.url);
    if (!supports('meta', type, id)) {
      throw RuntimeExecutionException(
        'Addon "${source.name}" does not provide metadata for "$type/$id"',
      );
    }
    final data = await _requestResource(
      resource: 'meta',
      type: type,
      id: id,
      cancellationToken: cancellationToken,
    );
    final meta = data['meta'];
    if (meta is! Map) {
      throw const RuntimeExecutionException('Addon returned no metadata');
    }
    final detail = itemFrom(meta, type, id);
    final episodes = [
      for (final video in mapList(meta['videos']))
        if (video['id'] != null)
          MediaEpisode(
            url: key(type, video['id'].toString()),
            name: (video['title'] ??
                    video['name'] ??
                    'Episode ${video['episode'] ?? ''}')
                .toString(),
            number: double.tryParse('${video['episode'] ?? video['number']}'),
            season: int.tryParse('${video['season']}'),
            description: video['overview']?.toString(),
            dateUpload: DateTime.tryParse('${video['released']}')
                ?.millisecondsSinceEpoch,
            metadata: {
              if (video['thumbnail'] != null)
                'thumbnail': video['thumbnail'].toString(),
              if (video['startTime'] != null)
                'startTime': video['startTime'].toString(),
              if (video['endTime'] != null)
                'endTime': video['endTime'].toString(),
              if (video['runtime'] != null)
                'runtime': video['runtime'].toString(),
            },
          ),
    ];
    if (episodes.isEmpty &&
        (type == 'movie' || type == 'tv' || type == 'channel')) {
      episodes.add(
        MediaEpisode(url: key(type, id), name: detail.title, number: 1),
      );
    }
    return MediaDetail(item: detail, episodes: episodes);
  }

  @override
  Future<List<VideoStream>> getVideoList(
    MediaEpisode episode, {
    CancellationToken? cancellationToken,
  }) async {
    final (type, id) = parseKey(episode.url);
    if (!supports('stream', type, id)) return const [];
    final data = await _requestResource(
      resource: 'stream',
      type: type,
      id: id,
      cancellationToken: cancellationToken,
    );
    return parseStremioStreams(data['streams']);
  }

  (String, String)? _matchIdentity(String resource, MediaIdentity identity) {
    final candidateTypes = <String>{
      identity.type,
      if (identity.type == 'anime') 'series',
      if (identity.type == 'tv') 'series',
    };
    final candidates = identity.candidateIds();
    for (final type in candidateTypes) {
      for (final candidate in candidates) {
        if (supports(resource, type, candidate)) {
          return (type, candidate);
        }
      }
    }
    return null;
  }

  @override
  Future<List<VideoStream>> getStreamsForIdentity(
    MediaIdentity identity, {
    CancellationToken? cancellationToken,
  }) async {
    final match = _matchIdentity('stream', identity);
    if (match == null) return const [];
    final data = await _requestResource(
      resource: 'stream',
      type: match.$1,
      id: match.$2,
      cancellationToken: cancellationToken,
    );
    return parseStremioStreams(data['streams']);
  }

  @override
  Future<List<MediaTrack>> getSubtitles(
    MediaIdentity identity, {
    CancellationToken? cancellationToken,
  }) async {
    final match = _matchIdentity('subtitles', identity);
    if (match == null) return const [];
    final extras = <String, String>{
      if (identity.videoHash != null && identity.videoHash!.isNotEmpty)
        'videoHash': identity.videoHash!,
      if (identity.videoSize != null && identity.videoSize! > 0)
        'videoSize': '${identity.videoSize}',
      if (identity.filename != null && identity.filename!.isNotEmpty)
        'filename': identity.filename!,
    };
    final data = await _requestResource(
      resource: 'subtitles',
      type: match.$1,
      id: match.$2,
      extras: extras,
      cancellationToken: cancellationToken,
    );
    return parseStremioSubtitles(data['subtitles']);
  }

  @override
  Future<void> emitActivityEvent(
    ActivityEvent event, {
    CancellationToken? cancellationToken,
  }) async {
    final resource = event.isPlayerEvent ? 'player' : 'library';
    final match = _matchIdentity(resource, event.identity);
    if (match == null) return;

    final action = switch (event.type) {
      ActivityEventType.start => 'start',
      ActivityEventType.pause => 'pause',
      ActivityEventType.stop => 'stop',
      ActivityEventType.libraryAdd => 'libraryAdd',
      ActivityEventType.libraryRemove => 'libraryRemove',
      ActivityEventType.watched => 'watched',
      ActivityEventType.unwatched => 'unwatched',
    };
    final extras = <String, String>{
      'action': action,
      if (event.isPlayerEvent && event.positionMs != null)
        'currentTime': '${event.positionMs}',
      if (event.isPlayerEvent && event.durationMs != null)
        'duration': '${event.durationMs}',
      if (event.isLibraryEvent && event.videoIds.isNotEmpty)
        'videoId': event.videoIds.join(','),
    };
    await _requestResource(
      resource: resource,
      type: match.$1,
      id: match.$2,
      extras: extras,
      cancellationToken: cancellationToken,
      cacheable: false,
    );
  }

  @override
  Future<List<ExtensionRepository>> getAddonCatalogs() async {
    if (manifest.addonCatalogs.isEmpty) return const [];
    final repos = <ExtensionRepository>[];
    for (final catalog in manifest.addonCatalogs) {
      try {
        final data = await _requestResource(
          resource: 'addon_catalog',
          type: catalog.type,
          id: catalog.id,
        );
        for (final entry in mapList(data['addons'])) {
          final transportUrl = entry['transportUrl']?.toString();
          if (transportUrl == null || transportUrl.isEmpty) continue;
          final nested = entry['manifest'];
          repos.add(
            ExtensionRepository(
              engineId: 'stremio',
              url: normalizeAddonManifestUri(transportUrl).toString(),
              name: nested is Map ? nested['name']?.toString() : null,
              mediaTypes: const {MediaType.video},
            ),
          );
        }
      } catch (_) {
        // Ignore individual addon catalog failures so remaining catalogs load.
      }
    }
    return repos;
  }
}

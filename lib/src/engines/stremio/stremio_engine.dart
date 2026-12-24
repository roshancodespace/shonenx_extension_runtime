import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../core/cancellation.dart';
import '../../core/engine_context.dart';
import '../../core/engine_contract.dart';
import '../../core/errors.dart';
import '../../models/extension_source.dart';
import '../../models/media_models.dart';
import '../../models/media_type.dart';
import '../shared/js_catalog_engine.dart';

Uri normalizeAddonManifestUri(String value) {
  var raw = value.trim();
  if (raw.startsWith('stremio://')) {
    raw = raw.replaceFirst('stremio://', 'https://');
  }
  if (!raw.contains('://')) raw = 'https://$raw';
  final uri = Uri.parse(raw);
  if (!{'http', 'https'}.contains(uri.scheme) || uri.host.isEmpty) {
    throw const FormatException('Expected an HTTP manifest URL');
  }
  final path = uri.path.replaceFirst(RegExp(r'/+$'), '');
  return uri
      .replace(
        path: path.endsWith('/manifest.json') ? path : '$path/manifest.json',
      )
      .removeFragment();
}

List<Map> objects(dynamic value) =>
    value is List ? value.whereType<Map>().toList() : const [];

List<String> strings(dynamic value) =>
    value is List ? value.whereType<String>().toList() : const [];

class StremioEngine extends CatalogEngine {
  @override
  String get id => 'stremio';

  @override
  String get displayName => 'Stremio';

  @override
  Set<MediaType> get supportedMediaTypes => const {MediaType.video};

  @override
  Future<ExtensionRepository> addRepository(
    String url, {
    String? name,
    Set<MediaType>? mediaTypes,
  }) => super.addRepository(
    normalizeAddonManifestUri(url).toString(),
    name: name,
    mediaTypes: mediaTypes,
  );

  @override
  List<ExtensionSource> parseCatalog(String body, String repoUrl) {
    final manifest = jsonDecode(body);
    if (manifest is! Map ||
        manifest['id'] is! String ||
        manifest['name'] is! String ||
        manifest['version'] == null) {
      throw const FormatException('Invalid Stremio manifest');
    }
    final types = strings(manifest['types']);
    if (!types.any(
      (type) => const ['movie', 'series', 'anime', 'tv'].contains(type),
    )) {
      return [];
    }
    return [
      ExtensionSource(
        id: '${manifest['id']}@${sha256.convert(utf8.encode(repoUrl))}',
        engineId: id,
        name: manifest['name'] as String,
        version: manifest['version'].toString(),
        mediaType: MediaType.video,
        repoUrl: repoUrl,
        iconUrl: manifest['logo']?.toString(),
        metadata: {'manifest': manifest},
      ),
    ];
  }

  @override
  ExtensionSession openSession(ExtensionSource source) =>
      StremioSession(source, context);
}

class StremioSession extends ExtensionSession {
  static const cinemeta = 'https://v3-cinemeta.strem.io/manifest.json';

  @override
  final ExtensionSource source;
  final EngineContext context;

  StremioSession(this.source, this.context);

  Map get manifest => source.metadata['manifest'] as Map? ?? const {};
  List<String> get types => strings(manifest['types']);
  String get manifestUrl => source.repoUrl ?? cinemeta;

  bool supports(String resource, String type, String id) {
    final resources = manifest['resources'];
    if (resources is! List) return false;
    return resources.any((entry) {
      if (entry is String && entry != resource) return false;
      if (entry is Map && entry['name'] != resource) return false;
      if (entry is! Map && entry is! String) return false;
      final allowed = entry is Map && entry['types'] is List
          ? strings(entry['types'])
          : types;
      final prefixes = strings(
        entry is Map
            ? entry['idPrefixes'] ?? manifest['idPrefixes']
            : manifest['idPrefixes'],
      );
      return (allowed.isEmpty || allowed.contains(type)) &&
          (prefixes.isEmpty || prefixes.any(id.startsWith));
    });
  }

  Future<Map> request(
    String base,
    List<String> path,
    CancellationToken? token,
  ) async {
    token?.throwIfCancelled();
    final uri = normalizeAddonManifestUri(base);
    final segments = path.map(
      (segment) => segment.startsWith('search=') || segment.startsWith('skip=')
          ? segment
          : Uri.encodeComponent(segment),
    );
    final url = uri.replace(
      path:
          '${uri.path.substring(0, uri.path.lastIndexOf('/') + 1)}${segments.join('/')}',
    );
    final response = await context.httpClient
        .get(url)
        .timeout(const Duration(seconds: 30));
    token?.throwIfCancelled();
    if (response.statusCode != 200) {
      throw RuntimeExecutionException(
        'Addon request failed (${response.statusCode})',
      );
    }
    final decoded = jsonDecode(response.body);
    if (decoded is! Map) throw const FormatException('Invalid addon response');
    return decoded;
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

  MediaItem itemFrom(Map meta, String type, String id) => MediaItem(
    url: key(type, id),
    title: (meta['name'] ?? meta['title'] ?? id).toString(),
    coverUrl: meta['poster']?.toString(),
    description: meta['description']?.toString(),
    genres: strings(meta['genres'] ?? meta['genre']),
    metadata: {
      'type': type,
      if (meta['moviedb_id'] != null) 'tmdbId': meta['moviedb_id'],
    },
  );

  Future<MediaPage> catalog(
    int page,
    String? query,
    bool latest,
    CancellationToken? token,
  ) async {
    final search = query != null && query.isNotEmpty;
    final items = <String, MediaItem>{};
    var next = false;
    final catalogs = objects(manifest['catalogs']);
    final supportedTypes = types.where(
      (t) => ['movie', 'series', 'anime', 'tv'].contains(t),
    );
    for (final type in supportedTypes) {
      final candidates = catalogs.where((c) {
        if (c['type'] != type) return false;
        final extras = objects(c['extra']);
        final names = {
          ...strings(c['extraSupported']),
          ...extras.map((e) => e['name']),
        };
        final required = extras.where((e) => e['isRequired'] == true);
        return (!search || names.contains('search')) &&
            required.every((e) => search && e['name'] == 'search');
      }).toList();
      final chosen = candidates.isEmpty
          ? null
          : candidates[latest && candidates.length > 1 ? 1 : 0];
      if (chosen == null && !['movie', 'series', 'tv'].contains(type)) continue;
      final actualType = chosen == null && type == 'tv' ? 'series' : type;
      final extras = objects(chosen?['extra']);
      final canSkip = chosen == null
          ? !search
          : strings(chosen['extraSupported']).contains('skip') ||
                extras.any((e) => e['name'] == 'skip');
      if (page > 1 && !canSkip) continue;
      final params = [
        if (search) 'search=${Uri.encodeComponent(query)}',
        if (page > 1) 'skip=${(page - 1) * 100}',
      ];
      final id = chosen?['id']?.toString() ?? 'top';
      final data = await request(chosen == null ? cinemeta : manifestUrl, [
        'catalog',
        actualType,
        if (params.isEmpty) '$id.json' else id,
        if (params.isNotEmpty) '${params.join('&')}.json',
      ], token);
      final metas = objects(data['metas'] ?? data['metasDetailed']);
      next |= canSkip && metas.length >= 100;
      for (final meta in metas) {
        final metaId = meta['id']?.toString();
        if (metaId == null || metaId.isEmpty) continue;
        final item = itemFrom(
          meta,
          meta['type']?.toString() ?? actualType,
          metaId,
        );
        items[item.url] = item;
      }
    }
    return MediaPage(items: items.values.toList(), hasNextPage: next);
  }

  @override
  Future<MediaPage> getPopular(
    int page, {
    CancellationToken? cancellationToken,
  }) => catalog(page, null, false, cancellationToken);

  @override
  Future<MediaPage> getLatest(
    int page, {
    CancellationToken? cancellationToken,
  }) => catalog(page, null, true, cancellationToken);

  @override
  Future<MediaPage> search(
    String query,
    int page, {
    List<dynamic> filters = const [],
    CancellationToken? cancellationToken,
  }) => catalog(page, query, false, cancellationToken);

  @override
  Future<MediaDetail> getDetail(
    MediaItem item, {
    CancellationToken? cancellationToken,
  }) async {
    final (type, id) = parseKey(item.url);
    final data = await request(
      supports('meta', type, id) ? manifestUrl : cinemeta,
      ['meta', type, '$id.json'],
      cancellationToken,
    );
    final meta = data['meta'];
    if (meta is! Map)
      throw const RuntimeExecutionException('Addon returned no metadata');
    final detail = itemFrom(meta, type, id);
    final episodes = [
      for (final video in objects(meta['videos']))
        if (video['id'] != null)
          MediaEpisode(
            url: key(type, video['id'].toString()),
            name:
                (video['title'] ??
                        video['name'] ??
                        'Episode ${video['episode'] ?? ''}')
                    .toString(),
            number: double.tryParse('${video['episode'] ?? video['number']}'),
            season: int.tryParse('${video['season']}'),
            description: video['overview']?.toString(),
            dateUpload: DateTime.tryParse('${video['released']}')
                ?.millisecondsSinceEpoch,
          ),
    ];
    if (type == 'movie' && episodes.isEmpty) {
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
    if (!supports('stream', type, id)) return [];
    final data = await request(manifestUrl, [
      'stream',
      type,
      '$id.json',
    ], cancellationToken);
    return parseStreams(data['streams']);
  }
}

List<VideoStream> parseStreams(dynamic raw) {
  final result = <VideoStream>[];
  for (final stream in objects(raw)) {
    var url = stream['url']?.toString() ?? '';
    final hash = stream['infoHash']?.toString();
    if (url.isEmpty &&
        hash != null &&
        RegExp(r'^[a-fA-F0-9]{40}$').hasMatch(hash)) {
      final trackers = strings(stream['sources'])
          .where((source) => source.startsWith('tracker:'));
      final fileIndex = int.tryParse('${stream['fileIdx']}');
      url =
          'magnet:?xt=urn:btih:$hash'
          '${trackers.map((t) => '&tr=${Uri.encodeComponent(t.substring(8))}').join()}'
          '${fileIndex != null && fileIndex >= 0 ? '&so=$fileIndex' : ''}';
    }
    final uri = Uri.tryParse(url);
    if (uri == null || !['http', 'https', 'magnet'].contains(uri.scheme))
      continue;
    final hints = stream['behaviorHints'];
    final proxy = hints is Map ? hints['proxyHeaders'] : null;
    final headers =
        stream['headers'] ?? (proxy is Map ? proxy['request'] : null);
    result.add(
      VideoStream(
        url: url,
        quality: (stream['quality'] ?? stream['name'] ?? 'Default').toString(),
        title: (stream['title'] ?? stream['name'])?.toString(),
        headers: headers is Map
            ? headers.map((k, v) => MapEntry(k.toString(), v.toString()))
            : const {},
        subtitles: [
          for (final track in objects(stream['subtitles']))
            if (track['url'] is String && (track['url'] as String).isNotEmpty)
              MediaTrack(
                url: track['url'] as String,
                label:
                    (track['lang'] ??
                            track['language'] ??
                            track['name'] ??
                            'Subtitle')
                        .toString(),
              ),
        ],
      ),
    );
  }
  return result;
}

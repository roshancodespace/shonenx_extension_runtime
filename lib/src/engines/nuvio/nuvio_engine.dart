import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import '../../core/cancellation.dart';
import '../../core/engine_context.dart';
import '../../core/engine_contract.dart';
import '../../core/errors.dart';
import '../../models/extension_source.dart';
import '../../models/media_models.dart';
import '../../models/media_type.dart';
import '../../models/source_capabilities.dart';
import '../../runtime/js/js_isolation_pool.dart';
import '../shared/js_catalog_engine.dart';
import 'nuvio_manifest.dart';
import 'nuvio_stream_parser.dart';

export 'nuvio_manifest.dart'
    show
        AddonManifestKind,
        detectAddonManifestKind,
        normalizeNuvioManifestUri,
        nuvioSupportsPlatform;
export 'nuvio_stream_parser.dart' show parseNuvioStreams;

/// Engine for native Nuvio JavaScript stream plugins (`getStreams`).
///
/// Plugins run inside isolated QuickJS contexts managed by [JsIsolationPool]
/// with bounded concurrency, timeouts, cancelable HTTP, and Cheerio/Crypto
/// polyfills. Does not fall back to Cinemeta or duplicate Stremio's protocol.
class NuvioEngine extends JsCatalogEngine {
  final IsolatedJsRunner? _jsRunner;
  JsIsolationPool? _pool;
  final Map<String, String> _tmdbCache = {};

  NuvioEngine({IsolatedJsRunner? jsRunner}) : _jsRunner = jsRunner;

  @override
  String get id => 'nuvio';

  @override
  String get displayName => 'Nuvio';

  @override
  Set<MediaType> get supportedMediaTypes => const {MediaType.video};

  @override
  bool get isConfigurable => true;

  @override
  String normalizeRepositoryUrl(String rawUrl) =>
      normalizeNuvioManifestUri(rawUrl).toString();

  JsIsolationPool get isolationPool => _pool ??= JsIsolationPool(
        httpClient: context.httpClient,
        logger: context.logger,
        maxConcurrency: context.jsMaxConcurrency,
        defaultTimeout: context.jsExecutionTimeout,
        defaultMaxResponseBytes: context.jsMaxResponseBytes,
        runner: _jsRunner,
      );

  @override
  Future<ExtensionRepository> addRepository(
    String url, {
    String? name,
    Set<MediaType>? mediaTypes,
  }) async {
    final normalized = normalizeNuvioManifestUri(url).toString();
    await validateRepository(normalized);
    return super.addRepository(
      normalized,
      name: name,
      mediaTypes: mediaTypes,
    );
  }

  @override
  List<ExtensionSource> parseCatalog(String body, String repoUrl) {
    if (detectAddonManifestKind(body) == AddonManifestKind.stremio) {
      throw const FormatException(
        'This URL is a Stremio addon manifest; add it under the Stremio engine.',
      );
    }
    final scrapers = parseNuvioScrapers(body);
    final sources = <ExtensionSource>[];
    for (final scraper in scrapers) {
      final scraperId = scraper['id']?.toString();
      final filename =
          (scraper['sourceUrl'] ?? scraper['url'] ?? scraper['filename'])
              ?.toString();
      if (scraperId == null ||
          scraperId.isEmpty ||
          filename == null ||
          filename.isEmpty) {
        continue;
      }
      if (!nuvioSupportsPlatform(scraper, HostPlatform.current)) continue;

      final rawTypes = scraper['supportedTypes'] ?? scraper['supportedMedia'];
      final typeList = rawTypes is List
          ? rawTypes.whereType<String>().map((s) => s.toLowerCase()).toList()
          : const <String>[];
      final types = <String>{
        if (typeList.isEmpty || typeList.contains('movie')) 'movie',
        if (typeList.isEmpty ||
            typeList.any((t) => const ['tv', 'series', 'anime', 'show'].contains(t)))
          'series',
      };
      if (types.isEmpty) continue;

      final languages = scraper['contentLanguage'] is List
          ? (scraper['contentLanguage'] as List).whereType<String>().toList()
          : const <String>[];
      final formats = (scraper['formats'] ?? scraper['supportedFormats']) is List
          ? ((scraper['formats'] ?? scraper['supportedFormats']) as List)
              .whereType<String>()
              .toList()
          : const <String>[];
      final hasSettings = scraper['hasSettings'] == true;
      final staticSettings = scraper['settings'] is List
          ? scraper['settings'] as List
          : const [];

      final caps = SourceCapabilities(
        streams: true,
        directById: true,
        configurable: hasSettings || staticSettings.isNotEmpty,
        supportedTypes: types.toList(),
        resourceTypes: {'stream': types.toList()},
        resourceIdPrefixes: {
          'stream': const ['tmdb:', 'tt'],
        },
      );

      sources.add(
        ExtensionSource(
          id: sha256.convert(utf8.encode('$scraperId@$repoUrl')).toString(),
          engineId: id,
          name: scraper['name']?.toString() ?? scraperId,
          mediaType: MediaType.video,
          lang: languages.length == 1 ? languages.first : 'all',
          version: scraper['version']?.toString() ?? '1.0.0',
          iconUrl: scraper['logo']?.toString(),
          repoUrl: repoUrl,
          packageUrl: Uri.parse(repoUrl)
              .resolve(filename.replaceFirst(RegExp(r'^/+'), ''))
              .toString(),
          isEnabled: scraper['enabled'] != false,
          supportsPopular: false,
          supportsLatest: false,
          metadata: {
            'scraperId': scraperId,
            'hasSettings': hasSettings,
            'settings': staticSettings,
            'capabilities': caps.toJson(),
            if (scraper['description'] != null)
              'description': scraper['description'].toString(),
            if (languages.isNotEmpty) 'contentLanguage': languages,
            if (formats.isNotEmpty) 'formats': formats,
            if (scraper['supportsExternalPlayer'] != null)
              'supportsExternalPlayer': scraper['supportsExternalPlayer'] == true,
            if (scraper['limited'] != null) 'limited': scraper['limited'] == true,
          },
        ),
      );
    }
    return sources;
  }

  @override
  ExtensionSession createSession(
    ExtensionSource source,
    EngineContext context,
    File scriptFile,
  ) =>
      NuvioSession(
        source: source,
        context: context,
        scriptFile: scriptFile,
        pool: isolationPool,
        tmdbCache: _tmdbCache,
      );

  @override
  Future<void> dispose() async {
    await _pool?.dispose();
    _pool = null;
    _tmdbCache.clear();
    await super.dispose();
  }
}

class NuvioSession extends ExtensionSession {
  static const _tmdbKey = 'runtime.tmdbApiKey';

  @override
  final ExtensionSource source;
  final EngineContext context;
  final File scriptFile;
  final JsIsolationPool pool;
  final Map<String, String> _tmdbCache;

  NuvioSession({
    required this.source,
    required this.context,
    required this.scriptFile,
    required this.pool,
    required Map<String, String> tmdbCache,
  }) : _tmdbCache = tmdbCache;

  String get _scraperId => source.metadata['scraperId']?.toString() ?? source.id;
  String get _settingsKey => 'nuvio.settings.${source.uniqueKey}';

  Future<String> _loadScript() async {
    final inline = source.metadata['sourceCode']?.toString() ?? '';
    if (inline.isNotEmpty) return inline;
    if (await scriptFile.exists()) return scriptFile.readAsString();
    throw RuntimeExecutionException('Script not found for ${source.name}');
  }

  Future<Map<String, dynamic>> _loadSettings(
    List<dynamic> schemaFields,
  ) async {
    final stored = await context.storage.getString(_settingsKey);
    return {
      _tmdbKey: const String.fromEnvironment('TMDB_API_KEY'),
      for (final field in schemaFields.whereType<Map<dynamic, dynamic>>())
        if (field['key'] is String)
          field['key'] as String: field['defaultValue'],
      if (stored != null && stored.isNotEmpty)
        ...Map<String, dynamic>.from(jsonDecode(stored) as Map),
    };
  }

  Future<List<dynamic>> _resolveSettingsSchema({
    CancellationToken? cancellationToken,
  }) async {
    final staticFields = source.metadata['settings'] is List
        ? source.metadata['settings'] as List
        : const [];
    if (source.metadata['hasSettings'] != true) return staticFields;

    try {
      final code = await _loadScript();
      final result = await pool.execute(
        IsolatedJsRequest(
          pluginId: _scraperId,
          scriptCode: code,
          entryFunction: 'onSettings',
          timeout: context.jsExecutionTimeout,
          maxResponseBytes: context.jsMaxResponseBytes,
        ),
        cancellationToken: cancellationToken,
      );
      if (result is List && result.isNotEmpty) return result;
    } catch (e) {
      context.logger.warning(
        'nuvio',
        'onSettings() failed for "${source.name}": $e',
      );
    }
    return staticFields;
  }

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
      throw RuntimeExecutionException(
        'Nuvio plugin "${source.name}" is stream-only and does not provide metadata.',
      );

  @override
  Future<List<SourcePreference>> getPreferences() async {
    final schema = await _resolveSettingsSchema();
    final settings = await _loadSettings(schema);
    return [
      SourcePreference(
        key: _tmdbKey,
        title: 'TMDB API key',
        type: 'text',
        summary: 'Optional, for resolving IMDb IDs to numeric TMDB IDs',
        value: settings[_tmdbKey],
      ),
      for (final field in schema.whereType<Map<dynamic, dynamic>>())
        if (field['key'] is String)
          SourcePreference(
            key: field['key'] as String,
            title: (field['label'] ?? field['title'] ?? field['key']).toString(),
            type: switch (field['type']?.toString().toLowerCase()) {
              'select' || 'dropdown' => 'list',
              'boolean' || 'toggle' || 'checkbox' => 'switch',
              'password' || 'input' => 'text',
              final type => type ?? 'text',
            },
            summary: field['description']?.toString(),
            value: settings[field['key']],
            defaultValue: field['defaultValue'],
            entries: field['options'] is List
                ? (field['options'] as List)
                    .map((o) => o is Map ? '${o['label'] ?? o['value']}' : '$o')
                    .toList()
                : const [],
            entryValues: field['options'] is List
                ? (field['options'] as List)
                    .map((o) => o is Map ? '${o['value'] ?? o['label']}' : '$o')
                    .toList()
                : const [],
          ),
    ];
  }

  @override
  Future<bool> setPreference(SourcePreference preference, dynamic value) async {
    final stored = await context.storage.getString(_settingsKey);
    final current = stored != null && stored.isNotEmpty
        ? Map<String, dynamic>.from(jsonDecode(stored) as Map)
        : <String, dynamic>{};
    current[preference.key] = value;
    await context.storage.setString(_settingsKey, jsonEncode(current));
    return true;
  }

  Future<String?> _resolveTmdbId(
    String mediaId,
    String mediaType,
    String apiKey,
    CancellationToken? token,
  ) async {
    final clean = mediaId.replaceFirst(RegExp(r'^tmdb:'), '');
    if (RegExp(r'^\d+$').hasMatch(clean)) return clean;
    if (!clean.startsWith('tt') || apiKey.isEmpty) return clean;

    final cacheKey = '$mediaType:$clean';
    final cached = _tmdbCache[cacheKey];
    if (cached != null) return cached;

    token?.throwIfCancelled();
    final response = await context.httpClient
        .get(
          Uri.https('api.themoviedb.org', '/3/find/$clean', {
            'api_key': apiKey,
            'external_source': 'imdb_id',
          }),
        )
        .timeout(const Duration(seconds: 15));
    token?.throwIfCancelled();
    if (response.statusCode != 200) return clean;

    final decoded = jsonDecode(response.body);
    if (decoded is! Map) return clean;
    final key = mediaType == 'movie' ? 'movie_results' : 'tv_results';
    final results = decoded[key];
    if (results is List && results.isNotEmpty && results.first is Map) {
      final resolved = (results.first as Map)['id']?.toString();
      if (resolved != null && resolved.isNotEmpty) {
        _tmdbCache[cacheKey] = resolved;
        return resolved;
      }
    }
    return clean;
  }

  @override
  Future<List<VideoStream>> getStreamsForIdentity(
    MediaIdentity identity, {
    CancellationToken? cancellationToken,
  }) async {
    final mediaType = identity.isMovie ? 'movie' : 'tv';
    final rawId = identity.tmdbId ?? identity.imdbId;
    if (rawId == null || rawId.isEmpty) return const [];

    final settings = await _loadSettings(
      source.metadata['settings'] is List
          ? source.metadata['settings'] as List
          : const [],
    );
    final apiKey = settings.remove(_tmdbKey)?.toString() ?? '';
    final resolvedId = await _resolveTmdbId(
      rawId,
      mediaType,
      apiKey,
      cancellationToken,
    );
    if (resolvedId == null || resolvedId.isEmpty) return const [];

    final code = await _loadScript();
    final raw = await pool.execute(
      IsolatedJsRequest(
        pluginId: _scraperId,
        scriptCode: code,
        entryFunction: 'getStreams',
        args: [
          resolvedId,
          mediaType,
          if (mediaType == 'movie') null else identity.season,
          if (mediaType == 'movie') null else identity.episode,
        ],
        settings: settings,
        tmdbApiKey: apiKey,
        timeout: context.jsExecutionTimeout,
        maxResponseBytes: context.jsMaxResponseBytes,
      ),
      cancellationToken: cancellationToken,
    );
    return parseNuvioStreams(raw);
  }

  @override
  Future<List<VideoStream>> getVideoList(
    MediaEpisode episode, {
    CancellationToken? cancellationToken,
  }) async {
    final decoded = jsonDecode(Uri.decodeComponent(episode.url));
    if (decoded is! List || decoded.length != 4) {
      throw const RuntimeExecutionException('Invalid Nuvio episode ID');
    }
    final isMovie = decoded[1]?.toString() == 'movie';
    final id = decoded[0]?.toString() ?? '';
    final identity = MediaIdentity(
      type: isMovie ? 'movie' : 'series',
      tmdbId: RegExp(r'^(?:tmdb:)?\d+$').hasMatch(id) ? id : null,
      imdbId: id.startsWith('tt') ? id : null,
      season: int.tryParse('${decoded[2]}'),
      episode: int.tryParse('${decoded[3]}'),
    );
    return getStreamsForIdentity(
      identity,
      cancellationToken: cancellationToken,
    );
  }
}

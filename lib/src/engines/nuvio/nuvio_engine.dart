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
import '../shared/js_catalog_engine.dart';
import '../stremio/stremio_engine.dart';

class NuvioEngine extends JsCatalogEngine {
  @override
  String get id => 'nuvio';

  @override
  String get displayName => 'Nuvio';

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
    final decoded = jsonDecode(body);
    if (decoded is! Map || decoded['scrapers'] is! List) {
      throw const FormatException('Invalid Nuvio manifest');
    }
    final sources = <ExtensionSource>[];
    for (final scraper in objects(decoded['scrapers'])) {
      final scraperId = scraper['id']?.toString();
      final filename =
          (scraper['sourceUrl'] ?? scraper['url'] ?? scraper['filename'])
              ?.toString();
      if (scraperId == null ||
          scraperId.isEmpty ||
          filename == null ||
          filename.isEmpty ||
          scraper['enabled'] == false)
        continue;
      final rawTypes = strings(
        scraper['supportedTypes'] ?? scraper['supportedMedia'],
      );
      final types = <String>{
        if (rawTypes.isEmpty || rawTypes.contains('movie')) 'movie',
        if (rawTypes.isEmpty ||
            rawTypes.any((t) => ['tv', 'series', 'anime'].contains(t)))
          'series',
      };
      if (types.isEmpty) continue;
      final languages = strings(scraper['contentLanguage']);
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
          metadata: {
            'manifest': {
              'id': scraperId,
              'name': scraper['name']?.toString() ?? scraperId,
              'version': scraper['version']?.toString() ?? '1.0.0',
              'types': types.toList(),
              'resources': const ['catalog', 'meta'],
              'catalogs': [
                for (final t in types)
                  {
                    'id': 'top',
                    'type': t,
                    'name': t,
                    'extra': const [
                      {'name': 'search'},
                      {'name': 'skip'},
                    ],
                  },
              ],
            },
            'settings': scraper['settings'] ?? [],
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
  ) => NuvioSession(source, context, scriptFile);
}

class NuvioSession extends JsModuleSession {
  final StremioSession _metadata;
  final EngineContext _context;

  NuvioSession(ExtensionSource source, EngineContext context, File scriptFile)
    : _metadata = StremioSession(source, context),
      _context = context,
      super(source: source, context: context, scriptFile: scriptFile);

  @override
  String adaptCode(String code) =>
      '''
const __nuvioEntry = (() => {
  let SCRAPER_SETTINGS = {};
  let TMDB_API_KEY = '';
  const module = {exports: {}};
  const exports = module.exports;
  const fetch = (url, init = {}) => fetchv2(url, init.headers || {}, init.method || 'GET', init.body || null);
  const require = name => {
    if (['cheerio', 'cheerio-without-node-native', 'react-native-cheerio'].includes(name)) return lnReaderCheerio;
    if (name === 'node-fetch' || name === 'cross-fetch') return fetch;
    throw new Error('Nuvio host library not implemented: ' + name);
  };
  let __nuvioGetStreams;
  (() => {
$code
    if (typeof getStreams === 'function') __nuvioGetStreams = getStreams;
  })();
  const __nuvioPlugin = module.exports.default || module.exports;
  return (id, type, season, episode, settings, apiKey) => {
    SCRAPER_SETTINGS = settings;
    TMDB_API_KEY = apiKey;
    const resolve = (__nuvioPlugin && __nuvioPlugin.getStreams) || __nuvioGetStreams;
    if (typeof resolve !== 'function') throw new Error('Missing Nuvio getStreams export');
    return resolve(id, type, season, episode);
  };
})();
const extractStreamUrl = (...args) => __nuvioEntry(...args);
''';

  @override
  Future<MediaPage> getPopular(
    int page, {
    CancellationToken? cancellationToken,
  }) => _metadata.getPopular(page, cancellationToken: cancellationToken);

  @override
  Future<MediaPage> getLatest(
    int page, {
    CancellationToken? cancellationToken,
  }) => _metadata.getLatest(page, cancellationToken: cancellationToken);

  @override
  Future<MediaPage> search(
    String query,
    int page, {
    List<dynamic> filters = const [],
    CancellationToken? cancellationToken,
  }) => _metadata.search(query, page, cancellationToken: cancellationToken);

  @override
  Future<MediaDetail> getDetail(
    MediaItem item, {
    CancellationToken? cancellationToken,
  }) async {
    final detail = await _metadata.getDetail(
      item,
      cancellationToken: cancellationToken,
    );
    final (type, id) = _metadata.parseKey(item.url);
    final tmdb = detail.item.metadata['tmdbId']?.toString() ?? id;
    return MediaDetail(
      item: detail.item,
      episodes: [
        for (final episode in detail.episodes)
          MediaEpisode(
            url: Uri.encodeComponent(
              jsonEncode([
                tmdb,
                type == 'movie' ? 'movie' : 'tv',
                if (type == 'movie') null else episode.season,
                if (type == 'movie') null else episode.number?.toInt(),
              ]),
            ),
            name: episode.name,
            number: episode.number,
            season: episode.season,
            dateUpload: episode.dateUpload,
            description: episode.description,
          ),
      ],
    );
  }

  static const _tmdbKey = 'runtime.tmdbApiKey';

  String get _settingsKey => 'nuvio.settings.${source.uniqueKey}';

  Future<Map<String, dynamic>> _settings() async {
    final stored = await _context.storage.getString(_settingsKey);
    return {
      _tmdbKey: const String.fromEnvironment('TMDB_API_KEY'),
      for (final field in objects(source.metadata['settings']))
        if (field['key'] is String)
          field['key'] as String: field['defaultValue'],
      if (stored != null)
        ...Map<String, dynamic>.from(jsonDecode(stored) as Map),
    };
  }

  @override
  Future<List<SourcePreference>> getPreferences() async {
    final settings = await _settings();
    return [
      SourcePreference(
        key: _tmdbKey,
        title: 'TMDB API key',
        type: 'text',
        summary: 'Optional, for plugins requiring numeric TMDB IDs',
        value: settings[_tmdbKey],
      ),
      for (final field in objects(source.metadata['settings']))
        if (field['key'] is String)
          SourcePreference(
            key: field['key'] as String,
            title: (field['label'] ?? field['key']).toString(),
            type: switch (field['type']) {
              'select' || 'dropdown' => 'list',
              'boolean' || 'toggle' => 'switch',
              'password' || 'input' => 'text',
              final type => type?.toString() ?? 'text',
            },
            summary: field['description']?.toString(),
            value: settings[field['key']],
            defaultValue: field['defaultValue'],
            entries: objects(field['options'])
                .map((e) => '${e['label']}')
                .toList(),
            entryValues: objects(field['options'])
                .map((e) => '${e['value']}')
                .toList(),
          ),
    ];
  }

  @override
  Future<bool> setPreference(SourcePreference preference, dynamic value) async {
    final settings = await _settings();
    if (!settings.containsKey(preference.key)) return false;
    settings[preference.key] = value;
    await _context.storage.setString(_settingsKey, jsonEncode(settings));
    return true;
  }

  @override
  Future<List<VideoStream>> getVideoList(
    MediaEpisode episode, {
    CancellationToken? cancellationToken,
  }) async {
    final args = jsonDecode(Uri.decodeComponent(episode.url));
    if (args is! List || args.length != 4) {
      throw const RuntimeExecutionException('Invalid Nuvio episode ID');
    }
    final settings = await _settings();
    final apiKey = settings.remove(_tmdbKey)?.toString() ?? '';
    if (apiKey.isNotEmpty && args.first.toString().startsWith('tt')) {
      cancellationToken?.throwIfCancelled();
      final response = await _context.httpClient
          .get(
            Uri.https('api.themoviedb.org', '/3/find/${args.first}', {
              'api_key': apiKey,
              'external_source': 'imdb_id',
            }),
          )
          .timeout(const Duration(seconds: 20));
      cancellationToken?.throwIfCancelled();
      if (response.statusCode != 200) {
        throw const RuntimeExecutionException('TMDB ID lookup failed');
      }
      final decoded = jsonDecode(response.body) as Map;
      final results = objects(
        decoded[args[1] == 'movie' ? 'movie_results' : 'tv_results'],
      );
      if (results.isNotEmpty && results.first['id'] != null) {
        args[0] = results.first['id'].toString();
      }
    }
    final raw = await call('extractStreamUrl', [
      ...args,
      settings,
      apiKey,
    ], cancellationToken: cancellationToken);
    return parseStreams(raw);
  }
}

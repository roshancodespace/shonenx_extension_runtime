import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../../core/cancellation.dart';
import '../../core/engine_context.dart';
import '../../core/engine_contract.dart';
import '../../core/errors.dart';
import '../../models/extension_source.dart';
import '../../models/media_models.dart';
import '../../models/media_type.dart';
import '../../runtime/contracts/runtime_provider.dart';
import '../../services/download_service.dart';
import '../../services/repository_store.dart';
import '../../services/tachiyomi_model_mapper.dart';

/// Extension engine for **Kotatsu** manga parser bundles (`plugin.jar`).
class KotatsuEngine extends ExtensionEngine {
  static const String engineId = 'kotatsu';

  EngineContext? _context;
  RepositoryStore? _repoStore;
  Directory? _extDir;

  @override
  String get id => engineId;

  @override
  String get displayName => 'Kotatsu';

  @override
  String? get iconUrl =>
      'https://raw.githubusercontent.com/KotatsuApp/Kotatsu/devel/metadata/en-US/icon.png';

  @override
  Set<MediaType> get supportedMediaTypes => const {MediaType.manga};

  @override
  Set<HostPlatform> get supportedPlatforms => const {
        HostPlatform.android,
        HostPlatform.windows,
        HostPlatform.linux,
        HostPlatform.macos,
      };

  @override
  String? get requiredRuntimeId => 'jvm';

  EngineContext get _ctx {
    final c = _context;
    if (c == null) {
      throw const FrameworkLifecycleException('KotatsuEngine is not initialized');
    }
    return c;
  }

  @override
  Future<void> initialize(EngineContext context) async {
    _context = context;
    _repoStore = RepositoryStore(context.storage, id);
    _extDir = await context.directoryForEngine(id);
  }

  @override
  Future<List<ExtensionRepository>> getRepositories() =>
      _repoStore!.loadRepositories();

  bool _isJsonRepoUrl(String url) {
    final lower = url.toLowerCase();
    return lower.endsWith('.json') || lower.contains('.json?');
  }

  @override
  Future<ExtensionRepository> addRepository(
    String url, {
    String? name,
    Set<MediaType>? mediaTypes,
  }) async {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || !uri.hasScheme) {
      throw ExtensionInstallException('Invalid Kotatsu repository URL: $url');
    }

    final isJsonRepo = _isJsonRepoUrl(uri.toString());
    if (isJsonRepo) {
      final res = await _ctx.httpClient
          .get(uri)
          .timeout(const Duration(seconds: 20));
      if (res.statusCode != 200) {
        throw HttpException('HTTP ${res.statusCode}', uri: uri);
      }
      final decoded = jsonDecode(res.body);
      if (decoded is! List && (decoded is! Map || decoded['sites'] is! List)) {
        throw ExtensionInstallException(
          'Invalid Kotatsu JSON repository format at $url',
        );
      }
    } else {
      final jarFile = File(p.join(_extDir!.path, 'plugin.jar'));
      final downloader = DownloadService(_ctx.httpClient);
      await downloader.downloadFile(uri.toString(), jarFile.path);
      final cacheFile = File(p.join(_extDir!.path, 'kotatsu_extensions_cache.json'));
      if (await cacheFile.exists()) {
        await cacheFile.delete();
      }
    }

    final repo = ExtensionRepository(
      engineId: id,
      url: uri.toString(),
      name: name ?? 'Kotatsu Parsers',
      mediaTypes: const {MediaType.manga},
    );
    final repos = await getRepositories();
    if (!repos.contains(repo)) {
      await _repoStore!.saveRepositories([...repos, repo]);
    }
    await _repoStore!.clearCachedCatalog();
    return repo;
  }

  @override
  Future<void> removeRepository(String url) async {
    final repos = await getRepositories();
    final updated = repos.where((r) => r.url != url).toList();
    await _repoStore!.saveRepositories(updated);
    await _repoStore!.clearCachedCatalog();

    final hasRemainingJarRepo = updated.any((r) => !_isJsonRepoUrl(r.url));
    if (!_isJsonRepoUrl(url) && !hasRemainingJarRepo) {
      final jarFile = File(p.join(_extDir!.path, 'plugin.jar'));
      if (await jarFile.exists()) {
        await jarFile.delete();
      }
    }
  }

  @override
  Future<List<ExtensionSource>> fetchAvailable({
    MediaType? mediaType,
    bool forceRefresh = false,
  }) async {
    if (mediaType != null && mediaType != MediaType.manga) return const [];
    if (!forceRefresh) {
      final cached = await _repoStore!.loadCachedCatalog();
      if (cached.isNotEmpty) return cached;
    }

    final repos = await getRepositories();
    final all = <ExtensionSource>[];

    final jarFile = File(p.join(_extDir!.path, 'plugin.jar'));
    if (await jarFile.exists()) {
      final transport = await _ctx.runtimes.acquireTransport('jvm');
      final raw = await transport.invoke('kotatsuLoadExtensions', {
        'folderPath': _extDir!.path,
      });
      all.addAll(_parseSources(raw, installed: false));
    }

    for (final repo in repos.where((r) => _isJsonRepoUrl(r.url))) {
      try {
        all.addAll(await _fetchJsonSites(repo.url));
      } catch (e) {
        _ctx.logger.warning(id, 'Failed to fetch Kotatsu repo ${repo.url}: $e');
      }
    }

    if (repos.isEmpty && !await jarFile.exists()) {
      await _repoStore!.clearCachedCatalog();
      return const [];
    }

    await _repoStore!.saveCachedCatalog(all);
    return all;
  }

  Future<List<ExtensionSource>> _fetchJsonSites(String repoUrl) async {
    final res = await _ctx.httpClient
        .get(Uri.parse(repoUrl))
        .timeout(const Duration(seconds: 20));
    if (res.statusCode != 200) {
      throw HttpException('HTTP ${res.statusCode}', uri: Uri.parse(repoUrl));
    }
    final decoded = jsonDecode(res.body);
    final rawSites = switch (decoded) {
      final List<dynamic> list => list,
      final Map<dynamic, dynamic> map when map['sites'] is List<dynamic> =>
        map['sites'] as List<dynamic>,
      _ => const <dynamic>[],
    };

    final sources = <ExtensionSource>[];
    for (final item in rawSites.whereType<Map<dynamic, dynamic>>()) {
      final map = Map<String, dynamic>.from(item);
      if (map['isBroken'] == true) continue;

      final contentType = (map['contentType'] ?? 'MANGA').toString().toUpperCase();
      if (contentType.contains('VIDEO')) continue;

      final name = map['name']?.toString().trim() ?? '';
      if (name.isEmpty) continue;
      final lang = map['lang']?.toString().trim();
      final siteUrl = map['url']?.toString().trim();
      final slug = name.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '').toLowerCase();
      final sourceId = 'kotatsu_${slug.isEmpty ? name.hashCode : slug}';

      sources.add(
        ExtensionSource(
          id: sourceId,
          engineId: id,
          name: name,
          mediaType: MediaType.manga,
          lang: (lang == null || lang.isEmpty) ? 'all' : lang,
          version: '1.0.0',
          baseUrl: siteUrl,
          iconUrl: map['icon']?.toString(),
          repoUrl: repoUrl,
          isNsfw: contentType.contains('HENTAI'),
          isInstalled: false,
          metadata: {
            'contentType': contentType,
            'sourceKind': 'json_site',
          },
        ),
      );
    }
    return sources;
  }

  @override
  Future<List<ExtensionSource>> fetchInstalled({MediaType? mediaType}) async {
    if (mediaType != null && mediaType != MediaType.manga) return const [];
    final jarFile = File(p.join(_extDir!.path, 'plugin.jar'));
    if (!await jarFile.exists()) {
      return const [];
    }
    final savedInstalled = await _repoStore!.loadCachedCatalog('installed');
    if (savedInstalled.isEmpty) {
      return const [];
    }
    final transport = await _ctx.runtimes.acquireTransport('jvm');
    await transport.invoke('kotatsuLoadExtensions', {
      'folderPath': _extDir!.path,
    });
    return savedInstalled.map((s) => s.copyWith(isInstalled: true)).toList();
  }

  List<ExtensionSource> _parseSources(dynamic raw, {required bool installed}) {
    final list = TachiyomiModelMapper.decodeList(raw);
    return list.whereType<Map<dynamic, dynamic>>().map((item) {
      final map = Map<String, dynamic>.from(item);
      return ExtensionSource(
        id: map['id']?.toString() ?? '',
        engineId: id,
        name: map['name']?.toString() ?? '',
        mediaType: MediaType.manga,
        lang: map['lang']?.toString() ?? 'all',
        version: map['version']?.toString() ?? '1.0.0',
        baseUrl: map['baseUrl']?.toString(),
        iconUrl: map['iconUrl']?.toString(),
        isNsfw: map['isNsfw'] as bool? ?? false,
        isInstalled: installed,
        supportsPopular: map['supportsPopular'] as bool? ?? true,
        supportsLatest: map['supportsLatest'] as bool? ?? true,
        metadata: {
          if (map['pkgName'] != null && map['pkgName'] != 'kotatsu.plugin')
            'pkgName': map['pkgName'],
          if (map['jarName'] != null) 'jarName': map['jarName'],
        },
      );
    }).toList();
  }

  @override
  Future<void> install(
    ExtensionSource source, {
    void Function(double progress)? onProgress,
  }) async {
    final jarFile = File(p.join(_extDir!.path, 'plugin.jar'));
    if (!await jarFile.exists()) {
      final repos = await getRepositories();
      final jarRepo = repos.where((r) => !_isJsonRepoUrl(r.url)).firstOrNull;
      if (jarRepo != null) {
        final downloader = DownloadService(_ctx.httpClient);
        await downloader.downloadFile(jarRepo.url, jarFile.path);
      }
    }
    if (!await jarFile.exists()) {
      throw const ExtensionInstallException(
        'Kotatsu parser bundle (plugin.jar) is missing. Add a Kotatsu plugin.jar repository first.',
      );
    }
    final existing = await _repoStore!.loadCachedCatalog('installed');
    final updated = [
      ...existing.where((s) => s.id != source.id),
      source.copyWith(isInstalled: true),
    ];
    await _repoStore!.saveCachedCatalog(updated, 'installed');
    onProgress?.call(1.0);
  }

  @override
  Future<void> uninstall(ExtensionSource source) async {
    final existing = await _repoStore!.loadCachedCatalog('installed');
    await _repoStore!.saveCachedCatalog(
      existing.where((s) => s.id != source.id).toList(),
      'installed',
    );
  }

  @override
  Future<int> uninstallAll() async {
    final store = _repoStore;
    if (store == null) return 0;
    final removed = (await store.loadCachedCatalog('installed')).length;
    await store.clearCachedCatalog('installed');
    await store.clearCachedCatalog();

    final dir = _extDir;
    if (dir != null) {
      for (final name in const ['plugin.jar', 'kotatsu_extensions_cache.json']) {
        final file = File(p.join(dir.path, name));
        if (await file.exists()) {
          try {
            await file.delete();
          } on FileSystemException {
            // Keep cleaning the remaining artifacts.
          }
        }
      }
    }
    return removed;
  }

  @override
  ExtensionSession openSession(ExtensionSource source) =>
      KotatsuSession(source: source, context: _ctx);

  @override
  Future<void> dispose() async {}
}

/// Execution session for a Kotatsu manga parser source.
class KotatsuSession extends ExtensionSession {
  @override
  final ExtensionSource source;
  final EngineContext _context;

  KotatsuSession({
    required this.source,
    required EngineContext context,
  }) : _context = context;

  Future<RuntimeTransport> get _transport => _context.runtimes.acquireTransport('jvm');

  @override
  Future<MediaPage> getPopular(
    int page, {
    CancellationToken? cancellationToken,
  }) async {
    final transport = await _transport;
    final res = await transport.invoke(
      'kotatsuGetPopular',
      {'sourceId': source.id, 'page': page},
      cancellationToken: cancellationToken,
    );
    return TachiyomiModelMapper.parseMediaPage(res);
  }

  @override
  Future<MediaPage> getLatest(
    int page, {
    CancellationToken? cancellationToken,
  }) async {
    final transport = await _transport;
    final res = await transport.invoke(
      'kotatsuGetLatestUpdates',
      {'sourceId': source.id, 'page': page},
      cancellationToken: cancellationToken,
    );
    return TachiyomiModelMapper.parseMediaPage(res);
  }

  @override
  Future<MediaPage> search(
    String query,
    int page, {
    List<dynamic> filters = const [],
    CancellationToken? cancellationToken,
  }) async {
    final transport = await _transport;
    final res = await transport.invoke(
      'kotatsuSearch',
      {'sourceId': source.id, 'query': query, 'page': page},
      cancellationToken: cancellationToken,
    );
    return TachiyomiModelMapper.parseMediaPage(res);
  }

  @override
  Future<MediaDetail> getDetail(
    MediaItem item, {
    CancellationToken? cancellationToken,
  }) async {
    final transport = await _transport;
    final res = await transport.invoke(
      'kotatsuGetDetail',
      {
        'sourceId': source.id,
        'url': item.url,
        'title': item.title,
        'cover': item.coverUrl,
      },
      cancellationToken: cancellationToken,
    );
    final detail = TachiyomiModelMapper.parseMediaDetail(res);
    return MediaDetail(
      item: detail.item,
      episodes: detail.episodes.reversed.toList(),
    );
  }

  @override
  Future<List<PageImage>> getPageList(
    MediaEpisode episode, {
    CancellationToken? cancellationToken,
  }) async {
    final transport = await _transport;
    final res = await transport.invoke(
      'kotatsuGetPageList',
      {'sourceId': source.id, 'url': episode.url, 'name': episode.name},
      cancellationToken: cancellationToken,
    );
    return TachiyomiModelMapper.parsePageList(res);
  }

  @override
  Future<Uint8List?> getImageBytes(String url) async {
    if (url.isEmpty) return null;
    final transport = await _transport;
    final res = await transport.invoke(
      'kotatsuGetImageBytes',
      {'sourceId': source.id, 'url': url},
    );
    if (res is Uint8List) return res;
    if (res is List) return Uint8List.fromList(res.cast<int>());
    return null;
  }
}

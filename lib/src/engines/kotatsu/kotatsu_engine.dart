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
import '../shared/jvm_session_helper.dart';

/// Extension engine for **Kotatsu** manga parser bundles (`plugin.jar`).
class KotatsuEngine extends ExtensionEngine {
  static const String engineId = 'kotatsu';

  EngineContext? _context;
  RepositoryStore? _repoStore;
  Directory? _extDir;
  final JvmEngineLoadGuard _loadGuard = JvmEngineLoadGuard(
    engineSubdir: engineId,
    loadMethod: 'kotatsuLoadExtensions',
  );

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

  Future<bool> _isValidZipFile(File file) async {
    if (!await file.exists()) return false;
    final len = await file.length();
    if (len < 4) return false;
    final raf = await file.open();
    try {
      final header = await raf.read(4);
      return header.length >= 2 && header[0] == 0x50 && header[1] == 0x4B;
    } finally {
      await raf.close();
    }
  }

  Future<void> _deleteBundleFiles({bool keepPluginJar = false}) async {
    final dir = _extDir;
    if (dir == null) return;
    final names = [
      if (!keepPluginJar) 'plugin.jar',
      'plugin_jvm.jar',
      'kotatsu_extensions_cache.json',
    ];
    for (final name in names) {
      final file = File(p.join(dir.path, name));
      if (await file.exists()) {
        try {
          await file.delete();
        } on FileSystemException {
          // Best-effort cleanup.
        }
      }
    }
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
    List<ExtensionSource>? jarSources;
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
      final pendingFile = File(p.join(_extDir!.path, 'plugin.jar.pending'));
      final backupFile = File(p.join(_extDir!.path, 'plugin.jar.bak'));
      final downloader = DownloadService(_ctx.httpClient);

      await downloader.downloadFile(uri.toString(), pendingFile.path);
      if (!await _isValidZipFile(pendingFile)) {
        if (await pendingFile.exists()) await pendingFile.delete();
        throw ExtensionInstallException(
          'Downloaded Kotatsu repository file from $url is not a valid JAR/ZIP archive.',
        );
      }

      final hadPrevious = await jarFile.exists();
      if (hadPrevious) {
        if (await backupFile.exists()) await backupFile.delete();
        await jarFile.rename(backupFile.path);
      }
      await pendingFile.rename(jarFile.path);
      await _deleteBundleFiles(keepPluginJar: true);

      try {
        final transport = await _ctx.runtimes.acquireTransport('jvm');
        final raw = await transport.invoke('kotatsuLoadExtensions', {
          'folderPath': _extDir!.path,
        });
        jarSources = _parseSources(raw, installed: false, repoUrl: uri.toString());
        if (jarSources.isEmpty) {
          throw ExtensionInstallException(
            'Kotatsu repository JAR at $url was downloaded, but no parsers were discovered inside it.',
          );
        }
        if (await backupFile.exists()) await backupFile.delete();
      } catch (e) {
        await _deleteBundleFiles();
        if (hadPrevious && await backupFile.exists()) {
          await backupFile.rename(jarFile.path);
        }
        if (e is ExtensionException) rethrow;
        throw ExtensionInstallException(
          'Failed to initialize Kotatsu repository JAR from $url: $e',
          cause: e,
        );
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
    if (jarSources != null && repos.every((r) => !_isJsonRepoUrl(r.url))) {
      await _repoStore!.saveCachedCatalog(jarSources);
    } else {
      await _repoStore!.clearCachedCatalog();
    }
    return repo;
  }

  @override
  Future<List<ExtensionSource>> getRepositoryDependents(String url) async {
    final installed = await _repoStore!.loadCachedCatalog('installed');
    if (installed.isEmpty) return const [];
    final repos = await getRepositories();

    if (_isJsonRepoUrl(url)) {
      return installed.where((s) => s.repoUrl == url).toList();
    }

    final hasRemainingJarRepo =
        repos.any((r) => r.url != url && !_isJsonRepoUrl(r.url));
    if (hasRemainingJarRepo) return const [];

    return installed
        .where((s) => s.metadata['sourceKind'] != 'json_site')
        .toList();
  }

  @override
  Future<void> removeRepository(String url, {bool force = false}) async {
    final dependents = await getRepositoryDependents(url);
    if (dependents.isNotEmpty && !force) {
      final preview = dependents.take(5).map((e) => e.name).join(', ');
      final suffix =
          dependents.length > 5 ? ', and ${dependents.length - 5} more' : '';
      throw RepositoryInUseException(
        engineId: id,
        repositoryUrl: url,
        dependentExtensions: dependents,
        message:
            'Cannot remove Kotatsu repository because ${dependents.length} installed extension(s) depend on its JAR bundle ($preview$suffix).',
      );
    }

    if (dependents.isNotEmpty && force) {
      final dependentIds = dependents.map((e) => e.id).toSet();
      final installed = await _repoStore!.loadCachedCatalog('installed');
      await _repoStore!.saveCachedCatalog(
        installed.where((s) => !dependentIds.contains(s.id)).toList(),
        'installed',
      );
    }

    final repos = await getRepositories();
    final updated = repos.where((r) => r.url != url).toList();
    await _repoStore!.saveRepositories(updated);
    await _repoStore!.clearCachedCatalog();

    final hasRemainingJarRepo = updated.any((r) => !_isJsonRepoUrl(r.url));
    if (!_isJsonRepoUrl(url) && !hasRemainingJarRepo) {
      await _deleteBundleFiles();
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
    final jarRepoUrl = repos.where((r) => !_isJsonRepoUrl(r.url)).firstOrNull?.url;
    if (await jarFile.exists()) {
      final transport = await _ctx.runtimes.acquireTransport('jvm');
      final raw = await transport.invoke('kotatsuLoadExtensions', {
        'folderPath': _extDir!.path,
      });
      all.addAll(_parseSources(raw, installed: false, repoUrl: jarRepoUrl));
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
    _loadGuard.markLoaded(transport);
    return savedInstalled.map((s) => s.copyWith(isInstalled: true)).toList();
  }

  List<ExtensionSource> _parseSources(
    dynamic raw, {
    required bool installed,
    String? repoUrl,
  }) {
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
        repoUrl: repoUrl,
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
      await _deleteBundleFiles();
    }
    return removed;
  }

  @override
  ExtensionSession openSession(ExtensionSource source) =>
      KotatsuSession(source: source, context: _ctx, loadGuard: _loadGuard);

  @override
  Future<void> dispose() async {}
}

/// Execution session for a Kotatsu manga parser source.
class KotatsuSession extends ExtensionSession {
  @override
  final ExtensionSource source;
  final EngineContext _context;
  final JvmEngineLoadGuard _loadGuard;

  KotatsuSession({
    required this.source,
    required EngineContext context,
    JvmEngineLoadGuard? loadGuard,
  })  : _context = context,
        _loadGuard = loadGuard ??
            JvmEngineLoadGuard(
              engineSubdir: KotatsuEngine.engineId,
              loadMethod: 'kotatsuLoadExtensions',
            );

  Future<RuntimeTransport> get _transport => _context.runtimes.acquireTransport('jvm');

  Future<dynamic> _invoke(
    String method,
    Map<String, dynamic> arguments, {
    CancellationToken? cancellationToken,
  }) async {
    final transport = await _transport;
    return _loadGuard.invokeWithReload(
      transport,
      _context.extensionsDirectory.path,
      method,
      arguments,
      cancellationToken: cancellationToken,
    );
  }

  @override
  Future<MediaPage> getPopular(
    int page, {
    CancellationToken? cancellationToken,
  }) async {
    final res = await _invoke(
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
    final res = await _invoke(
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
    final res = await _invoke(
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
    final res = await _invoke(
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
    final res = await _invoke(
      'kotatsuGetPageList',
      {'sourceId': source.id, 'url': episode.url, 'name': episode.name},
      cancellationToken: cancellationToken,
    );
    return TachiyomiModelMapper.parsePageList(res);
  }

  @override
  Future<Uint8List?> getImageBytes(String url) async {
    if (url.isEmpty) return null;
    final res = await _invoke(
      'kotatsuGetImageBytes',
      {'sourceId': source.id, 'url': url},
    );
    if (res is Uint8List) return res;
    if (res is List) return Uint8List.fromList(res.cast<int>());
    return null;
  }
}

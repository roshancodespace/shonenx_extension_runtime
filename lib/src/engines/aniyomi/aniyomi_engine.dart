import 'dart:async';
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
import '../../runtime/java/desktop_package_cleanup.dart';
import '../../services/download_service.dart';
import '../../services/repository_store.dart';
import '../../services/tachiyomi_model_mapper.dart';
import '../../services/tachiyomi_repo_parser.dart';
import '../../services/version_comparator.dart';
import '../shared/jvm_session_helper.dart';

/// Extension engine for **Aniyomi**, **Mihon**, and **Tachiyomi** anime and manga `.apk` extensions.
class AniyomiEngine extends ExtensionEngine {
  static const String engineId = 'aniyomi';

  EngineContext? _context;
  RepositoryStore? _repoStore;
  Directory? _extDir;
  final JvmEngineLoadGuard _loadGuard = JvmEngineLoadGuard(
    engineSubdir: engineId,
    loadMethod: 'loadExtensions',
    buildLoadArgs: (folderPath) => {'folderPath': folderPath, 'engine': engineId},
  );

  @override
  String get id => engineId;

  @override
  String get displayName => 'Aniyomi';

  @override
  String? get iconUrl => 'https://aniyomi.org/img/logo-128px.png';

  @override
  Set<MediaType> get supportedMediaTypes => const {
        MediaType.anime,
        MediaType.manga,
      };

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
      throw const FrameworkLifecycleException('AniyomiEngine is not initialized');
    }
    return c;
  }

  @override
  Future<void> initialize(EngineContext context) async {
    _context = context;
    _repoStore = RepositoryStore(context.storage, id);
    _extDir = await context.directoryForEngine(id);
    await _migrateLegacyMihonData(context);
  }

  Future<void> _migrateLegacyMihonData(EngineContext context) async {
    final legacyRepoStore = RepositoryStore(context.storage, 'mihon');
    final legacyRepos = await legacyRepoStore.loadRepositories();
    if (legacyRepos.isNotEmpty) {
      final currentRepos = await _repoStore!.loadRepositories();
      final merged = <ExtensionRepository>[
        ...currentRepos,
        for (final r in legacyRepos)
          ExtensionRepository(
            engineId: id,
            url: r.url,
            name: r.name,
            mediaTypes: r.mediaTypes.isEmpty
                ? const {MediaType.manga}
                : r.mediaTypes,
          ),
      ];
      await _repoStore!.saveRepositories(merged);
      await _repoStore!.clearCachedCatalog();
      await context.storage.remove('repos_mihon');
      await legacyRepoStore.clearCachedCatalog();
    }

    final legacyDir = Directory(p.join(context.extensionsDirectory.path, 'mihon'));
    if (await legacyDir.exists()) {
      await for (final entity in legacyDir.list()) {
        if (entity is! File) continue;
        final dest = File(p.join(_extDir!.path, p.basename(entity.path)));
        if (!await dest.exists()) {
          try {
            await entity.rename(dest.path);
          } on FileSystemException {
            await entity.copy(dest.path);
            await entity.delete();
          }
        } else {
          await entity.delete();
        }
      }
      try {
        if (await legacyDir.list().isEmpty) {
          await legacyDir.delete();
        }
      } catch (_) {}
    }
  }

  @override
  Future<List<ExtensionRepository>> getRepositories() =>
      _repoStore!.loadRepositories();

  @override
  Future<ExtensionRepository> addRepository(
    String url, {
    String? name,
    Set<MediaType>? mediaTypes,
  }) async {
    final normalized = TachiyomiRepoParser.normalizeIndexUrl(url);
    final repos = await getRepositories();
    final repo = ExtensionRepository(
      engineId: id,
      url: normalized,
      name: name,
      mediaTypes: mediaTypes ?? supportedMediaTypes,
    );
    if (!repos.contains(repo)) {
      await _repoStore!.saveRepositories([...repos, repo]);
    }
    await _repoStore!.clearCachedCatalog();
    return repo;
  }

  @override
  Future<void> removeRepository(String url, {bool force = false}) async {
    final normalized = TachiyomiRepoParser.normalizeIndexUrl(url);
    final repos = await getRepositories();
    final updated = repos.where((r) => r.url != normalized && r.url != url).toList();
    await _repoStore!.saveRepositories(updated);
    await _repoStore!.clearCachedCatalog();
  }

  @override
  Future<List<ExtensionSource>> fetchAvailable({
    MediaType? mediaType,
    bool forceRefresh = false,
  }) async {
    if (!forceRefresh) {
      final cached = await _repoStore!.loadCachedCatalog();
      if (cached.isNotEmpty) {
        return _filterByMediaType(cached, mediaType);
      }
    }

    final repos = await getRepositories();
    if (repos.isEmpty) {
      await _repoStore!.clearCachedCatalog();
      return const [];
    }

    final parser = TachiyomiRepoParser(_ctx.httpClient);
    final all = <ExtensionSource>[];
    Object? lastError;
    var succeeded = 0;

    for (final repo in repos) {
      try {
        final entries = await parser.fetchEntries(
          repo.url,
          prefixes: const {
            'Aniyomi: ': MediaType.anime,
            'Tachiyomi: ': MediaType.manga,
          },
          defaultMediaType:
              repo.mediaTypes.length == 1 ? repo.mediaTypes.first : MediaType.anime,
        );
        for (final entry in entries) {
          all.add(entry.toExtensionSource(engineId: id));
        }
        succeeded++;
      } catch (e) {
        lastError = e;
        _ctx.logger.warning(id, 'Failed to fetch repo ${repo.url}: $e');
      }
    }

    if (succeeded == 0 && lastError != null) {
      throw lastError;
    }

    await _repoStore!.saveCachedCatalog(all);
    return _filterByMediaType(all, mediaType);
  }

  @override
  Future<List<ExtensionSource>> fetchInstalled({MediaType? mediaType}) async {
    final transport = await _ctx.runtimes.acquireTransport('jvm');
    final raw = await transport.invoke('loadExtensions', {
      'folderPath': _extDir!.path,
      'engine': id,
    });
    _loadGuard.markLoaded(transport);
    await cleanupConvertedDesktopPackages(_extDir, sourceExtension: 'apk');

    final available = await _repoStore!.loadCachedCatalog();
    final availableByPkg = <String, ExtensionSource>{
      for (final s in available)
        if (s.metadata['pkgName'] is String) s.metadata['pkgName'] as String: s,
    };

    final list = TachiyomiModelMapper.decodeList(raw);
    final installed = <ExtensionSource>[];

    for (final item in list) {
      if (item is! Map) continue;
      final map = Map<String, dynamic>.from(item);
      final type = map['type'] == 'anime' ? MediaType.anime : MediaType.manga;
      final pkg = map['pkgName']?.toString() ?? '';
      final version = map['version']?.toString() ?? '0.0.1';
      final avail = availableByPkg[pkg];
      final hasUpdate =
          avail != null && isNewerVersion(avail.version, version);

      final rawIcon = map['iconUrl']?.toString().trim();
      final iconUrl = (rawIcon != null && rawIcon.isNotEmpty)
          ? rawIcon
          : avail?.iconUrl;

      installed.add(
        ExtensionSource(
          id: map['id']?.toString() ?? '',
          engineId: id,
          name: map['name']?.toString() ?? '',
          mediaType: type,
          lang: map['lang']?.toString() ?? 'all',
          version: version,
          latestVersion: avail?.version,
          baseUrl: map['baseUrl']?.toString(),
          iconUrl: iconUrl,
          repoUrl: avail?.repoUrl,
          isNsfw: map['isNsfw'] as bool? ?? false,
          isInstalled: true,
          hasUpdate: hasUpdate,
          supportsPopular: map['supportsPopular'] as bool? ?? true,
          supportsLatest: map['supportsLatest'] as bool? ?? true,
          metadata: {
            if (pkg.isNotEmpty) 'pkgName': pkg,
            if (map['apkName'] != null) 'apkName': map['apkName'],
          },
        ),
      );
    }

    return _filterByMediaType(installed, mediaType);
  }

  @override
  Future<void> install(
    ExtensionSource source, {
    void Function(double progress)? onProgress,
  }) async {
    final url = source.packageUrl;
    if (url == null || url.isEmpty) {
      throw ExtensionInstallException('No packageUrl provided for ${source.name}');
    }
    final pkg = source.metadata['pkgName']?.toString() ?? source.id;
    final destPath = p.join(_extDir!.path, '$pkg.apk');

    final downloader = DownloadService(_ctx.httpClient);
    await downloader.downloadFile(
      url,
      destPath,
      onProgress: (received, total) {
        if (onProgress != null && total != null && total > 0) {
          onProgress(received / total);
        }
      },
    );
    _loadGuard.invalidate(_ctx.runtimes.find('jvm')?.transport);
  }

  @override
  Future<void> uninstall(ExtensionSource source) async {
    try {
      final runtime = _ctx.runtimes.find('jvm');
      final transport = runtime?.transport;
      if (transport != null && (runtime?.status.isReady ?? false)) {
        await transport.invoke('unloadExtension', {'sourceId': source.id});
      }
    } catch (_) {
      // Best-effort unload; continue deleting package artifacts.
    }
    final apkName = source.metadata['apkName']?.toString();
    final candidates = <String>{
      if (source.metadata['pkgName'] != null &&
          source.metadata['pkgName'].toString().isNotEmpty)
        source.metadata['pkgName'].toString(),
      if (apkName != null && apkName.isNotEmpty) ...[
        apkName,
        p.basenameWithoutExtension(apkName),
      ],
      source.id,
    };
    for (final name in candidates) {
      if (name.endsWith('.apk') || name.endsWith('.jar')) {
        final direct = File(p.join(_extDir!.path, name));
        if (await direct.exists()) {
          await direct.delete();
        }
      }
      for (final ext in const ['apk', 'jar']) {
        final file = File(p.join(_extDir!.path, '$name.$ext'));
        if (await file.exists()) {
          await file.delete();
        }
      }
    }
  }

  @override
  Future<int> uninstallAll() async {
    final dir = _extDir;
    if (dir == null) return 0;
    var removed = 0;
    if (await dir.exists()) {
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is File &&
            (entity.path.endsWith('.apk') || entity.path.endsWith('.jar'))) {
          try {
            await entity.delete();
            removed++;
          } on FileSystemException {
            // Keep cleaning the remaining artifacts.
          }
        }
      }
    }
    await _repoStore?.clearCachedCatalog();
    return removed;
  }

  @override
  ExtensionSession openSession(ExtensionSource source) =>
      AniyomiSession(source: source, context: _ctx, loadGuard: _loadGuard);

  @override
  Future<void> dispose() async {}

  List<ExtensionSource> _filterByMediaType(
    List<ExtensionSource> list,
    MediaType? mediaType,
  ) {
    if (mediaType == null) return list;
    return list.where((s) => s.mediaType == mediaType).toList();
  }
}

/// Execution session for an installed Aniyomi anime or manga source.
class AniyomiSession extends ExtensionSession {
  @override
  final ExtensionSource source;
  final EngineContext _context;
  final JvmEngineLoadGuard _loadGuard;

  AniyomiSession({
    required this.source,
    required EngineContext context,
    JvmEngineLoadGuard? loadGuard,
  })  : _context = context,
        _loadGuard = loadGuard ??
            JvmEngineLoadGuard(
              engineSubdir: AniyomiEngine.engineId,
              loadMethod: 'loadExtensions',
              buildLoadArgs: (folderPath) => {
                'folderPath': folderPath,
                'engine': AniyomiEngine.engineId,
              },
            );

  bool get isAnime => source.mediaType == MediaType.anime;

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
      'getPopular',
      {'sourceId': source.id, 'isAnime': isAnime, 'page': page},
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
      'getLatestUpdates',
      {'sourceId': source.id, 'isAnime': isAnime, 'page': page},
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
      'search',
      {
        'sourceId': source.id,
        'isAnime': isAnime,
        'query': query,
        'page': page,
        'filters': filters,
      },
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
      'getDetail',
      {
        'sourceId': source.id,
        'isAnime': isAnime,
        'media': {
          'title': item.title,
          'url': TachiyomiModelMapper.sanitizeUrl(item.url, baseUrl: source.baseUrl),
          'thumbnail_url': item.coverUrl,
          'description': item.description,
          'author': item.author,
          'artist': item.artist,
          'genre': item.genres,
        },
      },
      cancellationToken: cancellationToken,
    );
    return TachiyomiModelMapper.parseMediaDetail(res);
  }

  @override
  Future<List<PageImage>> getPageList(
    MediaEpisode episode, {
    CancellationToken? cancellationToken,
  }) async {
    if (isAnime) return const [];
    final res = await _invoke(
      'getPageList',
      {
        'sourceId': source.id,
        'isAnime': false,
        'episode': {
          'name': episode.name,
          'url': TachiyomiModelMapper.sanitizeUrl(episode.url, baseUrl: source.baseUrl),
          'date_upload': episode.dateUpload,
          'episode_number': episode.number,
          'scanlator': episode.scanlator,
        },
      },
      cancellationToken: cancellationToken,
    );
    return TachiyomiModelMapper.parsePageList(res);
  }

  @override
  Future<List<VideoStream>> getVideoList(
    MediaEpisode episode, {
    CancellationToken? cancellationToken,
  }) async {
    if (!isAnime) return const [];
    final res = await _invoke(
      'getVideoList',
      {
        'sourceId': source.id,
        'isAnime': true,
        'episode': {
          'name': episode.name,
          'url': TachiyomiModelMapper.sanitizeUrl(episode.url, baseUrl: source.baseUrl),
          'date_upload': episode.dateUpload,
          'description': episode.description,
          'episode_number': episode.number,
          'scanlator': episode.scanlator,
        },
      },
      cancellationToken: cancellationToken,
    );
    return TachiyomiModelMapper.parseVideoList(res);
  }

  @override
  Stream<VideoStream>? getVideoStream(
    MediaEpisode episode, {
    CancellationToken? cancellationToken,
  }) {
    if (!isAnime) return null;
    final controller = StreamController<VideoStream>();
    () async {
      try {
        final transport = await _transport;
        await _loadGuard.ensureLoaded(
          transport,
          _context.extensionsDirectory.path,
        );
        final stream = transport.invokeStream(
          'aniyomiGetVideoListStream',
          {
            'sourceId': source.id,
            'isAnime': true,
            'episode': {
              'name': episode.name,
              'url': TachiyomiModelMapper.sanitizeUrl(episode.url, baseUrl: source.baseUrl),
              'date_upload': episode.dateUpload,
              'description': episode.description,
              'episode_number': episode.number,
              'scanlator': episode.scanlator,
            },
          },
          cancellationToken: cancellationToken,
        );
        await for (final event in stream) {
          if (event is Map) {
            final video = TachiyomiModelMapper.parseVideoStream(
              Map<String, dynamic>.from(event),
            );
            if (video.url.isNotEmpty) controller.add(video);
          }
        }
      } catch (e, st) {
        if (!controller.isClosed) controller.addError(e, st);
      } finally {
        if (!controller.isClosed) await controller.close();
      }
    }();
    return controller.stream;
  }

  @override
  Future<List<dynamic>> getFilterList() async {
    final res = await _invoke(
      'getFilterList',
      {'sourceId': source.id, 'isAnime': isAnime},
    );
    return TachiyomiModelMapper.decodeList(res);
  }

  @override
  Future<List<SourcePreference>> getPreferences() async {
    final res = await _invoke(
      'getPreference',
      {'sourceId': source.id, 'isAnime': isAnime},
    );
    return TachiyomiModelMapper.parsePreferences(res);
  }

  @override
  Future<bool> setPreference(SourcePreference preference, dynamic value) async {
    final res = await _invoke(
      'setPreference',
      {
        'sourceId': source.id,
        'isAnime': isAnime,
        'key': preference.key,
        'value': value,
      },
    );
    return res == true;
  }

  @override
  Future<Uint8List?> getImageBytes(String url) async {
    if (isAnime || url.isEmpty) return null;
    final res = await _invoke(
      'getImageBytes',
      {'sourceId': source.id, 'isAnime': false, 'url': url},
    );
    if (res is Uint8List) return res;
    if (res is List) return Uint8List.fromList(res.cast<int>());
    return null;
  }
}

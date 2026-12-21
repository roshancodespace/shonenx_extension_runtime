import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/cancellation.dart';
import '../../core/engine_context.dart';
import '../../core/engine_contract.dart';
import '../../core/errors.dart';
import '../../models/extension_source.dart';
import '../../models/media_models.dart';
import '../../models/media_type.dart';
import '../../runtime/contracts/runtime_provider.dart';
import '../../services/repository_store.dart';
import '../../services/version_comparator.dart';

/// Extension engine for **Sora** JavaScript modules (`scriptUrl` / `.js`).
///
/// Executes via [QuickJsRuntimeProvider] on all platforms including iOS.
class SoraEngine extends ExtensionEngine {
  static const String engineId = 'sora';

  EngineContext? _context;
  RepositoryStore? _repoStore;
  Directory? _extDir;

  @override
  String get id => engineId;

  @override
  String get displayName => 'Sora';

  @override
  String? get iconUrl => 'https://static.everythingmoe.com/icons/sora.png';

  @override
  Set<MediaType> get supportedMediaTypes => const {
        MediaType.anime,
        MediaType.manga,
        MediaType.novel,
        MediaType.video,
      };

  @override
  Set<HostPlatform> get supportedPlatforms => HostPlatform.values.toSet();

  @override
  String? get requiredRuntimeId => 'quickjs';

  EngineContext get _ctx {
    final c = _context;
    if (c == null) {
      throw const FrameworkLifecycleException('SoraEngine is not initialized');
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

  @override
  Future<ExtensionRepository> addRepository(
    String url, {
    String? name,
    Set<MediaType>? mediaTypes,
  }) async {
    final trimmed = url.trim();
    final repos = await getRepositories();
    final repo = ExtensionRepository(
      engineId: id,
      url: trimmed,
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
    final repos = await getRepositories();
    await _repoStore!.saveRepositories(
      repos.where((r) => r.url != url).toList(),
    );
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

    final all = <ExtensionSource>[];
    for (final repo in repos) {
      try {
        final res = await _ctx.httpClient
            .get(Uri.parse(repo.url))
            .timeout(const Duration(seconds: 20));
        if (res.statusCode != 200) continue;
        all.addAll(parseRepositoryJson(res.body, repo.url));
      } catch (e) {
        _ctx.logger.warning(id, 'Failed to fetch Sora repo ${repo.url}: $e');
      }
    }

    await _repoStore!.saveCachedCatalog(all);
    return _filterByMediaType(all, mediaType);
  }

  /// Parses Sora JSON repository payloads (list, single object, or map of modules).
  static List<ExtensionSource> parseRepositoryJson(String body, String repoUrl) {
    final decoded = jsonDecode(body);
    final Iterable<Map<dynamic, dynamic>> items;
    if (decoded is List) {
      items = decoded.whereType<Map<dynamic, dynamic>>();
    } else if (decoded is Map<dynamic, dynamic>) {
      if (decoded.containsKey('sourceName')) {
        items = [decoded];
      } else {
        items = decoded.values.whereType<Map<dynamic, dynamic>>();
      }
    } else {
      return const [];
    }

    return items.map((raw) {
      final map = Map<String, dynamic>.from(raw);
      final name = map['sourceName']?.toString() ?? 'Unknown';
      final rawType = (map['type'] ?? '').toString().toLowerCase();
      final mediaType = switch (rawType) {
        _ when rawType.contains('manga') => MediaType.manga,
        _ when rawType.contains('novel') => MediaType.novel,
        _
            when rawType.contains('video') ||
                rawType.contains('movie') ||
                rawType.contains('tv') ||
                rawType.contains('series') ||
                rawType.contains('drama') ||
                rawType.contains('show') =>
          MediaType.video,
        _ => MediaType.anime,
      };
      final scriptUrl = (map['scriptUrl'] ?? map['scriptURL'])?.toString();
      return ExtensionSource(
        id: '$name@$repoUrl',
        engineId: engineId,
        name: name,
        mediaType: mediaType,
        lang: map['language']?.toString() ?? 'all',
        version: map['version']?.toString() ?? '1.0.0',
        baseUrl: map['baseUrl']?.toString(),
        iconUrl: (map['iconUrl'] ?? map['iconURL'])?.toString(),
        repoUrl: repoUrl,
        packageUrl: scriptUrl,
        supportsPopular: true,
        supportsLatest: true,
        metadata: {
          if (scriptUrl != null) 'scriptUrl': scriptUrl,
        },
      );
    }).toList();
  }

  String _safeFileName(String id) =>
      id.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');

  @override
  Future<List<ExtensionSource>> fetchInstalled({MediaType? mediaType}) async {
    final installed = await _repoStore!.loadCachedCatalog('installed');
    final available = await _repoStore!.loadCachedCatalog();
    final byId = {for (final source in available) source.id: source};
    return _filterByMediaType(
      installed.map((s) {
        final latest = byId[s.id];
        return s.copyWith(
          isInstalled: true,
          latestVersion: latest?.version,
          hasUpdate: latest != null && isNewerVersion(latest.version, s.version),
        );
      }).toList(),
      mediaType,
    );
  }

  @override
  Future<void> install(
    ExtensionSource source, {
    void Function(double progress)? onProgress,
  }) async {
    final scriptUrl = source.packageUrl ?? source.metadata['scriptUrl']?.toString();
    var code = source.metadata['sourceCode']?.toString() ?? '';

    if (code.isEmpty) {
      if (scriptUrl == null || scriptUrl.isEmpty) {
        throw ExtensionInstallException('No scriptUrl for Sora module ${source.name}');
      }
      final res = await _ctx.httpClient
          .get(Uri.parse(scriptUrl))
          .timeout(const Duration(seconds: 20));
      if (res.statusCode != 200) {
        throw ExtensionInstallException(
          'Failed to download Sora script (${res.statusCode})',
        );
      }
      code = res.body;
    }

    final file = File(p.join(_extDir!.path, '${_safeFileName(source.id)}.js'));
    await file.writeAsString(code);
    onProgress?.call(1.0);

    final installed = await _repoStore!.loadCachedCatalog('installed');
    final updated = [
      ...installed.where((s) => s.id != source.id),
      source.copyWith(
        isInstalled: true,
        metadata: {...source.metadata, 'scriptPath': file.path},
      ),
    ];
    await _repoStore!.saveCachedCatalog(updated, 'installed');
  }

  @override
  Future<void> uninstall(ExtensionSource source) async {
    final file = File(p.join(_extDir!.path, '${_safeFileName(source.id)}.js'));
    if (await file.exists()) {
      await file.delete();
    }
    final installed = await _repoStore!.loadCachedCatalog('installed');
    await _repoStore!.saveCachedCatalog(
      installed.where((s) => s.id != source.id).toList(),
      'installed',
    );
  }

  @override
  Future<int> uninstallAll() async {
    final store = _repoStore;
    if (store == null) return 0;
    var removed = (await store.loadCachedCatalog('installed')).length;
    await store.clearCachedCatalog('installed');
    await store.clearCachedCatalog();

    final dir = _extDir;
    if (dir != null && await dir.exists()) {
      var files = 0;
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is File && entity.path.endsWith('.js')) {
          try {
            await entity.delete();
            files++;
          } on FileSystemException {
            // Keep cleaning the remaining artifacts.
          }
        }
      }
      if (removed == 0) removed = files;
    }
    return removed;
  }

  @override
  ExtensionSession openSession(ExtensionSource source) => SoraSession(
        source: source,
        context: _ctx,
        scriptFile: File(p.join(_extDir!.path, '${_safeFileName(source.id)}.js')),
      );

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

/// Execution session for an installed Sora JS module.
class SoraSession extends ExtensionSession {
  @override
  final ExtensionSource source;
  final EngineContext _context;
  final File _scriptFile;
  bool _moduleLoaded = false;

  SoraSession({
    required this.source,
    required EngineContext context,
    required File scriptFile,
  })  : _context = context,
        _scriptFile = scriptFile;

  String get _moduleName => source.id;

  Future<RuntimeTransport> _ensureLoaded() async {
    final transport = await _context.runtimes.acquireTransport('quickjs');
    if (!_moduleLoaded) {
      var code = source.metadata['sourceCode']?.toString() ?? '';
      if (code.isEmpty && await _scriptFile.exists()) {
        code = await _scriptFile.readAsString();
      }
      if (code.isEmpty) {
        throw RuntimeExecutionException('Sora script not found for ${source.name}');
      }
      await transport.invoke('loadModule', {
        'moduleName': _moduleName,
        'sourceCode': code,
      });
      _moduleLoaded = true;
    }
    return transport;
  }

  Future<dynamic> _call(
    String fn,
    List<dynamic> params, {
    CancellationToken? cancellationToken,
  }) async {
    final transport = await _ensureLoaded();
    return transport.invoke(
      'callMethod',
      {'moduleName': _moduleName, 'fn': fn, 'params': params},
      cancellationToken: cancellationToken,
    );
  }

  @override
  Future<MediaPage> search(
    String query,
    int page, {
    List<dynamic> filters = const [],
    CancellationToken? cancellationToken,
  }) async {
    final raw = await _call(
      'searchResults',
      [query, page, filters],
      cancellationToken: cancellationToken,
    );
    if (raw is! List) return const MediaPage(items: []);
    final items = raw.whereType<Map<dynamic, dynamic>>().map((e) {
      final map = Map<String, dynamic>.from(e);
      return MediaItem(
        title: map['title']?.toString() ?? '',
        url: (map['href'] ?? map['id'] ?? '').toString(),
        coverUrl: (map['image'] ?? map['imageURL'])?.toString(),
      );
    }).toList();
    return MediaPage(items: items);
  }

  @override
  Future<MediaPage> getPopular(
    int page, {
    CancellationToken? cancellationToken,
  }) =>
      search('One Piece', page, cancellationToken: cancellationToken);

  @override
  Future<MediaPage> getLatest(
    int page, {
    CancellationToken? cancellationToken,
  }) =>
      search('One Piece', page, cancellationToken: cancellationToken);

  @override
  Future<MediaDetail> getDetail(
    MediaItem item, {
    CancellationToken? cancellationToken,
  }) async {
    final epMethod =
        source.mediaType == MediaType.manga || source.mediaType == MediaType.novel
            ? 'extractChapters'
            : 'extractEpisodes';
    final rawEps = await _call(
      epMethod,
      [item.url],
      cancellationToken: cancellationToken,
    );
    final episodes = _parseEpisodes(rawEps);

    var updatedItem = item;
    try {
      final rawDetails = await _call(
        'extractDetails',
        [item.url],
        cancellationToken: cancellationToken,
      );
      Map<String, dynamic>? detailMap;
      if (rawDetails is List && rawDetails.isNotEmpty && rawDetails.first is Map) {
        detailMap = Map<String, dynamic>.from(rawDetails.first as Map);
      } else if (rawDetails is Map) {
        detailMap = Map<String, dynamic>.from(rawDetails);
      }
      if (detailMap != null) {
        updatedItem = MediaItem(
          url: item.url,
          title: item.title,
          coverUrl: item.coverUrl,
          description: detailMap['description']?.toString() ?? item.description,
          author: detailMap['author']?.toString() ?? item.author,
          artist: detailMap['artist']?.toString() ?? item.artist,
        );
      }
    } catch (_) {}

    return MediaDetail(item: updatedItem, episodes: episodes);
  }

  List<MediaEpisode> _parseEpisodes(dynamic raw) {
    if (raw is! List) return const [];
    return raw.whereType<Map<dynamic, dynamic>>().map((e) {
      final map = Map<String, dynamic>.from(e);
      final numRaw = map['number'] ?? map['chapter'];
      return MediaEpisode(
        url: (map['href'] ?? map['id'] ?? '').toString(),
        name: map['title']?.toString() ?? 'Episode ${numRaw ?? ''}',
        number: numRaw is num
            ? numRaw.toDouble()
            : (numRaw != null ? double.tryParse('$numRaw') : null),
      );
    }).toList();
  }

  @override
  Future<List<PageImage>> getPageList(
    MediaEpisode episode, {
    CancellationToken? cancellationToken,
  }) async {
    final raw = await _call(
      'extractImages',
      [episode.url],
      cancellationToken: cancellationToken,
    );
    if (raw is! List) return const [];
    final pages = <PageImage>[];
    for (var i = 0; i < raw.length; i++) {
      final entry = raw[i];
      if (entry is String && entry.isNotEmpty) {
        pages.add(PageImage(index: i, url: entry, imageUrl: entry));
      }
    }
    return pages;
  }

  @override
  Future<String> getChapterText(
    MediaEpisode episode, {
    CancellationToken? cancellationToken,
  }) async {
    final raw = await _call(
      'extractText',
      [episode.url],
      cancellationToken: cancellationToken,
    );
    if (raw is! String || raw.trim().isEmpty) {
      throw const RuntimeExecutionException('No readable novel chapter text found.');
    }
    return raw;
  }

  @override
  Future<List<VideoStream>> getVideoList(
    MediaEpisode episode, {
    CancellationToken? cancellationToken,
  }) async {
    final raw = await _call(
      'extractStreamUrl',
      [episode.url],
      cancellationToken: cancellationToken,
    );
    if (raw == null) return const [];
    if (raw is String && raw.isNotEmpty) {
      return [VideoStream(url: raw, quality: 'Default')];
    }
    if (raw is Map) {
      final streams = raw['streams'];
      if (streams is List) {
        return streams.whereType<Map<dynamic, dynamic>>().map((s) {
          final map = Map<String, dynamic>.from(s);
          return VideoStream(
            url: (map['streamUrl'] ?? map['url'] ?? '').toString(),
            quality: (map['title'] ?? map['quality'] ?? 'Default').toString(),
          );
        }).where((v) => v.url.isNotEmpty).toList();
      }
      final single = (raw['stream'] ?? raw['url'] ?? '').toString();
      if (single.isNotEmpty) {
        return [VideoStream(url: single, quality: 'Default')];
      }
    }
    return const [];
  }
}

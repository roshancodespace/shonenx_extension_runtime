import 'dart:async';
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
import '../../services/download_service.dart';
import '../../services/repository_store.dart';
import '../../services/tachiyomi_model_mapper.dart';
import '../../services/version_comparator.dart';

/// Extension engine for **CloudStream** video plugins (`.cs3` on Android, `.jar` on Desktop).
class CloudStreamEngine extends ExtensionEngine {
  static const String engineId = 'cloudstream';

  EngineContext? _context;
  RepositoryStore? _repoStore;
  Directory? _extDir;

  @override
  String get id => engineId;

  @override
  String get displayName => 'CloudStream';

  @override
  String? get iconUrl => 'https://static.everythingmoe.com/icons/cloudstream.png';

  @override
  Set<MediaType> get supportedMediaTypes => const {
        MediaType.anime,
        MediaType.video,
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
      throw const FrameworkLifecycleException('CloudStreamEngine is not initialized');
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
    final normalized = url.trim().replaceFirst('cloudstreamrepo://', '');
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
  Future<void> removeRepository(String url) async {
    final normalized = url.trim().replaceFirst('cloudstreamrepo://', '');
    final repos = await getRepositories();
    await _repoStore!.saveRepositories(
      repos.where((r) => r.url != normalized && r.url != url).toList(),
    );
    await _repoStore!.clearCachedCatalog();
  }

  @override
  Future<List<ExtensionSource>> fetchAvailable({
    MediaType? mediaType,
    bool forceRefresh = false,
  }) async {
    if (mediaType != null && !supportedMediaTypes.contains(mediaType)) {
      return const [];
    }
    if (!forceRefresh) {
      final cached = await _repoStore!.loadCachedCatalog();
      if (cached.isNotEmpty) return cached;
    }

    final repos = await getRepositories();
    if (repos.isEmpty) {
      await _repoStore!.clearCachedCatalog();
      return const [];
    }

    final all = <ExtensionSource>[];
    for (final repo in repos) {
      try {
        final sources = await _fetchRepoPlugins(repo.url);
        all.addAll(sources);
      } catch (e) {
        _ctx.logger.warning(id, 'Failed to fetch CloudStream repo ${repo.url}: $e');
      }
    }

    await _repoStore!.saveCachedCatalog(all);
    return all;
  }

  Future<List<ExtensionSource>> _fetchRepoPlugins(String repoUrl) async {
    final res = await _ctx.httpClient
        .get(Uri.parse(repoUrl))
        .timeout(const Duration(seconds: 20));
    if (res.statusCode != 200) {
      throw HttpException('HTTP ${res.statusCode}', uri: Uri.parse(repoUrl));
    }

    final decoded = jsonDecode(res.body);
    if (decoded is List) {
      return _parsePluginList(decoded, repoUrl);
    }
    if (decoded is Map && decoded['pluginLists'] is List) {
      final results = <ExtensionSource>[];
      for (final listUrl in decoded['pluginLists'] as List<dynamic>) {
        if (listUrl is String && listUrl.isNotEmpty) {
          try {
            final subRes = await _ctx.httpClient
                .get(Uri.parse(listUrl))
                .timeout(const Duration(seconds: 20));
            if (subRes.statusCode == 200) {
              final subDecoded = jsonDecode(subRes.body);
              if (subDecoded is List) {
                results.addAll(_parsePluginList(subDecoded, repoUrl));
              }
            }
          } catch (e) {
            _ctx.logger.warning(id, 'Failed pluginList $listUrl: $e');
          }
        }
      }
      return results;
    }
    return const [];
  }

  List<ExtensionSource> _parsePluginList(List<dynamic> list, String repoUrl) {
    return list.whereType<Map<dynamic, dynamic>>().map((raw) {
      final map = Map<String, dynamic>.from(raw);
      final name = map['name']?.toString() ?? '';
      final internalName = map['internalName']?.toString() ?? name;
      final lang = (map['language'] ?? map['lang'] ?? 'all').toString();
      final version = map['version']?.toString() ?? '1.0.0';
      final pluginUrl = (map['url'] ?? map['pluginUrl'] ?? map['plugin'])?.toString();
      return ExtensionSource(
        id: (map['id'] ?? internalName).toString().toLowerCase(),
        engineId: id,
        name: name,
        mediaType: MediaType.anime,
        lang: lang.isEmpty ? 'all' : lang,
        version: version,
        baseUrl: map['baseUrl']?.toString(),
        iconUrl: map['iconUrl']?.toString(),
        repoUrl: repoUrl,
        packageUrl: pluginUrl,
        supportsPopular: true,
        supportsLatest: true,
        metadata: {
          'internalName': internalName,
          if (map['jarUrl'] != null) 'jarUrl': map['jarUrl'],
          'hasSettings': map['hasSettings'] == true,
        },
      );
    }).toList();
  }

  @override
  Future<List<ExtensionSource>> fetchInstalled({MediaType? mediaType}) async {
    if (mediaType != null && !supportedMediaTypes.contains(mediaType)) {
      return const [];
    }
    final transport = await _ctx.runtimes.acquireTransport('jvm');
    final raw = await transport.invoke('csGetInstalledPlugins', {
      'folderPath': _extDir!.path,
    });

    final available = await _repoStore!.loadCachedCatalog();
    final availByInternal = {
      for (final s in available)
        (s.metadata['internalName'] ?? s.name).toString().toLowerCase(): s,
    };

    final list = TachiyomiModelMapper.decodeList(raw);
    return list.whereType<Map<dynamic, dynamic>>().map((item) {
      final map = Map<String, dynamic>.from(item);
      final internalName = (map['internalName'] ?? map['name'] ?? '').toString();
      final avail = availByInternal[internalName.toLowerCase()];
      final version = map['version']?.toString() ?? avail?.version ?? '1.0.0';
      return ExtensionSource(
        id: (map['id'] ?? avail?.id ?? (internalName.isNotEmpty ? internalName : map['apiName']))
            .toString()
            .toLowerCase(),
        engineId: id,
        name: map['name']?.toString() ?? internalName,
        mediaType: MediaType.anime,
        lang: map['language']?.toString() ?? avail?.lang ?? 'all',
        version: version,
        latestVersion: avail?.version,
        baseUrl: map['mainUrl']?.toString() ?? map['baseUrl']?.toString(),
        iconUrl: map['iconUrl']?.toString() ?? avail?.iconUrl,
        repoUrl: avail?.repoUrl,
        isInstalled: true,
        hasUpdate: avail != null && isNewerVersion(avail.version, version),
        metadata: {
          'internalName': internalName,
          'hasSettings': map['hasSettings'] == true,
        },
      );
    }).toList();
  }

  @override
  Future<void> install(
    ExtensionSource source, {
    void Function(double progress)? onProgress,
  }) async {
    final url = Platform.isAndroid
        ? source.packageUrl
        : (source.metadata['jarUrl']?.toString() ?? source.packageUrl);
    if (url == null || url.isEmpty) {
      throw ExtensionInstallException('No plugin URL provided for ${source.name}');
    }
    final isJar = url.toLowerCase().endsWith('.jar');
    final ext = (Platform.isAndroid || !isJar) ? 'cs3' : 'jar';
    final safeName = (source.metadata['internalName'] ?? source.id)
        .toString()
        .replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    final destPath = p.join(_extDir!.path, '$safeName.$ext');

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

    final transport = await _ctx.runtimes.acquireTransport('jvm');
    await transport.invoke('csLoadPlugin', {
      'folderPath': _extDir!.path,
      'path': destPath,
    });
  }

  @override
  Future<void> uninstall(ExtensionSource source) async {
    final safeName = (source.metadata['internalName'] ?? source.id)
        .toString()
        .replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    for (final ext in const ['cs3', 'jar']) {
      final file = File(p.join(_extDir!.path, '$safeName.$ext'));
      if (await file.exists()) {
        await file.delete();
      }
    }
  }

  @override
  ExtensionSession openSession(ExtensionSource source) =>
      CloudStreamSession(source: source, context: _ctx);

  @override
  Future<void> dispose() async {}
}

/// Execution session for an installed CloudStream provider.
class CloudStreamSession extends ExtensionSession {
  @override
  final ExtensionSource source;
  final EngineContext _context;

  CloudStreamSession({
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
      'csGetPopular',
      {'apiName': source.id, 'page': page},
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
      'csGetLatestUpdates',
      {'apiName': source.id, 'page': page},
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
      'csSearch',
      {'apiName': source.id, 'query': query, 'page': page},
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
      'csGetDetail',
      {'apiName': source.id, 'url': item.url},
      cancellationToken: cancellationToken,
    );
    return TachiyomiModelMapper.parseMediaDetail(res);
  }

  @override
  Future<List<VideoStream>> getVideoList(
    MediaEpisode episode, {
    CancellationToken? cancellationToken,
  }) async {
    final transport = await _transport;
    final res = await transport.invoke(
      'csGetVideoList',
      {'apiName': source.id, 'url': episode.url},
      cancellationToken: cancellationToken,
    );
    return TachiyomiModelMapper.parseVideoList(res);
  }

  @override
  Stream<VideoStream>? getVideoStream(
    MediaEpisode episode, {
    CancellationToken? cancellationToken,
  }) {
    final controller = StreamController<VideoStream>();
    () async {
      try {
        final transport = await _transport;
        final stream = transport.invokeStream(
          'csGetVideoListStream',
          {'apiName': source.id, 'url': episode.url},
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
}

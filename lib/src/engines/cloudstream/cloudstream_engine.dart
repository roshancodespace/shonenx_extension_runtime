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
import '../../runtime/java/desktop_package_cleanup.dart';
import '../../services/download_service.dart';
import '../../services/repository_store.dart';
import '../../services/tachiyomi_model_mapper.dart';
import '../../services/version_comparator.dart';
import '../shared/jvm_session_helper.dart';

/// Extension engine for **CloudStream** video plugins (`.cs3` on Android, `.jar` on Desktop).
class CloudStreamEngine extends ExtensionEngine {
  static const String engineId = 'cloudstream';

  EngineContext? _context;
  RepositoryStore? _repoStore;
  Directory? _extDir;
  final JvmEngineLoadGuard _loadGuard = JvmEngineLoadGuard(
    engineSubdir: engineId,
    loadMethod: 'csGetInstalledPlugins',
  );

  @override
  String get id => engineId;

  @override
  String get displayName => 'CloudStream';

  @override
  String? get iconUrl => 'https://static.everythingmoe.com/icons/cloudstream.png';

  @override
  Set<MediaType> get supportedMediaTypes => const {MediaType.video};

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
  Future<void> removeRepository(String url, {bool force = false}) async {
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
      if (cached.isNotEmpty) {
        return mediaType == null
            ? cached
            : cached.where((s) => s.mediaType == mediaType).toList();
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
        final sources = await _fetchRepoPlugins(repo.url);
        all.addAll(sources);
      } catch (e) {
        _ctx.logger.warning(id, 'Failed to fetch CloudStream repo ${repo.url}: $e');
      }
    }

    await _repoStore!.saveCachedCatalog(all);
    return mediaType == null
        ? all
        : all.where((s) => s.mediaType == mediaType).toList();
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

  static String? _normalizeIconUrl(String? raw) {
    final trimmed = raw?.trim();
    if (trimmed == null || trimmed.isEmpty) return null;
    return trimmed.replaceAll('%size%', '128');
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
        mediaType: MediaType.video,
        lang: lang.isEmpty ? 'all' : lang,
        version: version,
        baseUrl: map['baseUrl']?.toString(),
        iconUrl: _normalizeIconUrl(map['iconUrl']?.toString()),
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
    _loadGuard.markLoaded(transport);
    await cleanupConvertedDesktopPackages(_extDir, sourceExtension: 'cs3');

    final available = await _repoStore!.loadCachedCatalog();
    final installedMeta = await _repoStore!.loadCachedCatalog('installed_meta');
    final metaByJar = <String, ExtensionSource>{};
    final availByKey = <String, ExtensionSource>{};
    void indexSource(ExtensionSource s, {bool isMeta = false}) {
      final jarName = s.metadata['jarName']?.toString().toLowerCase();
      if (isMeta && jarName != null && jarName.isNotEmpty) {
        metaByJar[jarName] = s;
      }
      if (isMeta) return;
      final rawId = s.id.toLowerCase();
      availByKey[rawId] = s;
      availByKey[rawId.replaceFirst(RegExp(r'^cs_'), '')] = s;
      final lowerName = s.name.toLowerCase();
      if (lowerName.isNotEmpty) {
        availByKey.putIfAbsent(lowerName, () => s);
        final sanitizedName = lowerName.replaceAll(RegExp(r'[^a-z0-9]'), '');
        if (sanitizedName.isNotEmpty) {
          availByKey.putIfAbsent(sanitizedName, () => s);
        }
      }
      final internal = s.metadata['internalName']?.toString().toLowerCase();
      if (internal != null && internal.isNotEmpty) {
        availByKey[internal] = s;
      }
    }

    for (final s in available) {
      indexSource(s);
    }
    for (final s in installedMeta) {
      indexSource(s, isMeta: true);
    }

    final list = TachiyomiModelMapper.decodeList(raw);
    final results = <ExtensionSource>[];
    for (final item in list.whereType<Map<dynamic, dynamic>>()) {
      final map = Map<String, dynamic>.from(item);
      final rawId = (map['id'] ?? map['apiName'] ?? '').toString();
      final strippedId = rawId.toLowerCase().replaceFirst(RegExp(r'^cs_'), '');
      final rawPluginPath = (map['jarName'] ?? map['plugin'] ?? map['sourcePlugin'] ?? '').toString();
      final jarName = rawPluginPath.isEmpty ? '' : p.basenameWithoutExtension(rawPluginPath);
      final rawName = (map['name'] ?? '').toString();
      final internalName = (map['internalName'] ?? rawName).toString();

      final meta = jarName.isNotEmpty ? metaByJar[jarName.toLowerCase()] : null;
      final metaInternal = meta?.metadata['internalName']?.toString().toLowerCase() ?? '';
      final avail = availByKey[meta?.id.toLowerCase() ?? ''] ??
          availByKey[metaInternal] ??
          availByKey[jarName.toLowerCase()] ??
          availByKey[rawId.toLowerCase()] ??
          availByKey[strippedId] ??
          availByKey[internalName.toLowerCase()] ??
          availByKey[rawName.toLowerCase()];
      final resolvedMeta = avail ?? meta;

      final idStr = (map['id'] ?? resolvedMeta?.id ?? internalName).toString().toLowerCase();
      final savedBaseUrl = await _ctx.storage.getString('cs_pref_${idStr}_base_url');
      final baseUrl = (savedBaseUrl != null && savedBaseUrl.trim().isNotEmpty)
          ? savedBaseUrl.trim()
          : (map['mainUrl']?.toString() ??
              map['baseUrl']?.toString() ??
              resolvedMeta?.baseUrl);

      if (savedBaseUrl != null && savedBaseUrl.trim().isNotEmpty) {
        unawaited(
          transport.invoke('csSetBaseUrl', {
            'apiName': idStr,
            'baseUrl': savedBaseUrl.trim(),
          }).catchError((_) => false),
        );
      }

      final version = map['version']?.toString() ?? meta?.version ?? avail?.version ?? '1.0.0';
      final resolvedJarName = jarName.isNotEmpty
          ? jarName
          : (resolvedMeta?.metadata['jarName']?.toString() ?? '');
      results.add(
        ExtensionSource(
          id: idStr,
          engineId: id,
          name: rawName.isNotEmpty ? rawName : (resolvedMeta?.name ?? internalName),
          mediaType: MediaType.video,
          lang: map['language']?.toString() ??
              map['lang']?.toString() ??
              resolvedMeta?.lang ??
              'all',
          version: version,
          latestVersion: avail?.version,
          baseUrl: baseUrl,
          iconUrl: _normalizeIconUrl(map['iconUrl']?.toString()) ??
              _normalizeIconUrl(resolvedMeta?.iconUrl) ??
              _normalizeIconUrl(meta?.iconUrl),
          repoUrl: resolvedMeta?.repoUrl ?? meta?.repoUrl,
          isInstalled: true,
          hasUpdate: avail != null && isNewerVersion(avail.version, version),
          metadata: {
            if (resolvedJarName.isNotEmpty) 'jarName': resolvedJarName,
            if (resolvedMeta != null) 'sourceId': resolvedMeta.id,
            'internalName':
                resolvedMeta?.metadata['internalName'] ??
                resolvedMeta?.id ??
                (internalName.isNotEmpty ? internalName : strippedId),
            'hasSettings': true,
          },
        ),
      );
    }
    return mediaType == null
        ? results
        : results.where((s) => s.mediaType == mediaType).toList();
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
    await cleanupConvertedDesktopPackages(_extDir, sourceExtension: 'cs3');

    final existingMeta = await _repoStore!.loadCachedCatalog('installed_meta');
    final savedSource = source.copyWith(
      isInstalled: true,
      metadata: {
        ...source.metadata,
        'jarName': safeName,
      },
    );
    await _repoStore!.saveCachedCatalog(
      [
        ...existingMeta.where((s) => s.id != source.id),
        savedSource,
      ],
      'installed_meta',
    );
  }

  @override
  Future<void> uninstall(ExtensionSource source) async {
    final jarKey = source.metadata['jarName']?.toString();
    final existingMeta = await _repoStore!.loadCachedCatalog('installed_meta');

    bool matchesMeta(ExtensionSource s) {
      if (s.id == source.id || 'cs_${s.id}' == source.id) return true;
      if (jarKey != null &&
          jarKey.isNotEmpty &&
          s.metadata['jarName']?.toString() == jarKey) {
        return true;
      }
      final sourceId = source.metadata['sourceId']?.toString();
      if (sourceId != null && sourceId.isNotEmpty && s.id == sourceId) {
        return true;
      }
      final internal = source.metadata['internalName']?.toString();
      if (internal != null &&
          internal.isNotEmpty &&
          s.metadata['internalName']?.toString() == internal) {
        return true;
      }
      return false;
    }

    final candidateNames = <String>{
      if (jarKey != null && jarKey.isNotEmpty) jarKey,
      if (source.metadata['internalName'] != null &&
          source.metadata['internalName'].toString().isNotEmpty)
        source.metadata['internalName'].toString(),
      if (source.metadata['sourceId'] != null &&
          source.metadata['sourceId'].toString().isNotEmpty)
        source.metadata['sourceId'].toString(),
      source.id,
      for (final m in existingMeta.where(matchesMeta)) ...[
        if (m.metadata['jarName'] != null &&
            m.metadata['jarName'].toString().isNotEmpty)
          m.metadata['jarName'].toString(),
        if (m.metadata['internalName'] != null &&
            m.metadata['internalName'].toString().isNotEmpty)
          m.metadata['internalName'].toString(),
        m.id,
      ],
    };

    try {
      final transport = await _ctx.runtimes.acquireTransport('jvm');
      await transport.invoke('csUnloadPlugin', {
        'apiName': source.id,
        'jarName': jarKey ?? '',
      });
    } catch (_) {}

    for (final rawName in candidateNames) {
      final safeName = rawName.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
      for (final name in {rawName, safeName}) {
        if (name.isEmpty) continue;
        for (final ext in const ['cs3', 'jar']) {
          final file = File(p.join(_extDir!.path, '$name.$ext'));
          if (await file.exists()) {
            await file.delete();
          }
        }
      }
    }

    await _repoStore!.saveCachedCatalog(
      existingMeta.where((s) => !matchesMeta(s)).toList(),
      'installed_meta',
    );
  }

  @override
  Future<int> uninstallAll() async {
    final store = _repoStore;
    if (store == null) return 0;
    final metadataCount =
        (await store.loadCachedCatalog('installed_meta')).length;
    await store.clearCachedCatalog('installed_meta');
    await store.clearCachedCatalog();

    var removed = metadataCount;
    final dir = _extDir;
    if (dir != null && await dir.exists()) {
      var files = 0;
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is File &&
            (entity.path.endsWith('.cs3') || entity.path.endsWith('.jar'))) {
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
  ExtensionSession openSession(ExtensionSource source) =>
      CloudStreamSession(source: source, context: _ctx, loadGuard: _loadGuard);

  @override
  Future<void> dispose() async {}
}

/// Execution session for an installed CloudStream provider.
class CloudStreamSession extends ExtensionSession {
  @override
  final ExtensionSource source;
  final EngineContext _context;
  final JvmEngineLoadGuard _loadGuard;

  CloudStreamSession({
    required this.source,
    required EngineContext context,
    JvmEngineLoadGuard? loadGuard,
  })  : _context = context,
        _loadGuard = loadGuard ??
            JvmEngineLoadGuard(
              engineSubdir: CloudStreamEngine.engineId,
              loadMethod: 'csGetInstalledPlugins',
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
    final res = await _invoke(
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
    final res = await _invoke(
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
    final res = await _invoke(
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
    final res = await _invoke(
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
        await _loadGuard.ensureLoaded(
          transport,
          _context.extensionsDirectory.path,
        );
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

  @override
  Future<List<SourcePreference>> getPreferences() async {
    final savedUrl = await _context.storage.getString('cs_pref_${source.id}_base_url');
    final effectiveUrl = (savedUrl != null && savedUrl.trim().isNotEmpty)
        ? savedUrl.trim()
        : (source.baseUrl ?? '');
    return [
      SourcePreference(
        key: 'base_url',
        type: 'text',
        title: 'Base URL / Domain Override',
        summary: 'Override the provider domain if blocked or changed',
        value: effectiveUrl,
        defaultValue: source.baseUrl ?? '',
      ),
    ];
  }

  @override
  Future<bool> setPreference(SourcePreference preference, dynamic value) async {
    if (preference.key != 'base_url') return false;
    final url = value?.toString().trim() ?? '';
    await _context.storage.setString('cs_pref_${source.id}_base_url', url);
    if (url.isNotEmpty) {
      final transport = await _transport;
      await transport.invoke('csSetBaseUrl', {
        'apiName': source.id,
        'baseUrl': url,
      });
    }
    return true;
  }
}

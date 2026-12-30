import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/cancellation.dart';
import '../../core/engine_context.dart';
import '../../core/engine_contract.dart';
import '../../core/errors.dart';
import '../../models/extension_source.dart';
import '../../models/media_type.dart';
import '../../runtime/contracts/runtime_provider.dart';
import '../../services/repository_store.dart';
import '../../services/version_comparator.dart';

/// Shared lifecycle for extensions with JSON catalogs.
abstract class CatalogEngine extends ExtensionEngine {
  EngineContext? _context;
  RepositoryStore? _repoStore;
  Directory? _extDir;

  @override
  Set<HostPlatform> get supportedPlatforms => HostPlatform.values.toSet();

  EngineContext get context => _ctx;

  EngineContext get _ctx {
    final c = _context;
    if (c == null) {
      throw FrameworkLifecycleException(
        '$displayName engine is not initialized',
      );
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

  /// Fetches and parses [url] via [parseCatalog] so callers get real HTTP and
  /// format errors before persisting a repository.
  Future<List<ExtensionSource>> validateRepository(String url) async {
    final trimmed = url.trim();
    final uri = Uri.parse(trimmed);
    final res =
        await _ctx.httpClient.get(uri).timeout(const Duration(seconds: 25));
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw RuntimeExecutionException(
        'Failed to fetch $displayName manifest (HTTP ${res.statusCode})',
      );
    }
    final parsed = parseCatalog(res.body, trimmed);
    if (parsed.isEmpty) {
      throw FormatException(
          'No compatible $displayName entries found at $trimmed');
    }
    return parsed;
  }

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
        all.addAll(parseCatalog(res.body, repo.url));
      } catch (e) {
        _ctx.logger.warning(
          id,
          'Failed to fetch $displayName repo ${repo.url}: $e',
        );
      }
    }

    await _repoStore!.saveCachedCatalog(all);
    return _filterByMediaType(all, mediaType);
  }

  List<ExtensionSource> parseCatalog(String body, String repoUrl);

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
          hasUpdate:
              latest != null && isNewerVersion(latest.version, s.version),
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
    final metadata = await installArtifact(source);
    onProgress?.call(1.0);

    final installed = await _repoStore!.loadCachedCatalog('installed');
    final updated = [
      ...installed.where((s) => s.id != source.id),
      source.copyWith(isInstalled: true, metadata: metadata),
    ];
    await _repoStore!.saveCachedCatalog(updated, 'installed');
  }

  @override
  Future<void> uninstall(ExtensionSource source) async {
    await uninstallArtifact(source);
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

    final files = await uninstallArtifacts();
    if (removed == 0) removed = files;
    return removed;
  }

  Future<Map<String, dynamic>> installArtifact(ExtensionSource source) async =>
      source.metadata;

  Future<void> uninstallArtifact(ExtensionSource source) async {}

  Future<int> uninstallArtifacts() async => 0;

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

abstract class JsCatalogEngine extends CatalogEngine {
  @override
  String? get requiredRuntimeId => 'quickjs';

  String _safeFileName(String id) =>
      id.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');

  @override
  Future<Map<String, dynamic>> installArtifact(ExtensionSource source) async {
    final scriptUrl =
        source.packageUrl ?? source.metadata['scriptUrl']?.toString();
    var code = source.metadata['sourceCode']?.toString() ?? '';

    if (code.isEmpty) {
      if (scriptUrl == null || scriptUrl.isEmpty) {
        throw ExtensionInstallException('No script URL for ${source.name}');
      }
      final res = await _ctx.httpClient
          .get(Uri.parse(scriptUrl))
          .timeout(const Duration(seconds: 20));
      if (res.statusCode != 200) {
        throw ExtensionInstallException(
          'Failed to download $displayName script (${res.statusCode})',
        );
      }
      code = res.body;
    }

    final file = File(p.join(_extDir!.path, '${_safeFileName(source.id)}.js'));
    await file.writeAsString(code);
    return {...source.metadata, 'scriptPath': file.path};
  }

  @override
  Future<void> uninstallArtifact(ExtensionSource source) async {
    final file = File(p.join(_extDir!.path, '${_safeFileName(source.id)}.js'));
    if (await file.exists()) {
      await file.delete();
    }
  }

  @override
  Future<int> uninstallArtifacts() async {
    var files = 0;
    final dir = _extDir;
    if (dir != null && await dir.exists()) {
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
    }
    return files;
  }

  @override
  ExtensionSession openSession(ExtensionSource source) => createSession(
        source,
        _ctx,
        File(p.join(_extDir!.path, '${_safeFileName(source.id)}.js')),
      );

  ExtensionSession createSession(
    ExtensionSource source,
    EngineContext context,
    File scriptFile,
  );
}

/// Loads a JavaScript module into the current runtime and invokes its exports.
abstract class JsModuleSession extends ExtensionSession {
  @override
  final ExtensionSource source;
  final EngineContext _context;
  final File _scriptFile;
  RuntimeTransport? _loadedTransport;

  JsModuleSession({
    required this.source,
    required EngineContext context,
    required File scriptFile,
  })  : _context = context,
        _scriptFile = scriptFile;

  String get _moduleName => source.uniqueKey;

  Future<RuntimeTransport> _ensureLoaded() async {
    final transport = await _context.runtimes.acquireTransport('quickjs');
    if (!identical(_loadedTransport, transport)) {
      var code = source.metadata['sourceCode']?.toString() ?? '';
      if (code.isEmpty && await _scriptFile.exists()) {
        code = await _scriptFile.readAsString();
      }
      if (code.isEmpty) {
        throw RuntimeExecutionException('Script not found for ${source.name}');
      }
      await transport.invoke('loadModule', {
        'moduleName': _moduleName,
        'sourceCode': adaptCode(code),
      });
      _loadedTransport = transport;
    }
    return transport;
  }

  Future<dynamic> call(
    String fn,
    List<dynamic> params, {
    CancellationToken? cancellationToken,
  }) async {
    final watch = Stopwatch()..start();
    try {
      final transport = await _ensureLoaded();
      final result = await transport.invoke(
          'callMethod',
          {
            'moduleName': _moduleName,
            'fn': fn,
            'params': params,
          },
          cancellationToken: cancellationToken);
      _context.logger.debug(
          _moduleName, '$fn completed in ${watch.elapsedMilliseconds}ms');
      return result;
    } on ExtensionCancelledException {
      rethrow;
    } catch (error, stack) {
      _context.logger.error(
          _moduleName, '$fn failed in ${watch.elapsedMilliseconds}ms',
          error: error,
          stackTrace:
              error is ExtensionException ? error.stackTrace ?? stack : stack);
      rethrow;
    }
  }

  String adaptCode(String code) => code;
}

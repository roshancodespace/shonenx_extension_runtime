import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../addons/addon_contract.dart';
import '../addons/addon_manager.dart';
import '../addons/torrserver/torrserver_addon.dart';
import '../models/extension_source.dart';
import '../models/media_type.dart';
import '../runtime/contracts/runtime_registry.dart';
import '../runtime/java/jvm_runtime_provider.dart';
import '../runtime/js/quickjs_runtime_provider.dart';
import '../services/network_session_manager.dart';
import 'engine_context.dart';
import 'engine_contract.dart';
import 'engine_registry.dart';
import 'errors.dart';
import 'framework_config.dart';
import 'logging.dart';
import 'storage.dart';

/// Outcome of [ExtensionFramework.removeRuntime].
class RuntimeRemovalReport {
  /// Runtime that was targeted for removal.
  final String runtimeId;

  /// Engines that declared this runtime as their required runtime.
  final List<String> dependentEngineIds;

  /// Number of installed extensions removed while cleaning dependents.
  final int extensionsRemoved;

  /// Whether the runtime's provisioned artifacts were removed successfully.
  final bool runtimeRemoved;

  /// Non-fatal failures encountered during cleanup.
  final List<String> warnings;

  const RuntimeRemovalReport({
    required this.runtimeId,
    required this.dependentEngineIds,
    required this.extensionsRemoved,
    required this.runtimeRemoved,
    this.warnings = const [],
  });

  bool get hasWarnings => warnings.isNotEmpty;
}

/// Main entry point for the multi-engine extension framework.
///
/// Manages engine registration, modular runtimes, shared storage/network
/// context, and deterministic disposal.
class ExtensionFramework {
  final Directory rootDirectory;
  final ExtensionStorage storage;
  final http.Client _httpClient;
  final bool _ownsHttpClient;
  final FrameworkLogger logger;
  final EngineRegistry engines;
  final RuntimeRegistry runtimes;
  final AddonManager addons;
  final NetworkSessionManager network;
  late final EngineContext _context;

  bool _disposed = false;
  final Set<String> _initializedEngines = {};

  ExtensionFramework._({
    required this.rootDirectory,
    required this.storage,
    required http.Client httpClient,
    required bool ownsHttpClient,
    required this.logger,
    required this.engines,
    required this.runtimes,
    required this.addons,
    required this.network,
  })  : _httpClient = httpClient,
        _ownsHttpClient = ownsHttpClient;

  /// Initializes a new [ExtensionFramework] instance.
  static Future<ExtensionFramework> initialize({
    FrameworkConfig config = const FrameworkConfig(),
  }) async {
    final rootDir = config.storageDirectory ?? await _defaultRootDirectory();
    if (!await rootDir.exists()) {
      await rootDir.create(recursive: true);
    }

    final extDir = Directory(p.join(rootDir.path, 'extensions'));
    if (!await extDir.exists()) {
      await extDir.create(recursive: true);
    }

    final logger = FrameworkLogger(
      minLevel: config.logLevel,
      onRecord: config.onLog,
    );

    final storage = config.storage ?? JsonFileStorage(rootDir);
    final ownsClient = config.httpClient == null;
    final client = config.httpClient ?? http.Client();

    final runtimes = RuntimeRegistry();
    if (config.registerDefaultRuntimes) {
      runtimes.register(
        JvmRuntimeProvider(
          rootDirectory: rootDir,
          httpClient: client,
          logger: logger,
        ),
      );
      runtimes.register(
        QuickJsRuntimeProvider(
          httpClient: client,
          logger: logger,
        ),
      );
    }
    for (final runtime in config.runtimes) {
      runtimes.register(runtime);
    }

    final network = NetworkSessionManager(
      runtimes: runtimes,
      logger: logger,
      onSolveCloudflare: config.onSolveCloudflare,
    );

    final addonsDir = Directory(p.join(rootDir.path, 'addons'));
    if (!await addonsDir.exists()) {
      await addonsDir.create(recursive: true);
    }

    final addons = AddonManager();
    if (config.registerDefaultAddons) {
      await addons.register(TorrServerAddon());
    }
    for (final addon in config.addons) {
      await addons.register(addon);
    }
    await addons.initialize(
      AddonContext(
        addonsDirectory: addonsDir,
        storage: storage,
        httpClient: client,
        logger: logger,
      ),
    );

    final engines = EngineRegistry();
    final framework = ExtensionFramework._(
      rootDirectory: rootDir,
      storage: storage,
      httpClient: client,
      ownsHttpClient: ownsClient,
      logger: logger,
      engines: engines,
      runtimes: runtimes,
      addons: addons,
      network: network,
    );

    framework._context = EngineContext(
      rootDirectory: rootDir,
      extensionsDirectory: extDir,
      storage: storage,
      httpClient: client,
      runtimes: runtimes,
      logger: logger,
      network: network,
    );

    for (final engine in config.engines) {
      await framework.registerEngine(engine);
    }

    return framework;
  }

  static Future<Directory> _defaultRootDirectory() async {
    final base = await getApplicationSupportDirectory();
    return Directory(p.join(base.path, 'extension_framework'));
  }

  void _ensureActive() {
    if (_disposed) {
      throw const FrameworkLifecycleException('ExtensionFramework has been disposed');
    }
  }

  /// Registers and initializes an [engine] if it supports the current platform.
  Future<void> registerEngine(ExtensionEngine engine) async {
    _ensureActive();
    engines.register(engine);
    if (!engine.isSupportedOnCurrentPlatform) {
      logger.info(
        'Framework',
        'Registered "${engine.id}" (unsupported on ${HostPlatform.current.name})',
      );
      return;
    }
    if (_initializedEngines.add(engine.id)) {
      await engine.initialize(_context);
      logger.info('Framework', 'Initialized engine "${engine.id}"');
    }
  }

  /// Returns all repositories across all supported engines, or for a single [engineId].
  Future<List<ExtensionRepository>> getRepositories({String? engineId}) async {
    _ensureActive();
    if (engineId != null) {
      return engines.require(engineId).getRepositories();
    }
    final results = <ExtensionRepository>[];
    for (final engine in engines.supported) {
      results.addAll(await engine.getRepositories());
    }
    return results;
  }

  /// Fetches available extensions from [engineId] or all supported engines.
  Future<List<ExtensionSource>> fetchAvailable({
    String? engineId,
    MediaType? mediaType,
    bool forceRefresh = false,
  }) async {
    _ensureActive();
    if (engineId != null) {
      final engine = engines.require(engineId);
      if (!engine.isSupportedOnCurrentPlatform) {
        throw UnsupportedPlatformException('Engine "${engine.id}"');
      }
      return engine.fetchAvailable(
        mediaType: mediaType,
        forceRefresh: forceRefresh,
      );
    }
    final results = <ExtensionSource>[];
    for (final engine in engines.supported) {
      if (mediaType != null && !engine.supportedMediaTypes.contains(mediaType)) {
        continue;
      }
      try {
        results.addAll(
          await engine.fetchAvailable(
            mediaType: mediaType,
            forceRefresh: forceRefresh,
          ),
        );
      } catch (e, st) {
        logger.warning(
          'Framework',
          'fetchAvailable failed for "${engine.id}": $e',
          error: st,
        );
      }
    }
    return results;
  }

  /// Fetches installed extensions from [engineId] or all supported engines.
  Future<List<ExtensionSource>> fetchInstalled({
    String? engineId,
    MediaType? mediaType,
  }) async {
    _ensureActive();
    if (engineId != null) {
      final engine = engines.require(engineId);
      if (!engine.isSupportedOnCurrentPlatform) {
        throw UnsupportedPlatformException('Engine "${engine.id}"');
      }
      return engine.fetchInstalled(mediaType: mediaType);
    }
    final results = <ExtensionSource>[];
    for (final engine in engines.supported) {
      if (mediaType != null && !engine.supportedMediaTypes.contains(mediaType)) {
        continue;
      }
      try {
        results.addAll(await engine.fetchInstalled(mediaType: mediaType));
      } catch (e, st) {
        logger.warning(
          'Framework',
          'fetchInstalled failed for "${engine.id}": $e',
          error: st,
        );
      }
    }
    return results;
  }

  /// Installs [source] using its owning engine.
  Future<void> install(
    ExtensionSource source, {
    void Function(double progress)? onProgress,
  }) async {
    _ensureActive();
    final engine = engines.require(source.engineId);
    if (!engine.isSupportedOnCurrentPlatform) {
      throw UnsupportedPlatformException('Engine "${engine.id}"');
    }
    await engine.install(source, onProgress: onProgress);
  }

  /// Uninstalls [source] using its owning engine.
  Future<void> uninstall(ExtensionSource source) async {
    _ensureActive();
    final engine = engines.require(source.engineId);
    if (!engine.isSupportedOnCurrentPlatform) {
      throw UnsupportedPlatformException('Engine "${engine.id}"');
    }
    await engine.uninstall(source);
  }

  /// Returns engines that declare [runtimeId] as their [ExtensionEngine.requiredRuntimeId].
  List<ExtensionEngine> enginesRequiringRuntime(String runtimeId) =>
      engines.all.where((engine) => engine.requiredRuntimeId == runtimeId).toList();

  /// Removes the runtime identified by [runtimeId] and its provisioned
  /// artifacts.
  ///
  /// When [removeDependentExtensions] is `true` (the default), every installed
  /// extension owned by an engine that requires this runtime is uninstalled and
  /// its caches are cleared first, so no orphaned extensions are left behind.
  ///
  /// The runtime provider itself stays registered and can be provisioned again
  /// afterwards. Failures are reported in [RuntimeRemovalReport.warnings] rather
  /// than aborting the whole cleanup.
  Future<RuntimeRemovalReport> removeRuntime(
    String runtimeId, {
    bool removeDependentExtensions = true,
  }) async {
    _ensureActive();
    final runtime = runtimes.find(runtimeId);
    final dependents = enginesRequiringRuntime(runtimeId);
    final warnings = <String>[];
    var extensionsRemoved = 0;

    if (removeDependentExtensions) {
      for (final engine in dependents) {
        try {
          final removed = await engine.uninstallAll();
          extensionsRemoved += removed;
          logger.info(
            'Framework',
            'Cleared $removed extension(s) from "${engine.id}" for runtime "$runtimeId"',
          );
        } catch (e, st) {
          warnings.add('Failed to clean "${engine.id}" extensions: $e');
          logger.warning(
            'Framework',
            'Failed to clean "${engine.id}" extensions: $e',
            error: st,
          );
        }
      }
    }

    var runtimeRemoved = false;
    if (runtime == null) {
      warnings.add('Runtime "$runtimeId" is not registered');
    } else {
      try {
        await runtime.uninstall();
        runtimeRemoved = true;
        logger.info('Framework', 'Removed runtime "$runtimeId"');
      } catch (e, st) {
        warnings.add('Failed to remove runtime "$runtimeId": $e');
        logger.warning(
          'Framework',
          'Failed to remove runtime "$runtimeId": $e',
          error: st,
        );
      }
    }

    return RuntimeRemovalReport(
      runtimeId: runtimeId,
      dependentEngineIds: dependents.map((e) => e.id).toList(),
      extensionsRemoved: extensionsRemoved,
      runtimeRemoved: runtimeRemoved,
      warnings: warnings,
    );
  }

  /// Opens an execution session for [source].
  ExtensionSession openSession(ExtensionSource source) {
    _ensureActive();
    final engine = engines.require(source.engineId);
    if (!engine.isSupportedOnCurrentPlatform) {
      throw UnsupportedPlatformException('Engine "${engine.id}"');
    }
    return engine.openSession(source);
  }

  /// Disposes all engines, runtimes, loggers, and owned HTTP clients.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    for (final engine in engines.all) {
      try {
        await engine.dispose();
      } catch (e) {
        logger.warning('Framework', 'Error disposing engine "${engine.id}": $e');
      }
    }
    await addons.dispose();
    await runtimes.disposeAll();
    if (_ownsHttpClient) {
      _httpClient.close();
    }
    await logger.dispose();
  }
}

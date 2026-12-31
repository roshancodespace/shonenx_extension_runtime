import 'dart:io';

import 'package:http/http.dart' as http;

import '../addons/addon_contract.dart';
import '../runtime/contracts/runtime_provider.dart';
import '../services/network_session_manager.dart';
import 'engine_contract.dart';
import 'logging.dart';
import 'storage.dart';

/// Configuration options for [ExtensionFramework.initialize].
class FrameworkConfig {
  /// Root directory for extension packages, runtime artifacts, and metadata.
  ///
  /// When omitted, defaults to `<ApplicationSupportDirectory>/extension_framework`.
  final Directory? storageDirectory;

  /// Optional custom key-value storage backend.
  ///
  /// Defaults to [JsonFileStorage] inside [storageDirectory].
  final ExtensionStorage? storage;

  /// Optional HTTP client shared across engines and runtime provisioners.
  final http.Client? httpClient;

  /// Optional raw HTTP client for JavaScript fetch requests. It must honor
  /// manual redirects and leave cookies to the runtime. Caller owns the client.
  final http.Client? jsHttpClient;

  /// Engines to register during framework initialization.
  final List<ExtensionEngine> engines;

  /// Register the runtime's built-in engines when no explicit list is supplied.
  final bool registerDefaultEngines;

  /// Engines excluded from the default list.
  final Set<String> disabledEngineIds;

  /// Runtime providers to register during framework initialization.
  final List<RuntimeProvider> runtimes;

  /// Optional companion addons to register during framework initialization.
  final List<FrameworkAddon> addons;

  /// Whether to automatically register default addons (e.g. [TorrServerAddon]).
  final bool registerDefaultAddons;

  /// Minimum log level emitted by the framework logger.
  final LogLevel logLevel;

  /// Optional custom log sink.
  final void Function(LogRecord record)? onLog;

  /// Optional callback invoked when an extension requires Cloudflare solving.
  final CloudflareChallengeHandler? onSolveCloudflare;

  /// Whether to automatically register default JVM/platform runtimes when none are supplied.
  final bool registerDefaultRuntimes;

  /// Maximum concurrent isolated JavaScript plugin executions.
  final int jsMaxConcurrency;

  /// Hard timeout applied to each isolated JavaScript plugin invocation.
  final Duration jsExecutionTimeout;

  /// Maximum HTTP response body size (bytes) returned to JavaScript plugins.
  final int jsMaxResponseBytes;

  const FrameworkConfig({
    this.storageDirectory,
    this.storage,
    this.httpClient,
    this.jsHttpClient,
    this.engines = const [],
    this.registerDefaultEngines = true,
    this.disabledEngineIds = const {},
    this.runtimes = const [],
    this.addons = const [],
    this.logLevel = LogLevel.info,
    this.onLog,
    this.onSolveCloudflare,
    this.registerDefaultRuntimes = true,
    this.registerDefaultAddons = true,
    this.jsMaxConcurrency = 4,
    this.jsExecutionTimeout = const Duration(seconds: 30),
    this.jsMaxResponseBytes = 2 * 1024 * 1024,
  });
}

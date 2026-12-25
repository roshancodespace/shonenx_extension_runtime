import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../runtime/contracts/runtime_registry.dart';
import '../services/network_session_manager.dart';
import 'logging.dart';
import 'storage.dart';

/// Shared dependencies injected into each [ExtensionEngine] during initialization.
class EngineContext {
  final Directory rootDirectory;
  final Directory extensionsDirectory;
  final ExtensionStorage storage;
  final http.Client httpClient;
  final RuntimeRegistry runtimes;
  final FrameworkLogger logger;
  final NetworkSessionManager network;
  final int jsMaxConcurrency;
  final Duration jsExecutionTimeout;
  final int jsMaxResponseBytes;

  const EngineContext({
    required this.rootDirectory,
    required this.extensionsDirectory,
    required this.storage,
    required this.httpClient,
    required this.runtimes,
    required this.logger,
    required this.network,
    this.jsMaxConcurrency = 4,
    this.jsExecutionTimeout = const Duration(seconds: 30),
    this.jsMaxResponseBytes = 2 * 1024 * 1024,
  });

  /// Returns an engine-isolated directory under [extensionsDirectory].
  Future<Directory> directoryForEngine(String engineId) async {
    final dir = Directory(p.join(extensionsDirectory.path, engineId));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }
}

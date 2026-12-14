import 'dart:async';

import 'package:path/path.dart' as p;

import '../../core/cancellation.dart';
import '../../core/errors.dart';
import '../../runtime/contracts/runtime_provider.dart';

/// Tracks whether a JVM engine's extensions have been loaded on a
/// [RuntimeTransport] and transparently reloads + retries once when the JVM
/// reports a source is not loaded.
class JvmEngineLoadGuard {
  final String engineSubdir;
  final String loadMethod;
  final Map<String, dynamic> Function(String folderPath)? buildLoadArgs;

  final Expando<bool> _loadedTransports = Expando<bool>();
  final Expando<Future<void>> _inFlightLoads = Expando<Future<void>>();

  JvmEngineLoadGuard({
    required this.engineSubdir,
    required this.loadMethod,
    this.buildLoadArgs,
  });

  /// Records that [transport] already has this engine's extensions loaded.
  void markLoaded(RuntimeTransport transport) {
    _loadedTransports[transport] = true;
  }

  /// Clears the cached loaded flag for [transport] if present.
  void invalidate(RuntimeTransport? transport) {
    if (transport == null) return;
    _loadedTransports[transport] = null;
  }

  /// Ensures [loadMethod] has completed on [transport], coalescing concurrent calls.
  Future<void> ensureLoaded(
    RuntimeTransport transport,
    String extensionsRootPath, {
    bool force = false,
  }) {
    if (!force && _loadedTransports[transport] == true) {
      return Future.value();
    }
    final existing = _inFlightLoads[transport];
    if (existing != null) return existing;

    final folderPath = p.join(extensionsRootPath, engineSubdir);
    final args = buildLoadArgs?.call(folderPath) ?? {'folderPath': folderPath};

    final future = () async {
      try {
        await transport.invoke(loadMethod, args);
        _loadedTransports[transport] = true;
      } finally {
        _inFlightLoads[transport] = null;
      }
    }();
    _inFlightLoads[transport] = future;
    return future;
  }

  static bool isNotLoadedError(Object error) {
    if (error is! RuntimeExecutionException) return false;
    return error.message.toLowerCase().contains('is not loaded');
  }

  /// Invokes [method] after ensuring extensions are loaded on [transport],
  /// reloading and retrying once if the runtime reports a source is not loaded.
  Future<dynamic> invokeWithReload(
    RuntimeTransport transport,
    String extensionsRootPath,
    String method,
    Map<String, dynamic> arguments, {
    CancellationToken? cancellationToken,
  }) async {
    await ensureLoaded(transport, extensionsRootPath);
    try {
      return await transport.invoke(
        method,
        arguments,
        cancellationToken: cancellationToken,
      );
    } on RuntimeExecutionException catch (e) {
      if (!isNotLoadedError(e)) rethrow;
      _loadedTransports[transport] = null;
      await ensureLoaded(transport, extensionsRootPath, force: true);
      return await transport.invoke(
        method,
        arguments,
        cancellationToken: cancellationToken,
      );
    }
  }
}

import 'dart:async';

import '../../core/cancellation.dart';
import '../../models/media_type.dart';

/// Lifecycle states of a [RuntimeProvider].
enum RuntimeState {
  uninitialized,
  provisioning,
  initializing,
  ready,
  unavailable,
  error,
  disposed,
}

/// Progress update emitted while provisioning a runtime (e.g. downloading JRE or host).
class RuntimeProvisionProgress {
  final String stage;
  final double? progress;
  final int bytesReceived;
  final int? totalBytes;

  const RuntimeProvisionProgress({
    required this.stage,
    this.progress,
    this.bytesReceived = 0,
    this.totalBytes,
  });
}

/// Snapshot of a runtime's availability and version state.
class RuntimeStatus {
  final String runtimeId;
  final RuntimeState state;
  final String? version;
  final String? message;
  final Object? error;

  const RuntimeStatus({
    required this.runtimeId,
    required this.state,
    this.version,
    this.message,
    this.error,
  });

  bool get isReady => state == RuntimeState.ready;
}

/// Transport interface used by engines to invoke operations in a runtime.
abstract interface class RuntimeTransport {
  /// Invokes a named [method] with JSON-serializable [arguments].
  Future<dynamic> invoke(
    String method,
    Map<String, dynamic> arguments, {
    Duration timeout = const Duration(minutes: 2),
    CancellationToken? cancellationToken,
  });

  /// Invokes a streaming [method] and yields incremental results.
  Stream<dynamic> invokeStream(
    String method,
    Map<String, dynamic> arguments, {
    CancellationToken? cancellationToken,
  });

  /// Requests cancellation of an active runtime operation by [tokenId].
  Future<bool> cancel(String tokenId);
}

/// Modular contract for an execution environment required by one or more engines.
///
/// Examples include JVM sidecar processes on desktop, DexClassLoader hosts on
/// Android, embedded JVMs on iOS, or pure-Dart runtimes.
abstract class RuntimeProvider {
  /// Unique identifier for this runtime (e.g. `'jvm'`, `'dart'`).
  String get id;

  /// Human-readable name.
  String get displayName;

  /// Platforms supported by this runtime provider.
  Set<HostPlatform> get supportedPlatforms;

  /// Current status snapshot.
  RuntimeStatus get status;

  /// Broadcast stream of [RuntimeStatus] changes.
  Stream<RuntimeStatus> get statusStream;

  /// Whether this runtime is installed/available locally without provisioning.
  Future<bool> isAvailable();

  /// Provisions any missing runtime artifacts (e.g. JRE or host package).
  Future<void> provision({
    bool force = false,
    void Function(RuntimeProvisionProgress progress)? onProgress,
  });

  Future<RuntimeTransport>? _pendingInitialization;

  /// Initializes the runtime and returns a ready [RuntimeTransport].
  ///
  /// Concurrent calls share a single initialization; implement
  /// [initializeRuntime] instead of overriding this method.
  Future<RuntimeTransport> initialize() {
    final ready = transport;
    if (ready != null && status.isReady) return Future.value(ready);

    final pending = _pendingInitialization;
    if (pending != null) return pending;

    final completer = Completer<RuntimeTransport>();
    _pendingInitialization = completer.future;
    initializeRuntime().then(
      (value) {
        _pendingInitialization = null;
        completer.complete(value);
      },
      onError: (Object error, StackTrace stackTrace) {
        _pendingInitialization = null;
        completer.completeError(error, stackTrace);
      },
    );
    return completer.future;
  }

  /// Runtime-specific initialization invoked by [initialize].
  Future<RuntimeTransport> initializeRuntime();

  /// Returns the active [RuntimeTransport] if initialized, or `null`.
  RuntimeTransport? get transport;

  /// Removes locally provisioned artifacts (e.g. JRE, bridge JAR/APK) and
  /// stops any active transport.
  ///
  /// Unlike [dispose], the provider stays registered and usable: it can be
  /// provisioned again afterwards. The default implementation only disposes.
  Future<void> uninstall() async {
    await dispose();
  }

  /// Releases all runtime processes, channels, and resources.
  Future<void> dispose();
}

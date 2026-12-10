import '../../core/errors.dart';
import '../../models/media_type.dart';
import 'runtime_provider.dart';

/// Registry managing modular [RuntimeProvider] instances.
class RuntimeRegistry {
  final Map<String, RuntimeProvider> _providers = {};

  /// In-flight initialization futures, keyed by runtime id, so concurrent
  /// callers share a single initialization instead of racing.
  final Map<String, Future<RuntimeTransport>> _pending = {};

  /// Registers a [RuntimeProvider]. Replaces any existing provider with the same [id].
  void register(RuntimeProvider provider) {
    _providers[provider.id] = provider;
  }

  /// Unregisters a runtime by [runtimeId].
  RuntimeProvider? unregister(String runtimeId) => _providers.remove(runtimeId);

  /// Returns all registered runtime providers.
  List<RuntimeProvider> get all => List.unmodifiable(_providers.values);

  /// Finds a runtime provider by [runtimeId], or returns `null`.
  RuntimeProvider? find(String runtimeId) => _providers[runtimeId];

  /// Returns a runtime provider by [runtimeId] or throws [RuntimeUnavailableException].
  RuntimeProvider require(String runtimeId) {
    final provider = _providers[runtimeId];
    if (provider == null) {
      throw RuntimeUnavailableException(runtimeId, 'No runtime provider registered');
    }
    if (!provider.supportedPlatforms.contains(HostPlatform.current)) {
      throw UnsupportedPlatformException('Runtime "$runtimeId"');
    }
    return provider;
  }

  /// Ensures the runtime for [runtimeId] is initialized and returns its transport.
  Future<RuntimeTransport> acquireTransport(String runtimeId) async {
    final provider = require(runtimeId);
    final existing = provider.transport;
    if (existing != null && provider.status.isReady) {
      return existing;
    }

    final pending = _pending[runtimeId];
    if (pending != null) return pending;

    final future = provider.initialize();
    _pending[runtimeId] = future;
    try {
      return await future;
    } finally {
      if (identical(_pending[runtimeId], future)) {
        _pending.remove(runtimeId);
      }
    }
  }

  /// Disposes all registered runtimes.
  Future<void> disposeAll() async {
    _pending.clear();
    for (final provider in _providers.values) {
      await provider.dispose();
    }
    _providers.clear();
  }
}

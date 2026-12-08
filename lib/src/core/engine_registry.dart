import '../models/media_type.dart';
import 'engine_contract.dart';
import 'errors.dart';

/// Registry managing registered [ExtensionEngine] instances.
class EngineRegistry {
  final Map<String, ExtensionEngine> _engines = {};

  /// Registers an [engine]. Replaces any existing engine with the same [id].
  void register(ExtensionEngine engine) {
    _engines[engine.id] = engine;
  }

  /// Unregisters an engine by [engineId].
  ExtensionEngine? unregister(String engineId) => _engines.remove(engineId);

  /// All registered engines.
  List<ExtensionEngine> get all => List.unmodifiable(_engines.values);

  /// Engines that support the current host platform.
  List<ExtensionEngine> get supported =>
      _engines.values.where((e) => e.isSupportedOnCurrentPlatform).toList();

  /// Finds an engine by [engineId], or returns `null`.
  ExtensionEngine? find(String engineId) => _engines[engineId];

  /// Returns the engine for [engineId] or throws [EngineNotFoundException].
  ExtensionEngine require(String engineId) {
    final engine = _engines[engineId];
    if (engine == null) {
      throw EngineNotFoundException(engineId);
    }
    return engine;
  }

  /// Returns all registered engines supporting [mediaType] on the current platform.
  List<ExtensionEngine> supporting(MediaType mediaType) => _engines.values
      .where(
        (e) =>
            e.isSupportedOnCurrentPlatform &&
            e.supportedMediaTypes.contains(mediaType),
      )
      .toList();
}

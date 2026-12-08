import '../core/errors.dart';
import 'addon_contract.dart';

/// Registry and lifecycle manager for optional [FrameworkAddon]s.
class AddonManager {
  final Map<String, FrameworkAddon> _addons = {};
  AddonContext? _context;

  /// All registered addons.
  List<FrameworkAddon> get all => List.unmodifiable(_addons.values);

  /// Initializes [AddonManager] and all pre-registered addons.
  Future<void> initialize(AddonContext context) async {
    _context = context;
    for (final addon in _addons.values) {
      await addon.initialize(context);
    }
  }

  /// Registers an [addon] (and initializes it if the manager is already active).
  Future<void> register(FrameworkAddon addon) async {
    _addons[addon.id] = addon;
    final ctx = _context;
    if (ctx != null) {
      await addon.initialize(ctx);
    }
  }

  /// Finds an addon by [id], or returns `null`.
  FrameworkAddon? byId(String id) => _addons[id];

  /// Returns the registered addon of type [T] or throws [ExtensionException].
  T get<T extends FrameworkAddon>() {
    for (final addon in _addons.values) {
      if (addon is T) return addon;
    }
    throw ExtensionException('Addon of type $T is not registered');
  }

  /// Checks for updates across all registered addons.
  Future<void> checkForUpdates() async {
    for (final addon in _addons.values) {
      try {
        await addon.checkForUpdate();
      } catch (e) {
        _context?.logger.warning('AddonManager', 'Update check failed for ${addon.id}: $e');
      }
    }
  }

  /// Disposes all registered addons.
  Future<void> dispose() async {
    for (final addon in _addons.values) {
      try {
        await addon.dispose();
      } catch (e) {
        _context?.logger.warning('AddonManager', 'Error disposing ${addon.id}: $e');
      }
    }
    _addons.clear();
    _context = null;
  }
}

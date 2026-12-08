import 'dart:convert';

import '../core/storage.dart';
import '../models/extension_source.dart';

/// Persists configured repositories and cached source catalogs per engine.
class RepositoryStore {
  final ExtensionStorage _storage;
  final String _engineId;

  const RepositoryStore(this._storage, this._engineId);

  String get _reposKey => 'repos_$_engineId';
  String _cacheKey(String suffix) => 'catalog_${_engineId}_$suffix';

  Future<List<ExtensionRepository>> loadRepositories() async {
    final raw = await _storage.getString(_reposKey);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return decoded
          .whereType<Map<dynamic, dynamic>>()
          .map((m) => ExtensionRepository.fromJson(Map<String, dynamic>.from(m)))
          .toList();
    } catch (_) {
      return const [];
    }
  }

  Future<void> saveRepositories(List<ExtensionRepository> repos) async {
    final unique = repos.toSet().toList();
    await _storage.setString(
      _reposKey,
      jsonEncode(unique.map((r) => r.toJson()).toList()),
    );
  }

  Future<List<ExtensionSource>> loadCachedCatalog([String suffix = 'all']) async {
    final raw = await _storage.getString(_cacheKey(suffix));
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return decoded
          .whereType<Map<dynamic, dynamic>>()
          .map((m) => ExtensionSource.fromJson(Map<String, dynamic>.from(m)))
          .toList();
    } catch (_) {
      return const [];
    }
  }

  Future<void> saveCachedCatalog(
    List<ExtensionSource> sources, [
    String suffix = 'all',
  ]) async {
    await _storage.setString(
      _cacheKey(suffix),
      jsonEncode(sources.map((s) => s.toJson()).toList()),
    );
  }

  Future<void> clearCachedCatalog([String suffix = 'all']) async {
    await _storage.remove(_cacheKey(suffix));
  }
}

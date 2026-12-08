import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// Lightweight key-value persistence contract for framework and engine state.
///
/// Consumers may provide their own implementation (e.g. backed by
/// SharedPreferences or SQLite) or rely on the built-in [JsonFileStorage].
abstract interface class ExtensionStorage {
  Future<String?> getString(String key);
  Future<void> setString(String key, String value);
  Future<void> remove(String key);
  Future<void> clear();
}

/// In-memory [ExtensionStorage] suitable for tests and ephemeral sessions.
class MemoryExtensionStorage implements ExtensionStorage {
  final Map<String, String> _data = {};

  @override
  Future<String?> getString(String key) async => _data[key];

  @override
  Future<void> setString(String key, String value) async {
    _data[key] = value;
  }

  @override
  Future<void> remove(String key) async {
    _data.remove(key);
  }

  @override
  Future<void> clear() async {
    _data.clear();
  }
}

/// Simple JSON-file-backed [ExtensionStorage] with atomic writes.
class JsonFileStorage implements ExtensionStorage {
  final File _file;
  Map<String, String>? _cache;
  Future<void> _writeChain = Future.value();

  JsonFileStorage(Directory directory, {String fileName = 'extension_store.json'})
      : _file = File(p.join(directory.path, fileName));

  Future<Map<String, String>> _load() async {
    if (_cache != null) return _cache!;
    if (!await _file.exists()) {
      _cache = {};
      return _cache!;
    }
    try {
      final raw = await _file.readAsString();
      if (raw.trim().isEmpty) {
        _cache = {};
      } else {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          _cache = decoded.map((k, v) => MapEntry(k.toString(), v.toString()));
        } else {
          _cache = {};
        }
      }
    } catch (_) {
      _cache = {};
    }
    return _cache!;
  }

  Future<void> _persist() {
    _writeChain = _writeChain.then((_) async {
      final data = _cache ?? const <String, String>{};
      await _file.parent.create(recursive: true);
      final tmp = File('${_file.path}.tmp');
      await tmp.writeAsString(jsonEncode(data));
      try {
        await tmp.rename(_file.path);
      } on FileSystemException {
        await tmp.copy(_file.path);
        if (await tmp.exists()) await tmp.delete();
      }
    });
    return _writeChain;
  }

  @override
  Future<String?> getString(String key) async {
    final map = await _load();
    return map[key];
  }

  @override
  Future<void> setString(String key, String value) async {
    final map = await _load();
    map[key] = value;
    await _persist();
  }

  @override
  Future<void> remove(String key) async {
    final map = await _load();
    if (map.remove(key) != null) {
      await _persist();
    }
  }

  @override
  Future<void> clear() async {
    _cache = {};
    await _persist();
  }
}

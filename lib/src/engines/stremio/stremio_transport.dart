import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import '../../core/cancellation.dart';
import '../../core/errors.dart';

/// Normalizes a Stremio addon URL to its `.../manifest.json` HTTP endpoint.
///
/// Rejects unsupported transports (`ipfs://`, `ipns://`, legacy `/stremio/v1`)
/// with a clear [FormatException].
Uri normalizeAddonManifestUri(String value) {
  var raw = value.trim();
  if (raw.isEmpty) {
    throw const FormatException('Expected an HTTP manifest URL');
  }
  final lower = raw.toLowerCase();
  if (lower.startsWith('ipfs://') || lower.startsWith('ipns://')) {
    throw const FormatException(
      'IPFS/IPNS Stremio transports are not supported',
    );
  }
  if (lower.startsWith('stremio://')) {
    raw = 'https://${raw.substring('stremio://'.length)}';
  }
  if (!raw.contains('://')) raw = 'https://$raw';
  final uri = Uri.parse(raw);
  if (!{'http', 'https'}.contains(uri.scheme) || uri.host.isEmpty) {
    throw const FormatException('Expected an HTTP manifest URL');
  }
  final path = uri.path.replaceFirst(RegExp(r'/+$'), '');
  if (path.endsWith('/stremio/v1')) {
    throw const FormatException(
      'Legacy Stremio v1/v2 addon transport (/stremio/v1) is not supported',
    );
  }
  return uri
      .replace(
        path: path.endsWith('/manifest.json') ? path : '$path/manifest.json',
      )
      .removeFragment();
}

/// Computes a stable ID for a Stremio addon using its `manifest.id` and origin
/// so updating configuration path segments preserves the installed addon identity.
String stremioSourceId(String manifestId, String manifestUrl) {
  final uri = Uri.parse(manifestUrl);
  final origin = '${uri.scheme}://${uri.authority}';
  final hash = sha256.convert(utf8.encode(origin)).toString().substring(0, 16);
  return '$manifestId@$hash';
}

/// Derives the addon's `/configure` web page URL from its manifest URL.
String stremioConfigureUrl(String manifestUrl) {
  final uri = normalizeAddonManifestUri(manifestUrl);
  final basePath = uri.path.substring(0, uri.path.lastIndexOf('/') + 1);
  return uri.replace(path: '${basePath}configure', query: null).toString();
}

/// Encodes Stremio `extraArgs` path segment (`key=value&key2=value2`).
String encodeStremioExtraArgs(Map<String, String> extras) {
  final entries = extras.entries.where((e) => e.key.isNotEmpty).toList();
  return entries
      .map((e) =>
          '${Uri.encodeComponent(e.key)}=${Uri.encodeComponent(e.value)}')
      .join('&');
}

class _CacheEntry {
  final Map<String, dynamic> data;
  final DateTime expiresAt;
  const _CacheEntry(this.data, this.expiresAt);
  bool get isFresh => DateTime.now().isBefore(expiresAt);
}

/// HTTP transport for Stremio addons with Cache-Control LRU caching,
/// in-flight GET deduplication, payload caps, and cooperative cancellation.
class StremioTransport {
  final http.Client _httpClient;
  final int maxResponseBytes;
  final Duration timeout;
  final int maxCacheEntries;

  final LinkedHashMap<String, _CacheEntry> _cache = LinkedHashMap();
  final Map<String, Future<Map<String, dynamic>>> _inFlight = {};

  StremioTransport(
    this._httpClient, {
    this.maxResponseBytes = 5 * 1024 * 1024,
    this.timeout = const Duration(seconds: 25),
    this.maxCacheEntries = 64,
  });

  Uri buildResourceUri(
    String manifestUrl, {
    required String resource,
    required String type,
    required String id,
    Map<String, String> extras = const {},
  }) {
    final uri = normalizeAddonManifestUri(manifestUrl);
    final basePath = uri.path.substring(0, uri.path.lastIndexOf('/') + 1);
    final encodedType = Uri.encodeComponent(type);
    final encodedId = Uri.encodeComponent(id);
    final extraStr = encodeStremioExtraArgs(extras);
    final tail = extraStr.isEmpty
        ? '$resource/$encodedType/$encodedId.json'
        : '$resource/$encodedType/$encodedId/$extraStr.json';
    return uri.replace(path: '$basePath$tail');
  }

  Future<Map<String, dynamic>> getJson(
    Uri url, {
    CancellationToken? cancellationToken,
    bool cacheable = true,
  }) async {
    cancellationToken?.throwIfCancelled();
    final key = url.toString();

    if (cacheable) {
      final cached = _cache.remove(key);
      if (cached != null && cached.isFresh) {
        _cache[key] = cached;
        return cached.data;
      }
      final existing = _inFlight[key];
      if (existing != null) {
        return _awaitWithCancellation(existing, cancellationToken);
      }
    }

    final future = _fetchJson(url, cacheable: cacheable, cancellationToken: cancellationToken);
    if (cacheable) {
      _inFlight[key] = future;
      future.whenComplete(() => _inFlight.remove(key));
    }
    return _awaitWithCancellation(future, cancellationToken);
  }

  Future<Map<String, dynamic>> _awaitWithCancellation(
    Future<Map<String, dynamic>> future,
    CancellationToken? token,
  ) {
    if (token == null) return future;
    final completer = Completer<Map<String, dynamic>>();
    token.onCancel(() {
      if (!completer.isCompleted) {
        completer.completeError(const ExtensionCancelledException());
      }
    });
    future.then(
      (value) {
        if (!completer.isCompleted) completer.complete(value);
      },
      onError: (Object error, StackTrace st) {
        if (!completer.isCompleted) completer.completeError(error, st);
      },
    );
    return completer.future;
  }

  Future<Map<String, dynamic>> _fetchJson(
    Uri url, {
    required bool cacheable,
    CancellationToken? cancellationToken,
  }) async {
    cancellationToken?.throwIfCancelled();
    final request = http.Request('GET', url);
    final streamed = await _httpClient.send(request).timeout(timeout);
    cancellationToken?.throwIfCancelled();

    if (streamed.statusCode != 200) {
      // Drain body cleanly to avoid leaking sockets.
      unawaited(streamed.stream.drain<void>().catchError((_) {}));
      throw RuntimeExecutionException(
        'Addon request failed (${streamed.statusCode})',
      );
    }

    final contentLength = streamed.contentLength;
    if (contentLength != null && contentLength > maxResponseBytes) {
      unawaited(streamed.stream.drain<void>().catchError((_) {}));
      throw const RuntimeExecutionException('Addon response exceeded size limit');
    }

    final bytes = <int>[];
    await for (final chunk in streamed.stream.timeout(timeout)) {
      cancellationToken?.throwIfCancelled();
      if (bytes.length + chunk.length > maxResponseBytes) {
        throw const RuntimeExecutionException('Addon response exceeded size limit');
      }
      bytes.addAll(chunk);
    }

    final decoded = jsonDecode(utf8.decode(bytes, allowMalformed: true));
    if (decoded is! Map) {
      throw const FormatException('Invalid addon response');
    }
    final map = Map<String, dynamic>.from(decoded);

    if (cacheable) {
      final ttl = _parseCacheMaxAge(streamed.headers['cache-control']);
      if (ttl != null && ttl > Duration.zero) {
        _storeCache(url.toString(), map, ttl);
      }
    }
    return map;
  }

  Duration? _parseCacheMaxAge(String? header) {
    if (header == null || header.isEmpty) return null;
    final lower = header.toLowerCase();
    if (lower.contains('no-store') || lower.contains('no-cache')) return null;
    final match = RegExp(r'max-age=(\d+)').firstMatch(lower);
    if (match == null) return null;
    final seconds = int.tryParse(match.group(1)!);
    if (seconds == null || seconds <= 0) return null;
    // Clamp cache lifetime to avoid holding stale entries indefinitely.
    return Duration(seconds: seconds.clamp(1, 3600));
  }

  void _storeCache(String key, Map<String, dynamic> data, Duration ttl) {
    _cache.remove(key);
    _cache[key] = _CacheEntry(data, DateTime.now().add(ttl));
    while (_cache.length > maxCacheEntries) {
      _cache.remove(_cache.keys.first);
    }
  }

  void clearCache() => _cache.clear();
}

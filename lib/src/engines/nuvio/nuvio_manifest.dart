import 'dart:convert';

import '../../models/media_type.dart';

enum AddonManifestKind { stremio, nuvio, unknown }

/// Distinguishes native Nuvio JS plugin repositories from Stremio-compatible
/// addon manifests so callers reuse [StremioEngine] instead of duplicating it.
AddonManifestKind detectAddonManifestKind(String body) {
  try {
    final decoded = jsonDecode(body);
    if (decoded is List) {
      if (decoded.isEmpty ||
          decoded.any((e) =>
              e is Map &&
              e['id'] != null &&
              (e['filename'] != null || e['sourceUrl'] != null || e['url'] != null))) {
        return AddonManifestKind.nuvio;
      }
      return AddonManifestKind.unknown;
    }
    if (decoded is Map) {
      if (decoded['scrapers'] is List) return AddonManifestKind.nuvio;
      if (decoded['id'] is String &&
          decoded['name'] is String &&
          decoded['resources'] is List) {
        return AddonManifestKind.stremio;
      }
    }
  } catch (_) {}
  return AddonManifestKind.unknown;
}

/// Normalizes a Nuvio repository URL while preserving custom `.json` filenames.
Uri normalizeNuvioManifestUri(String value) {
  var raw = value.trim();
  if (raw.isEmpty) {
    throw const FormatException('Expected an HTTP Nuvio manifest URL');
  }
  final lower = raw.toLowerCase();
  if (lower.startsWith('stremio://')) {
    raw = 'https://${raw.substring('stremio://'.length)}';
  }
  if (!raw.contains('://')) raw = 'https://$raw';
  if (raw.startsWith('https://github.com/') &&
      (raw.contains('/blob/') || raw.contains('/tree/'))) {
    raw = raw
        .replaceFirst(
          'https://github.com/',
          'https://raw.githubusercontent.com/',
        )
        .replaceFirst('/blob/', '/')
        .replaceFirst('/tree/', '/');
  }
  final uri = Uri.parse(raw);
  if (!{'http', 'https'}.contains(uri.scheme) || uri.host.isEmpty) {
    throw const FormatException('Expected an HTTP Nuvio manifest URL');
  }
  final path = uri.path.replaceFirst(RegExp(r'/+$'), '');
  final resolvedPath = path.toLowerCase().endsWith('.json')
      ? path
      : '$path/manifest.json';
  return uri.replace(path: resolvedPath).removeFragment();
}

/// Checks whether a Nuvio scraper supports [platform] based on its
/// `supportedPlatforms` and `disabledPlatforms` lists.
bool nuvioSupportsPlatform(
  Map<dynamic, dynamic> scraper,
  HostPlatform platform,
) {
  Set<String> normalize(dynamic raw) {
    if (raw is! List) return const {};
    return raw
        .whereType<String>()
        .map((s) => s.trim().toLowerCase())
        .where((s) => s.isNotEmpty)
        .toSet();
  }

  final keys = <String>{
    platform.name.toLowerCase(),
    if (platform.isDesktop) 'desktop',
    if (platform == HostPlatform.android || platform == HostPlatform.ios)
      'mobile',
  };

  final disabled = normalize(scraper['disabledPlatforms']);
  if (disabled.any(keys.contains)) return false;

  final supported = normalize(scraper['supportedPlatforms']);
  if (supported.isNotEmpty && !supported.any(keys.contains)) return false;

  return true;
}

List<Map<dynamic, dynamic>> parseNuvioScrapers(String body) {
  final decoded = jsonDecode(body);
  if (decoded is List) {
    return decoded.whereType<Map<dynamic, dynamic>>().toList();
  }
  if (decoded is Map && decoded['scrapers'] is List) {
    return (decoded['scrapers'] as List).whereType<Map<dynamic, dynamic>>().toList();
  }
  throw const FormatException('Invalid Nuvio manifest');
}

import '../../models/media_models.dart';

final _hexHash = RegExp(r'^[a-fA-F0-9]{40}$');

StreamKind _classifyNuvioKind(String url, String? declaredType) {
  final type = declaredType?.trim().toLowerCase() ?? '';
  if (type == 'hls' || type == 'm3u8') return StreamKind.hls;
  if (type == 'dash' || type == 'mpd') return StreamKind.dash;
  if (type == 'torrent' || type == 'magnet') return StreamKind.torrent;
  final lower = url.toLowerCase();
  if (lower.startsWith('magnet:')) return StreamKind.torrent;
  final path = Uri.tryParse(lower)?.path ?? lower;
  if (path.contains('.m3u8')) return StreamKind.hls;
  if (path.contains('.mpd')) return StreamKind.dash;
  return StreamKind.http;
}

Map<String, String> _stringMap(dynamic raw) {
  if (raw is! Map) return const {};
  return {
    for (final entry in raw.entries)
      if (entry.value != null) entry.key.toString(): entry.value.toString(),
  };
}

/// Parses stream objects returned by native Nuvio JS plugins (`getStreams`).
List<VideoStream> parseNuvioStreams(dynamic raw) {
  final list = switch (raw) {
    final List<dynamic> l => l,
    final Map<dynamic, dynamic> m when m['streams'] is List<dynamic> =>
      m['streams'] as List<dynamic>,
    _ => null,
  };
  if (list == null) return const [];
  final out = <VideoStream>[];

  for (final entry in list.whereType<Map<dynamic, dynamic>>()) {
    final rawUrl = entry['url'];
    var url = switch (rawUrl) {
      String s => s.trim(),
      Map<dynamic, dynamic> m => (m['url']?.toString() ?? '').trim(),
      _ => '',
    };
    if (url.startsWith('//')) {
      url = 'https:$url';
    }

    final infoHash = entry['infoHash']?.toString().trim();
    if (url.isEmpty && infoHash != null && _hexHash.hasMatch(infoHash)) {
      url = 'magnet:?xt=urn:btih:${infoHash.toLowerCase()}';
    }
    final uri = Uri.tryParse(url);
    if (uri == null || !{'http', 'https', 'magnet'}.contains(uri.scheme)) {
      continue;
    }

    final headers = _stringMap(entry['headers']);
    final hints = entry['behaviorHints'] is Map
        ? entry['behaviorHints'] as Map<dynamic, dynamic>
        : const <dynamic, dynamic>{};
    final clearKeysRaw = hints['clearKeys'] ?? entry['clearKeys'];
    final clearKeys = clearKeysRaw is String
        ? clearKeysRaw
        : (clearKeysRaw is Map
            ? clearKeysRaw.entries.map((e) => '${e.key}:${e.value}').join(',')
            : null);

    final subtitles = <MediaTrack>[];
    if (entry['subtitles'] is List) {
      for (final sub
          in (entry['subtitles'] as List).whereType<Map<dynamic, dynamic>>()) {
        final subUrl = sub['url']?.toString().trim() ?? '';
        final subUri = Uri.tryParse(subUrl);
        if (subUri == null || !{'http', 'https'}.contains(subUri.scheme))
          continue;
        final lang = (sub['language'] ?? sub['lang'])?.toString();
        final label =
            (sub['name'] ?? sub['label'] ?? lang ?? 'Subtitle').toString();
        subtitles.add(
          MediaTrack(
            url: subUrl,
            label: label,
            lang: lang,
            id: sub['id']?.toString(),
            headers: _stringMap(sub['headers']),
          ),
        );
      }
    }

    final kind = _classifyNuvioKind(url, entry['type']?.toString());
    final quality = (entry['quality'] ?? entry['name'] ?? 'Default').toString();
    final title = (entry['title'] ?? entry['name'])?.toString();

    out.add(
      VideoStream(
        url: url,
        quality: quality,
        name: entry['name']?.toString(),
        title: title,
        description: entry['description']?.toString() ?? title,
        headers: headers,
        subtitles: subtitles,
        kind: kind,
        requiresProxy: headers.isNotEmpty && hints['notWebReady'] == true,
        size: entry['size']?.toString(),
        language: entry['language']?.toString(),
        provider: entry['provider']?.toString(),
        seeders: int.tryParse('${entry['seeders']}'),
        peers: int.tryParse('${entry['peers']}'),
        infoHash: infoHash,
        clearKeys: clearKeys,
      ),
    );
  }
  return out;
}

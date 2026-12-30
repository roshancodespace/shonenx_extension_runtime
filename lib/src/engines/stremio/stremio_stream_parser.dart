import '../../models/media_models.dart';
import 'stremio_models.dart';

final _sha1Hex = RegExp(r'^[a-fA-F0-9]{40}$');
final _sha1Base32 = RegExp(r'^[a-zA-Z2-7]{32}$');

/// Parses Stremio `subtitles` objects from a stream or subtitle response.
List<MediaTrack> parseStremioSubtitles(dynamic raw) {
  final tracks = <MediaTrack>[];
  for (final track in mapList(raw)) {
    final url = track['url']?.toString() ?? '';
    final uri = Uri.tryParse(url);
    if (uri == null || !{'http', 'https'}.contains(uri.scheme)) continue;

    final lang = (track['lang'] ?? track['language'])?.toString();
    final label =
        (track['label'] ?? track['name'] ?? lang ?? 'Subtitle').toString();
    final rawHeaders = track['headers'];
    final headers = rawHeaders is Map
        ? rawHeaders.map((k, v) => MapEntry(k.toString(), v.toString()))
        : const <String, String>{};

    tracks.add(
      MediaTrack(
        url: url,
        label: label,
        lang: lang,
        id: track['id']?.toString(),
        headers: headers,
      ),
    );
  }
  return tracks;
}

StreamKind _classifyHttpUrl(String url) {
  final lower = url.toLowerCase();
  if (lower.startsWith('magnet:')) return StreamKind.torrent;
  final path = Uri.tryParse(lower)?.path ?? lower;
  if (path.endsWith('.m3u8') || path.contains('.m3u8')) return StreamKind.hls;
  if (path.endsWith('.mpd') || path.contains('.mpd')) return StreamKind.dash;
  return StreamKind.http;
}

Map<String, String> _stringMap(dynamic raw) {
  if (raw is! Map) return const {};
  return {
    for (final entry in raw.entries)
      if (entry.value != null) entry.key.toString(): entry.value.toString(),
  };
}

/// Parses official Stremio `Stream` objects including HTTP, HLS, DASH,
/// BitTorrent (`infoHash`/`sources`/`fileIdx`), YouTube (`ytId`), external
/// URLs, archive/usenet markers, and `behaviorHints`.
List<VideoStream> parseStremioStreams(dynamic raw) {
  final result = <VideoStream>[];
  for (final stream in mapList(raw)) {
    final hints = stream['behaviorHints'] is Map
        ? stream['behaviorHints'] as Map<dynamic, dynamic>
        : const <dynamic, dynamic>{};
    final proxy = hints['proxyHeaders'] is Map
        ? hints['proxyHeaders'] as Map<dynamic, dynamic>
        : const <dynamic, dynamic>{};
    final requestHeaders = <String, String>{};
    for (final entry in [
      ..._stringMap(stream['headers']).entries,
      ..._stringMap(proxy['request']).entries,
    ]) {
      requestHeaders.removeWhere(
          (key, _) => key.toLowerCase() == entry.key.toLowerCase());
      requestHeaders[entry.key] = entry.value;
    }
    final responseHeaders = _stringMap(proxy['response']);

    final name = stream['name']?.toString();
    final description = (stream['description'] ?? stream['title'])?.toString();
    final quality = (stream['quality'] ?? name ?? 'Default').toString();
    final notWebReady = hints['notWebReady'] == true;
    final fileIdx = int.tryParse('${stream['fileIdx']}');
    final videoSize = int.tryParse('${hints['videoSize']}');
    final subtitles = parseStremioSubtitles(stream['subtitles']);
    final countryWhitelist = stringList(hints['countryWhitelist']);

    var url = stream['url']?.toString().trim() ?? '';
    final infoHash = stream['infoHash']?.toString().trim();
    final ytId = stream['ytId']?.toString().trim();
    final externalUrl = stream['externalUrl']?.toString().trim();

    StreamKind kind;
    if (url.isNotEmpty) {
      final uri = Uri.tryParse(url);
      if (uri == null ||
          !{'http', 'https', 'magnet', 'rtmp', 'ftp'}.contains(uri.scheme)) {
        continue;
      }
      kind = _classifyHttpUrl(url);
      final contentType = responseHeaders.entries
          .where((entry) => entry.key.toLowerCase() == 'content-type')
          .map((entry) => entry.value.toLowerCase())
          .firstOrNull;
      if (kind == StreamKind.http && contentType != null) {
        if (contentType.contains('mpegurl')) kind = StreamKind.hls;
        if (contentType.contains('dash+xml')) kind = StreamKind.dash;
      }
    } else if (infoHash != null &&
        (_sha1Hex.hasMatch(infoHash) || _sha1Base32.hasMatch(infoHash))) {
      final normalizedHash = _sha1Hex.hasMatch(infoHash)
          ? infoHash.toLowerCase()
          : infoHash.toUpperCase();
      final sources = stringList(stream['sources']);
      final trackers = sources
          .where((s) => s.startsWith('tracker:'))
          .map((t) => '&tr=${Uri.encodeComponent(t.substring(8))}')
          .join();
      final indexPart = fileIdx != null && fileIdx >= 0 ? '&so=$fileIdx' : '';
      url = 'magnet:?xt=urn:btih:$normalizedHash$trackers$indexPart';
      kind = StreamKind.torrent;
    } else if (ytId != null && ytId.isNotEmpty) {
      url = 'https://www.youtube.com/watch?v=${Uri.encodeComponent(ytId)}';
      kind = StreamKind.youtube;
    } else if (externalUrl != null && externalUrl.isNotEmpty) {
      final uri = Uri.tryParse(externalUrl);
      if (uri == null || !{'http', 'https'}.contains(uri.scheme)) continue;
      url = externalUrl;
      kind = StreamKind.external;
    } else if (stream['nzbUrl'] is String &&
        (stream['nzbUrl'] as String).isNotEmpty) {
      url = stream['nzbUrl'] as String;
      kind = StreamKind.usenet;
    } else if (_hasArchiveUrls(stream)) {
      url = _firstArchiveUrl(stream) ?? '';
      kind = StreamKind.archive;
    } else {
      continue;
    }

    final requiresProxy = (kind == StreamKind.http ||
            kind == StreamKind.hls ||
            kind == StreamKind.dash) &&
        (requestHeaders.isNotEmpty && notWebReady);

    result.add(
      VideoStream(
        url: url,
        quality: quality,
        name: name,
        title: stream['title']?.toString() ?? name ?? description,
        description: description,
        headers: requestHeaders,
        responseHeaders: responseHeaders,
        subtitles: subtitles,
        kind: kind,
        requiresProxy: requiresProxy,
        size: stream['size']?.toString(),
        language: stream['language']?.toString(),
        provider: stream['provider']?.toString(),
        seeders: int.tryParse('${stream['seeders']}'),
        peers: int.tryParse('${stream['peers']}'),
        infoHash: infoHash,
        fileIdx: fileIdx,
        fileMustInclude: stream['fileMustInclude']?.toString(),
        bingeGroup: hints['bingeGroup']?.toString(),
        countryWhitelist: countryWhitelist,
        videoHash: hints['videoHash']?.toString(),
        videoSize: videoSize,
        filename: hints['filename']?.toString(),
        clearKeys: hints['clearKeys']?.toString(),
        externalUrl: externalUrl,
        ytId: ytId,
      ),
    );
  }
  return result;
}

const _archiveKeys = [
  'rarUrls',
  'zipUrls',
  '7zipUrls',
  'tgzUrls',
  'tarUrls',
];

bool _hasArchiveUrls(Map<dynamic, dynamic> stream) =>
    _archiveKeys.any((key) => mapList(stream[key]).isNotEmpty);

String? _firstArchiveUrl(Map<dynamic, dynamic> stream) {
  for (final key in _archiveKeys) {
    final entries = mapList(stream[key]);
    if (entries.isNotEmpty) {
      final url = entries.first['url']?.toString();
      if (url != null && url.isNotEmpty) return url;
    }
  }
  return null;
}

import 'dart:convert';

import '../core/errors.dart';
import '../models/media_models.dart';

/// Maps JSON payloads from Tachiyomi/Mihon/Aniyomi JVM runtimes to framework models.
class TachiyomiModelMapper {
  const TachiyomiModelMapper._();

  /// Normalizes a media or episode URL relative to [baseUrl].
  static String sanitizeUrl(String? raw, {String? baseUrl}) {
    if (raw == null || raw.trim().isEmpty) return '';
    var url = raw.trim();
    final base = (baseUrl ?? '').trim().replaceAll(RegExp(r'/+$'), '');
    if (base.isNotEmpty && url.startsWith(base)) {
      url = url.substring(base.length);
    }
    if (url.startsWith('//')) return 'https:$url';
    return url;
  }

  static Map<String, dynamic> decodeMap(dynamic raw) {
    if (raw is Map<String, dynamic>) return raw;
    if (raw is Map) return Map<String, dynamic>.from(raw);
    if (raw is String && raw.isNotEmpty) {
      final decoded = jsonDecode(raw);
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    }
    return const {};
  }

  static List<dynamic> decodeList(dynamic raw) {
    if (raw is Map && raw['error'] != null) {
      throw RuntimeExecutionException.fromRemote(raw['error'].toString());
    }
    if (raw is List) return raw;
    if (raw is String && raw.isNotEmpty) {
      final decoded = jsonDecode(raw);
      if (decoded is Map && decoded['error'] != null) {
        throw RuntimeExecutionException.fromRemote(decoded['error'].toString());
      }
      if (decoded is List) return decoded;
    }
    return const [];
  }

  static void _throwIfErrorMap(Map<String, dynamic> map) {
    final err = map['error'];
    if (err != null && err.toString().trim().isNotEmpty) {
      throw RuntimeExecutionException.fromRemote(err.toString());
    }
  }

  static MediaPage parseMediaPage(dynamic raw) {
    final map = decodeMap(raw);
    _throwIfErrorMap(map);
    final list = (map['list'] ?? map['mangas'] ?? map['animes'] ?? const []) as List<dynamic>;
    final items = list
        .whereType<Map<dynamic, dynamic>>()
        .map((e) => parseMediaItem(Map<String, dynamic>.from(e)))
        .toList();
    return MediaPage(
      items: items,
      hasNextPage: map['hasNextPage'] as bool? ?? false,
    );
  }

  static MediaItem parseMediaItem(Map<String, dynamic> map) {
    final rawGenre = map['genre'];
    final genres = switch (rawGenre) {
      List<dynamic> l =>
        l.map((e) => e.toString()).where((e) => e.isNotEmpty).toList(),
      String s => s
          .split(',')
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList(),
      _ => const <String>[],
    };
    final statusInt = map['status'] is int ? map['status'] as int : 0;
    final status = (statusInt >= 0 && statusInt < MediaStatus.values.length)
        ? MediaStatus.values[statusInt]
        : MediaStatus.unknown;

    return MediaItem(
      url: map['url']?.toString() ?? '',
      title: map['title']?.toString() ?? '',
      coverUrl: (map['thumbnail_url'] ?? map['cover'])?.toString(),
      description: map['description']?.toString(),
      author: map['author']?.toString(),
      artist: map['artist']?.toString(),
      genres: genres,
      status: status,
    );
  }

  static MediaDetail parseMediaDetail(dynamic raw) {
    final map = decodeMap(raw);
    _throwIfErrorMap(map);
    final item = parseMediaItem(map);
    final rawEpisodes = (map['episodes'] ?? map['chapters'] ?? const []) as List<dynamic>;
    final episodes = rawEpisodes.whereType<Map<dynamic, dynamic>>().map((e) {
      final ep = Map<String, dynamic>.from(e);
      final numRaw =
          ep['episode_number'] ?? ep['chapter_number'] ?? ep['episodeNumber'];
      final seasonRaw = ep['season'] ?? ep['season_number'];
      final parsedSeason = seasonRaw is num
          ? seasonRaw.toInt()
          : (seasonRaw != null ? int.tryParse('$seasonRaw') : null);
      final dateRaw = ep['date_upload'] ?? ep['dateUpload'];
      final parsedDate = dateRaw is int
          ? dateRaw
          : (dateRaw != null ? int.tryParse('$dateRaw') : null);
      final rawScanlator =
          (ep['scanlator'] ?? ep['episodeGroup'])?.toString().trim();
      return MediaEpisode(
        url: ep['url']?.toString() ?? '',
        name: ep['name']?.toString() ?? '',
        number: numRaw is num
            ? numRaw.toDouble()
            : (numRaw != null ? double.tryParse('$numRaw') : null),
        season: (parsedSeason != null && parsedSeason > 0) ? parsedSeason : null,
        dateUpload: parsedDate,
        scanlator: (rawScanlator != null && rawScanlator.isNotEmpty)
            ? rawScanlator
            : null,
        description: ep['description']?.toString(),
      );
    }).toList();

    return MediaDetail(item: item, episodes: episodes);
  }

  static List<PageImage> parsePageList(dynamic raw) {
    final list = decodeList(raw);
    final pages = <PageImage>[];
    for (var i = 0; i < list.length; i++) {
      final entry = list[i];
      if (entry is! Map) continue;
      final map = Map<String, dynamic>.from(entry);
      final headersRaw = map['headers'];
      final headers = headersRaw is Map
          ? headersRaw.map((k, v) => MapEntry(k.toString(), v.toString()))
          : const <String, String>{};
      pages.add(
        PageImage(
          index: map['index'] is int ? map['index'] as int : i,
          url: map['url']?.toString() ?? '',
          imageUrl: map['imageUrl']?.toString(),
          headers: headers,
        ),
      );
    }
    return pages;
  }

  static VideoStream parseVideoStream(Map<String, dynamic> map) {
    final headersRaw = map['headers'];
    final headers = headersRaw is Map
        ? headersRaw.map((k, v) => MapEntry(k.toString(), v.toString()))
        : const <String, String>{};

    List<MediaTrack> parseTracks(dynamic raw) {
      if (raw is! List) return const [];
      return raw.whereType<Map<dynamic, dynamic>>().map((t) {
        return MediaTrack(
          url: (t['url'] ?? t['file'] ?? '').toString().trim(),
          label: (t['label'] ?? t['lang'] ?? 'Track').toString().trim(),
          lang: t['lang']?.toString(),
        );
      }).where((t) => t.url.isNotEmpty).toList();
    }

    return VideoStream(
      url: (map['videoUrl'] ?? map['url'] ?? '').toString(),
      quality: (map['quality'] ?? 'Default').toString(),
      title: map['title']?.toString(),
      headers: headers,
      subtitles: parseTracks(map['subtitles']),
      audios: parseTracks(map['audios']),
    );
  }

  static List<VideoStream> parseVideoList(dynamic raw) {
    return decodeList(raw)
        .whereType<Map<dynamic, dynamic>>()
        .map((m) => parseVideoStream(Map<String, dynamic>.from(m)))
        .where((v) => v.url.isNotEmpty)
        .toList();
  }

  static List<SourcePreference> parsePreferences(dynamic raw) {
    return decodeList(raw).whereType<Map<dynamic, dynamic>>().map((entry) {
      final map = Map<String, dynamic>.from(entry);
      final entriesRaw = map['entries'] as List<dynamic>? ?? const [];
      final valuesRaw = map['entryValues'] as List<dynamic>? ?? const [];
      return SourcePreference(
        key: map['key']?.toString() ?? '',
        title: map['title']?.toString() ?? '',
        summary: map['summary']?.toString(),
        type: map['type']?.toString() ?? 'unknown',
        value: map['value'],
        defaultValue: map['defaultValue'],
        entries: entriesRaw.map((e) => e.toString()).toList(),
        entryValues: valuesRaw.map((e) => e.toString()).toList(),
        raw: map,
      );
    }).toList();
  }
}

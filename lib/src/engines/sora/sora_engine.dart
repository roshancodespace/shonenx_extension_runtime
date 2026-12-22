import 'dart:convert';
import 'dart:io';

import '../../core/cancellation.dart';
import '../../core/engine_context.dart';
import '../../core/engine_contract.dart';
import '../../core/errors.dart';
import '../../models/extension_source.dart';
import '../../models/media_models.dart';
import '../../models/media_type.dart';
import '../shared/js_catalog_engine.dart';

/// Extension engine for **Sora** JavaScript modules (`scriptUrl` / `.js`).
///
/// Executes via [QuickJsRuntimeProvider] on all platforms including iOS.
class SoraEngine extends JsCatalogEngine {
  static const String engineId = 'sora';

  @override
  String get id => engineId;

  @override
  String get displayName => 'Sora';

  @override
  String? get iconUrl => 'https://static.everythingmoe.com/icons/sora.png';

  @override
  Set<MediaType> get supportedMediaTypes => const {
        MediaType.anime,
        MediaType.manga,
        MediaType.novel,
        MediaType.video,
      };

  @override
  List<ExtensionSource> parseCatalog(String body, String repoUrl) =>
      parseRepositoryJson(body, repoUrl);

  @override
  ExtensionSession createSession(ExtensionSource source, EngineContext context, File scriptFile) =>
      SoraSession(source: source, context: context, scriptFile: scriptFile);

  /// Parses Sora JSON repository payloads (list, single object, or map of modules).
  static List<ExtensionSource> parseRepositoryJson(String body, String repoUrl) {
    final decoded = jsonDecode(body);
    final Iterable<Map<dynamic, dynamic>> items;
    if (decoded is List) {
      items = decoded.whereType<Map<dynamic, dynamic>>();
    } else if (decoded is Map<dynamic, dynamic>) {
      if (decoded['modules'] is List) {
        items = (decoded['modules'] as List).whereType<Map<dynamic, dynamic>>();
      } else if (decoded.containsKey('sourceName')) {
        items = [decoded];
      } else {
        items = decoded.values.whereType<Map<dynamic, dynamic>>();
      }
    } else {
      return const [];
    }

    return items.where((raw) => raw['sourceName'] != null &&
        (raw['scriptUrl'] != null || raw['scriptURL'] != null)).map((raw) {
      final map = Map<String, dynamic>.from(raw);
      final name = map['sourceName']?.toString() ?? 'Unknown';
      final rawType = (map['type'] ?? '').toString().toLowerCase();
      final mediaType = switch (rawType) {
        _ when rawType.contains('manga') => MediaType.manga,
        _ when rawType.contains('novel') => MediaType.novel,
        _
            when rawType.contains('video') ||
                rawType.contains('movie') ||
                rawType.contains('tv') ||
                rawType.contains('series') ||
                rawType.contains('drama') ||
                rawType.contains('show') =>
          MediaType.video,
        _ => MediaType.anime,
      };
      final rawScript = (map['scriptUrl'] ?? map['scriptURL'])?.toString();
      final scriptUrl = rawScript == null ? null : Uri.parse(repoUrl).resolve(rawScript).toString();
      return ExtensionSource(
        id: '$name@$repoUrl',
        engineId: engineId,
        name: name,
        mediaType: mediaType,
        lang: map['language']?.toString() ?? 'all',
        version: map['version']?.toString() ?? '1.0.0',
        baseUrl: map['baseUrl']?.toString(),
        iconUrl: (map['iconUrl'] ?? map['iconURL'])?.toString(),
        repoUrl: repoUrl,
        packageUrl: scriptUrl,
        supportsPopular: false,
        supportsLatest: false,
        metadata: {
          if (scriptUrl != null) 'scriptUrl': scriptUrl,
        },
      );
    }).toList();
  }

}

/// Execution session for an installed Sora JS module.
class SoraSession extends JsModuleSession {
  SoraSession({required super.source, required super.context, required super.scriptFile});

  @override
  Future<MediaPage> search(
    String query,
    int page, {
    List<dynamic> filters = const [],
    CancellationToken? cancellationToken,
  }) async {
    final raw = await call(
      'searchResults',
      [query, page, filters],
      cancellationToken: cancellationToken,
    );
    if (raw is! List) return const MediaPage(items: []);
    final items = raw.whereType<Map<dynamic, dynamic>>().map((e) {
      final map = Map<String, dynamic>.from(e);
      return MediaItem(
        title: map['title']?.toString() ?? '',
        url: (map['href'] ?? map['id'] ?? '').toString(),
        coverUrl: (map['image'] ?? map['imageURL'])?.toString(),
      );
    }).toList();
    return MediaPage(items: items);
  }

  @override
  Future<MediaPage> getPopular(
    int page, {
    CancellationToken? cancellationToken,
  }) =>
      search('', page, cancellationToken: cancellationToken);

  @override
  Future<MediaPage> getLatest(
    int page, {
    CancellationToken? cancellationToken,
  }) =>
      search('', page, cancellationToken: cancellationToken);

  @override
  Future<MediaDetail> getDetail(
    MediaItem item, {
    CancellationToken? cancellationToken,
  }) async {
    final epMethod =
        source.mediaType == MediaType.manga || source.mediaType == MediaType.novel
            ? 'extractChapters'
            : 'extractEpisodes';
    final rawEps = await call(
      epMethod,
      [item.url],
      cancellationToken: cancellationToken,
    );
    final episodes = _parseEpisodes(rawEps);

    var updatedItem = item;
    try {
      final rawDetails = await call(
        'extractDetails',
        [item.url],
        cancellationToken: cancellationToken,
      );
      Map<String, dynamic>? detailMap;
      if (rawDetails is List && rawDetails.isNotEmpty && rawDetails.first is Map) {
        detailMap = Map<String, dynamic>.from(rawDetails.first as Map);
      } else if (rawDetails is Map) {
        detailMap = Map<String, dynamic>.from(rawDetails);
      }
      if (detailMap != null) {
        updatedItem = MediaItem(
          url: item.url,
          title: item.title,
          coverUrl: item.coverUrl,
          description: detailMap['description']?.toString() ?? item.description,
          author: detailMap['author']?.toString() ?? item.author,
          artist: detailMap['artist']?.toString() ?? item.artist,
        );
      }
    } catch (_) {}

    return MediaDetail(item: updatedItem, episodes: episodes);
  }

  List<MediaEpisode> _parseEpisodes(dynamic raw) {
    if (raw is! List) return const [];
    return raw.whereType<Map<dynamic, dynamic>>().map((e) {
      final map = Map<String, dynamic>.from(e);
      final numRaw = map['number'] ?? map['chapter'];
      return MediaEpisode(
        url: (map['href'] ?? map['id'] ?? '').toString(),
        name: map['title']?.toString() ?? 'Episode ${numRaw ?? ''}',
        number: numRaw is num
            ? numRaw.toDouble()
            : (numRaw != null ? double.tryParse('$numRaw') : null),
      );
    }).toList();
  }

  @override
  Future<List<PageImage>> getPageList(
    MediaEpisode episode, {
    CancellationToken? cancellationToken,
  }) async {
    final raw = await call(
      'extractImages',
      [episode.url],
      cancellationToken: cancellationToken,
    );
    if (raw is! List) return const [];
    final pages = <PageImage>[];
    for (var i = 0; i < raw.length; i++) {
      final entry = raw[i];
      if (entry is String && entry.isNotEmpty) {
        pages.add(PageImage(index: i, url: entry, imageUrl: entry));
      }
    }
    return pages;
  }

  @override
  Future<String> getChapterText(
    MediaEpisode episode, {
    CancellationToken? cancellationToken,
  }) async {
    final raw = await call(
      'extractText',
      [episode.url],
      cancellationToken: cancellationToken,
    );
    if (raw is! String || raw.trim().isEmpty) {
      throw const RuntimeExecutionException('No readable novel chapter text found.');
    }
    return raw;
  }

  Map<String, String> _headers(dynamic raw) => raw is Map
      ? raw.map((key, value) => MapEntry(key.toString(), value.toString()))
      : const {};

  @override
  Future<List<VideoStream>> getVideoList(
    MediaEpisode episode, {
    CancellationToken? cancellationToken,
  }) async {
    final raw = await call(
      'extractStreamUrl',
      [episode.url],
      cancellationToken: cancellationToken,
    );
    if (raw == null) return const [];
    if (raw is String && raw.isNotEmpty) {
      return [VideoStream(url: raw, quality: 'Default')];
    }
    if (raw is Map) {
      final tracks = (raw['subtitles'] is List ? raw['subtitles'] as List : const [])
          .whereType<Map<dynamic, dynamic>>()
          .map((track) => MediaTrack(
            url: (track['url'] ?? track['file'] ?? '').toString(),
            label: (track['label'] ?? track['language'] ?? 'Subtitle').toString(),
          )).where((track) => track.url.isNotEmpty).toList();
      final streams = raw['streams'];
      if (streams is List) {
        return streams.whereType<Map<dynamic, dynamic>>().map((s) {
          final map = Map<String, dynamic>.from(s);
          return VideoStream(
            url: (map['streamUrl'] ?? map['url'] ?? '').toString(),
            quality: (map['title'] ?? map['quality'] ?? 'Default').toString(),
            headers: _headers(map['headers'] ?? raw['headers']),
            subtitles: tracks,
          );
        }).where((v) => v.url.isNotEmpty).toList();
      }
      final single = (raw['streamUrl'] ?? raw['stream'] ?? raw['url'] ?? '').toString();
      if (single.isNotEmpty) {
        return [VideoStream(url: single, quality: 'Default', headers: _headers(raw['headers']), subtitles: tracks)];
      }
    }
    return const [];
  }
}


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
import '../../runtime/js/lnreader_host.dart';

/// LNReader's JSON plugin catalog and CommonJS novel plugin contract.
class LnReaderEngine extends JsCatalogEngine {
  @override
  String get id => 'lnreader';

  @override
  String get displayName => 'LNReader';

  @override
  Set<MediaType> get supportedMediaTypes => const {MediaType.novel};

  @override
  List<ExtensionSource> parseCatalog(String body, String repoUrl) {
    final raw = jsonDecode(body);
    if (raw is! List)
      throw const FormatException('Expected LNReader plugin list');
    return [
      for (final entry in raw.whereType<Map<dynamic, dynamic>>())
        if (entry['id'] is String &&
            entry['name'] is String &&
            entry['url'] is String)
          ExtensionSource(
            id: entry['id'] as String,
            engineId: id,
            name: entry['name'] as String,
            mediaType: MediaType.novel,
            lang: entry['lang']?.toString() ?? 'all',
            version: entry['version']?.toString() ?? '0',
            baseUrl: entry['site']?.toString(),
            iconUrl: entry['iconUrl']?.toString(),
            repoUrl: repoUrl,
            packageUrl:
                Uri.parse(repoUrl).resolve(entry['url'] as String).toString(),
          ),
    ];
  }

  @override
  ExtensionSession createSession(
    ExtensionSource source,
    EngineContext context,
    File scriptFile,
  ) =>
      LnReaderSession(source: source, context: context, scriptFile: scriptFile);
}

class LnReaderSession extends JsModuleSession {
  LnReaderSession(
      {required super.source,
      required super.context,
      required super.scriptFile});

  @override
  String adaptCode(String code) => buildLnReaderModule(source.uniqueKey, code);

  MediaItem _item(Map<dynamic, dynamic> raw) => MediaItem(
        url: raw['path']?.toString() ?? '',
        title: raw['name']?.toString() ?? '',
        coverUrl: raw['cover']?.toString(),
        description: raw['summary']?.toString(),
        author: raw['author']?.toString(),
        artist: raw['artist']?.toString(),
        genres: (raw['genres']?.toString() ?? '')
            .split(',')
            .map((s) => s.trim())
            .where((s) => s.isNotEmpty)
            .toList(),
      );

  MediaPage _page(dynamic raw) {
    if (raw is! List)
      throw const RuntimeExecutionException('Invalid LNReader novel list');
    final items = raw
        .whereType<Map<dynamic, dynamic>>()
        .map(_item)
        .where((item) => item.url.isNotEmpty)
        .toList();
    return MediaPage(items: items, hasNextPage: items.isNotEmpty);
  }

  @override
  Future<MediaPage> search(
    String query,
    int page, {
    List<dynamic> filters = const [],
    CancellationToken? cancellationToken,
  }) async =>
      _page(await call('searchNovels', [query, page],
          cancellationToken: cancellationToken));

  @override
  Future<MediaPage> getPopular(int page,
          {CancellationToken? cancellationToken}) async =>
      _page(await call('popularNovels', [page, false],
          cancellationToken: cancellationToken));

  @override
  Future<MediaPage> getLatest(int page,
          {CancellationToken? cancellationToken}) async =>
      _page(await call('popularNovels', [page, true],
          cancellationToken: cancellationToken));

  @override
  Future<MediaDetail> getDetail(MediaItem item,
      {CancellationToken? cancellationToken}) async {
    final raw = await call('parseNovel', [item.url],
        cancellationToken: cancellationToken);
    if (raw is! Map)
      throw const RuntimeExecutionException('Invalid LNReader novel details');
    final chapters = <Map<dynamic, dynamic>>[
      if (raw['chapters'] is List)
        ...(raw['chapters'] as List).whereType<Map<dynamic, dynamic>>(),
    ];
    final totalPages = int.tryParse('${raw['totalPages']}') ?? 1;
    for (var page = 2; page <= totalPages; page++) {
      cancellationToken?.throwIfCancelled();
      final next = await call('parsePage', [item.url, '$page'],
          cancellationToken: cancellationToken);
      if (next is Map && next['chapters'] is List) {
        chapters.addAll(
            (next['chapters'] as List).whereType<Map<dynamic, dynamic>>());
      }
    }
    final details = _item(raw);
    return MediaDetail(
      item: MediaItem(
        url: item.url,
        title: details.title.isEmpty ? item.title : details.title,
        coverUrl: details.coverUrl ?? item.coverUrl,
        description: details.description,
        author: details.author,
        artist: details.artist,
        genres: details.genres,
      ),
      episodes: [
        for (final chapter in chapters)
          if (chapter['path'] != null)
            MediaEpisode(
              url: chapter['path'].toString(),
              name: chapter['name']?.toString() ?? '',
              number: double.tryParse('${chapter['chapterNumber']}'),
              dateUpload: DateTime.tryParse('${chapter['releaseTime']}')
                  ?.millisecondsSinceEpoch,
            ),
      ],
    );
  }

  @override
  Future<String> getChapterText(MediaEpisode episode,
      {CancellationToken? cancellationToken}) async {
    final result = await call('parseChapter', [episode.url],
        cancellationToken: cancellationToken);
    if (result is! String || result.trim().isEmpty) {
      throw const RuntimeExecutionException(
          'No readable LNReader chapter text');
    }
    return result;
  }
}

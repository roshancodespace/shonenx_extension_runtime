import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../models/extension_source.dart';
import '../models/media_type.dart';

/// Parsed entry from a Tachiyomi/Mihon/Aniyomi repository index.
class RepoExtensionEntry {
  final String id;
  final String name;
  final String pkgName;
  final String? apkName;
  final String lang;
  final String version;
  final bool isNsfw;
  final MediaType mediaType;
  final String repoUrl;
  final String iconUrl;
  final String? apkUrl;

  const RepoExtensionEntry({
    required this.id,
    required this.name,
    required this.pkgName,
    required this.lang,
    required this.version,
    required this.isNsfw,
    required this.mediaType,
    required this.repoUrl,
    required this.iconUrl,
    this.apkName,
    this.apkUrl,
  });

  ExtensionSource toExtensionSource({required String engineId}) {
    return ExtensionSource(
      id: id.isNotEmpty ? id : pkgName,
      engineId: engineId,
      name: name,
      mediaType: mediaType,
      lang: lang,
      version: version,
      iconUrl: iconUrl,
      repoUrl: repoUrl,
      packageUrl: apkUrl,
      isNsfw: isNsfw,
      metadata: {
        'pkgName': pkgName,
        if (apkName != null) 'apkName': apkName,
      },
    );
  }
}

/// Fetches and parses Tachiyomi/Mihon/Aniyomi repository indexes
/// (`index.min.json`, `index.json`, `.pb`, `.pb.gz`).
class TachiyomiRepoParser {
  final http.Client _client;

  const TachiyomiRepoParser(this._client);

  /// Normalizes a user-provided repository URL into its index URL.
  static String normalizeIndexUrl(String repoUrl) {
    final trimmed = repoUrl.trim().replaceAll(RegExp(r'/+$'), '');
    if (trimmed.endsWith('.json') ||
        trimmed.endsWith('.pb') ||
        trimmed.endsWith('.pb.gz')) {
      return trimmed;
    }
    return '$trimmed/index.min.json';
  }

  /// Derives a jsDelivr CDN fallback URL for GitHub raw URLs.
  static String? cdnFallbackUrl(String repoUrl) {
    try {
      final stripped = repoUrl
          .replaceFirst(RegExp(r'^https?://'), '')
          .replaceAll(RegExp(r'/+$'), '');
      final parts = stripped.split('/').where((p) => p.isNotEmpty).toList();
      if (parts.length < 3 || parts[0] != 'raw.githubusercontent.com') {
        return null;
      }
      final owner = parts[1];
      final repo = parts[2];
      final branch = parts.length > 3 ? parts[3] : 'main';
      final path = parts.skip(4).join('/');
      final base = 'https://gcore.jsdelivr.net/gh/$owner/$repo@$branch';
      return path.isEmpty ? base : '$base/$path';
    } catch (_) {
      return null;
    }
  }

  /// Fetches and parses entries from [repoUrl].
  ///
  /// [prefixes] maps name prefixes (e.g. `'Aniyomi: '`, `'Tachiyomi: '`) to [MediaType].
  Future<List<RepoExtensionEntry>> fetchEntries(
    String repoUrl, {
    required Map<String, MediaType> prefixes,
    MediaType defaultMediaType = MediaType.manga,
  }) async {
    final indexUrl = normalizeIndexUrl(repoUrl);
    http.Response? response;
    try {
      response = await _client
          .get(Uri.parse(indexUrl))
          .timeout(const Duration(seconds: 20));
    } catch (_) {
      response = null;
    }

    if (response == null || response.statusCode != 200) {
      final fallback = cdnFallbackUrl(indexUrl);
      if (fallback != null) {
        response = await _client
            .get(Uri.parse(fallback))
            .timeout(const Duration(seconds: 20));
      }
    }

    if (response == null || response.statusCode != 200) {
      throw HttpException(
        'Failed to fetch repository index (${response?.statusCode ?? 'network error'})',
        uri: Uri.parse(indexUrl),
      );
    }

    final lower = indexUrl.toLowerCase();
    if (lower.endsWith('.pb.gz')) {
      final decoded = gzip.decode(response.bodyBytes);
      return parseProtobuf(
        Uint8List.fromList(decoded),
        repoUrl: indexUrl,
        prefixes: prefixes,
        defaultMediaType: defaultMediaType,
      );
    }
    if (lower.endsWith('.pb')) {
      return parseProtobuf(
        response.bodyBytes,
        repoUrl: indexUrl,
        prefixes: prefixes,
        defaultMediaType: defaultMediaType,
      );
    }

    return parseJson(
      response.body,
      repoUrl: indexUrl,
      prefixes: prefixes,
      defaultMediaType: defaultMediaType,
    );
  }

  /// Parses a JSON `index.min.json` / `index.json` payload.
  static List<RepoExtensionEntry> parseJson(
    String body, {
    required String repoUrl,
    required Map<String, MediaType> prefixes,
    MediaType defaultMediaType = MediaType.manga,
  }) {
    final decoded = jsonDecode(body);
    if (decoded is! List) return const [];

    final baseUrl = _repoBaseUrl(repoUrl);
    final entries = <RepoExtensionEntry>[];

    for (final item in decoded) {
      if (item is! Map) continue;
      final map = Map<String, dynamic>.from(item);
      final rawName = map['name']?.toString() ?? '';
      final (displayName, mediaType) = _stripPrefix(
        rawName,
        prefixes,
        defaultMediaType,
      );

      final sourcesList = map['sources'];
      final firstId = (sourcesList is List && sourcesList.isNotEmpty)
          ? (sourcesList.first['id']?.toString() ?? '')
          : '';
      final pkg = map['pkg']?.toString() ?? '';
      final apk = map['apk']?.toString();

      entries.add(
        RepoExtensionEntry(
          id: firstId.isNotEmpty ? firstId : pkg,
          name: displayName,
          pkgName: pkg,
          apkName: apk,
          lang: map['lang']?.toString() ?? 'all',
          version: map['version']?.toString() ?? '0.0.1',
          isNsfw: map['nsfw'] == 1 || map['nsfw'] == true,
          mediaType: mediaType,
          repoUrl: repoUrl,
          iconUrl: '$baseUrl/icon/$pkg.png',
          apkUrl: (apk != null && apk.isNotEmpty) ? '$baseUrl/apk/$apk' : null,
        ),
      );
    }
    return entries;
  }

  /// Parses a binary `.pb` protobuf repository payload.
  static List<RepoExtensionEntry> parseProtobuf(
    Uint8List bytes, {
    required String repoUrl,
    required Map<String, MediaType> prefixes,
    MediaType defaultMediaType = MediaType.manga,
  }) {
    final root = _ProtoMessage.decode(bytes);
    final baseUrl = _repoBaseUrl(repoUrl);
    final entries = <RepoExtensionEntry>[];

    for (final extMsg in root.readMessages(1)) {
      final rawName = extMsg.readString(1) ?? '';
      final (displayName, mediaType) = _stripPrefix(
        rawName,
        prefixes,
        defaultMediaType,
      );
      final pkg = extMsg.readString(2) ?? '';
      final apk = extMsg.readString(3);
      final lang = extMsg.readString(4) ?? 'all';
      final version = extMsg.readString(5) ?? '0.0.1';
      final nsfw = (extMsg.readInt(6) ?? 0) != 0;
      final sourceMsgs = extMsg.readMessages(7);
      final firstId = sourceMsgs.isNotEmpty
          ? (sourceMsgs.first.readInt(1)?.toString() ?? '')
          : '';

      entries.add(
        RepoExtensionEntry(
          id: firstId.isNotEmpty ? firstId : pkg,
          name: displayName,
          pkgName: pkg,
          apkName: apk,
          lang: lang,
          version: version,
          isNsfw: nsfw,
          mediaType: mediaType,
          repoUrl: repoUrl,
          iconUrl: '$baseUrl/icon/$pkg.png',
          apkUrl: (apk != null && apk.isNotEmpty) ? '$baseUrl/apk/$apk' : null,
        ),
      );
    }
    return entries;
  }

  static (String, MediaType) _stripPrefix(
    String rawName,
    Map<String, MediaType> prefixes,
    MediaType defaultType,
  ) {
    for (final entry in prefixes.entries) {
      if (rawName.startsWith(entry.key)) {
        return (rawName.substring(entry.key.length), entry.value);
      }
    }
    return (rawName, defaultType);
  }

  static String _repoBaseUrl(String repoUrl) {
    return repoUrl
        .replaceFirst(RegExp(r'/(index\.min\.json|index\.json|index\.pb\.gz|index\.pb)$'), '')
        .replaceAll(RegExp(r'/+$'), '');
  }
}

class _ProtoMessage {
  final Map<int, List<Object>> fields;
  const _ProtoMessage(this.fields);

  static _ProtoMessage decode(Uint8List bytes) {
    final fields = <int, List<Object>>{};
    var i = 0;
    while (i < bytes.length) {
      final (key, afterKey) = _varint(bytes, i);
      i = afterKey;
      final field = key >> 3;
      final wireType = key & 0x7;
      Object value;
      switch (wireType) {
        case 0:
          final (v, next) = _varint(bytes, i);
          i = next;
          value = v;
        case 1:
          if (i + 8 > bytes.length) return _ProtoMessage(fields);
          value = bytes.buffer
              .asByteData(bytes.offsetInBytes + i, 8)
              .getUint64(0, Endian.little);
          i += 8;
        case 2:
          final (len, next) = _varint(bytes, i);
          i = next;
          if (i + len > bytes.length) return _ProtoMessage(fields);
          value = Uint8List.sublistView(bytes, i, i + len);
          i += len;
        case 5:
          if (i + 4 > bytes.length) return _ProtoMessage(fields);
          value = bytes.buffer
              .asByteData(bytes.offsetInBytes + i, 4)
              .getUint32(0, Endian.little);
          i += 4;
        default:
          return _ProtoMessage(fields);
      }
      (fields[field] ??= <Object>[]).add(value);
    }
    return _ProtoMessage(fields);
  }

  static (int, int) _varint(Uint8List bytes, int start) {
    var result = 0;
    var shift = 0;
    var i = start;
    while (i < bytes.length) {
      final b = bytes[i++];
      result |= (b & 0x7f) << shift;
      if (b & 0x80 == 0) break;
      shift += 7;
      if (shift > 63) break;
    }
    return (result, i);
  }

  int? readInt(int field) {
    final list = fields[field];
    if (list == null || list.isEmpty) return null;
    final v = list.last;
    return v is int ? v : null;
  }

  String? readString(int field) {
    final list = fields[field];
    if (list == null || list.isEmpty) return null;
    final v = list.last;
    if (v is! Uint8List) return null;
    return utf8.decode(v, allowMalformed: true);
  }

  List<_ProtoMessage> readMessages(int field) {
    final list = fields[field];
    if (list == null) return const [];
    return list.whereType<Uint8List>().map(_ProtoMessage.decode).toList();
  }
}

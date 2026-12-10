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
  final String? jarUrl;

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
    this.jarUrl,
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
        if (jarUrl != null && jarUrl!.isNotEmpty) 'jarUrl': jarUrl,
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
    if (lower.endsWith('.pb.gz') || lower.endsWith('.pb')) {
      var bytes = _gunzipIfNeeded(response.bodyBytes);
      final redirectUrl = _protobufExtensionListUrl(bytes);
      if (redirectUrl != null && redirectUrl.isNotEmpty) {
        final redirectRes = await _fetchBytes(redirectUrl);
        if (redirectRes != null) {
          bytes = _gunzipIfNeeded(redirectRes);
        }
      }
      return parseProtobuf(
        bytes,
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

  Future<Uint8List?> _fetchBytes(String url) async {
    try {
      final res = await _client
          .get(Uri.parse(url))
          .timeout(const Duration(seconds: 20));
      if (res.statusCode == 200) return res.bodyBytes;
    } catch (_) {}
    final fallback = cdnFallbackUrl(url);
    if (fallback == null) return null;
    try {
      final res = await _client
          .get(Uri.parse(fallback))
          .timeout(const Duration(seconds: 20));
      if (res.statusCode == 200) return res.bodyBytes;
    } catch (_) {}
    return null;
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
      final pkg = map['pkg']?.toString() ?? '';
      final (displayName, mediaType) = _inferNameAndMediaType(
        rawName,
        pkg,
        prefixes,
        defaultMediaType,
      );

      final sourcesList = map['sources'];
      final firstId = (sourcesList is List && sourcesList.isNotEmpty)
          ? (sourcesList.first['id']?.toString() ?? '')
          : '';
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

  static const int _pbContentWarningMixed = 2;
  static const int _pbStoreExtensionList = 101;
  static const int _pbStoreExtensionListUrl = 102;
  static const int _pbListExtensions = 1;
  static const int _pbExtName = 1;
  static const int _pbExtPackageName = 2;
  static const int _pbExtResources = 3;
  static const int _pbExtVersionCode = 5;
  static const int _pbExtVersionName = 6;
  static const int _pbExtContentWarning = 7;
  static const int _pbExtSources = 8;
  static const int _pbResApkUrl = 1;
  static const int _pbResIconUrl = 2;
  static const int _pbResJarUrl = 501;
  static const int _pbSourceId = 1;
  static const int _pbSourceLanguage = 3;

  static Uint8List _gunzipIfNeeded(Uint8List bytes) {
    if (bytes.length >= 2 && bytes[0] == 0x1f && bytes[1] == 0x8b) {
      return Uint8List.fromList(gzip.decode(bytes));
    }
    return bytes;
  }

  static String? _protobufExtensionListUrl(Uint8List bytes) {
    try {
      final store = _ProtoMessage.decode(bytes);
      if (store.readMessage(_pbStoreExtensionList) != null) return null;
      return store.readString(_pbStoreExtensionListUrl);
    } catch (_) {
      return null;
    }
  }

  /// Parses a binary `.pb` / `.pb.gz` protobuf repository payload.
  static List<RepoExtensionEntry> parseProtobuf(
    Uint8List bytes, {
    required String repoUrl,
    required Map<String, MediaType> prefixes,
    MediaType defaultMediaType = MediaType.manga,
  }) {
    final store = _ProtoMessage.decode(_gunzipIfNeeded(bytes));
    final list = store.readMessage(_pbStoreExtensionList);
    if (list == null) return const [];

    final baseUrl = _repoBaseUrl(repoUrl);
    final entries = <RepoExtensionEntry>[];

    for (final extMsg in list.readMessages(_pbListExtensions)) {
      final rawName = extMsg.readString(_pbExtName) ?? '';
      final pkg = extMsg.readString(_pbExtPackageName) ?? '';
      final (displayName, mediaType) = _inferNameAndMediaType(
        rawName,
        pkg,
        prefixes,
        defaultMediaType,
      );

      final resources = extMsg.readMessage(_pbExtResources);
      final apkUrl = resources?.readString(_pbResApkUrl);
      final rawIconUrl = resources?.readString(_pbResIconUrl) ?? '';
      final jarUrl = resources?.readString(_pbResJarUrl);
      final apkName = (apkUrl != null && apkUrl.isNotEmpty)
          ? (Uri.tryParse(apkUrl)?.pathSegments.lastOrNull ??
              apkUrl.split('/').last)
          : null;

      final entrySources = extMsg.readMessages(_pbExtSources);
      final firstId = entrySources.isNotEmpty
          ? (entrySources.first.readInt(_pbSourceId)?.toString() ?? '')
          : '';
      final languages = <String>{
        for (final s in entrySources)
          if (s.readString(_pbSourceLanguage) case final l? when l.isNotEmpty)
            l,
      };
      final lang = languages.length == 1 ? languages.first : 'all';

      final versionName = extMsg.readString(_pbExtVersionName);
      final versionCode = extMsg.readInt(_pbExtVersionCode);
      final version = (versionName != null && versionName.isNotEmpty)
          ? versionName
          : (versionCode?.toString() ?? '0.0.1');

      final warning = extMsg.readInt(_pbExtContentWarning) ?? 0;
      final iconUrl = rawIconUrl.isNotEmpty
          ? rawIconUrl
          : (pkg.isNotEmpty ? '$baseUrl/icon/$pkg.png' : '');

      entries.add(
        RepoExtensionEntry(
          id: firstId.isNotEmpty ? firstId : pkg,
          name: displayName,
          pkgName: pkg,
          apkName: apkName,
          lang: lang,
          version: version,
          isNsfw: warning >= _pbContentWarningMixed,
          mediaType: mediaType,
          repoUrl: repoUrl,
          iconUrl: iconUrl,
          apkUrl: (apkUrl != null && apkUrl.isNotEmpty) ? apkUrl : null,
          jarUrl: (jarUrl != null && jarUrl.isNotEmpty) ? jarUrl : null,
        ),
      );
    }
    return entries;
  }

  static (String, MediaType) _inferNameAndMediaType(
    String rawName,
    String pkgName,
    Map<String, MediaType> prefixes,
    MediaType defaultType,
  ) {
    for (final entry in prefixes.entries) {
      if (rawName.startsWith(entry.key)) {
        return (rawName.substring(entry.key.length), entry.value);
      }
    }
    if (pkgName.contains('.animeextension.')) {
      return (rawName, MediaType.anime);
    }
    if (pkgName.contains('.extension.')) {
      return (rawName, MediaType.manga);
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

  _ProtoMessage? readMessage(int field) {
    final list = fields[field];
    if (list == null || list.isEmpty) return null;
    final v = list.last;
    return v is Uint8List ? _ProtoMessage.decode(v) : null;
  }

  List<_ProtoMessage> readMessages(int field) {
    final list = fields[field];
    if (list == null) return const [];
    return list.whereType<Uint8List>().map(_ProtoMessage.decode).toList();
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../../core/cancellation.dart';

const _defaultUserAgent =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

const _sensitiveHeaderKeys = {
  'authorization',
  'proxy-authorization',
  'cookie',
  'set-cookie',
  'x-api-key',
};

/// Redacts credentials and cookies before logging HTTP headers.
Map<String, String> redactSensitiveHeaders(Map<String, String> headers) => {
      for (final entry in headers.entries)
        entry.key: _sensitiveHeaderKeys.contains(entry.key.toLowerCase())
            ? '<redacted>'
            : entry.value,
    };

bool _isBlockedPrivateHost(String host) {
  final lower = host.toLowerCase();
  if (lower == 'localhost' || lower.endsWith('.localhost')) return true;
  final ip = InternetAddress.tryParse(lower);
  if (ip == null) return false;
  if (ip.isLoopback || ip.isLinkLocal || ip.isMulticast) return true;
  final bytes = ip.rawAddress;
  if (ip.type == InternetAddressType.IPv4 && bytes.length == 4) {
    final a = bytes[0], b = bytes[1];
    if (a == 0) return true;
    if (a == 10) return true;
    if (a == 127) return true;
    if (a == 169 && b == 254) return true;
    if (a == 172 && b >= 16 && b <= 31) return true;
    if (a == 192 && b == 168) return true;
  }
  return false;
}

class _StoredCookie {
  final String name;
  final String value;
  final String domain;
  final String path;
  final DateTime? expiresAt;

  const _StoredCookie({
    required this.name,
    required this.value,
    required this.domain,
    required this.path,
    this.expiresAt,
  });

  bool get isExpired => expiresAt != null && DateTime.now().isAfter(expiresAt!);

  bool matches(Uri uri) {
    if (isExpired) return false;
    final host = uri.host.toLowerCase();
    final hostMatch = domain.startsWith('.')
        ? host == domain.substring(1) || host.endsWith(domain)
        : host == domain;
    if (!hostMatch) return false;
    final reqPath = uri.path.isEmpty ? '/' : uri.path;
    return reqPath.startsWith(path);
  }
}

/// Scoped in-memory cookie jar isolated to a single plugin execution.
class ScopedCookieJar {
  final Map<String, _StoredCookie> _cookies = {};

  void storeFromHeaders(Uri uri, List<String> setCookieValues) {
    for (final raw in setCookieValues) {
      final parts = raw.split(';').map((p) => p.trim()).toList();
      if (parts.isEmpty) continue;
      final eq = parts.first.indexOf('=');
      if (eq <= 0) continue;
      final name = parts.first.substring(0, eq).trim();
      final value = parts.first.substring(eq + 1).trim();
      var domain = uri.host.toLowerCase();
      var path = '/';
      DateTime? expiresAt;

      for (final attr in parts.skip(1)) {
        final attrEq = attr.indexOf('=');
        final key = (attrEq > 0 ? attr.substring(0, attrEq) : attr)
            .trim()
            .toLowerCase();
        final attrVal = attrEq > 0 ? attr.substring(attrEq + 1).trim() : '';
        if (key == 'domain' && attrVal.isNotEmpty) {
          domain = attrVal.toLowerCase();
        } else if (key == 'path' && attrVal.isNotEmpty) {
          path = attrVal;
        } else if (key == 'max-age') {
          final seconds = int.tryParse(attrVal);
          if (seconds != null) {
            expiresAt = DateTime.now().add(Duration(seconds: seconds));
          }
        } else if (key == 'expires') {
          expiresAt = _parseHttpDate(attrVal);
        }
      }
      final cookieKey = '$domain|$path|$name';
      if (expiresAt != null && DateTime.now().isAfter(expiresAt)) {
        _cookies.remove(cookieKey);
      } else {
        _cookies[cookieKey] = _StoredCookie(
          name: name,
          value: value,
          domain: domain,
          path: path,
          expiresAt: expiresAt,
        );
      }
    }
  }

  String? cookieHeaderFor(Uri uri) {
    final matching = _cookies.values.where((c) => c.matches(uri)).toList();
    if (matching.isEmpty) return null;
    return matching.map((c) => '${c.name}=${c.value}').join('; ');
  }

  void clear() => _cookies.clear();
}

DateTime? _parseHttpDate(String value) {
  try {
    return HttpDate.parse(value);
  } catch (_) {
    return null;
  }
}

/// Cancelable Fetch bridge for isolated JavaScript plugins.
///
/// Enforces http/https scheme checks, SSRF protection, scoped cookies,
/// manual redirect handling, binary bodies, and response byte caps.
class JsFetchBridge {
  final http.Client httpClient;
  final int maxResponseBytes;
  final Duration timeout;
  final bool allowPrivateNetwork;
  final int maxRedirects;
  final ScopedCookieJar cookieJar = ScopedCookieJar();

  JsFetchBridge({
    required this.httpClient,
    this.maxResponseBytes = 2 * 1024 * 1024,
    this.timeout = const Duration(seconds: 30),
    this.allowPrivateNetwork = false,
    this.maxRedirects = 8,
  });

  Future<Map<String, dynamic>> fetch({
    required String url,
    String method = 'GET',
    Map<String, String> headers = const {},
    String bodyKind = 'none',
    String body = '',
    bool followRedirects = true,
    CancellationToken? cancellationToken,
  }) async {
    cancellationToken?.throwIfCancelled();
    var currentUri = _validateUri(url);
    var currentMethod = method.toUpperCase();
    final currentHeaders = <String, String>{
      'user-agent': _defaultUserAgent,
      for (final entry in headers.entries) entry.key.toLowerCase(): entry.value,
    };
    var currentBodyKind = bodyKind;
    var currentBody = body;

    for (var hop = 0; hop <= maxRedirects; hop++) {
      cancellationToken?.throwIfCancelled();
      final req = http.Request(currentMethod, currentUri)
        ..followRedirects = false
        ..headers.addAll(currentHeaders);

      final cookie = cookieJar.cookieHeaderFor(currentUri);
      if (cookie != null &&
          !req.headers.keys.any((k) => k.toLowerCase() == 'cookie')) {
        req.headers['Cookie'] = cookie;
      }

      if (currentMethod != 'GET' && currentMethod != 'HEAD') {
        if (currentBodyKind == 'base64') {
          req.bodyBytes = base64Decode(currentBody);
        } else if (currentBodyKind == 'text' && currentBody.isNotEmpty) {
          req.body = currentBody;
        }
      }

      final streamed = await httpClient.send(req).timeout(timeout);
      cancellationToken?.throwIfCancelled();

      final setCookies = streamed.headersSplitValues['set-cookie'] ?? const [];
      if (setCookies.isNotEmpty) {
        cookieJar.storeFromHeaders(currentUri, setCookies);
      }

      final isRedirect = streamed.statusCode >= 300 &&
          streamed.statusCode < 400 &&
          streamed.headers['location'] != null;
      if (followRedirects && isRedirect && hop < maxRedirects) {
        unawaited(streamed.stream.drain<void>().catchError((_) {}));
        final location = streamed.headers['location']!;
        final nextUri = _validateUri(currentUri.resolve(location).toString());
        if (nextUri.origin != currentUri.origin) {
          currentHeaders.removeWhere(
              (key, _) => _sensitiveHeaderKeys.contains(key.toLowerCase()));
        }
        currentUri = nextUri;
        if (streamed.statusCode == 303 ||
            ((streamed.statusCode == 301 || streamed.statusCode == 302) &&
                currentMethod == 'POST')) {
          currentMethod = 'GET';
          currentBodyKind = 'none';
          currentBody = '';
          currentHeaders.removeWhere(
            (k, _) => k.toLowerCase() == 'content-length',
          );
        }
        continue;
      }

      final bytes = await _readBounded(streamed, cancellationToken);
      final respHeaders = <String, String>{
        for (final entry in streamed.headers.entries)
          entry.key.toLowerCase(): entry.value,
      };
      return {
        'ok': streamed.statusCode >= 200 && streamed.statusCode < 300,
        'status': streamed.statusCode,
        'statusText': streamed.reasonPhrase ?? '',
        'url': currentUri.toString(),
        'headers': respHeaders,
        'body': utf8.decode(bytes, allowMalformed: true),
        'bodyBase64': base64Encode(bytes),
      };
    }

    throw const HttpException('Too many redirects');
  }

  Uri _validateUri(String rawUrl) {
    final uri = Uri.tryParse(rawUrl.trim());
    if (uri == null ||
        !{'http', 'https'}.contains(uri.scheme) ||
        uri.host.isEmpty) {
      throw FormatException('Unsupported JS fetch URL: $rawUrl');
    }
    if (!allowPrivateNetwork && _isBlockedPrivateHost(uri.host)) {
      throw HttpException('Blocked private network host: ${uri.host}');
    }
    return uri;
  }

  Future<List<int>> _readBounded(
    http.StreamedResponse response,
    CancellationToken? token,
  ) async {
    final out = <int>[];
    await for (final chunk in response.stream.timeout(timeout)) {
      token?.throwIfCancelled();
      final remaining = maxResponseBytes - out.length;
      if (remaining <= 0) break;
      if (chunk.length > remaining) {
        out.addAll(chunk.sublist(0, remaining));
        break;
      }
      out.addAll(chunk);
    }
    return out;
  }

  void dispose() => cookieJar.clear();
}

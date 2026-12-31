import 'dart:async';
import 'dart:convert';

import 'package:flutter_qjs/flutter_qjs.dart';
import 'package:http/http.dart' as http;

import '../../core/cancellation.dart';
import '../../core/errors.dart';
import '../../core/logging.dart';
import '../../models/media_type.dart';
import '../contracts/runtime_provider.dart';
import 'lnreader_html.dart';
import 'js_fetch_bridge.dart';
import 'js_web_polyfills.dart';

/// In-process QuickJS [RuntimeProvider] used by JavaScript-based engines
/// such as [SoraEngine] across all platforms including iOS.
class QuickJsRuntimeProvider extends RuntimeProvider {
  final http.Client httpClient;
  final FrameworkLogger logger;

  final StreamController<RuntimeStatus> _statusController =
      StreamController.broadcast();

  RuntimeStatus _status = const RuntimeStatus(
    runtimeId: 'quickjs',
    state: RuntimeState.uninitialized,
  );

  _QuickJsTransport? _transport;

  QuickJsRuntimeProvider({
    required this.httpClient,
    required this.logger,
  });

  @override
  String get id => 'quickjs';

  @override
  String get displayName => 'QuickJS Runtime';

  @override
  Set<HostPlatform> get supportedPlatforms => HostPlatform.values.toSet();

  @override
  RuntimeStatus get status => _status;

  @override
  Stream<RuntimeStatus> get statusStream => _statusController.stream;

  void _emit(RuntimeStatus next) {
    _status = next;
    if (!_statusController.isClosed) {
      _statusController.add(next);
    }
  }

  @override
  Future<bool> isAvailable() async => true;

  @override
  Future<void> provision({
    bool force = false,
    void Function(RuntimeProvisionProgress progress)? onProgress,
  }) async {}

  @override
  Future<RuntimeTransport> initializeRuntime() async {
    _emit(const RuntimeStatus(
      runtimeId: 'quickjs',
      state: RuntimeState.initializing,
    ));
    try {
      final t = _QuickJsTransport(httpClient: httpClient, logger: logger);
      await t.start();
      _transport = t;
      _emit(const RuntimeStatus(
        runtimeId: 'quickjs',
        state: RuntimeState.ready,
      ));
      return t;
    } catch (e) {
      _emit(RuntimeStatus(
        runtimeId: 'quickjs',
        state: RuntimeState.error,
        message: e.toString(),
        error: e,
      ));
      rethrow;
    }
  }

  @override
  RuntimeTransport? get transport => _transport;

  @override
  Future<void> uninstall() async {
    await _transport?.dispose();
    _transport = null;
    _emit(const RuntimeStatus(
      runtimeId: 'quickjs',
      state: RuntimeState.unavailable,
      message: 'Runtime stopped',
    ));
  }

  @override
  Future<void> dispose() async {
    await _transport?.dispose();
    _transport = null;
    _emit(const RuntimeStatus(
      runtimeId: 'quickjs',
      state: RuntimeState.disposed,
    ));
    await _statusController.close();
  }
}

class _QuickJsTransport implements RuntimeTransport {
  static const Map<String, String> _defaultHeaders = {
    'User-Agent':
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
            '(KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
    'Accept': '*/*',
    'Accept-Language': 'en-US,en;q=0.9',
  };

  final http.Client httpClient;
  final FrameworkLogger logger;
  late final JavascriptRuntime _runtime;
  bool _started = false;
  int _nextCall = 0;
  int _activeCalls = 0;
  final _html = LnReaderHtmlBridge();
  final _fetchBridges = <String, JsFetchBridge>{};

  _QuickJsTransport({
    required this.httpClient,
    required this.logger,
  });

  Future<void> start() async {
    if (_started) return;
    _runtime = getJavascriptRuntime();
    _html.register(_runtime);
    _runtime.onMessage('bridge', _handleBridgeMessage);
    _runtime.onMessage('jsFetch', _handleFetch);
    _runtime.onMessage('lnReaderLog', (dynamic raw) {
      final data = raw is String ? jsonDecode(raw) : raw;
      if (data is! Map) return null;
      final level = switch (data['level']) {
        'error' => LogLevel.error,
        'warn' => LogLevel.warning,
        'info' => LogLevel.info,
        _ => LogLevel.debug,
      };
      logger.log(level, 'plugin:${data['scope']}', data['message'].toString());
      return null;
    });
    final web = _runtime.evaluate('(() => { $jsWebPolyfills })();');
    if (web.isError) throw RuntimeExecutionException(web.stringResult);

    final bootstrap = _runtime.evaluate(r'''
      var fjs = {
        bridge_call: function(data) {
          const payload = (typeof data === 'object') ? JSON.stringify(data) : data;
          return sendMessage('bridge', payload);
        }
      };
      async function fetchv2(url, headers = {}, method = "GET", body = null) {
        const payload = JSON.stringify({
          type: "fetchv2",
          url,
          headers,
          method,
          body
        });
        const res = await sendMessage("bridge", payload);
        const responseHeaders = res.headers || {};
        Object.defineProperty(responseHeaders, 'get', {
          enumerable: false,
          value: name => responseHeaders[String(name).toLowerCase()] || null
        });
        return {
          status: res.status,
          url,
          headers: responseHeaders,
          ok: res.status >= 200 && res.status < 300,
          json: () => Promise.resolve(JSON.parse(res.body)),
          text: () => Promise.resolve(res.body)
        };
      }
      async function fetch(url, headers = {}) {
        return (await fetchv2(url, headers)).text();
      }
      const __base64 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
      function btoa(value) {
        let out = '';
        for (let i = 0; i < value.length; i += 3) {
          const a = value.charCodeAt(i), b = value.charCodeAt(i + 1) || 0,
                c = value.charCodeAt(i + 2) || 0;
          if (a > 255 || b > 255 || c > 255) throw new Error('Invalid binary string');
          const n = (a << 16) | (b << 8) | c;
          out += __base64[(n >> 18) & 63] + __base64[(n >> 12) & 63] +
            (i + 1 < value.length ? __base64[(n >> 6) & 63] : '=') +
            (i + 2 < value.length ? __base64[n & 63] : '=');
        }
        return out;
      }
      function atob(value) {
        let out = '', bits = 0, n = 0;
        for (const c of value.replace(/\s/g, '').replace(/=+$/, '')) {
          const v = __base64.indexOf(c);
          if (v < 0) throw new Error('Invalid base64');
          n = (n << 6) | v; bits += 6;
          if (bits >= 8) { bits -= 8; out += String.fromCharCode((n >> bits) & 255); }
        }
        return out;
      }
      const __calls = Object.create(null);
    ''');
    if (bootstrap.isError)
      throw RuntimeExecutionException(bootstrap.stringResult);
    _started = true;
  }

  Future<Map<String, dynamic>> _handleFetch(dynamic raw) async {
    final data = raw is String ? jsonDecode(raw) : raw;
    if (data is! Map) throw const FormatException('Invalid JS fetch request');
    final scope = data['scope']?.toString() ?? 'quickjs';
    final url = data['url']?.toString() ?? '';
    final method = data['method']?.toString() ?? 'GET';
    final host = Uri.tryParse(url)?.host ?? '';
    final rawHeaders = data['headers'];
    final headers = rawHeaders is Map
        ? rawHeaders.map((k, v) => MapEntry(k.toString(), v.toString()))
        : const <String, String>{};
    final bridge = _fetchBridges.putIfAbsent(
        scope,
        () => JsFetchBridge(
              httpClient: httpClient,
              maxResponseBytes: 8 * 1024 * 1024,
            ));
    final watch = Stopwatch()..start();
    try {
      final response = await bridge.fetch(
        url: url,
        method: method,
        headers: headers,
        bodyKind: data['bodyKind']?.toString() ?? 'none',
        body: data['body']?.toString() ?? '',
        followRedirects: data['followRedirects'] != false,
      );
      final finalHost =
          Uri.tryParse(response['url']?.toString() ?? '')?.host ?? host;
      final responseHeaders = response['headers'] as Map;
      final challenge =
          responseHeaders['cf-mitigated']?.toString().toLowerCase() ==
              'challenge';
      logger.log(
          response['ok'] == true ? LogLevel.debug : LogLevel.warning,
          scope,
          '$method $host → HTTP ${response['status']} '
          '(${watch.elapsedMilliseconds}ms, final host: $finalHost, '
          'content type: ${responseHeaders['content-type'] ?? 'unknown'}, '
          'verification header: $challenge, request headers: ${headers.keys.join(', ')})');
      return response;
    } catch (error, stack) {
      logger.error(scope, '$method $host failed',
          error: error, stackTrace: stack);
      rethrow;
    }
  }

  Future<dynamic> _handleBridgeMessage(dynamic args) async {
    final data = args is String ? jsonDecode(args) : args;
    if (data is! Map || data['type'] != 'fetchv2') {
      throw const RuntimeExecutionException('Unknown QuickJS bridge message');
    }
    final url = data['url']?.toString() ?? '';
    final method = (data['method']?.toString() ?? 'GET').toUpperCase();
    final body = data['body'];
    final headers = Map<String, String>.from(_defaultHeaders);
    final rawHeaders = data['headers'];
    if (rawHeaders is Map) {
      for (final entry in rawHeaders.entries) {
        if (entry.value != null) {
          headers[entry.key.toString()] = entry.value.toString();
        }
      }
    }

    final req = http.Request(method, Uri.parse(url))..headers.addAll(headers);
    if (body != null) {
      req.body = body is String ? body : jsonEncode(body);
    }
    final streamed =
        await httpClient.send(req).timeout(const Duration(seconds: 30));
    final resp = await http.Response.fromStream(streamed);
    return {
      'status': resp.statusCode,
      'headers': resp.headers,
      'body': resp.body,
    };
  }

  @override
  Future<dynamic> invoke(
    String method,
    Map<String, dynamic> arguments, {
    Duration timeout = const Duration(minutes: 2),
    CancellationToken? cancellationToken,
  }) async {
    cancellationToken?.throwIfCancelled();
    if (!_started) await start();

    switch (method) {
      case 'loadModule':
        final moduleName = arguments['moduleName'] as String;
        final sourceCode = arguments['sourceCode'] as String;
        final escapedName = jsonEncode(moduleName);
        final wrapped = '''
globalThis[$escapedName] = (() => {
$sourceCode
  return {
    searchResults: typeof searchResults === 'function' ? searchResults : undefined,
    extractDetails: typeof extractDetails === 'function' ? extractDetails : undefined,
    extractEpisodes: typeof extractEpisodes === 'function' ? extractEpisodes : undefined,
    extractChapters: typeof extractChapters === 'function' ? extractChapters : undefined,
    extractStreamUrl: typeof extractStreamUrl === 'function' ? extractStreamUrl : undefined,
    extractImages: typeof extractImages === 'function' ? extractImages : undefined,
    extractText: typeof extractText === 'function' ? extractText : undefined,
    popularNovels: typeof popularNovels === 'function' ? popularNovels : undefined,
    searchNovels: typeof searchNovels === 'function' ? searchNovels : undefined,
    parseNovel: typeof parseNovel === 'function' ? parseNovel : undefined,
    parsePage: typeof parsePage === 'function' ? parsePage : undefined,
    parseChapter: typeof parseChapter === 'function' ? parseChapter : undefined,
  };
})();
true;
''';
        final evalRes = _runtime.evaluate(wrapped);
        if (evalRes.isError) {
          throw RuntimeExecutionException(
            'Failed to load JS module "$moduleName": ${evalRes.stringResult}',
          );
        }
        return true;

      case 'callMethod':
        final moduleName = arguments['moduleName'] as String;
        final fnName = arguments['fn'] as String;
        final params = arguments['params'] as List<dynamic>? ?? const [];
        final encodedParams = params.map(jsonEncode).join(', ');
        final callId = _nextCall++;
        final target =
            'globalThis[${jsonEncode(moduleName)}][${jsonEncode(fnName)}]';
        final start = _runtime.evaluate('''
          __calls[$callId] = {done: false};
          Promise.resolve().then(() => $target($encodedParams)).then(
            result => {
              if (__calls[$callId]) __calls[$callId] = {done: true, result};
            },
            error => {
              if (__calls[$callId]) __calls[$callId] = {
                done: true, error: String(error), stack: error && error.stack,
                name: error && error.name, code: error && typeof error.code === 'string' ? error.code : null,
                reportedStatus: error && Number.isInteger(error.status) ? error.status : null
              };
            });
        ''');
        if (start.isError) {
          throw RuntimeExecutionException(start.stringResult);
        }
        _activeCalls++;
        final watch = Stopwatch()..start();
        try {
          while (_started && watch.elapsed < timeout) {
            cancellationToken?.throwIfCancelled();
            _runtime.executePendingJob();
            final value = _runtime.evaluate('JSON.stringify(__calls[$callId])');
            if (value.isError)
              throw RuntimeExecutionException(value.stringResult);
            final state = jsonDecode(value.stringResult) as Map;
            if (state['done'] == true) {
              if (state['error'] != null) {
                final message =
                    'JS "$moduleName.$fnName" failed: ${state['error']}';
                final stack = state['stack'] is String
                    ? StackTrace.fromString(state['stack'] as String)
                    : null;
                if (state['name'] == 'WebsiteVerificationRequired') {
                  throw WebsiteVerificationRequiredException(
                    message,
                    stackTrace: stack,
                  );
                }
                throw JsPluginException(
                  message,
                  reportedStatus: state['reportedStatus'] is int
                      ? state['reportedStatus'] as int
                      : null,
                  code:
                      state['code'] is String ? state['code'] as String : null,
                  stackTrace: stack,
                );
              }
              final result = state['result'];
              if (result is String) {
                try {
                  return jsonDecode(result);
                } on FormatException {
                  return result;
                }
              }
              return result;
            }
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
          throw RuntimeExecutionException(
              'JS "$moduleName.$fnName" timed out or runtime stopped');
        } finally {
          if (_started) _runtime.evaluate('delete __calls[$callId]');
          if (--_activeCalls == 0) _html.clear();
        }

      default:
        throw RuntimeExecutionException('Unsupported QuickJS method: $method');
    }
  }

  @override
  Stream<dynamic> invokeStream(
    String method,
    Map<String, dynamic> arguments, {
    CancellationToken? cancellationToken,
  }) =>
      const Stream.empty();

  @override
  Future<bool> cancel(String tokenId) async => false;

  Future<void> dispose() async {
    if (_started) {
      _runtime.dispose();
      _html.clear();
      for (final bridge in _fetchBridges.values) {
        bridge.dispose();
      }
      _fetchBridges.clear();
      _started = false;
    }
  }
}

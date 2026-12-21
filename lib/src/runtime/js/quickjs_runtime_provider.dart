import 'dart:async';
import 'dart:convert';

import 'package:flutter_qjs/flutter_qjs.dart';
import 'package:http/http.dart' as http;

import '../../core/cancellation.dart';
import '../../core/errors.dart';
import '../../core/logging.dart';
import '../../models/media_type.dart';
import '../contracts/runtime_provider.dart';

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

  _QuickJsTransport({
    required this.httpClient,
    required this.logger,
  });

  Future<void> start() async {
    if (_started) return;
    _runtime = getJavascriptRuntime();
    _runtime.onMessage('bridge', _handleBridgeMessage);
    _runtime.evaluate(r'''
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
        return {
          status: res.status,
          headers: res.headers,
          ok: res.status >= 200 && res.status < 300,
          json: () => Promise.resolve(JSON.parse(res.body)),
          text: () => Promise.resolve(res.body)
        };
      }
      const fetch = fetchv2;
    ''');
    _started = true;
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
    final streamed = await httpClient.send(req).timeout(const Duration(seconds: 30));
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
  };
})();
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
        final script =
            'Promise.resolve(globalThis[${jsonEncode(moduleName)}][${jsonEncode(fnName)}]($encodedParams))'
            '.then(r => typeof r === "string" ? r : JSON.stringify(r))';
        final evalRes = await _runtime.evaluateAsync(script).timeout(timeout);
        if (evalRes.isError) {
          throw RuntimeExecutionException(
            'JS "$moduleName.$fnName" failed: ${evalRes.stringResult}',
          );
        }
        final raw = evalRes.stringResult;
        try {
          return jsonDecode(raw);
        } catch (_) {
          return raw;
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
      _started = false;
    }
  }
}

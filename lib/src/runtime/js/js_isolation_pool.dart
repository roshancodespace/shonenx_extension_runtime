import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:flutter_qjs/flutter_qjs.dart';
import 'package:http/http.dart' as http;

import '../../core/cancellation.dart';
import '../../core/errors.dart';
import '../../core/logging.dart';
import 'crypto_js_bundle.dart';
import 'html_dom_bridge.dart';
import 'js_crypto_bridge.dart';
import 'js_fetch_bridge.dart';
import 'nuvio_polyfills.dart';

/// Request envelope executed inside an isolated QuickJS context.
class IsolatedJsRequest {
  final String pluginId;
  final String scriptCode;
  final String entryFunction;
  final List<dynamic> args;
  final Map<String, dynamic> settings;
  final String tmdbApiKey;
  final Duration timeout;
  final int maxResponseBytes;
  final bool allowPrivateNetwork;

  const IsolatedJsRequest({
    required this.pluginId,
    required this.scriptCode,
    required this.entryFunction,
    this.args = const [],
    this.settings = const {},
    this.tmdbApiKey = '',
    this.timeout = const Duration(seconds: 30),
    this.maxResponseBytes = 2 * 1024 * 1024,
    this.allowPrivateNetwork = false,
  });
}

/// Pluggable runner so pool concurrency/timeout/cancellation are unit-testable
/// without requiring native QuickJS binaries in headless Dart test VMs.
typedef IsolatedJsRunner = Future<dynamic> Function(
  IsolatedJsRequest request, {
  required http.Client httpClient,
  required FrameworkLogger logger,
  CancellationToken? cancellationToken,
});

/// Bounded-concurrency execution pool that isolates every third-party JS plugin
/// run in its own QuickJS VM/context, preventing `globalThis` leakage across
/// plugins and protecting Sora/LNReader's shared runtime.
class JsIsolationPool {
  final http.Client httpClient;
  final FrameworkLogger logger;
  final int maxConcurrency;
  final Duration defaultTimeout;
  final int defaultMaxResponseBytes;
  final IsolatedJsRunner _runner;

  int _active = 0;
  final Queue<Completer<void>> _waiters = Queue();
  bool _disposed = false;

  JsIsolationPool({
    required this.httpClient,
    required this.logger,
    this.maxConcurrency = 4,
    this.defaultTimeout = const Duration(seconds: 30),
    this.defaultMaxResponseBytes = 2 * 1024 * 1024,
    IsolatedJsRunner? runner,
  }) : _runner = runner ?? _runInQuickJs;

  int get activeCount => _active;

  Future<void> _acquire(CancellationToken? token) async {
    token?.throwIfCancelled();
    if (_active < maxConcurrency) {
      _active++;
      return;
    }
    final completer = Completer<void>();
    _waiters.add(completer);
    token?.onCancel(() {
      if (_waiters.remove(completer) && !completer.isCompleted) {
        completer.completeError(const ExtensionCancelledException());
      }
    });
    await completer.future;
  }

  void _release() {
    while (_waiters.isNotEmpty) {
      final next = _waiters.removeFirst();
      if (!next.isCompleted) {
        next.complete();
        return;
      }
    }
    _active--;
  }

  Future<dynamic> execute(
    IsolatedJsRequest request, {
    CancellationToken? cancellationToken,
  }) async {
    if (_disposed) {
      throw const FrameworkLifecycleException('JsIsolationPool has been disposed');
    }
    await _acquire(cancellationToken);
    try {
      cancellationToken?.throwIfCancelled();
      final effective = IsolatedJsRequest(
        pluginId: request.pluginId,
        scriptCode: request.scriptCode,
        entryFunction: request.entryFunction,
        args: request.args,
        settings: request.settings,
        tmdbApiKey: request.tmdbApiKey,
        timeout: request.timeout,
        maxResponseBytes: request.maxResponseBytes,
        allowPrivateNetwork: request.allowPrivateNetwork,
      );
      return await _runner(
        effective,
        httpClient: httpClient,
        logger: logger,
        cancellationToken: cancellationToken,
      ).timeout(effective.timeout);
    } on TimeoutException {
      throw RuntimeExecutionException(
        'JS plugin "${request.pluginId}" timed out after ${request.timeout.inSeconds}s',
      );
    } finally {
      _release();
    }
  }

  Future<void> dispose() async {
    _disposed = true;
    while (_waiters.isNotEmpty) {
      final waiter = _waiters.removeFirst();
      if (!waiter.isCompleted) {
        waiter.completeError(
          const FrameworkLifecycleException('JsIsolationPool has been disposed'),
        );
      }
    }
  }

  static Future<dynamic> _runInQuickJs(
    IsolatedJsRequest request, {
    required http.Client httpClient,
    required FrameworkLogger logger,
    CancellationToken? cancellationToken,
  }) async {
    final runtime = QuickJsRuntime2(
      stackSize: 2 * 1024 * 1024,
      memoryLimit: 64 * 1024 * 1024,
      timeout: request.timeout.inMilliseconds,
    )..enableHandlePromises();
    final dom = HtmlDomBridge();
    final fetch = JsFetchBridge(
      httpClient: httpClient,
      maxResponseBytes: request.maxResponseBytes,
      timeout: request.timeout,
      allowPrivateNetwork: request.allowPrivateNetwork,
    );
    final crypto = JsCryptoBridge();
    final activeTimers = <Timer>{};

    var cancelled = false;
    cancellationToken?.onCancel(() {
      cancelled = true;
      for (final timer in activeTimers) {
        timer.cancel();
      }
      activeTimers.clear();
    });

    try {
      dom.register(
        runtime,
        channel: 'nuvioDom',
        globalName: '__nuvioCheerio',
      );
      runtime.onMessage('jsCrypto', crypto.handle);
      runtime.onMessage('jsLog', (dynamic raw) {
        final payload = raw is String ? jsonDecode(raw) : raw;
        if (payload is! Map) return null;
        final msg = payload['message']?.toString() ?? '';
        switch (payload['level']?.toString()) {
          case 'error':
            logger.error('plugin:${request.pluginId}', msg);
          case 'warn':
            logger.warning('plugin:${request.pluginId}', msg);
          case 'info':
            logger.info('plugin:${request.pluginId}', msg);
          default:
            logger.debug('plugin:${request.pluginId}', msg);
        }
        return null;
      });
      runtime.onMessage('jsTimer', (dynamic raw) async {
        if (cancelled) return null;
        final payload = raw is String ? jsonDecode(raw) : raw;
        final ms = payload is Map ? (payload['ms'] as num?)?.toInt() ?? 0 : 0;
        final completer = Completer<void>();
        late final Timer timer;
        timer = Timer(Duration(milliseconds: ms.clamp(0, 60000)), () {
          activeTimers.remove(timer);
          if (!completer.isCompleted) completer.complete();
        });
        activeTimers.add(timer);
        await completer.future;
        return null;
      });
      runtime.onMessage('jsFetch', (dynamic raw) async {
        final payload = raw is String ? jsonDecode(raw) : raw;
        if (payload is! Map) {
          throw const FormatException('Invalid jsFetch payload');
        }
        final headersRaw = payload['headers'];
        final headers = headersRaw is Map
            ? headersRaw.map((k, v) => MapEntry(k.toString(), v.toString()))
            : const <String, String>{};
        return fetch.fetch(
          url: payload['url']?.toString() ?? '',
          method: payload['method']?.toString() ?? 'GET',
          headers: headers,
          bodyKind: payload['bodyKind']?.toString() ?? 'none',
          body: payload['body']?.toString() ?? '',
          followRedirects: payload['followRedirects'] != false,
          cancellationToken: cancellationToken,
        );
      });

      final polyRes = runtime.evaluate(nuvioPolyfillScript);
      if (polyRes.isError) {
        throw RuntimeExecutionException(polyRes.stringResult);
      }
      final cryptoRes = runtime.evaluate(cryptoJsBundle);
      if (cryptoRes.isError) {
        throw RuntimeExecutionException(cryptoRes.stringResult);
      }

      final globals = '''
globalThis.fetch = globalThis.__nuvioFetch;
globalThis.SCRAPER_ID = ${jsonEncode(request.pluginId)};
globalThis.SCRAPER_SETTINGS = ${jsonEncode(request.settings)};
globalThis.TMDB_API_KEY = ${jsonEncode(request.tmdbApiKey)};
if (globalThis.process && globalThis.process.env) {
  globalThis.process.env.TMDB_API_KEY = ${jsonEncode(request.tmdbApiKey)};
}
''';
      final globalRes = runtime.evaluate(globals);
      if (globalRes.isError) {
        throw RuntimeExecutionException(globalRes.stringResult);
      }

      final normalizedScript = _normalizeEsmExports(request.scriptCode);
      final encodedArgs = jsonEncode(request.args);
      final encodedFn = jsonEncode(request.entryFunction);
      final bootstrap = '''
globalThis.__nuvioResult = { done: false };
(() => {
  const module = { exports: {} };
  const exports = module.exports;
  const fetch = globalThis.__nuvioFetch;
  const require = name => {
    if (name === 'cheerio' || name === 'cheerio-without-node-native' || name === 'react-native-cheerio') {
      return globalThis.__nuvioCheerio;
    }
    if (name === 'crypto-js') return globalThis.CryptoJS;
    if (name === 'axios') return globalThis.__nuvioAxios;
    if (name === 'util') {
      return {
        TextEncoder: globalThis.TextEncoder,
        TextDecoder: globalThis.TextDecoder,
        types: {},
      };
    }
    if (name === 'buffer') return { Buffer: globalThis.Buffer };
    if (name === 'node-fetch' || name === 'cross-fetch') return fetch;
    throw new Error("Module '" + name + "' is not available");
  };
  let __exportedGetStreams, __exportedOnSettings;
  (() => {
$normalizedScript
    if (typeof getStreams === 'function') __exportedGetStreams = getStreams;
    if (typeof onSettings === 'function') __exportedOnSettings = onSettings;
  })();
  const plugin = module.exports && (module.exports.default || module.exports);
  const target = (plugin && typeof plugin[$encodedFn] === 'function')
    ? plugin[$encodedFn]
    : (typeof globalThis[$encodedFn] === 'function'
      ? globalThis[$encodedFn]
      : ($encodedFn === 'getStreams' ? __exportedGetStreams : ($encodedFn === 'onSettings' ? __exportedOnSettings : undefined)));
  if (typeof target !== 'function') {
    globalThis.__nuvioResult = { done: true, error: 'Missing export: ' + $encodedFn };
    return;
  }
  const args = $encodedArgs;
  Promise.resolve().then(() => target(...args)).then(
    value => { globalThis.__nuvioResult = { done: true, value }; },
    err => { globalThis.__nuvioResult = { done: true, error: String(err && err.message ? err.message : err) }; }
  );
})();
''';
      final evalRes = runtime.evaluate(bootstrap);
      if (evalRes.isError) {
        throw RuntimeExecutionException(evalRes.stringResult);
      }

      final watch = Stopwatch()..start();
      while (watch.elapsed < request.timeout) {
        cancellationToken?.throwIfCancelled();
        runtime.executePendingJob();
        final poll = runtime.evaluate('JSON.stringify(globalThis.__nuvioResult)');
        if (poll.isError) {
          throw RuntimeExecutionException(poll.stringResult);
        }
        final state = jsonDecode(poll.stringResult) as Map;
        if (state['done'] == true) {
          if (state['error'] != null) {
            throw RuntimeExecutionException(
              'JS "${request.pluginId}.${request.entryFunction}" failed: ${state['error']}',
            );
          }
          return state['value'];
        }
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      throw RuntimeExecutionException(
        'JS "${request.pluginId}.${request.entryFunction}" timed out',
      );
    } finally {
      for (final timer in activeTimers) {
        timer.cancel();
      }
      activeTimers.clear();
      fetch.dispose();
      dom.clear();
      runtime.dispose();
    }
  }

  /// Rewrites top-level ESM `export` forms into CJS-compatible statements so
  /// plugins written with `export async function getStreams` or `export default`
  /// execute without SyntaxErrors inside the isolated function wrapper.
  static String _normalizeEsmExports(String code) => code
      .replaceAllMapped(
        RegExp(
          r'^\s*export\s+default\s+',
          multiLine: true,
        ),
        (_) => 'module.exports.default = ',
      )
      .replaceAllMapped(
        RegExp(
          r'^\s*export\s+(?=(?:async\s+)?function\b|const\b|let\b|var\b|class\b)',
          multiLine: true,
        ),
        (_) => '',
      )
      .replaceAllMapped(
        RegExp(
          r'^\s*export\s*\{([^}]+)\}\s*;?\s*$',
          multiLine: true,
        ),
        (match) {
          final names = (match.group(1) ?? '')
              .split(',')
              .map((s) => s.trim())
              .where((s) => s.isNotEmpty);
          final assignments = names.map((part) {
            final pieces = part.split(RegExp(r'\s+as\s+'));
            final local = pieces.first.trim();
            final exported = pieces.length > 1 ? pieces[1].trim() : local;
            return 'module.exports.$exported = $local;';
          });
          return assignments.join('\n');
        },
      );
}

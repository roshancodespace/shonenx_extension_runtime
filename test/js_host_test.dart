import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shonenx_extension_runtime/src/core/cancellation.dart';
import 'package:shonenx_extension_runtime/src/core/errors.dart';
import 'package:shonenx_extension_runtime/src/core/logging.dart';
import 'package:shonenx_extension_runtime/src/runtime/js/html_dom_bridge.dart';
import 'package:shonenx_extension_runtime/src/runtime/js/js_crypto_bridge.dart';
import 'package:shonenx_extension_runtime/src/runtime/js/js_fetch_bridge.dart';
import 'package:shonenx_extension_runtime/src/runtime/js/js_isolation_pool.dart';
import 'package:shonenx_extension_runtime/src/runtime/js/nuvio_polyfills.dart';

void main() {
  test('HtmlDomBridge handles :contains, :eq, traversal, and LRU eviction', () {
    final bridge = HtmlDomBridge(maxDocuments: 2);
    final root = bridge.handle([
      'load',
      '<div><ul><li class="item">Alpha</li><li class="item">Beta Link</li><li class="item">Gamma</li></ul></div>',
    ]);
    final containsMatches =
        bridge.handle(['select', root, 'li.item:contains("Beta")']) as List;
    expect(containsMatches, hasLength(1));
    expect(bridge.handle(['text', containsMatches.single]), 'Beta Link');

    final eqMatch = bridge.handle(['select', root, 'li.item:eq(2)']) as List;
    expect(bridge.handle(['text', eqMatch.single]), 'Gamma');

    final siblings = bridge.handle(['siblings', containsMatches.single]) as List;
    expect(siblings, hasLength(2));

    final closest = bridge.handle(['closest', containsMatches.single, 'ul']);
    expect(bridge.handle(['tag', closest]), 'ul');

    // LRU evicts oldest document after exceeding maxDocuments.
    bridge.handle(['load', '<p>Two</p>']);
    bridge.handle(['load', '<p>Three</p>']);
    expect(bridge.handle(['text', root]), isNull);
  });

  test('JsFetchBridge manages cookies, manual/auto redirects, binary body, and byte cap',
      () async {
    final seenCookies = <String?>[];
    final client = MockClient((request) async {
      seenCookies.add(request.headers['cookie'] ?? request.headers['Cookie']);
      if (request.url.path == '/login') {
        return http.Response(
          '',
          302,
          headers: {
            'location': 'https://site.example/final',
            'set-cookie': 'sid=abc123; Path=/; HttpOnly',
          },
        );
      }
      if (request.url.path == '/final') {
        return http.Response('hello world', 200);
      }
      return http.Response('x' * 500, 200);
    });

    final bridge = JsFetchBridge(httpClient: client, maxResponseBytes: 120);
    final manual = await bridge.fetch(
      url: 'https://site.example/login',
      followRedirects: false,
    );
    expect(manual['status'], 302);
    expect(manual['headers']['location'], 'https://site.example/final');

    final auto = await bridge.fetch(url: 'https://site.example/login');
    expect(auto['status'], 200);
    expect(auto['url'], 'https://site.example/final');
    expect(auto['body'], 'hello world');
    expect(utf8.decode(base64Decode(auto['bodyBase64'] as String)), 'hello world');
    expect(seenCookies.last, contains('sid=abc123'));

    final capped = await bridge.fetch(url: 'https://site.example/big');
    expect((capped['body'] as String).length, 120);
  });

  test('JsFetchBridge blocks unsafe schemes and private networks by default', () async {
    final client = MockClient((_) async => http.Response('ok', 200));
    final bridge = JsFetchBridge(httpClient: client);
    expect(
      () => bridge.fetch(url: 'file:///etc/passwd'),
      throwsFormatException,
    );
    expect(
      () => bridge.fetch(url: 'http://127.0.0.1:8080/secret'),
      throwsA(isA<HttpException>()),
    );
    expect(
      () => bridge.fetch(url: 'http://169.254.169.254/latest/meta-data'),
      throwsA(isA<HttpException>()),
    );
    expect(
      redactSensitiveHeaders({
        'Authorization': 'Bearer secret',
        'Cookie': 'sid=1',
        'Referer': 'https://example.com',
      }),
      {
        'Authorization': '<redacted>',
        'Cookie': '<redacted>',
        'Referer': 'https://example.com',
      },
    );
  });

  test('JsCryptoBridge computes digest, HMAC, and random bytes', () {
    final crypto = JsCryptoBridge();
    final sha256 = crypto.handle(['digestStringHex', 'SHA-256', 'hello']);
    expect(
      sha256,
      '2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824',
    );
    final hmac = crypto.handle(['hmacStringHex', 'SHA-256', 'key', 'msg']);
    expect((hmac as String).length, 64);
    final rand = crypto.handle(['randomHex', 16]) as String;
    expect(rand.length, 32);
  });

  test('JsIsolationPool enforces concurrency, timeout, and cancellation', () async {
    var current = 0;
    var peak = 0;
    final pool = JsIsolationPool(
      httpClient: MockClient((_) async => http.Response('', 200)),
      logger: FrameworkLogger(minLevel: LogLevel.error),
      maxConcurrency: 2,
      runner: (req, {required httpClient, required logger, cancellationToken}) async {
        current++;
        if (current > peak) peak = current;
        try {
          await Future<void>.delayed(Duration(milliseconds: req.args.first as int));
          cancellationToken?.throwIfCancelled();
          return req.pluginId;
        } finally {
          current--;
        }
      },
    );

    final results = await Future.wait([
      for (var i = 0; i < 5; i++)
        pool.execute(
          IsolatedJsRequest(
            pluginId: 'p$i',
            scriptCode: '',
            entryFunction: 'getStreams',
            args: const [25],
          ),
        ),
    ]);
    expect(results, ['p0', 'p1', 'p2', 'p3', 'p4']);
    expect(peak, lessThanOrEqualTo(2));

    expect(
      () => pool.execute(
        const IsolatedJsRequest(
          pluginId: 'slow',
          scriptCode: '',
          entryFunction: 'getStreams',
          args: [200],
          timeout: Duration(milliseconds: 30),
        ),
      ),
      throwsA(isA<RuntimeExecutionException>()),
    );

    final token = CancellationToken();
    final cancelledFuture = pool.execute(
      const IsolatedJsRequest(
        pluginId: 'cancel',
        scriptCode: '',
        entryFunction: 'getStreams',
        args: [100],
      ),
      cancellationToken: token,
    );
    final expectation = expectLater(
      cancelledFuture,
      throwsA(isA<ExtensionCancelledException>()),
    );
    await token.cancel();
    await expectation;

    await pool.dispose();
  });

  test('nuvioPolyfillScript executes cleanly and exposes expected globals', () async {
    final harness = '''
const __logs = [];
function sendMessage(channel, payload) {
  if (channel === 'jsLog') { __logs.push(JSON.parse(payload)); return; }
  if (channel === 'jsCrypto') {
    const [op, a] = JSON.parse(payload);
    if (op === 'randomHex') return 'ab'.repeat(a);
    return '00'.repeat(32);
  }
  if (channel === 'jsTimer') return Promise.resolve();
  return Promise.resolve({ ok: true, status: 200, url: 'https://x.test', headers: { 'content-type': 'application/json' }, body: '{"ok":true}', bodyBase64: 'e30=' });
}
$nuvioPolyfillScript
(async () => {
  const u = new URL('/path?a=1', 'https://example.org/base');
  const encoded = new TextEncoder().encode('hi');
  const decoded = new TextDecoder().decode(encoded);
  const res = await globalThis.__nuvioFetch('https://example.org/api');
  const json = await res.json();
  const uuid = crypto.randomUUID();
  const hash = CryptoJS.SHA256('abc').toString();
  console.info('ok');
  let wasmErr = '';
  try { await WebAssembly.instantiate(new Uint8Array(0)); } catch (e) { wasmErr = e.message; }
  process.stdout.write(JSON.stringify({ href: u.href, a: u.searchParams.get('a'), decoded, json, uuidLen: uuid.length, hashLen: hash.length, wasmErr, logCount: __logs.length }));
})();
''';
    final result = await Process.run('node', ['-e', harness]);
    expect(result.exitCode, 0, reason: result.stderr.toString());
    final lastLine = result.stdout.toString().trim().split('\n').last;
    final parsed = jsonDecode(lastLine) as Map<String, dynamic>;
    expect(parsed['href'], 'https://example.org/path?a=1');
    expect(parsed['a'], '1');
    expect(parsed['decoded'], 'hi');
    expect(parsed['json'], {'ok': true});
    expect(parsed['uuidLen'], 36);
    expect(parsed['hashLen'], 64);
    expect(parsed['wasmErr'], contains('WebAssembly is not supported'));
  });
}

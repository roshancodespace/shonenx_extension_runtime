import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shonenx_extension_runtime/src/core/cancellation.dart';
import 'package:shonenx_extension_runtime/src/core/errors.dart';
import 'package:shonenx_extension_runtime/src/core/logging.dart';
import 'package:shonenx_extension_runtime/src/runtime/js/crypto_js_bundle.dart';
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

  test('nuvioPolyfillScript and cryptoJsBundle execute cleanly in isolated VM', () async {
    final polyB64 = base64Encode(utf8.encode(nuvioPolyfillScript));
    final cryptoB64 = base64Encode(utf8.encode(cryptoJsBundle));
    final harness = '''
const vm = require('vm');
const logs = [];
const ctx = vm.createContext({
  sendMessage(channel, payload) {
    if (channel === 'jsLog') { logs.push(JSON.parse(payload)); return; }
    if (channel === 'jsCrypto') {
      const [op, a] = JSON.parse(payload);
      if (op === 'randomHex') return '0123456789abcdef'.repeat(Math.ceil(a / 8)).slice(0, a * 2);
      return '00'.repeat(32);
    }
    if (channel === 'jsTimer') return Promise.resolve();
    return Promise.resolve({ ok: true, status: 200, url: 'https://x.test', headers: { 'content-type': 'application/json' }, body: '{"ok":true}', bodyBase64: 'e30=' });
  }
});
vm.runInContext(Buffer.from('$polyB64', 'base64').toString('utf8'), ctx);
vm.runInContext(Buffer.from('$cryptoB64', 'base64').toString('utf8'), ctx);
vm.runInContext('globalThis.fetch = globalThis.__nuvioFetch;', ctx);
vm.runInContext(`(async () => {
  const u = new URL('/path?a=1', 'https://example.org/base');
  const encoded = new TextEncoder().encode('hi');
  const decoded = new TextDecoder().decode(encoded);
  const b1 = Buffer.from('hello', 'utf8');
  const b2 = Buffer.from(b1.toString('base64'), 'base64');
  const bConcat = Buffer.concat([Buffer.from('ab'), Buffer.from('cd')]);
  const key = CryptoJS.enc.Utf8.parse('1234567890123456');
  const iv = CryptoJS.enc.Utf8.parse('abcdef0123456789');
  const cbcEnc = CryptoJS.AES.encrypt('secret payload', key, { iv, mode: CryptoJS.mode.CBC, padding: CryptoJS.pad.Pkcs7 });
  const cbcDec = CryptoJS.AES.decrypt(cbcEnc, key, { iv, mode: CryptoJS.mode.CBC, padding: CryptoJS.pad.Pkcs7 }).toString(CryptoJS.enc.Utf8);
  const ecbEnc = CryptoJS.AES.encrypt('0123456789abcdef', key, { mode: CryptoJS.mode.ECB, padding: CryptoJS.pad.NoPadding });
  const ecbDec = CryptoJS.AES.decrypt(ecbEnc, key, { mode: CryptoJS.mode.ECB, padding: CryptoJS.pad.NoPadding }).toString(CryptoJS.enc.Latin1);
  const hmacMd5 = CryptoJS.HmacMD5('message', 'secret').toString();
  const randHex = CryptoJS.lib.WordArray.random(16).toString();
  const waU8 = CryptoJS.lib.WordArray.create(new Uint8Array([0x68, 0x69])).toString(CryptoJS.enc.Utf8);
  const res = await globalThis.fetch('https://example.org/api');
  const json = await res.json();
  const uuid = crypto.randomUUID();
  const hash = CryptoJS.SHA256('abc').toString();
  console.info('ok');
  let wasmErr = '';
  try { await WebAssembly.instantiate(new Uint8Array(0)); } catch (e) { wasmErr = e.message; }
  return {
    href: u.href,
    a: u.searchParams.get('a'),
    decoded,
    bufB64: b2.toString('utf8'),
    bufHex: Buffer.from('hi').toString('hex'),
    bufConcat: bConcat.toString('utf8'),
    isBuf: Buffer.isBuffer(b1),
    cbcDec,
    ecbDec,
    hmacMd5,
    randLen: randHex.length,
    waU8,
    json,
    uuidLen: uuid.length,
    hash,
    wasmErr,
  };
})()`, ctx).then(out => {
  process.stdout.write(JSON.stringify({ ...out, logCount: logs.length }));
}, err => {
  console.error(err);
  process.exit(1);
});
''';
    final result = await Process.run('node', ['-e', harness]);
    expect(result.exitCode, 0, reason: result.stderr.toString());
    final lastLine = result.stdout.toString().trim().split('\n').last;
    final parsed = jsonDecode(lastLine) as Map<String, dynamic>;
    expect(parsed['href'], 'https://example.org/path?a=1');
    expect(parsed['a'], '1');
    expect(parsed['decoded'], 'hi');
    expect(parsed['bufB64'], 'hello');
    expect(parsed['bufHex'], '6869');
    expect(parsed['bufConcat'], 'abcd');
    expect(parsed['isBuf'], isTrue);
    expect(parsed['cbcDec'], 'secret payload');
    expect(parsed['ecbDec'], '0123456789abcdef');
    expect(parsed['hmacMd5'], '7e0d0767775312154ba16fd3af9771a2');
    expect(parsed['randLen'], 32);
    expect(parsed['waU8'], 'hi');
    expect(parsed['json'], {'ok': true});
    expect(parsed['uuidLen'], 36);
    expect(
      parsed['hash'],
      'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
    );
    expect(parsed['wasmErr'], contains('WebAssembly is not supported'));
    expect(parsed['logCount'], 1);
  });
}

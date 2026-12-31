import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shonenx_extension_runtime/src/runtime/js/js_web_polyfills.dart';
import 'package:shonenx_extension_runtime/src/runtime/js/lnreader_host.dart';
import 'package:shonenx_extension_runtime/src/runtime/js/lnreader_html.dart';

void main() {
  test(
      'LNReader CommonJS host supports current parser, fetch, errors and storage',
      () async {
    const fixture = '''
<html><body><a href="/book"><img src="/cover.jpg">Book &amp; Story</a></body></html>
''';
    final events = LnReaderHtmlBridge().handle(['parseEvents', fixture]);
    final pauseEvents = LnReaderHtmlBridge().handle(
      ['parseEvents', '<p>First</p><p>Second</p>'],
    );
    final module = buildLnReaderModule('lnreader:test', r'''
const {Parser} = require('htmlparser2');
const {fetchApi, fetchText} = require('@libs/fetch');
const {storage} = require('@libs/storage');
const {checkResponse, assertNoChallenge} = require('@libs/pluginError');
exports.default = {
  async popularNovels() {
    const response = checkResponse(await fetchApi('https://example.org/list', {
      headers: new Headers({Referer:'https://example.org/'}),
    }));
    const items = [];
    let path, cover, name;
    const parser = new Parser({
      onopentag(tag, attrs) {
        if (tag === 'a') path = attrs.href;
        if (tag === 'img') cover = new URL(attrs.src, response.url).href;
      },
      ontext(text) { if(path && text.trim()) name = text; },
      onclosetag(tag) {
        if(tag === 'a') { items.push({path,cover,name}); path = null; }
      }
    });
    parser.write(await response.text());
    parser.end();
    storage.set('novels', items);
    return items;
  },
  async searchNovels() { return storage.get('novels'); },
  async parseNovel(path) { return { path, chapters: [{path:'/chapter',name:'Chapter 1'}] }; },
  async parsePage() {
    const text = [];
    const parser = new Parser({
      ontext(value) {
        if (value.trim()) { text.push(value); parser.pause(); }
      },
      onend() { text.push('end'); }
    });
    parser.end('<p>First</p><p>Second</p>');
    const paused = text.slice();
    parser.resume();
    parser.resume();
    return {chapters: [], paused, text, voidElement: parser.isVoidElement('img')};
  },
  async parseChapter() { return fetchText('https://example.org/chapter', {
    headers: [['Referer', 'https://example.org/'], ['X-Test', 'one'], ['x-test', 'two']]
  }); },
  async errors() {
    const outcomes = {};
    for (const path of ['denied', 'unavailable', 'challenge']) {
      try {
        checkResponse(await fetchApi('https://example.org/' + path));
      } catch (error) {
        outcomes[path] = {name: error.name, code: error.code, status: error.status};
      }
    }
    assertNoChallenge('<title>Redirecting to catalog</title>', 'https://example.org/');
    assertNoChallenge('<title>Cloudflare documentation</title>', 'https://example.org/');
    try {
      assertNoChallenge('<title>Just a moment...</title><script src="/cdn-cgi/challenge-platform/x"></script>',
        'https://example.org/');
    } catch (error) {
      outcomes.htmlChallenge = error.name;
    }
    return outcomes;
  }
};
''');
    final harness = '''
const vm = require('vm');
const requests = [];
const ctx = vm.createContext({
  sendMessage(channel, payload) {
    const data = JSON.parse(payload);
    if (channel === 'lnReaderHtml') return data[1].includes('First') ? ${jsonEncode(pauseEvents)} : ${jsonEncode(events)};
    if (channel !== 'jsFetch') return null;
    requests.push(data);
    if (data.url.endsWith('/denied')) return Promise.resolve({ok:false,status:403,url:data.url,headers:{}});
    if (data.url.endsWith('/unavailable')) return Promise.resolve({ok:false,status:503,url:data.url,headers:{}});
    if (data.url.endsWith('/challenge')) return Promise.resolve({ok:false,status:403,url:data.url,headers:{'cf-mitigated':'challenge'}});
    const body = data.url.endsWith('/chapter') ? '<p>Chapter text</p>' : ${jsonEncode(fixture)};
    return Promise.resolve({ok: true, status: 200, url: data.url,
      headers: {'content-type':'text/html'}, body, bodyBase64: Buffer.from(body).toString('base64')});
  }
});
vm.runInContext(${jsonEncode("(() => { $jsWebPolyfills })();")}, ctx);
vm.runInContext(${jsonEncode(module)}, ctx);
vm.runInContext(`(async () => ({
  popular: await popularNovels(1, false),
  search: await searchNovels('book', 1),
  detail: await parseNovel('/book'),
  page: await parsePage('/book', '2'),
  chapter: await parseChapter('/chapter'),
  errors: await plugin.errors()
}))()`, ctx).then(result => {
  process.stdout.write(JSON.stringify({result, requests}));
}, error => { console.error(error); process.exit(1); });
''';
    final result = await Process.run('node', ['-e', harness]);
    expect(result.exitCode, 0, reason: result.stderr.toString());
    final raw = jsonDecode(result.stdout.toString()) as Map;
    final data = raw['result'] as Map;
    expect(data['popular'], [
      {
        'path': '/book',
        'cover': 'https://example.org/cover.jpg',
        'name': 'Book & Story'
      },
    ]);
    expect(data['search'], data['popular']);
    expect(data['detail']['chapters'], hasLength(1));
    expect(data['page']['chapters'], isEmpty);
    expect(data['page']['paused'], ['First']);
    expect(data['page']['text'], ['First', 'Second', 'end']);
    expect(data['page']['voidElement'], isTrue);
    expect(data['chapter'], '<p>Chapter text</p>');
    final errors = data['errors'] as Map;
    expect(errors['denied'], {
      'name': 'PluginError',
      'code': 'HTTP access denied.',
      'status': 403,
    });
    expect(errors['unavailable'], {
      'name': 'PluginError',
      'code': 'HTTP request failed.',
      'status': 503,
    });
    expect(errors['challenge']['name'], 'WebsiteVerificationRequired');
    expect(errors['htmlChallenge'], 'WebsiteVerificationRequired');
    final requests = raw['requests'] as List;
    expect(requests.first['scope'], 'lnreader:test');
    expect(requests.first['headers']['referer'], 'https://example.org/');
    expect(requests.first['headers']['user-agent'], contains('Android'));
    expect(requests.first['headers']['cache-control'], 'max-age=0');
    expect(requests.first['headers']['sec-fetch-mode'], 'cors');
    final chapterRequest = requests.cast<Map>().firstWhere(
          (request) => request['url'].toString().endsWith('/chapter'),
        );
    expect(chapterRequest['headers']['referer'], 'https://example.org/');
    expect(chapterRequest['headers']['x-test'], 'one, two');
    expect(chapterRequest['headers'], isNot(contains('0')));
  });
}

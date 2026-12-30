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
    final module = buildLnReaderModule('lnreader:test', r'''
const {Parser} = require('htmlparser2');
const {fetchApi, fetchText} = require('@libs/fetch');
const {storage} = require('@libs/storage');
const {checkResponse} = require('@libs/pluginError');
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
  async parsePage() { return {chapters: []}; },
  async parseChapter() { return fetchText('https://example.org/chapter'); }
};
''');
    final harness = '''
const vm = require('vm');
const requests = [];
const ctx = vm.createContext({
  sendMessage(channel, payload) {
    const data = JSON.parse(payload);
    if (channel === 'lnReaderHtml') return ${jsonEncode(events)};
    if (channel !== 'jsFetch') return null;
    requests.push(data);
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
  chapter: await parseChapter('/chapter')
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
    expect(data['chapter'], '<p>Chapter text</p>');
    final requests = raw['requests'] as List;
    expect(requests.first['scope'], 'lnreader:test');
    expect(requests.first['headers']['referer'], 'https://example.org/');
    expect(requests.first['headers']['user-agent'], contains('Android'));
  });
}

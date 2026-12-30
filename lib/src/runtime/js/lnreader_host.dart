import 'dart:convert';

String buildLnReaderModule(String scope, String code) => '''
const plugin = (() => {
  const __scope = ${jsonEncode(scope)};
  $lnReaderHostScript
  return (() => {
    const module = {exports: {}};
    const exports = module.exports;
    $code
    return module.exports.default || module.exports;
  })();
})();
const popularNovels = (page, latest) => plugin.popularNovels(page, {
  showLatestNovels: latest,
  filters: plugin.filters && Object.fromEntries(Object.entries(plugin.filters)
    .map(([key, filter]) => [key, {type: filter.type, value: filter.value}]))
});
const searchNovels = (query, page) => plugin.searchNovels(query, page);
const parseNovel = path => plugin.parseNovel(path);
const parsePage = (path, page) => plugin.parsePage(path, page);
const parseChapter = path => plugin.parseChapter(path);
''';

const lnReaderHostScript = r'''
  const fetch = (url, init) => globalThis.__runtimeFetch(url, init, __scope);
  const fetchApi = (url, init = {}) => {
    const headers = new Headers(init.headers);
    if (!headers.has('user-agent')) headers.set('User-Agent',
      'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Mobile Safari/537.36');
    if (!headers.has('accept')) headers.set('Accept', '*/*');
    if (!headers.has('accept-language')) headers.set('Accept-Language', '*');
    return fetch(url, {...init, headers});
  };
  const fetchText = async (url, init, encoding) => {
    const response = await fetchApi(url, init);
    if (!response.ok) throw httpError(response.status, undefined, response.url);
    return encoding ? new TextDecoder(encoding).decode(await response.arrayBuffer()) : response.text();
  };
  const console = Object.fromEntries(['log','debug','info','warn','error'].map(level =>
    [level, (...args) => {
      try {
        sendMessage('lnReaderLog', JSON.stringify({scope: __scope, level,
          message: args.map(arg => typeof arg === 'object' ? JSON.stringify(arg) : String(arg)).join(' ').slice(0, 4096)}));
      } catch (_) {}
    }]));
  class Parser {
    constructor(callbacks = {}) { this.callbacks = callbacks; this.reset(); }
    reset() { this.buffer = ''; }
    write(chunk) { this.buffer += String(chunk); }
    end(chunk) {
      if (chunk != null) this.write(chunk);
      const events = sendMessage('lnReaderHtml', JSON.stringify(['parseEvents', this.buffer]));
      this.reset();
      const names = {open: 'onopentag', close: 'onclosetag', text: 'ontext', comment: 'oncomment'};
      for (const [type, ...args] of events) this.callbacks[names[type]]?.(...args);
      this.callbacks.onend?.();
    }
    parseComplete(html) { this.reset(); this.end(html); }
  }
  const entries = Object.create(null);
  const storage = {
    set(key, value, expires) { entries[key] = {created: new Date(), value, expires: expires instanceof Date ? expires.getTime() : expires}; },
    get(key, raw = false) {
      const item = entries[key];
      if (item && item.expires && Date.now() > item.expires) { delete entries[key]; return undefined; }
      return raw ? item : item?.value;
    },
    getAllKeys: () => Object.keys(entries),
    delete(key) { delete entries[key]; },
    clearAll() { for (const key of Object.keys(entries)) delete entries[key]; }
  };
  const browserStorage = () => {
    const items = Object.create(null);
    return {
      getItem: key => items[key] ?? null,
      setItem: (key, value) => { items[key] = String(value); },
      removeItem: key => { delete items[key]; },
      clear: () => { for (const key of Object.keys(items)) delete items[key]; },
      key: index => Object.keys(items)[index] ?? null,
      get length() { return Object.keys(items).length; }
    };
  };
  const localStorage = browserStorage(), sessionStorage = browserStorage();
  const PluginError = {
    Captcha: 'Captcha error, please open in webview',
    Cloudflare: 'Cloudflare is blocking requests. Try again later.',
    RateLimited: 'Too many requests (429). Please try again later.',
    NotFound: 'Content not found (404), it may have been removed from this source.',
    NovelNotFound: 'Novel not found (404), it may have been removed from this source.',
    ChapterNotFound: 'Chapter not found (404), it may have been removed from this source.',
    AuthRequired: 'Authentication required. Please log in via WebView.',
    EmptyContent: 'No readable content was found.',
    InvalidResponse: 'Invalid response from source.',
    NetworkError: 'Could not reach site, please try to open in webview.'
  };
  const createPluginError = (code, options = {}) => Object.assign(new Error(options.message || code),
    {name: 'PluginError', code, status: options.status, url: options.url});
  const httpError = (status, message, url) => createPluginError({
    401: PluginError.AuthRequired, 403: PluginError.Cloudflare, 404: PluginError.NotFound,
    429: PluginError.RateLimited, 503: PluginError.Cloudflare
  }[status] || PluginError.NetworkError, {status, message: message || 'HTTP ' + status, url});
  const checkResponse = (response, options = {}) => {
    if (response.ok || (options.search && response.status === 404)) return response;
    if (response.status === 404 && options.notFoundCode)
      throw createPluginError(options.notFoundCode, {status: 404, message: options.message, url: response.url});
    throw httpError(response.status, options.message, response.url);
  };
  const isChallengeHtml = html => /<title[^>]*>\s*(?:just a moment|attention required|bot verification|one moment|redirecting|you are being redirected|[^<]*cloudflare)/i.test(html);
  const assertNoChallenge = (html, requestUrl, responseUrl, message) => {
    if (isChallengeHtml(html)) throw createPluginError(PluginError.Captcha, {status: 403, message, url: responseUrl || requestUrl});
  };
  const isPluginError = error => error instanceof Error && Object.values(PluginError).includes(error.code);
  const require = name => {
    switch (name) {
      case 'cheerio': return lnReaderCheerio;
      case 'htmlparser2': return {Parser};
      case '@libs/fetch': return {fetchApi, fetchText};
      case '@libs/storage': return {storage, localStorage, sessionStorage};
      case '@libs/pluginError': return {PluginError, createPluginError, httpError, checkResponse, isChallengeHtml, assertNoChallenge, isPluginError};
      case '@libs/novelStatus': return {NovelStatus: {
        Unknown: 'Unknown', Ongoing: 'Ongoing', Completed: 'Completed',
        Licensed: 'Licensed', PublishingFinished: 'Publishing Finished',
        Cancelled: 'Cancelled', OnHiatus: 'On Hiatus', STUB: 'STUB', Inactive: 'Inactive'
      }};
      case '@libs/filterInputs': return {FilterTypes: {
        TextInput: 'Text', Picker: 'Picker', CheckboxGroup: 'Checkbox',
        Switch: 'Switch', ExcludableCheckboxGroup: 'XCheckbox', MultiText: 'MultiText'
      }};
      case '@libs/isAbsoluteUrl': return {isUrlAbsolute: url => /^[a-z][a-z0-9+.-]*:/i.test(url)};
      case 'urlencode': return {encode: encodeURIComponent, decode: decodeURIComponent};
      default: throw new Error('LNReader host library not implemented: ' + name);
    }
  };
''';

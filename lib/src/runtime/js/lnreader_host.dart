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
    init = init ?? {};
    const headers = new Headers(init.headers);
    if (!headers.has('user-agent')) headers.set('User-Agent',
      'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Mobile Safari/537.36');
    if (!headers.has('accept')) headers.set('Accept', '*/*');
    if (!headers.has('accept-language')) headers.set('Accept-Language', '*');
    if (!headers.has('cache-control')) headers.set('Cache-Control', 'max-age=0');
    if (!headers.has('sec-fetch-mode')) headers.set('Sec-Fetch-Mode', 'cors');
    return fetch(url, {...init, headers});
  };
  const fetchText = async (url, init, encoding) => {
    const response = await fetchApi(url, init);
    checkResponse(response);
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
    reset() { this.buffer = ''; this.events = []; this.paused = false; this.ended = false; this.cursor = 0; }
    write(chunk) { this.buffer += String(chunk); }
    pause() { this.paused = true; }
    resume() { this.paused = false; this.drain(); }
    isVoidElement(tag) {
      return /^(area|base|br|col|embed|hr|img|input|keygen|link|meta|param|source|track|wbr)$/i.test(tag);
    }
    drain() {
      const names = {open: 'onopentag', close: 'onclosetag', text: 'ontext', comment: 'oncomment'};
      while (!this.paused && this.cursor < this.events.length) {
        const [type, ...args] = this.events[this.cursor++];
        this.callbacks[names[type]]?.(...args);
      }
      if (!this.paused && this.ended) {
        this.ended = false;
        this.events = [];
        this.cursor = 0;
        this.callbacks.onend?.();
      }
    }
    end(chunk) {
      if (chunk != null) this.write(chunk);
      this.events = sendMessage('lnReaderHtml', JSON.stringify(['parseEvents', this.buffer]));
      this.buffer = '';
      this.cursor = 0;
      this.ended = true;
      this.drain();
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
    HttpError: 'HTTP request failed.',
    AccessDenied: 'HTTP access denied.',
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
    401: PluginError.AuthRequired, 403: PluginError.AccessDenied, 404: PluginError.NotFound,
    429: PluginError.RateLimited
  }[status] || PluginError.HttpError, {status, message: message || 'HTTP ' + status, url});
  const checkResponse = (response, options = {}) => {
    if (response.headers?.get('cf-mitigated')?.toLowerCase() === 'challenge')
      throw Object.assign(createPluginError(PluginError.Captcha, {status: response.status, url: response.url}),
        {name: 'WebsiteVerificationRequired'});
    if (response.ok || (options.search && response.status === 404)) return response;
    if (response.status === 404 && options.notFoundCode)
      throw createPluginError(options.notFoundCode, {status: 404, message: options.message, url: response.url});
    throw httpError(response.status, options.message, response.url);
  };
  const isChallengeHtml = html =>
    /(?:\/cdn-cgi\/challenge-platform\/|\b_cf_chl_opt\b)/i.test(html) &&
    /<title[^>]*>\s*(?:just a moment|attention required)/i.test(html);
  const assertNoChallenge = (html, requestUrl, responseUrl, message) => {
    if (isChallengeHtml(html))
      throw Object.assign(createPluginError(PluginError.Captcha, {message, url: responseUrl || requestUrl}),
        {name: 'WebsiteVerificationRequired'});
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

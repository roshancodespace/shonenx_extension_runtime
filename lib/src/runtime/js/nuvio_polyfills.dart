/// JavaScript polyfills for isolated Nuvio plugin execution inside QuickJS.
///
/// Matches the surface exposed by `NuvioMedia/NuvioMobile`'s `JsBindings.kt`
/// without requiring a Node.js runtime or mutating Sora/LNReader globals.
const String nuvioPolyfillScript = r'''
(() => {
  if (typeof globalThis.global === 'undefined') globalThis.global = globalThis;
  if (typeof globalThis.window === 'undefined') globalThis.window = globalThis;
  if (typeof globalThis.self === 'undefined') globalThis.self = globalThis;

  // Console forwarding to FrameworkLogger.
  const __log = (level, args) => {
    try {
      sendMessage('jsLog', JSON.stringify({
        level,
        message: args.map(v => {
          if (v === undefined) return 'undefined';
          if (v === null) return 'null';
          if (typeof v === 'object') {
            try { return JSON.stringify(v); } catch (_) { return String(v); }
          }
          return String(v);
        }).join(' ').slice(0, 4096)
      }));
    } catch (_) {}
  };
  globalThis.console = {
    log: (...args) => __log('debug', args),
    info: (...args) => __log('info', args),
    warn: (...args) => __log('warn', args),
    error: (...args) => __log('error', args),
    debug: (...args) => __log('debug', args),
  };

  // Timers backed by host async delays (capped at 60s).
  let __timerSeq = 0;
  const __timers = Object.create(null);
  const __clampDelay = (ms, interval) => {
    let d = Number(ms);
    if (!Number.isFinite(d) || d < 0) d = 0;
    d = Math.min(Math.floor(d), 60000);
    return interval && d < 1 ? 1 : d;
  };
  globalThis.setTimeout = (cb, delay, ...args) => {
    if (typeof cb !== 'function') throw new TypeError('Timer callback must be a function');
    const id = ++__timerSeq;
    __timers[id] = true;
    sendMessage('jsTimer', JSON.stringify({ ms: __clampDelay(delay, false) })).then(() => {
      if (!__timers[id]) return;
      delete __timers[id];
      try { cb(...args); } catch (e) { console.error(e); }
    }, () => { delete __timers[id]; });
    return id;
  };
  globalThis.clearTimeout = id => { delete __timers[id]; };
  globalThis.setInterval = (cb, delay, ...args) => {
    if (typeof cb !== 'function') throw new TypeError('Timer callback must be a function');
    const id = ++__timerSeq;
    const ms = __clampDelay(delay, true);
    __timers[id] = true;
    const tick = () => {
      sendMessage('jsTimer', JSON.stringify({ ms })).then(() => {
        if (!__timers[id]) return;
        try { cb(...args); } catch (e) { console.error(e); }
        if (__timers[id]) tick();
      }, () => { delete __timers[id]; });
    };
    tick();
    return id;
  };
  globalThis.clearInterval = id => { delete __timers[id]; };

  // Base64 helpers.
  const __b64 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
  if (typeof globalThis.btoa === 'undefined') {
    globalThis.btoa = value => {
      const s = String(value);
      let out = '';
      for (let i = 0; i < s.length; i += 3) {
        const a = s.charCodeAt(i), b = s.charCodeAt(i + 1) || 0, c = s.charCodeAt(i + 2) || 0;
        if (a > 255 || b > 255 || c > 255) throw new Error('InvalidCharacterError');
        const n = (a << 16) | (b << 8) | c;
        out += __b64[(n >> 18) & 63] + __b64[(n >> 12) & 63] +
          (i + 1 < s.length ? __b64[(n >> 6) & 63] : '=') +
          (i + 2 < s.length ? __b64[n & 63] : '=');
      }
      return out;
    };
  }
  if (typeof globalThis.atob === 'undefined') {
    globalThis.atob = value => {
      let out = '', bits = 0, n = 0;
      for (const ch of String(value).replace(/\s/g, '').replace(/=+$/, '')) {
        const v = __b64.indexOf(ch);
        if (v < 0) throw new Error('InvalidCharacterError');
        n = (n << 6) | v; bits += 6;
        if (bits >= 8) { bits -= 8; out += String.fromCharCode((n >> bits) & 255); }
      }
      return out;
    };
  }

  // TextEncoder / TextDecoder (UTF-8).
  if (typeof globalThis.TextEncoder === 'undefined') {
    globalThis.TextEncoder = class TextEncoder {
      encode(str = '') {
        const s = unescape(encodeURIComponent(String(str)));
        const out = new Uint8Array(s.length);
        for (let i = 0; i < s.length; i++) out[i] = s.charCodeAt(i);
        return out;
      }
    };
  }
  if (typeof globalThis.TextDecoder === 'undefined') {
    globalThis.TextDecoder = class TextDecoder {
      constructor(label = 'utf-8') { this.encoding = String(label).toLowerCase(); }
      decode(input) {
        if (!input) return '';
        const bytes = input instanceof Uint8Array
          ? input
          : new Uint8Array(input.buffer || input, input.byteOffset || 0, input.byteLength || input.length || 0);
        let bin = '';
        for (let i = 0; i < bytes.length; i++) bin += String.fromCharCode(bytes[i]);
        if (this.encoding === 'latin1' || this.encoding === 'iso-8859-1') return bin;
        try {
          return decodeURIComponent(escape(bin));
        } catch (_) {
          return bin;
        }
      }
    };
  }

  // AbortController / AbortSignal.
  if (typeof globalThis.AbortSignal === 'undefined') {
    globalThis.AbortSignal = class AbortSignal {
      constructor() { this.aborted = false; this.reason = undefined; this._listeners = []; }
      addEventListener(type, fn) { if (type === 'abort' && typeof fn === 'function') this._listeners.push(fn); }
      removeEventListener(type, fn) { if (type === 'abort') this._listeners = this._listeners.filter(l => l !== fn); }
    };
  }
  if (typeof globalThis.AbortController === 'undefined') {
    globalThis.AbortController = class AbortController {
      constructor() { this.signal = new AbortSignal(); }
      abort(reason) {
        if (this.signal.aborted) return;
        this.signal.aborted = true;
        this.signal.reason = reason;
        for (const fn of this.signal._listeners) {
          try { fn({ type: 'abort' }); } catch (_) {}
        }
      }
    };
  }

  // URL / URLSearchParams.
  if (typeof globalThis.URLSearchParams === 'undefined') {
    globalThis.URLSearchParams = class URLSearchParams {
      constructor(init) {
        this._pairs = [];
        if (typeof init === 'string') {
          init.replace(/^\?/, '').split('&').filter(Boolean).forEach(part => {
            const idx = part.indexOf('=');
            const k = idx >= 0 ? part.slice(0, idx) : part;
            const v = idx >= 0 ? part.slice(idx + 1) : '';
            this._pairs.push([decodeURIComponent(k.replace(/\+/g, ' ')), decodeURIComponent(v.replace(/\+/g, ' '))]);
          });
        } else if (Array.isArray(init)) {
          init.forEach(pair => { if (pair && pair.length >= 2) this._pairs.push([String(pair[0]), String(pair[1])]); });
        } else if (init && typeof init === 'object') {
          Object.keys(init).forEach(k => this._pairs.push([k, String(init[k])]));
        }
      }
      get(k) { const f = this._pairs.find(([key]) => key === String(k)); return f ? f[1] : null; }
      getAll(k) { return this._pairs.filter(([key]) => key === String(k)).map(([, v]) => v); }
      has(k) { return this._pairs.some(([key]) => key === String(k)); }
      append(k, v) { this._pairs.push([String(k), String(v)]); }
      set(k, v) { this.delete(k); this.append(k, v); }
      delete(k) { this._pairs = this._pairs.filter(([key]) => key !== String(k)); }
      keys() { return this._pairs.map(([k]) => k); }
      values() { return this._pairs.map(([, v]) => v); }
      entries() { return this._pairs.slice(); }
      forEach(fn) { this._pairs.forEach(([k, v]) => fn(v, k, this)); }
      sort() { this._pairs.sort((a, b) => a[0] < b[0] ? -1 : (a[0] > b[0] ? 1 : 0)); }
      toString() { return this._pairs.map(([k, v]) => `${encodeURIComponent(k)}=${encodeURIComponent(v)}`).join('&'); }
    };
  }
  if (typeof globalThis.URL === 'undefined') {
    globalThis.URL = class URL {
      constructor(input, base) {
        let full = String(input);
        if (base && !/^[a-z][a-z0-9+.-]*:\/\//i.test(full)) {
          const b = String(base);
          if (full.startsWith('/')) {
            const origin = b.match(/^(https?:\/\/[^\/]+)/i);
            full = (origin ? origin[1] : '') + full;
          } else {
            full = b.replace(/\/[^\/]*$/, '/') + full;
          }
        }
        const m = full.match(/^([a-z][a-z0-9+.-]*:)\/\/([^\/?#]*)([^?#]*)(\?[^#]*)?(#.*)?$/i);
        if (!m) throw new TypeError('Invalid URL: ' + full);
        this.protocol = m[1].toLowerCase();
        this.host = m[2];
        const hp = m[2].split(':');
        this.hostname = hp[0];
        this.port = hp[1] || '';
        this.origin = this.protocol + '//' + this.host;
        this.pathname = m[3] || '/';
        this.search = m[4] || '';
        this.hash = m[5] || '';
        this.searchParams = new URLSearchParams(this.search);
        this.href = this.origin + this.pathname + this.search + this.hash;
      }
      toString() { return this.href; }
    };
  }

  // Process env shim for plugins referencing process.env.
  if (typeof globalThis.process === 'undefined') {
    globalThis.process = { env: {} };
  } else if (!globalThis.process.env) {
    globalThis.process.env = {};
  }

  // Headers polyfill.
  if (typeof globalThis.Headers === 'undefined') {
    globalThis.Headers = class Headers {
      constructor(init) {
        this._map = Object.create(null);
        if (!init) return;
        if (typeof init.forEach === 'function') {
          init.forEach((v, k) => this.append(k, v));
        } else if (Array.isArray(init)) {
          init.forEach(pair => { if (pair && pair.length >= 2) this.append(pair[0], pair[1]); });
        } else if (typeof init === 'object') {
          Object.keys(init).forEach(k => { if (init[k] != null) this.set(k, init[k]); });
        }
      }
      _key(name) { return String(name).toLowerCase(); }
      get(name) { const k = this._key(name); return Object.prototype.hasOwnProperty.call(this._map, k) ? this._map[k] : null; }
      getSetCookie() { const v = this.get('set-cookie'); return v ? [v] : []; }
      has(name) { return Object.prototype.hasOwnProperty.call(this._map, this._key(name)); }
      set(name, value) { this._map[this._key(name)] = String(value); }
      append(name, value) {
        const k = this._key(name);
        this._map[k] = Object.prototype.hasOwnProperty.call(this._map, k)
          ? `${this._map[k]}, ${String(value)}`
          : String(value);
      }
      delete(name) { delete this._map[this._key(name)]; }
      keys() { return Object.keys(this._map); }
      values() { return Object.values(this._map); }
      entries() { return Object.entries(this._map); }
      forEach(fn) { Object.entries(this._map).forEach(([k, v]) => fn(v, k, this)); }
    };
  }

  // Fetch polyfill backed by cancelable JsFetchBridge.
  const __normalizeHeaders = h => {
    const out = {};
    if (!h) return out;
    if (typeof h.forEach === 'function') {
      h.forEach((v, k) => { out[k] = String(v); });
      return out;
    }
    if (Array.isArray(h)) {
      h.forEach(pair => { if (pair && pair.length >= 2) out[pair[0]] = String(pair[1]); });
      return out;
    }
    Object.keys(h).forEach(k => { if (h[k] != null) out[k] = String(h[k]); });
    return out;
  };
  const __bytesToB64 = bytes => {
    let bin = '';
    for (let i = 0; i < bytes.length; i++) bin += String.fromCharCode(bytes[i]);
    return btoa(bin);
  };
  const __b64ToBytes = b64 => {
    const bin = atob(b64 || '');
    const out = new Uint8Array(bin.length);
    for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
    return out;
  };
  const __normalizeBody = body => {
    if (body === undefined || body === null) return { kind: 'none', value: '' };
    if (typeof body === 'string') return { kind: 'text', value: body };
    if (body instanceof ArrayBuffer) return { kind: 'base64', value: __bytesToB64(new Uint8Array(body)) };
    if (ArrayBuffer.isView(body)) {
      return { kind: 'base64', value: __bytesToB64(new Uint8Array(body.buffer, body.byteOffset, body.byteLength)) };
    }
    if (typeof URLSearchParams !== 'undefined' && body instanceof URLSearchParams) {
      return { kind: 'text', value: body.toString() };
    }
    return { kind: 'text', value: String(body) };
  };
  const __buildResponse = (res, fallbackUrl) => {
    const rawHeaders = res.headers || {};
    const headers = new globalThis.Headers(rawHeaders);
    return {
      ok: Boolean(res.ok),
      status: res.status,
      statusText: res.statusText || '',
      url: res.url || fallbackUrl,
      headers,
      clone: () => __buildResponse(res, fallbackUrl),
      text: async () => res.body || '',
      json: async () => {
        const text = res.body || '';
        return text ? JSON.parse(text) : null;
      },
      bytes: async () => __b64ToBytes(res.bodyBase64),
      arrayBuffer: async () => __b64ToBytes(res.bodyBase64).buffer,
    };
  };
  globalThis.__nuvioFetch = async (input, options = {}) => {
    const isReqObj = input && typeof input === 'object' && typeof input.url === 'string';
    const url = isReqObj ? input.url : String(input);
    const merged = isReqObj ? Object.assign({}, input, options) : options;
    if (merged.signal && merged.signal.aborted) throw new Error('AbortError: Request aborted');
    const body = __normalizeBody(merged.body);
    const res = await sendMessage('jsFetch', JSON.stringify({
      url,
      method: (merged.method || 'GET').toUpperCase(),
      headers: __normalizeHeaders(merged.headers),
      bodyKind: body.kind,
      body: body.value,
      followRedirects: merged.redirect !== 'manual',
    }));
    return __buildResponse(res, url);
  };

  // Minimal fetch-backed axios shim for Nuvio plugins calling require('axios').
  const __makeAxios = (defaults = {}) => {
    const request = async (urlOrConfig, config = {}) => {
      const cfg = typeof urlOrConfig === 'string'
        ? Object.assign({ url: urlOrConfig }, defaults, config)
        : Object.assign({}, defaults, urlOrConfig || {});
      let url = cfg.url || '';
      if (cfg.baseURL && url && !/^https?:\/\//i.test(url)) {
        url = cfg.baseURL.replace(/\/+$/, '') + '/' + url.replace(/^\/+/, '');
      }
      if (cfg.params && typeof cfg.params === 'object') {
        const qs = new URLSearchParams(cfg.params).toString();
        if (qs) url += (url.includes('?') ? '&' : '?') + qs;
      }
      const headers = Object.assign({}, defaults.headers, cfg.headers);
      let body = cfg.data;
      if (body != null && typeof body === 'object' && !(body instanceof ArrayBuffer) && !ArrayBuffer.isView(body)) {
        if (!Object.keys(headers).some(k => k.toLowerCase() === 'content-type')) {
          headers['Content-Type'] = 'application/json';
        }
        body = JSON.stringify(body);
      }
      const res = await globalThis.__nuvioFetch(url, {
        method: (cfg.method || 'GET').toUpperCase(),
        headers,
        body,
      });
      const rawText = await res.text();
      let data = rawText;
      if (cfg.responseType === 'arraybuffer') {
        data = await res.arrayBuffer();
      } else if (cfg.responseType !== 'text') {
        try { data = rawText ? JSON.parse(rawText) : rawText; } catch (_) {}
      }
      const headerObj = {};
      res.headers.forEach((v, k) => { headerObj[k] = v; });
      const out = { data, status: res.status, statusText: res.statusText, headers: headerObj, config: cfg };
      const validate = typeof cfg.validateStatus === 'function' ? cfg.validateStatus : (s => s >= 200 && s < 300);
      if (!validate(res.status)) {
        const err = new Error('Request failed with status code ' + res.status);
        err.response = out;
        throw err;
      }
      return out;
    };
    request.get = (url, cfg) => request(Object.assign({}, cfg, { url, method: 'GET' }));
    request.delete = (url, cfg) => request(Object.assign({}, cfg, { url, method: 'DELETE' }));
    request.head = (url, cfg) => request(Object.assign({}, cfg, { url, method: 'HEAD' }));
    request.post = (url, data, cfg) => request(Object.assign({}, cfg, { url, data, method: 'POST' }));
    request.put = (url, data, cfg) => request(Object.assign({}, cfg, { url, data, method: 'PUT' }));
    request.create = (opts = {}) => __makeAxios(Object.assign({}, defaults, opts));
    request.defaults = defaults;
    return request;
  };
  globalThis.__nuvioAxios = __makeAxios();

  // Byte/hex conversion helpers shared by Buffer and Web Crypto polyfills.
  const __bytesToHex = bytes => {
    let hex = '';
    for (let i = 0; i < bytes.length; i++) hex += (bytes[i] & 255).toString(16).padStart(2, '0');
    return hex;
  };
  const __hexToBytes = hex => {
    const clean = String(hex || '').replace(/\s+/g, '');
    if (clean.length % 2 !== 0) throw new Error('Invalid hex string length');
    const out = new Uint8Array(clean.length / 2);
    for (let i = 0; i < out.length; i++) out[i] = parseInt(clean.substr(i * 2, 2), 16);
    return out;
  };
  const __toBytes = input => {
    if (input instanceof Uint8Array) return input;
    if (input instanceof ArrayBuffer) return new Uint8Array(input);
    if (ArrayBuffer.isView(input)) return new Uint8Array(input.buffer, input.byteOffset, input.byteLength);
    if (typeof input === 'string') return new TextEncoder().encode(input);
    return new Uint8Array(0);
  };

  // Buffer polyfill backed by Uint8Array for bundled Node-compatible plugins.
  if (typeof globalThis.Buffer === 'undefined') {
    const __bytesToStr = (bytes, enc = 'utf8') => {
      const e = String(enc || 'utf8').toLowerCase();
      if (e === 'hex') return __bytesToHex(bytes);
      if (e === 'base64') return __bytesToB64(bytes);
      if (e === 'latin1' || e === 'binary' || e === 'ascii') {
        let out = '';
        for (let i = 0; i < bytes.length; i++) out += String.fromCharCode(bytes[i] & 255);
        return out;
      }
      return new TextDecoder('utf-8').decode(bytes);
    };
    const __strToBytes = (str, enc = 'utf8') => {
      const e = String(enc || 'utf8').toLowerCase();
      if (e === 'hex') return __hexToBytes(str);
      if (e === 'base64') return __b64ToBytes(str);
      if (e === 'latin1' || e === 'binary' || e === 'ascii') {
        const s = String(str);
        const out = new Uint8Array(s.length);
        for (let i = 0; i < s.length; i++) out[i] = s.charCodeAt(i) & 255;
        return out;
      }
      return new TextEncoder().encode(String(str));
    };
    class __Buffer extends Uint8Array {
      toString(enc = 'utf8', start = 0, end = this.length) {
        return __bytesToStr(this.subarray(start, end), enc);
      }
      equals(other) {
        if (!other || other.length !== this.length) return false;
        for (let i = 0; i < this.length; i++) if (this[i] !== other[i]) return false;
        return true;
      }
      copy(target, targetStart = 0, start = 0, end = this.length) {
        const slice = this.subarray(start, end);
        target.set(slice, targetStart);
        return slice.length;
      }
      static isBuffer(obj) { return obj instanceof __Buffer; }
      static byteLength(input, enc = 'utf8') {
        if (typeof input === 'string') return __strToBytes(input, enc).length;
        return input && input.byteLength != null ? input.byteLength : 0;
      }
      static from(input, encOrOffset, length) {
        if (typeof input === 'string') {
          const b = __strToBytes(input, encOrOffset || 'utf8');
          const buf = new __Buffer(b.length);
          buf.set(b);
          return buf;
        }
        if (input instanceof ArrayBuffer) {
          const view = new Uint8Array(input, encOrOffset || 0, length != null ? length : input.byteLength - (encOrOffset || 0));
          const buf = new __Buffer(view.length);
          buf.set(view);
          return buf;
        }
        if (ArrayBuffer.isView(input)) {
          const view = new Uint8Array(input.buffer, input.byteOffset, input.byteLength);
          const buf = new __Buffer(view.length);
          buf.set(view);
          return buf;
        }
        if (Array.isArray(input) || (input && typeof input.length === 'number')) {
          const buf = new __Buffer(input.length);
          for (let i = 0; i < input.length; i++) buf[i] = input[i] & 255;
          return buf;
        }
        throw new TypeError('Unsupported Buffer.from input');
      }
      static alloc(size, fill) {
        const buf = new __Buffer(Number(size) || 0);
        if (fill !== undefined) {
          if (typeof fill === 'number') buf.fill(fill & 255);
          else {
            const f = __strToBytes(String(fill), 'utf8');
            if (f.length) for (let i = 0; i < buf.length; i++) buf[i] = f[i % f.length];
          }
        }
        return buf;
      }
      static allocUnsafe(size) { return new __Buffer(Number(size) || 0); }
      static concat(list, totalLength) {
        const arrays = list.map(item => __Buffer.isBuffer(item) ? item : __Buffer.from(item));
        const len = totalLength != null ? totalLength : arrays.reduce((a, b) => a + b.length, 0);
        const out = new __Buffer(len);
        let offset = 0;
        for (const arr of arrays) {
          if (offset >= len) break;
          const take = Math.min(arr.length, len - offset);
          out.set(arr.subarray(0, take), offset);
          offset += take;
        }
        return out;
      }
    }
    globalThis.Buffer = __Buffer;
  }

  // Crypto helpers backed by Dart `package:crypto` (full `CryptoJS` is loaded
  // immediately afterwards from vendored `crypto-js@4.2.0`).
  const __cryptoCall = (...args) => sendMessage('jsCrypto', JSON.stringify(args));

  globalThis.crypto = {
    getRandomValues: arr => {
      if (!arr) return arr;
      const len = arr.byteLength != null ? arr.byteLength : arr.length;
      if (!len) return arr;
      const rand = __hexToBytes(__cryptoCall('randomHex', len));
      if (arr.buffer && arr.byteLength != null) {
        new Uint8Array(arr.buffer, arr.byteOffset || 0, arr.byteLength).set(rand);
      } else {
        for (let i = 0; i < arr.length; i++) arr[i] = rand[i] || 0;
      }
      return arr;
    },
    randomUUID: () => {
      const b = __hexToBytes(__cryptoCall('randomHex', 16));
      b[6] = (b[6] & 0x0f) | 0x40;
      b[8] = (b[8] & 0x3f) | 0x80;
      const h = __bytesToHex(b);
      return `${h.slice(0,8)}-${h.slice(8,12)}-${h.slice(12,16)}-${h.slice(16,20)}-${h.slice(20)}`;
    },
    subtle: {
      digest: async (algo, data) => {
        const name = typeof algo === 'string' ? algo : algo.name;
        return __hexToBytes(__cryptoCall('digestHex', name, __bytesToHex(__toBytes(data)))).buffer;
      },
      importKey: async (fmt, data, algo, extractable, usages) => ({
        type: fmt === 'spki' ? 'public' : (fmt === 'pkcs8' ? 'private' : 'secret'),
        algorithm: typeof algo === 'string' ? { name: algo } : algo,
        extractable,
        usages: usages || [],
        _raw: __toBytes(data),
      }),
      exportKey: async (_fmt, key) => key._raw.slice().buffer,
      sign: async (algo, key, data) => {
        const name = (typeof algo === 'string' ? algo : algo.name).toUpperCase();
        if (name !== 'HMAC') throw new Error('Unsupported subtle.sign algorithm: ' + name);
        const hash = (algo && algo.hash) || (key.algorithm && key.algorithm.hash) || 'SHA-256';
        const hashName = typeof hash === 'string' ? hash : hash.name;
        return __hexToBytes(__cryptoCall('hmacHex', hashName, __bytesToHex(key._raw), __bytesToHex(__toBytes(data)))).buffer;
      },
      verify: async (algo, key, sig, data) => {
        const expected = new Uint8Array(await globalThis.crypto.subtle.sign(algo, key, data));
        const actual = __toBytes(sig);
        if (expected.length !== actual.length) return false;
        let diff = 0;
        for (let i = 0; i < expected.length; i++) diff |= expected[i] ^ actual[i];
        return diff === 0;
      },
    },
  };

  // Explicit error for unsupported WebAssembly plugins.
  globalThis.WebAssembly = {
    instantiate: async () => {
      throw new Error('WebAssembly is not supported in this runtime');
    },
    compile: async () => {
      throw new Error('WebAssembly is not supported in this runtime');
    },
  };
})();
''';

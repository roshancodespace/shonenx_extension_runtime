const String jsWebPolyfills = r'''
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
  globalThis.__runtimeFetch = async (input, options = {}, scope) => {
    const isReqObj = input && typeof input === 'object' && typeof input.url === 'string';
    const url = isReqObj ? input.url : String(input);
    const merged = isReqObj ? Object.assign({}, input, options) : options;
    if (merged.signal && merged.signal.aborted) throw new Error('AbortError: Request aborted');
    const body = __normalizeBody(merged.body);
    const res = await sendMessage('jsFetch', JSON.stringify({
      url,
      scope,
      method: (merged.method || 'GET').toUpperCase(),
      headers: __normalizeHeaders(merged.headers),
      bodyKind: body.kind,
      body: body.value,
      followRedirects: merged.redirect !== 'manual',
    }));
    return __buildResponse(res, url);
  };

''';

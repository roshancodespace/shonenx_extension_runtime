import 'js_web_polyfills.dart';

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

''' +
    jsWebPolyfills +
    r'''
  globalThis.__nuvioFetch = globalThis.__runtimeFetch;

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

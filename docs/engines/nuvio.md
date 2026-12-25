# Nuvio JavaScript Plugins

`NuvioEngine` runs native Nuvio JavaScript stream plugins (`getStreams(tmdbId, mediaType, season, episode)`) inside isolated QuickJS contexts managed by `JsIsolationPool`.

- **No implicit Cinemeta fallback**: plugins are stream-only (`isStreamOnly == true`, `directById == true`, `catalog == false`, `search == false`, `metadata == false`).
- **Manifest auto-detection**: use `detectAddonManifestKind(body)` to distinguish Stremio manifests from Nuvio plugin repositories so each goes to the right engine.

## Execution environment

Each invocation runs in a fresh, bounded-concurrency QuickJS VM (`JsIsolationPool`) with:

- Cancelable `fetch` (`JsFetchBridge`) with cookies, redirect control, response byte caps, and SSRF protection blocking unsafe schemes and private networks by default.
- Cheerio-compatible DOM parsing (`HtmlDomBridge`) backed by Dart `package:html` with LRU eviction and `:contains()` / `:eq()` / `:first` / `:last` selectors.
- Full **`crypto-js@4.2.0`** (MIT) loaded after `globalThis.crypto.getRandomValues` (`AES` CBC/ECB, `HmacMD5`, `HmacSHA*`, `MD5`, `SHA*`, `enc.Latin1`, `pad.Pkcs7`/`NoPadding`, `format.*`).
- Web Crypto subset (`crypto.getRandomValues`, `crypto.randomUUID`, `crypto.subtle` digest/HMAC).
- Lightweight `Buffer` polyfill and `require('util')`, `require('buffer')`, `require('crypto-js')`, `require('cheerio')`.
- Timers (`setTimeout`, `setInterval`) canceled cleanly on abort/dispose.
- Explicit error when a plugin attempts to use `WebAssembly`.

Sora and LNReader globals remain untouched.

## Settings & TMDB IDs

- If a plugin declares `hasSettings: true`, `getPreferences()` invokes `onSettings()` in an isolated VM.
- Plugins accepting numeric TMDB IDs can convert IMDb IDs (`tt...`) when the user configures the optional `TMDB API key` preference (cached per session).
- Use `framework.resolveStreamsProgressive(identity)` to query Nuvio plugins concurrently alongside Stremio stream addons.

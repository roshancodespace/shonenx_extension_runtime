# shonenx_extension_runtime

A modular, multi-engine Flutter extension runtime for **[ShonenX](https://github.com/roshancodespace/ShonenX)**.

Designed to be independent of app code, `shonenx_extension_runtime` provides engine isolation, minimal dependencies, modular JVM/JS runtime provisioning, and a built-in addon manager.

## Supported Ecosystems
- **Aniyomi** (Anime & Manga)
- **Mihon / Tachiyomi** (Manga)
- **Kotatsu** (Manga)
- **CloudStream** (Video)
- **Sora / JS** (QuickJS runtime)
- **LNReader** (CommonJS novel plugins with basic fetch and metadata helpers)
- **Addons** (`AddonManager`, including `TorrServerAddon`)

## Installation

Add `shonenx_extension_runtime` as a git or path/submodule dependency in your `pubspec.yaml`:

```yaml
dependencies:
  shonenx_extension_runtime:
    git:
      url: https://github.com/roshancodespace/shonenx_extension_runtime.git
```

## Default engines

Initialize with `ExtensionFramework.initialize()` to register the standard engines automatically. Supply `FrameworkConfig(disabledEngineIds: {'sora'})` to opt out or an explicit `engines` list for a custom setup. The standalone Mihon engine remains available explicitly; the standard Aniyomi engine already handles legacy Mihon/Tachiyomi repositories.

Use `engine.sourceCategories` to present Video, Manga and Novel categories. `engine.mediaTypesForCategory(MediaType.video)` returns the accepted underlying types for a video repository; persisted source IDs and anime metadata are unchanged.

### LNReader

Add the published LNReader `plugins.min.json` repository as a Novel repository. The runtime maps the CommonJS plugin contract for search, popular/latest, details and chapter text. Common Cheerio DOM queries and mutation are supported through the Dart HTML parser. Complex Cheerio-specific selectors and plugins requiring htmlparser2, persistent plugin storage, WebView, protobuf or crypto helpers are not supported yet. Unsupported imports report the missing library rather than returning empty results.

## License

Licensed under the **GNU General Public License v3.0** — see [LICENSE](LICENSE) for details.

See `docs/` for setup, runtime provisioning, API reference, and custom engine guides.

## Credits

Special thanks to **[AnymeXExtensionRuntimeBridge](https://github.com/RyanYuuki/AnymeXExtensionRuntimeBridge)** by RyanYuuki for inspiration and reference.

### Stremio and Nuvio

Add an HTTP(S) addon manifest (or a `stremio://` install URL) under **Stremio**, or a Nuvio plugin repository manifest under **Nuvio**. Neither engine falls back implicitly to Cinemeta:

- **Stremio**: pure-Dart manifest-driven protocol supporting catalogs, search/filters/pagination, metadata, direct-by-ID streams, subtitles (with video hash/size/filename hints), addon catalogs, configuration URLs, and consent-gated `player`/`library` events.
- **Nuvio**: native JavaScript plugins executed inside isolated QuickJS contexts (`JsIsolationPool`) with cancelable `fetch`, SSRF protection, Cheerio-compatible DOM (`HtmlDomBridge`), vendored **`crypto-js@4.2.0`** (MIT), `Buffer`/`util` shims, Web Crypto subset, and dynamic `onSettings()`. Plugins requiring numeric TMDB IDs can resolve IMDb IDs via an optional TMDB API key in source settings.
- **Host orchestration**: use `framework.resolveStreamsProgressive(identity)`, `framework.resolveSubtitles(identity)`, `framework.fetchCatalogRef(ref)`, `framework.probeDirectCapabilities(source, identity)`, and `framework.dispatchActivityEvent(event)` instead of re-implementing concurrency, deduplication, or consent checks in host apps.

See `docs/engines/stremio.md`, `docs/engines/nuvio.md`, and `example/main.dart` for details.


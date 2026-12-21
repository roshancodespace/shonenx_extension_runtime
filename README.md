# shonenx_extension_runtime

A modular, multi-engine Flutter extension runtime for **[ShonenX](https://github.com/roshancodespace/ShonenX)**.

Designed to be independent of app code, `shonenx_extension_runtime` provides engine isolation, minimal dependencies, modular JVM/JS runtime provisioning, and a built-in addon manager.

## Supported Ecosystems
- **Aniyomi** (Anime & Manga)
- **Mihon / Tachiyomi** (Manga)
- **Kotatsu** (Manga)
- **CloudStream** (Video)
- **Sora / JS** (QuickJS runtime)
- **LNReader** (Experimental: CommonJS novel plugins with basic fetch and metadata helpers)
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

### LNReader (experimental)

Add the published LNReader `plugins.min.json` repository as a Novel repository. The runtime maps the CommonJS plugin contract for search, popular/latest, details and chapter text. Common Cheerio DOM queries and mutation are supported through the Dart HTML parser. Complex Cheerio-specific selectors and plugins requiring htmlparser2, persistent plugin storage, WebView, protobuf or crypto helpers are not supported yet. Unsupported imports report the missing library rather than returning empty results.

## License

Licensed under the **GNU General Public License v3.0** — see [LICENSE](LICENSE) for details.

See `docs/` for setup, runtime provisioning, API reference, and custom engine guides.

## Credits

Special thanks to **[AnymeXExtensionRuntimeBridge](https://github.com/RyanYuuki/AnymeXExtensionRuntimeBridge)** by RyanYuuki for inspiration and reference.

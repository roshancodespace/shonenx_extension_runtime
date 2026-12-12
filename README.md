# shonenx_extension_runtime

A modular, multi-engine Flutter extension runtime for **[ShonenX](https://github.com/roshancodespace/ShonenX)**.

Designed to be independent of app code, `shonenx_extension_runtime` provides engine isolation, minimal dependencies, modular JVM/JS runtime provisioning, and a built-in addon manager.

## Supported Ecosystems
- **Aniyomi** (Anime & Manga)
- **Mihon / Tachiyomi** (Manga)
- **Kotatsu** (Manga)
- **CloudStream** (Video)
- **Sora / JS** (QuickJS runtime)
- **Addons** (`AddonManager`, including `TorrServerAddon`)

## Installation

Add `shonenx_extension_runtime` as a git or path/submodule dependency in your `pubspec.yaml`:

```yaml
dependencies:
  shonenx_extension_runtime:
    git:
      url: https://github.com/roshancodespace/shonenx_extension_runtime.git
```

## License

Licensed under the **GNU General Public License v3.0** — see [LICENSE](LICENSE) for details.

See `docs/` for setup, runtime provisioning, API reference, and custom engine guides.

## Credits

Special thanks to **[AnymeXExtensionRuntimeBridge](https://github.com/RyanYuuki/AnymeXExtensionRuntimeBridge)** by RyanYuuki for inspiration and reference.
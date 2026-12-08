# shonenx_extension_runtime

The modular, multi-engine Flutter extension runtime powering **[ShonenX](https://github.com/roshancodespace/ShonenX)**, created and maintained by **[RoshanCodespace](https://github.com/roshancodespace)**.

Designed to be completely independent of ShonenX app code, `shonenx_extension_runtime` provides strict engine isolation, minimal dependencies, modular JVM/JS runtime provisioning, and a built-in addon manager.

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

## Attribution & License

Developed for **ShonenX** by **RoshanCodespace**.  
Licensed under the **GNU General Public License v3.0** — see [LICENSE](LICENSE) for details.

See the VitePress documentation in `docs/` for setup, runtime provisioning, API reference, and custom engine guides.

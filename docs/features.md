# Features & Supported Engines

`shonenx_extension_runtime` is a standalone Flutter package designed around strict engine isolation, minimal dependencies, and modular runtime provisioning.

## Supported Ecosystems

| Engine | ID | Media Types | Platforms | Runtime |
| --- | --- | --- | --- | --- |
| **Aniyomi** | `aniyomi` | `anime`, `manga` | Android, Windows, Linux, macOS | `jvm` |
| **Mihon / Tachiyomi** | `mihon` | `manga` | Android, Windows, Linux, macOS | `jvm` |
| **Kotatsu** | `kotatsu` | `manga` | Android, Windows, Linux, macOS | `jvm` |
| **CloudStream** | `cloudstream` | `anime`, `video` | Android, Windows, Linux, macOS | `jvm` |

> iOS is not currently enabled for JVM-based engines in `shonenx_extension_runtime` unless a custom `RuntimeProvider` is supplied.

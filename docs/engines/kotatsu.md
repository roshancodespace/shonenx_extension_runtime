# Kotatsu Engine

- **Engine ID**: `kotatsu`
- **Media Types**: `MediaType.manga`
- **Supported Platforms**: Android, Windows, Linux, macOS
- **Runtime**: `jvm`

## Capabilities
- Loads Kotatsu parser bundles (`plugin.jar`) registered via `addRepository(pluginJarUrl)`.
- Supports `getPopular`, `getLatest`, `search`, `getDetail` (normalizing chapter order to oldest-first), `getPageList`, and `getImageBytes`.
- Individual parser uninstall is not supported because parsers are bundled inside `plugin.jar`; remove the repository to delete the bundle.

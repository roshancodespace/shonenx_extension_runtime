# Mihon / Tachiyomi Engine

- **Engine ID**: `mihon`
- **Media Types**: `MediaType.manga`
- **Supported Platforms**: Android, Windows, Linux, macOS
- **Runtime**: `jvm`

## Capabilities
- Isolated from `AniyomiEngine` with its own repository list and `<storageDirectory>/extensions/mihon/` directory.
- Supports `index.min.json`, `index.json`, `.pb`, and `.pb.gz` manga repositories.
- Supports `getPopular`, `getLatest`, `search`, `getDetail`, `getPageList`, `getFilterList`, `getPreferences`, `setPreference`, and `getImageBytes`.

# CloudStream Engine

- **Engine ID**: `cloudstream`
- **Media Types**: `MediaType.anime`, `MediaType.video`
- **Supported Platforms**: Android, Windows, Linux, macOS
- **Runtime**: `jvm`

## Capabilities
- Supports `cloudstreamrepo://` and HTTP(S) JSON manifests (including `pluginLists`).
- Installs `.cs3` (Android) or `.jar` (Desktop) plugins into `<storageDirectory>/extensions/cloudstream/`.
- Supports `getPopular`, `getLatest`, `search`, `getDetail`, `getVideoList`, and `getVideoStream`.

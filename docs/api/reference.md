# API Reference

## Core
- `ExtensionFramework.initialize({FrameworkConfig config})`
- `framework.registerEngine(ExtensionEngine engine)`
- `framework.getRepositories({String? engineId})`
- `framework.fetchAvailable({String? engineId, MediaType? mediaType, bool forceRefresh = false})`
- `framework.fetchInstalled({String? engineId, MediaType? mediaType})`
- `framework.install(ExtensionSource source, {void Function(double progress)? onProgress})`
- `framework.uninstall(ExtensionSource source)`
- `framework.openSession(ExtensionSource source)`
- `framework.dispose()`

## Sessions (`ExtensionSession`)
- `getPopular(int page, {CancellationToken? cancellationToken})`
- `getLatest(int page, {CancellationToken? cancellationToken})`
- `search(String query, int page, {List<dynamic> filters, CancellationToken? cancellationToken})`
- `getDetail(MediaItem item, {CancellationToken? cancellationToken})`
- `getPageList(MediaEpisode episode, {CancellationToken? cancellationToken})`
- `getVideoList(MediaEpisode episode, {CancellationToken? cancellationToken})`
- `getVideoStream(MediaEpisode episode, {CancellationToken? cancellationToken})`
- `getFilterList()`, `getPreferences()`, `setPreference(...)`, `getImageBytes(String url)`

## Runtimes (`RuntimeProvider` / `JvmRuntimeProvider`)
- `isAvailable()`, `provision({bool force, onProgress})`, `initialize()` (single-flight), `dispose()`
- `initializeRuntime()` — implemented by concrete providers; called by `initialize()`

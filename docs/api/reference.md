# API Reference

## Core (`ExtensionFramework`)
- `ExtensionFramework.initialize({FrameworkConfig config})`
- `framework.registerEngine(ExtensionEngine engine)`
- `framework.getRepositories({String? engineId})`
- `framework.fetchAvailable({String? engineId, MediaType? mediaType, bool forceRefresh = false})`
- `framework.fetchInstalled({String? engineId, MediaType? mediaType, bool includeDisabled = true})`
- `framework.fetchAvailableSourceGroups({String? engineId, MediaType? mediaType, bool forceRefresh = false})`
- `framework.fetchInstalledSourceGroups({String? engineId, MediaType? mediaType, bool includeDisabled = true})`
- `framework.fetchInstalledPackages({String? engineId, MediaType? mediaType, bool includeDisabled = true})`
- `framework.getDisabledSourceKeys()`
- `framework.isSourceEnabled(ExtensionSource source)`
- `framework.setSourceEnabled(ExtensionSource source, bool enabled)`
- `framework.setSourceEnabledByKey(String keyOrId, bool enabled)`
- `framework.setSourceGroupEnabled(ExtensionSourceGroup group, bool enabled)`
- `framework.setPackageEnabled(Iterable<ExtensionSource> sources, bool enabled)`
- `framework.install(ExtensionSource source, {void Function(double progress)? onProgress})`
- `framework.uninstall(ExtensionSource source)`
- `framework.removeRuntime(String runtimeId, {bool removeDependentExtensions = true})`
- `framework.openSession(ExtensionSource source)`
- `framework.resolveStreamsProgressive(MediaIdentity identity, {List<ExtensionSource>? sources, int maxConcurrency = 4, Duration perSourceTimeout, CancellationToken? cancellationToken})`
- `framework.resolveSubtitles(MediaIdentity identity, {List<ExtensionSource>? sources, Duration perSourceTimeout, CancellationToken? cancellationToken})`
- `framework.fetchCatalogRef(CatalogRef ref, {int page = 1, Map<String, String> extras, CancellationToken? cancellationToken})`
- `framework.probeDirectCapabilities(ExtensionSource source, MediaIdentity identity, {CancellationToken? cancellationToken})`
- `framework.loadActivityConsentKeys()`, `hasActivityConsent(source)`, `setActivityConsent(source, granted)`, `dispatchActivityEvent(event)`
- `framework.dispose()`

## Source and package models
- `ExtensionSource.groupByPackage(List<ExtensionSource> sources)` — groups sources by `packageKey` and orders variants (`all`/`multi`, `en`, then alphabetical)
- `ExtensionSource.groupBySource(Iterable<ExtensionSource> sources)` — groups selectable providers
- `source.sourceGroupKey`, `source.uniqueKey`, `source.packageName`, `source.packageKey`
- `source.capabilities` (`SourceCapabilities`): `catalog`, `search`, `metadata`, `streams`, `subtitles`, `directById`, `isStreamOnly`, `requiresDirectIdentity`, `lacksMetadata`, `supportsIdentity(resource, identity)`
- `CatalogRef`: `sourceId`, `type`, `catalogId`, `encode()`, `CatalogRef.tryParse(raw)`
- `CapabilityTestPlan.forSource(source)`: `runSearch`, `runMetadata`, `runStreamsDirect`, `runSubtitlesDirect`
- `ExtensionSourceGroup`: `key`, `name`, `primarySource`, `sources`, `languages`, `isMultiLanguage`, `isMultiSource`, `enabledCount`, `enabledSources`
- `source.displayLang`, `source.isEnabled`
- `ExtensionPackage`: `sources`, `enabledSources`, `enabledCount`, `isMultiSource`

## Sessions (`ExtensionSession`)
- `getPopular(int page, {CancellationToken? cancellationToken})`
- `getLatest(int page, {CancellationToken? cancellationToken})`
- `search(String query, int page, {List<dynamic> filters, CancellationToken? cancellationToken})`
- `getDetail(MediaItem item, {CancellationToken? cancellationToken})`
- `getCatalogs()`, `getCatalog(CatalogDescriptor catalog, {int page = 1, Map<String, String> extras, CancellationToken? cancellationToken})`
- `getPageList(MediaEpisode episode, {CancellationToken? cancellationToken})`
- `getVideoList(MediaEpisode episode, {CancellationToken? cancellationToken})`
- `getStreamsForIdentity(MediaIdentity identity, {CancellationToken? cancellationToken})`
- `getSubtitles(MediaIdentity identity, {CancellationToken? cancellationToken})`
- `emitActivityEvent(ActivityEvent event, {CancellationToken? cancellationToken})`
- `getAddonCatalogs()`
- `getVideoStream(MediaEpisode episode, {CancellationToken? cancellationToken})`
- `getFilterList()`, `getPreferences()`, `setPreference(...)`, `getImageBytes(String url)`

## Runtimes (`RuntimeProvider` / `JvmRuntimeProvider`)
- `isAvailable()`, `provision({bool force, onProgress})`, `initialize()` (single-flight), `dispose()`
- `initializeRuntime()` — implemented by concrete providers; called by `initialize()`

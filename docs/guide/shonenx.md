# ShonenX Integration Example

ShonenX consumes `shonenx_extension_runtime` exclusively through `package:shonenx_extension_runtime/shonenx_extension_runtime.dart` in `lib/source_engine/framework_integration.dart`:

```dart
final service = await ShonenXExtensionService.create(
  onSolveCloudflare: (url) async {
    // Invoke ShonenX Cloudflare WebView solver
    return true;
  },
);

// Installed multi-language / multi-source packages and enable/disable toggles
// are persisted by ExtensionFramework and exposed to ShonenX UI layers.
final packages = await service.framework.fetchInstalledPackages();
await service.setSourceEnabled(packages.first.sources.first.id, false);

final results = await service.searchSource(installedSource, 'Frieren');

// Direct-by-ID orchestration, subtitle dedup, catalog refs, and opt-in
// activity event consent are all managed by ExtensionFramework:
final isStreamOnly = installedSource.capabilities.isStreamOnly;
final ref = CatalogRef.tryParse(pinnedRefString);
if (ref != null) {
  final page = await service.framework.fetchCatalogRef(ref);
}
await for (final batch in service.framework.resolveStreamsProgressive(identity)) {
  // Map batch.streams to app models and play as soon as the first batch arrives.
}
final subs = await service.framework.resolveSubtitles(identity);
```

All ShonenX UI, Riverpod providers, metadata/ID lookup, and logging remain outside `shonenx_extension_runtime`.

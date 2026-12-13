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
```

All ShonenX UI, Riverpod providers, and logging remain outside `shonenx_extension_runtime`.

# ShonenX Integration Example

ShonenX consumes `shonenx_extension_runtime` exclusively through `package:shonenx_extension_runtime/shonenx_extension_runtime.dart` in `lib/source_engine/framework_integration.dart`:

```dart
final service = await ShonenXExtensionService.create(
  onSolveCloudflare: (url) async {
    // Invoke ShonenX Cloudflare WebView solver
    return true;
  },
);

final results = await service.searchSource(installedSource, 'Frieren');
```

All ShonenX UI, Riverpod providers, and logging remain outside `shonenx_extension_runtime`.

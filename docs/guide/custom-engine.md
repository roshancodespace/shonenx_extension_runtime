# Custom Engine Integration

To add a new ecosystem without modifying `shonenx_extension_runtime` core:

1. Implement `ExtensionEngine` and `ExtensionSession`.
2. Declare `supportedMediaTypes`, `supportedPlatforms`, and `requiredRuntimeId` (`null` for pure-Dart engines, or a custom `RuntimeProvider.id`).
3. Register the engine in `FrameworkConfig.engines` or via `framework.registerEngine(MyEngine())`.

```dart
class MyDartEngine extends ExtensionEngine {
  @override
  String get id => 'my-dart-engine';

  @override
  String get displayName => 'My Dart Engine';

  @override
  Set<MediaType> get supportedMediaTypes => const {MediaType.manga};

  @override
  Set<HostPlatform> get supportedPlatforms => HostPlatform.values.toSet();

  @override
  Future<void> initialize(EngineContext context) async {
    // Use context.httpClient, context.storage, context.logger
  }

  // Implement repository, discovery, install, and openSession(...)
  ...
}
```

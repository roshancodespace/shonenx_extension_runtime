# Engine Configuration

Register only the ecosystems your application needs:

```dart
final framework = await ExtensionFramework.initialize(
  config: FrameworkConfig(
    engines: [
      AniyomiEngine(),
      MihonEngine(),
    ],
  ),
);
```

Query registered engines at runtime:

```dart
final animeEngines = framework.engines.supporting(MediaType.anime);
final mihon = framework.engines.find('mihon');
```

Engines that do not support the current `HostPlatform` are skipped during initialization and throw `UnsupportedPlatformException` if invoked directly.

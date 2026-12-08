# Initialization

Create an `ExtensionFramework` instance with `ExtensionFramework.initialize()`:

```dart
final framework = await ExtensionFramework.initialize(
  config: FrameworkConfig(
    engines: [
      AniyomiEngine(),
      MihonEngine(),
      KotatsuEngine(),
      CloudStreamEngine(),
    ],
    logLevel: LogLevel.info,
  ),
);
```

Always dispose the framework when your application or scope shuts down to terminate any active JVM sidecar processes and close HTTP clients:

```dart
await framework.dispose();
```

# Initialization & Configuration

Create an `ExtensionFramework` instance using `ExtensionFramework.initialize()`. Typically you wrap this in a singleton service initialized once at app startup.

## Full `FrameworkConfig` Example

```dart
final framework = await ExtensionFramework.initialize(
  config: FrameworkConfig(
    // Optional custom root directory (defaults to <AppSupport>/extension_framework)
    storageDirectory: customDir,

    // Optional custom ExtensionStorage (defaults to JsonFileStorage)
    storage: customStorage,

    // Register the extension engines your app supports
    engines: [
      AniyomiEngine(),
      MihonEngine(),
      KotatsuEngine(),
      CloudStreamEngine(),
      SoraEngine(),
    ],

    // Register default JVM & QuickJS runtimes automatically
    registerDefaultRuntimes: true,

    // Register default addons (e.g. TorrServerAddon)
    registerDefaultAddons: true,

    // Handle Cloudflare challenges in your app (e.g. via WebView)
    onSolveCloudflare: (challenge) async {
      return await solveWithWebView(challenge.url, challenge.userAgent);
    },

    // Forward framework logs to your app logger
    logLevel: LogLevel.info,
    onLog: (record) {
      debugPrint('[${record.level.name}] ${record.message}');
    },
  ),
);
```

## Runtime Status & Readiness

Use `framework.runtimes` to inspect or acquire a runtime transport:

```dart
final jvm = framework.runtimes.find('jvm');
if (jvm != null) {
  print('Ready: ${jvm.status.isReady}');

  // Listen to state transitions (uninitialized, provisioning, initializing, ready, error)
  jvm.statusStream.listen((status) {
    print('JVM state: ${status.state} (${status.message})');
  });
}

// Acquire transport (initializes automatically if already provisioned)
final transport = await framework.runtimes.acquireTransport('jvm');
```

## Concurrent Initialization

`initialize()` is single-flight: every caller that arrives while an initialization is running receives the same future, and later calls reuse the cached transport. You can safely call `acquireTransport()` or `initialize()` from several screens or source requests at once without adding your own lock.

Custom runtimes extend `RuntimeProvider` and implement `initializeRuntime()`; the base class handles the caching and coalescing.

## Disposal

Always dispose the framework when your app or test scope exits so active JVM sidecar processes, addons, and HTTP clients are closed cleanly:

```dart
await framework.dispose();
```

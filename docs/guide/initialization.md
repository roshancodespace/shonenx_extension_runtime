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

## Disposal

Always dispose the framework when your app or test scope exits so active JVM sidecar processes, addons, and HTTP clients are closed cleanly:

```dart
await framework.dispose();
```

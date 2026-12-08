# Runtime & Bridge Setup

`ExtensionFramework` separates **engines** (Aniyomi, Mihon, Kotatsu, CloudStream, Sora) from **runtimes** (`jvm`, `quickjs`).

- **`quickjs`**: In-process JavaScript runtime (`QuickJsRuntimeProvider`). Available immediately on all platforms including iOS — no provisioning required.
- **`jvm`**: Required for Aniyomi, Mihon, Kotatsu, and CloudStream on Android and Desktop.

## Configuring `JvmBridgeArtifact`

By default, `ExtensionFramework.initialize()` registers `JvmRuntimeProvider` without a `bridgeArtifact` download URL. On devices where the bridge APK/JAR is not bundled, calling `jvm.provision()` will throw `RuntimeUnavailableException` unless you configure `JvmBridgeArtifact`:

```dart
const bridgeArtifact = JvmBridgeArtifact(
  version: '0.1.1',
  desktopJarUrl:
      'https://github.com/roshancodespace/shonenx_extension_runtime/releases/latest/download/extension_desktop_runtime.jar',
  androidApkUrl:
      'https://github.com/roshancodespace/shonenx_extension_runtime/releases/latest/download/extension_runtime_host.apk',
);
```

Register a `JvmRuntimeProvider` with `bridgeArtifact` after initialization (or pass `registerDefaultRuntimes: false` and supply your own):

```dart
final existingJvm = framework.runtimes.find('jvm');
if (existingJvm is JvmRuntimeProvider && existingJvm.bridgeArtifact == null) {
  framework.runtimes.register(
    JvmRuntimeProvider(
      rootDirectory: framework.rootDirectory,
      httpClient: existingJvm.httpClient,
      logger: framework.logger,
      bridgeArtifact: bridgeArtifact,
    ),
  );
}
```

## Provisioning & Re-downloading

- `await jvm.isAvailable()` checks whether the bridge APK/JAR (and Java 17 on desktop) already exists on disk.
- `await jvm.provision()` downloads missing artifacts only.
- Pass `force: true` (`await jvm.provision(force: true)`) when updating to a new runtime host release or repairing a corrupted file.

```dart
await jvm.provision(
  force: isUpdating,
  onProgress: (p) {
    // p.stage: human-readable status (e.g. "Downloading runtime bridge")
    // p.progress: 0.0..1.0 when Content-Length is known, otherwise null
    print('${p.stage} (${((p.progress ?? 0) * 100).toStringAsFixed(0)}%)');
  },
);
await jvm.initialize();
```

## Desktop JRE Discovery Order

`JvmRuntimeProvider` never assumes `java` is on `PATH`. `JreProvisioner.findJavaExecutable()` checks in order:

1. Explicit `customJavaPath` passed to `JvmRuntimeProvider`
2. `EXTENSION_FRAMEWORK_JRE_DIR` environment variable
3. Bundled `jre/` or `runtime/jre/` next to the app executable
4. Managed JRE at `<storageDirectory>/runtime/jvm/jre` (auto-downloaded Temurin 17 with SHA-256 verification)

You can also override the bridge APK/JAR path at runtime via `EXTENSION_FRAMEWORK_BRIDGE_PATH` or `customBridgePath`.

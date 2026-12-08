# Getting Started

## 1. Add the dependency

Add `shonenx_extension_runtime` to your `pubspec.yaml` via Git or a local path/submodule:

```yaml
dependencies:
  shonenx_extension_runtime:
    git:
      url: https://github.com/roshancodespace/shonenx_extension_runtime.git
```

Or as a local submodule:

```yaml
dependencies:
  shonenx_extension_runtime:
    path: packages/shonenx_extension_runtime
```

Install dependencies and import the single entry point:

```dart
import 'package:shonenx_extension_runtime/shonenx_extension_runtime.dart';
```

## 2. Platform Requirements

| Platform | Runtime Used | Requirements |
| --- | --- | --- |
| **Android** | `AndroidHostTransport` (`DexClassLoader`) | `minSdk` 24, `compileSdk` 35, `extension_runtime_host.apk` |
| **iOS** | `IosEmbeddedJvmTransport` (OpenJDK Zero) + `QuickJsRuntimeProvider` | iOS 13.0+, `extension_desktop_runtime.jar` (built via CocoaPods `PrepareEmbeddedRuntime.sh`, no JIT required) |
| **Windows / Linux / macOS** | `JvmSidecarTransport` | Java 17 (auto-provisioned Temurin 17 or bundled), `extension_desktop_runtime.jar` |

## 3. End-to-End Quick Start

```dart
// 1. Initialize the framework with the engines you want
final framework = await ExtensionFramework.initialize(
  config: FrameworkConfig(
    engines: [
      AniyomiEngine(),
      MihonEngine(),
      KotatsuEngine(),
      CloudStreamEngine(),
      SoraEngine(),
    ],
  ),
);

// 2. Configure bridge artifact URLs & provision the JVM runtime
final defaultJvm = framework.runtimes.find('jvm');
if (defaultJvm is JvmRuntimeProvider && defaultJvm.bridgeArtifact == null) {
  framework.runtimes.register(
    JvmRuntimeProvider(
      rootDirectory: framework.rootDirectory,
      httpClient: defaultJvm.httpClient,
      logger: framework.logger,
      bridgeArtifact: const JvmBridgeArtifact(
        version: '0.1.1',
        desktopJarUrl:
            'https://github.com/roshancodespace/shonenx_extension_runtime/releases/latest/download/extension_desktop_runtime.jar',
        androidApkUrl:
            'https://github.com/roshancodespace/shonenx_extension_runtime/releases/latest/download/extension_runtime_host.apk',
      ),
    ),
  );
}

final jvm = framework.runtimes.require('jvm');
if (!await jvm.isAvailable()) {
  await jvm.provision(
    onProgress: (p) => print('${p.stage}: ${p.progress}'),
  );
}
await jvm.initialize();

// 3. Add a repository, fetch available extensions, and install one
final aniyomi = framework.engines.require('aniyomi');
await aniyomi.addRepository('https://example.com/repo/index.min.json');

final available = await framework.fetchAvailable(
  engineId: 'aniyomi',
  forceRefresh: true,
);
await framework.install(available.first);

// 4. Open a session and search
final installed = await framework.fetchInstalled(engineId: 'aniyomi');
final session = framework.openSession(installed.first);
try {
  final page = await session.search('One Piece', 1);
  final detail = await session.getDetail(page.items.first);
  final streams = await session.getVideoList(detail.episodes.first);
  print('Found ${streams.length} streams');
} finally {
  await session.dispose();
}

// 5. Dispose when the app shuts down
await framework.dispose();
```

Next: see [Runtime & Bridge Setup](/getting-started/java-setup) to configure `JvmBridgeArtifact` downloads so `jvm.provision()` works out of the box on mobile and desktop.

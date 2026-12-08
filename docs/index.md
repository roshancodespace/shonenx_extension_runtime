---
layout: home

hero:
  name: ShonenX Extension Runtime
  text: Modular Multi-Engine Flutter Extension Runtime
  tagline: Independent, lightweight runtime supporting Aniyomi, Mihon/Tachiyomi, Kotatsu, CloudStream, and Sora/JS.
  actions:
    - theme: brand
      text: Get Started
      link: /getting-started/installation
    - theme: alt
      text: Architecture
      link: /architecture
    - theme: alt
      text: API Reference
      link: /api/reference

features:
  - title: Multi-Engine Ecosystems
    details: Run Aniyomi, Mihon/Tachiyomi, Kotatsu, CloudStream, and Sora/JS extensions behind a single unified Dart API.
  - title: Modular Runtimes
    details: Provision and manage JVM (Android DexClassLoader & Desktop sidecar with Temurin 17) and in-process QuickJS runtimes on demand.
  - title: Engine Isolation
    details: No dependency on app-specific models or state. Register only the engines and runtimes your app needs.
  - title: Unified Networking & Cookies
    details: Built-in NetworkSessionManager with shared cookie jars, custom User-Agent rules, and Cloudflare challenge hooks.
  - title: Addon Manager
    details: Lifecycle-managed native/binary addons such as TorrServerAddon with automatic version checking and updates.
  - title: Cooperative Cancellation
    details: Cancel in-flight searches, detail fetches, and stream extractions cleanly with CancellationToken.
---

## Quick Start

```dart
// 1. Initialize the framework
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

// 2. Configure the runtime bridge artifact URLs so provision() can download them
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

// 3. Provision & initialize JVM when needed
final jvm = framework.runtimes.require('jvm');
if (!await jvm.isAvailable()) {
  await jvm.provision();
}
await jvm.initialize();

// 4. Add a repo, install an extension, and search
final aniyomi = framework.engines.require('aniyomi');
await aniyomi.addRepository('https://example.com/repo/index.min.json');
final available = await framework.fetchAvailable(engineId: 'aniyomi');
await framework.install(available.first);

final installed = await framework.fetchInstalled(engineId: 'aniyomi');
final session = framework.openSession(installed.first);
try {
  final results = await session.search('One Piece', 1);
  print('Results: ${results.items.length}');
} finally {
  await session.dispose();
}
```

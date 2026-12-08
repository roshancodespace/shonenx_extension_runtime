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

// Provision & initialize the JVM runtime when needed
final jvm = framework.runtimes.require('jvm');
if (!await jvm.isAvailable()) {
  await jvm.provision();
}
await jvm.initialize();

// Fetch installed sources and run a search
final sources = await framework.fetchInstalled();
final session = framework.openSession(sources.first);
final results = await session.search('One Piece', 1);
await session.dispose();
```

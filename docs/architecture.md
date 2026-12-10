# Architecture Overview

The framework separates core lifecycle management from ecosystem-specific adapters and execution runtimes:

- **Core (`ExtensionFramework`, `EngineRegistry`, `ExtensionStorage`)**: Manages initialization, engine registration, shared networking, logging, and disposal without knowing engine internals.
- **Engines (`ExtensionEngine`, `ExtensionSession`)**: Each ecosystem implements its own repository format, discovery, installation, and execution session in isolation.
- **Runtimes (`RuntimeProvider`, `RuntimeRegistry`, `RuntimeTransport`)**: Decouples execution environments (`JvmRuntimeProvider`, custom Dart or native runtimes) from both core and engines. `RuntimeProvider.initialize()` coalesces concurrent calls into one operation, and the Android host is loaded a single time, so bursts of source requests cannot create duplicate runtimes.

```text
Flutter App
  └── ExtensionFramework (Public API)
        ├── EngineRegistry ──▶ AniyomiEngine | MihonEngine | KotatsuEngine | CloudStreamEngine | SoraEngine
        └── RuntimeRegistry ─▶ JvmRuntimeProvider | QuickJsRuntimeProvider
                                 ├── Android: AndroidHostTransport (DexClassLoader)
                                 ├── iOS: IosEmbeddedJvmTransport (OpenJDK Zero)
                                 └── Desktop: JvmSidecarTransport (stdin/stdout JSON)
```

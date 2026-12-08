# Changelog

All notable changes to **shonenx_extension_runtime** (by **RoshanCodespace** for **ShonenX**) are documented in this file.

## [0.1.0] - 2026-12-08

### Added
- Initial public release of `shonenx_extension_runtime` (GPL-3.0).
- Core framework (`ExtensionFramework`, `FrameworkConfig`, `EngineRegistry`, `ExtensionEngine`, `ExtensionSession`, `JsonFileStorage`, `CancellationToken`, `FrameworkLogger`).
- Multi-engine support for **Aniyomi**, **Mihon / Tachiyomi**, **Kotatsu**, **CloudStream**, and **Sora / JS**.
- Modular runtime provisioning via `JvmRuntimeProvider`, `JreProvisioner` (Temurin 17 with SHA-256 verification), `JvmSidecarTransport`, `AndroidHostTransport`, and `QuickJsRuntimeProvider`.
- Built-in `AddonManager` with `TorrServerAddon` support.
- Standalone JVM desktop runtime host (`runtime_host/desktop/`) and Kotatsu extension host (`runtime_host/kotatsu_ext/`).
- VitePress documentation in `docs/`.

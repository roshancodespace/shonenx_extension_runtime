# Changelog

All notable changes to **shonenx_extension_runtime** (by **RoshanCodespace** for **ShonenX**) are documented in this file.

## [Unreleased]

### Added
- Capability, catalog, identity, and stream metadata contracts (`SourceCapabilities`, `CatalogDescriptor`, `CatalogRef`, `MediaIdentity`, `ActivityEvent`).
- Full manifest-driven `StremioEngine` with resource/prefix routing, catalog pagination/filtering, subtitles, addon catalogs, and configuration URLs (no implicit Cinemeta fallback).
- Isolated cancelable QuickJS host (`JsIsolationPool`), `JsFetchBridge` (cookies, redirects, byte caps, SSRF guards), `JsCryptoBridge`, and shared `HtmlDomBridge` with LRU eviction.
- Native `NuvioEngine` JS plugin runtime with `detectAddonManifestKind`, dynamic `onSettings()`, IMDb-to-TMDB lookup caching, vendored `crypto-js@4.2.0` (MIT), `Buffer` polyfill, `require('util')`/`require('buffer')`, and `globalThis.fetch`.
- `AddonCoordinator` & `ExtensionFramework` orchestration helpers: `resolveStreamsProgressive`, `resolveSubtitles`, `fetchCatalogRef`, `probeDirectCapabilities`, `CapabilityTestPlan`, and cached consent-gated activity event dispatch.
- `SourceCapabilities` convenience getters (`isStreamOnly`, `requiresDirectIdentity`, `lacksMetadata`).
- VitePress docs (`docs/engines/stremio.md`, `docs/engines/nuvio.md`) and runnable CLI example (`example/main.dart`).

### Changed
- Simplified catalog and source test model names; kept compatibility aliases.
- Removed hardcoded Cinemeta fallback from `NuvioEngine`; stream-only sources now advertise `directById: true, catalog: false, search: false, metadata: false`.

## [0.2.1] - 2026-12-11

### Fixed
- Desktop JVM sidecar now starts on demand and shuts down after 60 seconds without active work.
- Active calls and streams keep the sidecar alive; the process can restart when another operation arrives.

### Changed
- `RuntimeProvider.initialize()` is now single-flight; concrete providers implement `initializeRuntime()`. Concurrent initialization calls no longer create duplicate JVM hosts or sidecars.
- The Android host is loaded once per plugin instance, and `RuntimeBridge` initialization is synchronized.
- Removed the duplicate background extension scan from `RuntimeBridge.initialize`; extension discovery is driven by `loadExtensions`.
- `AniyomiExtensionManager` starts with empty extension lists instead of `lateinit`, and source methods are cached atomically.

## [0.1.0] - 2026-12-08

### Added
- Initial public release of `shonenx_extension_runtime` (GPL-3.0).
- Core framework (`ExtensionFramework`, `FrameworkConfig`, `EngineRegistry`, `ExtensionEngine`, `ExtensionSession`, `JsonFileStorage`, `CancellationToken`, `FrameworkLogger`).
- Multi-engine support for **Aniyomi**, **Mihon / Tachiyomi**, **Kotatsu**, **CloudStream**, and **Sora / JS**.
- Modular runtime provisioning via `JvmRuntimeProvider`, `JreProvisioner` (Temurin 17 with SHA-256 verification), `JvmSidecarTransport`, `AndroidHostTransport`, and `QuickJsRuntimeProvider`.
- Built-in `AddonManager` with `TorrServerAddon` support.
- Standalone JVM desktop runtime host (`runtime_host/desktop/`) and Kotatsu extension host (`runtime_host/kotatsu_ext/`).
- VitePress documentation in `docs/`.

# Troubleshooting

## `RuntimeUnavailableException: Java runtime not found`
- On Windows/Linux/macOS, either bundle a `jre/` folder next to your app executable (see [Runtime & Java Setup](/getting-started/java-setup)) or call `framework.runtimes.require('jvm').provision()` before calling `fetchInstalled` / `openSession`.

## `SHA-256 mismatch` during provisioning
- Indicates a corrupted or tampered download. Retry `provision(force: true)` on a clean network connection.

## `UnsupportedPlatformException`
- Verify `engine.supportedPlatforms.contains(HostPlatform.current)` before calling `fetchAvailable` or `openSession` on iOS or unsupported targets.

## Duplicate runtime initialization on Android
- The Android host APK must be loaded through a single `DexClassLoader`/`RuntimeBridge`. Register one `JvmRuntimeProvider` per framework and call `initialize()`/`acquireTransport('jvm')` from one place; concurrent calls are already coalesced, so no extra locking is required.

## Android crash on startup in R8 release builds (`WorkDatabase.canonicalName`)
- If a minified release build (`isMinifyEnabled = true`) crashes immediately before the splash screen with:
  ```
  java.lang.RuntimeException: Unable to get provider androidx.startup.InitializationProvider:
  ... Failed to create an instance of class androidx.work.impl.WorkDatabase.canonicalName
  ```
  This is caused by R8 stripping `WorkDatabase_Impl` (used by WorkManager/Room via reflection), not `shonenx_extension_runtime`. Add these rules to your app's `android/app/proguard-rules.pro`:
  ```proguard
  -keep class androidx.startup.** { *; }
  -keep class androidx.work.** { *; }
  -keep class androidx.room.** { *; }
  -keep class * extends androidx.room.RoomDatabase { *; }
  ```

# Platform Requirements

## Android
- `minSdk`: **24**
- `compileSdk`: **35**
- Uses `DexClassLoader` inside `ExtensionFrameworkPlugin` to load `extension_runtime_host.apk` in-process.

### Manifest Permissions (`AndroidManifest.xml`)
- `android.permission.INTERNET` — required for fetching repositories, downloading extension artifacts, and source network requests (included in the plugin manifest).
- `android.permission.QUERY_ALL_PACKAGES` — required on Android 11+ (API 30+) if your app discovers installed Aniyomi/Mihon extension APKs via `PackageManager`.
- `android.permission.REQUEST_INSTALL_PACKAGES` / `android.permission.REQUEST_DELETE_PACKAGES` — optional; only needed if your app delegates extension APK installation/uninstallation to the Android package installer rather than loading `.apk`/`.jar`/`.cs3` files from app storage.

### R8 / ProGuard (Release Builds)
When `isMinifyEnabled = true` in your app's `android/app/build.gradle(.kts)`, `DexClassLoader` delegates parent-first to `base.apk`'s classloader. If R8 strips Kotlin stdlib or coroutine members (such as `kotlin.Result$Companion`) from `base.apk`, dynamically loaded extensions will fail with `NoSuchFieldError` or `NoSuchMethodError`.

Add these rules to your app's `android/app/proguard-rules.pro`:

```proguard
-keep class dev.shonenx.extension_framework.** { *; }
-keep class kotlin.** { *; }
-keep class kotlinx.** { *; }
```

## iOS
- **Deployment Target**: iOS **13.0+**
- Uses `IosEmbeddedJvmTransport` backed by an embedded, interpreter-only **OpenJDK Zero** framework (`OpenJDKRuntime.xcframework`), requiring no JIT or subprocesses (sideloading supported).
- Uses the same `extension_desktop_runtime.jar` bridge artifact as Desktop (provisioned via `JvmRuntimeProvider.provision()`).
- During `pod install`, `PrepareEmbeddedRuntime.sh` stages `OpenJDKRuntime.xcframework` and the `embedded-bridge.jar` shim automatically (requires JDK 21+ on the macOS build host for `javac`/`jar`).
- `QuickJsRuntimeProvider` is also available in-process for JS/Sora extensions.

## Windows, Linux, macOS
- Uses `JvmSidecarTransport` over `dart:io` `Process.start`.
- Requires a Java 17 runtime (`java` / `java.exe`) and `extension_desktop_runtime.jar`, either bundled with your release or provisioned via `JvmRuntimeProvider.provision()`.

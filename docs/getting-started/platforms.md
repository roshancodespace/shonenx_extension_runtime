# Platform Requirements

## Android
- `minSdk`: **24**
- `compileSdk`: **35**
- Uses `DexClassLoader` inside `ExtensionFrameworkPlugin` to load `extension_runtime_host.apk` in-process.
- Requires `android.permission.INTERNET` (included in the plugin manifest).

## iOS
- **Deployment Target**: iOS **13.0+**
- Uses `IosEmbeddedJvmTransport` backed by an embedded, interpreter-only **OpenJDK Zero** framework (`OpenJDKRuntime.xcframework`), requiring no JIT or subprocesses (sideloading supported).
- Uses the same `extension_desktop_runtime.jar` bridge artifact as Desktop (provisioned via `JvmRuntimeProvider.provision()`).
- During `pod install`, `PrepareEmbeddedRuntime.sh` stages `OpenJDKRuntime.xcframework` and the `embedded-bridge.jar` shim automatically (requires JDK 21+ on the macOS build host for `javac`/`jar`).
- `QuickJsRuntimeProvider` is also available in-process for JS/Sora extensions.

## Windows, Linux, macOS
- Uses `JvmSidecarTransport` over `dart:io` `Process.start`.
- Requires a Java 17 runtime (`java` / `java.exe`) and `extension_desktop_runtime.jar`, either bundled with your release or provisioned via `JvmRuntimeProvider.provision()`.

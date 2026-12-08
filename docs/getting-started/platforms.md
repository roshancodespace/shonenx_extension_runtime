# Platform Requirements

## Android
- `minSdk`: **24**
- `compileSdk`: **35**
- Uses `DexClassLoader` inside `ExtensionFrameworkPlugin` to load the runtime host APK in-process.
- Requires `android.permission.INTERNET` (included in the plugin manifest).

## Windows, Linux, macOS
- Uses `JvmSidecarTransport` over `dart:io` `Process.start`.
- Requires a Java 17 runtime (`java` / `java.exe`) and the desktop bridge JAR, either bundled with your release or provisioned via `JvmRuntimeProvider.provision()`.

## iOS
- JVM-based engines are marked unsupported on iOS by default. Supplying a custom `RuntimeProvider` allows non-JVM engines to run on iOS.

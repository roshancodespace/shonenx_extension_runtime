# Runtime & Java Setup

`JvmRuntimeProvider` never assumes `java` is globally installed on `PATH`.

## JRE Discovery Order (Desktop)
`JreProvisioner.findJavaExecutable()` checks in order:
1. Explicit `customJavaPath` passed to `JvmRuntimeProvider`
2. `EXTENSION_FRAMEWORK_JRE_DIR` environment variable
3. Bundled `jre/` or `runtime/jre/` directory next to the app executable
4. Managed JRE directory under `<storageDirectory>/runtime/jvm/jre`

## Bundling a Compact Windows JRE (`jlink`)
Use `scripts/package_windows_jre.ps1` with JDK 17 to generate a minimal ~38 MB JRE next to your Windows release executable:

```powershell
.\packages\shonenx_extension_runtime\scripts\package_windows_jre.ps1 `
  -JdkHome "C:\Program Files\Eclipse Adoptium\jdk-17" `
  -OutputDir ".\build\windows\x64\runner\Release\jre"
```

## On-Demand Provisioning
If no bundled JRE is present, `provision()` downloads and SHA-256 verifies the pinned Eclipse Temurin 17 JRE (licensed under GPLv2 with Classpath Exception). To also download your app's runtime bridge JAR/APK when not bundled, configure `JvmBridgeArtifact` on `JvmRuntimeProvider`:

```dart
final jvm = JvmRuntimeProvider(
  rootDirectory: storageDir,
  httpClient: httpClient,
  logger: logger,
  bridgeArtifact: JvmBridgeArtifact(
    version: '1.0.0',
    desktopJarUrl: 'https://your-org.example/releases/extension_desktop_runtime.jar',
    desktopJarSha256: '<sha256>',
    androidApkUrl: 'https://your-org.example/releases/extension_runtime_host.apk',
    androidApkSha256: '<sha256>',
  ),
);
```

You can also override the bridge path at runtime via `EXTENSION_FRAMEWORK_BRIDGE_PATH`.

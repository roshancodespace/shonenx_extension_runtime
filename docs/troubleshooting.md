# Troubleshooting

## `RuntimeUnavailableException: Java runtime not found`
- On Windows/Linux/macOS, either bundle a `jre/` folder next to your app executable (see [Runtime & Java Setup](/getting-started/java-setup)) or call `framework.runtimes.require('jvm').provision()` before calling `fetchInstalled` / `openSession`.

## `SHA-256 mismatch` during provisioning
- Indicates a corrupted or tampered download. Retry `provision(force: true)` on a clean network connection.

## `UnsupportedPlatformException`
- Verify `engine.supportedPlatforms.contains(HostPlatform.current)` before calling `fetchAvailable` or `openSession` on iOS or unsupported targets.

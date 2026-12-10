import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../../core/errors.dart';
import '../../core/logging.dart';
import '../../models/media_type.dart';
import '../../services/download_service.dart';
import '../contracts/runtime_provider.dart';
import 'android_host_transport.dart';
import 'ios_embedded_jvm_transport.dart';
import 'jre_provisioner.dart';
import 'jvm_sidecar_transport.dart';

/// Descriptor for a consumer-supplied runtime bridge artifact
/// (desktop JAR or Android host APK) with optional SHA-256 verification.
class JvmBridgeArtifact {
  final String version;
  final String desktopJarUrl;
  final String? desktopJarSha256;
  final String androidApkUrl;
  final String? androidApkSha256;

  const JvmBridgeArtifact({
    required this.version,
    required this.desktopJarUrl,
    this.desktopJarSha256,
    required this.androidApkUrl,
    this.androidApkSha256,
  });
}

/// Modular [RuntimeProvider] for JVM-based extension ecosystems
/// (Aniyomi, Mihon/Tachiyomi, Kotatsu, CloudStream).
class JvmRuntimeProvider extends RuntimeProvider {
  final Directory rootDirectory;
  final http.Client httpClient;
  final FrameworkLogger logger;
  final JvmBridgeArtifact? bridgeArtifact;
  final String? customJavaPath;
  final String? customBridgePath;

  late final JreProvisioner _jreProvisioner;
  final StreamController<RuntimeStatus> _statusController =
      StreamController.broadcast();

  RuntimeStatus _status = const RuntimeStatus(
    runtimeId: 'jvm',
    state: RuntimeState.uninitialized,
  );

  JvmSidecarTransport? _sidecar;
  AndroidHostTransport? _androidHost;
  IosEmbeddedJvmTransport? _iosHost;

  JvmRuntimeProvider({
    required this.rootDirectory,
    required this.httpClient,
    required this.logger,
    this.bridgeArtifact,
    this.customJavaPath,
    this.customBridgePath,
  }) {
    _jreProvisioner = JreProvisioner(
      runtimeDirectory: runtimeDir,
      httpClient: httpClient,
      logger: logger,
      customJavaPath: customJavaPath,
    );
  }

  @override
  String get id => 'jvm';

  @override
  String get displayName => 'JVM Extension Runtime';

  @override
  Set<HostPlatform> get supportedPlatforms => const {
        HostPlatform.android,
        HostPlatform.ios,
        HostPlatform.windows,
        HostPlatform.linux,
        HostPlatform.macos,
      };

  @override
  RuntimeStatus get status => _status;

  @override
  Stream<RuntimeStatus> get statusStream => _statusController.stream;

  Directory get runtimeDir =>
      Directory(p.join(rootDirectory.path, 'runtime', 'jvm'));

  String get defaultBridgePath {
    if (customBridgePath != null && customBridgePath!.isNotEmpty) {
      return customBridgePath!;
    }
    final fileName = Platform.isAndroid
        ? 'extension_runtime_host.apk'
        : 'extension_desktop_runtime.jar';
    return p.join(runtimeDir.path, fileName);
  }

  void _emitStatus(RuntimeStatus next) {
    _status = next;
    if (!_statusController.isClosed) {
      _statusController.add(next);
    }
  }

  /// Resolves the bridge JAR/APK path, checking env overrides and bundled locations first.
  Future<String?> findBridgeArtifact() async {
    final envBridge = Platform.environment['EXTENSION_FRAMEWORK_BRIDGE_PATH'];
    if (envBridge != null && envBridge.isNotEmpty) {
      final envFile = File(envBridge);
      if (await envFile.exists()) return envFile.path;
    }

    final managed = File(defaultBridgePath);
    if (await managed.exists()) return managed.path;

    if (HostPlatform.current.isDesktop) {
      final exeDir = File(Platform.resolvedExecutable).parent;
      final candidates = [
        File(p.join(exeDir.path, 'extension_desktop_runtime.jar')),
        File(p.join(exeDir.path, 'runtime', 'extension_desktop_runtime.jar')),
      ];
      for (final candidate in candidates) {
        if (await candidate.exists()) return candidate.path;
      }
    }
    return null;
  }

  @override
  Future<bool> isAvailable() async {
    if (!supportedPlatforms.contains(HostPlatform.current)) return false;
    final bridge = await findBridgeArtifact();
    if (bridge == null) return false;
    if (Platform.isAndroid || Platform.isIOS) return true;
    final java = await _jreProvisioner.findJavaExecutable();
    return java != null;
  }

  @override
  Future<void> provision({
    bool force = false,
    bool forceJre = false,
    JvmBridgeArtifact? artifactOverride,
    void Function(RuntimeProvisionProgress progress)? onProgress,
  }) async {
    if (!supportedPlatforms.contains(HostPlatform.current)) {
      throw UnsupportedPlatformException(displayName);
    }
    _emitStatus(const RuntimeStatus(
      runtimeId: 'jvm',
      state: RuntimeState.provisioning,
      message: 'Provisioning JVM runtime',
    ));

    try {
      if (!await runtimeDir.exists()) {
        await runtimeDir.create(recursive: true);
      }

      if (HostPlatform.current.isDesktop) {
        await _jreProvisioner.ensureJavaExecutable(
          force: forceJre,
          onProgress: onProgress,
        );
      }

      final existingBridge = await findBridgeArtifact();
      if (force || artifactOverride != null || existingBridge == null) {
        final artifact = artifactOverride ?? bridgeArtifact;
        if (artifact == null) {
          throw RuntimeUnavailableException(
            id,
            'No bridge artifact found at $defaultBridgePath and no JvmBridgeArtifact download URL configured.',
          );
        }
        final url = Platform.isAndroid
            ? artifact.androidApkUrl
            : artifact.desktopJarUrl;
        final sha = Platform.isAndroid
            ? artifact.androidApkSha256
            : artifact.desktopJarSha256;

        onProgress?.call(const RuntimeProvisionProgress(
            stage: 'Downloading runtime bridge'));
        final downloader = DownloadService(httpClient);
        await downloader.downloadFile(
          url,
          defaultBridgePath,
          expectedSha256: sha,
          onProgress: (received, total) {
            onProgress?.call(
              RuntimeProvisionProgress(
                stage: 'Downloading runtime bridge',
                progress: total != null && total > 0 ? received / total : null,
                bytesReceived: received,
                totalBytes: total,
              ),
            );
          },
        );
      }

      _emitStatus(RuntimeStatus(
        runtimeId: 'jvm',
        state: RuntimeState.uninitialized,
        version: bridgeArtifact?.version,
        message: 'Provisioned',
      ));
    } catch (e) {
      _emitStatus(RuntimeStatus(
        runtimeId: 'jvm',
        state: RuntimeState.error,
        message: 'Provisioning failed',
        error: e,
      ));
      rethrow;
    }
  }

  /// In-flight [initialize] call. Shared by concurrent callers so a burst of
  /// source operations cannot spin up multiple JVM hosts / sidecars at once.
  Future<RuntimeTransport>? _initializing;

  @override
  Future<RuntimeTransport> initialize() async {
    if (!supportedPlatforms.contains(HostPlatform.current)) {
      throw UnsupportedPlatformException(displayName);
    }
    final existing = transport;
    if (existing != null && _status.isReady) {
      return existing;
    }

    final inFlight = _initializing;
    if (inFlight != null) return inFlight;

    final future = _initializeInternal();
    _initializing = future;
    try {
      return await future;
    } finally {
      _initializing = null;
    }
  }

  Future<RuntimeTransport> _initializeInternal() async {
    final existing = transport;
    if (existing != null && _status.isReady) {
      return existing;
    }

    _emitStatus(const RuntimeStatus(
      runtimeId: 'jvm',
      state: RuntimeState.initializing,
    ));

    try {
      final bridgePath = await findBridgeArtifact();
      if (bridgePath == null) {
        throw RuntimeUnavailableException(
          id,
          'Bridge artifact not found. Call provision() first.',
        );
      }

      if (Platform.isAndroid) {
        final host = AndroidHostTransport(hostApkPath: bridgePath);
        await host.load();
        _androidHost = host;
        _emitStatus(RuntimeStatus(
          runtimeId: 'jvm',
          state: RuntimeState.ready,
          version: bridgeArtifact?.version,
        ));
        return host;
      }

      if (Platform.isIOS) {
        final iosHost = IosEmbeddedJvmTransport(
          bridgeJarPath: bridgePath,
          logDirectory: p.join(runtimeDir.path, 'logs'),
          logger: logger,
        );
        await iosHost.start();
        _iosHost = iosHost;
        _emitStatus(RuntimeStatus(
          runtimeId: 'jvm',
          state: RuntimeState.ready,
          version: bridgeArtifact?.version,
        ));
        return iosHost;
      }

      final javaExe = await _jreProvisioner.findJavaExecutable();
      if (javaExe == null) {
        throw RuntimeUnavailableException(
          id,
          'Java runtime not found. Bundle a JRE or call provision() first.',
        );
      }

      final sidecar = JvmSidecarTransport(
        javaExecutable: javaExe,
        bridgeJarPath: bridgePath,
        logger: logger,
      );
      await sidecar.start();
      _sidecar = sidecar;
      _emitStatus(RuntimeStatus(
        runtimeId: 'jvm',
        state: RuntimeState.ready,
        version: bridgeArtifact?.version,
      ));
      return sidecar;
    } catch (e) {
      _emitStatus(RuntimeStatus(
        runtimeId: 'jvm',
        state: RuntimeState.error,
        message: e.toString(),
        error: e,
      ));
      rethrow;
    }
  }

  @override
  RuntimeTransport? get transport {
    if (Platform.isAndroid) return _androidHost;
    if (Platform.isIOS) return _iosHost;
    return _sidecar;
  }

  @override
  Future<void> dispose() async {
    await _sidecar?.dispose();
    await _iosHost?.dispose();
    _sidecar = null;
    _androidHost = null;
    _iosHost = null;
    _emitStatus(const RuntimeStatus(
      runtimeId: 'jvm',
      state: RuntimeState.disposed,
    ));
    await _statusController.close();
  }
}

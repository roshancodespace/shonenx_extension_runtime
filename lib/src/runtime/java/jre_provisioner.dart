import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../../core/logging.dart';
import '../../models/media_type.dart';
import '../../services/download_service.dart';
import '../contracts/runtime_provider.dart';

/// Pinned Adoptium Temurin 17 JRE release descriptor with SHA-256 verification.
class JreArtifact {
  final String url;
  final String sha256;
  final String version;
  final bool isTarGz;

  const JreArtifact({
    required this.url,
    required this.sha256,
    required this.version,
    required this.isTarGz,
  });

  /// Returns the verified Temurin 17 JRE artifact for the current desktop platform.
  static JreArtifact? forCurrentPlatform() {
    if (Platform.isWindows) {
      return const JreArtifact(
        version: '17.0.12+7',
        url: 'https://github.com/adoptium/temurin17-binaries/releases/download/jdk-17.0.12%2B7/OpenJDK17U-jre_x64_windows_hotspot_17.0.12_7.zip',
        sha256: '646f1f60286670da309b586d0905f1df1a5c2f674d24006823d688bca65388f4',
        isTarGz: false,
      );
    }
    final arch = _unameArch();
    if (Platform.isMacOS) {
      if (arch == 'arm64' || arch == 'aarch64') {
        return const JreArtifact(
          version: '17.0.12+7',
          url: 'https://github.com/adoptium/temurin17-binaries/releases/download/jdk-17.0.12%2B7/OpenJDK17U-jre_aarch64_mac_hotspot_17.0.12_7.tar.gz',
          sha256: '5c1cb2cbd2ef3f2b529e2733d0ab55381e10c4c3607f4d62f2bf12f0942198bf',
          isTarGz: true,
        );
      }
      return const JreArtifact(
        version: '17.0.12+7',
        url: 'https://github.com/adoptium/temurin17-binaries/releases/download/jdk-17.0.12%2B7/OpenJDK17U-jre_x64_mac_hotspot_17.0.12_7.tar.gz',
        sha256: '331aceddc402263c5e47529234965927573ead684ea2b7a0358fbb6c279c1510',
        isTarGz: true,
      );
    }
    if (Platform.isLinux) {
      if (arch == 'aarch64' || arch == 'arm64') {
        return const JreArtifact(
          version: '17.0.12+7',
          url: 'https://github.com/adoptium/temurin17-binaries/releases/download/jdk-17.0.12%2B7/OpenJDK17U-jre_aarch64_linux_hotspot_17.0.12_7.tar.gz',
          sha256: '9dfe4c56463690ae67d22268980d8861eb46b907d7914f8f2e6fc7b25778c8ec',
          isTarGz: true,
        );
      }
      return const JreArtifact(
        version: '17.0.12+7',
        url: 'https://github.com/adoptium/temurin17-binaries/releases/download/jdk-17.0.12%2B7/OpenJDK17U-jre_x64_linux_hotspot_17.0.12_7.tar.gz',
        sha256: '0e8088d7a3a7496faba7ac8787db09dc0264c2bc6f568ea8024fd775a783e13c',
        isTarGz: true,
      );
    }
    return null;
  }

  static String _unameArch() {
    try {
      final res = Process.runSync('uname', ['-m']);
      return res.stdout.toString().trim().toLowerCase();
    } catch (_) {
      return 'x86_64';
    }
  }
}

/// Discovers bundled or provisioned JRE installations and provisions missing ones.
class JreProvisioner {
  final Directory runtimeDirectory;
  final http.Client httpClient;
  final FrameworkLogger logger;

  /// Optional explicit JRE directory or `java` executable override.
  final String? customJavaPath;

  JreProvisioner({
    required this.runtimeDirectory,
    required this.httpClient,
    required this.logger,
    this.customJavaPath,
  });

  Directory get managedJreDirectory =>
      Directory(p.join(runtimeDirectory.path, 'jre'));

  /// Searches for a valid `java` executable in priority order:
  /// 1. [customJavaPath] if specified
  /// 2. `EXTENSION_FRAMEWORK_JRE_DIR` environment variable
  /// 3. Bundled `jre/` directory alongside the running executable (for packaged Windows/desktop releases)
  /// 4. Managed [managedJreDirectory] in app storage
  Future<String?> findJavaExecutable() async {
    if (!HostPlatform.current.isDesktop) return null;

    if (customJavaPath != null && customJavaPath!.isNotEmpty) {
      final f = File(customJavaPath!);
      if (await f.exists()) return f.path;
      final inDir = await _findJavaInDirectory(Directory(customJavaPath!));
      if (inDir != null) return inDir;
    }

    final envDir = Platform.environment['EXTENSION_FRAMEWORK_JRE_DIR'];
    if (envDir != null && envDir.isNotEmpty) {
      final found = await _findJavaInDirectory(Directory(envDir));
      if (found != null) return found;
    }

    final exeDir = File(Platform.resolvedExecutable).parent;
    final bundledCandidates = [
      Directory(p.join(exeDir.path, 'jre')),
      Directory(p.join(exeDir.path, 'runtime', 'jre')),
      if (Platform.isMacOS)
        Directory(p.join(exeDir.parent.path, 'Resources', 'jre')),
    ];
    for (final candidate in bundledCandidates) {
      final found = await _findJavaInDirectory(candidate);
      if (found != null) return found;
    }

    return _findJavaInDirectory(managedJreDirectory);
  }

  /// Provisions the managed JRE if no bundled/local JRE is available (or when [force] is true).
  Future<String> ensureJavaExecutable({
    bool force = false,
    bool verifyChecksum = true,
    void Function(RuntimeProvisionProgress progress)? onProgress,
  }) async {
    if (!force) {
      final existing = await findJavaExecutable();
      if (existing != null) return existing;
    }

    final artifact = JreArtifact.forCurrentPlatform();
    if (artifact == null) {
      throw UnsupportedError('No JRE artifact configured for ${Platform.operatingSystem}');
    }

    final archiveExt = artifact.isTarGz ? 'tar.gz' : 'zip';
    final archivePath = p.join(runtimeDirectory.path, 'jre_download.$archiveExt');
    final downloader = DownloadService(httpClient);

    logger.info('JreProvisioner', 'Downloading Temurin JRE ${artifact.version}');
    onProgress?.call(const RuntimeProvisionProgress(stage: 'Downloading Java Runtime'));

    await downloader.downloadFile(
      artifact.url,
      archivePath,
      expectedSha256: verifyChecksum ? artifact.sha256 : null,
      onProgress: (received, total) {
        onProgress?.call(
          RuntimeProvisionProgress(
            stage: 'Downloading Java Runtime',
            progress: total != null && total > 0 ? received / total : null,
            bytesReceived: received,
            totalBytes: total,
          ),
        );
      },
    );

    onProgress?.call(const RuntimeProvisionProgress(stage: 'Extracting Java Runtime', progress: 1.0));
    await _extractArchive(archivePath, managedJreDirectory, isTarGz: artifact.isTarGz);
    try {
      final archiveFile = File(archivePath);
      if (await archiveFile.exists()) await archiveFile.delete();
    } catch (_) {}

    final javaExe = await _findJavaInDirectory(managedJreDirectory);
    if (javaExe == null) {
      throw StateError('Java executable not found after extracting JRE to ${managedJreDirectory.path}');
    }
    if (!Platform.isWindows) {
      await Process.run('chmod', ['+x', javaExe]);
    }
    logger.info('JreProvisioner', 'Provisioned Java Runtime at $javaExe');
    return javaExe;
  }

  Future<void> _extractArchive(
    String archivePath,
    Directory targetDir, {
    required bool isTarGz,
  }) async {
    if (await targetDir.exists()) {
      await targetDir.delete(recursive: true);
    }
    await targetDir.create(recursive: true);

    if (isTarGz && !Platform.isWindows) {
      final res = await Process.run('tar', ['-xzf', archivePath, '-C', targetDir.path]);
      if (res.exitCode != 0) {
        throw ProcessException('tar', ['-xzf', archivePath], '${res.stderr}', res.exitCode);
      }
    } else {
      final bytes = await File(archivePath).readAsBytes();
      final Archive archive;
      if (isTarGz) {
        final decompressed = GZipDecoder().decodeBytes(bytes);
        archive = TarDecoder().decodeBytes(decompressed);
      } else {
        archive = ZipDecoder().decodeBytes(bytes);
      }
      for (final file in archive) {
        final outPath = p.join(targetDir.path, file.name);
        if (file.isFile) {
          final outFile = File(outPath);
          await outFile.parent.create(recursive: true);
          await outFile.writeAsBytes(file.content as List<int>);
        } else {
          await Directory(outPath).create(recursive: true);
        }
      }
    }

    // Flatten single top-level directory (e.g. jdk-17.0.12+7-jre/) if present.
    final entries = await targetDir.list().toList();
    if (entries.length == 1 && entries.first is Directory) {
      final inner = entries.first as Directory;
      await for (final child in inner.list()) {
        final dest = p.join(targetDir.path, p.basename(child.path));
        await child.rename(dest);
      }
      await inner.delete();
    }
  }

  Future<String?> _findJavaInDirectory(Directory dir) async {
    if (!await dir.exists()) return null;
    final exeName = Platform.isWindows ? 'java.exe' : 'java';
    final direct = File(p.join(dir.path, 'bin', exeName));
    if (await direct.exists()) return direct.path;

    if (Platform.isMacOS) {
      final mac = File(p.join(dir.path, 'Contents', 'Home', 'bin', 'java'));
      if (await mac.exists()) return mac.path;
    }

    try {
      await for (final entity in dir.list(recursive: true, followLinks: false)) {
        if (entity is File && p.basename(entity.path) == exeName) {
          return entity.path;
        }
      }
    } catch (_) {}
    return null;
  }
}

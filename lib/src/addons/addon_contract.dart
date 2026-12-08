import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../core/logging.dart';
import '../core/storage.dart';

/// Immutable status snapshot of a [FrameworkAddon].
class AddonState {
  final bool isInstalled;
  final bool isDownloading;
  final double progress;
  final bool hasUpdate;
  final String? installedVersion;
  final String? latestVersion;
  final String? error;

  const AddonState({
    this.isInstalled = false,
    this.isDownloading = false,
    this.progress = 0.0,
    this.hasUpdate = false,
    this.installedVersion,
    this.latestVersion,
    this.error,
  });

  AddonState copyWith({
    bool? isInstalled,
    bool? isDownloading,
    double? progress,
    bool? hasUpdate,
    String? installedVersion,
    String? latestVersion,
    String? error,
  }) {
    return AddonState(
      isInstalled: isInstalled ?? this.isInstalled,
      isDownloading: isDownloading ?? this.isDownloading,
      progress: progress ?? this.progress,
      hasUpdate: hasUpdate ?? this.hasUpdate,
      installedVersion: installedVersion ?? this.installedVersion,
      latestVersion: latestVersion ?? this.latestVersion,
      error: error,
    );
  }
}

/// Shared dependencies injected into each [FrameworkAddon].
class AddonContext {
  final Directory addonsDirectory;
  final ExtensionStorage storage;
  final http.Client httpClient;
  final FrameworkLogger logger;

  const AddonContext({
    required this.addonsDirectory,
    required this.storage,
    required this.httpClient,
    required this.logger,
  });

  Future<Directory> directoryForAddon(String addonId) async {
    final dir = Directory(p.join(addonsDirectory.path, addonId));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }
}

/// Contract for optional companion addons (e.g. TorrServer) managed by [AddonManager].
abstract class FrameworkAddon {
  String get id;
  String get name;
  String get description;

  AddonState get state;
  Stream<AddonState> get stateStream;

  Future<void> initialize(AddonContext context);
  Future<bool> isInstalled();
  Future<void> install();
  Future<void> uninstall();
  Future<void> update() => install();
  Future<bool> checkForUpdate();
  Future<void> dispose();
}

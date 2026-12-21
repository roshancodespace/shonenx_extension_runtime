import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/errors.dart';
import '../../services/download_service.dart';
import '../addon_contract.dart';

/// Torrent file entry returned by TorrServer's `/torrents` API.
class TorrServerFile {
  final int id;
  final String path;
  final int length;

  const TorrServerFile({
    required this.id,
    required this.path,
    required this.length,
  });

  factory TorrServerFile.fromJson(Map<String, dynamic> json) => TorrServerFile(
        id: json['id'] as int? ?? 0,
        path: json['path']?.toString() ?? '',
        length: json['length'] as int? ?? 0,
      );
}

enum TorrentPreparationStage { startingServer, addingTorrent, findingFiles }

enum TorrentFailureKind { cancelled, metadataTimeout, noPlayableFiles, ambiguousFiles }

class TorrentPreparationException implements Exception {
  final TorrentFailureKind kind;
  const TorrentPreparationException(this.kind);

  @override
  String toString() => 'Torrent preparation: ${kind.name}';
}

class TorrentStats {
  final String? status;
  final int? peers;
  final int? totalPeers;
  final int? pendingPeers;
  final int? halfOpenPeers;
  final int? seeders;
  final double? downloadBytesPerSecond;
  final double? uploadBytesPerSecond;
  final int? loadedBytes;
  final int? torrentBytes;
  final int? preloadedBytes;
  final int? preloadSize;
  final int? fileCount;

  const TorrentStats({
    this.status,
    this.peers,
    this.totalPeers,
    this.pendingPeers,
    this.halfOpenPeers,
    this.seeders,
    this.downloadBytesPerSecond,
    this.uploadBytesPerSecond,
    this.loadedBytes,
    this.torrentBytes,
    this.preloadedBytes,
    this.preloadSize,
    this.fileCount,
  });

  factory TorrentStats.fromJson(Map<String, dynamic> json) {
    num? number(String key) {
      final value = json[key];
      return value is num && value.isFinite && value >= 0 ? value : null;
    }

    int? integer(String key) => number(key)?.toInt();
    final status = json['stat_string'];
    final files = json['file_stats'];
    return TorrentStats(
      status: status is String && status.trim().isNotEmpty
          ? status.trim()
          : null,
      peers: integer('active_peers'),
      totalPeers: integer('total_peers'),
      pendingPeers: integer('pending_peers'),
      halfOpenPeers: integer('half_open_peers'),
      seeders: integer('connected_seeders'),
      downloadBytesPerSecond: number('download_speed')?.toDouble(),
      uploadBytesPerSecond: number('upload_speed')?.toDouble(),
      loadedBytes: integer('loaded_size'),
      torrentBytes: integer('torrent_size'),
      preloadedBytes: integer('preloaded_bytes'),
      preloadSize: integer('preload_size'),
      fileCount: files is List ? files.length : null,
    );
  }

  double? get preloadProgress {
    final size = preloadSize;
    final loaded = preloadedBytes;
    if (size == null || size <= 0 || loaded == null || loaded < 0) return null;
    return (loaded / size).clamp(0.0, 1.0).toDouble();
  }
}

/// Companion addon providing local HTTP streaming for magnet and `.torrent` links
/// via a managed `TorrServer` subprocess.
class TorrServerAddon extends FrameworkAddon {
  static const String _addonId = 'torrserver';
  static const String _versionKey = 'addon_torrserver_version';
  static const String _fallbackVersion = 'MatriX.141';
  static const String _latestReleaseApi =
      'https://api.github.com/repos/YouROK/TorrServer/releases/latest';

  static const Set<String> _streamableExtensions = {
    '.mp4',
    '.mkv',
    '.avi',
    '.mov',
    '.webm',
    '.m4v',
    '.flv',
    '.wmv',
    '.ts',
    '.mp3',
    '.flac',
    '.m4a',
    '.aac',
    '.ogg',
    '.wav',
  };

  final StreamController<AddonState> _stateController =
      StreamController.broadcast();
  AddonState _state = const AddonState();

  AddonContext? _context;
  Directory? _dir;
  Process? _process;
  int? _port;
  String? _activeHash;
  Future<void>? _startFuture;
  Future<String>? _streamFuture;
  int _streamGeneration = 0;
  int _processGeneration = 0;

  @override
  String get id => _addonId;

  @override
  String get name => 'TorrServer';

  @override
  String get description => 'Local torrent-to-HTTP streaming server';

  @override
  AddonState get state => _state;

  @override
  Stream<AddonState> get stateStream => _stateController.stream;

  bool _ready = false;
  bool get isRunning => _process != null && _port != null && _ready;
  bool get isSupported => switch (Abi.current()) {
    Abi.androidArm || Abi.androidArm64 || Abi.androidX64 || Abi.androidIA32 ||
    Abi.linuxX64 || Abi.linuxArm64 || Abi.macosX64 || Abi.macosArm64 ||
    Abi.windowsX64 => true,
    _ => false,
  };
  int? get port => _port;
  Uri? get baseUrl => _port == null ? null : Uri.parse('http://127.0.0.1:$_port');
  String? get activeHash => _activeHash;

  AddonContext get _ctx {
    final c = _context;
    if (c == null) {
      throw const FrameworkLifecycleException('TorrServerAddon is not initialized');
    }
    return c;
  }

  void _emit(AddonState next) {
    _state = next;
    if (!_stateController.isClosed) {
      _stateController.add(next);
    }
  }

  @override
  Future<void> initialize(AddonContext context) async {
    _context = context;
    _dir = await context.directoryForAddon(id);
    final installed = await isInstalled();
    final version = await context.storage.getString(_versionKey);
    _emit(_state.copyWith(isInstalled: installed, installedVersion: version));
  }

  String get _binaryName =>
      Platform.isWindows ? 'torrserver.exe' : 'torrserver';

  File get _binaryFile => File(p.join(_dir!.path, _binaryName));

  @override
  Future<bool> isInstalled() async {
    if (!isSupported) return false;
    if (_dir == null) return false;
    return _binaryFile.exists();
  }

  String get _assetName {
    final isArm = Abi.current() == Abi.linuxArm64 || Abi.current() == Abi.macosArm64;
    if (Platform.isWindows) return 'TorrServer-windows-amd64.exe';
    if (Platform.isMacOS) return 'TorrServer-darwin-${isArm ? 'arm64' : 'amd64'}';
    if (Platform.isLinux) return 'TorrServer-linux-${isArm ? 'arm64' : 'amd64'}';
    if (Platform.isAndroid) {
      return switch (Abi.current()) {
        Abi.androidArm64 => 'TorrServer-android-arm64',
        Abi.androidArm => 'TorrServer-android-arm7',
        Abi.androidX64 => 'TorrServer-android-amd64',
        Abi.androidIA32 => 'TorrServer-android-386',
        _ => throw UnsupportedPlatformException('TorrServer on ${Abi.current()}'),
      };
    }
    throw UnsupportedPlatformException('TorrServer on ${Platform.operatingSystem}');
  }

  Future<String> _fetchLatestTag() async {
    try {
      final res = await _ctx.httpClient
          .get(Uri.parse(_latestReleaseApi))
          .timeout(const Duration(seconds: 10));
      if (res.statusCode == 200) {
        final decoded = jsonDecode(res.body);
        if (decoded is Map && decoded['tag_name'] is String) {
          return (decoded['tag_name'] as String).trim();
        }
      }
    } catch (_) {}
    return await _ctx.storage.getString(_versionKey) ?? _fallbackVersion;
  }

  @override
  Future<bool> checkForUpdate() async {
    if (!await isInstalled()) return false;
    final current = await _ctx.storage.getString(_versionKey);
    final latest = await _fetchLatestTag();
    final hasUpdate = current != null && current != latest;
    _emit(_state.copyWith(hasUpdate: hasUpdate, latestVersion: latest));
    return hasUpdate;
  }

  @override
  Future<void> install() async {
    if (!isSupported) throw UnsupportedPlatformException('TorrServer');
    if (_state.isDownloading) return;
    if (_process != null || _startFuture != null) {
      throw const ExtensionInstallException('Stop TorrServer before updating');
    }
    _emit(_state.copyWith(isDownloading: true, progress: 0.0, error: null));
    try {
      final tag = await _fetchLatestTag();
      final url =
          'https://github.com/YouROK/TorrServer/releases/download/$tag/$_assetName';
      final downloader = DownloadService(_ctx.httpClient);
      await downloader.downloadFile(
        url,
        _binaryFile.path,
        onProgress: (received, total) {
          if (total != null && total > 0) {
            _emit(_state.copyWith(
              isDownloading: true,
              progress: received / total,
            ));
          }
        },
      );
      if (!Platform.isWindows) {
        final result = await Process.run('chmod', ['+x', _binaryFile.path]);
        if (result.exitCode != 0) {
          throw const ExtensionInstallException('Unable to make TorrServer executable');
        }
      }
      await _ctx.storage.setString(_versionKey, tag);
      _emit(_state.copyWith(
        isInstalled: true,
        isDownloading: false,
        progress: 1.0,
        hasUpdate: false,
        installedVersion: tag,
        latestVersion: tag,
      ));
    } catch (e) {
      _emit(_state.copyWith(isDownloading: false, error: e.toString()));
      rethrow;
    }
  }

  @override
  Future<void> uninstall() async {
    if (_state.isDownloading) {
      throw const ExtensionInstallException('Wait for the addon download to finish');
    }
    await stop();
    if (_dir != null && await _dir!.exists()) {
      await _dir!.delete(recursive: true);
      await _dir!.create(recursive: true);
    }
    await _ctx.storage.remove(_versionKey);
    _emit(const AddonState(isInstalled: false));
  }

  Future<int> _findFreePort() async {
    final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = socket.port;
    await socket.close();
    return port;
  }

  /// Starts the TorrServer daemon if not already running.
  Future<void> ensureStarted() {
    final inFlight = _startFuture;
    if (inFlight != null) return inFlight;
    if (isRunning) return Future.value();

    final future = _startImpl().whenComplete(() => _startFuture = null);
    _startFuture = future;
    return future;
  }

  Future<void> _startImpl() async {
    final generation = _processGeneration;
    if (!await isInstalled()) {
      throw const ExtensionInstallException(
        'TorrServer is not installed. Call install() first.',
      );
    }
    final port = await _findFreePort();
    final dataDir = Directory(p.join(_dir!.path, 'data'));
    if (!await dataDir.exists()) {
      await dataDir.create(recursive: true);
    }

    if (generation != _processGeneration) {
      throw const TorrentPreparationException(TorrentFailureKind.cancelled);
    }
    final args = ['-p', '$port', '-d', dataDir.path];
    final Process proc;
    if (Platform.isAndroid) {
      final is64Bit = Abi.current() == Abi.androidArm64 ||
          Abi.current() == Abi.androidX64;
      final linker = is64Bit ? '/system/bin/linker64' : '/system/bin/linker';
      proc = await Process.start(linker, [_binaryFile.path, ...args]);
    } else {
      proc = await Process.start(_binaryFile.path, args);
    }

    if (generation != _processGeneration) {
      proc.kill();
      await Future.wait([proc.stdout.drain<void>(), proc.stderr.drain<void>()]);
      throw const TorrentPreparationException(TorrentFailureKind.cancelled);
    }
    unawaited(proc.stdout.drain<void>());
    unawaited(proc.stderr.drain<void>());
    _process = proc;
    _port = port;

    unawaited(proc.exitCode.then((code) {
      _ctx.logger.info('TorrServer', 'Process exited with code $code');
      if (identical(_process, proc)) {
        _process = null;
        _port = null;
        _ready = false;
        _activeHash = null;
        _emit(_state.copyWith(error: _state.error));
      }
    }));

    final deadline = DateTime.now().add(const Duration(seconds: 12));
    while (DateTime.now().isBefore(deadline)) {
      if (!identical(_process, proc)) {
        throw const RuntimeExecutionException('TorrServer exited before becoming ready');
      }
      try {
        final res = await _ctx.httpClient
            .get(Uri.parse('http://127.0.0.1:$port/echo'))
            .timeout(const Duration(seconds: 1));
        if (res.statusCode == 200 && identical(_process, proc)) {
          _ready = true;
          _emit(_state.copyWith(error: _state.error));
          return;
        }
      } catch (_) {}
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    if (identical(_process, proc)) await stop();
    throw const RuntimeExecutionException('TorrServer timed out waiting for readiness');
  }

  /// Resolves a magnet or `.torrent` [url] into a local HTTP stream URL.
  Future<String> startStream({
    required String url,
    String? title,
    String? episode,
    int? preferredFileIndex,
    void Function(TorrentPreparationStage)? onStage,
    bool Function()? isCancelled,
  }) {
    final previous = _streamFuture;
    final generation = ++_streamGeneration;
    bool cancelled() => generation != _streamGeneration ||
        (isCancelled?.call() ?? false);

    Future<String> run() async {
      if (previous != null) {
        try {
          await previous;
        } catch (_) {}
      }
      return _startStreamImpl(
        url: url,
        title: title,
        episode: episode,
        preferredFileIndex: preferredFileIndex,
        onStage: onStage,
        isCancelled: cancelled,
      );
    }

    final future = run();
    _streamFuture = future;
    return future.whenComplete(() {
      if (identical(_streamFuture, future)) _streamFuture = null;
    });
  }

  Future<String> _startStreamImpl({
    required String url,
    String? title,
    String? episode,
    int? preferredFileIndex,
    void Function(TorrentPreparationStage)? onStage,
    required bool Function() isCancelled,
  }) async {
    void checkCancellation() {
      if (isCancelled()) {
        throw const TorrentPreparationException(TorrentFailureKind.cancelled);
      }
    }

    checkCancellation();
    _activeHash = null;
    onStage?.call(TorrentPreparationStage.startingServer);
    await ensureStarted();
    checkCancellation();
    final base = baseUrl!;
    onStage?.call(TorrentPreparationStage.addingTorrent);

    final addRes = await _ctx.httpClient
        .post(
          base.resolve('/torrents'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({
            'action': 'add',
            'link': url,
            'title': title ?? '',
            'save_to_db': false,
          }),
        )
        .timeout(const Duration(seconds: 20));

    checkCancellation();
    if (addRes.statusCode != 200) {
      throw RuntimeExecutionException(
        'TorrServer add failed (${addRes.statusCode}): ${addRes.body}',
      );
    }

    final added = jsonDecode(addRes.body) as Map<String, dynamic>;
    final hash = added['hash']?.toString() ?? '';
    if (hash.isEmpty) {
      throw const RuntimeExecutionException('TorrServer did not return a torrent hash');
    }
    _activeHash = hash;
    onStage?.call(TorrentPreparationStage.findingFiles);

    var files = _parseFiles(added['file_stats']);
    final deadline = DateTime.now().add(const Duration(seconds: 25));
    while (files.isEmpty && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 400));
      checkCancellation();
      final statRes = await _ctx.httpClient.post(
        base.resolve('/torrents'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'action': 'get', 'hash': hash}),
      ).timeout(const Duration(seconds: 4));
      checkCancellation();
      if (statRes.statusCode == 200) {
        final statMap = jsonDecode(statRes.body) as Map<String, dynamic>;
        files = _parseFiles(statMap['file_stats']);
      }
    }

    checkCancellation();
    if (files.isEmpty) {
      throw const TorrentPreparationException(TorrentFailureKind.metadataTimeout);
    }
    final chosen = _pickFile(
      files,
      episode: episode,
      preferredFileIndex: preferredFileIndex,
    );
    final index = chosen.id;
    return base
        .resolve('/stream')
        .replace(queryParameters: {'link': hash, 'index': '$index', 'play': ''})
        .toString();
  }

  List<TorrServerFile> _parseFiles(dynamic raw) {
    if (raw is! List) return const [];
    return raw
        .whereType<Map<dynamic, dynamic>>()
        .where((m) => m['id'] is int && m['path'] is String)
        .map((m) => TorrServerFile.fromJson(Map<String, dynamic>.from(m)))
        .toList();
  }

  TorrServerFile _pickFile(
    List<TorrServerFile> files, {
    String? episode,
    int? preferredFileIndex,
  }) {
    final pool = files.where((f) =>
        _streamableExtensions.contains(p.extension(f.path).toLowerCase())).toList();
    if (pool.isEmpty) {
      throw const TorrentPreparationException(TorrentFailureKind.noPlayableFiles);
    }
    if (preferredFileIndex != null) {
      for (final f in pool) {
        if (f.id == preferredFileIndex) return f;
      }
    }
    if (pool.length == 1) return pool.first;
    if (episode != null && episode.trim().isNotEmpty) {
      final epNum = RegExp.escape(episode.trim());
      final epRegex = RegExp('(?:^|[^0-9])0*$epNum(?:[^0-9]|\$)');
      final matches = pool.where((f) =>
          epRegex.hasMatch(p.basenameWithoutExtension(f.path))).toList();
      if (matches.length == 1) return matches.single;
    }
    throw const TorrentPreparationException(TorrentFailureKind.ambiguousFiles);
  }

  Future<TorrentStats?> getActiveStats() async {
    final base = baseUrl;
    final hash = _activeHash;
    if (!isRunning || base == null || hash == null) return null;
    final response = await _ctx.httpClient.post(
      base.resolve('/torrents'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'action': 'get', 'hash': hash}),
    ).timeout(const Duration(seconds: 4));
    if (response.statusCode != 200 || hash != _activeHash || base != baseUrl) {
      return null;
    }
    return TorrentStats.fromJson(jsonDecode(response.body) as Map<String, dynamic>);
  }

  /// Stops the active stream and terminates the TorrServer process.
  Future<void> stop() async {
    ++_streamGeneration;
    ++_processGeneration;
    _ready = false;
    _activeHash = null;
    _port = null;
    final proc = _process;
    _process = null;
    if (proc != null) _emit(_state.copyWith(error: _state.error));
    if (proc != null) {
      proc.kill(ProcessSignal.sigterm);
      await proc.exitCode.timeout(
        const Duration(seconds: 2),
        onTimeout: () {
          proc.kill(ProcessSignal.sigkill);
          return -1;
        },
      );
    }
  }

  @override
  Future<void> dispose() async {
    await stop();
    await _stateController.close();
  }
}

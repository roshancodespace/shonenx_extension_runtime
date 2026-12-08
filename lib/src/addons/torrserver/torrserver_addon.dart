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

  bool get isRunning => _process != null && _port != null;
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
    if (Platform.isIOS) return false;
    if (_dir == null) return false;
    return _binaryFile.exists();
  }

  String get _assetName {
    final isArm = Platform.version.toLowerCase().contains('arm') ||
        Platform.version.toLowerCase().contains('aarch64');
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
    return _fallbackVersion;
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
    if (_state.isDownloading) return;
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
        await Process.run('chmod', ['+x', _binaryFile.path]);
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
    if (isRunning) return Future.value();
    final inFlight = _startFuture;
    if (inFlight != null) return inFlight;

    final future = _startImpl().whenComplete(() => _startFuture = null);
    _startFuture = future;
    return future;
  }

  Future<void> _startImpl() async {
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

    final args = ['-p', '$port', '-d', dataDir.path];
    final Process proc;
    if (Platform.isAndroid) {
      final linker = File('/system/bin/linker64').existsSync()
          ? '/system/bin/linker64'
          : '/system/bin/linker';
      proc = await Process.start(linker, [_binaryFile.path, ...args]);
    } else {
      proc = await Process.start(_binaryFile.path, args);
    }

    _process = proc;
    _port = port;

    unawaited(proc.exitCode.then((code) {
      _ctx.logger.info('TorrServer', 'Process exited with code $code');
      if (identical(_process, proc)) {
        _process = null;
        _port = null;
      }
    }));

    final deadline = DateTime.now().add(const Duration(seconds: 12));
    while (DateTime.now().isBefore(deadline)) {
      if (_process == null) {
        throw const RuntimeExecutionException('TorrServer exited before becoming ready');
      }
      try {
        final res = await _ctx.httpClient
            .get(Uri.parse('http://127.0.0.1:$port/echo'))
            .timeout(const Duration(seconds: 1));
        if (res.statusCode == 200) return;
      } catch (_) {}
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    await stop();
    throw const RuntimeExecutionException('TorrServer timed out waiting for readiness');
  }

  /// Resolves a magnet or `.torrent` [url] into a local HTTP stream URL.
  Future<String> startStream({
    required String url,
    String? title,
    String? episode,
    int? preferredFileIndex,
  }) {
    final inFlight = _streamFuture;
    if (inFlight != null) return inFlight;

    final future = _startStreamImpl(
      url: url,
      title: title,
      episode: episode,
      preferredFileIndex: preferredFileIndex,
    ).whenComplete(() => _streamFuture = null);
    _streamFuture = future;
    return future;
  }

  Future<String> _startStreamImpl({
    required String url,
    String? title,
    String? episode,
    int? preferredFileIndex,
  }) async {
    await ensureStarted();
    final base = baseUrl!;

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

    var files = _parseFiles(added['file_stats']);
    final deadline = DateTime.now().add(const Duration(seconds: 25));
    while (files.isEmpty && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 400));
      final statRes = await _ctx.httpClient.post(
        base.resolve('/torrents'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'action': 'get', 'hash': hash}),
      );
      if (statRes.statusCode == 200) {
        final statMap = jsonDecode(statRes.body) as Map<String, dynamic>;
        files = _parseFiles(statMap['file_stats']);
      }
    }

    final chosen = _pickFile(
      files,
      episode: episode,
      preferredFileIndex: preferredFileIndex,
    );
    final index = chosen?.id ?? preferredFileIndex ?? 1;
    return base
        .resolve('/stream')
        .replace(queryParameters: {'link': hash, 'index': '$index', 'play': ''})
        .toString();
  }

  List<TorrServerFile> _parseFiles(dynamic raw) {
    if (raw is! List) return const [];
    return raw
        .whereType<Map<dynamic, dynamic>>()
        .map((m) => TorrServerFile.fromJson(Map<String, dynamic>.from(m)))
        .toList();
  }

  TorrServerFile? _pickFile(
    List<TorrServerFile> files, {
    String? episode,
    int? preferredFileIndex,
  }) {
    if (files.isEmpty) return null;
    if (preferredFileIndex != null) {
      for (final f in files) {
        if (f.id == preferredFileIndex) return f;
      }
    }
    final streamable = files
        .where((f) => _streamableExtensions.contains(p.extension(f.path).toLowerCase()))
        .toList();
    final pool = streamable.isNotEmpty ? streamable : files;

    if (episode != null && episode.trim().isNotEmpty) {
      final epNum = episode.trim();
      final epRegex = RegExp('(?:^|[^0-9])$epNum(?:[^0-9]|\$)');
      for (final f in pool) {
        if (epRegex.hasMatch(p.basenameWithoutExtension(f.path))) {
          return f;
        }
      }
    }

    pool.sort((a, b) => b.length.compareTo(a.length));
    return pool.first;
  }

  /// Stops the active stream and terminates the TorrServer process.
  Future<void> stop() async {
    _activeHash = null;
    _port = null;
    final proc = _process;
    _process = null;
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

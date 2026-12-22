import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/cancellation.dart';
import '../../core/errors.dart';
import '../../core/logging.dart';
import '../contracts/runtime_provider.dart';

/// Out-of-process JVM [RuntimeTransport] communicating over stdin/stdout JSON lines.
class JvmSidecarTransport implements RuntimeTransport {
  final String javaExecutable;
  final String bridgeJarPath;
  final FrameworkLogger logger;
  final int maxHeapMb;

  /// Initial JVM heap. Kept small so an idle sidecar does not reserve/commit a
  /// large heap up-front; the JVM will grow on demand up to [maxHeapMb].
  final int initialHeapMb;

  final Duration idleTimeout;

  Process? _process;
  bool _initialized = false;
  Completer<void>? _startCompleter;
  Timer? _idleTimer;
  int _activeOperations = 0;
  final Set<String> _leasedStreams = {};
  Future<void>? _stopFuture;
  int _nextId = 0;

  final Map<String, Completer<dynamic>> _pending = {};
  final Map<String, StreamController<dynamic>> _streams = {};
  final Map<String, String> _tokenToRequestId = {};
  final Map<String, ({String method, Map<String, dynamic> args})> _bootstrapCalls = {};

  JvmSidecarTransport({
    required this.javaExecutable,
    required this.bridgeJarPath,
    required this.logger,
    this.maxHeapMb = 2048,
    this.initialHeapMb = 32,
    this.idleTimeout = const Duration(seconds: 60),
  });

  bool get isRunning => _initialized && _process != null;

  /// Starts the JVM sidecar process and waits briefly for the ready signal.
  Future<void> start() async {
    _idleTimer?.cancel();
    _idleTimer = null;
    final stopping = _stopFuture;
    if (stopping != null) await stopping;
    if (_initialized && _process != null) return;
    if (_startCompleter != null) return _startCompleter!.future;

    final completer = Completer<void>();
    _startCompleter = completer;

    try {
      final launchJar = await _prepareLaunchJar(bridgeJarPath);
      final readySignal = Completer<void>();

      logger.info('JvmSidecar', 'Starting JVM sidecar ($launchJar)');
      final proc = await Process.start(javaExecutable, [
        '-Dfile.encoding=UTF-8',
        '-Dsun.stdout.encoding=UTF-8',
        '-Dsun.stderr.encoding=UTF-8',
        '-Xms${initialHeapMb}m',
        '-Xmx${maxHeapMb}m',
        '-jar',
        launchJar,
      ]);
      _process = proc;

      proc.stdout
          .transform(const Utf8Decoder(allowMalformed: true))
          .transform(const LineSplitter())
          .listen(_handleLine);

      proc.stderr
          .transform(const Utf8Decoder(allowMalformed: true))
          .transform(const LineSplitter())
          .listen((line) {
        logger.debug('JvmSidecar:stderr', line);
        if (line.contains('Sidecar Process Started') && !readySignal.isCompleted) {
          readySignal.complete();
        }
      });

      unawaited(proc.exitCode.then((code) {
        logger.info('JvmSidecar', 'Sidecar exited with code $code');
        if (identical(_process, proc)) {
          _process = null;
          _initialized = false;
          _failAllPending(
            RuntimeExecutionException('JVM sidecar exited unexpectedly (code $code)'),
          );
        }
      }));

      await readySignal.future.timeout(
        const Duration(seconds: 10),
        onTimeout: () {
          logger.warning('JvmSidecar', 'Startup banner not seen within 10s; continuing');
        },
      );

      if (_bootstrapCalls.isNotEmpty) {
        logger.info('JvmSidecar', 'Replaying ${_bootstrapCalls.length} extension bootstrap call(s)');
        await Future.wait(
          _bootstrapCalls.values.map(
            (c) => _invokeRaw(c.method, c.args).catchError((Object e) {
              logger.warning('JvmSidecar', 'Failed to replay ${c.method}: $e');
              return null;
            }),
          ),
        );
      }

      _initialized = true;
      completer.complete();
    } catch (e, st) {
      completer.completeError(
        RuntimeUnavailableException('jvm', 'Failed to start JVM sidecar', cause: e),
        st,
      );
      rethrow;
    } finally {
      _startCompleter = null;
    }
  }

  /// Copies the bridge JAR to a versioned cache file on Windows so updates
  /// never fail due to Windows file-locking on an open JAR.
  Future<String> _prepareLaunchJar(String jarPath) async {
    if (!Platform.isWindows) return jarPath;
    try {
      final source = File(jarPath);
      if (!await source.exists()) return jarPath;
      final stat = await source.stat();
      final cacheDir = Directory(p.join(p.dirname(jarPath), '.runtime_cache'));
      if (!await cacheDir.exists()) {
        await cacheDir.create(recursive: true);
      }
      final cachedName = 'runtime_${stat.size}_${stat.modified.millisecondsSinceEpoch}.jar';
      final cachedFile = File(p.join(cacheDir.path, cachedName));

      await for (final entity in cacheDir.list()) {
        if (entity is File && entity.path != cachedFile.path) {
          try {
            await entity.delete();
          } catch (_) {}
        }
      }

      if (!await cachedFile.exists() || await cachedFile.length() != stat.size) {
        await source.copy(cachedFile.path);
      }
      return cachedFile.path;
    } catch (_) {
      return jarPath;
    }
  }

  void _handleLine(String line) {
    if (line.isEmpty) return;
    Map<String, dynamic> msg;
    try {
      final decoded = jsonDecode(line);
      if (decoded is! Map<String, dynamic>) return;
      msg = decoded;
    } catch (_) {
      logger.debug('JvmSidecar:stdout', line);
      return;
    }

    final id = msg['id']?.toString();
    if (id == null) return;

    final streamCtrl = _streams[id];
    if (streamCtrl != null) {
      if (msg['done'] == true || msg['status'] == 'completed') {
        _streams.remove(id);
        _removeTokenMapping(id);
        _releaseStreamLease(id);
        if (!streamCtrl.isClosed) streamCtrl.close();
      } else if (msg.containsKey('error') || msg['success'] == false) {
        _streams.remove(id);
        _removeTokenMapping(id);
        _releaseStreamLease(id);
        if (!streamCtrl.isClosed) {
          streamCtrl.addError(
            RuntimeExecutionException.fromRemote(
              msg['error']?.toString() ?? 'Unknown stream error',
            ),
          );
          streamCtrl.close();
        }
      } else if (msg.containsKey('event')) {
        if (!streamCtrl.isClosed) streamCtrl.add(msg['event']);
      } else if (msg.containsKey('data')) {
        if (!streamCtrl.isClosed) streamCtrl.add(msg['data']);
      }
      return;
    }

    final completer = _pending.remove(id);
    _removeTokenMapping(id);
    if (completer == null || completer.isCompleted) return;

    if (msg.containsKey('error') || msg['success'] == false) {
      completer.completeError(
        RuntimeExecutionException.fromRemote(
          msg['error']?.toString() ?? 'Unknown JVM error',
        ),
      );
    } else {
      completer.complete(msg['data']);
    }
  }

  void _removeTokenMapping(String reqId) {
    _tokenToRequestId.removeWhere((_, v) => v == reqId);
  }

  Future<void> _acquireOperation() async {
    _idleTimer?.cancel();
    _idleTimer = null;
    _activeOperations++;
    try {
      await start();
    } catch (_) {
      _releaseOperation();
      rethrow;
    }
  }

  void _releaseOperation() {
    if (_activeOperations > 0) _activeOperations--;
    if (_activeOperations != 0 || _process == null) return;

    _idleTimer?.cancel();
    _idleTimer = Timer(idleTimeout, () {
      if (_activeOperations == 0 && _process != null) {
        unawaited(_shutdownIfIdle());
      }
    });
  }

  Future<void> _shutdownIfIdle() async {
    if (_activeOperations != 0 || _process == null) return;
    await dispose();
  }

  void _releaseStreamLease(String reqId) {
    if (_leasedStreams.remove(reqId)) _releaseOperation();
  }

  void _failAllPending(Object error) {
    for (final completer in _pending.values) {
      if (!completer.isCompleted) completer.completeError(error);
    }
    _pending.clear();
    for (final ctrl in _streams.values) {
      if (!ctrl.isClosed) {
        ctrl.addError(error);
        ctrl.close();
      }
    }
    for (final reqId in _leasedStreams.toList()) {
      _releaseStreamLease(reqId);
    }
    _streams.clear();
    _tokenToRequestId.clear();
  }

  static String? _bootstrapKey(String method, Map<String, dynamic> arguments) {
    final folder = arguments['folderPath']?.toString();
    if (folder == null || folder.isEmpty) return null;
    return switch (method) {
      'loadExtensions' => 'loadExtensions:${arguments['engine'] ?? ''}:$folder',
      'kotatsuLoadExtensions' => 'kotatsuLoadExtensions:$folder',
      'csGetInstalledPlugins' => 'csGetInstalledPlugins:$folder',
      _ => null,
    };
  }

  Future<dynamic> _invokeRaw(
    String method,
    Map<String, dynamic> arguments, {
    Duration timeout = const Duration(minutes: 2),
    CancellationToken? cancellationToken,
  }) async {
    final reqId = (++_nextId).toString();
    final completer = Completer<dynamic>();
    _pending[reqId] = completer;

    final payloadArgs = Map<String, dynamic>.from(arguments);
    if (cancellationToken != null) {
      _tokenToRequestId[cancellationToken.id] = reqId;
      payloadArgs['token'] = cancellationToken.id;
      cancellationToken.onCancel(() => cancel(cancellationToken.id));
    }

    try {
      _process!.stdin.writeln(jsonEncode({
        'id': reqId,
        'method': method,
        'args': payloadArgs,
      }));
    } catch (e) {
      _pending.remove(reqId);
      _removeTokenMapping(reqId);
      throw RuntimeExecutionException('Failed to write to JVM sidecar', cause: e);
    }

    return await completer.future.timeout(
      timeout,
      onTimeout: () {
        _pending.remove(reqId);
        _removeTokenMapping(reqId);
        throw TimeoutException('JVM sidecar call "$method" timed out', timeout);
      },
    );
  }

  @override
  Future<dynamic> invoke(
    String method,
    Map<String, dynamic> arguments, {
    Duration timeout = const Duration(minutes: 2),
    CancellationToken? cancellationToken,
  }) async {
    cancellationToken?.throwIfCancelled();
    await _acquireOperation();
    try {
      final result = await _invokeRaw(
        method,
        arguments,
        timeout: timeout,
        cancellationToken: cancellationToken,
      );
      final key = _bootstrapKey(method, arguments);
      if (key != null) {
        _bootstrapCalls[key] = (
          method: method,
          args: Map<String, dynamic>.from(arguments),
        );
      }
      return result;
    } finally {
      _releaseOperation();
    }
  }

  @override
  Stream<dynamic> invokeStream(
    String method,
    Map<String, dynamic> arguments, {
    CancellationToken? cancellationToken,
  }) {
    final controller = StreamController<dynamic>();
    final reqId = (++_nextId).toString();
    final payloadArgs = Map<String, dynamic>.from(arguments);
    if (cancellationToken != null) {
      payloadArgs['token'] = cancellationToken.id;
    }

    controller.onListen = () {
      _streams[reqId] = controller;
      _activeOperations++;
      _leasedStreams.add(reqId);
      _idleTimer?.cancel();
      _idleTimer = null;
      if (cancellationToken != null) {
        _tokenToRequestId[cancellationToken.id] = reqId;
        cancellationToken.onCancel(() => cancel(cancellationToken.id));
      }

      () async {
        try {
          cancellationToken?.throwIfCancelled();
          await start();
          _process!.stdin.writeln(jsonEncode({
            'id': reqId,
            'method': method,
            'args': payloadArgs,
          }));
        } catch (e, st) {
          _streams.remove(reqId);
          _removeTokenMapping(reqId);
          _releaseStreamLease(reqId);
          if (!controller.isClosed) {
            controller.addError(e, st);
            await controller.close();
          }
        }
      }();
    };

    controller.onCancel = () {
      _streams.remove(reqId);
      _removeTokenMapping(reqId);
      _releaseStreamLease(reqId);
    };

    return controller.stream;
  }

  @override
  Future<bool> cancel(String tokenId) async {
    final reqId = _tokenToRequestId.remove(tokenId);
    if (reqId != null) {
      final completer = _pending.remove(reqId);
      if (completer != null && !completer.isCompleted) {
        completer.completeError(const ExtensionCancelledException());
      }
      final stream = _streams.remove(reqId);
      _releaseStreamLease(reqId);
      if (stream != null && !stream.isClosed) {
        stream.addError(const ExtensionCancelledException());
        await stream.close();
      }
    }
    if (!isRunning) return false;
    try {
      await invoke('cancelRequest', {'token': tokenId}, timeout: const Duration(seconds: 5));
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Gracefully shuts down the JVM sidecar process.
  Future<void> dispose() async {
    _idleTimer?.cancel();
    _idleTimer = null;
    final existingStop = _stopFuture;
    if (existingStop != null) return existingStop;

    final proc = _process;
    _process = null;
    _initialized = false;
    _failAllPending(const ExtensionCancelledException('JVM runtime disposed'));
    if (proc == null) return;

    final stop = () async {
      try {
        await proc.stdin.close();
      } catch (_) {}

      try {
        await proc.exitCode.timeout(const Duration(seconds: 2));
      } on TimeoutException {
        proc.kill(ProcessSignal.sigterm);
        try {
          await proc.exitCode.timeout(const Duration(seconds: 2));
        } on TimeoutException {
          proc.kill();
          await proc.exitCode;
        }
      }
    }();

    _stopFuture = stop;
    try {
      await stop;
    } finally {
      _stopFuture = null;
    }
  }
}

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

  Process? _process;
  bool _initialized = false;
  Completer<void>? _startCompleter;
  int _nextId = 0;

  final Map<String, Completer<dynamic>> _pending = {};
  final Map<String, StreamController<dynamic>> _streams = {};
  final Map<String, String> _tokenToRequestId = {};

  JvmSidecarTransport({
    required this.javaExecutable,
    required this.bridgeJarPath,
    required this.logger,
    this.maxHeapMb = 2048,
    this.initialHeapMb = 32,
  });

  bool get isRunning => _initialized && _process != null;

  /// Starts the JVM sidecar process and waits briefly for the ready signal.
  Future<void> start() async {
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
        if (!streamCtrl.isClosed) streamCtrl.close();
      } else if (msg.containsKey('error') || msg['success'] == false) {
        _streams.remove(id);
        _removeTokenMapping(id);
        if (!streamCtrl.isClosed) {
          streamCtrl.addError(
            RuntimeExecutionException(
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
        RuntimeExecutionException(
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
    _streams.clear();
    _tokenToRequestId.clear();
  }

  @override
  Future<dynamic> invoke(
    String method,
    Map<String, dynamic> arguments, {
    Duration timeout = const Duration(minutes: 2),
    CancellationToken? cancellationToken,
  }) async {
    cancellationToken?.throwIfCancelled();
    if (!isRunning) {
      await start();
    }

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

    return completer.future.timeout(
      timeout,
      onTimeout: () {
        _pending.remove(reqId);
        _removeTokenMapping(reqId);
        throw TimeoutException('JVM sidecar call "$method" timed out', timeout);
      },
    );
  }

  @override
  Stream<dynamic> invokeStream(
    String method,
    Map<String, dynamic> arguments, {
    CancellationToken? cancellationToken,
  }) {
    final controller = StreamController<dynamic>();
    final reqId = (++_nextId).toString();
    _streams[reqId] = controller;

    final payloadArgs = Map<String, dynamic>.from(arguments);
    if (cancellationToken != null) {
      _tokenToRequestId[cancellationToken.id] = reqId;
      payloadArgs['token'] = cancellationToken.id;
      cancellationToken.onCancel(() => cancel(cancellationToken.id));
    }

    controller.onCancel = () {
      _streams.remove(reqId);
      _removeTokenMapping(reqId);
    };

    () async {
      try {
        cancellationToken?.throwIfCancelled();
        if (!isRunning) await start();
        _process!.stdin.writeln(jsonEncode({
          'id': reqId,
          'method': method,
          'args': payloadArgs,
        }));
      } catch (e, st) {
        _streams.remove(reqId);
        _removeTokenMapping(reqId);
        if (!controller.isClosed) {
          controller.addError(e, st);
          await controller.close();
        }
      }
    }();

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
    final proc = _process;
    _process = null;
    _initialized = false;
    _failAllPending(const ExtensionCancelledException('JVM runtime disposed'));
    if (proc == null) return;
    try {
      proc.stdin.close();
    } catch (_) {}
    final exited = await proc.exitCode
        .timeout(const Duration(seconds: 2), onTimeout: () => -1);
    if (exited == -1) {
      proc.kill(ProcessSignal.sigterm);
    }
  }
}

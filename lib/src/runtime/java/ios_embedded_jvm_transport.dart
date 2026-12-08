import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';

import '../../core/cancellation.dart';
import '../../core/errors.dart';
import '../../core/logging.dart';
import '../contracts/runtime_provider.dart';

/// iOS [RuntimeTransport] communicating with the in-process OpenJDK Zero VM
/// via [MethodChannel] (`extension_framework/ios_jvm`).
class IosEmbeddedJvmTransport implements RuntimeTransport {
  static const MethodChannel _channel =
      MethodChannel('extension_framework/ios_jvm');

  final String bridgeJarPath;
  final String? logDirectory;
  final FrameworkLogger logger;

  bool _started = false;
  int _nextId = 0;

  IosEmbeddedJvmTransport({
    required this.bridgeJarPath,
    required this.logger,
    this.logDirectory,
  });

  bool get isStarted => _started;

  /// Starts the embedded OpenJDK Zero VM and loads [bridgeJarPath].
  Future<void> start() async {
    if (_started) return;

    _channel.setMethodCallHandler((call) async {
      if (call.method == 'log' && call.arguments is List) {
        for (final line in call.arguments as List) {
          logger.debug('IosEmbeddedJvm', line.toString());
        }
      }
    });

    try {
      await _channel.invokeMethod<void>('start', {
        if (logDirectory != null) 'logDirectory': logDirectory,
      });
      await _channel.invokeMethod<void>('load', {
        'jarPath': bridgeJarPath,
      });
      _started = true;
    } on PlatformException catch (e, st) {
      throw RuntimeUnavailableException(
        'jvm',
        e.message ?? 'Failed to start iOS embedded JVM',
        cause: e,
        stackTrace: st,
      );
    }
  }

  @override
  Future<dynamic> invoke(
    String method,
    Map<String, dynamic> arguments, {
    Duration timeout = const Duration(minutes: 2),
    CancellationToken? cancellationToken,
  }) async {
    cancellationToken?.throwIfCancelled();
    if (!_started) {
      await start();
    }

    final reqId = 'ios_${++_nextId}';
    final payload = Map<String, dynamic>.from(arguments);
    if (cancellationToken != null) {
      payload['token'] = cancellationToken.id;
    }

    final requestJson = jsonEncode({
      'id': reqId,
      'method': method,
      'args': payload,
    });

    try {
      final raw = await _channel
          .invokeMethod<String>('call', {
            'jarPath': bridgeJarPath,
            'request': requestJson,
          })
          .timeout(timeout);

      cancellationToken?.throwIfCancelled();

      if (raw == null || raw.isEmpty) {
        return null;
      }
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      if (decoded['success'] == false) {
        throw RuntimeExecutionException(
          decoded['error']?.toString() ?? 'iOS JVM call "$method" failed',
        );
      }
      return decoded['data'];
    } on PlatformException catch (e, st) {
      throw RuntimeExecutionException(
        e.message ?? 'iOS JVM call "$method" failed',
        cause: e,
        stackTrace: st,
      );
    }
  }

  @override
  Stream<dynamic> invokeStream(
    String method,
    Map<String, dynamic> arguments, {
    CancellationToken? cancellationToken,
  }) async* {
    final result = await invoke(
      method,
      arguments,
      cancellationToken: cancellationToken,
    );
    if (result is List) {
      for (final item in result) {
        cancellationToken?.throwIfCancelled();
        yield item;
      }
    } else if (result != null) {
      yield result;
    }
  }

  @override
  Future<bool> cancel(String tokenId) async {
    if (!_started) return false;
    try {
      final res = await invoke('cancelRequest', {'token': tokenId});
      return res == true;
    } catch (_) {
      return false;
    }
  }

  Future<void> dispose() async {
    if (!_started) return;
    _started = false;
    try {
      await _channel.invokeMethod<void>('unload', {
        'jarPath': bridgeJarPath,
      });
    } catch (_) {}
  }
}

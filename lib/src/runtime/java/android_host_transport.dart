import 'dart:async';

import 'package:flutter/services.dart';

import '../../core/cancellation.dart';
import '../../core/errors.dart';
import '../../core/logging.dart';
import '../contracts/runtime_provider.dart';

/// Android [RuntimeTransport] communicating with the native `DexClassLoader`
/// host over Flutter platform channels.
class AndroidHostTransport implements RuntimeTransport {
  static const MethodChannel _hostChannel =
      MethodChannel('extension_framework/host');
  static const EventChannel _streamChannel =
      EventChannel('extension_framework/stream');

  final String hostApkPath;
  final FrameworkLogger? logger;
  bool _loaded = false;

  AndroidHostTransport({required this.hostApkPath, this.logger});

  bool get isLoaded => _loaded;

  /// Loads the runtime host APK/DEX into the Android plugin if not already loaded.
  Future<void> load({Map<String, dynamic> settings = const {}}) async {
    if (_loaded) return;
    _hostChannel.setMethodCallHandler((call) async {
      if (call.method != 'runtimeLog' || call.arguments is! Map) return;
      final record = call.arguments as Map;
      final level = switch (record['level']?.toString().toUpperCase()) {
        'ERROR' => LogLevel.error,
        'WARNING' || 'WARN' => LogLevel.warning,
        'DEBUG' => LogLevel.debug,
        _ => LogLevel.info,
      };
      logger?.log(level, 'AndroidHost:${record['scope']}',
          record['message'].toString());
    });
    final ok = await _hostChannel.invokeMethod<bool>('loadRuntimeHost', {
      'path': hostApkPath,
      'settings': settings,
    });
    if (ok != true) {
      throw RuntimeUnavailableException(
        'jvm',
        'Android runtime host failed to load from $hostApkPath',
      );
    }
    _loaded = true;
  }

  /// Checks whether the native plugin already has a runtime host loaded in memory.
  Future<bool> checkLoaded() async {
    final ok = await _hostChannel.invokeMethod<bool>('isLoaded');
    _loaded = ok ?? false;
    return _loaded;
  }

  @override
  Future<dynamic> invoke(
    String method,
    Map<String, dynamic> arguments, {
    Duration timeout = const Duration(minutes: 2),
    CancellationToken? cancellationToken,
  }) async {
    cancellationToken?.throwIfCancelled();
    if (!_loaded) {
      await load();
    }

    final payload = Map<String, dynamic>.from(arguments);
    if (cancellationToken != null) {
      payload['token'] = cancellationToken.id;
      cancellationToken.onCancel(() => cancel(cancellationToken.id));
    }

    final watch = Stopwatch()..start();
    try {
      final result = await _hostChannel.invokeMethod<dynamic>('invoke', {
        'method': method,
        'args': payload,
      }).timeout(timeout);
      logger?.debug(
          'AndroidHost', '$method completed in ${watch.elapsedMilliseconds}ms');
      return result;
    } on PlatformException catch (e, st) {
      logger?.error(
          'AndroidHost', '$method failed in ${watch.elapsedMilliseconds}ms',
          error: e,
          stackTrace: e.details is String
              ? StackTrace.fromString(e.details as String)
              : st);
      throw RuntimeExecutionException.fromRemote(
        e.message ?? 'Android runtime call "$method" failed',
        cause: e,
        stackTrace: e.details is String
            ? StackTrace.fromString(e.details as String)
            : st,
      );
    } catch (e, st) {
      logger?.error(
          'AndroidHost', '$method failed in ${watch.elapsedMilliseconds}ms',
          error: e, stackTrace: st);
      rethrow;
    }
  }

  @override
  Stream<dynamic> invokeStream(
    String method,
    Map<String, dynamic> arguments, {
    CancellationToken? cancellationToken,
  }) {
    final payload = Map<String, dynamic>.from(arguments);
    if (cancellationToken != null) {
      payload['token'] = cancellationToken.id;
      cancellationToken.onCancel(() => cancel(cancellationToken.id));
    }

    return _streamChannel.receiveBroadcastStream({
      'method': method,
      'args': payload,
    });
  }

  Future<void> dispose() async {
    _hostChannel.setMethodCallHandler(null);
    _loaded = false;
  }

  @override
  Future<bool> cancel(String tokenId) async {
    try {
      final res = await _hostChannel.invokeMethod<bool>('cancelRequest', {
        'token': tokenId,
      });
      return res ?? false;
    } catch (_) {
      return false;
    }
  }
}

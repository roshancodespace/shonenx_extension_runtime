import 'dart:async';

import 'package:flutter/services.dart';

import '../../core/cancellation.dart';
import '../../core/errors.dart';
import '../contracts/runtime_provider.dart';

/// Android [RuntimeTransport] communicating with the native `DexClassLoader`
/// host over Flutter platform channels.
class AndroidHostTransport implements RuntimeTransport {
  static const MethodChannel _hostChannel = MethodChannel('extension_framework/host');
  static const EventChannel _streamChannel = EventChannel('extension_framework/stream');

  final String hostApkPath;
  bool _loaded = false;

  /// In-flight `loadRuntimeHost` invocation. Multiple concurrent callers share a
  /// single platform-channel call so the native host is never loaded twice.
  Future<void>? _loading;

  AndroidHostTransport({required this.hostApkPath});

  bool get isLoaded => _loaded;

  /// Loads the runtime host APK/DEX into the Android plugin if not already loaded.
  Future<void> load({Map<String, dynamic> settings = const {}}) async {
    if (_loaded) return;
    final inFlight = _loading;
    if (inFlight != null) return inFlight;
    final future = _load(settings);
    _loading = future;
    try {
      await future;
    } finally {
      _loading = null;
    }
  }

  Future<void> _load(Map<String, dynamic> settings) async {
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

    try {
      return await _hostChannel
          .invokeMethod<dynamic>('invoke', {
            'method': method,
            'args': payload,
          })
          .timeout(timeout);
    } on PlatformException catch (e, st) {
      throw RuntimeExecutionException(
        e.message ?? 'Android runtime call "$method" failed',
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

import 'dart:async';
import 'errors.dart';

/// Cooperative cancellation token passed to long-running extension operations.
class CancellationToken {
  final String id;
  bool _isCancelled = false;
  final List<FutureOr<void> Function()> _listeners = [];

  CancellationToken([String? id])
      : id = id ?? 'req_${DateTime.now().microsecondsSinceEpoch}';

  bool get isCancelled => _isCancelled;

  /// Registers a callback invoked immediately if already cancelled, or upon [cancel].
  void onCancel(FutureOr<void> Function() callback) {
    if (_isCancelled) {
      callback();
    } else {
      _listeners.add(callback);
    }
  }

  /// Throws [ExtensionCancelledException] if this token has been cancelled.
  void throwIfCancelled() {
    if (_isCancelled) {
      throw const ExtensionCancelledException();
    }
  }

  /// Marks this token cancelled and notifies registered listeners.
  Future<void> cancel() async {
    if (_isCancelled) return;
    _isCancelled = true;
    final listeners = List<FutureOr<void> Function()>.from(_listeners);
    _listeners.clear();
    for (final listener in listeners) {
      await listener();
    }
  }
}

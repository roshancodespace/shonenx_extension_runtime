import 'dart:async';
import 'package:flutter/foundation.dart';

/// Severity levels for framework log events.
enum LogLevel { debug, info, warning, error }

/// Structured log event emitted by the framework, engines, or runtimes.
class LogRecord {
  final DateTime timestamp;
  final LogLevel level;
  final String scope;
  final String message;
  final Object? error;
  final StackTrace? stackTrace;

  const LogRecord({
    required this.timestamp,
    required this.level,
    required this.scope,
    required this.message,
    this.error,
    this.stackTrace,
  });

  @override
  String toString() {
    final errPart = error != null ? ' | $error' : '';
    return '[${level.name.toUpperCase()}][$scope] $message$errPart';
  }
}

/// Lightweight logger with optional stream subscription and custom sink.
class FrameworkLogger {
  final LogLevel minLevel;
  final void Function(LogRecord record)? onRecord;
  final StreamController<LogRecord> _controller = StreamController.broadcast();

  FrameworkLogger({
    this.minLevel = LogLevel.info,
    this.onRecord,
  });

  /// Broadcast stream of log records at or above [minLevel].
  Stream<LogRecord> get stream => _controller.stream;

  void log(
    LogLevel level,
    String scope,
    String message, {
    Object? error,
    StackTrace? stackTrace,
  }) {
    if (level.index < minLevel.index) return;
    final record = LogRecord(
      timestamp: DateTime.now(),
      level: level,
      scope: scope,
      message: message,
      error: error,
      stackTrace: stackTrace,
    );
    if (onRecord != null) {
      onRecord!(record);
    } else {
      debugPrint(record.toString());
    }
    if (!_controller.isClosed) {
      _controller.add(record);
    }
  }

  void debug(String scope, String message) => log(LogLevel.debug, scope, message);
  void info(String scope, String message) => log(LogLevel.info, scope, message);
  void warning(String scope, String message, {Object? error}) =>
      log(LogLevel.warning, scope, message, error: error);
  void error(String scope, String message, {Object? error, StackTrace? stackTrace}) =>
      log(LogLevel.error, scope, message, error: error, stackTrace: stackTrace);

  Future<void> dispose() async {
    await _controller.close();
  }
}

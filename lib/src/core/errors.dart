import '../models/extension_source.dart';

/// Base exception for all errors thrown by the extension framework.
class ExtensionException implements Exception {
  final String message;
  final Object? cause;
  final StackTrace? stackTrace;

  const ExtensionException(this.message, {this.cause, this.stackTrace});

  @override
  String toString() =>
      cause == null ? '$runtimeType: $message' : '$runtimeType: $message ($cause)';
}

/// Thrown when the framework is used before initialization or after disposal.
class FrameworkLifecycleException extends ExtensionException {
  const FrameworkLifecycleException(super.message, {super.cause, super.stackTrace});
}

/// Thrown when a requested engine ID is not registered.
class EngineNotFoundException extends ExtensionException {
  final String engineId;
  const EngineNotFoundException(this.engineId)
      : super('No extension engine registered for "$engineId"');
}

/// Thrown when an engine or runtime does not support the current platform.
class UnsupportedPlatformException extends ExtensionException {
  final String feature;
  const UnsupportedPlatformException(this.feature)
      : super('$feature is not supported on this platform');
}

/// Thrown when a required runtime (such as a JVM or Android host) is missing or not ready.
class RuntimeUnavailableException extends ExtensionException {
  final String runtimeId;
  const RuntimeUnavailableException(this.runtimeId, String reason, {super.cause})
      : super('Runtime "$runtimeId" unavailable: $reason');
}

/// Thrown when an extension or runtime call fails during execution.
class RuntimeExecutionException extends ExtensionException {
  const RuntimeExecutionException(super.message, {super.cause, super.stackTrace});

  /// Classifies explicit verification failures reported by older runtime hosts.
  factory RuntimeExecutionException.fromRemote(
    String message, {
    Object? cause,
    StackTrace? stackTrace,
  }) {
    final normalized = message.toLowerCase();
    if (normalized.contains('cloudflare challenge required') ||
        normalized.contains('cloudflare verification failed')) {
      return WebsiteVerificationRequiredException(
        message,
        cause: cause,
        stackTrace: stackTrace,
      );
    }
    return RuntimeExecutionException(
      message,
      cause: cause,
      stackTrace: stackTrace,
    );
  }
}

/// Error reported by a JavaScript plugin, including its optional HTTP status.
class JsPluginException extends RuntimeExecutionException {
  final int? reportedStatus;
  final String? code;

  const JsPluginException(
    super.message, {
    this.reportedStatus,
    this.code,
    super.stackTrace,
  });

  @override
  String toString() => '$runtimeType: $message'
      '${reportedStatus == null ? '' : ' (reported HTTP $reportedStatus)'}'
      '${code == null ? '' : ' [$code]'}';
}

/// The website reported that verification is required. This is not a confirmation
/// that a browser session or a subsequent request will have access.
class WebsiteVerificationRequiredException extends RuntimeExecutionException {
  const WebsiteVerificationRequiredException(
    super.message, {
    super.cause,
    super.stackTrace,
  });
}

/// Thrown when an operation is cancelled via [CancellationToken].
class ExtensionCancelledException extends ExtensionException {
  const ExtensionCancelledException([super.message = 'Operation cancelled']);
}

/// Thrown when installing, updating, or removing an extension fails.
class ExtensionInstallException extends ExtensionException {
  const ExtensionInstallException(super.message, {super.cause, super.stackTrace});
}

/// Thrown when removing a repository would break installed extensions that depend on its bundle.
class RepositoryInUseException extends ExtensionException {
  final String engineId;
  final String repositoryUrl;
  final List<ExtensionSource> dependentExtensions;

  const RepositoryInUseException({
    required this.engineId,
    required this.repositoryUrl,
    required this.dependentExtensions,
    required String message,
  }) : super(message);
}

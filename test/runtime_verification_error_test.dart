import 'package:flutter_test/flutter_test.dart';
import 'package:shonenx_extension_runtime/shonenx_extension_runtime.dart';

void main() {
  test('explicit remote challenge failures preserve a typed error', () {
    final original = StateError('remote error');
    final stackTrace = StackTrace.current;
    final error = RuntimeExecutionException.fromRemote(
      'IOException: Cloudflare challenge required. Please solve Cloudflare in WebView',
      cause: original,
      stackTrace: stackTrace,
    );
    expect(error, isA<WebsiteVerificationRequiredException>());
    expect(error, isA<RuntimeExecutionException>());
    expect(error.cause, same(original));
    expect(error.stackTrace, same(stackTrace));
  });

  test('generic HTTP access denial is not labeled a challenge', () {
    final error = RuntimeExecutionException.fromRemote('HTTP 403 Forbidden');
    expect(error, isA<RuntimeExecutionException>());
    expect(error, isNot(isA<WebsiteVerificationRequiredException>()));
  });
}

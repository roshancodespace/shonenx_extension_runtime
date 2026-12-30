import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shonenx_extension_runtime/src/core/logging.dart';
import 'package:shonenx_extension_runtime/src/runtime/java/android_host_transport.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('forwards native runtime logs and remote stack traces', () async {
    final records = <LogRecord>[];
    final logger = FrameworkLogger(
      minLevel: LogLevel.debug,
      onRecord: records.add,
    );
    const channel = MethodChannel('extension_framework/host');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'loadRuntimeHost') return true;
      throw PlatformException(
        code: 'RUNTIME_INVOKE_ERROR',
        message: 'fixture error',
        details: 'fixture native stack',
      );
    });
    final transport =
        AndroidHostTransport(hostApkPath: 'fixture.apk', logger: logger);
    try {
      await transport.load();
      await messenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(const MethodCall('runtimeLog', {
          'level': 'DEBUG',
          'scope': 'fixture',
          'message': 'native diagnostic',
        })),
        null,
      );
      expect(records.single.scope, 'AndroidHost:fixture');
      expect(records.single.level, LogLevel.debug);
      expect(records.single.message, 'native diagnostic');
      await expectLater(transport.invoke('getPopular', {}), throwsA(anything));
      expect(
          records.last.stackTrace.toString(), contains('fixture native stack'));
    } finally {
      await transport.dispose();
      messenger.setMockMethodCallHandler(channel, null);
      await logger.dispose();
    }
  });
}

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shonenx_extension_runtime/src/models/media_type.dart';
import 'package:shonenx_extension_runtime/src/runtime/java/desktop_package_cleanup.dart';

void main() {
  group('cleanupConvertedDesktopPackages', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('desktop_cleanup_test_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('deletes apk when matching non-empty jar is newer or same age on desktop', () async {
      final apk = File(p.join(tempDir.path, 'com.example.ext.apk'));
      await apk.writeAsBytes([1, 2, 3]);
      await apk.setLastModified(DateTime(2026, 1, 1, 12, 0, 0));

      final jar = File(p.join(tempDir.path, 'com.example.ext.jar'));
      await jar.writeAsBytes([4, 5, 6]);
      await jar.setLastModified(DateTime(2026, 1, 1, 12, 0, 5));

      final deleted = await cleanupConvertedDesktopPackages(
        tempDir,
        sourceExtension: 'apk',
        platformOverride: HostPlatform.linux,
      );

      expect(deleted, 1);
      expect(await apk.exists(), isFalse);
      expect(await jar.exists(), isTrue);
    });

    test('keeps apk when jar is missing, empty, or older than apk', () async {
      final missingJarApk = File(p.join(tempDir.path, 'missing.apk'));
      await missingJarApk.writeAsBytes([1, 2, 3]);

      final emptyJarApk = File(p.join(tempDir.path, 'empty.apk'));
      await emptyJarApk.writeAsBytes([1, 2, 3]);
      await File(p.join(tempDir.path, 'empty.jar')).writeAsBytes([]);

      final staleJarApk = File(p.join(tempDir.path, 'stale.apk'));
      await staleJarApk.writeAsBytes([1, 2, 3]);
      await staleJarApk.setLastModified(DateTime(2026, 1, 2, 12, 0, 0));
      final staleJar = File(p.join(tempDir.path, 'stale.jar'));
      await staleJar.writeAsBytes([4, 5, 6]);
      await staleJar.setLastModified(DateTime(2026, 1, 1, 12, 0, 0));

      final deleted = await cleanupConvertedDesktopPackages(
        tempDir,
        sourceExtension: 'apk',
        platformOverride: HostPlatform.linux,
      );

      expect(deleted, 0);
      expect(await missingJarApk.exists(), isTrue);
      expect(await emptyJarApk.exists(), isTrue);
      expect(await staleJarApk.exists(), isTrue);
    });

    test('does nothing on non-desktop platforms', () async {
      final apk = File(p.join(tempDir.path, 'mobile.apk'));
      await apk.writeAsBytes([1, 2, 3]);
      final jar = File(p.join(tempDir.path, 'mobile.jar'));
      await jar.writeAsBytes([4, 5, 6]);

      final deleted = await cleanupConvertedDesktopPackages(
        tempDir,
        sourceExtension: 'apk',
        platformOverride: HostPlatform.android,
      );

      expect(deleted, 0);
      expect(await apk.exists(), isTrue);
    });
  });
}

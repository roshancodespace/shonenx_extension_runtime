import 'dart:convert';
import 'dart:io';

import 'package:shonenx_extension_runtime/shonenx_extension_runtime.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('ext_fw_addons_test_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('AddonManager registers TorrServerAddon, installs, checks updates, and uninstalls', () async {
    var latestTag = 'MatriX.141';
    final httpClient = MockClient((req) async {
      if (req.url.toString().contains('releases/latest')) {
        return http.Response(jsonEncode({'tag_name': latestTag}), 200);
      }
      return http.Response.bytes([1, 2, 3, 4], 200);
    });

    final framework = await ExtensionFramework.initialize(
      config: FrameworkConfig(
        storageDirectory: tempDir,
        httpClient: httpClient,
        registerDefaultRuntimes: false,
      ),
    );

    final torr = framework.addons.get<TorrServerAddon>();
    expect(torr.id, 'torrserver');
    expect(await torr.isInstalled(), isFalse);

    await torr.install();
    expect(await torr.isInstalled(), isTrue);
    expect(torr.state.installedVersion, 'MatriX.141');

    latestTag = 'MatriX.142';
    expect(await torr.checkForUpdate(), isTrue);
    expect(torr.state.hasUpdate, isTrue);

    await torr.uninstall();
    expect(await torr.isInstalled(), isFalse);

    await framework.dispose();
  });
}

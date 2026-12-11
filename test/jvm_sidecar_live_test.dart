import 'dart:io';

import 'package:shonenx_extension_runtime/shonenx_extension_runtime.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  test('JvmSidecarTransport executes real JVM process calls and disposes cleanly', () async {
    final whichJava = await Process.run('which', ['java']);
    final whichJavac = await Process.run('which', ['javac']);
    final whichJar = await Process.run('which', ['jar']);
    if (whichJava.exitCode != 0 || whichJavac.exitCode != 0 || whichJar.exitCode != 0) {
      return;
    }

    final tempDir = await Directory.systemTemp.createTemp('ext_fw_jvm_live_');
    try {
      final javaExe = whichJava.stdout.toString().trim();
      final srcFile = File(p.join(tempDir.path, 'MiniSidecar.java'));
      await srcFile.writeAsString(r'''
import java.io.*;
public class MiniSidecar {
  public static void main(String[] args) throws Exception {
    System.err.println("Sidecar Process Started");
    System.err.flush();
    BufferedReader br = new BufferedReader(new InputStreamReader(System.in, "UTF-8"));
    String line;
    while ((line = br.readLine()) != null) {
      if (line.contains("\"method\":\"ping\"")) {
        String id = extractId(line);
        System.out.println("{\"id\":\"" + id + "\",\"success\":true,\"data\":{\"pong\":true}}");
        System.out.flush();
      } else if (line.contains("\"method\":\"stream\"")) {
        String id = extractId(line);
        System.out.println("{\"id\":\"" + id + "\",\"event\":{\"n\":1}}");
        System.out.println("{\"id\":\"" + id + "\",\"event\":{\"n\":2}}");
        System.out.println("{\"id\":\"" + id + "\",\"done\":true}");
        System.out.flush();
      }
    }
  }
  private static String extractId(String json) {
    int i = json.indexOf("\"id\":\"");
    int s = i + 6;
    int e = json.indexOf("\"", s);
    return json.substring(s, e);
  }
}
''');

      final compileRes = await Process.run('javac', [srcFile.path]);
      expect(compileRes.exitCode, 0, reason: '${compileRes.stderr}');

      final manifestFile = File(p.join(tempDir.path, 'MANIFEST.MF'));
      await manifestFile.writeAsString('Main-Class: MiniSidecar\n');

      final jarPath = p.join(tempDir.path, 'mini_sidecar.jar');
      final jarRes = await Process.run(
        'jar',
        ['cfm', jarPath, manifestFile.path, '-C', tempDir.path, 'MiniSidecar.class'],
      );
      expect(jarRes.exitCode, 0, reason: '${jarRes.stderr}');

      final transport = JvmSidecarTransport(
        javaExecutable: javaExe,
        bridgeJarPath: jarPath,
        logger: FrameworkLogger(minLevel: LogLevel.error),
        idleTimeout: const Duration(milliseconds: 100),
      );

      // Creating the transport must not start a JVM process.
      expect(transport.isRunning, isFalse);

      final ping = await transport.invoke('ping', {});
      expect(transport.isRunning, isTrue);
      expect(ping, {'pong': true});

      final events = await transport.invokeStream('stream', {}).toList();
      expect(events, [
        {'n': 1},
        {'n': 2},
      ]);

      // A completed stream releases its lease; the idle JVM is then evicted.
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(transport.isRunning, isFalse);

      // The transport can start a fresh JVM after idle eviction.
      final secondPing = await transport.invoke('ping', {});
      expect(secondPing, {'pong': true});
      expect(transport.isRunning, isTrue);

      await transport.dispose();
      expect(transport.isRunning, isFalse);
    } finally {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    }
  });
}

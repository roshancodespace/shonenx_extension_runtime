import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shonenx_extension_runtime/shonenx_extension_runtime.dart';

class _ScriptedJvmTransport implements RuntimeTransport {
  bool loaded = false;
  int loadCalls = 0;
  int searchCalls = 0;
  bool failNextSearchAsUnloaded = false;

  @override
  Future<bool> cancel(String tokenId) async => true;

  @override
  Future<dynamic> invoke(
    String method,
    Map<String, dynamic> arguments, {
    Duration timeout = const Duration(minutes: 2),
    CancellationToken? cancellationToken,
  }) async {
    cancellationToken?.throwIfCancelled();
    if (method == 'loadExtensions') {
      loadCalls++;
      // Yield briefly so concurrent callers exercise single-flight coalescing.
      await Future<void>.delayed(const Duration(milliseconds: 10));
      loaded = true;
      return const [];
    }
    if (method == 'search') {
      searchCalls++;
      if (!loaded || failNextSearchAsUnloaded) {
        failNextSearchAsUnloaded = false;
        throw RuntimeExecutionException(
          "IllegalStateException: Manga source '${arguments['sourceId']}' is not loaded",
        );
      }
      return {
        'list': [
          {'title': 'One Piece', 'url': '/one-piece'},
        ],
        'hasNextPage': false,
      };
    }
    return null;
  }

  @override
  Stream<dynamic> invokeStream(
    String method,
    Map<String, dynamic> arguments, {
    CancellationToken? cancellationToken,
  }) =>
      const Stream.empty();
}

class _ScriptedJvmProvider extends RuntimeProvider {
  final _ScriptedJvmTransport _transport;
  final _ctrl = StreamController<RuntimeStatus>.broadcast();

  _ScriptedJvmProvider(this._transport);

  @override
  String get id => 'jvm';

  @override
  String get displayName => 'Scripted JVM';

  @override
  Set<HostPlatform> get supportedPlatforms => HostPlatform.values.toSet();

  @override
  RuntimeStatus get status => const RuntimeStatus(
        runtimeId: 'jvm',
        state: RuntimeState.ready,
      );

  @override
  Stream<RuntimeStatus> get statusStream => _ctrl.stream;

  @override
  Future<bool> isAvailable() async => true;

  @override
  Future<void> provision({
    bool force = false,
    void Function(RuntimeProvisionProgress progress)? onProgress,
  }) async {}

  @override
  Future<RuntimeTransport> initializeRuntime() async => _transport;

  @override
  RuntimeTransport? get transport => _transport;

  @override
  Future<void> dispose() async => _ctrl.close();
}

void main() {
  test('AniyomiSession auto-loads extensions once before first search and recovers from not-loaded', () async {
    final tempDir = await Directory.systemTemp.createTemp('shonenx_reload_test_');
    final transport = _ScriptedJvmTransport();
    final framework = await ExtensionFramework.initialize(
      config: FrameworkConfig(
        storageDirectory: tempDir,
        storage: MemoryExtensionStorage(),
        registerDefaultRuntimes: false,
        runtimes: [_ScriptedJvmProvider(transport)],
        engines: [AniyomiEngine()],
      ),
    );

    try {
      const s1 = ExtensionSource(
        id: '8314925449740051373',
        engineId: 'aniyomi',
        name: 'Hentai2Read',
        mediaType: MediaType.manga,
        isInstalled: true,
      );
      const s2 = ExtensionSource(
        id: '4326152278746463981',
        engineId: 'aniyomi',
        name: 'Pururin',
        mediaType: MediaType.manga,
        isInstalled: true,
      );

      final session1 = framework.openSession(s1);
      final session2 = framework.openSession(s2);

      // Concurrent searches on a fresh transport should coalesce into one loadExtensions call.
      final results = await Future.wait([
        session1.search('One', 1),
        session2.search('One', 1),
      ]);

      expect(transport.loadCalls, 1);
      expect(transport.searchCalls, 2);
      expect(results[0].items.single.title, 'One Piece');
      expect(results[1].items.single.title, 'One Piece');

      // If the JVM later reports "is not loaded", the session reloads and retries once.
      transport.failNextSearchAsUnloaded = true;
      final recovered = await session1.search('One', 1);
      expect(transport.loadCalls, 2);
      expect(recovered.items.single.title, 'One Piece');
    } finally {
      await framework.dispose();
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    }
  });
}

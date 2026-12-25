import 'dart:io';

import 'package:shonenx_extension_runtime/shonenx_extension_runtime.dart';

/// Minimal example showing how a host app initializes the runtime,
/// registers a Stremio addon or Nuvio repository, inspects capabilities,
/// resolves streams/subtitles directly by ID, and disposes cleanly.
Future<void> main(List<String> args) async {
  final dir = await Directory.systemTemp.createTemp('shonenx_runtime_example_');
  final framework = await ExtensionFramework.initialize(
    config: FrameworkConfig(
      storageDirectory: dir,
      disabledEngineIds: const {'aniyomi', 'kotatsu', 'cloudstream', 'sora'},
    ),
  );

  try {
    if (args.length >= 2) {
      final engineId = args[0]; // 'stremio' or 'nuvio'
      final repoUrl = args[1];
      await framework.engines.require(engineId).addRepository(repoUrl);
    }

    final installed = await framework.fetchInstalled(includeDisabled: false);
    stdout.writeln('Installed sources: ${installed.length}');
    for (final source in installed) {
      final caps = source.capabilities;
      stdout.writeln(
        '- ${source.name} (${source.engineId}) '
        'streamOnly=${caps.isStreamOnly} '
        'catalog=${caps.catalog} search=${caps.search} '
        'streams=${caps.streams} subtitles=${caps.subtitles}',
      );
    }

    if (args.length >= 3) {
      final imdbId = args[2]; // e.g. tt0133093
      final identity = MediaIdentity(type: 'movie', imdbId: imdbId);

      await for (final batch in framework.resolveStreamsProgressive(identity)) {
        if (batch.hasError) {
          stdout.writeln('[${batch.source.name}] error: ${batch.error}');
        } else {
          stdout.writeln(
            '[${batch.source.name}] ${batch.streams.length} stream(s)',
          );
        }
      }

      final subs = await framework.resolveSubtitles(identity);
      stdout.writeln('Total deduplicated subtitle tracks: ${subs.length}');
    } else {
      stdout.writeln(
        'Usage: dart run example/main.dart <stremio|nuvio> <manifest-url> [imdb-id]',
      );
    }
  } finally {
    await framework.dispose();
    if (await dir.exists()) await dir.delete(recursive: true);
  }
}

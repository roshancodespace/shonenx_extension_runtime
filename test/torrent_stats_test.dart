import 'package:flutter_test/flutter_test.dart';
import 'package:shonenx_extension_runtime/shonenx_extension_runtime.dart';

void main() {
  test('TorrServer stats preserve missing data and actual zero peers', () {
    final stats = TorrentStats.fromJson({
      'active_peers': 0,
      'connected_seeders': 3,
      'download_speed': 1024.5,
      'preloaded_bytes': 100,
      'preload_size': 400,
    });
    expect(stats.peers, 0);
    expect(stats.seeders, 3);
    expect(stats.downloadBytesPerSecond, 1024.5);
    expect(stats.preloadProgress, .25);
    final unknown = TorrentStats.fromJson({});
    expect(unknown.peers, isNull);
    expect(unknown.preloadProgress, isNull);
  });

  test('preload progress is bounded and has no fabricated percentage', () {
    expect(
      const TorrentStats(preloadSize: 0, preloadedBytes: 0).preloadProgress,
      isNull,
    );
    expect(
      const TorrentStats(preloadSize: 10, preloadedBytes: 20).preloadProgress,
      1,
    );
  });
}

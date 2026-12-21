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

  test('extended statistics use actual values and tolerate absent fields', () {
    final stats = TorrentStats.fromJson({
      'stat_string': 'Working',
      'total_peers': 30,
      'pending_peers': 4,
      'half_open_peers': 2,
      'upload_speed': 512,
      'loaded_size': 1024,
      'torrent_size': 4096,
      'file_stats': [{'id': 1}, {'id': 2}],
      'active_peers': 'invalid',
      'connected_seeders': -1,
    });
    expect(stats.status, 'Working');
    expect(stats.totalPeers, 30);
    expect(stats.pendingPeers, 4);
    expect(stats.halfOpenPeers, 2);
    expect(stats.uploadBytesPerSecond, 512);
    expect(stats.loadedBytes, 1024);
    expect(stats.torrentBytes, 4096);
    expect(stats.fileCount, 2);
    expect(stats.peers, isNull);
    expect(stats.seeders, isNull);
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

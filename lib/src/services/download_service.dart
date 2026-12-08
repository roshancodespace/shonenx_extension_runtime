import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

/// Downloads files atomically with optional progress callbacks and SHA-256 verification.
class DownloadService {
  final http.Client _client;

  const DownloadService(this._client);

  /// Downloads [url] to [destinationPath] via a `.tmp` file.
  ///
  /// If [expectedSha256] is provided, verifies the lowercase hex SHA-256 digest
  /// before moving the file into place and throws [HttpException] on mismatch.
  Future<File> downloadFile(
    String url,
    String destinationPath, {
    String? expectedSha256,
    void Function(int received, int? total)? onProgress,
  }) async {
    final request = http.Request('GET', Uri.parse(url));
    final response = await _client.send(request);
    if (response.statusCode != 200) {
      await response.stream.drain<void>();
      throw HttpException(
        'Download failed with status ${response.statusCode}',
        uri: Uri.parse(url),
      );
    }

    final dest = File(destinationPath);
    await dest.parent.create(recursive: true);

    final tmp = File('$destinationPath.tmp');
    final sink = tmp.openWrite();
    final total = response.contentLength;
    var received = 0;

    try {
      await for (final chunk in response.stream) {
        sink.add(chunk);
        received += chunk.length;
        onProgress?.call(received, total);
      }
      await sink.flush();
    } finally {
      await sink.close();
    }

    if (expectedSha256 != null && expectedSha256.isNotEmpty) {
      final actual = await sha256Hex(tmp);
      if (actual.toLowerCase() != expectedSha256.toLowerCase()) {
        if (await tmp.exists()) await tmp.delete();
        throw HttpException(
          'SHA-256 mismatch for $url: expected $expectedSha256, got $actual',
          uri: Uri.parse(url),
        );
      }
    }

    try {
      if (await dest.exists()) await dest.delete();
      return await tmp.rename(destinationPath);
    } on FileSystemException {
      final copied = await tmp.copy(destinationPath);
      if (await tmp.exists()) await tmp.delete();
      return copied;
    }
  }

  /// Computes the lowercase hex SHA-256 digest of [file].
  static Future<String> sha256Hex(File file) async {
    final digest = await sha256.bind(file.openRead()).first;
    return digest.toString();
  }
}

import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart' as crypto;

/// Pure-Dart crypto primitives bridged into isolated QuickJS plugins using
/// existing `package:crypto` (no additional native dependencies).
class JsCryptoBridge {
  final Random _random = Random.secure();

  crypto.Hash _hash(String algorithm) {
    final normalized = algorithm.toUpperCase().replaceAll('-', '');
    return switch (normalized) {
      'MD5' => crypto.md5,
      'SHA1' => crypto.sha1,
      'SHA224' => crypto.sha224,
      'SHA256' => crypto.sha256,
      'SHA384' => crypto.sha384,
      'SHA512' => crypto.sha512,
      _ => throw UnsupportedError('Unsupported digest algorithm: $algorithm'),
    };
  }

  String digestHex(String algorithm, List<int> bytes) =>
      _hash(algorithm).convert(bytes).toString();

  String hmacHex(String algorithm, List<int> key, List<int> bytes) =>
      crypto.Hmac(_hash(algorithm), key).convert(bytes).toString();

  String randomBytesHex(int length) {
    final clamped = length.clamp(0, 65536);
    final bytes = List<int>.generate(clamped, (_) => _random.nextInt(256));
    return bytesToHex(bytes);
  }

  List<int> hexToBytes(String hex) {
    final clean = hex.replaceAll(RegExp(r'\s+'), '');
    if (clean.length.isOdd) {
      throw const FormatException('Invalid hex length');
    }
    return [
      for (var i = 0; i < clean.length; i += 2)
        int.parse(clean.substring(i, i + 2), radix: 16),
    ];
  }

  String bytesToHex(List<int> bytes) {
    final sb = StringBuffer();
    for (final b in bytes) {
      sb.write((b & 0xff).toRadixString(16).padLeft(2, '0'));
    }
    return sb.toString();
  }

  dynamic handle(dynamic raw) {
    final args = raw is String ? jsonDecode(raw) : raw;
    if (args is! List || args.isEmpty) {
      throw const FormatException('Invalid crypto bridge message');
    }
    switch (args[0]) {
      case 'randomHex':
        return randomBytesHex((args[1] as num?)?.toInt() ?? 0);
      case 'digestHex':
        return digestHex(args[1].toString(), hexToBytes(args[2].toString()));
      case 'hmacHex':
        return hmacHex(
          args[1].toString(),
          hexToBytes(args[2].toString()),
          hexToBytes(args[3].toString()),
        );
      case 'digestStringHex':
        return digestHex(args[1].toString(), utf8.encode(args[2].toString()));
      case 'hmacStringHex':
        return hmacHex(
          args[1].toString(),
          utf8.encode(args[2].toString()),
          utf8.encode(args[3].toString()),
        );
      default:
        throw ArgumentError('Unknown crypto operation: ${args[0]}');
    }
  }
}

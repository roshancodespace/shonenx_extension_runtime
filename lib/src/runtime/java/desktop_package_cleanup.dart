import 'dart:io';

import 'package:path/path.dart' as p;

import '../../models/media_type.dart';

/// Deletes redundant source packages (e.g. `.apk` or `.cs3`) on desktop once
/// their converted `.jar` artifact exists, is non-empty, and is up to date.
Future<int> cleanupConvertedDesktopPackages(
  Directory? dir, {
  required String sourceExtension,
  HostPlatform? platformOverride,
}) async {
  final platform = platformOverride ?? HostPlatform.current;
  if (!platform.isDesktop || dir == null || !await dir.exists()) {
    return 0;
  }

  final suffix = '.${sourceExtension.toLowerCase()}';
  var deleted = 0;

  await for (final entity in dir.list(followLinks: false)) {
    if (entity is! File) continue;
    if (!entity.path.toLowerCase().endsWith(suffix)) continue;

    final jarPath = '${p.withoutExtension(entity.path)}.jar';
    final jarFile = File(jarPath);
    if (!await jarFile.exists()) continue;

    try {
      final jarStat = await jarFile.stat();
      final srcStat = await entity.stat();
      if (jarStat.size > 0 && !jarStat.modified.isBefore(srcStat.modified)) {
        await entity.delete();
        deleted++;
      }
    } on FileSystemException {
      // Best-effort cleanup; skip locked or vanished files.
    }
  }

  return deleted;
}

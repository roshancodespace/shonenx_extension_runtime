import 'dart:io';

void main(List<String> args) async {
  var bumpType = 'patch';
  var dryRun = false;
  var push = true;

  for (final arg in args) {
    if (arg == '--dry-run' || arg == '-n') {
      dryRun = true;
    } else if (arg == '--no-push') {
      push = false;
    } else if (arg == '--help' || arg == '-h') {
      stdout.writeln(
        'Usage: dart bump.dart [patch|minor|major|X.Y.Z] [--dry-run] [--no-push]',
      );
      exit(0);
    } else {
      bumpType = arg;
    }
  }

  final root = File(Platform.script.toFilePath()).parent;
  final pubspecFile = File('${root.path}/pubspec.yaml');
  if (!pubspecFile.existsSync()) {
    stderr.writeln('Error: pubspec.yaml not found in ${root.path}');
    exit(1);
  }

  final pubspecContent = pubspecFile.readAsStringSync();
  final versionMatch = RegExp(
    r'^version:\s*(\d+)\.(\d+)\.(\d+)(?:\+\d+)?\s*$',
    multiLine: true,
  ).firstMatch(pubspecContent);
  if (versionMatch == null) {
    stderr.writeln('Error: Could not parse version from pubspec.yaml');
    exit(1);
  }

  final currentMajor = int.parse(versionMatch.group(1)!);
  final currentMinor = int.parse(versionMatch.group(2)!);
  final currentPatch = int.parse(versionMatch.group(3)!);

  final nextVersion = switch (bumpType) {
    'major' => '${currentMajor + 1}.0.0',
    'minor' => '$currentMajor.${currentMinor + 1}.0',
    'patch' => '$currentMajor.$currentMinor.${currentPatch + 1}',
    _ => _validateExplicitVersion(bumpType),
  };

  final tag = 'v$nextVersion';

  final tagCheck = await Process.run(
    'git',
    ['rev-parse', '-q', '--verify', 'refs/tags/$tag'],
    workingDirectory: root.path,
  );
  if (tagCheck.exitCode == 0) {
    stderr.writeln('Error: Tag $tag already exists');
    exit(1);
  }

  final targets = <(String, RegExp, String)>[
    (
      'pubspec.yaml',
      RegExp(r'^version:\s*.*$', multiLine: true),
      'version: $nextVersion',
    ),
    (
      'ios/shonenx_extension_runtime.podspec',
      RegExp(r"^(\s*s\.version\s*=\s*)['\x22][^'\x22]+['\x22]", multiLine: true),
      "\$1'$nextVersion'",
    ),
    (
      'android/build.gradle',
      RegExp(r"^version\s+['\x22][^'\x22]+['\x22]", multiLine: true),
      "version '$nextVersion'",
    ),
  ];

  final updatedFiles = <String>[];

  for (final (relativePath, pattern, replacement) in targets) {
    final file = File('${root.path}/$relativePath');
    if (!file.existsSync()) continue;
    final original = file.readAsStringSync();
    final updated = original.replaceFirstMapped(pattern, (m) {
      if (replacement.contains(r'$1') && m.groupCount >= 1) {
        return replacement.replaceFirst(r'$1', m.group(1)!);
      }
      return replacement;
    });
    if (updated != original) {
      updatedFiles.add(relativePath);
      if (!dryRun) {
        file.writeAsStringSync(updated);
      }
    }
  }

  if (updatedFiles.isEmpty) {
    stderr.writeln('Error: No version files were updated');
    exit(1);
  }

  stdout.writeln(
    '${dryRun ? '[dry-run] ' : ''}Bumping $currentMajor.$currentMinor.$currentPatch -> $nextVersion',
  );
  for (final path in updatedFiles) {
    stdout.writeln('  updated: $path');
  }

  if (dryRun) {
    stdout.writeln('[dry-run] git add -- ${updatedFiles.join(' ')}');
    stdout.writeln('[dry-run] git commit -m "chore(release): $tag" -- ${updatedFiles.join(' ')}');
    stdout.writeln('[dry-run] git tag $tag');
    if (push) {
      stdout.writeln('[dry-run] git push && git push origin $tag');
    }
    return;
  }

  await _runGit(root.path, ['add', '--', ...updatedFiles]);
  await _runGit(root.path, [
    'commit',
    '-m',
    'chore(release): $tag',
    '--',
    ...updatedFiles,
  ]);
  await _runGit(root.path, ['tag', tag]);

  if (push) {
    await _runGit(root.path, ['push']);
    await _runGit(root.path, ['push', 'origin', tag]);
  }

  stdout.writeln('Released $tag');
}

String _validateExplicitVersion(String value) {
  final valid = RegExp(r'^\d+\.\d+\.\d+$').hasMatch(value);
  if (!valid) {
    stderr.writeln(
      'Error: Invalid bump argument "$value". Use patch, minor, major, or X.Y.Z',
    );
    exit(1);
  }
  return value;
}

Future<void> _runGit(String workingDir, List<String> args) async {
  final result = await Process.run('git', args, workingDirectory: workingDir);
  if (result.stdout.toString().trim().isNotEmpty) {
    stdout.write(result.stdout);
  }
  if (result.stderr.toString().trim().isNotEmpty) {
    stderr.write(result.stderr);
  }
  if (result.exitCode != 0) {
    stderr.writeln('Error: git ${args.join(' ')} failed (${result.exitCode})');
    exit(result.exitCode);
  }
}

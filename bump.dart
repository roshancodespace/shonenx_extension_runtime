import 'dart:io';

const _releaseTypes = <String, String>{
  'patch': 'Bug fix (patch)',
  'minor': 'New features (minor)',
  'major': 'Breaking change (major)',
};

void main(List<String> args) async {
  var bumpArg = '';
  var dryRun = false;
  var push = true;
  var assumeYes = false;
  var showHelp = false;

  for (final arg in args) {
    if (arg == '--dry-run' || arg == '-n') {
      dryRun = true;
    } else if (arg == '--no-push') {
      push = false;
    } else if (arg == '--yes' || arg == '-y') {
      assumeYes = true;
    } else if (arg == '--help' || arg == '-h') {
      showHelp = true;
    } else if (arg.startsWith('-')) {
      stderr.writeln('Error: Unknown option "$arg".');
      _printUsage();
      exit(2);
    } else if (bumpArg.isNotEmpty) {
      stderr.writeln('Error: Only one release type or version may be given.');
      _printUsage();
      exit(2);
    } else {
      bumpArg = arg;
    }
  }

  if (showHelp) {
    _printUsage();
    exit(0);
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
  final currentVersion = '$currentMajor.$currentMinor.$currentPatch';

  final String releaseType;
  if (bumpArg.isEmpty) {
    if (!stdin.hasTerminal) {
      stderr.writeln(
        'Error: No release type provided. Pass patch, minor, major, or an explicit X.Y.Z version.',
      );
      _printUsage();
      exit(2);
    }
    releaseType = _promptForReleaseType(
      currentMajor,
      currentMinor,
      currentPatch,
    );
  } else {
    releaseType = _normalizeReleaseType(bumpArg);
  }

  final nextVersion = _nextVersionFor(
    releaseType,
    currentMajor,
    currentMinor,
    currentPatch,
  );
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
      RegExp(r"^(\s*s\.version\s*=\s*)['\x22][^'\x22]+['\x22]",
          multiLine: true),
      "\$1'$nextVersion'",
    ),
    (
      'android/build.gradle',
      RegExp(r"^version\s+['\x22][^'\x22]+['\x22]", multiLine: true),
      "version '$nextVersion'",
    ),
  ];

  final plannedUpdates = <(String, String)>[];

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
      plannedUpdates.add((relativePath, updated));
    }
  }

  if (plannedUpdates.isEmpty) {
    stderr.writeln('Error: No version files were updated');
    exit(1);
  }

  stdout.writeln();
  stdout.writeln('Release summary');
  stdout.writeln('  Current : $currentVersion');
  stdout.writeln(
    '  Next    : $nextVersion (${_describeReleaseType(releaseType)})',
  );
  stdout.writeln('  Tag     : $tag');
  stdout.writeln('  Files   :');
  for (final (relativePath, _) in plannedUpdates) {
    stdout.writeln('    - $relativePath');
  }
  stdout.writeln(
    '  Git     : commit, tag $tag${push ? ', push branch and tag' : ' (no push)'}',
  );
  stdout.writeln();

  if (dryRun) {
    stdout.writeln('[dry-run] No files were changed.');
    stdout.writeln(
      '[dry-run] git add -- ${plannedUpdates.map((e) => e.$1).join(' ')}',
    );
    stdout.writeln('[dry-run] git commit -m "chore(release): $tag"');
    stdout.writeln('[dry-run] git tag $tag');
    if (push) {
      stdout.writeln('[dry-run] git push');
      stdout.writeln('[dry-run] git push origin $tag');
    }
    return;
  }

  if (!assumeYes) {
    if (!stdin.hasTerminal) {
      stderr.writeln(
        'Error: Refusing to release without confirmation in a non-interactive terminal. Pass --yes to proceed.',
      );
      exit(2);
    }
    if (!_confirm('Proceed with this release? [y/N]: ')) {
      stdout.writeln('Aborted. No files were changed.');
      return;
    }
  }

  for (final (relativePath, updated) in plannedUpdates) {
    File('${root.path}/$relativePath').writeAsStringSync(updated);
    stdout.writeln('  updated: $relativePath');
  }

  final updatedPaths = plannedUpdates.map((e) => e.$1).toList();

  await _runGit(root.path, ['add', '--', ...updatedPaths]);
  await _runGit(root.path, [
    'commit',
    '-m',
    'chore(release): $tag',
    '--',
    ...updatedPaths,
  ]);
  await _runGit(root.path, ['tag', tag]);

  if (push) {
    await _runGit(root.path, ['push']);
    await _runGit(root.path, ['push', 'origin', tag]);
  }

  stdout.writeln('Released $tag');
}

String _promptForReleaseType(int major, int minor, int patch) {
  stdout.writeln('Current version: $major.$minor.$patch');
  stdout.writeln();
  stdout.writeln('What kind of release is this?');
  for (final entry in _releaseTypes.entries) {
    final next = _nextVersionFor(entry.key, major, minor, patch);
    stdout.writeln(
      '  ${entry.key.padRight(6)}  ${entry.value.padRight(26)} -> $next',
    );
  }

  while (true) {
    final input =
        _readLine('Choose [patch/minor/major]: ')?.trim().toLowerCase();
    if (input == null || input.isEmpty) {
      stderr.writeln('Error: No choice provided.');
      exit(2);
    }
    if (input == '1' || input == 'patch' || input == 'fix') {
      return 'patch';
    }
    if (input == '2' || input == 'minor' || input == 'feature') {
      return 'minor';
    }
    if (input == '3' || input == 'major' || input == 'breaking') {
      return 'major';
    }
    stderr.writeln('Please choose patch, minor, or major.');
  }
}

String _normalizeReleaseType(String value) {
  final normalized = value.trim().toLowerCase().replaceFirst(
        RegExp(r'^v'),
        '',
      );
  if (_releaseTypes.containsKey(normalized)) {
    return normalized;
  }
  if (RegExp(r'^\d+\.\d+\.\d+$').hasMatch(normalized)) {
    return normalized;
  }
  stderr.writeln(
    'Error: Invalid release type "$value". Use patch, minor, major, or X.Y.Z.',
  );
  exit(2);
}

String _nextVersionFor(String releaseType, int major, int minor, int patch) {
  return switch (releaseType) {
    'major' => '${major + 1}.0.0',
    'minor' => '$major.${minor + 1}.0',
    'patch' => '$major.$minor.${patch + 1}',
    _ => releaseType,
  };
}

String _describeReleaseType(String releaseType) {
  return switch (releaseType) {
    'patch' => 'bug fix',
    'minor' => 'new features',
    'major' => 'breaking change',
    _ => 'explicit version',
  };
}

String? _readLine(String prompt) {
  stdout.write(prompt);
  return stdin.readLineSync();
}

bool _confirm(String prompt) {
  final input = _readLine(prompt)?.trim().toLowerCase();
  return input == 'y' || input == 'yes';
}

void _printUsage() {
  stdout.writeln(
    'Usage: dart bump.dart [patch|minor|major|X.Y.Z] [options]',
  );
  stdout.writeln();
  stdout.writeln(
    'If no release type is given, an interactive prompt is shown.',
  );
  stdout.writeln();
  stdout.writeln('Options:');
  stdout.writeln(
      '  -n, --dry-run   Show what would happen without changing files or git');
  stdout.writeln(
      '  -y, --yes       Skip the confirmation prompt (for non-interactive use)');
  stdout.writeln('      --no-push   Commit and tag locally, but do not push');
  stdout.writeln('  -h, --help      Show this help');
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

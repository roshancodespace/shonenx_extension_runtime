# Repos, Discovery & Installation

## Managing Repositories

Each engine manages its own list of extension repositories:

```dart
final mihon = framework.engines.require('mihon');

// Add a repo (optionally with a display name)
await mihon.addRepository(
  'https://example.com/repo/index.min.json',
  name: 'Example Repo',
);

// List configured repos
final repos = await mihon.getRepositories();

// Remove a repo
await mihon.removeRepository('https://example.com/repo/index.min.json');
```

## Fetching Available & Installed Extensions

```dart
// Fetch available extensions across all engines (or filter by engineId / mediaType)
final available = await framework.fetchAvailable(
  engineId: 'mihon',
  mediaType: MediaType.manga,
  forceRefresh: true, // bypasses in-memory repo cache
);

// Fetch all installed source variants (each carries `isEnabled` and `packageKey`)
final installed = await framework.fetchInstalled();

// Or fetch only enabled variants for pickers / discovery / search
final activeOnly = await framework.fetchInstalled(includeDisabled: false);
```

## Multi-Language / Multi-Source Packages & Toggling

Many Mihon, Aniyomi, Kotatsu, and CloudStream extensions expose multiple source variants (such as per-language sources including `'all'`) from a single installed package:

```dart
// Group installed sources by package (`ExtensionSource.packageKey`)
final packages = await framework.fetchInstalledPackages();

for (final pkg in packages) {
  print('${pkg.name}: ${pkg.enabledCount}/${pkg.sources.length} enabled');
  for (final variant in pkg.sources) {
    print('  - ${variant.displayLang} (enabled=${variant.isEnabled})');
  }
}

// Disable or re-enable a single language/source variant (persisted in framework.storage)
final enVariant = packages.first.sources.firstWhere((s) => s.lang == 'en');
await framework.setSourceEnabled(enVariant, false);

// Toggle all variants of a package together
await framework.setPackageEnabled(packages.first.sources, true);
```

## Installing, Updating & Uninstalling

```dart
// Install an extension with optional download progress
await framework.install(
  available.first,
  onProgress: (p) => print('Install: ${(p * 100).toStringAsFixed(0)}%'),
);

// Update any installed extension where `source.hasUpdate` is true
for (final ext in installed.where((s) => s.hasUpdate)) {
  await framework.engines.require(ext.engineId).update(ext);
}

// Uninstall
await framework.uninstall(installed.first);
```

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

## Source Groups & Packages

Use source groups for discovery, search, and source pickers:

```dart
final groups = await framework.fetchInstalledSourceGroups(
  mediaType: MediaType.video,
  includeDisabled: false,
);

for (final group in groups) {
  print('${group.name}: ${group.languages.join(', ')}');
  final source = group.primarySource;
}
```

For cached or filtered sources, call `ExtensionSource.groupBySource(sources)`.
Use `fetchAvailableSourceGroups()` for the available catalog.

CloudStream providers sharing an archive remain separate. Aniyomi/Mihon sources with the same provider name and package group together. Engines can supply a stable `metadata['sourceGroupId']` to explicitly group variants within an engine and media type.

For installation and removal, use packages instead:

```dart
final packages = await framework.fetchInstalledPackages();
final installedGroups = await framework.fetchInstalledSourceGroups();

await framework.setSourceGroupEnabled(installedGroups.first, false);
await framework.setSourceEnabled(installedGroups.first.primarySource, true);
await framework.setPackageEnabled(packages.first.sources, true);
```

Source IDs, package keys, and archive metadata are unchanged.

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

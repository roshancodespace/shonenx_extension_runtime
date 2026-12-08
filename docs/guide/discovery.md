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

// Fetch installed extensions (includes `hasUpdate` when a newer version is in a repo)
final installed = await framework.fetchInstalled();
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

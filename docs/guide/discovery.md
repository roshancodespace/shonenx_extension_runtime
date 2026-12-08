# Extension Discovery & Installation

```dart
// 1. Add a repository for a specific engine
final mihon = framework.engines.require('mihon');
await mihon.addRepository('https://example.com/repo/index.min.json');

// 2. Fetch available extensions
final available = await framework.fetchAvailable(
  engineId: 'mihon',
  forceRefresh: true,
);

// 3. Install an extension
await framework.install(
  available.first,
  onProgress: (p) => print('Install: ${(p * 100).toStringAsFixed(0)}%'),
);

// 4. List installed extensions
final installed = await framework.fetchInstalled(engineId: 'mihon');

// 5. Uninstall
await framework.uninstall(installed.first);
```

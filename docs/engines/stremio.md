# Stremio Addons

`StremioEngine` implements the official Stremio addon HTTP protocol in pure Dart with no implicit fallback to Cinemeta or other third-party metadata addons.

## Installing an addon

Pass an `https://` addon manifest URL or a `stremio://` install URL:

```dart
final repo = await framework.engines
    .require('stremio')
    .addRepository('stremio://example.org/manifest.json');
```

## Capabilities

Every installed addon exposes `source.capabilities` (`SourceCapabilities`), derived directly from its manifest:

- `catalog` / `search` — browsable or searchable catalogs (`getCatalogs()`, `getCatalog()`).
- `metadata` — item metadata and episodes (`getDetail()`).
- `streams` / `directById` — stream resolution directly from a `MediaIdentity` (`getStreamsForIdentity()`).
- `subtitles` — external subtitles with optional video hash/size/filename hints (`getSubtitles()`).
- `addonCatalog` — repository discovery (`getAddonCatalogs()`).
- `playerEvents` / `libraryEvents` — activity reporting gated by explicit per-addon consent.
- `configurable` / `configurationRequired` — configure URL via `engine.configurationUrl(source)`.

Resource routing validates both declared media types and `idPrefixes` (matching `stremio-core` rules).

## Direct stream & subtitle resolution

```dart
const identity = MediaIdentity(
  type: 'movie',
  imdbId: 'tt0133093',
  tmdbId: '603',
);

await for (final batch in framework.resolveStreamsProgressive(identity)) {
  if (batch.hasError) continue;
  print('${batch.source.name}: ${batch.streams.length} stream(s)');
}

final subtitles = await framework.resolveSubtitles(identity);
```

## Pinned catalogs

Store a `CatalogRef` (`sourceId|type|catalogId`) and fetch pages directly:

```dart
final ref = CatalogRef(sourceId: source.id, type: 'movie', catalogId: 'top');
final page = await framework.fetchCatalogRef(ref, page: 1);
```

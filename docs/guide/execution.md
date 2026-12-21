# Executing Extensions

Open an `ExtensionSession` for any installed `ExtensionSource` to run searches, fetch metadata, and extract streams or manga pages.

## Search, Popular & Latest

```dart
final session = framework.openSession(source);
try {
  final searchPage = await session.search('One Piece', 1);
  final popularPage = await session.getPopular(1);
  final latestPage = await session.getLatest(1);

  for (final item in searchPage.items) {
    print('${item.title} (${item.url})');
  }
  print('Has next page: ${searchPage.hasNextPage}');
} finally {
  await session.dispose();
}
```

## Details, Episodes / Chapters & Media

```dart
final session = framework.openSession(source);
try {
  final detail = await session.getDetail(item);

  if (source.mediaType == MediaType.novel) {
    final text = await session.getChapterText(detail.episodes.first);
    // Render text or sanitized HTML in your novel reader.
    print(text);
  } else if (source.mediaType == MediaType.manga) {
    // Manga chapters -> page images
    final pages = await session.getPageList(detail.episodes.first);
    for (final page in pages) {
      print('Page ${page.index}: ${page.imageUrl}');
    }
  } else {
    // Anime / Video episodes -> video streams & subtitles
    final videos = await session.getVideoList(detail.episodes.first);
    for (final stream in videos) {
      print('${stream.quality}: ${stream.url}');
      print('Headers: ${stream.headers}');
      print('Subtitles: ${stream.subtitles.length}');
    }
  }
} finally {
  await session.dispose();
}
```

## Cooperative Cancellation & Error Handling

Pass a `CancellationToken` to abort in-flight requests cleanly (for example, when the user navigates away or types a new search query):

```dart
final cancelToken = CancellationToken();
final session = framework.openSession(source);

try {
  final page = await session.search(
    'Naruto',
    1,
    cancellationToken: cancelToken,
  );
} on ExtensionCancelledException {
  // Cancelled via cancelToken.cancel()
} on RuntimeUnavailableException catch (e) {
  // JVM runtime not provisioned or initialized yet
  print('Runtime unavailable: ${e.message}');
} on UnsupportedPlatformException catch (e) {
  // e.g. JVM runtime on iOS
  print('Unsupported platform: ${e.message}');
} on ExtensionException catch (e) {
  // Any other extension or network failure
  print('Extension error: ${e.message}');
} finally {
  await session.dispose();
}
```

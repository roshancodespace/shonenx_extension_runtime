# Extension Execution

Open an `ExtensionSession` for any installed `ExtensionSource`:

```dart
final session = framework.openSession(source);
final cancelToken = CancellationToken();

try {
  final page = await session.search('One Piece', 1, cancellationToken: cancelToken);
  final detail = await session.getDetail(page.items.first, cancellationToken: cancelToken);

  if (source.mediaType == MediaType.manga) {
    final pages = await session.getPageList(detail.episodes.first);
  } else {
    final videos = await session.getVideoList(detail.episodes.first);
  }
} on ExtensionCancelledException {
  // Operation was cancelled cleanly
} on ExtensionException catch (e) {
  print('Extension error: ${e.message}');
} finally {
  await session.dispose();
}
```

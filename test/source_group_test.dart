import 'package:flutter_test/flutter_test.dart';
import 'package:shonenx_extension_runtime/shonenx_extension_runtime.dart';

ExtensionSource source(
  String id,
  String name, {
  String engineId = 'cloudstream',
  MediaType mediaType = MediaType.video,
  String lang = 'hi',
  Map<String, dynamic> metadata = const {},
  bool enabled = true,
}) =>
    ExtensionSource(
      id: id,
      engineId: engineId,
      name: name,
      mediaType: mediaType,
      lang: lang,
      metadata: metadata,
      isEnabled: enabled,
    );

void main() {
  test('CloudStream providers sharing an archive stay separate', () {
    const archive = {'jarName': 'VegaMovies'};
    final sources = [
      source('moviebox', 'MovieBox', metadata: {'jarName': 'MovieBox'}),
      source('vega', 'VegaMovies', metadata: archive),
      source('rog', 'Rogmovies', metadata: archive, enabled: false),
      source('goku', 'GokuHD', metadata: archive),
    ];

    final packages = ExtensionSource.groupByPackage(sources);
    expect(packages, hasLength(2));
    expect(packages.last.sources, hasLength(3));

    final groups = ExtensionSource.groupBySource(sources);
    expect(groups.map((group) => group.name), [
      'MovieBox',
      'VegaMovies',
      'Rogmovies',
      'GokuHD',
    ]);
    expect(groups.every((group) => !group.isMultiLanguage), isTrue);
    expect(groups.every((group) => group.languages.single == 'hi'), isTrue);
    expect(groups[2].enabledCount, 0);
    expect(groups[2].enabledSources, isEmpty);
    expect(groups[1].primarySource.packageKey, groups[3].primarySource.packageKey);
  });

  test('Aniyomi variants group by provider and package', () {
    const pkg = {'pkgName': 'extension.pack'};
    final sources = [
      source('fr', 'Provider', engineId: 'aniyomi', lang: 'fr', metadata: pkg),
      source('en', 'Provider', engineId: 'aniyomi', lang: 'en', metadata: pkg),
      source('all', 'Provider', engineId: 'aniyomi', lang: 'all', metadata: pkg),
      source('other', 'Other', engineId: 'aniyomi', metadata: pkg),
      source('different', 'Provider', engineId: 'aniyomi',
          metadata: {'pkgName': 'extension.other'}),
    ];

    final groups = ExtensionSource.groupBySource(sources);
    expect(groups, hasLength(3));
    expect(groups.first.languages, ['all', 'en', 'fr']);
    expect(groups.first.isMultiLanguage, isTrue);
    expect(groups.first.primarySource.id, 'all');
    expect(groups.first.enabledCount, 3);
    expect(() => groups.first.sources.clear(), throwsUnsupportedError);
    expect(sources.first.id, 'fr');
  });

  test('Explicit provider groups are scoped to engine and media type', () {
    const metadata = {'sourceGroupId': 'provider'};
    final sources = [
      source('a', 'A', lang: 'en', metadata: metadata),
      source('b', 'B', lang: 'EN', metadata: metadata),
      source('c', 'C', engineId: 'sora', metadata: metadata),
      source('d', 'D', mediaType: MediaType.anime, metadata: metadata),
    ];

    final groups = ExtensionSource.groupBySource(sources);
    expect(groups, hasLength(3));
    expect(groups.first.isMultiSource, isTrue);
    expect(groups.first.isMultiLanguage, isFalse);
    expect(groups.first.languages, ['en']);
    expect(groups.first.key, sources.first.sourceGroupKey);
    expect(ExtensionSource.fromJson(sources.first.toJson()).sourceGroupKey,
        sources.first.sourceGroupKey);
  });

  test('Unrelated sources with matching names are not merged', () {
    final sources = [source('a', 'Same'), source('b', 'Same')];
    expect(ExtensionSource.groupBySource(sources), hasLength(2));
    expect(ExtensionSource.groupBySource([]), isEmpty);
  });
}

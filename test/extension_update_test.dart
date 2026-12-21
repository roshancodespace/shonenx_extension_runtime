import 'package:flutter_test/flutter_test.dart';
import 'package:shonenx_extension_runtime/shonenx_extension_runtime.dart';

class _Engine extends ExtensionEngine {
  final List<ExtensionSource> catalog;
  final installed = <ExtensionSource>[];

  _Engine(this.catalog);

  @override
  String get id => 'aniyomi';

  @override
  Future<List<ExtensionSource>> fetchAvailable({
    MediaType? mediaType,
    bool forceRefresh = false,
  }) async => catalog;

  @override
  Future<void> install(
    ExtensionSource source, {
    void Function(double progress)? onProgress,
  }) async {
    installed.add(source);
    onProgress?.call(1);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

ExtensionSource _source({
  required String id,
  required String version,
  String engine = 'aniyomi',
  String package = 'example.pkg',
  String? url,
}) => ExtensionSource(
  id: id,
  name: 'Example',
  engineId: engine,
  mediaType: MediaType.manga,
  version: version,
  repoUrl: 'https://example.com/index.json',
  packageUrl: url,
  metadata: {'pkgName': package},
);

void main() {
  test('updates installed variant using the latest repository package', () async {
    final installed = _source(id: 'runtime-id', version: '1.0.0');
    final latest = _source(
      id: 'catalog-id',
      version: '1.0.10',
      url: 'https://example.com/latest.apk',
    );
    final engine = _Engine([
      _source(id: 'other', version: '9.0.0', package: 'other.pkg'),
      _source(id: 'foreign', version: '9.0.0', engine: 'other'),
      _source(id: 'catalog-id', version: '1.0.2'),
      latest,
    ]);
    double? progress;
    await engine.update(installed, onProgress: (value) => progress = value);
    expect(engine.installed, [latest]);
    expect(progress, 1);
  });

  test('never downgrades or installs an unrelated package', () async {
    final installed = _source(id: 'runtime-id', version: '2.0');
    final engine = _Engine([_source(id: 'catalog-id', version: '1.0')]);
    await engine.update(installed);
    expect(engine.installed, isEmpty);
    await expectLater(
      _Engine([]).update(installed),
      throwsA(isA<ExtensionInstallException>()),
    );
  });
}

import 'dart:typed_data';

import '../models/extension_source.dart';
import '../models/media_models.dart';
import '../models/media_type.dart';
import '../models/source_capabilities.dart';
import '../services/version_comparator.dart';
import 'cancellation.dart';
import 'engine_context.dart';
import 'errors.dart';

/// Contract implemented by every extension ecosystem (e.g. Aniyomi, Mihon, Kotatsu, CloudStream).
///
/// An engine owns its repository format, extension discovery, installation,
/// metadata parsing, runtime integration, and execution mapping.
abstract class ExtensionEngine {
  /// Unique engine identifier (e.g. `'aniyomi'`, `'mihon'`, `'kotatsu'`, `'cloudstream'`).
  String get id;

  /// Human-readable name for UI display.
  String get displayName;

  /// Optional icon URL.
  String? get iconUrl => null;

  /// Media types supported by this engine.
  Set<MediaType> get supportedMediaTypes;

  /// User-facing categories, without separate anime and video choices.
  Set<MediaType> get sourceCategories =>
      supportedMediaTypes.map((type) => type.sourceCategory).toSet();

  Set<MediaType> mediaTypesForCategory(MediaType category) =>
      supportedMediaTypes
          .where((type) => type.sourceCategory == category.sourceCategory)
          .toSet();

  /// Host platforms supported by this engine.
  Set<HostPlatform> get supportedPlatforms;

  /// Optional [RuntimeProvider.id] required by this engine (e.g. `'jvm'`), or `null` if pure Dart.
  String? get requiredRuntimeId => null;

  /// Whether this engine requires an externally provisioned runtime (such as JVM).
  bool get requiresExternalRuntime => requiredRuntimeId == 'jvm';

  /// Whether installed sources owned by this engine can be reconfigured via URL or form.
  bool get isConfigurable => false;

  /// Normalizes a user-entered repository or manifest URL for this engine.
  String normalizeRepositoryUrl(String rawUrl) => rawUrl.trim();

  /// Optional configuration URL for [source] when supported by this engine.
  String? configurationUrl(ExtensionSource source) => null;

  /// Whether this engine supports the current [HostPlatform].
  bool get isSupportedOnCurrentPlatform =>
      supportedPlatforms.contains(HostPlatform.current);

  /// Initializes the engine with shared framework [context].
  Future<void> initialize(EngineContext context);

  /// Lists repositories configured for this engine.
  Future<List<ExtensionRepository>> getRepositories();

  /// Adds a repository URL for this engine.
  Future<ExtensionRepository> addRepository(
    String url, {
    String? name,
    Set<MediaType>? mediaTypes,
  });

  /// Returns installed extensions that directly depend on [url] (for example,
  /// ecosystems whose parsers run directly out of a repository bundle).
  Future<List<ExtensionSource>> getRepositoryDependents(String url) async =>
      const [];

  /// Removes a previously added repository URL.
  ///
  /// When [force] is `false`, engines whose installed extensions depend on the
  /// repository artifact throw [RepositoryInUseException].
  Future<void> removeRepository(String url, {bool force = false});

  /// Fetches available extensions from configured repositories.
  Future<List<ExtensionSource>> fetchAvailable({
    MediaType? mediaType,
    bool forceRefresh = false,
  });

  /// Fetches locally installed extensions for this engine.
  Future<List<ExtensionSource>> fetchInstalled({MediaType? mediaType});

  /// Installs an extension from [source].
  Future<void> install(
    ExtensionSource source, {
    void Function(double progress)? onProgress,
  });

  /// Uninstalls a previously installed [source].
  Future<void> uninstall(ExtensionSource source);

  /// Removes every installed extension owned by this engine without requiring
  /// its runtime to be initialized.
  ///
  /// Implementations delete local artifacts and installed metadata, and clear
  /// cached catalogs. Returns the number of extensions removed.
  Future<int> uninstallAll();

  /// Updates an installed [source] to its latest available version.
  Future<void> update(
    ExtensionSource source, {
    void Function(double progress)? onProgress,
  }) async {
    final available = await fetchAvailable(mediaType: source.mediaType);
    final matches = available.where((candidate) {
      if (candidate.engineId != source.engineId) return false;
      if (source.repoUrl != null && candidate.repoUrl != source.repoUrl) {
        return false;
      }
      return candidate.id == source.id ||
          candidate.id == source.metadata['sourceId'] ||
          (source.packageName != null &&
              candidate.packageName == source.packageName);
    }).toList();
    if (matches.isEmpty) {
      throw ExtensionInstallException(
        'No repository package found for ${source.name}',
      );
    }
    final latest = matches.reduce((a, b) =>
        isNewerVersion(b.version, a.version) ? b : a);
    if (!isNewerVersion(latest.version, source.version)) return;
    await install(latest, onProgress: onProgress);
  }

  /// Opens an execution session for an installed [source].
  ExtensionSession openSession(ExtensionSource source);

  /// Releases engine-specific resources.
  Future<void> dispose();
}

/// Execution session bound to a single installed [ExtensionSource].
abstract class ExtensionSession {
  ExtensionSource get source;

  Future<MediaPage> getPopular(
    int page, {
    CancellationToken? cancellationToken,
  });

  Future<MediaPage> getLatest(
    int page, {
    CancellationToken? cancellationToken,
  });

  Future<MediaPage> search(
    String query,
    int page, {
    List<dynamic> filters = const [],
    CancellationToken? cancellationToken,
  });

  Future<MediaDetail> getDetail(
    MediaItem item, {
    CancellationToken? cancellationToken,
  });

  /// Returns named catalogs exposed by this source, if supported.
  Future<List<CatalogDescriptor>> getCatalogs() async => const [];

  /// Loads a page from a specific [catalog] with optional [extras].
  Future<MediaPage> getCatalog(
    CatalogDescriptor catalog, {
    int page = 1,
    Map<String, String> extras = const {},
    CancellationToken? cancellationToken,
  }) async =>
      const MediaPage(items: []);

  /// Fetches chapter page images for manga sources.
  Future<List<PageImage>> getPageList(
    MediaEpisode episode, {
    CancellationToken? cancellationToken,
  }) async =>
      const [];

  /// Fetches the readable text (plain text or HTML) of a novel chapter.
  Future<String> getChapterText(
    MediaEpisode episode, {
    CancellationToken? cancellationToken,
  }) =>
      throw const RuntimeExecutionException('Novel text is not supported by this source.');

  /// Fetches playable video streams for anime/video sources.
  Future<List<VideoStream>> getVideoList(
    MediaEpisode episode, {
    CancellationToken? cancellationToken,
  }) async =>
      const [];

  /// Resolves streams directly from cross-ecosystem [identity] without search.
  Future<List<VideoStream>> getStreamsForIdentity(
    MediaIdentity identity, {
    CancellationToken? cancellationToken,
  }) async =>
      const [];

  /// Resolves external subtitles from an independent subtitle provider.
  Future<List<MediaTrack>> getSubtitles(
    MediaIdentity identity, {
    CancellationToken? cancellationToken,
  }) async =>
      const [];

  /// Emits a playback or library activity event when the user has explicitly
  /// opted in for this source.
  Future<void> emitActivityEvent(
    ActivityEvent event, {
    CancellationToken? cancellationToken,
  }) async {}

  /// Returns repository URLs discovered via addon catalogs, if supported.
  Future<List<ExtensionRepository>> getAddonCatalogs() async => const [];

  /// Optional incremental stream of video links as extractors resolve.
  Stream<VideoStream>? getVideoStream(
    MediaEpisode episode, {
    CancellationToken? cancellationToken,
  }) =>
      null;

  /// Returns raw filter definitions supported by this source.
  Future<List<dynamic>> getFilterList() async => const [];

  /// Returns user-configurable preferences for this source.
  Future<List<SourcePreference>> getPreferences() async => const [];

  /// Updates a preference value for this source.
  Future<bool> setPreference(SourcePreference preference, dynamic value) async =>
      false;

  /// Fetches image bytes through the engine's network/auth stack if supported.
  Future<Uint8List?> getImageBytes(String url) async => null;

  /// Releases session-specific resources, if any.
  Future<void> dispose() async {}
}


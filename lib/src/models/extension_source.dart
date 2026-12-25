import 'media_type.dart';
import 'source_capabilities.dart';

/// Represents an extension repository registered for a specific engine.
class ExtensionRepository {
  /// Identifier of the engine that owns this repository.
  final String engineId;

  /// Canonical repository URL (e.g. an index JSON, protobuf, or manifest URL).
  final String url;

  /// Optional human-readable repository name.
  final String? name;

  /// Media types this repository is associated with.
  final Set<MediaType> mediaTypes;

  const ExtensionRepository({
    required this.engineId,
    required this.url,
    this.name,
    this.mediaTypes = const {MediaType.manga},
  });

  factory ExtensionRepository.fromJson(Map<String, dynamic> json) {
    final rawTypes = json['mediaTypes'] as List<dynamic>? ?? const [];
    final types = rawTypes
        .map((e) => MediaType.values.where((m) => m.name == e).firstOrNull)
        .whereType<MediaType>()
        .toSet();
    return ExtensionRepository(
      engineId: json['engineId'] as String? ?? '',
      url: json['url'] as String? ?? '',
      name: json['name'] as String?,
      mediaTypes: types.isEmpty ? const {MediaType.manga} : types,
    );
  }

  Map<String, dynamic> toJson() => {
        'engineId': engineId,
        'url': url,
        if (name != null) 'name': name,
        'mediaTypes': mediaTypes.map((e) => e.name).toList(),
      };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ExtensionRepository &&
          engineId == other.engineId &&
          url == other.url;

  @override
  int get hashCode => Object.hash(engineId, url);
}

/// Metadata describing an available or installed extension source.
class ExtensionSource {
  /// Engine-unique source identifier.
  final String id;

  /// Identifier of the owning [ExtensionEngine].
  final String engineId;

  /// Display name of the source.
  final String name;

  /// Primary media type provided by this source.
  final MediaType mediaType;

  /// ISO language code or `'all'` / `'multi'`.
  final String lang;

  /// Installed or available version string.
  final String version;

  /// Latest available version string when an update check has been performed.
  final String? latestVersion;

  /// Base website URL of the source, if applicable.
  final String? baseUrl;

  /// Icon URL for UI display.
  final String? iconUrl;

  /// Repository URL from which this source was discovered.
  final String? repoUrl;

  /// Package download URL or local package identifier.
  final String? packageUrl;

  /// Whether the source is marked NSFW.
  final bool isNsfw;

  /// Whether this source is currently installed locally.
  final bool isInstalled;

  /// Whether this source variant is enabled by the user.
  final bool isEnabled;

  /// Whether a newer version is available.
  final bool hasUpdate;

  /// Whether the source supports browsing popular entries.
  final bool supportsPopular;

  /// Whether the source supports browsing latest updates.
  final bool supportsLatest;

  /// Engine-specific attributes preserved without polluting the shared schema.
  final Map<String, dynamic> metadata;

  const ExtensionSource({
    required this.id,
    required this.engineId,
    required this.name,
    required this.mediaType,
    this.lang = 'en',
    this.version = '0.0.1',
    this.latestVersion,
    this.baseUrl,
    this.iconUrl,
    this.repoUrl,
    this.packageUrl,
    this.isNsfw = false,
    this.isInstalled = false,
    this.isEnabled = true,
    this.hasUpdate = false,
    this.supportsPopular = true,
    this.supportsLatest = true,
    this.metadata = const {},
  });

  /// Stable composite key across engines.
  String get uniqueKey => '$engineId:$id';

  /// Capabilities advertised by this source, falling back to traditional
  /// browse/search/metadata defaults for engines that omit explicit metadata.
  SourceCapabilities get capabilities {
    final raw = metadata['capabilities'];
    if (raw is Map) {
      return SourceCapabilities.fromJson(Map<String, dynamic>.from(raw));
    }
    return SourceCapabilities.traditional(
      supportsPopular: supportsPopular,
      supportsLatest: supportsLatest,
      supportsStreams: mediaType.isVideo,
    );
  }

  /// Package/archive identifier when the extension exposes one (e.g. `pkgName`
  /// for Aniyomi/Mihon/Kotatsu or `jarName` for CloudStream).
  String? get packageName {
    final pkg = metadata['pkgName']?.toString() ?? metadata['jarName']?.toString();
    return (pkg != null && pkg.isNotEmpty) ? pkg : null;
  }

  /// Stable key identifying the owning extension package so multi-language /
  /// multi-source extensions (e.g. `SourceFactory` packs) group together.
  String get packageKey => '$engineId:${packageName ?? name}';

  /// Logical provider identity for source pickers, independent of installation.
  String get sourceGroupKey {
    final scope = '${Uri.encodeComponent(engineId)}:${mediaType.name}';
    final groupId = metadata['sourceGroupId']?.toString().trim();
    if (groupId != null && groupId.isNotEmpty) {
      return '$scope:group:${Uri.encodeComponent(groupId)}';
    }
    final pkg = packageName;
    final provider = name.trim().toLowerCase();
    if ((engineId == 'aniyomi' || engineId == 'mihon') &&
        pkg != null &&
        provider.isNotEmpty) {
      return '$scope:package:${Uri.encodeComponent(pkg)}:${Uri.encodeComponent(provider)}';
    }
    return '$scope:source:${Uri.encodeComponent(id)}';
  }

  /// Groups selectable providers and their language variants.
  static List<ExtensionSourceGroup> groupBySource(
    Iterable<ExtensionSource> sources,
  ) {
    final grouped = <String, List<ExtensionSource>>{};
    for (final source in sources) {
      grouped.putIfAbsent(source.sourceGroupKey, () => []).add(source);
    }
    return grouped.entries.map((entry) {
      final variants = entry.value..sort(_compareVariants);
      return ExtensionSourceGroup._(entry.key, variants);
    }).toList();
  }

  static int _compareVariants(ExtensionSource a, ExtensionSource b) {
    int rank(String lang) {
      final value = lang.toLowerCase();
      if (value == 'all' || value == 'multi') return 0;
      if (value == 'en' || value == 'english') return 1;
      return 2;
    }

    final rankCmp = rank(a.lang).compareTo(rank(b.lang));
    if (rankCmp != 0) return rankCmp;
    final langCmp = a.lang.toLowerCase().compareTo(b.lang.toLowerCase());
    if (langCmp != 0) return langCmp;
    return a.name.compareTo(b.name);
  }

  /// Uppercase display label for [lang] (defaults to `'ALL'` when empty).
  String get displayLang => lang.isEmpty ? 'ALL' : lang.toUpperCase();

  /// Groups a flat list of [sources] into [ExtensionPackage]s by [packageKey],
  /// sorting variants consistently (`all`/`multi`, `en`, then alphabetical).
  static List<ExtensionPackage> groupByPackage(List<ExtensionSource> sources) {
    final grouped = <String, List<ExtensionSource>>{};
    for (final s in sources) {
      grouped.putIfAbsent(s.packageKey, () => []).add(s);
    }

    return grouped.entries.map((entry) {
      final list = List<ExtensionSource>.from(entry.value)
        ..sort(_compareVariants);
      final first = list.first;
      return ExtensionPackage(
        key: entry.key,
        engineId: first.engineId,
        name: first.name,
        mediaType: first.mediaType,
        packageName: first.packageName,
        iconUrl: list.map((s) => s.iconUrl).firstWhere((u) => u != null && u.isNotEmpty, orElse: () => null),
        version: first.version,
        latestVersion: list.map((s) => s.latestVersion).firstWhere((v) => v != null && v.isNotEmpty, orElse: () => null),
        isNsfw: list.any((s) => s.isNsfw),
        isInstalled: list.any((s) => s.isInstalled),
        hasUpdate: list.any((s) => s.hasUpdate),
        sources: List.unmodifiable(list),
      );
    }).toList();
  }

  ExtensionSource copyWith({
    String? id,
    String? engineId,
    String? name,
    MediaType? mediaType,
    String? lang,
    String? version,
    String? latestVersion,
    String? baseUrl,
    String? iconUrl,
    String? repoUrl,
    String? packageUrl,
    bool? isNsfw,
    bool? isInstalled,
    bool? isEnabled,
    bool? hasUpdate,
    bool? supportsPopular,
    bool? supportsLatest,
    Map<String, dynamic>? metadata,
  }) {
    return ExtensionSource(
      id: id ?? this.id,
      engineId: engineId ?? this.engineId,
      name: name ?? this.name,
      mediaType: mediaType ?? this.mediaType,
      lang: lang ?? this.lang,
      version: version ?? this.version,
      latestVersion: latestVersion ?? this.latestVersion,
      baseUrl: baseUrl ?? this.baseUrl,
      iconUrl: iconUrl ?? this.iconUrl,
      repoUrl: repoUrl ?? this.repoUrl,
      packageUrl: packageUrl ?? this.packageUrl,
      isNsfw: isNsfw ?? this.isNsfw,
      isInstalled: isInstalled ?? this.isInstalled,
      isEnabled: isEnabled ?? this.isEnabled,
      hasUpdate: hasUpdate ?? this.hasUpdate,
      supportsPopular: supportsPopular ?? this.supportsPopular,
      supportsLatest: supportsLatest ?? this.supportsLatest,
      metadata: metadata ?? this.metadata,
    );
  }

  factory ExtensionSource.fromJson(Map<String, dynamic> json) {
    final rawType = json['mediaType'] as String?;
    final mediaType = MediaType.values.where((m) => m.name == rawType).firstOrNull ??
        MediaType.manga;
    return ExtensionSource(
      id: json['id']?.toString() ?? '',
      engineId: json['engineId'] as String? ?? '',
      name: json['name'] as String? ?? '',
      mediaType: mediaType,
      lang: json['lang'] as String? ?? 'en',
      version: json['version']?.toString() ?? '0.0.1',
      latestVersion: json['latestVersion']?.toString(),
      baseUrl: json['baseUrl'] as String?,
      iconUrl: json['iconUrl'] as String?,
      repoUrl: json['repoUrl'] as String?,
      packageUrl: json['packageUrl'] as String?,
      isNsfw: json['isNsfw'] as bool? ?? false,
      isInstalled: json['isInstalled'] as bool? ?? false,
      isEnabled: json['isEnabled'] as bool? ?? true,
      hasUpdate: json['hasUpdate'] as bool? ?? false,
      supportsPopular: json['supportsPopular'] as bool? ?? true,
      supportsLatest: json['supportsLatest'] as bool? ?? true,
      metadata: json['metadata'] is Map
          ? Map<String, dynamic>.from(json['metadata'] as Map)
          : const {},
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'engineId': engineId,
        'name': name,
        'mediaType': mediaType.name,
        'lang': lang,
        'version': version,
        if (latestVersion != null) 'latestVersion': latestVersion,
        if (baseUrl != null) 'baseUrl': baseUrl,
        if (iconUrl != null) 'iconUrl': iconUrl,
        if (repoUrl != null) 'repoUrl': repoUrl,
        if (packageUrl != null) 'packageUrl': packageUrl,
        'isNsfw': isNsfw,
        'isInstalled': isInstalled,
        'isEnabled': isEnabled,
        'hasUpdate': hasUpdate,
        'supportsPopular': supportsPopular,
        'supportsLatest': supportsLatest,
        if (metadata.isNotEmpty) 'metadata': metadata,
      };
}

/// A selectable provider with one or more source variants.
class ExtensionSourceGroup {
  final String key;
  final List<ExtensionSource> sources;

  ExtensionSourceGroup._(this.key, Iterable<ExtensionSource> sources)
      : sources = List.unmodifiable(sources);

  ExtensionSource get primarySource => sources.first;
  String get name => primarySource.name;
  String get engineId => primarySource.engineId;
  MediaType get mediaType => primarySource.mediaType;
  String? get iconUrl => sources
      .map((source) => source.iconUrl)
      .firstWhere((url) => url != null && url.isNotEmpty, orElse: () => null);

  /// Distinct language codes in variant order.
  List<String> get languages => List.unmodifiable(sources.map((source) {
        final lang = source.lang.trim().toLowerCase();
        return lang.isEmpty ? 'all' : lang;
      }).toSet());

  bool get isMultiLanguage => languages.length > 1;
  bool get isMultiSource => sources.length > 1;
  bool get isNsfw => sources.any((source) => source.isNsfw);
  bool get isInstalled => sources.any((source) => source.isInstalled);
  bool get hasUpdate => sources.any((source) => source.hasUpdate);
  int get enabledCount => sources.where((source) => source.isEnabled).length;
  List<ExtensionSource> get enabledSources =>
      sources.where((source) => source.isEnabled).toList(growable: false);
}

/// Grouped representation of a single extension package and all source
/// variants (such as per-language sources) it provides.
class ExtensionPackage {
  /// Stable [ExtensionSource.packageKey] for this package.
  final String key;

  /// Identifier of the owning [ExtensionEngine].
  final String engineId;

  /// Display name of the extension package.
  final String name;

  /// Primary media type of the package.
  final MediaType mediaType;

  /// Underlying package/archive identifier, if available.
  final String? packageName;

  /// Representative icon URL for the package.
  final String? iconUrl;

  /// Installed or available version string.
  final String version;

  /// Latest available version string when an update check has been performed.
  final String? latestVersion;

  /// Whether any source in this package is marked NSFW.
  final bool isNsfw;

  /// Whether this package is installed locally.
  final bool isInstalled;

  /// Whether an update is available for this package.
  final bool hasUpdate;

  /// Individual source variants exposed by this package.
  final List<ExtensionSource> sources;

  const ExtensionPackage({
    required this.key,
    required this.engineId,
    required this.name,
    required this.mediaType,
    this.packageName,
    this.iconUrl,
    this.version = '0.0.1',
    this.latestVersion,
    this.isNsfw = false,
    this.isInstalled = false,
    this.hasUpdate = false,
    this.sources = const [],
  });

  /// Number of enabled source variants in this package.
  int get enabledCount => sources.where((s) => s.isEnabled).length;

  /// Only the enabled source variants in this package.
  List<ExtensionSource> get enabledSources =>
      sources.where((s) => s.isEnabled).toList();

  /// Whether this package exposes multiple source variants (e.g. languages).
  bool get isMultiSource => sources.length > 1;
}

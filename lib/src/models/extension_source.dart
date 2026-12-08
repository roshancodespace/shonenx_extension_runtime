import 'media_type.dart';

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
    this.hasUpdate = false,
    this.supportsPopular = true,
    this.supportsLatest = true,
    this.metadata = const {},
  });

  /// Stable composite key across engines.
  String get uniqueKey => '$engineId:$id';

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
        'hasUpdate': hasUpdate,
        'supportsPopular': supportsPopular,
        'supportsLatest': supportsLatest,
        if (metadata.isNotEmpty) 'metadata': metadata,
      };
}

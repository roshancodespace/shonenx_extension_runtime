/// Extra filter or query parameter declared by a source catalog.
class CatalogExtra {
  final String name;
  final bool isRequired;
  final List<String> options;
  final int? optionsLimit;

  const CatalogExtra({
    required this.name,
    this.isRequired = false,
    this.options = const [],
    this.optionsLimit,
  });

  factory CatalogExtra.fromJson(Map<String, dynamic> json) => CatalogExtra(
        name: json['name']?.toString() ?? '',
        isRequired: json['isRequired'] == true,
        options: (json['options'] is List)
            ? (json['options'] as List).whereType<String>().toList()
            : const [],
        optionsLimit: int.tryParse('${json['optionsLimit']}'),
      );

  Map<String, dynamic> toJson() => {
        'name': name,
        if (isRequired) 'isRequired': true,
        if (options.isNotEmpty) 'options': options,
        if (optionsLimit != null) 'optionsLimit': optionsLimit,
      };
}

/// Describes a browsable or searchable catalog exposed by an extension source.
class CatalogDescriptor {
  final String id;
  final String type;
  final String name;
  final String sourceId;
  final List<CatalogExtra> extras;
  final int skipStep;
  final bool isEpgGuide;

  const CatalogDescriptor({
    required this.id,
    required this.type,
    required this.name,
    required this.sourceId,
    this.extras = const [],
    this.skipStep = 100,
    this.isEpgGuide = false,
  });

  bool get supportsSearch => extras.any((e) => e.name == 'search');
  bool get searchRequired =>
      extras.any((e) => e.name == 'search' && e.isRequired);
  bool get supportsSkip => extras.any((e) => e.name == 'skip');
  bool get hasRequiredExtras => extras.any((e) => e.isRequired);

  bool supportsExtras(Map<String, String> values) {
    final allDeclared = values.keys.every(
      (name) => extras.any((e) => e.name == name),
    );
    final requiredMet = extras
        .where((e) => e.isRequired)
        .every((e) => (values[e.name] ?? '').isNotEmpty);
    return allDeclared && requiredMet;
  }

  /// First valid option set for browsing without user-supplied input, or `null`
  /// when a required extra has no default option (such as `search`).
  Map<String, String>? defaultBrowseExtras() {
    final defaults = <String, String>{};
    for (final extra in extras.where((e) => e.isRequired)) {
      if (extra.options.isEmpty) return null;
      defaults[extra.name] = extra.options.first;
    }
    return defaults;
  }

  factory CatalogDescriptor.fromJson(Map<String, dynamic> json) =>
      CatalogDescriptor(
        id: json['id']?.toString() ?? '',
        type: json['type']?.toString() ?? '',
        name: json['name']?.toString() ?? json['id']?.toString() ?? '',
        sourceId: json['sourceId']?.toString() ?? '',
        extras: (json['extras'] is List)
            ? (json['extras'] as List)
                .whereType<Map<dynamic, dynamic>>()
                .map((e) => CatalogExtra.fromJson(Map<String, dynamic>.from(e)))
                .toList()
            : const [],
        skipStep: int.tryParse('${json['skipStep']}') ?? 100,
        isEpgGuide: json['isEpgGuide'] == true,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'type': type,
        'name': name,
        'sourceId': sourceId,
        if (extras.isNotEmpty) 'extras': extras.map((e) => e.toJson()).toList(),
        if (skipStep != 100) 'skipStep': skipStep,
        if (isEpgGuide) 'isEpgGuide': true,
      };
}

/// Cross-ecosystem media identity for direct stream and subtitle resolution
/// without performing a catalog search.
class MediaIdentity {
  /// Protocol media type (`movie`, `series`, `anime`, `tv`, `channel`, etc.).
  final String type;
  final String? imdbId;
  final String? tmdbId;
  final String? tvdbId;
  final String? kitsuId;
  final String? malId;
  final String? anilistId;
  final Map<String, String> customIds;
  final int? season;
  final int? episode;
  final String? title;
  final int? year;
  final String? videoHash;
  final int? videoSize;
  final String? filename;

  const MediaIdentity({
    required this.type,
    this.imdbId,
    this.tmdbId,
    this.tvdbId,
    this.kitsuId,
    this.malId,
    this.anilistId,
    this.customIds = const {},
    this.season,
    this.episode,
    this.title,
    this.year,
    this.videoHash,
    this.videoSize,
    this.filename,
  });

  bool get isEpisode => season != null && episode != null;
  bool get isMovie => type.toLowerCase() == 'movie';

  String _formatSeriesSuffix(String base) {
    if (isMovie) return base;
    if (season != null && episode != null) return '$base:$season:$episode';
    if (episode != null) return '$base:$episode';
    return base;
  }

  /// Candidate protocol IDs in priority order for matching against addon
  /// `idPrefixes`.
  List<String> candidateIds() {
    final ids = <String>[];
    if (imdbId != null && imdbId!.isNotEmpty) {
      final clean = imdbId!.startsWith('tt') ? imdbId! : 'tt$imdbId';
      ids.add(_formatSeriesSuffix(clean));
    }
    if (kitsuId != null && kitsuId!.isNotEmpty) {
      final base = kitsuId!.startsWith('kitsu:') ? kitsuId! : 'kitsu:$kitsuId';
      if (isMovie) {
        ids.add(base);
      } else if (episode != null) {
        ids.add('$base:$episode');
      } else {
        ids.add(base);
      }
    }
    if (tmdbId != null && tmdbId!.isNotEmpty) {
      final base = tmdbId!.startsWith('tmdb:') ? tmdbId! : 'tmdb:$tmdbId';
      ids.add(_formatSeriesSuffix(base));
    }
    if (tvdbId != null && tvdbId!.isNotEmpty) {
      final base = tvdbId!.startsWith('tvdb:') ? tvdbId! : 'tvdb:$tvdbId';
      ids.add(_formatSeriesSuffix(base));
    }
    if (malId != null && malId!.isNotEmpty) {
      final base = malId!.startsWith('mal:') ? malId! : 'mal:$malId';
      ids.add(_formatSeriesSuffix(base));
    }
    if (anilistId != null && anilistId!.isNotEmpty) {
      final base =
          anilistId!.startsWith('anilist:') ? anilistId! : 'anilist:$anilistId';
      ids.add(_formatSeriesSuffix(base));
    }
    for (final entry in customIds.entries) {
      if (entry.value.isNotEmpty) {
        ids.add(entry.value);
      }
    }
    return ids;
  }

  /// Returns the first candidate ID matching [prefixes] (empty means any ID).
  String? matchForPrefixes(List<String>? prefixes) {
    final candidates = candidateIds();
    if (candidates.isEmpty) return null;
    if (prefixes == null || prefixes.isEmpty) return candidates.first;
    for (final candidate in candidates) {
      if (prefixes.any(candidate.startsWith)) return candidate;
    }
    return null;
  }

  MediaIdentity withStreamHints({
    String? videoHash,
    int? videoSize,
    String? filename,
  }) =>
      MediaIdentity(
        type: type,
        imdbId: imdbId,
        tmdbId: tmdbId,
        tvdbId: tvdbId,
        kitsuId: kitsuId,
        malId: malId,
        anilistId: anilistId,
        customIds: customIds,
        season: season,
        episode: episode,
        title: title,
        year: year,
        videoHash: videoHash ?? this.videoHash,
        videoSize: videoSize ?? this.videoSize,
        filename: filename ?? this.filename,
      );
}

enum ActivityEventType {
  start,
  pause,
  stop,
  libraryAdd,
  libraryRemove,
  watched,
  unwatched,
}

/// Optional playback or library event forwarded only to addons for which the
/// user has granted explicit consent.
class ActivityEvent {
  final ActivityEventType type;
  final MediaIdentity identity;
  final int? positionMs;
  final int? durationMs;
  final List<String> videoIds;

  const ActivityEvent({
    required this.type,
    required this.identity,
    this.positionMs,
    this.durationMs,
    this.videoIds = const [],
  });

  bool get isPlayerEvent =>
      type == ActivityEventType.start ||
      type == ActivityEventType.pause ||
      type == ActivityEventType.stop;

  bool get isLibraryEvent => !isPlayerEvent;
}

/// Resource and configuration capabilities advertised by an extension source.
class SourceCapabilities {
  final bool catalog;
  final bool search;
  final bool metadata;
  final bool streams;
  final bool subtitles;
  final bool addonCatalog;
  final bool directById;
  final bool configurable;
  final bool configurationRequired;
  final bool playerEvents;
  final bool libraryEvents;
  final bool p2p;
  final bool adult;
  final List<String> supportedTypes;
  final List<String> searchableTypes;
  final Map<String, List<String>> resourceIdPrefixes;
  final Map<String, List<String>> resourceTypes;

  const SourceCapabilities({
    this.catalog = false,
    this.search = false,
    this.metadata = false,
    this.streams = false,
    this.subtitles = false,
    this.addonCatalog = false,
    this.directById = false,
    this.configurable = false,
    this.configurationRequired = false,
    this.playerEvents = false,
    this.libraryEvents = false,
    this.p2p = false,
    this.adult = false,
    this.supportedTypes = const [],
    this.searchableTypes = const [],
    this.resourceIdPrefixes = const {},
    this.resourceTypes = const {},
  });

  /// Default capability profile for traditional browse-and-resolve sources.
  factory SourceCapabilities.traditional({
    required bool supportsPopular,
    required bool supportsLatest,
    required bool supportsStreams,
  }) =>
      SourceCapabilities(
        catalog: supportsPopular || supportsLatest,
        search: true,
        metadata: true,
        streams: supportsStreams,
      );

  bool supportsTypeFor(String resource, String type) {
    final declared = resourceTypes[resource];
    if (declared != null) {
      return declared.contains(type);
    }
    return supportedTypes.isEmpty || supportedTypes.contains(type);
  }

  /// True when the source exposes a searchable catalog matching [type]
  /// (`movie`, `series`, `anime`, `tv`).
  bool supportsSearchFor(String type) {
    if (!search) return false;
    if (searchableTypes.isEmpty) return true;
    final lower = type.toLowerCase();
    final candidates = <String>{
      lower,
      if (lower == 'anime') 'series',
      if (lower == 'tv') 'series',
    };
    return candidates.any(searchableTypes.contains);
  }

  List<String>? idPrefixesFor(String resource) =>
      resourceIdPrefixes[resource];

  bool supportsIdentity(String resource, MediaIdentity identity) {
    final enabled = switch (resource) {
      'stream' => streams,
      'subtitles' => subtitles,
      'meta' => metadata,
      'player' => playerEvents,
      'library' => libraryEvents,
      _ => false,
    };
    if (!enabled) return false;
    final candidateTypes = <String>{
      identity.type,
      if (identity.type == 'anime') 'series',
      if (identity.type == 'tv') 'series',
    };
    if (!candidateTypes.any((t) => supportsTypeFor(resource, t))) {
      return false;
    }
    final prefixes = idPrefixesFor(resource);
    return identity.matchForPrefixes(prefixes) != null;
  }

  /// True when a source resolves streams directly by ID without browsable catalogs or search.
  bool get isStreamOnly => directById && !catalog && !search;

  /// True when a source resolves by external ID and does not support search.
  bool get requiresDirectIdentity => directById && !search;

  /// True when a source resolves by external ID and does not supply metadata.
  bool get lacksMetadata => directById && !metadata;

  factory SourceCapabilities.fromJson(Map<String, dynamic> json) {
    List<String> stringList(dynamic value) =>
        value is List ? value.whereType<String>().toList() : const [];

    Map<String, List<String>> stringListMap(dynamic value) {
      if (value is! Map) return const {};
      return {
        for (final entry in value.entries)
          entry.key.toString(): stringList(entry.value),
      };
    }

    return SourceCapabilities(
      catalog: json['catalog'] == true,
      search: json['search'] == true,
      metadata: json['metadata'] == true,
      streams: json['streams'] == true,
      subtitles: json['subtitles'] == true,
      addonCatalog: json['addonCatalog'] == true,
      directById: json['directById'] == true,
      configurable: json['configurable'] == true,
      configurationRequired: json['configurationRequired'] == true,
      playerEvents: json['playerEvents'] == true,
      libraryEvents: json['libraryEvents'] == true,
      p2p: json['p2p'] == true,
      adult: json['adult'] == true,
      supportedTypes: stringList(json['supportedTypes']),
      searchableTypes: stringList(json['searchableTypes']),
      resourceIdPrefixes: stringListMap(json['resourceIdPrefixes']),
      resourceTypes: stringListMap(json['resourceTypes']),
    );
  }

  Map<String, dynamic> toJson() => {
        'catalog': catalog,
        'search': search,
        'metadata': metadata,
        'streams': streams,
        'subtitles': subtitles,
        'addonCatalog': addonCatalog,
        'directById': directById,
        'configurable': configurable,
        'configurationRequired': configurationRequired,
        'playerEvents': playerEvents,
        'libraryEvents': libraryEvents,
        'p2p': p2p,
        'adult': adult,
        if (supportedTypes.isNotEmpty) 'supportedTypes': supportedTypes,
        if (searchableTypes.isNotEmpty) 'searchableTypes': searchableTypes,
        if (resourceIdPrefixes.isNotEmpty)
          'resourceIdPrefixes': resourceIdPrefixes,
        if (resourceTypes.isNotEmpty) 'resourceTypes': resourceTypes,
      };
}

/// Stable reference to a specific catalog exposed by an extension source
/// (`sourceId|type|catalogId`), suitable for persisting pinned home rows.
class CatalogRef {
  final String sourceId;
  final String type;
  final String catalogId;

  const CatalogRef({
    required this.sourceId,
    required this.type,
    required this.catalogId,
  });

  String encode() => '$sourceId|$type|$catalogId';

  static CatalogRef? tryParse(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    final parts = raw.split('|');
    if (parts.length < 3) return null;
    final sourceId = parts[0].trim();
    final type = parts[1].trim();
    final catalogId = parts.sublist(2).join('|').trim();
    if (sourceId.isEmpty || type.isEmpty || catalogId.isEmpty) return null;
    return CatalogRef(sourceId: sourceId, type: type, catalogId: catalogId);
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CatalogRef &&
          sourceId == other.sourceId &&
          type == other.type &&
          catalogId == other.catalogId;

  @override
  int get hashCode => Object.hash(sourceId, type, catalogId);

  @override
  String toString() => encode();
}

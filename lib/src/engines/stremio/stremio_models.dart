import '../../models/source_capabilities.dart';

List<Map<dynamic, dynamic>> mapList(dynamic value) =>
    value is List ? value.whereType<Map<dynamic, dynamic>>().toList() : const [];

List<String> stringList(dynamic value) =>
    value is List ? value.whereType<String>().toList() : const [];

class StremioBehaviorHints {
  final bool adult;
  final bool p2p;
  final bool configurable;
  final bool configurationRequired;
  final bool epgProvider;

  const StremioBehaviorHints({
    this.adult = false,
    this.p2p = false,
    this.configurable = false,
    this.configurationRequired = false,
    this.epgProvider = false,
  });

  factory StremioBehaviorHints.fromJson(dynamic raw) {
    if (raw is! Map) return const StremioBehaviorHints();
    return StremioBehaviorHints(
      adult: raw['adult'] == true,
      p2p: raw['p2p'] == true,
      configurable: raw['configurable'] == true,
      configurationRequired: raw['configurationRequired'] == true,
      epgProvider: raw['epgProvider'] == true,
    );
  }
}

class StremioConfigField {
  final String key;
  final String type;
  final String? title;
  final String? defaultValue;
  final List<String> options;
  final bool required;

  const StremioConfigField({
    required this.key,
    required this.type,
    this.title,
    this.defaultValue,
    this.options = const [],
    this.required = false,
  });

  factory StremioConfigField.fromJson(Map<dynamic, dynamic> raw) =>
      StremioConfigField(
        key: raw['key']?.toString() ?? '',
        type: raw['type']?.toString() ?? 'text',
        title: raw['title']?.toString(),
        defaultValue: raw['default']?.toString(),
        options: stringList(raw['options']),
        required: raw['required'] == true,
      );

  Map<String, dynamic> toJson() => {
        'key': key,
        'type': type,
        if (title != null) 'title': title,
        if (defaultValue != null) 'default': defaultValue,
        if (options.isNotEmpty) 'options': options,
        if (required) 'required': true,
      };
}

class StremioResource {
  final String name;
  final List<String>? types;
  final List<String>? idPrefixes;

  const StremioResource({
    required this.name,
    this.types,
    this.idPrefixes,
  });

  static StremioResource? parse(dynamic raw) {
    if (raw is String && raw.isNotEmpty) {
      return StremioResource(name: raw);
    }
    if (raw is Map && raw['name'] is String && (raw['name'] as String).isNotEmpty) {
      return StremioResource(
        name: raw['name'] as String,
        types: raw['types'] is List ? stringList(raw['types']) : null,
        idPrefixes:
            raw['idPrefixes'] is List ? stringList(raw['idPrefixes']) : null,
      );
    }
    return null;
  }
}

class StremioCatalog {
  final String id;
  final String type;
  final String name;
  final List<CatalogExtra> extras;

  const StremioCatalog({
    required this.id,
    required this.type,
    required this.name,
    this.extras = const [],
  });

  bool isEpgGuide(StremioBehaviorHints hints) =>
      hints.epgProvider &&
      type == 'tv' &&
      extras.any((e) => e.name == 'date');

  factory StremioCatalog.fromJson(Map<dynamic, dynamic> raw) {
    final extras = <CatalogExtra>[];
    if (raw['extra'] is List) {
      for (final entry in mapList(raw['extra'])) {
        final name = entry['name']?.toString() ?? '';
        if (name.isEmpty) continue;
        extras.add(
          CatalogExtra(
            name: name,
            isRequired: entry['isRequired'] == true,
            options: stringList(entry['options']),
            optionsLimit: int.tryParse('${entry['optionsLimit']}'),
          ),
        );
      }
    } else {
      // Legacy short catalog extra format (`extraSupported` / `extraRequired`).
      final required = stringList(raw['extraRequired']).toSet();
      final supported = {
        ...stringList(raw['extraSupported']),
        ...required,
      };
      for (final name in supported) {
        extras.add(
          CatalogExtra(
            name: name,
            isRequired: required.contains(name),
            options: name == 'genre' ? stringList(raw['genres']) : const [],
          ),
        );
      }
    }

    final id = raw['id']?.toString() ?? '';
    return StremioCatalog(
      id: id,
      type: raw['type']?.toString() ?? '',
      name: raw['name']?.toString() ?? id,
      extras: extras,
    );
  }

  CatalogDescriptor toDescriptor(
    String sourceId,
    StremioBehaviorHints hints,
  ) =>
      CatalogDescriptor(
        id: id,
        type: type,
        name: name,
        sourceId: sourceId,
        extras: extras,
        isEpgGuide: isEpgGuide(hints),
      );
}

class StremioManifest {
  final String id;
  final String name;
  final String version;
  final String? description;
  final String? logo;
  final String? background;
  final String? contactEmail;
  final List<String> types;
  final List<String>? idPrefixes;
  final List<StremioResource> resources;
  final List<StremioCatalog> catalogs;
  final List<StremioCatalog> addonCatalogs;
  final List<StremioConfigField> config;
  final StremioBehaviorHints behaviorHints;
  final Map<String, dynamic> raw;

  const StremioManifest({
    required this.id,
    required this.name,
    required this.version,
    this.description,
    this.logo,
    this.background,
    this.contactEmail,
    this.types = const [],
    this.idPrefixes,
    this.resources = const [],
    this.catalogs = const [],
    this.addonCatalogs = const [],
    this.config = const [],
    this.behaviorHints = const StremioBehaviorHints(),
    this.raw = const {},
  });

  factory StremioManifest.fromJson(Map<dynamic, dynamic> raw) {
    final id = raw['id'];
    final name = raw['name'];
    final version = raw['version'];
    if (id is! String || id.trim().isEmpty || name is! String || version == null) {
      throw const FormatException('Invalid Stremio manifest');
    }

    final resources = <StremioResource>[];
    if (raw['resources'] is List) {
      for (final entry in raw['resources'] as List) {
        final parsed = StremioResource.parse(entry);
        if (parsed != null) resources.add(parsed);
      }
    }

    final catalogs = [
      for (final entry in mapList(raw['catalogs']))
        if (entry['id'] != null && entry['type'] != null)
          StremioCatalog.fromJson(entry),
    ];
    final addonCatalogs = [
      for (final entry in mapList(raw['addonCatalogs']))
        if (entry['id'] != null && entry['type'] != null)
          StremioCatalog.fromJson(entry),
    ];
    final config = [
      for (final entry in mapList(raw['config']))
        if (entry['key'] is String && (entry['key'] as String).isNotEmpty)
          StremioConfigField.fromJson(entry),
    ];

    return StremioManifest(
      id: id,
      name: name,
      version: version.toString(),
      description: raw['description']?.toString(),
      logo: raw['logo']?.toString(),
      background: raw['background']?.toString(),
      contactEmail: raw['contactEmail']?.toString(),
      types: stringList(raw['types']),
      idPrefixes: raw['idPrefixes'] is List ? stringList(raw['idPrefixes']) : null,
      resources: resources,
      catalogs: catalogs,
      addonCatalogs: addonCatalogs,
      config: config,
      behaviorHints: StremioBehaviorHints.fromJson(raw['behaviorHints']),
      raw: Map<String, dynamic>.from(raw),
    );
  }

  /// All unique media types declared globally or on any individual resource.
  List<String> get allDeclaredTypes => {
        ...types,
        for (final resource in resources) ...?resource.types,
        for (final catalog in catalogs) catalog.type,
      }.toList();

  /// Matches `Stremio/stremio-core`'s `Manifest::is_resource_supported` rules:
  /// - `catalog` / `addon_catalog` validate against declared catalogs & extras.
  /// - Empty `types` matches NO type.
  /// - Empty or omitted `idPrefixes` matches ALL ids.
  bool isResourceSupported(
    String resourceName,
    String type,
    String id, {
    Map<String, String> extras = const {},
  }) {
    if (resourceName == 'catalog') {
      return catalogs.any(
        (c) => c.id == id && c.type == type && _extrasSupported(c, extras),
      );
    }
    if (resourceName == 'addon_catalog') {
      return addonCatalogs.any(
        (c) => c.id == id && c.type == type && _extrasSupported(c, extras),
      );
    }

    final resource = resources.where((r) => r.name == resourceName).firstOrNull;
    if (resource == null) return false;

    final allowedTypes = resource.types ?? types;
    if (!allowedTypes.contains(type)) return false;

    final prefixes = resource.idPrefixes ?? idPrefixes;
    if (prefixes == null || prefixes.isEmpty) return true;
    return prefixes.any(id.startsWith);
  }

  bool _extrasSupported(StremioCatalog catalog, Map<String, String> values) {
    final descriptor = catalog.toDescriptor('', behaviorHints);
    return descriptor.supportsExtras(values);
  }

  bool hasResource(String name) => resources.any((r) => r.name == name);

  SourceCapabilities toCapabilities() {
    final resourceTypes = <String, List<String>>{};
    final resourcePrefixes = <String, List<String>>{};
    for (final r in resources) {
      resourceTypes[r.name] = List<String>.from(r.types ?? types);
      final prefixes = r.idPrefixes ?? idPrefixes;
      if (prefixes != null) {
        resourcePrefixes[r.name] = List<String>.from(prefixes);
      }
    }

    final searchableTypes = {
      for (final c in catalogs)
        if (c.extras.any((e) => e.name == 'search')) c.type.toLowerCase(),
    }.toList();

    return SourceCapabilities(
      catalog: catalogs.isNotEmpty || hasResource('catalog'),
      search: searchableTypes.isNotEmpty,
      metadata: hasResource('meta'),
      streams: hasResource('stream'),
      subtitles: hasResource('subtitles'),
      addonCatalog: addonCatalogs.isNotEmpty || hasResource('addon_catalog'),
      directById: hasResource('stream') || hasResource('subtitles'),
      configurable: behaviorHints.configurable || config.isNotEmpty,
      configurationRequired: behaviorHints.configurationRequired,
      playerEvents: hasResource('player'),
      libraryEvents: hasResource('library'),
      p2p: behaviorHints.p2p,
      adult: behaviorHints.adult,
      supportedTypes: allDeclaredTypes,
      searchableTypes: searchableTypes,
      resourceTypes: resourceTypes,
      resourceIdPrefixes: resourcePrefixes,
    );
  }

  List<CatalogDescriptor> toCatalogDescriptors(String sourceId) =>
      [for (final c in catalogs) c.toDescriptor(sourceId, behaviorHints)];
}

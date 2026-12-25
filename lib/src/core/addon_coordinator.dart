import 'dart:async';
import 'dart:convert';

import '../models/extension_source.dart';
import '../models/media_models.dart';
import '../models/source_capabilities.dart';
import 'cancellation.dart';
import 'engine_contract.dart';
import 'logging.dart';
import 'storage.dart';

/// Result emitted for one source during progressive stream resolution.
class StreamResolutionBatch {
  final ExtensionSource source;
  final List<VideoStream> streams;
  final Object? error;

  const StreamResolutionBatch({
    required this.source,
    this.streams = const [],
    this.error,
  });

  bool get hasError => error != null;
}

/// Describes which capability checks apply to a source in a test workbench.
class CapabilityTestPlan {
  final bool runSearch;
  final bool runMetadata;
  final bool runStreamsDirect;
  final bool runSubtitlesDirect;

  const CapabilityTestPlan({
    required this.runSearch,
    required this.runMetadata,
    required this.runStreamsDirect,
    required this.runSubtitlesDirect,
  });

  factory CapabilityTestPlan.forSource(ExtensionSource source) {
    final caps = source.capabilities;
    return CapabilityTestPlan(
      runSearch: caps.search || caps.catalog,
      runMetadata: caps.metadata,
      runStreamsDirect: caps.directById && caps.streams,
      runSubtitlesDirect: caps.subtitles,
    );
  }
}

/// Counts returned by [AddonCoordinator.probeDirectCapabilities].
class DirectCapabilityProbeResult {
  final int streamCount;
  final int subtitleCount;

  const DirectCapabilityProbeResult({
    required this.streamCount,
    required this.subtitleCount,
  });
}

/// Coordinates cross-source addon operations so host apps stay thin:
/// progressive stream lookup, subtitle aggregation, catalog ref fetches,
/// capability test probes, and consent-gated activity event dispatch.
class AddonCoordinator {
  static const String defaultConsentStorageKey = 'framework.activity_consent';

  final ExtensionStorage _storage;
  final FrameworkLogger _logger;
  final Future<List<ExtensionSource>> Function() _loadSources;
  final ExtensionSession Function(ExtensionSource source) _openSession;
  final String _consentStorageKey;

  Set<String>? _consentedKeys;

  AddonCoordinator({
    required ExtensionStorage storage,
    required FrameworkLogger logger,
    required Future<List<ExtensionSource>> Function() loadSources,
    required ExtensionSession Function(ExtensionSource source) openSession,
    String consentStorageKey = defaultConsentStorageKey,
  })  : _storage = storage,
        _logger = logger,
        _loadSources = loadSources,
        _openSession = openSession,
        _consentStorageKey = consentStorageKey;

  Future<List<ExtensionSource>> _compatibleSources(
    String resource,
    MediaIdentity identity, {
    bool requireDirectById = false,
  }) async {
    final installed = await _loadSources();
    return installed.where((source) {
      if (!source.isEnabled) return false;
      final caps = source.capabilities;
      if (requireDirectById && !caps.directById) return false;
      return caps.supportsIdentity(resource, identity);
    }).toList();
  }

  /// Resolves streams concurrently with bounded parallelism and emits each
  /// source's batch as soon as it completes.
  Stream<StreamResolutionBatch> resolveStreamsProgressive(
    MediaIdentity identity, {
    List<ExtensionSource>? sources,
    int maxConcurrency = 4,
    Duration perSourceTimeout = const Duration(seconds: 25),
    CancellationToken? cancellationToken,
  }) {
    final controller = StreamController<StreamResolutionBatch>();
    final token = cancellationToken ?? CancellationToken();
    final limit = maxConcurrency < 1 ? 1 : maxConcurrency;

    unawaited(() async {
      List<ExtensionSource> targets;
      try {
        targets = sources ??
            await _compatibleSources(
              'stream',
              identity,
              requireDirectById: true,
            );
      } catch (e) {
        if (!controller.isClosed) {
          controller.addError(e);
          await controller.close();
        }
        return;
      }

      if (targets.isEmpty || token.isCancelled || controller.isClosed) {
        if (!controller.isClosed) await controller.close();
        return;
      }

      var nextIndex = 0;
      Future<void> runWorker() async {
        while (!controller.isClosed &&
            !token.isCancelled &&
            nextIndex < targets.length) {
          final source = targets[nextIndex++];
          final session = _openSession(source);
          try {
            final streams = await session
                .getStreamsForIdentity(identity, cancellationToken: token)
                .timeout(perSourceTimeout);
            if (!controller.isClosed && !token.isCancelled) {
              controller.add(
                StreamResolutionBatch(source: source, streams: streams),
              );
            }
          } catch (e) {
            _logger.debug(
              'Coordinator',
              'Stream lookup failed for "${source.name}": $e',
            );
            if (!controller.isClosed && !token.isCancelled) {
              controller.add(StreamResolutionBatch(source: source, error: e));
            }
          } finally {
            await session.dispose();
          }
        }
      }

      final workers = limit < targets.length ? limit : targets.length;
      await Future.wait([for (var i = 0; i < workers; i++) runWorker()]);
      if (!controller.isClosed) await controller.close();
    }());

    controller.onCancel = () => unawaited(token.cancel());
    return controller.stream;
  }

  /// Fetches and deduplicates external subtitles across compatible enabled sources.
  Future<List<MediaTrack>> resolveSubtitles(
    MediaIdentity identity, {
    List<ExtensionSource>? sources,
    Duration perSourceTimeout = const Duration(seconds: 12),
    CancellationToken? cancellationToken,
  }) async {
    final targets = sources ?? await _compatibleSources('subtitles', identity);
    if (targets.isEmpty) return const [];

    final batches = await Future.wait(
      targets.map((source) async {
        final session = _openSession(source);
        try {
          return await session
              .getSubtitles(identity, cancellationToken: cancellationToken)
              .timeout(perSourceTimeout);
        } catch (e) {
          _logger.debug(
            'Coordinator',
            'Subtitle lookup failed for "${source.name}": $e',
          );
          return const <MediaTrack>[];
        } finally {
          await session.dispose();
        }
      }),
    );

    final byUrl = <String, MediaTrack>{};
    for (final list in batches) {
      for (final track in list) {
        if (track.url.isNotEmpty) {
          byUrl.putIfAbsent(track.url, () => track);
        }
      }
    }
    return byUrl.values.toList();
  }

  /// Loads a page from a persisted [CatalogRef] (`sourceId|type|catalogId`).
  Future<MediaPage> fetchCatalogRef(
    CatalogRef ref, {
    int page = 1,
    Map<String, String> extras = const {},
    CancellationToken? cancellationToken,
  }) async {
    final installed = await _loadSources();
    final source = installed
        .where((s) => s.id == ref.sourceId && s.isEnabled)
        .firstOrNull;
    if (source == null) return const MediaPage(items: []);

    final session = _openSession(source);
    try {
      final catalogs = await session.getCatalogs();
      final descriptor = catalogs
          .where((c) => c.type == ref.type && c.id == ref.catalogId)
          .firstOrNull;
      if (descriptor == null) return const MediaPage(items: []);
      final effectiveExtras =
          extras.isNotEmpty ? extras : (descriptor.defaultBrowseExtras() ?? const {});
      return await session.getCatalog(
        descriptor,
        page: page,
        extras: effectiveExtras,
        cancellationToken: cancellationToken,
      );
    } finally {
      await session.dispose();
    }
  }

  /// Runs direct ID-based stream/subtitle checks based on [CapabilityTestPlan].
  Future<DirectCapabilityProbeResult> probeDirectCapabilities(
    ExtensionSource source,
    MediaIdentity identity, {
    CancellationToken? cancellationToken,
  }) async {
    final plan = CapabilityTestPlan.forSource(source);
    final session = _openSession(source);
    try {
      var streamCount = 0;
      var subtitleCount = 0;
      if (plan.runStreamsDirect) {
        final streams = await session.getStreamsForIdentity(
          identity,
          cancellationToken: cancellationToken,
        );
        streamCount = streams.length;
      }
      if (plan.runSubtitlesDirect) {
        final subtitles = await session.getSubtitles(
          identity,
          cancellationToken: cancellationToken,
        );
        subtitleCount = subtitles.length;
      }
      return DirectCapabilityProbeResult(
        streamCount: streamCount,
        subtitleCount: subtitleCount,
      );
    } finally {
      await session.dispose();
    }
  }

  /// Loads persisted source keys granted permission for activity events.
  Future<Set<String>> loadActivityConsentKeys() async {
    final cached = _consentedKeys;
    if (cached != null) return cached;
    final raw = await _storage.getString(_consentStorageKey);
    if (raw == null || raw.isEmpty) {
      return _consentedKeys = <String>{};
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return _consentedKeys = decoded.whereType<String>().toSet();
      }
    } catch (_) {}
    return _consentedKeys = <String>{};
  }

  Future<bool> hasActivityConsent(ExtensionSource source) async {
    final keys = await loadActivityConsentKeys();
    return keys.contains(source.uniqueKey);
  }

  Future<void> setActivityConsent(ExtensionSource source, bool granted) async {
    final keys = Set<String>.from(await loadActivityConsentKeys());
    if (granted) {
      keys.add(source.uniqueKey);
    } else {
      keys.remove(source.uniqueKey);
    }
    _consentedKeys = keys;
    if (keys.isEmpty) {
      await _storage.remove(_consentStorageKey);
    } else {
      await _storage.setString(_consentStorageKey, jsonEncode(keys.toList()));
    }
  }

  /// Dispatches a playback/library [event] only to explicitly consented sources
  /// that declare the matching capability and ID prefix.
  Future<void> dispatchActivityEvent(ActivityEvent event) async {
    final consented = await loadActivityConsentKeys();
    if (consented.isEmpty) return;

    final resource = event.isPlayerEvent ? 'player' : 'library';
    final installed = await _loadSources();
    final targets = installed.where((source) {
      if (!source.isEnabled) return false;
      if (!consented.contains(source.uniqueKey)) return false;
      return source.capabilities.supportsIdentity(resource, event.identity);
    });

    for (final source in targets) {
      unawaited(() async {
        final session = _openSession(source);
        try {
          await session.emitActivityEvent(event);
        } catch (e) {
          _logger.debug(
            'Coordinator',
            'Activity event failed for "${source.name}": $e',
          );
        } finally {
          await session.dispose();
        }
      }());
    }
  }

  void clearCache() {
    _consentedKeys = null;
  }
}

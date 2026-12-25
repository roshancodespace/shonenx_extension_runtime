/// Independent, modular, multi-engine Flutter extension framework.
library;

export 'src/addons/addon_contract.dart';
export 'src/addons/addon_manager.dart';
export 'src/addons/torrserver/torrserver_addon.dart';
export 'src/core/addon_coordinator.dart';
export 'src/core/cancellation.dart';
export 'src/core/engine_context.dart';
export 'src/core/engine_contract.dart';
export 'src/core/engine_registry.dart';
export 'src/core/errors.dart';
export 'src/core/extension_framework.dart';
export 'src/core/framework_config.dart';
export 'src/core/logging.dart';
export 'src/core/storage.dart';
export 'src/engines/aniyomi/aniyomi_engine.dart';
export 'src/engines/cloudstream/cloudstream_engine.dart';
export 'src/engines/kotatsu/kotatsu_engine.dart';
export 'src/engines/lnreader/lnreader_engine.dart';
export 'src/engines/mihon/mihon_engine.dart';
export 'src/engines/sora/sora_engine.dart';
export 'src/engines/stremio/stremio_engine.dart' show StremioEngine, normalizeAddonManifestUri, parseStremioStreams, parseStremioSubtitles, stremioConfigureUrl, stremioSourceId;
export 'src/engines/nuvio/nuvio_engine.dart' show NuvioEngine, AddonManifestKind, detectAddonManifestKind, normalizeNuvioManifestUri, parseNuvioStreams;
export 'src/models/extension_source.dart';
export 'src/models/media_models.dart';
export 'src/models/media_type.dart';
export 'src/models/source_capabilities.dart';
export 'src/runtime/contracts/runtime_provider.dart';
export 'src/runtime/contracts/runtime_registry.dart';
export 'src/runtime/java/android_host_transport.dart';
export 'src/runtime/java/ios_embedded_jvm_transport.dart';
export 'src/runtime/java/jre_provisioner.dart';
export 'src/runtime/java/jvm_runtime_provider.dart';
export 'src/runtime/java/jvm_sidecar_transport.dart';
export 'src/runtime/js/quickjs_runtime_provider.dart';
export 'src/services/network_session_manager.dart';
export 'src/services/tachiyomi_repo_parser.dart';


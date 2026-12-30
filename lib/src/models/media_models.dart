/// Publication or release status of a media entry.
enum MediaStatus {
  unknown,
  ongoing,
  completed,
  licensed,
  publishingFinished,
  cancelled,
  onHiatus,
}

/// Paginated list of [MediaItem]s returned by browse or search operations.
class MediaPage {
  final List<MediaItem> items;
  final bool hasNextPage;

  const MediaPage({
    required this.items,
    this.hasNextPage = false,
  });
}

/// Summary representation of an anime, manga, or video entry.
class MediaItem {
  final String url;
  final String title;
  final String? coverUrl;
  final String? description;
  final String? author;
  final String? artist;
  final List<String> genres;
  final MediaStatus status;
  final Map<String, dynamic> metadata;

  const MediaItem({
    required this.url,
    required this.title,
    this.coverUrl,
    this.description,
    this.author,
    this.artist,
    this.genres = const [],
    this.status = MediaStatus.unknown,
    this.metadata = const {},
  });

  Map<String, dynamic> toJson() => {
        'url': url,
        'title': title,
        if (coverUrl != null) 'thumbnail_url': coverUrl,
        if (description != null) 'description': description,
        if (author != null) 'author': author,
        if (artist != null) 'artist': artist,
        if (genres.isNotEmpty) 'genre': genres,
        'status': status.index,
        if (metadata.isNotEmpty) 'metadata': metadata,
      };
}

/// Full details and episode/chapter list for a media entry.
class MediaDetail {
  final MediaItem item;
  final List<MediaEpisode> episodes;

  const MediaDetail({
    required this.item,
    this.episodes = const [],
  });
}

/// Represents an episode (anime/video) or chapter (manga).
class MediaEpisode {
  final String url;
  final String name;
  final double? number;
  final int? season;
  final int? dateUpload;
  final String? scanlator;
  final String? description;
  final Map<String, dynamic> metadata;

  const MediaEpisode({
    required this.url,
    required this.name,
    this.number,
    this.season,
    this.dateUpload,
    this.scanlator,
    this.description,
    this.metadata = const {},
  });

  Map<String, dynamic> toJson() => {
        'url': url,
        'name': name,
        if (number != null) 'episode_number': number,
        if (season != null) 'season': season,
        if (dateUpload != null) 'date_upload': dateUpload,
        if (scanlator != null) 'scanlator': scanlator,
        if (description != null) 'description': description,
        if (metadata.isNotEmpty) 'metadata': metadata,
      };
}

/// A manga page image descriptor.
class PageImage {
  final int index;
  final String url;
  final String? imageUrl;
  final Map<String, String> headers;

  const PageImage({
    required this.index,
    required this.url,
    this.imageUrl,
    this.headers = const {},
  });

  /// Best resolved image URL for fetching.
  String get effectiveUrl =>
      (imageUrl != null && imageUrl!.isNotEmpty) ? imageUrl! : url;
}

/// Subtitle or audio track attached to a [VideoStream] or returned by a
/// subtitle provider.
class MediaTrack {
  final String url;
  final String label;
  final String? lang;
  final String? id;
  final Map<String, String> headers;

  const MediaTrack({
    required this.url,
    required this.label,
    this.lang,
    this.id,
    this.headers = const {},
  });
}

/// Transport classification for a [VideoStream].
enum StreamKind {
  http,
  hls,
  dash,
  torrent,
  youtube,
  external,
  archive,
  usenet,
  unknown,
}

/// A playable or external video stream returned by anime or video extensions.
class VideoStream {
  final String url;
  final String quality;
  final String? name;
  final String? title;
  final String? description;
  final Map<String, String> headers;
  final Map<String, String> responseHeaders;
  final List<MediaTrack> subtitles;
  final List<MediaTrack> audios;
  final StreamKind kind;
  final bool requiresProxy;
  final String? size;
  final String? language;
  final String? provider;
  final int? seeders;
  final int? peers;
  final String? infoHash;
  final int? fileIdx;
  final String? fileMustInclude;
  final String? bingeGroup;
  final List<String> countryWhitelist;
  final String? videoHash;
  final int? videoSize;
  final String? filename;
  final String? clearKeys;
  final String? externalUrl;
  final String? ytId;

  const VideoStream({
    required this.url,
    required this.quality,
    this.name,
    this.title,
    this.description,
    this.headers = const {},
    this.responseHeaders = const {},
    this.subtitles = const [],
    this.audios = const [],
    this.kind = StreamKind.http,
    this.requiresProxy = false,
    this.size,
    this.language,
    this.provider,
    this.seeders,
    this.peers,
    this.infoHash,
    this.fileIdx,
    this.fileMustInclude,
    this.bingeGroup,
    this.countryWhitelist = const [],
    this.videoHash,
    this.videoSize,
    this.filename,
    this.clearKeys,
    this.externalUrl,
    this.ytId,
  });

  /// Whether this stream can be handed to the built-in player (possibly via
  /// the local HTTP proxy or torrent companion addon).
  bool get isPlayableDirectly =>
      kind == StreamKind.http ||
      kind == StreamKind.hls ||
      kind == StreamKind.dash ||
      kind == StreamKind.torrent;
}

/// User-configurable extension preference descriptor.
class SourcePreference {
  final String key;
  final String title;
  final String? summary;
  final String type;
  final dynamic value;
  final dynamic defaultValue;
  final List<String> entries;
  final List<String> entryValues;
  final Map<String, dynamic> raw;

  const SourcePreference({
    required this.key,
    required this.title,
    required this.type,
    this.summary,
    this.value,
    this.defaultValue,
    this.entries = const [],
    this.entryValues = const [],
    this.raw = const {},
  });
}

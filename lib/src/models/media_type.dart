import 'dart:io';

/// Content categories supported by extension engines.
enum MediaType {
  anime,
  manga,
  novel,
  video;

  /// Source-management category; anime remains a valid stored media type.
  MediaType get sourceCategory => this == MediaType.anime ? MediaType.video : this;

  bool get isVideo => sourceCategory == MediaType.video;

  /// Human-readable label for UI display.
  String get label => switch (this) {
        MediaType.anime => 'Anime',
        MediaType.manga => 'Manga',
        MediaType.novel => 'Novel',
        MediaType.video => 'Video',
      };
}

/// Host operating systems targeted by engines and runtimes.
enum HostPlatform {
  android,
  ios,
  windows,
  linux,
  macos;

  /// Returns the [HostPlatform] for the current Dart VM process.
  static HostPlatform get current {
    if (Platform.isAndroid) return HostPlatform.android;
    if (Platform.isIOS) return HostPlatform.ios;
    if (Platform.isWindows) return HostPlatform.windows;
    if (Platform.isLinux) return HostPlatform.linux;
    if (Platform.isMacOS) return HostPlatform.macos;
    throw UnsupportedError('Unsupported operating system: ${Platform.operatingSystem}');
  }

  /// Whether this platform is a desktop operating system.
  bool get isDesktop =>
      this == HostPlatform.windows ||
      this == HostPlatform.linux ||
      this == HostPlatform.macos;
}


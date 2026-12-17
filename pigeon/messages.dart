import 'package:pigeon/pigeon.dart';

// This file is where you define the interface between Dart code and host
// platform code. After editing this file, run
//   dart run pigeon --input pigeon/messages.dart
// to re-generate all of the output files.
//
// If you add new platforms to your plugin, add the corresponding output
// options in the PigeonOptions below.
//
// To learn more about Pigeon, see https://pub.dev/packages/pigeon.

@ConfigurePigeon(
  PigeonOptions(
    dartPackageName: 'media_manager',
    dartOut: 'lib/src/messages.g.dart',
    kotlinOut:
        'android/src/main/kotlin/com/example/media_manager/Messages.g.kt',
    kotlinOptions: KotlinOptions(package: 'com.example.media_manager'),
    swiftOut: [
      'ios/media_manager/Sources/media_manager/Messages.g.swift',
      'macos/media_manager/Sources/media_manager/Messages.g.swift',
    ],
  ),
)
/// A single media file returned by the host platform.
///
/// This is the wire representation used by Pigeon; the public Dart model
/// (`MediaItem` in `lib/src/models/media_item.dart`) is mapped from it.
class MediaItemData {
  MediaItemData({
    required this.id,
    required this.uri,
    required this.name,
    required this.size,
    required this.dateModified,
    required this.mediaType,
    this.mimeType,
    this.path,
    required this.width,
    required this.height,
    required this.duration,
  });

  /// MediaStore row ID (Android), PHAsset media type (iOS) or file index
  /// (macOS). Negative for file-system fallback rows on Android.
  int id;

  /// `content://` URI on Android, `ph://` URI on iOS, absolute path on macOS.
  String uri;

  /// Display name including the file extension.
  String name;

  /// File size in bytes.
  int size;

  /// Last-modified timestamp in milliseconds since epoch.
  int dateModified;

  /// Raw platform media-type constant.
  int mediaType;

  /// MIME type string, e.g. `image/jpeg`. May be null.
  String? mimeType;

  /// Real file-system path when available. May be null.
  String? path;

  /// Image / video width in pixels (0 if unavailable).
  int width;

  /// Image / video height in pixels (0 if unavailable).
  int height;

  /// Audio / video duration in milliseconds (0 if unavailable).
  int duration;
}

/// A well-known public directory returned by `getDirectories`.
class DirectoryData {
  DirectoryData({required this.name, required this.path});

  /// Human-readable folder name, e.g. `DCIM` or `Downloads`.
  String name;

  /// Absolute folder path.
  String path;
}

/// One entry (file or sub-folder) returned by `getDirectoryContents`.
class DirectoryEntryData {
  DirectoryEntryData({
    required this.name,
    required this.path,
    required this.isDirectory,
    required this.size,
    required this.dateModified,
    required this.extension,
  });

  /// File or folder name.
  String name;

  /// Absolute path of the entry.
  String path;

  /// `true` for directories.
  bool isDirectory;

  /// Size in bytes (0 for directories).
  int size;

  /// Last-modified timestamp in milliseconds since epoch.
  int dateModified;

  /// Lowercase file extension without the dot, empty for directories.
  String extension;
}

/// Host API implemented by Android (Kotlin), iOS and macOS (Swift).
@HostApi()
abstract class MediaManagerPluginApi {
  /// Returns the system version of the host platform.
  String getPlatformVersion();

  // ─── Permissions ────────────────────────────────────────────────────────

  /// Returns `true` when the app already holds the required storage /
  /// media-read permission — no dialog is shown.
  bool hasStoragePermission();

  /// Returns `true` when the app can enumerate arbitrary folders on external
  /// storage (Android 11+ "All files access"). Always `true` on older Android,
  /// iOS and macOS.
  bool hasAllFilesAccess();

  /// Prompts the user for storage / media-read permission. Returns `true`
  /// when at least one relevant permission was granted.
  @async
  bool requestStoragePermission();

  /// Opens the system "All files access" settings page (Android 11+).
  /// No-op on iOS / macOS.
  void openAllFilesAccessSettings();

  // ─── Paginated media query ──────────────────────────────────────────────

  /// Returns one page of media items sorted newest-first.
  ///
  /// [type]       – `image` | `video` | `audio` | `document` | `archive` | `any`.
  /// [extensions] – optional extension filter, e.g. `['pdf', 'zip']`.
  /// [page]       – zero-based page index.
  /// [pageSize]   – number of items per page (clamped by the host).
  @async
  List<MediaItemData> getMediaPage(
    String type,
    List<String> extensions,
    int page,
    int pageSize,
  );

  /// Returns the total number of media items matching the filter.
  @async
  int getMediaCount(String type, List<String> extensions);

  // ─── Thumbnails ─────────────────────────────────────────────────────────

  /// Generates (or returns a cached) thumbnail and returns the absolute path
  /// to the on-disk JPEG, or `null` on failure.
  @async
  String? getThumbnail(
    String uriOrPath,
    int width,
    int height,
    int dateModified,
    String kind,
  );

  /// Deletes all cached thumbnail files from disk.
  @async
  void clearThumbnailCache();

  // ─── Directory helpers ──────────────────────────────────────────────────

  /// Returns well-known public directories on the device.
  @async
  List<DirectoryData> getDirectories();

  /// Returns a single page of entries inside [path].
  ///
  /// Entries are sorted directories-first, then alphabetically; hidden entries
  /// (names starting with a dot) are skipped.
  @async
  List<DirectoryEntryData> getDirectoryContents(
    String path,
    int page,
    int pageSize,
  );
}

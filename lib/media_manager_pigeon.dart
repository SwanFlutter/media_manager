import 'package:flutter/foundation.dart';

import 'media_manager_platform_interface.dart';
import 'src/messages.g.dart';

/// An implementation of [MediaManagerPlatform] that uses Pigeon, for
/// non-web platforms.
class PigeonMediaManager extends MediaManagerPlatform {
  /// Creates a new plugin implementation instance.
  PigeonMediaManager({@visibleForTesting MediaManagerPluginApi? api})
    : _hostApi = api ?? MediaManagerPluginApi();

  final MediaManagerPluginApi _hostApi;

  // ─── Platform ────────────────────────────────────────────────────────────

  @override
  Future<String?> getPlatformVersion() => _hostApi.getPlatformVersion();

  // ─── Permissions ─────────────────────────────────────────────────────────

  @override
  Future<bool> hasStoragePermission() => _hostApi.hasStoragePermission();

  @override
  Future<bool> hasAllFilesAccess() => _hostApi.hasAllFilesAccess();

  @override
  Future<bool> requestStoragePermission() =>
      _hostApi.requestStoragePermission();

  @override
  Future<void> openAllFilesAccessSettings() =>
      _hostApi.openAllFilesAccessSettings();

  // ─── Paginated media query ───────────────────────────────────────────────

  @override
  Future<List<MediaItem>> getMediaPage({
    MediaType type = MediaType.any,
    List<String> extensions = const [],
    int page = 0,
    int pageSize = 100,
  }) async {
    final raw = await _hostApi.getMediaPage(
      type.name,
      _normalizeExtensions(extensions),
      _safePage(page),
      pageSize.clamp(1, 500),
    );
    return raw.map(_toMediaItem).toList(growable: false);
  }

  @override
  Future<int> getMediaCount({
    MediaType type = MediaType.any,
    List<String> extensions = const [],
  }) async {
    return _hostApi.getMediaCount(type.name, _normalizeExtensions(extensions));
  }

  // ─── Thumbnails ───────────────────────────────────────────────────────────

  @override
  Future<String?> getThumbnail({
    required String uriOrPath,
    int width = 256,
    int? height,
    int dateModified = 0,
    String kind = 'image',
  }) {
    final safeWidth = width < 1 ? 256 : width;
    final safeHeight = (height == null || height < 1) ? safeWidth : height;
    return _hostApi.getThumbnail(
      uriOrPath,
      safeWidth,
      safeHeight,
      dateModified < 0 ? 0 : dateModified,
      kind,
    );
  }

  @override
  Future<void> clearThumbnailCache() => _hostApi.clearThumbnailCache();

  // ─── Directory helpers ───────────────────────────────────────────────────

  @override
  Future<List<Map<String, String>>> getDirectories() async {
    final dirs = await _hostApi.getDirectories();
    return dirs
        .map((d) => <String, String>{'name': d.name, 'path': d.path})
        .toList(growable: false);
  }

  @override
  Future<List<Map<String, dynamic>>> getDirectoryContents({
    required String path,
    int page = 0,
    int pageSize = 200,
  }) async {
    final entries = await _hostApi.getDirectoryContents(
      path,
      _safePage(page),
      pageSize.clamp(1, 1000),
    );
    return entries.map(_entryToMap).toList(growable: false);
  }

  // ─── Mapping helpers ─────────────────────────────────────────────────────

  static MediaItem _toMediaItem(MediaItemData d) => MediaItem(
    id: d.id,
    uri: d.uri,
    name: d.name,
    size: d.size,
    dateModified: d.dateModified,
    mediaType: d.mediaType,
    mimeType: d.mimeType,
    path: d.path,
    width: d.width,
    height: d.height,
    duration: d.duration,
  );

  static Map<String, dynamic> _entryToMap(DirectoryEntryData e) =>
      <String, dynamic>{
        'name': e.name,
        'path': e.path,
        'isDirectory': e.isDirectory,
        'size': e.size,
        'dateModified': e.dateModified,
        'extension': e.extension,
      };

  static int _safePage(int page) => page < 0 ? 0 : page;

  static List<String> _normalizeExtensions(List<String> extensions) {
    if (extensions.isEmpty) return const [];
    final out = <String>[];
    for (final raw in extensions) {
      final ext = raw.trim().toLowerCase().replaceFirst(RegExp(r'^\.+'), '');
      if (ext.isNotEmpty && !out.contains(ext)) out.add(ext);
    }
    return out;
  }
}

import FlutterMacOS
import AppKit
import AVFoundation
import UniformTypeIdentifiers

/// macOS host implementation for the `media_manager` Pigeon API.
public final class MediaManagerPlugin: NSObject, FlutterPlugin, MediaManagerPluginApi {

  // MARK: - State
  private let engine  = ThumbnailEngine()
  private let ioQueue = DispatchQueue(label: "mm.macos.io", qos: .userInitiated,
                                      attributes: .concurrent)

  // MARK: - Registration

  public static func register(with registrar: FlutterPluginRegistrar) {
    let instance = MediaManagerPlugin()
    MediaManagerPluginApiSetup.setUp(binaryMessenger: registrar.messenger, api: instance)
  }

  // MARK: - Platform

  func getPlatformVersion() throws -> String {
    return "macOS " + ProcessInfo.processInfo.operatingSystemVersionString
  }

  // MARK: - Permissions

  func hasStoragePermission() throws -> Bool {
    // macOS sandbox: assume access to the sandbox container is always available.
    return true
  }

  func hasAllFilesAccess() throws -> Bool {
    // macOS has no MANAGE_EXTERNAL_STORAGE concept.
    return true
  }

  func requestStoragePermission() async throws -> Bool {
    // Present NSOpenPanel to let the user grant access to a directory.
    return await MainActor.run {
      let panel = NSOpenPanel()
      panel.canChooseDirectories = true
      panel.canChooseFiles = false
      panel.allowsMultipleSelection = false
      panel.message = "Select a folder to grant media access"
      panel.prompt = "Grant Access"
      return panel.runModal() == .OK
    }
  }

  func openAllFilesAccessSettings() throws {
    // No MANAGE_ALL_FILES equivalent on macOS — no-op.
  }

  // MARK: - Paginated media query

  func getMediaPage(type: String, extensions: [String], page: Int64, pageSize: Int64)
    async throws -> [MediaItemData] {
    let root = FileManager.default.homeDirectoryForCurrentUser.path
    let safePage = max(0, Int(page))
    let safeSize = Int(max(1, min(pageSize, 500)))
    return try await runOnIO { () throws -> [MediaItemData] in
      do {
        return try self.scanMedia(root: root, type: type, extensions: extensions,
                                  page: safePage, pageSize: safeSize)
      } catch let error as PigeonError {
        throw error
      } catch {
        throw PigeonError(code: "QUERY_ERROR",
                          message: error.localizedDescription,
                          details: nil)
      }
    }
  }

  func getMediaCount(type: String, extensions: [String]) async throws -> Int64 {
    let root = FileManager.default.homeDirectoryForCurrentUser.path
    return try await runOnIO { () throws -> Int64 in
      do {
        return Int64(try self.countMedia(root: root, type: type, extensions: extensions))
      } catch let error as PigeonError {
        throw error
      } catch {
        throw PigeonError(code: "QUERY_ERROR",
                          message: error.localizedDescription,
                          details: nil)
      }
    }
  }

  // MARK: - Thumbnails

  func getThumbnail(uriOrPath: String, width: Int64, height: Int64,
                    dateModified: Int64, kind: String) async throws -> String? {
    guard !uriOrPath.isEmpty else {
      throw PigeonError(code: "INVALID_ARGUMENT", message: "uri/path required", details: nil)
    }
    let w = Int(max(1, min(width, 4096)))
    let h = Int(max(1, min(height, 4096)))
    let isVideo = kind == "video"
    let isAudio = kind == "audio"
    return await withCheckedContinuation { continuation in
      engine.thumbnail(uriOrPath: uriOrPath, width: w, height: h, stamp: dateModified,
                       isVideo: isVideo, isAudio: isAudio) { path in
        continuation.resume(returning: path)
      }
    }
  }

  func clearThumbnailCache() async throws {
    await runOnIOVoid { self.engine.clear() }
  }

  // MARK: - Directory helpers

  func getDirectories() async throws -> [DirectoryData] {
    return try await runOnIO { self.publicDirectories() }
  }

  func getDirectoryContents(path: String, page: Int64, pageSize: Int64)
    async throws -> [DirectoryEntryData] {
    let safePage = Int(max(0, page))
    let safeSize = Int(max(1, min(pageSize, 1000)))
    let target = normalizePath(path)
    return try await runOnIO { () throws -> [DirectoryEntryData] in
      do {
        return try self.listDir(path: target, page: safePage, pageSize: safeSize)
      } catch let error as PigeonError {
        throw error
      } catch {
        throw PigeonError(code: "FILE_ACCESS_ERROR",
                          message: error.localizedDescription,
                          details: nil)
      }
    }
  }

  // MARK: - Async helpers

  private func runOnIO<T>(_ work: @escaping () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
      ioQueue.async {
        do {
          continuation.resume(returning: try work())
        } catch {
          continuation.resume(throwing: error)
        }
      }
    }
  }

  private func runOnIOVoid(_ work: @escaping () -> Void) async {
    await withCheckedContinuation { continuation in
      ioQueue.async {
        work()
        continuation.resume()
      }
    }
  }

  // MARK: - Media scan (file-system based on macOS)

  private static let imageExts = Set(["jpg", "jpeg", "png", "gif", "bmp", "webp",
                                      "tiff", "tif", "heic", "heif", "avif", "raw", "cr2", "nef"])
  private static let videoExts = Set(["mp4", "mov", "m4v", "avi", "mkv", "wmv",
                                      "flv", "webm", "3gp", "mpg", "mpeg", "ts"])
  private static let audioExts = Set(["mp3", "wav", "m4a", "aac", "ogg", "flac",
                                      "opus", "aiff", "alac", "wma", "dsf"])
  private static let docExts   = Set(["pdf", "doc", "docx", "dot", "dotx", "docm", "txt", "rtf", "odt",
                                      "xls", "xlsx", "xlsm", "xlsb", "ppt", "pptx", "pptm", "ppsx",
                                      "pages", "numbers", "ods", "odp",
                                      "key", "epub", "md", "csv", "tsv", "json", "xml", "html", "htm",
                                      "log", "yaml", "yml", "ini", "cfg",
                                      "zip", "rar", "7z", "tar", "gz", "apk", "xapk", "apks", "ipa",
                                      "exe", "msi", "msix", "appx", "jar", "bat", "cmd", "ps1", "vbs", "sh",
                                      "iso", "img", "dmg", "vhd", "vhdx",
                                      "db", "sqlite", "sqlite3", "mdb", "accdb",
                                      "mobi", "azw3", "fb2", "cbz", "cbr"])
  private static let archiveExts = Set(["zip", "rar", "7z", "tar", "gz", "tgz", "bz2",
                                        "tbz2", "xz", "txz", "lz", "lzma", "zst", "tzst",
                                        "apk", "aab", "deb", "rpm", "jar", "war",
                                        "cbz", "cbr", "epub", "whl", "egg"])

  private func allowedExtensions(type: String, extra: [String]) -> Set<String>? {
    var base: Set<String>?
    switch type {
    case "image":    base = Self.imageExts
    case "video":    base = Self.videoExts
    case "audio":    base = Self.audioExts
    case "document": base = Self.docExts
    case "archive":  base = Self.archiveExts
    default:         base = nil    // nil = accept all
    }
    if extra.isEmpty { return base }
    let extras = Set(extra.map {
      $0.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        .lowercased()
    }.filter { !$0.isEmpty })
    if extras.isEmpty { return base }
    return base.map { $0.union(extras) } ?? extras
  }

  /// Recursively collects matching files (depth-limited), then paginates.
  private func scanMedia(root: String, type: String, extensions: [String],
                         page: Int, pageSize: Int) throws -> [MediaItemData] {
    let allowed = allowedExtensions(type: type, extra: extensions)
    var collected = [URL]()
    try walk(url: URL(fileURLWithPath: root), allowed: allowed,
             depth: 0, maxDepth: 8, out: &collected)

    // Sort newest-first by modification date.
    let sorted = collected.sorted {
      let d0 = (try? $0.resourceValues(forKeys: [.contentModificationDateKey])
        .contentModificationDate) ?? Date.distantPast
      let d1 = (try? $1.resourceValues(forKeys: [.contentModificationDateKey])
        .contentModificationDate) ?? Date.distantPast
      return d0 > d1
    }

    let from = page * pageSize
    guard from < sorted.count else { return [] }
    let slice = sorted[from ..< min(from + pageSize, sorted.count)]
    var index: Int64 = 0
    return slice.map { u -> MediaItemData in
      index += 1
      let rv       = try? u.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
      let size     = Int64(rv?.fileSize ?? 0)
      let modified = Int64((rv?.contentModificationDate?.timeIntervalSince1970 ?? 0) * 1000)
      let ext      = u.pathExtension.lowercased()
      return MediaItemData(
        id: index,
        uri: u.path,
        name: u.lastPathComponent,
        size: size,
        dateModified: modified,
        mediaType: Int64(mediaTypeInt(ext: ext)),
        mimeType: mimeType(for: ext),
        path: u.path,
        width: 0,
        height: 0,
        duration: 0
      )
    }
  }

  private func countMedia(root: String, type: String, extensions: [String]) throws -> Int {
    let allowed = allowedExtensions(type: type, extra: extensions)
    var collected = [URL]()
    try walk(url: URL(fileURLWithPath: root), allowed: allowed,
             depth: 0, maxDepth: 8, out: &collected)
    return collected.count
  }

  private func walk(url: URL, allowed: Set<String>?, depth: Int, maxDepth: Int,
                    out: inout [URL]) throws {
    guard depth <= maxDepth else { return }
    let fm = FileManager.default
    guard fm.isReadableFile(atPath: url.path) else { return }
    let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey]
    let contents = try fm.contentsOfDirectory(at: url,
                                              includingPropertiesForKeys: keys,
                                              options: [.skipsHiddenFiles])
    for item in contents {
      if item.lastPathComponent.hasPrefix(".") { continue }
      let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
      if isDir {
        try walk(url: item, allowed: allowed, depth: depth + 1,
                 maxDepth: maxDepth, out: &out)
      } else {
        let ext = item.pathExtension.lowercased()
        if allowed == nil || allowed!.contains(ext) {
          let sz = Int64((try? item.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
          if sz > 0 { out.append(item) }
        }
      }
    }
  }

  // MARK: - Directory helpers

  private func normalizePath(_ raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty {
      return FileManager.default.homeDirectoryForCurrentUser.path
    }
    var path = trimmed
    while path.count > 1 && path.hasSuffix("/") {
      path.removeLast()
    }
    return path
  }

  private func publicDirectories() -> [DirectoryData] {
    let fm   = FileManager.default
    let home = fm.homeDirectoryForCurrentUser
    let named: [(String, URL)] = [
      ("Home",      home),
      ("Desktop",   home.appendingPathComponent("Desktop")),
      ("Documents", home.appendingPathComponent("Documents")),
      ("Downloads", home.appendingPathComponent("Downloads")),
      ("Pictures",  home.appendingPathComponent("Pictures")),
      ("Movies",    home.appendingPathComponent("Movies")),
      ("Music",     home.appendingPathComponent("Music")),
    ]
    var seen = Set<String>()
    var out: [DirectoryData] = []
    for (name, url) in named {
      guard fm.fileExists(atPath: url.path) else { continue }
      let key = url.standardizedFileURL.path
      if seen.contains(key) { continue }
      seen.insert(key)
      out.append(DirectoryData(name: name, path: url.path))
    }
    return out
  }

  private func listDir(path: String, page: Int, pageSize: Int) throws -> [DirectoryEntryData] {
    let fm = FileManager.default
    let url = URL(fileURLWithPath: path)
    var isDir: ObjCBool = false
    guard fm.fileExists(atPath: path, isDirectory: &isDir) else {
      throw PigeonError(code: "FILE_ACCESS_ERROR", message: "Path not found: \(path)", details: nil)
    }
    guard isDir.boolValue else {
      throw PigeonError(code: "FILE_ACCESS_ERROR", message: "Not a directory: \(path)", details: nil)
    }

    let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isDirectoryKey]
    let contents = try fm.contentsOfDirectory(at: url,
                                              includingPropertiesForKeys: keys,
                                              options: [.skipsHiddenFiles])
      .filter { !$0.lastPathComponent.hasPrefix(".") }
    let sorted = contents.sorted {
      let d0 = (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
      let d1 = (try? $1.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
      if d0 != d1 { return d0 }
      let n0 = $0.lastPathComponent.lowercased()
      let n1 = $1.lastPathComponent.lowercased()
      if n0 != n1 { return n0 < n1 }
      return $0.lastPathComponent < $1.lastPathComponent
    }

    let from = page * pageSize
    guard from < sorted.count else { return [] }
    let slice = sorted[from ..< min(from + pageSize, sorted.count)]

    return slice.map { u -> DirectoryEntryData in
      let rv       = try? u.resourceValues(forKeys: Set(keys))
      let entryDir = rv?.isDirectory ?? false
      let size     = entryDir ? 0 : Int64(rv?.fileSize ?? 0)
      let modified = Int64((rv?.contentModificationDate?.timeIntervalSince1970 ?? 0) * 1000)
      return DirectoryEntryData(
        name: u.lastPathComponent,
        path: u.path,
        isDirectory: entryDir,
        size: size,
        dateModified: modified,
        extension: entryDir ? "" : u.pathExtension.lowercased()
      )
    }
  }

  // MARK: - Helpers

  /// Resolves a file extension to its preferred MIME type.
  /// Uses the UTType API on macOS 11+ for broad coverage, falls back to a
  /// small hard-coded table on older systems.
  private func mimeType(for ext: String) -> String? {
    guard !ext.isEmpty else { return nil }
    if #available(macOS 11, *) {
      return UTType(filenameExtension: ext)?.preferredMIMEType
    }
    // Fallback table for macOS 10.11 – 10.15
    let map: [String: String] = [
      "jpg": "image/jpeg", "jpeg": "image/jpeg", "png": "image/png",
      "gif": "image/gif", "webp": "image/webp", "bmp": "image/bmp",
      "tiff": "image/tiff", "tif": "image/tiff", "heic": "image/heic",
      "heif": "image/heic", "avif": "image/avif", "raw": "image/x-raw",
      "mp4": "video/mp4", "mov": "video/quicktime", "m4v": "video/x-m4v",
      "avi": "video/x-msvideo", "mkv": "video/x-matroska", "webm": "video/webm",
      "wmv": "video/x-ms-wmv", "flv": "video/x-flv", "3gp": "video/3gpp",
      "mpg": "video/mpeg", "mpeg": "video/mpeg", "ts": "video/mp2t",
      "mp3": "audio/mpeg", "wav": "audio/wav", "m4a": "audio/mp4",
      "aac": "audio/aac", "flac": "audio/flac", "ogg": "audio/ogg",
      "opus": "audio/opus", "aiff": "audio/aiff", "alac": "audio/alac",
      "wma": "audio/x-ms-wma", "dsf": "audio/x-dsf",
      "pdf": "application/pdf",
      "doc": "application/msword",
      "docx": "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
      "xls": "application/vnd.ms-excel",
      "xlsx": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
      "ppt": "application/vnd.ms-powerpoint",
      "pptx": "application/vnd.openxmlformats-officedocument.presentationml.presentation",
      "odt": "application/vnd.oasis.opendocument.text",
      "ods": "application/vnd.oasis.opendocument.spreadsheet",
      "odp": "application/vnd.oasis.opendocument.presentation",
      "txt": "text/plain", "html": "text/html", "htm": "text/html",
      "css": "text/css", "csv": "text/csv", "md": "text/markdown",
      "json": "application/json", "xml": "application/xml",
      "rtf": "application/rtf", "epub": "application/epub+zip",
      "zip": "application/zip", "rar": "application/x-rar-compressed",
      "7z": "application/x-7z-compressed", "tar": "application/x-tar",
      "gz": "application/gzip", "bz2": "application/x-bzip2",
      "xz": "application/x-xz", "tgz": "application/x-tar",
      "apk": "application/vnd.android.package-archive",
      "aab": "application/x-authorware-bin",
      "deb": "application/vnd.debian.binary-package",
      "rpm": "application/x-rpm", "jar": "application/java-archive",
      "war": "application/java-archive", "whl": "application/zip",
      "db": "application/x-sqlite3", "sqlite": "application/x-sqlite3",
      "sqlite3": "application/x-sqlite3",
    ]
    return map[ext]
  }

  /// Maps file extension to Android MediaStore.Files.FileColumns.MEDIA_TYPE constants.
  private func mediaTypeInt(ext: String) -> Int {
    if Self.imageExts.contains(ext) { return 1 }   // MEDIA_TYPE_IMAGE
    if Self.videoExts.contains(ext) { return 3 }   // MEDIA_TYPE_VIDEO
    if Self.audioExts.contains(ext) { return 2 }   // MEDIA_TYPE_AUDIO
    return 0                                        // MEDIA_TYPE_NONE
  }
}

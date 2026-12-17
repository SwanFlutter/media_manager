import Flutter
import UIKit
import Photos
import AVFoundation
import UniformTypeIdentifiers
import MobileCoreServices

/// iOS host implementation for the `media_manager` Pigeon API.
public final class MediaManagerPlugin: NSObject, FlutterPlugin, MediaManagerPluginApi {

  // MARK: - State
  private let engine  = ThumbnailEngine()
  private let ioQueue = DispatchQueue(label: "mm.ios.io", qos: .userInitiated,
                                      attributes: .concurrent)

  // MARK: - Registration

  public static func register(with registrar: FlutterPluginRegistrar) {
    let instance = MediaManagerPlugin()
    MediaManagerPluginApiSetup.setUp(binaryMessenger: registrar.messenger(), api: instance)
  }

  // MARK: - Platform

  func getPlatformVersion() throws -> String {
    return "iOS " + UIDevice.current.systemVersion
  }

  // MARK: - Permissions

  func hasStoragePermission() throws -> Bool {
    let status = authStatus()
    if #available(iOS 14, *) {
      return status == .authorized || status == .limited
    }
    return status == .authorized
  }

  func hasAllFilesAccess() throws -> Bool {
    // iOS has no MANAGE_EXTERNAL_STORAGE concept; sandbox scan always works.
    return true
  }

  func requestStoragePermission() async throws -> Bool {
    await withCheckedContinuation { continuation in
      if #available(iOS 14, *) {
        PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
          continuation.resume(returning: status == .authorized || status == .limited)
        }
      } else {
        PHPhotoLibrary.requestAuthorization { status in
          continuation.resume(returning: status == .authorized)
        }
      }
    }
  }

  func openAllFilesAccessSettings() throws {
    // No-op on iOS.
  }

  // MARK: - Paginated media query

  func getMediaPage(type: String, extensions: [String], page: Int64, pageSize: Int64)
    async throws -> [MediaItemData] {
    let safePage = max(0, Int(page))
    let safeSize = Int(max(1, min(pageSize, 500)))
    return try await runOnIO {
      self.queryPage(type: type, extensions: extensions, page: safePage, pageSize: safeSize)
    }
  }

  func getMediaCount(type: String, extensions: [String]) async throws -> Int64 {
    return try await runOnIO {
      Int64(self.queryCount(type: type, extensions: extensions))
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

  // MARK: - PHPhotoLibrary query

  /// Archive / document extensions resolved from the app sandbox on iOS
  /// (the Photos library never contains zips, APKs, code files, …).
  private static let archiveExts: Set<String> = [
    // Compressed archives
    "zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "tbz2",
    "xz", "txz", "lz", "lzma", "zst", "tzst",
    // App packages
    "ipa", "apk", "aab",
    // Linux/Unix packages
    "deb", "rpm",
    // Java archives
    "jar", "war",
    // Comic / eBook archives
    "cbz", "cbr", "epub", "mobi",
    // Python / misc
    "whl", "egg",
  ]

  private static let docExts: Set<String> = [
    // Office documents
    "pdf", "doc", "docx", "dot", "dotx", "docm",
    "xls", "xlsx", "xlsm", "xlsb",
    "ppt", "pptx", "pptm", "ppsx",
    // Apple iWork
    "pages", "numbers", "key",
    // OpenDocument
    "odt", "ods", "odp",
    // Plain text / markup
    "txt", "rtf", "md", "markdown", "csv", "tsv",
    "html", "htm", "xml", "json",
    "log", "yaml", "yml", "ini", "cfg",
    // eBooks
    "epub", "mobi", "azw3", "fb2",
    // Archives (documents tab also shows archives)
    "zip", "rar", "7z", "tar", "gz",
    // App packages
    "apk", "ipa", "xapk", "apks",
    // Windows / cross-platform executables and installers
    "exe", "msi", "msix", "appx", "jar",
    "bat", "cmd", "ps1", "vbs", "sh",
    // Disk images
    "iso", "img", "dmg", "vhd", "vhdx",
    // Databases
    "db", "sqlite", "sqlite3", "mdb", "accdb",
  ]

  private func authStatus() -> PHAuthorizationStatus {
    if #available(iOS 14, *) {
      return PHPhotoLibrary.authorizationStatus(for: .readWrite)
    }
    return PHPhotoLibrary.authorizationStatus()
  }

  private func normalizedExtensions(_ extensions: [String]) -> Set<String> {
    Set(extensions.map {
      $0.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        .lowercased()
    }.filter { !$0.isEmpty })
  }

  /// Returns paginated media items from the Photos library.
  /// Document / archive types (and custom extension filters) are resolved by
  /// scanning the app sandbox instead — the Photos library never holds zips,
  /// PDFs from Files.app, code files, etc.
  private func queryPage(type: String, extensions: [String],
                         page: Int, pageSize: Int) -> [MediaItemData] {
    let extsLower = normalizedExtensions(extensions)

    if type == "document" || type == "archive" || !extsLower.isEmpty {
      let allowed = allowedFileExts(type: type, extra: extsLower)
      let files = scanSandbox(allowed: allowed)
      let sorted = files.sorted {
        let d0 = (try? $0.resourceValues(forKeys: [.contentModificationDateKey])
          .contentModificationDate) ?? Date.distantPast
        let d1 = (try? $1.resourceValues(forKeys: [.contentModificationDateKey])
          .contentModificationDate) ?? Date.distantPast
        return d0 > d1
      }
      let from = page * pageSize
      guard from < sorted.count else { return [] }
      let slice = sorted[from ..< min(from + pageSize, sorted.count)]
      return slice.map { urlToItem($0) }
    }

    let opts = PHFetchOptions()
    opts.sortDescriptors = [NSSortDescriptor(key: "modificationDate", ascending: false)]

    let assets: PHFetchResult<PHAsset>
    switch type {
    case "image":
      assets = PHAsset.fetchAssets(with: .image, options: opts)
    case "video":
      assets = PHAsset.fetchAssets(with: .video, options: opts)
    case "audio":
      // Photos library has no audio; return empty.
      return []
    default:
      assets = PHAsset.fetchAssets(with: opts)
    }

    let total = assets.count
    let from = page * pageSize
    guard from < total else { return [] }
    let to = min(from + pageSize, total) - 1

    var out = [MediaItemData]()
    out.reserveCapacity(to - from + 1)
    assets.enumerateObjects(at: IndexSet(from...to), options: []) { asset, _, _ in
      out.append(self.assetToItem(asset))
    }
    return out
  }

  private func queryCount(type: String, extensions: [String]) -> Int {
    let extsLower = normalizedExtensions(extensions)

    if type == "document" || type == "archive" || !extsLower.isEmpty {
      return scanSandbox(allowed: allowedFileExts(type: type, extra: extsLower)).count
    }

    let opts = PHFetchOptions()
    switch type {
    case "image": return PHAsset.fetchAssets(with: .image, options: opts).count
    case "video": return PHAsset.fetchAssets(with: .video, options: opts).count
    case "audio": return 0
    default:      return PHAsset.fetchAssets(with: opts).count
    }
  }

  /// Extension allow-set for sandbox scanning (nil = accept every file).
  private func allowedFileExts(type: String, extra: Set<String>) -> Set<String>? {
    var base: Set<String>?
    switch type {
    case "document": base = Self.docExts
    case "archive":  base = Self.archiveExts
    default:         base = nil
    }
    if extra.isEmpty { return base }
    return base.map { $0.union(extra) } ?? extra
  }

  /// Walks the sandbox directories that can legitimately hold user files
  /// (Documents, Downloads, Caches, tmp) with a hidden-file skip.
  /// Budget caps the total entries visited to avoid blocking on huge sandboxes.
  private func scanSandbox(allowed: Set<String>?) -> [URL] {
    let fm = FileManager.default
    let dirs: [URL] = {
      var list: [URL] = []
      for d: FileManager.SearchPathDirectory in [
        .documentDirectory, .downloadsDirectory, .cachesDirectory
      ] {
        list += fm.urls(for: d, in: .userDomainMask)
      }
      list.append(fm.temporaryDirectory)
      return list
    }()
    var out = [URL]()
    var budget = 50_000          // max entries visited (not max results)
    for dir in dirs {
      guard let en = fm.enumerator(
        at: dir,
        includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey],
        options: [.skipsHiddenFiles, .skipsPackageDescendants]
      ) else { continue }
      for case let u as URL in en {
        guard budget > 0 else { return out }
        budget -= 1
        let rv = try? u.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
        if rv?.isDirectory == true { continue }
        guard let sz = rv?.fileSize, sz > 0 else { continue }
        let ext = u.pathExtension.lowercased()
        if allowed == nil || allowed!.contains(ext) {
          out.append(u)
        }
      }
    }
    return out
  }

  /// Maps a sandbox file URL into the Pigeon `MediaItemData` shape.
  private func urlToItem(_ url: URL) -> MediaItemData {
    let rv = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
    let ext = url.pathExtension.lowercased()
    return MediaItemData(
      id: 0,
      uri: url.path,
      name: url.lastPathComponent,
      size: Int64(rv?.fileSize ?? 0),
      dateModified: Int64((rv?.contentModificationDate?.timeIntervalSince1970 ?? 0) * 1000),
      mediaType: 0,
      mimeType: mimeFromFileExtension(ext),
      path: url.path,
      width: 0,
      height: 0,
      duration: 0
    )
  }

  private func mimeFromFileExtension(_ ext: String) -> String? {
    guard !ext.isEmpty else { return nil }
    if #available(iOS 14, *) {
      return UTType(filenameExtension: ext)?.preferredMIMEType
    }
    guard let mime = UTTypeCopyPreferredTagWithClass(ext as CFString,
                                                     kUTTagClassMIMEType)?
            .takeRetainedValue() else { return nil }
    return mime as String
  }

  private func assetToItem(_ asset: PHAsset) -> MediaItemData {
    let stamp = Int64((asset.modificationDate?.timeIntervalSince1970 ?? 0) * 1000)

    // Resolve MIME from the asset's UTI.
    var mimeType: String? = nil
    if let uti = asset.value(forKey: "uniformTypeIdentifier") as? String {
      mimeType = mimeTypeFromUTI(uti)
    }

    // Resolve display name: prefer the private "filename" KVC key (available on
    // most iOS versions), then fall back to the resource's preferred filename
    // from PHAssetResource, then to the localIdentifier last component.
    let name: String = {
      if let fn = asset.value(forKey: "filename") as? String, !fn.isEmpty {
        return fn
      }
      let resources = PHAssetResource.assetResources(for: asset)
      if let r = resources.first(where: {
        $0.type == .photo || $0.type == .video || $0.type == .audio ||
        $0.type == .fullSizePhoto || $0.type == .fullSizeVideo
      }) {
        let n = r.originalFilename
        if !n.isEmpty { return n }
      }
      if let r = resources.first {
        let n = r.originalFilename
        if !n.isEmpty { return n }
      }
      return asset.localIdentifier.components(separatedBy: "/").first ?? asset.localIdentifier
    }()

    return MediaItemData(
      id: 0,
      uri: "ph://\(asset.localIdentifier)",
      name: name,
      size: 0,                                // not cheaply available from PHAsset
      dateModified: stamp,
      mediaType: Int64(asset.mediaType.rawValue),
      mimeType: mimeType,
      path: nil,
      width: Int64(asset.pixelWidth),
      height: Int64(asset.pixelHeight),
      duration: Int64(asset.duration * 1000)
    )
  }

  /// Resolves a UTI to its preferred MIME type, supporting iOS 13 and later.
  private func mimeTypeFromUTI(_ uti: String) -> String? {
    if #available(iOS 14, *) {
      return UTType(uti)?.preferredMIMEType
    }
    guard let mime = UTTypeCopyPreferredTagWithClass(uti as CFString,
                                                     kUTTagClassMIMEType)?.takeRetainedValue() else {
      return nil
    }
    return mime as String
  }

  // MARK: - Directory helpers

  private func normalizePath(_ raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty {
      return FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].path
    }
    var path = trimmed
    while path.count > 1 && path.hasSuffix("/") {
      path.removeLast()
    }
    return path
  }

  private func publicDirectories() -> [DirectoryData] {
    let fm = FileManager.default
    let dirs: [(String, URL)] = [
      ("Documents", fm.urls(for: .documentDirectory, in: .userDomainMask)[0]),
      ("Downloads", fm.urls(for: .downloadsDirectory, in: .userDomainMask).first
        ?? fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Downloads", isDirectory: true)),
      ("Caches", fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]),
      ("tmp", fm.temporaryDirectory),
    ]
    var seen = Set<String>()
    var out: [DirectoryData] = []
    for (name, url) in dirs {
      let path = url.path
      let key = url.standardizedFileURL.path
      if seen.contains(key) { continue }
      if !fm.fileExists(atPath: path) { continue }
      seen.insert(key)
      out.append(DirectoryData(name: name, path: path))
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
      if d0 != d1 { return d0 }         // directories first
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
}

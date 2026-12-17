package com.example.media_manager

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.Settings
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.PluginRegistry
import kotlinx.coroutines.CancellableContinuation
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import java.io.File
import kotlin.coroutines.resume

/**
 * Android host implementation for the `media_manager` Pigeon API.
 *
 * Heavy work (MediaStore queries, file-system scans, thumbnail generation and
 * directory listings) runs on [Dispatchers.IO]; permission prompts are bridged
 * to a suspending call so Pigeon can await the user's answer.
 */
class MediaManagerPlugin :
    FlutterPlugin,
    ActivityAware,
    MediaManagerPluginApi,
    PluginRegistry.RequestPermissionsResultListener {

    private lateinit var appContext: Context
    private var activityBinding: ActivityPluginBinding? = null

    private val job = SupervisorJob()
    private val scope = CoroutineScope(job + Dispatchers.IO)

    private val scanner by lazy { MediaStoreScanner(appContext) }
    private val thumbs by lazy { ThumbnailEngine(appContext) }

    private var permissionContinuation: CancellableContinuation<Boolean>? = null

    // ─── FlutterPlugin lifecycle ──────────────────────────────────────────

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        appContext = binding.applicationContext
        MediaManagerPluginApi.setUp(binding.binaryMessenger, this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        MediaManagerPluginApi.setUp(binding.binaryMessenger, null)
        job.cancel()
    }

    // ─── ActivityAware ────────────────────────────────────────────────────

    override fun onAttachedToActivity(binding: ActivityPluginBinding) = bindActivity(binding)

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) =
        bindActivity(binding)

    override fun onDetachedFromActivity() = unbindActivity()

    override fun onDetachedFromActivityForConfigChanges() = unbindActivity()

    private fun bindActivity(binding: ActivityPluginBinding) {
        activityBinding?.removeRequestPermissionsResultListener(this)
        activityBinding = binding
        binding.addRequestPermissionsResultListener(this)
    }

    private fun unbindActivity() {
        activityBinding?.removeRequestPermissionsResultListener(this)
        activityBinding = null
    }

    // ─── Platform ─────────────────────────────────────────────────────────

    override fun getPlatformVersion(): String = "Android ${Build.VERSION.RELEASE}"

    // ─── Permissions ──────────────────────────────────────────────────────

    override fun hasStoragePermission(): Boolean {
        if (!::appContext.isInitialized) return false
        return hasPermission()
    }

    override fun hasAllFilesAccess(): Boolean =
        Build.VERSION.SDK_INT < Build.VERSION_CODES.R || Environment.isExternalStorageManager()

    override suspend fun requestStoragePermission(): Boolean {
        if (hasStoragePermission()) return true
        val binding = activityBinding
            ?: throw FlutterError("NO_ACTIVITY", "Activity unavailable", null)

        val perms = when {
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU -> arrayOf(
                Manifest.permission.READ_MEDIA_IMAGES,
                Manifest.permission.READ_MEDIA_VIDEO,
                Manifest.permission.READ_MEDIA_AUDIO
            )
            else -> arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE)
        }

        return suspendCancellableCoroutine { cont ->
            // If another prompt is still pending, settle it as denied so its
            // caller never hangs and the continuation slot stays single-use.
            permissionContinuation?.let { previous ->
                if (previous.isActive) previous.resume(false)
            }
            permissionContinuation = cont
            cont.invokeOnCancellation {
                if (permissionContinuation === cont) permissionContinuation = null
            }
            ActivityCompat.requestPermissions(binding.activity, perms, REQ_CODE)
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ): Boolean {
        if (requestCode != REQ_CODE) return false
        val cont = permissionContinuation ?: return true
        permissionContinuation = null
        val granted = grantResults.isNotEmpty() &&
            grantResults.any { it == PackageManager.PERMISSION_GRANTED }
        if (cont.isActive) cont.resume(granted)
        return true
    }

    override fun openAllFilesAccessSettings() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return
        val activity = activityBinding?.activity
        val appIntent = Intent(
            Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
            Uri.parse("package:${appContext.packageName}")
        )
        val genericIntent = Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION)
        runCatching {
            startSettings(activity, appIntent)
        }.onFailure {
            runCatching { startSettings(activity, genericIntent) }
        }
    }

    private fun startSettings(activity: android.app.Activity?, intent: Intent) {
        if (activity != null) {
            activity.startActivity(intent)
        } else {
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            appContext.startActivity(intent)
        }
    }

    // ─── Paginated media query ────────────────────────────────────────────

    override suspend fun getMediaPage(
        type: String,
        extensions: List<String>,
        page: Long,
        pageSize: Long
    ): List<MediaItemData> {
        val safePage = if (page < 0L) 0L else page
        val safeSize = pageSize.coerceIn(1L, 500L).toInt()
        val offset = (safePage * safeSize).coerceAtMost(Int.MAX_VALUE.toLong()).toInt()
        val exts = normalizeExtensions(extensions)

        return withContext(Dispatchers.IO) {
            try {
                scanner.queryPage(parseType(type), exts, offset, safeSize, null)
                    .map { it.toMediaItemData() }
            } catch (t: Throwable) {
                throw FlutterError("QUERY_ERROR", t.message ?: "Query failed", null)
            }
        }
    }

    override suspend fun getMediaCount(type: String, extensions: List<String>): Long {
        val exts = normalizeExtensions(extensions)
        return withContext(Dispatchers.IO) {
            try {
                scanner.count(parseType(type), exts, null).toLong()
            } catch (t: Throwable) {
                throw FlutterError("QUERY_ERROR", t.message ?: "Query failed", null)
            }
        }
    }

    // ─── Thumbnails ───────────────────────────────────────────────────────

    override suspend fun getThumbnail(
        uriOrPath: String,
        width: Long,
        height: Long,
        dateModified: Long,
        kind: String
    ): String? {
        if (uriOrPath.isBlank()) {
            throw FlutterError("INVALID_ARGUMENT", "uri/path required", null)
        }
        val w = width.coerceIn(1L, 4096L).toInt()
        val h = height.coerceIn(1L, 4096L).toInt()
        return withContext(Dispatchers.IO) {
            thumbs.thumbnail(
                this@MediaManagerPlugin.scope,
                uriOrPath,
                w,
                h,
                dateModified,
                isVideo = kind == "video",
                isAudio = kind == "audio"
            )
        }
    }

    override suspend fun clearThumbnailCache() {
        withContext(Dispatchers.IO) { thumbs.clear() }
    }

    // ─── Directory helpers ────────────────────────────────────────────────

    override suspend fun getDirectories(): List<DirectoryData> =
        withContext(Dispatchers.IO) { publicDirectories() }

    override suspend fun getDirectoryContents(
        path: String,
        page: Long,
        pageSize: Long
    ): List<DirectoryEntryData> {
        val target = normalizePath(path)
        val safePage = if (page < 0L) 0L else page
        val safeSize = pageSize.coerceIn(1L, 1000L).toInt()
        return withContext(Dispatchers.IO) {
            try {
                listDir(target, safePage, safeSize)
            } catch (t: Throwable) {
                throw FlutterError(
                    "FILE_ACCESS_ERROR",
                    t.message ?: "Cannot read directory: $target",
                    null
                )
            }
        }
    }

    // ─── Directory helpers (implementation) ───────────────────────────────

    /**
     * Shared directory contract used by every platform:
     * - hidden entries (names starting with ".") are skipped
     * - directories come first, then files, both sorted case-insensitively
     * - `size` is 0 for directories and `extension` is empty for directories
     */
    private fun listDir(path: String, page: Long, size: Int): List<DirectoryEntryData> {
        val dir = File(path)
        if (!dir.exists()) throw IllegalArgumentException("Path not found: $path")
        if (!dir.isDirectory) throw IllegalArgumentException("Not a directory: $path")

        val all = (dir.listFiles() ?: emptyArray())
            .filterNot { it.name.startsWith(".") }
            .sortedWith(
                compareByDescending<File> { it.isDirectory }
                    .thenBy { it.name.lowercase() }
                    .thenBy { it.name }
            )

        val from = page * size
        if (from >= all.size) return emptyList()
        val to = minOf(from + size, all.size.toLong()).toInt()
        return all.subList(from.toInt(), to).map { f ->
            val isDir = f.isDirectory
            DirectoryEntryData(
                name = f.name,
                path = f.absolutePath,
                isDirectory = isDir,
                size = if (isDir) 0L else f.length(),
                dateModified = f.lastModified(),
                extension = if (isDir) "" else f.extension.lowercase()
            )
        }
    }

    private fun publicDirectories(): List<DirectoryData> {
        val out = LinkedHashMap<String, DirectoryData>()

        fun add(name: String, path: String?) {
            if (path.isNullOrBlank()) return
            val file = File(path)
            if (!file.isDirectory) return
            val key = runCatching { file.canonicalPath }.getOrDefault(file.absolutePath)
            if (!out.containsKey(key)) {
                out[key] = DirectoryData(name = name, path = file.absolutePath)
            }
        }

        // Storage root first, then the well-known public folders that exist.
        runCatching { Environment.getExternalStorageDirectory()?.absolutePath }
            .getOrNull()?.let { add("Internal Storage", it) }

        val publicDirs = listOf(
            Environment.DIRECTORY_DCIM,
            Environment.DIRECTORY_PICTURES,
            Environment.DIRECTORY_MOVIES,
            Environment.DIRECTORY_MUSIC,
            Environment.DIRECTORY_DOWNLOADS,
            Environment.DIRECTORY_DOCUMENTS
        )
        for (type in publicDirs) {
            @Suppress("DEPRECATION")
            val path = runCatching { Environment.getExternalStoragePublicDirectory(type)?.absolutePath }
                .getOrNull()
            add(type, path)
        }
        return out.values.toList()
    }

    private fun normalizePath(raw: String): String {
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) {
            @Suppress("DEPRECATION")
            return Environment.getExternalStorageDirectory()?.absolutePath ?: "/"
        }
        // Strip redundant trailing separators, but keep the root "/".
        return if (trimmed.length > 1) trimmed.trimEnd('/', '\\') else trimmed
    }

    // ─── Mapping / permission helpers ─────────────────────────────────────

    private fun parseType(s: String): MediaStoreScanner.Type = when (s) {
        "image" -> MediaStoreScanner.Type.IMAGE
        "video" -> MediaStoreScanner.Type.VIDEO
        "audio" -> MediaStoreScanner.Type.AUDIO
        "document" -> MediaStoreScanner.Type.DOCUMENT
        "archive" -> MediaStoreScanner.Type.ARCHIVE
        else -> MediaStoreScanner.Type.ANY
    }

    private fun normalizeExtensions(extensions: List<String>): List<String> =
        extensions
            .map { it.trim().lowercase().trimStart('.') }
            .filter { it.isNotEmpty() }
            .distinct()

    private fun Map<String, Any?>.toMediaItemData(): MediaItemData = MediaItemData(
        id = (this["id"] as? Number)?.toLong() ?: 0L,
        uri = this["uri"] as? String ?: "",
        name = this["name"] as? String ?: "",
        size = (this["size"] as? Number)?.toLong() ?: 0L,
        dateModified = (this["dateModified"] as? Number)?.toLong() ?: 0L,
        mediaType = (this["mediaType"] as? Number)?.toLong() ?: 0L,
        mimeType = this["mimeType"] as? String,
        path = this["path"] as? String,
        width = (this["width"] as? Number)?.toLong() ?: 0L,
        height = (this["height"] as? Number)?.toLong() ?: 0L,
        duration = (this["duration"] as? Number)?.toLong() ?: 0L
    )

    private fun hasPermission(): Boolean = when {
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU ->
            listOf(
                Manifest.permission.READ_MEDIA_IMAGES,
                Manifest.permission.READ_MEDIA_VIDEO,
                Manifest.permission.READ_MEDIA_AUDIO
            ).any { ContextCompat.checkSelfPermission(appContext, it) == PackageManager.PERMISSION_GRANTED }

        Build.VERSION.SDK_INT >= Build.VERSION_CODES.R ->
            Environment.isExternalStorageManager() ||
                ContextCompat.checkSelfPermission(
                    appContext,
                    Manifest.permission.READ_EXTERNAL_STORAGE
                ) == PackageManager.PERMISSION_GRANTED

        else ->
            ContextCompat.checkSelfPermission(
                appContext,
                Manifest.permission.READ_EXTERNAL_STORAGE
            ) == PackageManager.PERMISSION_GRANTED
    }

    companion object {
        private const val REQ_CODE = 9713
    }
}

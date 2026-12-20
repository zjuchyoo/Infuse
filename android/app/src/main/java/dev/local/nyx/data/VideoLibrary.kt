package dev.local.nyx.data

import android.Manifest
import android.app.RecoverableSecurityException
import android.content.ContentUris
import android.content.ContentValues
import android.content.Context
import android.content.IntentSender
import android.content.pm.PackageManager
import android.database.Cursor
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.provider.OpenableColumns
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.core.content.ContextCompat
import dev.local.nyx.core.ImportNaming
import dev.local.nyx.core.LibraryArrange
import dev.local.nyx.core.ThumbnailKey
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.io.File

/** 媒体库权限：全部、只有用户挑过的一部分（安卓 14 起）、没有。 */
enum class MediaAccess { FULL, PARTIAL, DENIED }

/**
 * 视频清单：系统媒体库里的全部视频（相当于 iOS 的「相册」）+ 用户添加的文件夹。
 * 添加的文件夹里的视频要自己读时长和尺寸，读过的记在 filesDir/folder-meta.json，下次不用再读。
 */
class VideoLibrary(
    private val context: Context,
    private val folders: AddedFolders,
) {
    var items by mutableStateOf<List<VideoItem>>(emptyList())
        private set
    var isLoading by mutableStateOf(false)
        private set
    var access by mutableStateOf(MediaAccess.DENIED)
        private set
    var mediaCount by mutableStateOf(0)
        private set
    var folderCount by mutableStateOf(0)
        private set

    private val reloadLock = Mutex()
    private val metaFile = File(context.filesDir, "folder-meta.json")

    fun refreshAccess() {
        access = currentAccess()
    }

    private fun currentAccess(): MediaAccess {
        fun granted(permission: String) =
            ContextCompat.checkSelfPermission(context, permission) == PackageManager.PERMISSION_GRANTED
        return when {
            Build.VERSION.SDK_INT >= 33 && granted(Manifest.permission.READ_MEDIA_VIDEO) -> MediaAccess.FULL
            Build.VERSION.SDK_INT >= 34 && granted(Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED) -> MediaAccess.PARTIAL
            Build.VERSION.SDK_INT < 33 && granted(Manifest.permission.READ_EXTERNAL_STORAGE) -> MediaAccess.FULL
            else -> MediaAccess.DENIED
        }
    }

    suspend fun reload() {
        reloadLock.withLock {
            isLoading = true
            access = currentAccess()
            val result = withContext(Dispatchers.IO) {
                val media = if (access != MediaAccess.DENIED) runCatching { queryMedia() }.getOrDefault(emptyList()) else emptyList()
                val known = media.mapNotNull { it.second }.toHashSet()
                val folderItems = runCatching { scanFolders(known) }.getOrDefault(emptyList())
                media.map { it.first } to folderItems
            }
            mediaCount = result.first.size
            folderCount = result.second.size
            items = result.first + result.second
            isLoading = false
        }
    }

    fun find(id: String): VideoItem? = items.firstOrNull { it.id == id }

    // MARK: - 媒体库

    /** 返回视频和它在存储里的位置（「primary:Movies/x.mp4」，用来去掉和添加的文件夹重复的）。 */
    private fun queryMedia(): List<Pair<VideoItem, String?>> {
        val collection = if (Build.VERSION.SDK_INT >= 29) {
            MediaStore.Video.Media.getContentUri(MediaStore.VOLUME_EXTERNAL)
        } else {
            MediaStore.Video.Media.EXTERNAL_CONTENT_URI
        }
        val columns = mutableListOf(
            MediaStore.Video.Media._ID,
            MediaStore.Video.Media.DISPLAY_NAME,
            MediaStore.Video.Media.DURATION,
            MediaStore.Video.Media.SIZE,
            MediaStore.Video.Media.WIDTH,
            MediaStore.Video.Media.HEIGHT,
            MediaStore.Video.Media.DATE_ADDED,
            MediaStore.Video.Media.MIME_TYPE,
            MediaStore.Video.Media.BUCKET_DISPLAY_NAME,
        )
        if (Build.VERSION.SDK_INT >= 29) {
            columns += MediaStore.Video.Media.RELATIVE_PATH
            columns += MediaStore.Video.Media.ORIENTATION
            columns += MediaStore.Video.Media.VOLUME_NAME
        }
        val result = mutableListOf<Pair<VideoItem, String?>>()
        context.contentResolver.query(collection, columns.toTypedArray(), null, null, null)?.use { c ->
            while (c.moveToNext()) {
                val id = c.long(MediaStore.Video.Media._ID)
                val name = c.string(MediaStore.Video.Media.DISPLAY_NAME) ?: "视频 $id"
                var width = c.int(MediaStore.Video.Media.WIDTH)
                var height = c.int(MediaStore.Video.Media.HEIGHT)
                val orientation = if (Build.VERSION.SDK_INT >= 29) c.int(MediaStore.Video.Media.ORIENTATION) else 0
                if (orientation == 90 || orientation == 270) {
                    val w = width; width = height; height = w
                }
                val relative = if (Build.VERSION.SDK_INT >= 29) c.string(MediaStore.Video.Media.RELATIVE_PATH) else null
                val volume = if (Build.VERSION.SDK_INT >= 29) c.string(MediaStore.Video.Media.VOLUME_NAME) else null
                val location = relative?.trimEnd('/') ?: c.string(MediaStore.Video.Media.BUCKET_DISPLAY_NAME)
                val item = VideoItem(
                    id = "ms:$id",
                    uri = ContentUris.withAppendedId(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, id),
                    fileName = name,
                    duration = c.long(MediaStore.Video.Media.DURATION) / 1000.0,
                    width = width,
                    height = height,
                    size = c.long(MediaStore.Video.Media.SIZE),
                    added = c.long(MediaStore.Video.Media.DATE_ADDED) * 1000,
                    source = VideoSource.MEDIA,
                    location = location,
                    mimeType = c.string(MediaStore.Video.Media.MIME_TYPE),
                )
                val key = if (relative != null && (volume == null || volume == MediaStore.VOLUME_EXTERNAL_PRIMARY)) {
                    "primary:$relative$name"
                } else null
                result += item to key
            }
        }
        return result
    }

    // MARK: - 添加的文件夹

    private fun scanFolders(knownMedia: Set<String>): List<VideoItem> {
        val list = folders.folders
        if (list.isEmpty()) return emptyList()
        val cache = loadMeta()
        var cacheChanged = false
        val result = mutableListOf<VideoItem>()
        for (folder in list) {
            val rootId = runCatching { DocumentsContract.getTreeDocumentId(folder.uri) }.getOrNull() ?: continue
            val files = mutableListOf<FolderFile>()
            runCatching { walk(folder.uri, rootId, "", files, depth = 0) }
            for (file in files) {
                if (file.documentId in knownMedia) continue
                val metaKey = "${file.uri}|${file.size}|${file.modified}"
                var meta = cache.optJSONObject(metaKey)
                if (meta == null) {
                    meta = readMeta(file.uri)
                    cache.put(metaKey, meta)
                    cacheChanged = true
                }
                result += VideoItem(
                    id = "folder:${folder.id}/${file.relativePath}",
                    uri = file.uri,
                    fileName = file.name,
                    duration = meta.optDouble("d", 0.0),
                    width = meta.optInt("w", 0),
                    height = meta.optInt("h", 0),
                    size = file.size,
                    added = file.modified,
                    source = VideoSource.FOLDER,
                    location = folder.name + file.relativePath.substringBeforeLast('/', "").let { if (it.isEmpty()) "" else "/$it" },
                    mimeType = file.mime,
                )
            }
        }
        if (cacheChanged) runCatching { metaFile.writeText(cache.toString()) }
        return result
    }

    private data class FolderFile(
        val uri: Uri, val documentId: String, val name: String, val relativePath: String,
        val size: Long, val modified: Long, val mime: String?,
    )

    private fun walk(tree: Uri, parentId: String, prefix: String, out: MutableList<FolderFile>, depth: Int) {
        if (depth > 12) return
        val children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, parentId)
        val columns = arrayOf(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_MIME_TYPE,
            DocumentsContract.Document.COLUMN_SIZE,
            DocumentsContract.Document.COLUMN_LAST_MODIFIED,
        )
        val subfolders = mutableListOf<Pair<String, String>>()
        context.contentResolver.query(children, columns, null, null, null)?.use { c ->
            while (c.moveToNext()) {
                val docId = c.getString(0) ?: continue
                val name = c.getString(1) ?: continue
                val mime = c.getString(2)
                if (name.startsWith(".")) continue
                if (mime == DocumentsContract.Document.MIME_TYPE_DIR) {
                    subfolders += docId to name
                } else if (isVideo(name, mime)) {
                    out += FolderFile(
                        uri = DocumentsContract.buildDocumentUriUsingTree(tree, docId),
                        documentId = docId,
                        name = name,
                        relativePath = prefix + name,
                        size = if (c.isNull(3)) 0 else c.getLong(3),
                        modified = if (c.isNull(4)) 0 else c.getLong(4),
                        mime = mime,
                    )
                }
            }
        }
        for ((id, name) in subfolders) walk(tree, id, "$prefix$name/", out, depth + 1)
    }

    private fun isVideo(name: String, mime: String?): Boolean {
        if (mime != null && mime.startsWith("video/")) return true
        val ext = name.substringAfterLast('.', "").lowercase()
        return ext in setOf("mp4", "m4v", "mov", "mkv", "webm", "3gp", "ts", "avi")
    }

    private fun loadMeta(): JSONObject = runCatching {
        if (metaFile.exists()) JSONObject(metaFile.readText()) else JSONObject()
    }.getOrDefault(JSONObject())

    private fun readMeta(uri: Uri): JSONObject {
        val meta = JSONObject()
        val retriever = MediaMetadataRetriever()
        try {
            retriever.setDataSource(context, uri)
            val duration = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0
            var w = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)?.toIntOrNull() ?: 0
            var h = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)?.toIntOrNull() ?: 0
            val rotation = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)?.toIntOrNull() ?: 0
            if (rotation == 90 || rotation == 270) {
                val t = w; w = h; h = t
            }
            meta.put("d", duration / 1000.0).put("w", w).put("h", h)
        } catch (_: Exception) {
            meta.put("d", 0.0).put("w", 0).put("h", 0)
        } finally {
            runCatching { retriever.release() }
        }
        return meta
    }

    // MARK: - 删除

    /** 安卓 11 起：媒体库的视频移到系统回收站（系统会再问一次）。 */
    fun trashRequest(media: List<VideoItem>): IntentSender? {
        if (media.isEmpty() || Build.VERSION.SDK_INT < 30) return null
        return MediaStore.createTrashRequest(context.contentResolver, media.map { it.uri }, true).intentSender
    }

    /**
     * 安卓 8～10：直接删媒体库的视频。安卓 10 上删别的 App 存的视频会要用户确认，返回确认用的 IntentSender。
     * 返回 (没删掉的名字, 要确认的)。
     */
    fun deleteMediaDirectly(media: List<VideoItem>): Pair<List<String>, IntentSender?> {
        val failed = mutableListOf<String>()
        for (item in media) {
            try {
                context.contentResolver.delete(item.uri, null, null)
            } catch (e: SecurityException) {
                if (Build.VERSION.SDK_INT >= 29 && e is RecoverableSecurityException) {
                    return failed to e.userAction.actionIntent.intentSender
                }
                failed += item.title
            } catch (_: Exception) {
                failed += item.title
            }
        }
        return failed to null
    }

    /** 添加的文件夹里的视频：直接删文件。返回没删掉的名字。 */
    fun deleteFolderFiles(files: List<VideoItem>): List<String> {
        val failed = mutableListOf<String>()
        for (item in files) {
            val ok = runCatching { DocumentsContract.deleteDocument(context.contentResolver, item.uri) }.getOrDefault(false)
            if (!ok) failed += item.title
        }
        return failed
    }

    // MARK: - 分享进来

    /**
     * 别的 App「打开方式 / 分享」进来的视频。媒体库里本来就有的直接用；
     * 否则存进「Movies/Nyx」（同名同大小的直接用已有的），存好返回媒体库里的那个视频。
     * 安卓 9 及以下不复制，直接返回一个临时的视频（照样能播、能记进度）。
     */
    suspend fun importShared(uri: Uri): VideoItem? = withContext(Dispatchers.IO) {
        val resolver = context.contentResolver
        if (uri.authority == MediaStore.AUTHORITY) {
            val mediaId = runCatching { ContentUris.parseId(uri) }.getOrNull()
            if (mediaId != null && mediaId >= 0) {
                reload()
                find("ms:$mediaId")?.let { return@withContext it }
            }
        }
        var name = "视频.mp4"
        var size = 0L
        runCatching {
            resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use { c ->
                if (c.moveToFirst()) {
                    c.getString(0)?.let { name = it }
                    if (!c.isNull(1)) size = c.getLong(1)
                }
            }
        }
        if (!name.contains('.')) name += ".mp4"
        if (Build.VERSION.SDK_INT < 29) {
            return@withContext temporaryItem(uri, name, size)
        }
        reload()
        val nyxFolder = "${Environment.DIRECTORY_MOVIES}/Nyx"
        val sameName = items.filter { it.isMedia && it.location == nyxFolder }
        sameName.firstOrNull { it.fileName == name && (size <= 0 || it.size == size) }?.let { return@withContext it }
        val finalName = ImportNaming.uniqueName(name, sameName.map { it.fileName }.toSet())
        val values = ContentValues().apply {
            put(MediaStore.Video.Media.DISPLAY_NAME, finalName)
            put(MediaStore.Video.Media.MIME_TYPE, resolver.getType(uri) ?: "video/mp4")
            put(MediaStore.Video.Media.RELATIVE_PATH, "$nyxFolder/")
            put(MediaStore.Video.Media.IS_PENDING, 1)
        }
        val collection = MediaStore.Video.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
        val target = resolver.insert(collection, values) ?: return@withContext temporaryItem(uri, name, size)
        try {
            resolver.openInputStream(uri)!!.use { input ->
                resolver.openOutputStream(target)!!.use { output -> input.copyTo(output, 1 shl 20) }
            }
            values.clear()
            values.put(MediaStore.Video.Media.IS_PENDING, 0)
            resolver.update(target, values, null, null)
        } catch (e: Exception) {
            runCatching { resolver.delete(target, null, null) }
            throw e
        }
        reload()
        find("ms:${ContentUris.parseId(target)}") ?: temporaryItem(uri, name, size)
    }

    private fun temporaryItem(uri: Uri, name: String, size: Long): VideoItem {
        val meta = readMeta(uri)
        return VideoItem(
            id = "shared:" + ThumbnailKey.hash("$name|$size"),
            uri = uri,
            fileName = name,
            duration = meta.optDouble("d", 0.0),
            width = meta.optInt("w"),
            height = meta.optInt("h"),
            size = size,
            added = System.currentTimeMillis(),
            source = VideoSource.FOLDER,
            location = "别的 App 分享",
            mimeType = context.contentResolver.getType(uri),
        )
    }

    companion object {
        fun arrangeIds(
            items: List<VideoItem>,
            settings: LibrarySettings,
            playback: PlaybackStore,
        ): List<VideoItem> {
            val byId = items.associateBy { it.id }
            val entries = items.map { it.entry(playback.lastPlayed(it.id)) }
            return LibraryArrange.arrange(entries, settings.sortOrder, settings.shortClips, settings.hiddenIds)
                .mapNotNull { byId[it.id] }
        }
    }
}

private fun Cursor.index(name: String) = getColumnIndex(name)
private fun Cursor.long(name: String): Long = index(name).let { if (it < 0 || isNull(it)) 0 else getLong(it) }
private fun Cursor.int(name: String): Int = index(name).let { if (it < 0 || isNull(it)) 0 else getInt(it) }
private fun Cursor.string(name: String): String? = index(name).let { if (it < 0 || isNull(it)) null else getString(it) }

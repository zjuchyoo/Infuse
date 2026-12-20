package dev.local.nyx.data

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import dev.local.nyx.core.ThumbnailKey
import org.json.JSONArray
import org.json.JSONObject

/** 用户添加的文件夹（系统「选择文件夹」拿到的长期访问权限）。存在 SharedPreferences。 */
class AddedFolders(private val context: Context) {
    data class Folder(val id: String, val uri: Uri, val name: String)

    private val prefs = context.getSharedPreferences("folders", Context.MODE_PRIVATE)

    var folders by mutableStateOf(load())
        private set

    private fun load(): List<Folder> = runCatching {
        val array = JSONArray(prefs.getString("list", "[]"))
        (0 until array.length()).map { i ->
            val o = array.getJSONObject(i)
            Folder(o.getString("id"), Uri.parse(o.getString("uri")), o.getString("name"))
        }
    }.getOrDefault(emptyList())

    private fun save(list: List<Folder>) {
        folders = list
        val array = JSONArray()
        list.forEach { array.put(JSONObject().put("id", it.id).put("uri", it.uri.toString()).put("name", it.name)) }
        prefs.edit().putString("list", array.toString()).apply()
    }

    /** 加一个文件夹；已经加过返回 false。 */
    fun add(treeUri: Uri): Boolean {
        runCatching {
            context.contentResolver.takePersistableUriPermission(
                treeUri,
                Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION,
            )
        }.onFailure {
            runCatching {
                context.contentResolver.takePersistableUriPermission(treeUri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
        }
        if (folders.any { it.uri == treeUri }) return false
        val docId = DocumentsContract.getTreeDocumentId(treeUri)
        val name = displayName(treeUri, docId) ?: docId.substringAfterLast('/').substringAfterLast(':').ifEmpty { "文件夹" }
        val id = ThumbnailKey.hash("folder|$treeUri").take(10)
        save(folders + Folder(id, treeUri, name))
        return true
    }

    fun remove(folder: Folder) {
        runCatching {
            context.contentResolver.releasePersistableUriPermission(
                folder.uri,
                Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION,
            )
        }
        save(folders.filter { it.id != folder.id })
    }

    private fun displayName(treeUri: Uri, docId: String): String? = runCatching {
        val docUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, docId)
        context.contentResolver.query(docUri, arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) it.getString(0) else null
        }
    }.getOrNull()
}

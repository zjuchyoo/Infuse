package dev.local.nyx.data

import android.content.Context
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import dev.local.nyx.core.LibrarySortOrder
import dev.local.nyx.core.ShortClipFilter

/** 首页设置：排序、短片过滤、「不再显示」的视频。存在 SharedPreferences。 */
class LibrarySettings(context: Context) {
    private val prefs = context.getSharedPreferences("home", Context.MODE_PRIVATE)

    var sortOrder by mutableStateOf(LibrarySortOrder.fromKey(prefs.getString("sortOrder", null)))
        private set
    var shortClips by mutableStateOf(ShortClipFilter.fromSeconds(prefs.getInt("shortClips", ShortClipFilter.DEFAULT.seconds)))
        private set
    var hiddenIds by mutableStateOf(prefs.getStringSet("hiddenIDs", emptySet())!!.toSet())
        private set

    fun updateSortOrder(order: LibrarySortOrder) {
        sortOrder = order
        prefs.edit().putString("sortOrder", order.key).apply()
    }

    fun updateShortClips(filter: ShortClipFilter) {
        shortClips = filter
        prefs.edit().putInt("shortClips", filter.seconds).apply()
    }

    fun hide(ids: Collection<String>) {
        setHidden(hiddenIds + ids)
    }

    fun unhide(ids: Collection<String>) {
        setHidden(hiddenIds - ids.toSet())
    }

    private fun setHidden(value: Set<String>) {
        hiddenIds = value
        prefs.edit().putStringSet("hiddenIDs", value).apply()
    }
}

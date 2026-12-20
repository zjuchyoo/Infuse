package dev.local.nyx.core

import java.text.Collator
import java.util.Locale

/** 首页的排序方式。key 存进设置，不要改（和 iOS 版的 rawValue 一样）。 */
enum class LibrarySortOrder(val key: String, val title: String, val chipTitle: String) {
    NEWEST("newest", "最新添加", "最新添加"),
    OLDEST("oldest", "最早添加", "最早添加"),
    NAME("name", "名称", "按名称"),
    LONGEST("longest", "时长（长的在前）", "时长最长"),
    LARGEST("largest", "文件大小（大的在前）", "文件最大"),
    RECENTLY_PLAYED("recentlyPlayed", "最近播放", "最近播放");

    companion object {
        fun fromKey(key: String?): LibrarySortOrder = entries.firstOrNull { it.key == key } ?: NEWEST
    }
}

/** 「隐藏实况和短片」的门槛。默认藏掉 5 秒以内的。 */
enum class ShortClipFilter(val seconds: Int, val title: String) {
    OFF(0, "都显示"),
    UNDER_5(5, "隐藏 5 秒以内的"),
    UNDER_10(10, "隐藏 10 秒以内的"),
    UNDER_30(30, "隐藏 30 秒以内的"),
    UNDER_60(60, "隐藏 1 分钟以内的"),
    UNDER_180(180, "隐藏 3 分钟以内的");

    /** 时长读不出来（0）的不算短片，照常显示。 */
    fun hides(duration: Double): Boolean {
        if (this == OFF || !duration.isFinite() || duration <= 0) return false
        return duration < seconds
    }

    /** 「…」菜单里那一行的短说法 */
    val shortLabel: String
        get() = when {
            this == OFF -> "都显示"
            seconds >= 60 -> "隐藏 ${seconds / 60} 分钟以内"
            else -> "隐藏 $seconds 秒以内"
        }

    companion object {
        val DEFAULT = UNDER_5
        fun fromSeconds(value: Int): ShortClipFilter = entries.firstOrNull { it.seconds == value } ?: DEFAULT
    }
}

/** 首页排序和过滤用到的一个视频的信息。时间用毫秒。 */
data class LibraryEntry(
    val id: String,
    val title: String,
    val duration: Double,
    val size: Long,
    val added: Long,
    /** 最后一次播放的时间；没播过是 null */
    val lastPlayed: Long? = null,
)

object LibraryArrange {
    /** 首页要显示的视频（按顺序）：去掉「不再显示」的和短片，再排序。 */
    fun arrange(
        entries: List<LibraryEntry>,
        order: LibrarySortOrder,
        shortClips: ShortClipFilter,
        hidden: Set<String>,
    ): List<LibraryEntry> {
        val visible = entries.filter { it.id !in hidden && !shortClips.hides(it.duration) }
        return sort(visible, order)
    }

    /** 排序。比较不出先后时按「最新添加」，再按编号，保证每次刷新顺序都一样。 */
    fun sort(entries: List<LibraryEntry>, order: LibrarySortOrder): List<LibraryEntry> {
        val comparator = Comparator<LibraryEntry> { a, b ->
            val primary = when (order) {
                LibrarySortOrder.NEWEST -> 0
                LibrarySortOrder.OLDEST -> a.added.compareTo(b.added)
                LibrarySortOrder.NAME -> NaturalOrder.compare(a.title, b.title)
                LibrarySortOrder.LONGEST -> b.duration.compareTo(a.duration)
                LibrarySortOrder.LARGEST -> b.size.compareTo(a.size)
                LibrarySortOrder.RECENTLY_PLAYED -> {
                    val x = a.lastPlayed
                    val y = b.lastPlayed
                    when {
                        x != null && y != null -> y.compareTo(x)
                        x != null -> -1
                        y != null -> 1
                        else -> 0
                    }
                }
            }
            if (primary != 0) primary
            else if (a.added != b.added) b.added.compareTo(a.added)
            else a.id.compareTo(b.id)
        }
        return entries.sortedWith(comparator)
    }

    /** 全选 / 取消全选：已经全选了就清空，否则选上全部。 */
    fun toggleAll(selected: Set<String>, visible: List<String>): Set<String> {
        val all = visible.toSet()
        return if (selected.containsAll(all)) emptySet() else all
    }
}

/** 名称排序：数字按大小比（第2集在第10集前），文字按中文习惯比（和 iOS 的 localizedStandardCompare 一样的效果）。 */
object NaturalOrder : Comparator<String> {
    private val collator: Collator = Collator.getInstance(Locale.CHINA).apply { strength = Collator.SECONDARY }

    override fun compare(a: String, b: String): Int {
        val x = chunks(a)
        val y = chunks(b)
        for (i in 0 until minOf(x.size, y.size)) {
            val p = x[i]
            val q = y[i]
            val pDigit = p[0].isDigit()
            val qDigit = q[0].isDigit()
            val result = if (pDigit && qDigit) {
                val pn = p.trimStart('0')
                val qn = q.trimStart('0')
                if (pn.length != qn.length) pn.length.compareTo(qn.length) else pn.compareTo(qn)
            } else {
                collator.compare(p, q)
            }
            if (result != 0) return result
        }
        return x.size.compareTo(y.size)
    }

    private fun chunks(text: String): List<String> {
        if (text.isEmpty()) return listOf(" ")
        val result = mutableListOf<String>()
        val current = StringBuilder()
        var digit = text[0].isDigit()
        for (c in text) {
            if (c.isDigit() != digit) {
                result.add(current.toString())
                current.clear()
                digit = c.isDigit()
            }
            current.append(c)
        }
        result.add(current.toString())
        return result
    }
}

/** 分享进来的文件在 Nyx 文件夹里重名时换个名字：「片子 2.mp4」「片子 3.mp4」…… */
object ImportNaming {
    fun uniqueName(fileName: String, existing: Set<String>): String {
        if (fileName !in existing) return fileName
        val dot = fileName.lastIndexOf('.')
        val stem = if (dot > 0) fileName.substring(0, dot) else fileName
        val ext = if (dot > 0) fileName.substring(dot + 1) else ""
        var index = 2
        while (true) {
            val candidate = if (ext.isEmpty()) "$stem $index" else "$stem $index.$ext"
            if (candidate !in existing) return candidate
            index++
        }
    }
}

/** 缩略图缓存的文件名：用编号、大小、时长算一个稳定的指纹（FNV-1a 64 位）。 */
object ThumbnailKey {
    const val VERSION = "v2"

    fun fileName(id: String, size: Long, duration: Double): String =
        hash("$VERSION|$id|$size|${Math.round(duration * 10)}") + ".jpg"

    /** 用户自己选的封面的文件名：和自动挑的分开，也不带版本号，改自动挑选的算法不会丢用户选的。 */
    fun choiceFileName(id: String, size: Long, duration: Double): String =
        "pick-" + hash("pick|$id|$size|${Math.round(duration * 10)}") + ".jpg"

    fun hash(text: String): String {
        var hash = -0x340d631b7bdddcdbL // 0xcbf29ce484222325
        for (byte in text.toByteArray(Charsets.UTF_8)) {
            hash = hash xor (byte.toLong() and 0xff)
            hash *= 0x100000001b3L
        }
        return java.lang.Long.toUnsignedString(hash, 16)
    }
}

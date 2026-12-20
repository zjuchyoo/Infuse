package dev.local.nyx.data

import android.net.Uri
import dev.local.nyx.core.LibraryEntry
import dev.local.nyx.core.ResolutionLabel
import dev.local.nyx.core.SizeFormat
import dev.local.nyx.core.TimeFormat

/** 视频从哪来：系统媒体库（相当于 iOS 的「相册」，Movies/Nyx 也在里面）或用户添加的文件夹。 */
enum class VideoSource { MEDIA, FOLDER }

/**
 * 首页的一个视频。
 * id 是观看进度、隐藏、封面的钥匙：媒体库的是 `ms:<媒体库编号>`，添加的文件夹里的是 `folder:<文件夹编号>/<相对路径>`。
 */
data class VideoItem(
    val id: String,
    val uri: Uri,
    val fileName: String,
    val duration: Double,
    /** 画面宽高（已经按拍摄方向转过） */
    val width: Int,
    val height: Int,
    val size: Long,
    /** 添加时间（毫秒） */
    val added: Long,
    val source: VideoSource,
    /** 所在的文件夹（显示用） */
    val location: String?,
    val mimeType: String?,
) {
    val title: String
        get() {
            val dot = fileName.lastIndexOf('.')
            return if (dot > 0) fileName.substring(0, dot) else fileName
        }

    val isMedia: Boolean get() = source == VideoSource.MEDIA

    fun entry(lastPlayed: Long?) = LibraryEntry(id, title, duration, size, added, lastPlayed)

    val metaLine: String
        get() = listOfNotNull(
            ResolutionLabel.label(width, height),
            SizeFormat.string(size),
            if (duration > 0) TimeFormat.clock(duration) else null,
        ).joinToString(" · ")
}

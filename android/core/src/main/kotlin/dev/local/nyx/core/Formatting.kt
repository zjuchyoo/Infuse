package dev.local.nyx.core

import java.util.Locale
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

/** 时长：1:02:03、4:05、0:09。不足一秒的部分直接舍去（和 iOS 版一样）。 */
object TimeFormat {
    fun clock(seconds: Double): String {
        if (!seconds.isFinite() || seconds <= 0) return "0:00"
        val total = seconds.toLong()
        val hours = total / 3600
        val minutes = (total % 3600) / 60
        val secs = total % 60
        return if (hours > 0) "$hours:${two(minutes)}:${two(secs)}" else "$minutes:${two(secs)}"
    }

    /** 拖动时显示的变化量：+0:12、-1:05。 */
    fun delta(seconds: Double): String = (if (seconds < 0) "-" else "+") + clock(abs(seconds))

    private fun two(value: Long) = if (value < 10) "0$value" else "$value"
}

/** 文件大小：1.2 GB、820 MB、96 KB。 */
object SizeFormat {
    fun string(bytes: Long): String? {
        if (bytes <= 0) return null
        if (bytes >= 1_000_000_000L) return String.format(Locale.US, "%.1f GB", bytes / 1_073_741_824.0)
        if (bytes >= 1_000_000L) return "${bytes / 1_048_576} MB"
        return "${max(bytes / 1024, 1)} KB"
    }
}

/** 清晰度标签。按短边算，竖着拍的视频也能认对。 */
object ResolutionLabel {
    fun label(width: Int, height: Int): String? {
        val shortSide = min(width, height)
        return when {
            shortSide <= 0 -> null
            shortSide >= 2100 -> "4K"
            shortSide >= 1400 -> "2K"
            shortSide >= 1000 -> "1080p"
            shortSide >= 700 -> "720p"
            shortSide >= 460 -> "480p"
            else -> "${shortSide}p"
        }
    }
}

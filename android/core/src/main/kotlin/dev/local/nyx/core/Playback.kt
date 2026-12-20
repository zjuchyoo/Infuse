package dev.local.nyx.core

import kotlin.math.abs

/** 播放进度：记住每个视频看到哪里，下次接着播。 */
object PlaybackProgress {
    /** 离结尾不到 1 秒就算看完，下次从头播。 */
    const val END_MARGIN = 1.0

    /** 要保存的位置；null 表示下次从头开始。 */
    fun positionToStore(position: Double, duration: Double): Double? {
        if (!position.isFinite() || position <= 0) return null
        if (duration > 0 && position >= duration - END_MARGIN) return null
        return position
    }

    /** 首页缩略图底部进度条：看到 98% 以上就不画了。 */
    const val HIDE_BAR_FRACTION = 0.98

    fun fraction(position: Double?, duration: Double): Double? {
        if (position == null || duration <= 0 || position <= 0) return null
        val value = position / duration
        return if (value < HIDE_BAR_FRACTION) value else null
    }
}

/** 双击快进/快退的累计量：连续双击同一边会累加（+10、+20…），换方向从头算。 */
class DoubleTapAccumulator {
    var total = 0
        private set

    fun register(forward: Boolean): Int {
        if (forward) {
            if (total < 0) total = 0
            total += STEP
        } else {
            if (total > 0) total = 0
            total -= STEP
        }
        return total
    }

    fun reset() {
        total = 0
    }

    companion object {
        const val STEP = 10
    }
}

/** 视频画面的方向，用来决定播放时横屏还是竖屏。 */
enum class VideoShape {
    LANDSCAPE, PORTRAIT, SQUARE;

    companion object {
        fun of(width: Int, height: Int): VideoShape = when {
            width <= 0 || height <= 0 || width == height -> SQUARE
            width > height -> LANDSCAPE
            else -> PORTRAIT
        }
    }
}

/** 一次滑动是左右滑（快进）还是上下滑（亮度）。在手指移动超过系统判定距离的那一刻决定。 */
enum class PanAxis {
    HORIZONTAL, VERTICAL;

    companion object {
        fun decide(dx: Double, dy: Double, velocityX: Double = 0.0, velocityY: Double = 0.0): PanAxis {
            if (abs(dx) < 1 && abs(dy) < 1) {
                return if (abs(velocityX) > abs(velocityY)) HORIZONTAL else VERTICAL
            }
            return if (abs(dx) > abs(dy)) HORIZONTAL else VERTICAL
        }
    }
}

/** 手机播放界面的横竖屏（平板跟着设备方向转，不用这个）。 */
enum class PlayerOrientation {
    PORTRAIT, LANDSCAPE;

    val toggled: PlayerOrientation get() = if (this == LANDSCAPE) PORTRAIT else LANDSCAPE

    /** 按钮上写「点了会变成什么」：现在竖屏就写「横屏」。 */
    val buttonTitle: String get() = if (this == LANDSCAPE) "竖屏" else "横屏"

    companion object {
        /** 横的视频横屏；竖的、正方形的、不知道尺寸的竖屏。 */
        fun initial(shape: VideoShape) = if (shape == VideoShape.LANDSCAPE) LANDSCAPE else PORTRAIT
    }
}

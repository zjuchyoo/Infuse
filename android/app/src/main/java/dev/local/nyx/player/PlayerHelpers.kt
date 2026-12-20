package dev.local.nyx.player

import android.app.Activity
import android.content.Context
import android.media.MediaExtractor
import android.media.MediaFormat
import android.net.Uri
import android.provider.Settings
import android.view.WindowManager
import androidx.annotation.OptIn
import androidx.media3.common.Effect
import androidx.media3.common.util.UnstableApi
import androidx.media3.effect.SingleColorLut
import androidx.media3.exoplayer.ExoPlayer
import dev.local.nyx.core.BrightnessBoost
import dev.local.nyx.core.BrightnessLevel
import dev.local.nyx.core.KeyFrameInterval
import kotlin.math.abs
import kotlin.math.roundToInt

/** 关键帧间隔和帧率：打开视频后在后台读前 60 秒的样本信息（不解码），交给拖动规则。 */
object KeyFrameProbe {
    data class Result(val keyFrameInterval: Double?, val frameRate: Double?)

    fun probe(context: Context, uri: Uri): Result {
        val extractor = MediaExtractor()
        try {
            extractor.setDataSource(context, uri, null)
            var track = -1
            var frameRate: Double? = null
            for (i in 0 until extractor.trackCount) {
                val format = extractor.getTrackFormat(i)
                if (format.getString(MediaFormat.KEY_MIME)?.startsWith("video/") == true) {
                    track = i
                    if (format.containsKey(MediaFormat.KEY_FRAME_RATE)) {
                        frameRate = runCatching { format.getInteger(MediaFormat.KEY_FRAME_RATE).toDouble() }
                            .recoverCatching { format.getFloat(MediaFormat.KEY_FRAME_RATE).toDouble() }
                            .getOrNull()
                    }
                    break
                }
            }
            if (track < 0) return Result(null, frameRate)
            extractor.selectTrack(track)
            val syncTimes = mutableListOf<Double>()
            var readEnd = 0.0
            var samples = 0
            while (samples < 20_000) {
                val time = extractor.sampleTime
                if (time < 0) break
                val seconds = time / 1_000_000.0
                if (seconds > KeyFrameInterval.PROBE_DURATION) break
                readEnd = maxOf(readEnd, seconds)
                if (extractor.sampleFlags and MediaExtractor.SAMPLE_FLAG_SYNC != 0) {
                    syncTimes += seconds
                    if (syncTimes.size >= KeyFrameInterval.ENOUGH_KEY_FRAMES) break
                }
                if (!extractor.advance()) break
                samples++
            }
            return Result(KeyFrameInterval.estimate(syncTimes, readEnd), frameRate)
        } catch (_: Exception) {
            return Result(null, null)
        } finally {
            runCatching { extractor.release() }
        }
    }
}

/**
 * 亮度 0～200%：0～100% 是这个窗口的屏幕亮度；超过 100% 时屏幕最亮，多出来的用 Media3 的颜色查找表给画面增亮
 * （曲线和 iOS 版一样）。离开播放界面时恢复系统亮度。
 */
@OptIn(UnstableApi::class)
class BrightnessController(private val activity: Activity, private val player: ExoPlayer) {
    var total = -1
        private set
    var maxTotal = BrightnessLevel.BOOSTED_MAX
        private set
    private var userChanged = false
    private var appliedBoostStep = 0
    private var lastBoostApply = 0L

    fun startTotal(): Int {
        if (total >= 0) return total
        val window = activity.window.attributes.screenBrightness
        if (window >= 0) return (window * 100).roundToInt()
        val system = runCatching {
            Settings.System.getInt(activity.contentResolver, Settings.System.SCREEN_BRIGHTNESS)
        }.getOrDefault(128)
        return (system / 255.0 * 100).roundToInt().coerceIn(0, 100)
    }

    fun apply(value: Int, final: Boolean) {
        total = value.coerceIn(0, maxTotal)
        userChanged = true
        setWindow(BrightnessLevel.screenBrightness(total).toFloat())
        val step = (BrightnessLevel.boostStrength(total) * 20).roundToInt() // 每 5% 一档
        val now = System.currentTimeMillis()
        if (step != appliedBoostStep && (final || now - lastBoostApply > 120)) {
            applyBoost(step)
            lastBoostApply = now
        }
    }

    private fun applyBoost(step: Int) {
        try {
            if (step <= 0) {
                player.setVideoEffects(emptyList())
            } else {
                val lut: Effect = SingleColorLut.createFromCube(BrightnessBoost.cube(step / 20.0, 17))
                player.setVideoEffects(listOf(lut))
            }
            appliedBoostStep = step
        } catch (_: Throwable) {
            // 这台手机不支持画面增亮：最高 100%
            maxTotal = BrightnessLevel.SCREEN_MAX
            appliedBoostStep = 0
            runCatching { player.setVideoEffects(emptyList()) }
        }
    }

    private fun setWindow(value: Float) {
        val attributes = activity.window.attributes
        attributes.screenBrightness = value
        activity.window.attributes = attributes
    }

    /** 离开播放界面：屏幕亮度交还给系统。 */
    fun restoreSystem() {
        val attributes = activity.window.attributes
        if (attributes.screenBrightness != WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE) {
            attributes.screenBrightness = WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE
            activity.window.attributes = attributes
        }
    }

    /** 回到播放界面：用户调过就设回去。 */
    fun reapply() {
        if (userChanged && total >= 0) setWindow(BrightnessLevel.screenBrightness(total).toFloat())
    }

    val isBoosting: Boolean get() = appliedBoostStep > 0

    @Suppress("unused")
    private fun near(a: Float, b: Float) = abs(a - b) < 0.001f
}

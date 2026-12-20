package dev.local.nyx.core

import kotlin.math.exp
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt

/** 亮度 0% ～ 200%：0～100% 是屏幕亮度；超过 100% 时屏幕保持最亮，多出来的部分是「画面增亮」。 */
object BrightnessLevel {
    const val SCREEN_MAX = 100
    const val BOOSTED_MAX = 200

    /** 手指每往上滑 1dp 增加的百分比（和 iOS 版每 pt 0.15% 一样）。 */
    const val PERCENT_PER_DP = 0.15

    fun total(start: Int, dragUpDp: Double, maxTotal: Int): Int {
        val value = start + (dragUpDp * PERCENT_PER_DP).toInt()
        return min(max(value, 0), maxTotal)
    }

    /** 屏幕亮度（0～1） */
    fun screenBrightness(total: Int): Double = min(max(total, 0), SCREEN_MAX).toDouble() / SCREEN_MAX

    /** 画面增亮强度（0～1），200% 时为 1。 */
    fun boostStrength(total: Int): Double = min(max(total - SCREEN_MAX, 0), SCREEN_MAX).toDouble() / SCREEN_MAX

    fun total(screenBrightness: Double, boostStrength: Double): Int {
        if (boostStrength > 0) return SCREEN_MAX + (min(boostStrength, 1.0) * SCREEN_MAX).roundToInt()
        return (min(max(screenBrightness, 0.0), 1.0) * SCREEN_MAX).roundToInt()
    }
}

/**
 * 画面增亮的颜色曲线（和 iOS 版、原安卓版一样）：在线性光里做曝光增益（200% 时 ×4），黑色保持黑色；
 * 再用「肩部」把高光平滑地压到 1 以下，不会过曝成一片白。不能改回伽马提亮（用户说过「只是变白了」）。
 */
object BrightnessBoost {
    fun toLinear(value: Double) = max(value, 0.0).pow(2.2)
    fun toGamma(value: Double) = max(value, 0.0).pow(1 / 2.2)

    fun shoulder(value: Double, knee: Double): Double {
        if (value <= knee) return value
        val range = max(1 - knee, 0.0001)
        return knee + range * (1 - exp(-(value - knee) / range))
    }

    fun apply(red: Double, green: Double, blue: Double, strength: Double): DoubleArray {
        val s = min(max(strength, 0.0), 1.0)
        val gain = 1 + 3 * s
        var r = toLinear(red) * gain
        var g = toLinear(green) * gain
        var b = toLinear(blue) * gain
        val luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
        val saturation = 1 + 0.15 * s
        r = max(luma + (r - luma) * saturation, 0.0)
        g = max(luma + (g - luma) * saturation, 0.0)
        b = max(luma + (b - luma) * saturation, 0.0)
        val knee = 1 - 0.6 * s
        return doubleArrayOf(toGamma(shoulder(r, knee)), toGamma(shoulder(g, knee)), toGamma(shoulder(b, knee)))
    }

    /**
     * 颜色查找表，按 Media3 `SingleColorLut.createFromCube` 要的格式：`cube[r][g][b]` 是 0xRRGGBB 颜色。
     */
    fun cube(strength: Double, dimension: Int): Array<Array<IntArray>> {
        val n = max(dimension, 2)
        val step = 1.0 / (n - 1)
        return Array(n) { r ->
            Array(n) { g ->
                IntArray(n) { b ->
                    val out = apply(r * step, g * step, b * step, strength)
                    val rr = (min(max(out[0], 0.0), 1.0) * 255).roundToInt()
                    val gg = (min(max(out[1], 0.0), 1.0) * 255).roundToInt()
                    val bb = (min(max(out[2], 0.0), 1.0) * 255).roundToInt()
                    (0xFF shl 24) or (rr shl 16) or (gg shl 8) or bb
                }
            }
        }
    }
}

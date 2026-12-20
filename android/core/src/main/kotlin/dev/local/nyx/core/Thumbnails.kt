package dev.local.nyx.core

import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sqrt

/**
 * 智能缩略图：从视频里取几帧候选画面，给每帧打分，挑最「像样」的一帧当封面（和 iOS 版的 ThumbnailPicker 一样）。
 * 要躲开片头片尾的黑屏、白屏、淡入淡出、纯色字幕卡、糊成一片的转场。
 */
object ThumbnailPicker {
    /** 候选画面的时间点（秒）：避开开头和结尾，在中间均匀取 count 个。 */
    fun candidateTimes(duration: Double, count: Int = 8): List<Double> {
        if (!duration.isFinite() || duration <= 0 || count <= 0) return listOf(1.0)
        val (start, end) = if (duration < 20) 0.15 to 0.85 else 0.08 to 0.72
        if (count == 1) return listOf(duration * (start + end) / 2)
        return (0 until count).map { index -> duration * (start + (end - start) * index / (count - 1)) }
    }

    /** 「重选缩略图」的候选时间点：整段 3%～95% 分 count 格，「换一批」把每张挪到格子里别的位置，4 批循环。 */
    fun choiceTimes(duration: Double, count: Int = 12, batch: Int = 0): List<Double> {
        if (!duration.isFinite() || duration <= 0 || count <= 0) return listOf(0.0)
        val start = 0.03
        val end = 0.95
        val phases = doubleArrayOf(0.5, 0.25, 0.75, 0.0)
        val phase = phases[((batch % phases.size) + phases.size) % phases.size]
        val cell = (end - start) / count
        val last = max(duration - 0.05, 0.0)
        return (0 until count).map { index -> min(duration * (start + cell * (index + phase)), last) }
    }

    /** 两张候选画面是不是同一帧（关键帧稀疏的视频，挨得近的时间点会取到同一帧，只显示一张）。 */
    fun isSameFrame(a: Double, b: Double) = abs(a - b) < 0.04

    /** 在 center 前后 radius 秒里均匀取 count 个时间点，夹在 0 到片尾之间、从小到大、不重复。 */
    fun nearbyTimes(center: Double, radius: Double, count: Int, duration: Double): List<Double> {
        if (!duration.isFinite() || duration <= 0) return listOf(0.0)
        val last = max(duration - 0.05, 0.0)
        val middle = min(max(if (center.isFinite()) center else 0.0, 0.0), last)
        if (count <= 1 || radius <= 0) return listOf(middle)
        val times = mutableListOf<Double>()
        for (index in 0 until count) {
            val offset = -radius + 2 * radius * index / (count - 1)
            val time = min(max(middle + offset, 0.0), last)
            val previous = times.lastOrNull()
            if (previous != null && time - previous < 0.001) continue
            times.add(time)
        }
        return times
    }

    /** 推荐候选画面每张往前后各找多远（秒）：最多半秒，也不超过两张候选间隔的 1/4。 */
    fun choiceRadius(duration: Double, count: Int = 12): Double {
        if (!duration.isFinite() || duration <= 0 || count <= 0) return 0.0
        val spacing = duration * 0.92 / count
        return min(0.5, spacing / 4)
    }

    /** 清晰度：灰度画面的拉普拉斯算子方差。只用来比较同一位置附近的几帧。 */
    fun sharpness(gray: IntArray, width: Int, height: Int): Double {
        if (width < 3 || height < 3 || gray.size < width * height) return 0.0
        var sum = 0.0
        var sumSq = 0.0
        var count = 0
        for (row in 1 until height - 1) {
            val base = row * width
            for (col in 1 until width - 1) {
                val i = base + col
                val center = 4 * gray[i]
                val around = gray[i - 1] + gray[i + 1] + gray[i - width] + gray[i + width]
                val value = (around - center).toDouble()
                sum += value
                sumSq += value * value
                count++
            }
        }
        val n = count.toDouble()
        val mean = sum / n
        return max(sumSq / n - mean * mean, 0.0)
    }

    /** 一帧能不能当封面（不是黑屏、白屏、纯色、淡入淡出到一半）。 */
    fun isUsable(m: Metrics) = score(m) > -50

    /** 几帧里挑最清楚的那帧。能当封面的优先；清晰度差不多（3% 以内）时取离中间近的。 */
    fun sharpestIndex(sharpness: List<Double>, usable: List<Boolean>, preferred: Int? = null): Int? {
        if (sharpness.isEmpty()) return null
        val indices = sharpness.indices.toList()
        val pool = indices.filter { it < usable.size && usable[it] }
        val candidates = pool.ifEmpty { indices }
        val middle = preferred ?: ((sharpness.size - 1) / 2)
        var best = candidates[0]
        for (index in candidates.drop(1)) {
            val a = sharpness[index]
            val b = sharpness[best]
            if (a > b * 1.03) {
                best = index
            } else if (a >= b / 1.03 && abs(index - middle) < abs(best - middle)) {
                best = index
            }
        }
        return best
    }

    /** 一帧的各项指标（0～255 的亮度空间）。 */
    data class Metrics(
        val brightness: Double,
        val contrast: Double,
        val sharpness: Double,
        val colorfulness: Double,
        val darkFraction: Double,
        val brightFraction: Double,
    )

    /** 从 ARGB 像素（Android Bitmap.getPixels 的格式）算指标。 */
    fun metrics(argb: IntArray, width: Int, height: Int): Metrics {
        val count = width * height
        if (width <= 0 || height <= 0 || argb.size < count) {
            return Metrics(0.0, 0.0, 0.0, 0.0, 1.0, 0.0)
        }
        val luma = DoubleArray(count)
        var sum = 0.0
        var sumSq = 0.0
        var rgSum = 0.0
        var rgSq = 0.0
        var ybSum = 0.0
        var ybSq = 0.0
        var dark = 0
        var bright = 0
        for (i in 0 until count) {
            val p = argb[i]
            val r = ((p shr 16) and 0xff).toDouble()
            val g = ((p shr 8) and 0xff).toDouble()
            val b = (p and 0xff).toDouble()
            val y = 0.299 * r + 0.587 * g + 0.114 * b
            luma[i] = y
            sum += y
            sumSq += y * y
            if (y < 20) dark++
            if (y > 240) bright++
            val rg = r - g
            val yb = 0.5 * (r + g) - b
            rgSum += rg; rgSq += rg * rg
            ybSum += yb; ybSq += yb * yb
        }
        val n = count.toDouble()
        val mean = sum / n
        val variance = max(sumSq / n - mean * mean, 0.0)
        var gradient = 0.0
        var pairs = 0
        for (row in 0 until height) {
            for (col in 0 until width) {
                val i = row * width + col
                if (col + 1 < width) { gradient += abs(luma[i + 1] - luma[i]); pairs++ }
                if (row + 1 < height) { gradient += abs(luma[i + width] - luma[i]); pairs++ }
            }
        }
        val rgMean = rgSum / n
        val ybMean = ybSum / n
        val rgStd = sqrt(max(rgSq / n - rgMean * rgMean, 0.0))
        val ybStd = sqrt(max(ybSq / n - ybMean * ybMean, 0.0))
        val colorfulness = sqrt(rgStd * rgStd + ybStd * ybStd) + 0.3 * sqrt(rgMean * rgMean + ybMean * ybMean)
        return Metrics(
            brightness = mean,
            contrast = sqrt(variance),
            sharpness = if (pairs > 0) gradient / pairs else 0.0,
            colorfulness = colorfulness,
            darkFraction = dark / n,
            brightFraction = bright / n,
        )
    }

    /** 打分：越高越适合当封面。黑屏、白屏、纯色画面直接给很低的分。 */
    fun score(m: Metrics): Double {
        if (m.brightness < 22 || m.brightness > 238 || (m.contrast < 10 && m.sharpness < 4) ||
            m.darkFraction > 0.85 || m.brightFraction > 0.8
        ) {
            return -100 + m.contrast * 0.1 + min(m.brightness, 255 - m.brightness) * 0.01
        }
        val exposure = when {
            m.brightness in 70.0..170.0 -> 1.0
            m.brightness < 70 -> (m.brightness - 22) / 48
            else -> (238 - m.brightness) / 68
        }
        val contrast = min(m.contrast / 60, 1.0)
        val sharpness = min(m.sharpness / 18, 1.0)
        val color = min(m.colorfulness / 60, 1.0)
        val letterbox = max(m.darkFraction - 0.3, 0.0)
        return 30 * exposure + 25 * contrast + 30 * sharpness + 15 * color - 40 * letterbox
    }

    /** 挑分最高的一帧；分数一样时取靠前的。 */
    fun bestIndex(scores: List<Double>): Int? {
        if (scores.isEmpty()) return null
        var best = 0
        for (index in scores.indices) if (scores[index] > scores[best]) best = index
        return best
    }
}

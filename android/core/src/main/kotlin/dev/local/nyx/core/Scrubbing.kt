package dev.local.nyx.core

import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

// 拖动快进的规则（照搬 iOS 版 Core/Scrubbing.swift，去掉了往回拖的画面缓存那部分）。
// 这里只有纯逻辑，不碰播放器：App 里的 ScrubDriver 每个屏幕刷新帧问一次「现在要不要跳、跳到哪、精不精确」。
// 时间单位一律是秒。

/** 一次跳转请求。exact：精确到那一帧（慢）；否则跳到最近的关键帧（快）。 */
data class SeekCommand(val time: Double, val exact: Boolean)

enum class ScrubDirection { FORWARD, BACKWARD }

/** 拖动的来源：左右滑（全屏宽 = 60 秒）和拖进度条（整条 = 整部片子）的速度范围差很多。 */
enum class ScrubSource {
    SWIPE, SEEK_BAR;

    val exactCeiling: Double? get() = if (this == SEEK_BAR) ScrubSeekPolicy.SEEK_BAR_CEILING else null
}

/**
 * 按拖动方向和速度决定这次跳转用精确帧还是关键帧，带滞后。
 * 门槛 = 关键帧间隔 ÷ 这个方向精确跳转一次的实测耗时；安卓版原来的 8 / 1.2 秒每秒只作下限。
 */
class ScrubSeekPolicy {
    var keyFrameMode = false
        private set
    var keyFrameInterval = DEFAULT_KEY_FRAME_INTERVAL
    var forwardCost = DEFAULT_FORWARD_COST
    var backwardCost = DEFAULT_BACKWARD_COST
    var ceiling: Double? = null

    fun exactLimit(forward: Boolean): Double {
        val cost = if (forward) forwardCost else backwardCost
        val crossover = keyFrameInterval / max(cost, 0.001)
        val floor = if (forward) FORWARD_EXACT_FLOOR else BACKWARD_EXACT_FLOOR
        val limit = max(crossover, floor)
        val c = ceiling ?: return limit
        return min(limit, max(c, floor))
    }

    fun shouldSeekExactly(speed: Double, forward: Boolean): Boolean {
        val limit = exactLimit(forward)
        keyFrameMode = if (keyFrameMode) speed > limit * HYSTERESIS else speed > limit
        return !keyFrameMode
    }

    fun reset() {
        keyFrameMode = false
    }

    companion object {
        const val FORWARD_EXACT_FLOOR = 8.0
        const val BACKWARD_EXACT_FLOOR = 1.2
        const val SEEK_BAR_CEILING = 60.0
        const val DEFAULT_KEY_FRAME_INTERVAL = 5.0
        const val DEFAULT_FORWARD_COST = 0.03
        const val DEFAULT_BACKWARD_COST = 0.1
        const val HYSTERESIS = 0.6
    }
}

/** 视频的关键帧间隔：打开视频时在后台读前 60 秒的样本，把关键帧的时间交给这里估。 */
object KeyFrameInterval {
    const val PROBE_DURATION = 60.0
    const val ENOUGH_KEY_FRAMES = 9
    const val MIN = 0.01
    const val MAX = 60.0

    fun estimate(syncTimes: List<Double>, readEnd: Double): Double? {
        val times = syncTimes.filter { it.isFinite() && it >= 0 && it <= readEnd }.sorted()
        val first = times.firstOrNull() ?: return null
        val last = times.last()
        var interval = (readEnd - first) / times.size
        if (times.size >= 2) interval = max(interval, (last - first) / (times.size - 1))
        if (interval <= 0) return null
        return min(max(interval, MIN), MAX)
    }
}

/** 用最近 6 次手指位置算拖动速度（每秒拖过多少秒视频）；最新一次超过 120 毫秒就当作手停了。 */
class ScrubVelocityTracker {
    private val positions = DoubleArray(SAMPLE_COUNT)
    private val times = DoubleArray(SAMPLE_COUNT)
    private var count = 0
    private var next = 0

    fun record(position: Double, time: Double) {
        positions[next] = position
        times[next] = time
        next = (next + 1) % SAMPLE_COUNT
        if (count < SAMPLE_COUNT) count++
    }

    fun speed(now: Double): Double {
        if (count < 2) return 0.0
        val newest = (next - 1 + SAMPLE_COUNT) % SAMPLE_COUNT
        val oldest = (next - count + SAMPLE_COUNT) % SAMPLE_COUNT
        if (now - times[newest] > WINDOW) return 0.0
        val elapsed = max(times[newest] - times[oldest], 0.001)
        return abs(positions[newest] - positions[oldest]) / elapsed
    }

    fun reset() {
        count = 0
        next = 0
    }

    companion object {
        const val SAMPLE_COUNT = 6
        const val WINDOW = 0.120
    }
}

/**
 * 把一串手指位置变成跳转请求：
 * - 每帧最多发一次跳转，而且只发最新的位置；上一次跳转还没完成时先不发，完成后直接追最新位置；
 * - 精确帧还是关键帧由 ScrubSeekPolicy 决定；
 * - 刚做过精确跳转、手指移动不到一帧的距离：画面不会变，不发；
 * - 手停下 90 毫秒：补一次精确跳转，落到手指下准确的那一帧；
 * - 松手：如有需要再做最后一次精确跳转。
 */
class ScrubCore {
    var frameDuration = DEFAULT_FRAME_DURATION

    var isActive = false
        private set
    var moved = false
        private set
    var target = 0.0
        private set
    var lastSent: Double? = null
        private set
    var lastSentExact = true
        private set

    private var pending: Double? = null
    private var forceExact = false
    private var lastMoveTime: Double? = null
    private val policy = ScrubSeekPolicy()
    private val velocity = ScrubVelocityTracker()
    private var measuring: ScrubDirection? = null

    val forwardSeekCost: Double get() = policy.forwardCost
    val backwardSeekCost: Double get() = policy.backwardCost

    var keyFrameInterval: Double
        get() = policy.keyFrameInterval
        set(value) {
            if (!value.isFinite() || value <= 0) return
            policy.keyFrameInterval = min(max(value, KeyFrameInterval.MIN), KeyFrameInterval.MAX)
        }

    fun exactLimit(forward: Boolean) = policy.exactLimit(forward)

    /** 每次精确跳转完成后，告诉这里实际花了多久（只记拖动中途、能代表这个方向的跳转）。 */
    fun recordExactSeek(duration: Double) {
        val direction = measuring ?: return
        measuring = null
        val value = min(max(duration, 0.001), 2.0)
        val k = COST_SMOOTHING
        when (direction) {
            ScrubDirection.FORWARD -> policy.forwardCost = policy.forwardCost * (1 - k) + value * k
            ScrubDirection.BACKWARD -> policy.backwardCost = policy.backwardCost * (1 - k) + value * k
        }
    }

    fun start(source: ScrubSource = ScrubSource.SWIPE) {
        if (isActive) return
        reset()
        policy.ceiling = source.exactCeiling
        isActive = true
    }

    fun scrub(position: Double, now: Double) {
        if (!isActive) return
        moved = true
        target = position
        velocity.record(position, now)
        pending = position
        lastMoveTime = now
    }

    /** 每个屏幕刷新帧调用一次；seekInFlight 表示上一次跳转还没完成。返回这一帧要发的跳转。 */
    fun frame(now: Double, seekInFlight: Boolean): SeekCommand? {
        if (!isActive) return null
        val moveTime = lastMoveTime
        if (moveTime != null && now - moveTime >= SETTLE_DELAY) {
            lastMoveTime = null
            policy.reset()
            if (lastSent != target || !lastSentExact) {
                pending = target
                forceExact = true
            }
        }
        val position = pending ?: return null
        if (seekInFlight) return null
        val last = lastSent
        if (!forceExact && lastSentExact && last != null && abs(position - last) < frameDuration) {
            pending = null
            return null
        }
        val forward = last?.let { position >= it } ?: true
        val exact = forceExact || policy.shouldSeekExactly(velocity.speed(now), forward)
        measuring = measuredDirection(exact, position, last, lastSentExact)
        pending = null
        forceExact = false
        lastSent = position
        lastSentExact = exact
        return SeekCommand(position, exact)
    }

    private fun measuredDirection(exact: Boolean, position: Double, lastSent: Double?, lastSentExact: Boolean): ScrubDirection? {
        if (!exact || lastSent == null) return null
        if (position < lastSent) return ScrubDirection.BACKWARD
        return if (lastSentExact) ScrubDirection.FORWARD else null
    }

    /** 结束拖动，返回最后要做的精确跳转（不需要就返回 null）。finalPosition 为 null 表示放弃、不跳。 */
    fun finish(finalPosition: Double?): SeekCommand? {
        if (!isActive) return null
        var command: SeekCommand? = null
        if (finalPosition != null && moved && (lastSent != finalPosition || !lastSentExact)) {
            command = SeekCommand(finalPosition, true)
        }
        reset()
        return command
    }

    private fun reset() {
        isActive = false
        moved = false
        target = 0.0
        pending = null
        forceExact = false
        lastSent = null
        lastSentExact = true
        lastMoveTime = null
        measuring = null
        policy.reset()
        velocity.reset()
    }

    companion object {
        const val SETTLE_DELAY = 0.090
        const val DEFAULT_FRAME_DURATION = 1.0 / 30.0
        const val COST_SMOOTHING = 0.3
    }
}

/** 画面上左右滑动：从最左划到最右 = 60 秒。 */
object SwipeSeek {
    const val FULL_WIDTH_SECONDS = 60.0

    fun target(start: Double, dx: Double, width: Double, duration: Double): Double {
        if (width <= 0 || duration <= 0) return start
        return clamp(start + dx * FULL_WIDTH_SECONDS / width, duration)
    }

    fun clamp(time: Double, duration: Double) = min(max(time, 0.0), max(duration, 0.0))
}

/** 进度条精调：拖动时手指往上移，同样的移动距离对应更小的时间变化。距离单位 dp。 */
object FineScrub {
    val steps = doubleArrayOf(48.0, 112.0, 176.0)
    val scales = doubleArrayOf(1.0, 1.0 / 4, 1.0 / 16, 1.0 / 64)

    fun level(lift: Double): Int = steps.count { lift > it }

    fun scale(level: Int) = scales[min(max(level, 0), scales.size - 1)]

    fun label(level: Int): String? {
        if (level <= 0) return null
        if (level >= scales.size - 1) return "逐帧精调"
        return "1/${Math.round(1 / scale(level))} 精调"
    }

    fun advance(position: Double, dx: Double, trackWidth: Double, duration: Double, level: Int): Double {
        if (trackWidth <= 0 || duration <= 0) return position
        return SwipeSeek.clamp(position + dx / trackWidth * duration * scale(level), duration)
    }
}

package dev.local.nyx.player

import android.os.SystemClock
import android.view.Choreographer
import androidx.annotation.OptIn
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.SeekParameters
import dev.local.nyx.core.ScrubCore
import dev.local.nyx.core.ScrubSource
import dev.local.nyx.core.SeekCommand
import java.util.concurrent.atomic.AtomicBoolean

/**
 * 拖动跳转（和 iOS 版的 ScrubDriver 一样的思路）：每个屏幕刷新帧问 Core 的 ScrubCore 要不要跳、跳到哪、精不精确；
 * 上一次跳转的画面还没出来时只记住最新目标，出来了再追（不排队）。拖动时先暂停，松手后接着播。
 * 另外打开 Media3 的「拖动模式」（scrubbing mode），让播放器为连续跳转做优化。
 */
@OptIn(UnstableApi::class)
class ScrubDriver(private val player: ExoPlayer) : Choreographer.FrameCallback {
    val core = ScrubCore()
    var isScrubbing = false
        private set

    /** 跳转发出后等第一帧画面出来（播放器线程上的回调置位） */
    val awaitingFrame = AtomicBoolean(false)
    private var seekSentAt = 0L
    private var seekExact = false
    private var resumeAfterScrub = false
    private var frameLoopRunning = false

    /** 最近一次跳到的位置（秒）；拖动时界面显示它 */
    var lastTarget = 0.0
        private set

    /** 统计：跳转次数（精确 / 关键帧） */
    var exactSeeks = 0
        private set
    var keySeeks = 0
        private set

    val currentTime: Double get() = player.currentPosition / 1000.0

    fun begin(source: ScrubSource) {
        if (isScrubbing) return
        isScrubbing = true
        resumeAfterScrub = player.playWhenReady
        if (resumeAfterScrub) player.pause()
        runCatching { player.setScrubbingModeEnabled(true) }
        lastTarget = currentTime
        core.start(source)
        startLoop()
    }

    fun scrub(position: Double) {
        if (!isScrubbing) return
        core.scrub(position, now())
    }

    fun end(finalPosition: Double?) {
        if (!isScrubbing) return
        isScrubbing = false
        val command = core.finish(finalPosition)
        stopLoop()
        runCatching { player.setScrubbingModeEnabled(false) }
        if (command != null) send(command)
        if (resumeAfterScrub) player.play()
    }

    /** 播放器线程：一帧画面要显示了 */
    fun onFrameAboutToRender(): Boolean = awaitingFrame.getAndSet(false)

    /** 统计：跳转后画面出来的次数、等超时的次数、平均等了多久（毫秒） */
    var landed = 0
        private set
    var timeouts = 0
        private set
    private var landedTotal = 0.0
    val averageLandMs: Double get() = if (landed > 0) landedTotal / landed * 1000 else 0.0

    /** 主线程：跳转后的画面出来了 */
    fun frameShown() {
        if (seekSentAt == 0L) return
        awaitingFrame.set(false)
        val elapsed = (SystemClock.elapsedRealtimeNanos() - seekSentAt) / 1e9
        landed++
        landedTotal += elapsed
        seekSentAt = 0L
        if (seekExact) core.recordExactSeek(elapsed)
    }

    private fun seekInFlight(): Boolean {
        if (seekSentAt == 0L) return false
        // 半秒还没出画面（比如跳到同一帧不会再画）就不等了
        if (SystemClock.elapsedRealtimeNanos() - seekSentAt > 500_000_000L) {
            timeouts++
            // 精确跳转半秒还没出画面：至少要这么久，记进耗时（这样太慢的片子快速拖时会改用关键帧，画面跟得上手）
            if (seekExact) core.recordExactSeek(0.5)
            seekSentAt = 0L
            awaitingFrame.set(false)
            return false
        }
        return true
    }

    private fun send(command: SeekCommand) {
        player.setSeekParameters(if (command.exact) SeekParameters.EXACT else SeekParameters.CLOSEST_SYNC)
        seekExact = command.exact
        if (command.exact) exactSeeks++ else keySeeks++
        seekSentAt = SystemClock.elapsedRealtimeNanos()
        awaitingFrame.set(true)
        lastTarget = command.time
        player.seekTo((command.time * 1000).toLong())
    }

    /** 双击、按钮这类单次跳转：一律精确。 */
    fun jump(to: Double) {
        player.setSeekParameters(SeekParameters.EXACT)
        player.seekTo((to * 1000).toLong())
    }

    private fun startLoop() {
        if (frameLoopRunning) return
        frameLoopRunning = true
        Choreographer.getInstance().postFrameCallback(this)
    }

    private fun stopLoop() {
        frameLoopRunning = false
        Choreographer.getInstance().removeFrameCallback(this)
    }

    override fun doFrame(frameTimeNanos: Long) {
        if (!frameLoopRunning) return
        core.frame(now(), seekInFlight())?.let { send(it) }
        Choreographer.getInstance().postFrameCallback(this)
    }

    private fun now() = SystemClock.elapsedRealtimeNanos() / 1e9

    fun release() {
        stopLoop()
    }
}

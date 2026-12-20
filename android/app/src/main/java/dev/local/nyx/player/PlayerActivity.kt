package dev.local.nyx.player

import android.app.PendingIntent
import android.app.PictureInPictureParams
import android.app.RemoteAction
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ActivityInfo
import android.content.res.Configuration
import android.graphics.drawable.Icon
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.util.Rational
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.annotation.OptIn
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.core.content.ContextCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.lifecycleScope
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.testTagsAsResourceId
import android.util.Log
import dev.local.nyx.BuildConfig
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.VideoSize
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.ExoPlayer
import dev.local.nyx.MainActivity
import dev.local.nyx.NyxApp
import dev.local.nyx.R
import dev.local.nyx.core.DoubleTapAccumulator
import dev.local.nyx.core.PlayerOrientation
import dev.local.nyx.core.ScrubSource
import dev.local.nyx.core.SwipeSeek
import dev.local.nyx.core.TimeFormat
import dev.local.nyx.core.VideoShape
import dev.local.nyx.data.FrameGrabber
import dev.local.nyx.data.VideoItem
import dev.local.nyx.data.VideoSource
import dev.local.nyx.ui.NyxTheme
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * 播放界面（和 iOS 版的 PlayerViewController 一样的功能）：
 * 左右滑快进（全宽 60 秒）、进度条（手指往上移精调）、左半屏上下滑调亮度 0～200%、双击 ±10 秒、长按 2 倍速、
 * 续播、横竖屏跟着视频、画中画小窗、暂停时「设为封面」。
 */
@OptIn(UnstableApi::class)
@kotlin.OptIn(androidx.compose.ui.ExperimentalComposeUiApi::class)
class PlayerActivity : ComponentActivity() {
    private val app get() = NyxApp.instance

    lateinit var player: ExoPlayer
        private set
    lateinit var scrubber: ScrubDriver
        private set
    lateinit var brightness: BrightnessController
        private set

    // 界面状态（Compose 读）
    var item by mutableStateOf<VideoItem?>(null)
        private set
    var isReady by mutableStateOf(false)
        private set
    var wantsToPlay by mutableStateOf(false)
        private set
    var isBuffering by mutableStateOf(false)
        private set
    var position by mutableDoubleStateOf(0.0)
        private set
    var duration by mutableDoubleStateOf(0.0)
        private set
    var controlsVisible by mutableStateOf(true)
        private set
    var inPip by mutableStateOf(false)
        private set
    var orientation by mutableStateOf(PlayerOrientation.PORTRAIT)
        private set
    var speeding by mutableStateOf(false)
        private set
    var toast by mutableStateOf<String?>(null)
        private set
    var errorText by mutableStateOf<String?>(null)
        private set
    var brightnessShown by mutableStateOf(false)
        private set
    var brightnessTotal by mutableIntStateOf(100)
        private set
    var doubleTapTotal by mutableIntStateOf(0)
        private set
    /** 拖动提示：目标、变化量、精调档位 */
    var scrubTarget by mutableStateOf<Double?>(null)
        private set
    var scrubDelta by mutableStateOf<Double?>(null)
        private set
    var fineLevel by mutableIntStateOf(0)
        private set
    var interacting by mutableStateOf(false)

    val isPhone: Boolean get() = resources.configuration.smallestScreenWidthDp < 600

    private val doubleTaps = DoubleTapAccumulator()
    private var hideJob: Job? = null
    private var doubleTapJob: Job? = null
    private var toastJob: Job? = null
    private var brightnessJob: Job? = null
    private var saveJob: Job? = null
    private var swipeStart = 0.0
    private var brightnessStart = 100
    private var restoredPosition = false
    private var actionReceiverRegistered = false

    private val actionReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            when (intent.getStringExtra(EXTRA_ACTION)) {
                "play" -> play()
                "pause" -> pause()
                "back" -> jump(-10.0)
                "forward" -> jump(10.0)
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        WindowCompat.setDecorFitsSystemWindows(window, false)
        hideSystemBars()

        player = ExoPlayer.Builder(this)
            .setAudioAttributes(
                AudioAttributes.Builder().setUsage(C.USAGE_MEDIA).setContentType(C.AUDIO_CONTENT_TYPE_MOVIE).build(),
                true,
            )
            .setHandleAudioBecomingNoisy(true)
            .build()
        scrubber = ScrubDriver(player)
        brightness = BrightnessController(this, player)
        player.setVideoFrameMetadataListener { _, _, _, _ ->
            if (scrubber.onFrameAboutToRender()) runOnUiThread { scrubber.frameShown() }
        }
        player.addListener(listener)

        setContent {
            NyxTheme {
                androidx.compose.foundation.layout.Box(
                    androidx.compose.ui.Modifier.semantics { testTagsAsResourceId = true },
                ) { PlayerScreen(this@PlayerActivity) }
            }
        }
        ContextCompat.registerReceiver(this, actionReceiver, IntentFilter(ACTION_PIP), ContextCompat.RECEIVER_NOT_EXPORTED)
        actionReceiverRegistered = true
        // 返回键 / 返回手势：存进度、关掉播放界面（不进小窗）
        onBackPressedDispatcher.addCallback(this, object : androidx.activity.OnBackPressedCallback(true) {
            override fun handleOnBackPressed() = close()
        })
        load(intent)
        startTicker()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        val id = intent.getStringExtra(EXTRA_ID)
        if (id != null && id == item?.id) {
            // 首页又点了同一个视频（比如在小窗里放着）：接着放
            showControls()
            return
        }
        saveProgress()
        load(intent)
    }

    private fun load(intent: Intent) {
        val next = itemFrom(intent) ?: run { finish(); return }
        item = next
        isReady = false
        restoredPosition = false
        errorText = null
        duration = next.duration
        position = 0.0
        val start = app.playback.position(next.id)
        val media = MediaItem.fromUri(next.uri)
        if (start != null && start > 0) player.setMediaItem(media, (start * 1000).toLong()) else player.setMediaItem(media)
        position = start ?: 0.0
        player.prepare()
        play()
        applyInitialOrientation(VideoShape.of(next.width, next.height))
        lifecycleScope.launch {
            val result = withContext(Dispatchers.IO) { KeyFrameProbe.probe(this@PlayerActivity, next.uri) }
            if (item?.id != next.id) return@launch
            result.keyFrameInterval?.let { scrubber.core.keyFrameInterval = it }
            result.frameRate?.let { if (it > 1) scrubber.core.frameDuration = 1.0 / it }
        }
        showControls()
    }

    private val listener = object : Player.Listener {
        override fun onPlaybackStateChanged(state: Int) {
            when (state) {
                Player.STATE_READY -> {
                    if (!isReady) {
                        isReady = true
                        val d = player.duration
                        if (d != C.TIME_UNSET && d > 0) duration = d / 1000.0
                    }
                    isBuffering = false
                }
                Player.STATE_BUFFERING -> isBuffering = true
                Player.STATE_ENDED -> {
                    isBuffering = false
                    playbackEnded()
                }
                Player.STATE_IDLE -> isBuffering = false
            }
            updatePipParams()
        }

        override fun onIsPlayingChanged(isPlaying: Boolean) {
            if (isPlaying) window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            else window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            updatePipParams()
        }

        override fun onPlayWhenReadyChanged(playWhenReady: Boolean, reason: Int) {
            // 拔耳机、来电（失去音频焦点）时系统暂停：同步按钮
            if (!scrubber.isScrubbing && !speeding) wantsToPlay = playWhenReady
            if (!playWhenReady) {
                saveProgress()
                showControls()
            } else {
                scheduleAutoHide()
            }
            updatePipParams()
        }

        override fun onRenderedFirstFrame() {
            // 跳转后第一帧画面出来了（拖动时等它再发下一次跳转）
            scrubber.frameShown()
        }

        override fun onVideoSizeChanged(videoSize: VideoSize) {
            val current = item ?: return
            if ((current.width <= 0 || current.height <= 0) && videoSize.width > 0) {
                val w = (videoSize.width * videoSize.pixelWidthHeightRatio).toInt()
                applyInitialOrientation(VideoShape.of(w, videoSize.height))
            }
            updatePipParams()
        }

        override fun onPlayerError(error: PlaybackException) {
            errorText = "这个视频放不了：${error.errorCodeName}"
            showControls()
        }
    }

    // MARK: - 播放

    fun play() {
        if (player.playbackState == Player.STATE_ENDED) player.seekTo(0)
        wantsToPlay = true
        player.play()
        scheduleAutoHide()
    }

    fun pause() {
        wantsToPlay = false
        player.pause()
        saveProgress()
        showControls()
    }

    fun togglePlay() {
        if (wantsToPlay) pause() else play()
    }

    fun jump(seconds: Double) {
        if (!isReady) return
        val target = SwipeSeek.clamp(player.currentPosition / 1000.0 + seconds, duration)
        scrubber.jump(target)
        position = target
    }

    private fun playbackEnded() {
        item?.let { app.playback.save(it.id, duration, duration, notify = false) }
        wantsToPlay = false
        showControls()
    }

    private fun startTicker() {
        lifecycleScope.launch {
            var sinceSave = 0
            while (isActive) {
                delay(250)
                probeTick++
                if (BuildConfig.DEBUG && probeTick % 4 == 0) logProbe()
                if (!scrubber.isScrubbing && scrubTarget == null) {
                    position = player.currentPosition / 1000.0
                }
                if (player.isPlaying && !interacting && !scrubber.isScrubbing) {
                    sinceSave++
                    if (sinceSave >= 20) { // 每 5 秒存一次进度
                        sinceSave = 0
                        saveProgress()
                    }
                }
            }
        }
    }

    private var probeTick = 0

    /** 调试包：每秒在日志里打一行状态，自动测试读它（正式包里没有）。 */
    fun logProbe(event: String = "tick") {
        if (!BuildConfig.DEBUG) return
        Log.d(
            "NyxProbe",
            "event=$event pos=${"%.2f".format(player.currentPosition / 1000.0)} dur=${"%.1f".format(duration)} ready=$isReady " +
                "playing=${player.isPlaying} wants=$wantsToPlay speed=${player.playbackParameters.speed} controls=$controlsVisible " +
                "seeks=${scrubber.exactSeeks}/${scrubber.keySeeks} land=${scrubber.landed}/${scrubber.timeouts}/${"%.0f".format(scrubber.averageLandMs)} cost=${"%.0f".format(scrubber.core.forwardSeekCost * 1000)}/${"%.0f".format(scrubber.core.backwardSeekCost * 1000)} " +
                "gop=${"%.2f".format(scrubber.core.keyFrameInterval)} bright=${brightness.total} max=${brightness.maxTotal} boost=${brightness.isBoosting} " +
                "pip=$inPip orient=$orientation dt=$doubleTapTotal err=${errorText != null}",
        )
    }

    fun saveProgress() {
        val current = item ?: return
        if (!isReady || scrubber.isScrubbing) return
        val pos = player.currentPosition / 1000.0
        if (player.playbackState == Player.STATE_ENDED) return
        app.playback.save(current.id, pos, duration, notify = false)
    }

    // MARK: - 控制栏

    fun showControls() {
        controlsVisible = true
        scheduleAutoHide()
    }

    fun toggleControls() {
        // 连续双击快进的 0.75 秒内，单击不切换控制栏
        if (doubleTaps.total != 0) return
        if (controlsVisible) {
            controlsVisible = false
            hideJob?.cancel()
        } else {
            showControls()
        }
    }

    /** 播放中 4 秒没操作就隐藏控制栏；暂停时一直显示。 */
    fun scheduleAutoHide() {
        hideJob?.cancel()
        if (!controlsVisible || !wantsToPlay) return
        hideJob = lifecycleScope.launch {
            delay(4000)
            if (wantsToPlay && !interacting && !scrubber.isScrubbing && !speeding) controlsVisible = false
        }
    }

    fun close() {
        saveProgress()
        // 关的时候不要自动进小窗
        wantsToPlay = false
        player.pause()
        updatePipParams()
        finish()
    }

    // MARK: - 左右滑

    fun beginSwipe() {
        if (!isReady || duration <= 0) return
        hideJob?.cancel()
        interacting = true
        swipeStart = scrubber.currentTime
        scrubTarget = swipeStart
        scrubDelta = 0.0
        scrubber.begin(ScrubSource.SWIPE)
    }

    fun updateSwipe(dxPx: Float, widthPx: Float) {
        if (!scrubber.isScrubbing) return
        val target = SwipeSeek.target(swipeStart, dxPx.toDouble(), widthPx.toDouble(), duration)
        scrubTarget = target
        scrubDelta = target - swipeStart
        position = target
        scrubber.scrub(target)
    }

    fun endSwipe() {
        if (!scrubber.isScrubbing) {
            interacting = false
            return
        }
        scrubber.end(scrubTarget)
        scrubTarget?.let { position = it }
        scrubTarget = null
        scrubDelta = null
        interacting = false
        scheduleAutoHide()
    }

    // MARK: - 进度条

    fun seekBarBegan(value: Double) {
        if (!isReady) return
        hideJob?.cancel()
        interacting = true
        scrubber.begin(ScrubSource.SEEK_BAR)
        seekBarChanged(value)
    }

    fun seekBarChanged(value: Double) {
        if (!scrubber.isScrubbing) return
        position = value
        scrubber.scrub(value)
        if (fineLevel > 0) scrubTarget = value
    }

    fun seekBarFineLevel(level: Int) {
        fineLevel = level
        scrubTarget = if (level > 0) position else null
        scrubDelta = null
    }

    fun seekBarEnded(value: Double) {
        if (!scrubber.isScrubbing) {
            interacting = false
            return
        }
        scrubber.end(value)
        position = value
        fineLevel = 0
        scrubTarget = null
        interacting = false
        scheduleAutoHide()
    }

    // MARK: - 亮度

    fun beginBrightness() {
        brightnessJob?.cancel()
        interacting = true
        brightnessStart = brightness.startTotal()
        brightnessTotal = brightnessStart
        brightnessShown = true
    }

    fun updateBrightness(dragUpDp: Double) {
        val total = dev.local.nyx.core.BrightnessLevel.total(brightnessStart, dragUpDp, brightness.maxTotal)
        brightness.apply(total, final = false)
        brightnessTotal = brightness.total
    }

    fun endBrightness() {
        brightness.apply(brightnessTotal, final = true)
        brightnessTotal = brightness.total
        interacting = false
        brightnessJob?.cancel()
        brightnessJob = lifecycleScope.launch {
            delay(600)
            brightnessShown = false
        }
        scheduleAutoHide()
    }

    // MARK: - 双击、长按

    fun doubleTap(forward: Boolean) {
        if (!isReady || duration <= 0) return
        doubleTapTotal = doubleTaps.register(forward)
        jump(if (forward) 10.0 else -10.0)
        doubleTapJob?.cancel()
        doubleTapJob = lifecycleScope.launch {
            delay(750)
            doubleTaps.reset()
            doubleTapTotal = 0
        }
        scheduleAutoHide()
    }

    fun longPressBegan() {
        if (!isReady || !wantsToPlay || !player.isPlaying) return
        speeding = true
        hideJob?.cancel()
        player.setPlaybackSpeed(2f)
    }

    fun longPressEnded() {
        if (!speeding) return
        speeding = false
        player.setPlaybackSpeed(1f)
        scheduleAutoHide()
    }

    // MARK: - 设为封面（暂停时）

    fun setCover() {
        val current = item ?: return
        val at = player.currentPosition / 1000.0
        lifecycleScope.launch {
            val bitmap = withContext(Dispatchers.IO) {
                FrameGrabber(this@PlayerActivity, current).use { it.frame(at, 1280, exact = true) }
            }
            if (bitmap == null) {
                showToast("没截到这一帧")
                return@launch
            }
            app.thumbnails.choose(current, at, bitmap)
            showToast("已设为封面（${TimeFormat.clock(at)}）")
        }
    }

    fun showToast(text: String) {
        toast = text
        toastJob?.cancel()
        toastJob = lifecycleScope.launch {
            delay(2500)
            toast = null
        }
    }

    // MARK: - 横竖屏

    private fun applyInitialOrientation(shape: VideoShape) {
        orientation = PlayerOrientation.initial(shape)
        applyOrientation()
    }

    fun toggleOrientation() {
        orientation = orientation.toggled
        applyOrientation()
    }

    private fun applyOrientation() {
        // 平板跟着设备方向转，手机跟着视频
        requestedOrientation = when {
            !isPhone -> ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
            orientation == PlayerOrientation.LANDSCAPE -> ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
            else -> ActivityInfo.SCREEN_ORIENTATION_SENSOR_PORTRAIT
        }
    }

    private fun hideSystemBars() {
        val controller = WindowInsetsControllerCompat(window, window.decorView)
        controller.systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        controller.hide(WindowInsetsCompat.Type.systemBars())
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) hideSystemBars()
    }

    // MARK: - 画中画

    val pipSupported: Boolean
        get() = packageManager.hasSystemFeature(android.content.pm.PackageManager.FEATURE_PICTURE_IN_PICTURE)

    private fun pipParams(): PictureInPictureParams {
        val builder = PictureInPictureParams.Builder()
        val size = player.videoSize
        val w = if (size.width > 0) (size.width * size.pixelWidthHeightRatio).toInt() else item?.width ?: 16
        val h = if (size.height > 0) size.height else item?.height ?: 9
        if (w > 0 && h > 0) {
            val ratio = (w.toDouble() / h).coerceIn(1 / 2.39, 2.39)
            builder.setAspectRatio(Rational((ratio * 1000).toInt(), 1000))
        }
        builder.setActions(pipActions())
        if (Build.VERSION.SDK_INT >= 31) {
            builder.setAutoEnterEnabled(wantsToPlay && isReady)
            builder.setSeamlessResizeEnabled(true)
        }
        return builder.build()
    }

    private fun pipActions(): List<RemoteAction> {
        fun action(key: String, icon: Int, title: String, code: Int): RemoteAction {
            val intent = Intent(ACTION_PIP).setPackage(packageName).putExtra(EXTRA_ACTION, key)
            val pending = PendingIntent.getBroadcast(this, code, intent, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
            return RemoteAction(Icon.createWithResource(this, icon), title, title, pending)
        }
        return listOf(
            action("back", R.drawable.ic_replay_10, "后退 10 秒", 1),
            if (wantsToPlay) action("pause", R.drawable.ic_pause, "暂停", 2) else action("play", R.drawable.ic_play, "播放", 3),
            action("forward", R.drawable.ic_forward_10, "前进 10 秒", 4),
        )
    }

    private fun updatePipParams() {
        if (!pipSupported) return
        runCatching { setPictureInPictureParams(pipParams()) }
    }

    /** 小窗按钮：先开始播放、开小窗，再回到首页。 */
    fun enterPipFromButton() {
        if (!pipSupported) return
        play()
        val ok = runCatching { enterPictureInPictureMode(pipParams()) }.getOrDefault(false)
        if (ok) {
            startActivity(Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT))
        }
    }

    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        // 安卓 12 以前没有「自动进小窗」：播放中按了 Home 就自己进
        if (Build.VERSION.SDK_INT < 31 && pipSupported && wantsToPlay && isReady) {
            runCatching { enterPictureInPictureMode(pipParams()) }
        }
    }

    override fun onPictureInPictureModeChanged(isInPictureInPictureMode: Boolean, newConfig: Configuration) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        inPip = isInPictureInPictureMode
        if (!isInPictureInPictureMode) {
            if (lifecycle.currentState == Lifecycle.State.CREATED) {
                // 点了小窗上的叉：关掉
                close()
            } else {
                hideSystemBars()
                applyOrientation()
                showControls()
            }
        } else {
            controlsVisible = false
        }
    }

    // MARK: - 生命周期

    override fun onStart() {
        super.onStart()
        brightness.reapply()
    }

    override fun onStop() {
        super.onStop()
        if (!inPip && !isChangingConfigurations) {
            // 切到后台（没进小窗）：暂停、存进度、亮度还给系统
            if (wantsToPlay) {
                player.pause()
                wantsToPlay = false
            }
            saveProgress()
            brightness.restoreSystem()
        }
        app.playback.notifyChanged()
    }

    override fun onDestroy() {
        saveProgress()
        app.playback.notifyChanged()
        if (actionReceiverRegistered) runCatching { unregisterReceiver(actionReceiver) }
        scrubber.release()
        player.removeListener(listener)
        player.release()
        brightness.restoreSystem()
        super.onDestroy()
    }

    companion object {
        private const val EXTRA_ID = "id"
        private const val EXTRA_NAME = "name"
        private const val EXTRA_DURATION = "duration"
        private const val EXTRA_WIDTH = "width"
        private const val EXTRA_HEIGHT = "height"
        private const val EXTRA_SIZE = "size"
        private const val EXTRA_MEDIA = "media"
        private const val EXTRA_LOCATION = "location"
        private const val ACTION_PIP = "dev.local.nyx.PIP_ACTION"
        private const val EXTRA_ACTION = "action"

        fun start(context: Context, item: VideoItem) {
            val intent = Intent(context, PlayerActivity::class.java)
                .setData(item.uri)
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                .putExtra(EXTRA_ID, item.id)
                .putExtra(EXTRA_NAME, item.fileName)
                .putExtra(EXTRA_DURATION, item.duration)
                .putExtra(EXTRA_WIDTH, item.width)
                .putExtra(EXTRA_HEIGHT, item.height)
                .putExtra(EXTRA_SIZE, item.size)
                .putExtra(EXTRA_MEDIA, item.isMedia)
                .putExtra(EXTRA_LOCATION, item.location)
            context.startActivity(intent)
        }

        private fun itemFrom(intent: Intent): VideoItem? {
            val uri: Uri = intent.data ?: return null
            val id = intent.getStringExtra(EXTRA_ID) ?: return null
            return VideoItem(
                id = id,
                uri = uri,
                fileName = intent.getStringExtra(EXTRA_NAME) ?: "视频",
                duration = intent.getDoubleExtra(EXTRA_DURATION, 0.0),
                width = intent.getIntExtra(EXTRA_WIDTH, 0),
                height = intent.getIntExtra(EXTRA_HEIGHT, 0),
                size = intent.getLongExtra(EXTRA_SIZE, 0),
                added = 0,
                source = if (intent.getBooleanExtra(EXTRA_MEDIA, true)) VideoSource.MEDIA else VideoSource.FOLDER,
                location = intent.getStringExtra(EXTRA_LOCATION),
                mimeType = null,
            )
        }
    }
}

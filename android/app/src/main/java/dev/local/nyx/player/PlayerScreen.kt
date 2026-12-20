package dev.local.nyx.player

import android.view.ViewGroup
import android.widget.FrameLayout
import androidx.annotation.OptIn
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.awaitTouchSlopOrCancellation
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.drag
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBackIos
import androidx.compose.material.icons.rounded.Forward10
import androidx.compose.material.icons.rounded.Image
import androidx.compose.material.icons.rounded.Pause
import androidx.compose.material.icons.rounded.PictureInPictureAlt
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.Replay10
import androidx.compose.material.icons.rounded.ScreenRotation
import androidx.compose.material.icons.rounded.WbSunny
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.media3.common.util.UnstableApi
import androidx.media3.ui.AspectRatioFrameLayout
import androidx.media3.ui.PlayerView
import dev.local.nyx.core.BrightnessLevel
import dev.local.nyx.core.FineScrub
import dev.local.nyx.core.PanAxis
import dev.local.nyx.core.TimeFormat
import dev.local.nyx.ui.Palette
import kotlinx.coroutines.delay
import kotlin.math.abs

private enum class PanMode { NONE, SEEK, BRIGHTNESS }

@OptIn(UnstableApi::class)
@Composable
fun PlayerScreen(activity: PlayerActivity) {
    Box(
        Modifier
            .fillMaxSize()
            .background(Color.Black),
    ) {
        AndroidView(
            factory = { context ->
                PlayerView(context).apply {
                    layoutParams = FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
                    useController = false
                    resizeMode = AspectRatioFrameLayout.RESIZE_MODE_FIT
                    setShutterBackgroundColor(android.graphics.Color.BLACK)
                    setKeepContentOnPlayerReset(true)
                    player = activity.player
                }
            },
            modifier = Modifier.fillMaxSize(),
        )
        if (activity.inPip) return@Box

        GestureLayer(activity)
        Spinner(activity)

        AnimatedVisibility(activity.controlsVisible, enter = fadeIn(), exit = fadeOut()) {
            Controls(activity)
        }
        ScrubHud(activity)
        BrightnessHud(activity)
        DoubleTapIndicator(activity)

        if (activity.speeding) {
            Pill(
                "2.0 倍速",
                Modifier
                    .align(Alignment.TopCenter)
                    .windowInsetsPadding(WindowInsets.safeDrawing)
                    .padding(top = 60.dp),
            )
        }
        activity.toast?.let {
            Pill(
                it,
                Modifier
                    .align(Alignment.BottomCenter)
                    .windowInsetsPadding(WindowInsets.safeDrawing)
                    .padding(bottom = 72.dp),
            )
        }
        activity.errorText?.let {
            Text(
                it,
                color = Color.White,
                fontSize = 15.sp,
                modifier = Modifier
                    .align(Alignment.Center)
                    .background(Color.Black.copy(alpha = 0.6f), RoundedCornerShape(12.dp))
                    .padding(16.dp),
            )
        }
    }
}

/** 整个画面上的手势：单击、双击、长按、左右滑、左半屏上下滑。 */
@Composable
private fun GestureLayer(activity: PlayerActivity) {
    Box(
        Modifier
            .fillMaxSize()
            .testTag("player.surface")
            .pointerInput(Unit) {
                detectTapGestures(
                    onTap = { activity.toggleControls() },
                    onDoubleTap = { offset -> activity.doubleTap(forward = offset.x >= size.width / 2f) },
                    onLongPress = { activity.longPressBegan() },
                    onPress = {
                        tryAwaitRelease()
                        activity.longPressEnded()
                    },
                )
            }
            .pointerInput(Unit) {
                awaitEachGesture {
                    val down = awaitFirstDown(requireUnconsumed = false)
                    // 最上、最下边缘留给系统手势（通知栏、回桌面）
                    val edge = 24.dp.toPx()
                    if (down.position.y < edge || down.position.y > size.height - edge) return@awaitEachGesture
                    val started = awaitTouchSlopOrCancellation(down.id) { change, _ -> change.consume() }
                        ?: return@awaitEachGesture
                    val moved = started.position - down.position
                    val axis = PanAxis.decide(moved.x.toDouble(), moved.y.toDouble())
                    val mode = when {
                        axis == PanAxis.HORIZONTAL && activity.isReady -> PanMode.SEEK
                        axis == PanAxis.VERTICAL && down.position.x < size.width / 2f -> PanMode.BRIGHTNESS
                        else -> PanMode.NONE
                    }
                    when (mode) {
                        PanMode.SEEK -> activity.beginSwipe()
                        PanMode.BRIGHTNESS -> activity.beginBrightness()
                        PanMode.NONE -> {}
                    }
                    // 从「确认开始滑动」的那一点开始算
                    val origin = started.position
                    val width = size.width.toFloat()
                    drag(started.id) { change ->
                        val delta = change.position - origin
                        when (mode) {
                            PanMode.SEEK -> activity.updateSwipe(delta.x, width)
                            PanMode.BRIGHTNESS -> activity.updateBrightness((-delta.y / density).toDouble())
                            PanMode.NONE -> {}
                        }
                        change.consume()
                    }
                    when (mode) {
                        PanMode.SEEK -> activity.endSwipe()
                        PanMode.BRIGHTNESS -> activity.endBrightness()
                        PanMode.NONE -> {}
                    }
                }
            },
    )
}

@Composable
private fun Controls(activity: PlayerActivity) {
    val item = activity.item
    Box(Modifier.fillMaxSize()) {
        Box(
            Modifier
                .fillMaxSize()
                .background(Color.Black.copy(alpha = 0.3f)),
        )
        Box(
            Modifier
                .fillMaxSize()
                .windowInsetsPadding(WindowInsets.safeDrawing),
        ) {
            // 顶部：返回、标题、设为封面 / 小窗 / 横竖屏
            Row(
                Modifier
                    .fillMaxWidth()
                    .padding(start = 6.dp, end = 12.dp, top = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                RoundIcon(Icons.AutoMirrored.Rounded.ArrowBackIos, "返回", 44.dp, 20.dp, tag = "player.close") { activity.close() }
                Text(
                    item?.title ?: "",
                    color = Color.White,
                    fontSize = 16.sp,
                    fontWeight = FontWeight.SemiBold,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier
                        .weight(1f)
                        .padding(horizontal = 4.dp),
                )
                Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                    if (activity.isReady && !activity.wantsToPlay) {
                        PillButton("设为封面", Icons.Rounded.Image, tag = "player.setCover") { activity.setCover() }
                    }
                    if (activity.pipSupported) {
                        PillButton(null, Icons.Rounded.PictureInPictureAlt, tag = "player.pip") { activity.enterPipFromButton() }
                    }
                    if (activity.isPhone) {
                        PillButton(activity.orientation.buttonTitle, Icons.Rounded.ScreenRotation, tag = "player.rotate") {
                            activity.toggleOrientation()
                        }
                    }
                }
            }
            // 中间：后退 10 秒、播放 / 暂停、前进 10 秒
            if (!activity.isBuffering || activity.isReady) {
                Row(
                    Modifier.align(Alignment.Center),
                    horizontalArrangement = Arrangement.spacedBy(44.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    RoundIcon(Icons.Rounded.Replay10, "后退 10 秒", 56.dp, 34.dp) { activity.jump(-10.0) }
                    Box(
                        Modifier
                            .size(72.dp)
                            .clip(CircleShape)
                            .background(Color.Black.copy(alpha = 0.3f))
                            .clickable { activity.togglePlay() }
                            .testTag("player.playPause"),
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(
                            if (activity.wantsToPlay) Icons.Rounded.Pause else Icons.Rounded.PlayArrow,
                            if (activity.wantsToPlay) "暂停" else "播放",
                            tint = Color.White,
                            modifier = Modifier.size(40.dp),
                        )
                    }
                    RoundIcon(Icons.Rounded.Forward10, "前进 10 秒", 56.dp, 34.dp) { activity.jump(10.0) }
                }
            }
            // 底部：时间和进度条
            Column(
                Modifier
                    .align(Alignment.BottomCenter)
                    .fillMaxWidth()
                    .padding(horizontal = 12.dp)
                    .padding(bottom = 6.dp),
            ) {
                Row(Modifier.padding(horizontal = 10.dp)) {
                    TimeText(TimeFormat.clock(activity.position), Modifier.testTag("player.currentTime"))
                    Spacer(Modifier.weight(1f))
                    TimeText(TimeFormat.clock(activity.duration))
                }
                SeekBar(
                    value = activity.position,
                    duration = activity.duration,
                    onBegin = activity::seekBarBegan,
                    onChange = activity::seekBarChanged,
                    onFineLevel = activity::seekBarFineLevel,
                    onEnd = activity::seekBarEnded,
                )
            }
        }
    }
}

@Composable
private fun TimeText(text: String, modifier: Modifier = Modifier) {
    Text(
        text,
        color = Color.White.copy(alpha = 0.9f),
        fontSize = 12.sp,
        fontWeight = FontWeight.Medium,
        style = TextStyle(fontFeatureSettings = "tnum"),
        modifier = modifier,
    )
}

@Composable
private fun RoundIcon(icon: ImageVector, label: String, box: Dp, iconSize: Dp, tag: String? = null, onClick: () -> Unit) {
    Box(
        Modifier
            .size(box)
            .clip(CircleShape)
            .clickable(onClick = onClick)
            .let { if (tag != null) it.testTag(tag) else it },
        contentAlignment = Alignment.Center,
    ) {
        Icon(icon, label, tint = Color.White, modifier = Modifier.size(iconSize))
    }
}

@Composable
private fun PillButton(text: String?, icon: ImageVector, tag: String, onClick: () -> Unit) {
    Row(
        Modifier
            .height(34.dp)
            .clip(RoundedCornerShape(50))
            .background(Color.Black.copy(alpha = 0.45f))
            .clickable(onClick = onClick)
            .padding(horizontal = if (text == null) 9.dp else 12.dp)
            .testTag(tag),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(icon, text ?: "小窗播放", tint = Color.White, modifier = Modifier.size(16.dp))
        if (text != null) {
            Text(" $text", color = Color.White, fontSize = 14.sp, fontWeight = FontWeight.SemiBold)
        }
    }
}

@Composable
private fun Pill(text: String, modifier: Modifier = Modifier) {
    Text(
        text,
        color = Color.White,
        fontSize = 14.sp,
        fontWeight = FontWeight.SemiBold,
        modifier = modifier
            .background(Color.Black.copy(alpha = 0.5f), RoundedCornerShape(50))
            .padding(horizontal = 14.dp, vertical = 7.dp),
    )
}

/** 进度条：按下跳到手指位置，之后按手指的相对移动前进；手指往上移进入精调（1/4、1/16、逐帧）。 */
@Composable
private fun SeekBar(
    value: Double,
    duration: Double,
    onBegin: (Double) -> Unit,
    onChange: (Double) -> Unit,
    onFineLevel: (Int) -> Unit,
    onEnd: (Double) -> Unit,
) {
    var dragging by remember { mutableStateOf(false) }
    val fraction = if (duration > 0) (value / duration).toFloat().coerceIn(0f, 1f) else 0f
    Box(
        Modifier
            .fillMaxWidth()
            .height(46.dp)
            .testTag("player.seekBar")
            .pointerInput(duration) {
                awaitEachGesture {
                    val down = awaitFirstDown()
                    down.consume()
                    if (duration <= 0) return@awaitEachGesture
                    val edge = 10.dp.toPx()
                    val track = (size.width - edge * 2).coerceAtLeast(1f)
                    var position = (((down.position.x - edge) / track).coerceIn(0f, 1f) * duration)
                    var level = 0
                    var lastX = down.position.x
                    dragging = true
                    onBegin(position)
                    drag(down.id) { change ->
                        val lift = ((down.position.y - change.position.y) / density).toDouble()
                        val newLevel = FineScrub.level(lift)
                        if (newLevel != level) {
                            level = newLevel
                            onFineLevel(level)
                        }
                        val dx = change.position.x - lastX
                        lastX = change.position.x
                        position = FineScrub.advance(position, dx.toDouble(), track.toDouble(), duration, level)
                        onChange(position)
                        change.consume()
                    }
                    dragging = false
                    if (level != 0) onFineLevel(0)
                    onEnd(position)
                }
            },
        contentAlignment = Alignment.BottomCenter,
    ) {
        Canvas(
            Modifier
                .fillMaxWidth()
                .height(32.dp),
        ) {
            val edge = 10.dp.toPx()
            val trackWidth = size.width - edge * 2
            val trackHeight = (if (dragging) 6.dp else 4.dp).toPx()
            val y = size.height / 2
            drawRoundRect(
                Color.White.copy(alpha = 0.25f),
                topLeft = Offset(edge, y - trackHeight / 2),
                size = Size(trackWidth, trackHeight),
                cornerRadius = CornerRadius(trackHeight / 2),
            )
            drawRoundRect(
                Brush.horizontalGradient(listOf(Palette.orangeDeep, Palette.orangeLight), startX = edge, endX = edge + trackWidth),
                topLeft = Offset(edge, y - trackHeight / 2),
                size = Size(trackWidth * fraction, trackHeight),
                cornerRadius = CornerRadius(trackHeight / 2),
            )
            val center = Offset(edge + trackWidth * fraction, y)
            val thumb = (if (dragging) 8.dp else 6.dp).toPx()
            if (dragging) drawCircle(Palette.orange.copy(alpha = 0.35f), thumb + 6.dp.toPx(), center)
            drawCircle(Color.Black.copy(alpha = 0.25f), thumb + 1.dp.toPx(), center)
            drawCircle(Color.White, thumb, center)
        }
    }
}

/** 拖动提示：屏幕顶部一个小胶囊「目标时间 / 总时长  +0:12」；进度条精调时换成橙色小标签；控制栏隐藏时最底部一条细进度线。 */
@Composable
private fun ScrubHud(activity: PlayerActivity) {
    val target = activity.scrubTarget ?: return
    Box(
        Modifier
            .fillMaxSize()
            .windowInsetsPadding(WindowInsets.safeDrawing),
    ) {
        val top = if (activity.controlsVisible) 60.dp else 12.dp
        val fine = FineScrub.label(activity.fineLevel)
        if (fine != null) {
            Text(
                fine,
                color = Palette.chipText,
                fontSize = 12.sp,
                fontWeight = FontWeight.SemiBold,
                modifier = Modifier
                    .align(Alignment.TopCenter)
                    .padding(top = top)
                    .background(Palette.orange.copy(alpha = 0.9f), RoundedCornerShape(50))
                    .padding(horizontal = 12.dp, vertical = 5.dp),
            )
        } else {
            val delta = activity.scrubDelta
            Text(
                buildAnnotatedString {
                    withStyle(SpanStyle(color = Color.White, fontWeight = FontWeight.SemiBold)) { append(TimeFormat.clock(target)) }
                    withStyle(SpanStyle(color = Color.White.copy(alpha = 0.7f))) { append(" / " + TimeFormat.clock(activity.duration)) }
                    if (delta != null) {
                        withStyle(SpanStyle(color = Palette.orangeLight, fontWeight = FontWeight.SemiBold)) { append("  " + TimeFormat.delta(delta)) }
                    }
                },
                fontSize = 15.sp,
                style = TextStyle(fontFeatureSettings = "tnum"),
                modifier = Modifier
                    .align(Alignment.TopCenter)
                    .padding(top = top)
                    .background(Color.Black.copy(alpha = 0.45f), RoundedCornerShape(50))
                    .padding(horizontal = 14.dp, vertical = 6.dp),
            )
        }
    }
    if (!activity.controlsVisible && activity.duration > 0) {
        Box(Modifier.fillMaxSize(), contentAlignment = Alignment.BottomStart) {
            Box(Modifier.fillMaxWidth().height(2.dp).background(Color.White.copy(alpha = 0.18f)))
            Box(
                Modifier
                    .fillMaxWidth((target / activity.duration).toFloat().coerceIn(0f, 1f))
                    .height(2.dp)
                    .background(Palette.warmGradient),
            )
        }
    }
}

/** 竖向亮度条：0～100% 白色，超过 100%（画面增亮）的那一段是橙色。放在右边，左手调亮度时不会被手指挡住。 */
@Composable
private fun BrightnessHud(activity: PlayerActivity) {
    AnimatedVisibility(activity.brightnessShown, enter = fadeIn(), exit = fadeOut(), modifier = Modifier.fillMaxSize()) {
        Box(Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing)) {
            val total = activity.brightnessTotal
            val maxTotal = activity.brightness.maxTotal
            Column(
                Modifier
                    .align(Alignment.CenterEnd)
                    .padding(end = 24.dp)
                    .width(46.dp)
                    .height(190.dp)
                    .background(Color.Black.copy(alpha = 0.55f), RoundedCornerShape(23.dp))
                    .padding(vertical = 14.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Text(
                    "$total%",
                    color = if (total > BrightnessLevel.SCREEN_MAX) Palette.orange else Color.White,
                    fontSize = 11.5.sp,
                    fontWeight = FontWeight.SemiBold,
                    maxLines = 1,
                )
                Canvas(
                    Modifier
                        .padding(vertical = 10.dp)
                        .width(8.dp)
                        .weight(1f),
                ) {
                    val radius = CornerRadius(size.width / 2)
                    drawRoundRect(Color.White.copy(alpha = 0.2f), cornerRadius = radius)
                    val normal = minOf(total, BrightnessLevel.SCREEN_MAX).toFloat() / maxTotal
                    val boost = maxOf(total - BrightnessLevel.SCREEN_MAX, 0).toFloat() / maxTotal
                    val normalHeight = size.height * normal
                    drawRoundRect(Color.White, topLeft = Offset(0f, size.height - normalHeight), size = Size(size.width, normalHeight), cornerRadius = radius)
                    if (boost > 0) {
                        val boostHeight = size.height * boost
                        drawRoundRect(
                            Palette.orange,
                            topLeft = Offset(0f, size.height - normalHeight - boostHeight),
                            size = Size(size.width, boostHeight),
                            cornerRadius = radius,
                        )
                    }
                }
                Icon(Icons.Rounded.WbSunny, null, tint = Color.White, modifier = Modifier.size(18.dp))
            }
        }
    }
}

@Composable
private fun DoubleTapIndicator(activity: PlayerActivity) {
    val total = activity.doubleTapTotal
    if (total == 0) return
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val forward = total > 0
        Box(
            Modifier
                .fillMaxHeight()
                .width(maxWidth / 2)
                .offset(x = if (forward) maxWidth / 2 else 0.dp)
                .background(
                    Brush.horizontalGradient(
                        if (forward) listOf(Color.Transparent, Color.White.copy(alpha = 0.12f))
                        else listOf(Color.White.copy(alpha = 0.12f), Color.Transparent),
                    ),
                ),
            contentAlignment = Alignment.Center,
        ) {
            Text(
                if (forward) "${abs(total)} 秒 »" else "« ${abs(total)} 秒",
                color = Color.White,
                fontSize = 17.sp,
                fontWeight = FontWeight.Bold,
                modifier = Modifier.shadow(0.dp),
            )
        }
    }
}

/** 转圈：缓冲超过 0.6 秒才显示，拖动时从不显示。 */
@Composable
private fun Spinner(activity: PlayerActivity) {
    val buffering = (activity.isBuffering || !activity.isReady) && activity.errorText == null && !activity.scrubber.isScrubbing
    var shown by remember { mutableStateOf(false) }
    LaunchedEffect(buffering) {
        shown = false
        if (buffering) {
            delay(600)
            shown = true
        }
    }
    if (shown && buffering) {
        Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
            CircularProgressIndicator(color = Color.White, strokeWidth = 3.dp, modifier = Modifier.size(40.dp))
        }
    }
}


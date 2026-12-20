package dev.local.nyx.ui.home

import android.graphics.Bitmap
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.testTagsAsResourceId
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import dev.local.nyx.NyxApp
import dev.local.nyx.core.ThumbnailPicker
import dev.local.nyx.core.TimeFormat
import dev.local.nyx.data.FrameGrabber
import dev.local.nyx.data.VideoItem
import dev.local.nyx.ui.CapsuleButton
import dev.local.nyx.ui.Palette
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.ExecutorCoroutineDispatcher
import kotlinx.coroutines.Job
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.util.Locale
import java.util.concurrent.Executors
import kotlin.math.max
import kotlin.math.min

/** 一个截图器配一条自己的线程（MediaMetadataRetriever 不能多线程同时用）。三种截图（推荐 / 松手挑帧 / 拖动预览）各一个，互不排队。 */
private class GrabberLane(context: android.content.Context, item: VideoItem) {
    val grabber = FrameGrabber(context, item)
    private val executor = Executors.newSingleThreadExecutor()
    val dispatcher: ExecutorCoroutineDispatcher = executor.asCoroutineDispatcher()
    fun close() {
        executor.execute { grabber.close() }
        dispatcher.close()
    }
}

/**
 * 重选缩略图（和 iOS 1.3.2～1.3.6 一样）：
 * - 推荐：12 张候选（整段 3%～95%），每张在那个时间点前后挑最清楚的一帧；「换一批」换 12 个新时间点；点一张就存。
 * - 拖动选帧：拖时间轴看画面，松手在前后 0.5 秒里挑最清楚的那帧放大给看，点「用这张当封面」才存。
 * 选过的一直记住；「恢复自动挑选」回到自动挑的。
 */
@OptIn(androidx.compose.ui.ExperimentalComposeUiApi::class)
@Composable
fun ThumbnailChoiceDialog(item: VideoItem, onDismiss: () -> Unit) {
    val context = LocalContext.current
    val thumbs = NyxApp.instance.thumbnails
    val scope = rememberCoroutineScope()
    var tab by remember { mutableIntStateOf(0) }
    val chosen = remember(thumbs.version) { thumbs.chosenSeconds(item) }
    val duration = if (item.duration > 0) item.duration else 10.0

    Dialog(onDismissRequest = onDismiss, properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
        Column(
            Modifier
                .fillMaxSize()
                .semantics { testTagsAsResourceId = true }
                .background(Palette.background)
                .windowInsetsPadding(WindowInsets.safeDrawing),
        ) {
            Row(Modifier.fillMaxWidth().padding(horizontal = 6.dp, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                IconButton(onClick = onDismiss, modifier = Modifier.testTag("thumb.close")) {
                    Icon(Icons.Rounded.Close, "关闭", tint = Palette.text)
                }
                Text("重选缩略图", fontSize = 17.sp, fontWeight = FontWeight.SemiBold, color = Palette.text, modifier = Modifier.weight(1f), textAlign = TextAlign.Center)
                Spacer(Modifier.width(48.dp))
            }
            Text(
                item.title,
                fontSize = 13.sp,
                color = Palette.muted,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.padding(horizontal = 16.dp),
            )
            // 现在的封面
            Row(Modifier.padding(16.dp), verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.width(112.dp)) { Thumbnail(item, null, false) }
                Column(Modifier.weight(1f).padding(start = 12.dp)) {
                    Text(
                        if (chosen != null) "你选的（${TimeFormat.clock(chosen)}）" else "现在用的是自动挑的封面",
                        fontSize = 14.sp,
                        color = Palette.text,
                    )
                    if (chosen != null) {
                        Text(
                            "恢复自动挑选",
                            fontSize = 14.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = Palette.orange,
                            modifier = Modifier.padding(top = 6.dp).clickable { thumbs.resetChoice(item) }.testTag("thumb.reset"),
                        )
                    }
                }
            }
            // 推荐 / 拖动选帧
            Row(
                Modifier
                    .padding(horizontal = 16.dp)
                    .fillMaxWidth()
                    .background(Palette.surface, RoundedCornerShape(10.dp))
                    .padding(3.dp),
            ) {
                listOf("推荐", "拖动选帧").forEachIndexed { index, label ->
                    Box(
                        Modifier
                            .weight(1f)
                            .height(34.dp)
                            .clip(RoundedCornerShape(8.dp))
                            .background(if (tab == index) Palette.surfaceHigh else Color.Transparent)
                            .clickable { tab = index }
                            .testTag(if (index == 0) "thumb.tab.suggest" else "thumb.tab.drag"),
                        contentAlignment = Alignment.Center,
                    ) {
                        Text(label, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = if (tab == index) Palette.text else Palette.muted)
                    }
                }
            }
            Spacer(Modifier.height(12.dp))
            Box(Modifier.weight(1f)) {
                if (tab == 0) {
                    SuggestionGrid(item, duration) { time, bitmap ->
                        scope.launch {
                            thumbs.choose(item, time, bitmap)
                            onDismiss()
                        }
                    }
                } else {
                    FramePicker(item, duration, chosen ?: duration * 0.3) { time, bitmap ->
                        scope.launch {
                            thumbs.choose(item, time, bitmap)
                            onDismiss()
                        }
                    }
                }
            }
            if (!grabberWorks(context, item)) {
                Text("这个视频读不出画面，没法选封面。", color = Palette.danger, modifier = Modifier.padding(16.dp))
            }
        }
    }
}

@Composable
private fun grabberWorks(context: android.content.Context, item: VideoItem): Boolean {
    var ok by remember(item.id) { mutableStateOf(true) }
    LaunchedEffect(item.id) {
        ok = withContext(kotlinx.coroutines.Dispatchers.IO) { FrameGrabber(context, item).use { it.ok } }
    }
    return ok
}

@Composable
private fun SuggestionGrid(item: VideoItem, duration: Double, onPick: (Double, Bitmap) -> Unit) {
    val context = LocalContext.current
    val lane = remember(item.id) { GrabberLane(context, item) }
    DisposableEffect(lane) { onDispose { lane.close() } }
    var batch by remember { mutableIntStateOf(0) }
    val candidates = remember { mutableStateListOf<Pair<Double, Bitmap>>() }
    var loading by remember { mutableStateOf(true) }
    var picking by remember { mutableStateOf(false) }

    LaunchedEffect(batch) {
        candidates.clear()
        loading = true
        val radius = ThumbnailPicker.choiceRadius(duration)
        for (time in ThumbnailPicker.choiceTimes(duration, batch = batch)) {
            val found = withContext(lane.dispatcher) {
                ensureActive()
                FrameGrabber.sharpestNear(lane.grabber, time, radius, 5, duration, 480)
            } ?: continue
            if (candidates.none { ThumbnailPicker.isSameFrame(it.first, found.first) }) candidates.add(found)
        }
        loading = false
    }

    LazyVerticalGrid(
        columns = GridCells.Adaptive(150.dp),
        contentPadding = PaddingValues(start = 16.dp, end = 16.dp, bottom = 24.dp),
        horizontalArrangement = Arrangement.spacedBy(10.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
        modifier = Modifier.fillMaxSize().testTag("thumb.grid"),
    ) {
        itemsIndexed(candidates, key = { _, c -> c.first }) { index, (time, bitmap) ->
            Column(
                Modifier
                    .clip(RoundedCornerShape(10.dp))
                    .clickable(enabled = !picking) {
                        picking = true
                        onPick(time, bitmap)
                    }
                    .testTag("thumb.candidate.$index"),
            ) {
                Box(
                    Modifier
                        .fillMaxWidth()
                        .aspectRatio(16f / 9f)
                        .clip(RoundedCornerShape(10.dp))
                        .background(Color.Black)
                        .border(1.dp, Palette.hairline, RoundedCornerShape(10.dp)),
                ) {
                    // Fit：竖拍视频也只在自己的格子里显示、只在格子里能点（iOS 1.3.6 修过的问题）
                    Image(bitmap.asImageBitmap(), null, contentScale = ContentScale.Fit, modifier = Modifier.fillMaxSize())
                }
                Text(TimeFormat.clock(time), fontSize = 12.sp, color = Palette.muted, modifier = Modifier.padding(top = 4.dp, start = 2.dp))
            }
        }
        item(span = { GridItemSpan(maxLineSpan) }) {
            Row(Modifier.padding(top = 8.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.Center) {
                if (loading) {
                    CircularProgressIndicator(color = Palette.orange, strokeWidth = 2.dp, modifier = Modifier.size(20.dp))
                    Text("  正在截取画面…", color = Palette.muted, fontSize = 13.sp)
                } else {
                    CapsuleButton("换一批", modifier = Modifier.testTag("thumb.more")) { batch++ }
                }
            }
        }
    }
}

@Composable
private fun FramePicker(item: VideoItem, duration: Double, start: Double, onPick: (Double, Bitmap) -> Unit) {
    val context = LocalContext.current
    val preview = remember(item.id) { GrabberLane(context, item) }
    val picker = remember(item.id) { GrabberLane(context, item) }
    DisposableEffect(Unit) {
        onDispose {
            preview.close()
            picker.close()
        }
    }
    val scope = rememberCoroutineScope()
    var position by remember { mutableDoubleStateOf(min(max(start, 0.0), duration)) }
    var image by remember { mutableStateOf<Bitmap?>(null) }
    var picked by remember { mutableStateOf<Pair<Double, Bitmap>?>(null) }
    var dragging by remember { mutableStateOf(false) }
    var pickJob by remember { mutableStateOf<Job?>(null) }
    var previewBusy by remember { mutableStateOf(false) }
    var previewWanted by remember { mutableStateOf<Double?>(null) }

    fun requestPreview(time: Double) {
        previewWanted = time
        if (previewBusy) return
        previewBusy = true
        scope.launch {
            while (true) {
                val wanted = previewWanted ?: break
                previewWanted = null
                val bitmap = withContext(preview.dispatcher) { preview.grabber.frame(wanted, 480, exact = false) }
                if (bitmap != null && picked == null) image = bitmap
            }
            previewBusy = false
        }
    }

    fun pickNear(time: Double) {
        pickJob?.cancel()
        picked = null
        pickJob = scope.launch {
            val result = withContext(picker.dispatcher as CoroutineDispatcher) {
                FrameGrabber.sharpestNear(picker.grabber, time, 0.5, 9, duration, 1280)
            }
            if (result != null) {
                picked = result
                image = result.second
            }
        }
    }

    LaunchedEffect(Unit) {
        requestPreview(position)
        pickNear(position)
    }

    Column(
        Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 16.dp),
    ) {
        Box(
            Modifier
                .fillMaxWidth()
                .aspectRatio(16f / 9f)
                .clip(RoundedCornerShape(12.dp))
                .background(Color.Black)
                .testTag("thumb.dragPreview"),
            contentAlignment = Alignment.Center,
        ) {
            image?.let { Image(it.asImageBitmap(), null, contentScale = ContentScale.Fit, modifier = Modifier.fillMaxSize()) }
            if (picked == null && !dragging) CircularProgressIndicator(color = Palette.orange, strokeWidth = 2.dp, modifier = Modifier.size(22.dp))
        }
        Text(
            when {
                dragging -> "${TimeFormat.clock(position)} / ${TimeFormat.clock(duration)}"
                picked != null -> "挑出 ${String.format(Locale.US, "%s.%d", TimeFormat.clock(picked!!.first), ((picked!!.first % 1) * 10).toInt())}（附近最清楚的一帧）"
                else -> "正在附近挑最清楚的一帧…"
            },
            fontSize = 13.sp,
            color = Palette.muted,
            modifier = Modifier.padding(top = 8.dp),
        )
        Slider(
            value = position.toFloat(),
            onValueChange = {
                dragging = true
                picked = null
                pickJob?.cancel()
                position = it.toDouble()
                requestPreview(position)
            },
            onValueChangeFinished = {
                dragging = false
                pickNear(position)
            },
            valueRange = 0f..duration.toFloat(),
            colors = SliderDefaults.colors(thumbColor = Color.White, activeTrackColor = Palette.orange, inactiveTrackColor = Color.White.copy(alpha = 0.25f)),
            modifier = Modifier.padding(top = 8.dp).testTag("thumb.timeline"),
        )
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp), modifier = Modifier.fillMaxWidth()) {
            listOf(-5.0, -1.0, 1.0, 5.0).forEach { step ->
                CapsuleButton(if (step > 0) "+${step.toInt()} 秒" else "${step.toInt()} 秒", modifier = Modifier.weight(1f)) {
                    position = min(max(position + step, 0.0), duration)
                    requestPreview(position)
                    pickNear(position)
                }
            }
        }
        Spacer(Modifier.height(18.dp))
        val ready = picked != null
        Box(
            Modifier
                .fillMaxWidth()
                .height(48.dp)
                .clip(RoundedCornerShape(50))
                .background(if (ready) Palette.warmGradient else androidx.compose.ui.graphics.Brush.linearGradient(listOf(Palette.surface, Palette.surface)))
                .clickable(enabled = ready) { picked?.let { onPick(it.first, it.second) } }
                .testTag("thumb.useFrame"),
            contentAlignment = Alignment.Center,
        ) {
            Text("用这张当封面", fontSize = 16.sp, fontWeight = FontWeight.Bold, color = if (ready) Palette.chipText else Palette.muted)
        }
        Spacer(Modifier.height(24.dp))
    }
}

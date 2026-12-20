package dev.local.nyx.ui.home

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.local.nyx.NyxApp
import dev.local.nyx.core.ResolutionLabel
import dev.local.nyx.core.SizeFormat
import dev.local.nyx.core.TimeFormat
import dev.local.nyx.data.VideoItem
import dev.local.nyx.ui.Palette
import kotlinx.coroutines.launch
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/** 空白页的弯月插画。 */
@Composable
fun MoonIllustration(modifier: Modifier = Modifier) {
    Canvas(
        modifier
            .size(96.dp)
            .graphicsLayer(compositingStrategy = CompositingStrategy.Offscreen),
    ) {
        val r = size.minDimension * 0.36f
        val c = Offset(size.width / 2, size.height / 2)
        drawCircle(Brush.radialGradient(listOf(Palette.orange.copy(alpha = 0.22f), Palette.orange.copy(alpha = 0f)), c, r * 1.4f), r * 1.4f, c)
        drawCircle(Brush.linearGradient(listOf(Palette.orangeLight, Palette.orangeDeep), Offset(c.x - r, c.y - r), Offset(c.x + r, c.y + r)), r, c)
        drawCircle(androidx.compose.ui.graphics.Color.Black, r * 0.86f, Offset(c.x + r * 0.42f, c.y - r * 0.28f), blendMode = BlendMode.DstOut)
    }
}

/** 详细信息。 */
@Composable
fun VideoDetailDialog(item: VideoItem, onDismiss: () -> Unit) {
    val playback = NyxApp.instance.playback
    val record = playback.record(item.id)
    val dateFormat = SimpleDateFormat("yyyy-MM-dd HH:mm", Locale.CHINA)
    val rows = buildList {
        add("名称" to item.fileName)
        add("时长" to if (item.duration > 0) TimeFormat.clock(item.duration) else "读不出来")
        if (item.width > 0) add("分辨率" to "${item.width} × ${item.height}" + (ResolutionLabel.label(item.width, item.height)?.let { "（$it）" } ?: ""))
        add("大小" to (SizeFormat.string(item.size) ?: "未知"))
        add("来源" to if (item.isMedia) "媒体库" else "添加的文件夹")
        item.location?.let { add("位置" to it) }
        if (item.added > 0) add("添加时间" to dateFormat.format(Date(item.added)))
        item.mimeType?.let { add("格式" to it) }
        add(
            "观看" to when {
                record == null -> "没看过"
                record.position == null -> "看完了（${dateFormat.format(Date(record.lastPlayed))}）"
                else -> "看到 ${TimeFormat.clock(record.position)}（${dateFormat.format(Date(record.lastPlayed))}）"
            },
        )
    }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("详细信息") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                rows.forEach { (label, value) ->
                    Row {
                        Text(label, color = Palette.muted, fontSize = 14.sp, modifier = Modifier.width(72.dp))
                        Text(value, color = Palette.text, fontSize = 14.sp)
                    }
                }
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text("好") } },
        containerColor = Palette.surfaceHigh,
    )
}

/** 已隐藏的视频：点「恢复」重新显示。 */
@Composable
fun HiddenVideosDialog(onDismiss: () -> Unit) {
    val app = NyxApp.instance
    val hidden = app.library.items.filter { it.id in app.settings.hiddenIds }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("已隐藏的视频") },
        text = {
            if (hidden.isEmpty()) {
                Text("没有隐藏的视频了。", color = Palette.muted)
            } else {
                LazyColumn(Modifier.heightIn(max = 460.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    items(hidden, key = { it.id }) { item ->
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Box(Modifier.width(96.dp)) { Thumbnail(item, null, false) }
                            Column(Modifier.weight(1f).padding(horizontal = 10.dp)) {
                                Text(item.title, color = Palette.text, fontSize = 14.sp, maxLines = 2, overflow = TextOverflow.Ellipsis)
                                Text(item.metaLine, color = Palette.muted, fontSize = 12.sp)
                            }
                            Text(
                                "恢复",
                                color = Palette.orange,
                                fontWeight = FontWeight.SemiBold,
                                modifier = Modifier.clickable { app.settings.unhide(listOf(item.id)) }.padding(6.dp),
                            )
                        }
                    }
                }
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text("完成") } },
        dismissButton = {
            if (hidden.isNotEmpty()) {
                TextButton(onClick = { app.settings.unhide(hidden.map { it.id }) }) { Text("全部恢复") }
            }
        },
        containerColor = Palette.surfaceHigh,
    )
}

/** 添加的文件夹：可以移除（只是不再读，文件不动）。 */
@Composable
fun FoldersDialog(onAdd: () -> Unit, onDismiss: () -> Unit) {
    val app = NyxApp.instance
    val scope = rememberCoroutineScope()
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("添加的文件夹") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Text("里面的视频（包括子文件夹）会显示在首页。移除只是不再显示，文件不会删。", color = Palette.muted, fontSize = 13.sp)
                app.folders.folders.forEach { folder ->
                    HorizontalDivider(color = Palette.hairline)
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(folder.name, color = Palette.text, fontSize = 15.sp, modifier = Modifier.weight(1f))
                        Text(
                            "移除",
                            color = Palette.danger,
                            modifier = Modifier
                                .clickable {
                                    app.folders.remove(folder)
                                    scope.launch { app.library.reload() }
                                }
                                .padding(6.dp),
                        )
                    }
                }
                Spacer(Modifier.size(4.dp))
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text("完成") } },
        dismissButton = { TextButton(onClick = onAdd) { Text("添加文件夹") } },
        containerColor = Palette.surfaceHigh,
    )
}


package dev.local.nyx.ui.home

import android.graphics.Bitmap
import androidx.compose.animation.Crossfade
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Circle
import androidx.compose.material.icons.rounded.CheckCircle
import androidx.compose.material.icons.rounded.Folder
import androidx.compose.material.icons.rounded.Movie
import androidx.compose.material.icons.rounded.PhotoLibrary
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
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.local.nyx.NyxApp
import dev.local.nyx.core.ResolutionLabel
import dev.local.nyx.core.SizeFormat
import dev.local.nyx.core.TimeFormat
import dev.local.nyx.data.VideoItem
import dev.local.nyx.ui.CardShape
import dev.local.nyx.ui.Palette

/**
 * 首页的一张视频卡片：16:9 缩略图（底部压暗，右下角时长，看过一部分的有进度条），下面是标题和「1080p · 1.2 GB」。
 * 没看过的视频左上角有个「未看」小标签。多选时右上角是勾选圈（selected 不是 null）。
 */
@Composable
fun VideoCard(
    item: VideoItem,
    progress: Double?,
    unwatched: Boolean,
    selected: Boolean?,
    modifier: Modifier = Modifier,
) {
    Column(modifier) {
        Box {
            Thumbnail(item, progress, unwatched)
            if (selected == true) {
                Box(
                    Modifier
                        .matchParentSize()
                        .border(3.dp, Palette.orange, CardShape),
                )
            }
            if (selected != null) {
                Icon(
                    if (selected) Icons.Rounded.CheckCircle else Icons.Outlined.Circle,
                    contentDescription = if (selected) "已选中" else "没选中",
                    tint = if (selected) Palette.orange else Color.White.copy(alpha = 0.9f),
                    modifier = Modifier
                        .align(Alignment.TopEnd)
                        .padding(8.dp)
                        .size(24.dp)
                        .background(if (selected) Color.White else Color.Black.copy(alpha = 0.35f), RoundedCornerShape(50)),
                )
            }
        }
        Text(
            item.title,
            color = Palette.text,
            fontSize = 14.5.sp,
            fontWeight = FontWeight.SemiBold,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.padding(top = 10.dp),
        )
        MetaLine(item, Modifier.padding(top = 4.dp))
    }
}

@Composable
private fun MetaLine(item: VideoItem, modifier: Modifier) {
    val resolution = ResolutionLabel.label(item.width, item.height)
    val size = SizeFormat.string(item.size)
    Row(modifier, verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        Icon(
            if (item.isMedia) Icons.Rounded.PhotoLibrary else Icons.Rounded.Folder,
            contentDescription = null,
            tint = Palette.muted.copy(alpha = 0.8f),
            modifier = Modifier.size(12.dp),
        )
        if (resolution != null) {
            Text(
                resolution,
                fontSize = 9.5.sp,
                fontWeight = FontWeight.Bold,
                color = if (resolution == "4K" || resolution == "2K") Palette.orangeLight else Palette.text.copy(alpha = 0.85f),
                modifier = Modifier
                    .background(Color.White.copy(alpha = 0.07f), RoundedCornerShape(4.dp))
                    .border(0.5.dp, Color.White.copy(alpha = 0.10f), RoundedCornerShape(4.dp))
                    .padding(horizontal = 5.dp, vertical = 1.dp),
            )
        }
        Text(size ?: " ", fontSize = 11.5.sp, color = Palette.muted, maxLines = 1)
    }
}

@Composable
fun Thumbnail(item: VideoItem, progress: Double?, unwatched: Boolean, modifier: Modifier = Modifier) {
    val app = NyxApp.instance
    val thumbs = app.thumbnails
    val version = thumbs.version
    var image by remember(item.id) { mutableStateOf(thumbs.memoryCached(item)) }
    LaunchedEffect(item.id, item.size, version) {
        val cached = thumbs.cached(item)
        if (cached != null) {
            image = cached
            return@LaunchedEffect
        }
        if (image == null) thumbs.placeholder(item)?.let { image = it }
        thumbs.smart(item)?.let { image = it }
    }
    Box(
        modifier
            .fillMaxWidth()
            .aspectRatio(16f / 9f)
            .shadow(9.dp, CardShape, clip = false, ambientColor = Color.Black, spotColor = Color.Black)
            .clip(CardShape)
            .background(Brush.verticalGradient(listOf(Palette.surfaceHigh, Palette.surface)))
            .border(1.dp, Palette.hairline, CardShape),
    ) {
        Crossfade(image, label = "thumb") { bitmap: Bitmap? ->
            if (bitmap != null) {
                Image(
                    bitmap.asImageBitmap(),
                    contentDescription = null,
                    contentScale = ContentScale.Crop,
                    modifier = Modifier.fillMaxSize(),
                )
            } else {
                Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                    Icon(Icons.Rounded.Movie, null, tint = Palette.muted.copy(alpha = 0.7f), modifier = Modifier.size(24.dp))
                }
            }
        }
        // 底部压暗一点，时长和进度条在亮画面上也看得清
        Box(
            Modifier
                .align(Alignment.BottomCenter)
                .fillMaxWidth()
                .height(46.dp)
                .background(Brush.verticalGradient(listOf(Color.Transparent, Color.Black.copy(alpha = 0.55f)))),
        )
        if (unwatched) {
            Text(
                "未看",
                fontSize = 9.5.sp,
                fontWeight = FontWeight.Black,
                color = Palette.chipText,
                modifier = Modifier
                    .align(Alignment.TopStart)
                    .padding(7.dp)
                    .background(Palette.warmGradient, RoundedCornerShape(50))
                    .padding(horizontal = 6.dp, vertical = 1.dp),
            )
        }
        if (item.duration > 0) {
            Text(
                TimeFormat.clock(item.duration),
                fontSize = 11.sp,
                fontWeight = FontWeight.SemiBold,
                color = Color.White,
                modifier = Modifier
                    .align(Alignment.BottomEnd)
                    .padding(end = 7.dp, bottom = if (progress == null) 7.dp else 15.dp)
                    .background(Color.Black.copy(alpha = 0.45f), RoundedCornerShape(50))
                    .border(0.5.dp, Color.White.copy(alpha = 0.12f), RoundedCornerShape(50))
                    .padding(horizontal = 6.dp, vertical = 1.dp),
            )
        }
        if (progress != null) {
            Box(
                Modifier
                    .align(Alignment.BottomCenter)
                    .padding(start = 8.dp, end = 8.dp, bottom = 7.dp)
                    .fillMaxWidth()
                    .height(3.5.dp)
                    .clip(RoundedCornerShape(50))
                    .background(Color.White.copy(alpha = 0.28f)),
            ) {
                Box(
                    Modifier
                        .fillMaxWidth(progress.toFloat().coerceIn(0.02f, 1f))
                        .height(3.5.dp)
                        .clip(RoundedCornerShape(50))
                        .background(Palette.warmGradient),
                )
            }
        }
    }
}

package dev.local.nyx.ui

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.Font
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.local.nyx.R

/** 配色和 iOS 版一样。 */
object Palette {
    val background = Color(0xFF0B0B0E)
    val surface = Color(0xFF17171C)
    val surfaceHigh = Color(0xFF222229)
    val text = Color(0xFFF3F3F5)
    val muted = Color(0xFF9C9CA6)
    val orange = Color(0xFFFF7A12)
    val orangeDeep = Color(0xFFFF4D00)
    val orangeLight = Color(0xFFFFA21A)
    val danger = Color(0xFFFF453A)
    val hairline = Color.White.copy(alpha = 0.08f)
    val nightTop = Color(0xFF15131F)
    val chipText = Color(0xFF1A0E00)
    val warmGradient = Brush.horizontalGradient(listOf(orangeDeep, orangeLight))
}

/** 首页标题用的 Bodoni 斜体（Bodoni Moda，开源字体，许可证在 assets/licenses）。 */
val BodoniItalic = FontFamily(Font(R.font.bodoni_italic, FontWeight.Normal, FontStyle.Italic))

@Composable
fun NyxTheme(content: @Composable () -> Unit) {
    MaterialTheme(
        colorScheme = darkColorScheme(
            primary = Palette.orange,
            onPrimary = Palette.chipText,
            background = Palette.background,
            surface = Palette.surfaceHigh,
            onSurface = Palette.text,
            onBackground = Palette.text,
            surfaceVariant = Palette.surface,
            onSurfaceVariant = Palette.muted,
            error = Palette.danger,
            surfaceContainerHigh = Palette.surfaceHigh,
            surfaceContainer = Palette.surface,
        ),
        content = content,
    )
}

/** 首页背景：深色夜空。顶上一层很淡的紫蓝，右上角一点暖橙色的光，再撒几颗很淡的星星（和 iOS 版一样）。 */
@Composable
fun NightBackground(modifier: Modifier = Modifier) {
    Canvas(modifier.fillMaxSize()) {
        drawRect(Palette.background)
        drawRect(
            Brush.verticalGradient(
                listOf(Palette.nightTop, Palette.background),
                startY = 0f,
                endY = size.height * 0.45f,
            ),
        )
        drawRect(
            Brush.radialGradient(
                listOf(Palette.orange.copy(alpha = 0.16f), Palette.orange.copy(alpha = 0f)),
                center = Offset(size.width * 0.92f, -size.height * 0.04f),
                radius = 360.dp.toPx(),
            ),
        )
        var seed = 0x4E595821uL
        fun next(): Float {
            seed = seed * 6364136223846793005uL + 1442695040888963407uL
            return ((seed shr 33).toDouble() / (1L shl 31).toDouble()).toFloat()
        }
        val fadeEnd = size.height * 0.32f
        val starArea = minOf(size.height, 360.dp.toPx())
        repeat(46) {
            val x = next() * size.width
            val y = next() * starArea
            val radius = (0.5f + next() * 0.9f).dp.toPx()
            val alpha = 0.15f + next() * 0.4f
            val fade = (1f - y / fadeEnd).coerceIn(0f, 1f)
            drawCircle(Color.White.copy(alpha = alpha * fade), radius, Offset(x, y))
        }
    }
}

/** 圆角胶囊按钮（全选 / 完成）。 */
@Composable
fun CapsuleButton(text: String, prominent: Boolean = false, modifier: Modifier = Modifier, onClick: () -> Unit) {
    val shape = RoundedCornerShape(50)
    Box(
        modifier
            .height(32.dp)
            .background(if (prominent) Palette.warmGradient else Brush.linearGradient(listOf(Palette.surface, Palette.surface)), shape)
            .border(1.dp, Palette.hairline, shape)
            .clickable(onClick = onClick)
            .padding(horizontal = 14.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text,
            color = if (prominent) Palette.chipText else Palette.text,
            fontSize = 13.5.sp,
            fontWeight = FontWeight.SemiBold,
        )
    }
}

val CardShape = RoundedCornerShape(14.dp)
val PillShape = CircleShape

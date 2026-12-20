package dev.local.nyx.data

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.MediaMetadataRetriever
import android.os.Build
import android.util.LruCache
import android.util.Size
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.setValue
import dev.local.nyx.core.ThumbnailKey
import dev.local.nyx.core.ThumbnailPicker
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext
import java.io.File
import java.io.FileOutputStream
import kotlin.math.max
import kotlin.math.roundToInt

/** 一个视频的截图器（MediaMetadataRetriever 不能多线程同时用，一个任务一个）。 */
class FrameGrabber(context: Context, item: VideoItem) : AutoCloseable {
    private val retriever = MediaMetadataRetriever()
    val ok: Boolean = runCatching { retriever.setDataSource(context, item.uri); true }.getOrDefault(false)

    /**
     * 截 seconds 那一帧，长边缩到 maxSide。exact=false 时取最近的关键帧（快，拖动预览用）。
     */
    fun frame(seconds: Double, maxSide: Int, exact: Boolean = true): Bitmap? {
        if (!ok) return null
        val us = (max(seconds, 0.0) * 1_000_000).toLong()
        val option = if (exact) MediaMetadataRetriever.OPTION_CLOSEST else MediaMetadataRetriever.OPTION_CLOSEST_SYNC
        return runCatching {
            val raw = if (Build.VERSION.SDK_INT >= 27) {
                retriever.getScaledFrameAtTime(us, option, maxSide, maxSide)
            } else {
                retriever.getFrameAtTime(us, option)?.let { scaleDown(it, maxSide) }
            }
            raw
        }.getOrNull()
    }

    override fun close() {
        runCatching { retriever.release() }
    }

    companion object {
        fun scaleDown(bitmap: Bitmap, maxSide: Int): Bitmap {
            val longSide = max(bitmap.width, bitmap.height)
            if (longSide <= maxSide) return bitmap
            val scale = maxSide.toFloat() / longSide
            return Bitmap.createScaledBitmap(
                bitmap,
                (bitmap.width * scale).roundToInt().coerceAtLeast(1),
                (bitmap.height * scale).roundToInt().coerceAtLeast(1),
                true,
            )
        }

        /** 打分用的指标（缩成 64×36 算）。 */
        fun metrics(bitmap: Bitmap): ThumbnailPicker.Metrics {
            val small = Bitmap.createScaledBitmap(bitmap, 64, 36, true)
            val pixels = IntArray(64 * 36)
            small.getPixels(pixels, 0, 64, 0, 0, 64, 36)
            return ThumbnailPicker.metrics(pixels, 64, 36)
        }

        /** 清晰度（缩成 240×135 的灰度算拉普拉斯方差）。 */
        fun sharpness(bitmap: Bitmap): Double {
            val small = Bitmap.createScaledBitmap(bitmap, 240, 135, true)
            val pixels = IntArray(240 * 135)
            small.getPixels(pixels, 0, 240, 0, 0, 240, 135)
            val gray = IntArray(pixels.size) { i ->
                val p = pixels[i]
                ((0.299 * ((p shr 16) and 0xff)) + (0.587 * ((p shr 8) and 0xff)) + (0.114 * (p and 0xff))).toInt()
            }
            return ThumbnailPicker.sharpness(gray, 240, 135)
        }

        /** 在 center 附近截 count 帧，挑最清楚、能当封面的那帧。返回 (时间, 图)。 */
        fun sharpestNear(
            grabber: FrameGrabber,
            center: Double,
            radius: Double,
            count: Int,
            duration: Double,
            maxSide: Int,
        ): Pair<Double, Bitmap>? {
            val times = ThumbnailPicker.nearbyTimes(center, radius, count, duration)
            val frames = times.mapNotNull { t -> grabber.frame(t, maxSide)?.let { t to it } }
            if (frames.isEmpty()) return null
            val sharp = frames.map { sharpness(it.second) }
            val usable = frames.map { ThumbnailPicker.isUsable(metrics(it.second)) }
            val preferred = frames.indices.minByOrNull { kotlin.math.abs(frames[it].first - center) }
            val index = ThumbnailPicker.sharpestIndex(sharp, usable, preferred) ?: return null
            return frames[index]
        }
    }
}

/**
 * 封面：自动挑的（智能缩略图，缓存在 cacheDir/thumbs）和用户自己选的（filesDir/ChosenThumbnails，第几秒存在 SharedPreferences）。
 * 先看自己选的，再看自动挑的。
 */
class ThumbnailStore(private val context: Context) {
    private val memory = object : LruCache<String, Bitmap>(48 * 1024 * 1024) {
        override fun sizeOf(key: String, value: Bitmap) = value.byteCount
    }
    private val autoDir = File(context.cacheDir, "thumbs").apply { mkdirs() }
    private val chosenDir = File(context.filesDir, "ChosenThumbnails").apply { mkdirs() }
    private val prefs = context.getSharedPreferences("chosenThumbnails", Context.MODE_PRIVATE)
    private val picking = Semaphore(2)

    /** 用户选了 / 恢复了封面就加一，卡片据此换图 */
    var version by mutableIntStateOf(0)
        private set

    private fun choiceName(item: VideoItem) = ThumbnailKey.choiceFileName(item.id, item.size, item.duration)
    private fun autoName(item: VideoItem) = ThumbnailKey.fileName(item.id, item.size, item.duration)

    fun chosenSeconds(item: VideoItem): Double? {
        val value = prefs.getFloat(choiceName(item), -1f)
        return if (value >= 0) value.toDouble() else null
    }

    /** 内存里有就直接给（滑动时不闪） */
    fun memoryCached(item: VideoItem): Bitmap? {
        memory.get("c:" + choiceName(item))?.let { return it }
        if (chosenSeconds(item) != null) return null
        return memory.get("a:" + autoName(item))
    }

    suspend fun cached(item: VideoItem): Bitmap? = withContext(Dispatchers.IO) {
        if (chosenSeconds(item) != null) {
            val key = "c:" + choiceName(item)
            memory.get(key)?.let { return@withContext it }
            val file = File(chosenDir, choiceName(item))
            if (file.exists()) {
                BitmapFactory.decodeFile(file.path)?.let { memory.put(key, it); return@withContext it }
            }
        }
        val key = "a:" + autoName(item)
        memory.get(key)?.let { return@withContext it }
        val file = File(autoDir, autoName(item))
        if (file.exists()) {
            BitmapFactory.decodeFile(file.path)?.let { memory.put(key, it); return@withContext it }
        }
        null
    }

    /** 系统自带的小图（媒体库的视频才有，很快），智能封面挑好之前先放着。 */
    suspend fun placeholder(item: VideoItem): Bitmap? = withContext(Dispatchers.IO) {
        if (!item.isMedia || Build.VERSION.SDK_INT < 29) return@withContext null
        runCatching { context.contentResolver.loadThumbnail(item.uri, Size(480, 270), null) }.getOrNull()
    }

    /** 智能封面：取 8 个时间点打分，挑最好的。同时最多挑 2 个。 */
    suspend fun smart(item: VideoItem): Bitmap? = picking.withPermit {
        withContext(Dispatchers.IO) {
            cachedAuto(item)?.let { return@withContext it }
            FrameGrabber(context, item).use { grabber ->
                if (!grabber.ok) return@withContext null
                val duration = if (item.duration > 0) item.duration else 10.0
                val frames = ThumbnailPicker.candidateTimes(duration).mapNotNull { t ->
                    // 关键帧附近就行，快
                    grabber.frame(t, 480, exact = false)
                }
                if (frames.isEmpty()) return@withContext null
                val scores = frames.map { ThumbnailPicker.score(FrameGrabber.metrics(it)) }
                val best = frames[ThumbnailPicker.bestIndex(scores) ?: 0]
                save(best, File(autoDir, autoName(item)))
                memory.put("a:" + autoName(item), best)
                best
            }
        }
    }

    private fun cachedAuto(item: VideoItem): Bitmap? {
        val key = "a:" + autoName(item)
        memory.get(key)?.let { return it }
        val file = File(autoDir, autoName(item))
        return if (file.exists()) BitmapFactory.decodeFile(file.path)?.also { memory.put(key, it) } else null
    }

    /** 用户选了一张当封面。 */
    suspend fun choose(item: VideoItem, seconds: Double, bitmap: Bitmap) {
        withContext(Dispatchers.IO) {
            val scaled = FrameGrabber.scaleDown(bitmap, 720)
            save(scaled, File(chosenDir, choiceName(item)))
            memory.put("c:" + choiceName(item), scaled)
            prefs.edit().putFloat(choiceName(item), seconds.toFloat()).commit()
        }
        version++
    }

    /** 恢复自动挑选。 */
    fun resetChoice(item: VideoItem) {
        File(chosenDir, choiceName(item)).delete()
        memory.remove("c:" + choiceName(item))
        prefs.edit().remove(choiceName(item)).apply()
        version++
    }

    /** 删视频时一起删封面。 */
    fun forget(items: Collection<VideoItem>) {
        for (item in items) {
            File(chosenDir, choiceName(item)).delete()
            File(autoDir, autoName(item)).delete()
            memory.remove("c:" + choiceName(item))
            memory.remove("a:" + autoName(item))
            prefs.edit().remove(choiceName(item)).apply()
        }
        version++
    }

    private fun save(bitmap: Bitmap, file: File) {
        runCatching {
            val tmp = File(file.parentFile, file.name + ".tmp")
            FileOutputStream(tmp).use { bitmap.compress(Bitmap.CompressFormat.JPEG, 86, it) }
            tmp.renameTo(file)
        }
    }
}

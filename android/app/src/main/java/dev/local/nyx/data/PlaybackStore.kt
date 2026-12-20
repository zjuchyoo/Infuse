package dev.local.nyx.data

import android.content.Context
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.setValue
import dev.local.nyx.core.PlaybackProgress
import org.json.JSONObject
import java.io.File
import java.util.concurrent.Executors

/**
 * 观看进度：每个视频看到哪里、什么时候看的。存在 filesDir/playback.json，写盘在后台线程。
 * 有记录（哪怕看完了、位置是空的）就不算「未看」。
 */
class PlaybackStore(context: Context) {
    data class Record(val position: Double?, val duration: Double, val lastPlayed: Long)

    private val file = File(context.filesDir, "playback.json")
    private val writer = Executors.newSingleThreadExecutor()
    private val records = HashMap<String, Record>()

    /** 记录变了就加一（首页据此刷新） */
    var version by mutableIntStateOf(0)
        private set

    init {
        runCatching {
            if (file.exists()) {
                val json = JSONObject(file.readText())
                for (key in json.keys()) {
                    val o = json.getJSONObject(key)
                    val pos = if (o.has("p") && !o.isNull("p")) o.getDouble("p") else null
                    records[key] = Record(pos, o.optDouble("d", 0.0), o.optLong("t", 0))
                }
            }
        }
    }

    @Synchronized
    fun record(id: String): Record? = records[id]

    fun position(id: String): Double? = record(id)?.position

    fun isUnwatched(id: String): Boolean = record(id) == null

    fun progress(id: String, duration: Double): Double? {
        val r = record(id) ?: return null
        return PlaybackProgress.fraction(r.position, if (duration > 0) duration else r.duration)
    }

    fun lastPlayed(id: String): Long? = record(id)?.lastPlayed

    /** 播放中存进度。notify=false 时首页先不刷新（播放界面开着时） */
    fun save(id: String, position: Double, duration: Double, notify: Boolean = true) {
        val stored = PlaybackProgress.positionToStore(position, duration)
        synchronized(this) {
            records[id] = Record(stored, duration, System.currentTimeMillis())
        }
        persist()
        if (notify) version++
    }

    fun notifyChanged() {
        version++
    }

    fun remove(ids: Collection<String>) {
        synchronized(this) { ids.forEach { records.remove(it) } }
        persist()
        version++
    }

    private fun persist() {
        val snapshot = synchronized(this) { HashMap(records) }
        writer.execute {
            runCatching {
                val json = JSONObject()
                for ((key, r) in snapshot) {
                    val o = JSONObject()
                    o.put("p", r.position ?: JSONObject.NULL)
                    o.put("d", r.duration)
                    o.put("t", r.lastPlayed)
                    json.put(key, o)
                }
                val tmp = File(file.parentFile, "playback.json.tmp")
                tmp.writeText(json.toString())
                tmp.renameTo(file)
            }
        }
    }
}

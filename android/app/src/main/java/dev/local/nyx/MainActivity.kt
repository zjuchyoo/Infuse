package dev.local.nyx

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.IntentSenderRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.lifecycle.lifecycleScope
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.testTagsAsResourceId
import dev.local.nyx.data.VideoItem
import dev.local.nyx.player.PlayerActivity
import dev.local.nyx.ui.NyxTheme
import dev.local.nyx.ui.home.HomeActions
import dev.local.nyx.ui.home.HomeScreen
import kotlinx.coroutines.launch

/** 首页。也接别的 App「打开方式 / 分享」进来的视频。 */
@OptIn(androidx.compose.ui.ExperimentalComposeUiApi::class)
class MainActivity : ComponentActivity(), HomeActions {
    private val app get() = NyxApp.instance
    private var busyText by mutableStateOf<String?>(null)

    private val permissionLauncher = registerForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        reload()
    }

    private val folderLauncher = registerForActivityResult(ActivityResultContracts.OpenDocumentTree()) { uri: Uri? ->
        if (uri != null) {
            if (!app.folders.add(uri)) Toast.makeText(this, "这个文件夹已经加过了", Toast.LENGTH_SHORT).show()
            reload()
        }
    }

    /** 系统确认删除（媒体库的视频）之后回来 */
    private var pendingDelete: PendingDelete? = null

    private class PendingDelete(val media: List<VideoItem>, val failed: List<String>, val done: (List<String>) -> Unit, val legacyRetry: Boolean)

    private val deleteLauncher = registerForActivityResult(ActivityResultContracts.StartIntentSenderForResult()) { result ->
        val pending = pendingDelete ?: return@registerForActivityResult
        pendingDelete = null
        if (result.resultCode == Activity.RESULT_OK) {
            if (pending.legacyRetry) {
                // 安卓 10：用户允许后再删一次
                val (failed, _) = app.library.deleteMediaDirectly(pending.media)
                finishDelete(pending.media, pending.failed + failed, pending.done)
            } else {
                finishDelete(pending.media, pending.failed, pending.done)
            }
        } else {
            finishDelete(emptyList(), pending.failed, pending.done)
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        enableEdgeToEdge(
            statusBarStyle = SystemBarStyle.dark(android.graphics.Color.TRANSPARENT),
            navigationBarStyle = SystemBarStyle.dark(android.graphics.Color.TRANSPARENT),
        )
        super.onCreate(savedInstanceState)
        setContent {
            NyxTheme {
                // 自动测试用：界面上的 testTag 当成控件编号（uiautomator 能找到）
                androidx.compose.foundation.layout.Box(
                    androidx.compose.ui.Modifier.semantics { testTagsAsResourceId = true },
                ) {
                    HomeScreen(this@MainActivity, busyText)
                }
            }
        }
        app.library.refreshAccess()
        if (savedInstanceState == null) {
            if (app.library.access == dev.local.nyx.data.MediaAccess.DENIED) requestMediaAccess()
            handleShared(intent)
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handleShared(intent)
    }

    override fun onStart() {
        super.onStart()
        reload()
    }

    private fun reload() {
        lifecycleScope.launch { app.library.reload() }
    }

    // MARK: - HomeActions

    override fun open(item: VideoItem) {
        PlayerActivity.start(this, item)
    }

    override fun requestMediaAccess() {
        val permissions = when {
            Build.VERSION.SDK_INT >= 34 -> arrayOf(Manifest.permission.READ_MEDIA_VIDEO, Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED)
            Build.VERSION.SDK_INT >= 33 -> arrayOf(Manifest.permission.READ_MEDIA_VIDEO)
            Build.VERSION.SDK_INT >= 29 -> arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE)
            else -> arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE, Manifest.permission.WRITE_EXTERNAL_STORAGE)
        }
        permissionLauncher.launch(permissions)
    }

    override fun openAppSettings() {
        startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", packageName, null)))
    }

    override fun pickFolder() {
        runCatching { folderLauncher.launch(null) }.onFailure {
            Toast.makeText(this, "这台手机打不开文件夹选择器", Toast.LENGTH_LONG).show()
        }
    }

    override fun delete(items: List<VideoItem>, done: (List<String>) -> Unit) {
        val media = items.filter { it.isMedia }
        val files = items.filter { !it.isMedia }
        val failedFiles = app.library.deleteFolderFiles(files)
        val deletedFiles = files.filter { it.title !in failedFiles }
        if (media.isEmpty()) {
            finishDelete(deletedFiles, failedFiles, done)
            return
        }
        if (Build.VERSION.SDK_INT >= 30) {
            val sender = app.library.trashRequest(media)
            if (sender != null) {
                pendingDelete = PendingDelete(media, failedFiles, { failed -> forgetFiles(deletedFiles); done(failed) }, legacyRetry = false)
                deleteLauncher.launch(IntentSenderRequest.Builder(sender).build())
                return
            }
        }
        val (failed, sender) = app.library.deleteMediaDirectly(media)
        if (sender != null) {
            pendingDelete = PendingDelete(media, failedFiles, { f -> forgetFiles(deletedFiles); done(f) }, legacyRetry = true)
            deleteLauncher.launch(IntentSenderRequest.Builder(sender).build())
            return
        }
        finishDelete(deletedFiles + media.filter { it.title !in failed }, failedFiles + failed, done)
    }

    private fun forgetFiles(deleted: List<VideoItem>) {
        if (deleted.isEmpty()) return
        app.playback.remove(deleted.map { it.id })
        app.settings.unhide(deleted.map { it.id })
        app.thumbnails.forget(deleted)
    }

    private fun finishDelete(deleted: List<VideoItem>, failed: List<String>, done: (List<String>) -> Unit) {
        forgetFiles(deleted)
        reload()
        done(failed)
    }

    // MARK: - 分享进来

    private fun handleShared(intent: Intent?) {
        intent ?: return
        val uri: Uri? = when (intent.action) {
            Intent.ACTION_VIEW -> intent.data
            Intent.ACTION_SEND -> if (Build.VERSION.SDK_INT >= 33) {
                intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
            } else {
                @Suppress("DEPRECATION")
                intent.getParcelableExtra(Intent.EXTRA_STREAM)
            }
            else -> null
        }
        uri ?: return
        // 只处理一次（转屏等重建时不再导入）
        intent.action = Intent.ACTION_MAIN
        lifecycleScope.launch {
            busyText = "正在把视频存进 Nyx 文件夹…\n大视频要复制一会儿，存好就自动播放。"
            val item = runCatching { app.library.importShared(uri) }.getOrNull()
            busyText = null
            if (item != null) {
                open(item)
            } else {
                Toast.makeText(this@MainActivity, "没能打开这个视频", Toast.LENGTH_LONG).show()
            }
        }
    }
}

package dev.local.nyx.ui.home

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.CheckCircle
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.Folder
import androidx.compose.material.icons.outlined.Info
import androidx.compose.material.icons.outlined.PhotoLibrary
import androidx.compose.material.icons.outlined.VisibilityOff
import androidx.compose.material.icons.rounded.CreateNewFolder
import androidx.compose.material.icons.rounded.KeyboardArrowDown
import androidx.compose.material.icons.rounded.MoreHoriz
import androidx.compose.material.icons.rounded.NightsStay
import androidx.compose.material.icons.rounded.SwapVert
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.outlined.Image
import androidx.compose.material.icons.outlined.Timer
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.scale
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.local.nyx.BuildConfig
import dev.local.nyx.NyxApp
import dev.local.nyx.core.LibraryArrange
import dev.local.nyx.core.LibrarySortOrder
import dev.local.nyx.core.ShortClipFilter
import dev.local.nyx.data.MediaAccess
import dev.local.nyx.data.VideoItem
import dev.local.nyx.data.VideoLibrary
import dev.local.nyx.ui.BodoniItalic
import dev.local.nyx.ui.CapsuleButton
import dev.local.nyx.ui.NightBackground
import dev.local.nyx.ui.Palette
import kotlinx.coroutines.launch

/** 首页要请主界面（MainActivity）做的事。 */
interface HomeActions {
    fun open(item: VideoItem)
    fun requestMediaAccess()
    fun openAppSettings()
    fun pickFolder()
    /** 真正删除（确认之后）。done(没删掉的名字) */
    fun delete(items: List<VideoItem>, done: (List<String>) -> Unit)
}

@OptIn(ExperimentalMaterial3Api::class, ExperimentalFoundationApi::class)
@Composable
fun HomeScreen(actions: HomeActions, busyText: String?) {
    val app = NyxApp.instance
    val library = app.library
    val settings = app.settings
    val playback = app.playback
    val folders = app.folders
    val scope = rememberCoroutineScope()

    @Suppress("UNUSED_VARIABLE")
    val playbackVersion = playback.version
    val visible = VideoLibrary.arrangeIds(library.items, settings, playback)

    var selecting by remember { mutableStateOf(false) }
    var selected by remember { mutableStateOf(setOf<String>()) }
    var detailItem by remember { mutableStateOf<VideoItem?>(null) }
    var thumbnailItem by remember { mutableStateOf<VideoItem?>(null) }
    var deleteTargets by remember { mutableStateOf<List<VideoItem>>(emptyList()) }
    var showHidden by remember { mutableStateOf(false) }
    var showFolders by remember { mutableStateOf(false) }
    var showShortClips by remember { mutableStateOf(false) }
    var notice by remember { mutableStateOf<Pair<String, String>?>(null) }
    var refreshing by remember { mutableStateOf(false) }

    val wide = LocalConfiguration.current.screenWidthDp >= 600
    val hiddenCount = library.items.count { it.id in settings.hiddenIds }
    val shortCount = library.items.count { it.id !in settings.hiddenIds && settings.shortClips.hides(it.duration) }

    fun stopSelecting() {
        selecting = false
        selected = emptySet()
    }

    Box(Modifier.fillMaxSize()) {
        NightBackground()
        PullToRefreshBox(
            isRefreshing = refreshing,
            onRefresh = {
                scope.launch {
                    refreshing = true
                    library.reload()
                    refreshing = false
                }
            },
            modifier = Modifier.fillMaxSize(),
        ) {
            LazyVerticalGrid(
                columns = GridCells.Adaptive(if (wide) 230.dp else 160.dp),
                contentPadding = PaddingValues(
                    start = if (wide) 28.dp else 16.dp,
                    end = if (wide) 28.dp else 16.dp,
                    bottom = 28.dp,
                ),
                horizontalArrangement = Arrangement.spacedBy(if (wide) 20.dp else 14.dp),
                verticalArrangement = Arrangement.spacedBy(if (wide) 26.dp else 22.dp),
                modifier = Modifier
                    .fillMaxSize()
                    .windowInsetsPadding(WindowInsets.statusBars)
                    .testTag("home.grid"),
            ) {
                item(span = { GridItemSpan(maxLineSpan) }) {
                    Header(
                        visible = visible,
                        selecting = selecting,
                        selected = selected,
                        hiddenCount = hiddenCount,
                        shortCount = shortCount,
                        onSelectAll = { selected = LibraryArrange.toggleAll(selected, visible.map { it.id }) },
                        onDone = { stopSelecting() },
                        onStartSelecting = { selecting = true; selected = emptySet() },
                        onShortClips = { showShortClips = true },
                        onAddFolder = { actions.pickFolder() },
                        onShowFolders = { showFolders = true },
                        onShowHidden = { showHidden = true },
                    )
                }
                item(span = { GridItemSpan(maxLineSpan) }) {
                    AccessNotice(library.access, actions)
                }
                if (visible.isEmpty()) {
                    if (!library.isLoading) {
                        item(span = { GridItemSpan(maxLineSpan) }) {
                            EmptyState(library.items.isEmpty())
                        }
                    }
                } else {
                    items(visible, key = { it.id }) { item ->
                        val chosen = item.id in selected
                        if (selecting) {
                            VideoCard(
                                item,
                                progress = playback.progress(item.id, item.duration),
                                unwatched = playback.isUnwatched(item.id),
                                selected = chosen,
                                modifier = Modifier.clickable {
                                    selected = if (chosen) selected - item.id else selected + item.id
                                },
                            )
                        } else {
                            var menu by remember { mutableStateOf(false) }
                            val interaction = remember { MutableInteractionSource() }
                            val pressed by interaction.collectIsPressedAsState()
                            Box {
                                VideoCard(
                                    item,
                                    progress = playback.progress(item.id, item.duration),
                                    unwatched = playback.isUnwatched(item.id),
                                    selected = null,
                                    modifier = Modifier
                                        .scale(if (pressed) 0.965f else 1f)
                                        .combinedClickable(
                                            interactionSource = interaction,
                                            indication = null,
                                            onClick = { actions.open(item) },
                                            onLongClick = { menu = true },
                                        )
                                        .testTag("video:${item.width}x${item.height}"),
                                )
                                CardMenu(
                                    expanded = menu,
                                    onDismiss = { menu = false },
                                    onSelect = { menu = false; selecting = true; selected = setOf(item.id) },
                                    onHide = { menu = false; settings.hide(listOf(item.id)) },
                                    onDetails = { menu = false; detailItem = item },
                                    onThumbnail = { menu = false; thumbnailItem = item },
                                    onDelete = { menu = false; deleteTargets = listOf(item) },
                                )
                            }
                        }
                    }
                }
                item(span = { GridItemSpan(maxLineSpan) }) { Footer() }
            }
        }

        if (selecting) {
            SelectionBar(
                count = visible.count { it.id in selected },
                modifier = Modifier.align(Alignment.BottomCenter),
                onHide = {
                    settings.hide(visible.filter { it.id in selected }.map { it.id })
                    stopSelecting()
                },
                onDelete = { deleteTargets = visible.filter { it.id in selected } },
            )
        }

        if (busyText != null) BusyOverlay(busyText)
    }

    if (deleteTargets.isNotEmpty()) {
        val targets = deleteTargets
        DeleteConfirm(
            targets,
            onConfirm = {
                deleteTargets = emptyList()
                actions.delete(targets) { failed ->
                    if (selecting) stopSelecting()
                    if (failed.isNotEmpty()) {
                        notice = "有 ${failed.size} 个没删掉" to failed.take(5).joinToString("\n")
                    }
                }
            },
            onDismiss = { deleteTargets = emptyList() },
        )
    }
    detailItem?.let { VideoDetailDialog(it) { detailItem = null } }
    thumbnailItem?.let { ThumbnailChoiceDialog(it) { thumbnailItem = null } }
    if (showHidden) HiddenVideosDialog { showHidden = false }
    if (showFolders) FoldersDialog(onAdd = { showFolders = false; actions.pickFolder() }) { showFolders = false }
    if (showShortClips) {
        ChoiceDialog(
            title = "实况和短片",
            options = ShortClipFilter.entries.map { it.title },
            selected = settings.shortClips.ordinal,
            onPick = { settings.updateShortClips(ShortClipFilter.entries[it]); showShortClips = false },
            onDismiss = { showShortClips = false },
        )
    }
    notice?.let { (title, message) ->
        AlertDialog(
            onDismissRequest = { notice = null },
            confirmButton = { TextButton(onClick = { notice = null }) { Text("好") } },
            title = { Text(title) },
            text = { Text(message) },
            containerColor = Palette.surfaceHigh,
        )
    }
}

@Composable
private fun Header(
    visible: List<VideoItem>,
    selecting: Boolean,
    selected: Set<String>,
    hiddenCount: Int,
    shortCount: Int,
    onSelectAll: () -> Unit,
    onDone: () -> Unit,
    onStartSelecting: () -> Unit,
    onShortClips: () -> Unit,
    onAddFolder: () -> Unit,
    onShowFolders: () -> Unit,
    onShowHidden: () -> Unit,
) {
    val app = NyxApp.instance
    val library = app.library
    val settings = app.settings
    Column(Modifier.padding(bottom = 2.dp)) {
        Row(
            Modifier
                .padding(top = 18.dp)
                .heightIn(min = 56.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            if (selecting) {
                Text("选择视频", fontSize = 30.sp, fontWeight = FontWeight.Black, color = Palette.text)
            } else {
                // 标题用 Bodoni 斜体，像古典书籍的书名（和 iOS 版一样）
                Text(
                    "Nyx",
                    fontFamily = BodoniItalic,
                    fontSize = 46.sp,
                    color = Palette.text,
                    modifier = Modifier.testTag("home.title"),
                )
            }
            Spacer(Modifier.weight(1f))
            if (selecting) {
                val allSelected = LibraryArrange.toggleAll(selected, visible.map { it.id }).isEmpty()
                CapsuleButton(if (allSelected) "全不选" else "全选", onClick = onSelectAll)
                CapsuleButton("完成", prominent = true, onClick = onDone)
            } else {
                MoreMenu(hiddenCount, onStartSelecting, onShortClips, onAddFolder, onShowFolders, onShowHidden)
            }
        }
        if (selecting) {
            Text(
                "已选 ${selected.size} 个 · 共 ${visible.size} 个",
                fontSize = 13.sp,
                color = Palette.muted,
                modifier = Modifier.padding(top = 10.dp),
            )
        } else {
            Row(Modifier.padding(top = 14.dp), verticalAlignment = Alignment.CenterVertically) {
                SortChip(settings.sortOrder) { settings.updateSortOrder(it) }
                Spacer(Modifier.weight(1f))
                Text(
                    if (library.isLoading && library.items.isEmpty()) "正在读取…" else "${visible.size} 个视频",
                    fontSize = 12.5.sp,
                    fontWeight = FontWeight.Medium,
                    color = Palette.muted,
                    maxLines = 1,
                )
            }
            val parts = mutableListOf("媒体库 ${library.mediaCount}")
            if (app.folders.folders.isNotEmpty()) parts += "添加的文件夹 ${library.folderCount}"
            Text(
                parts.joinToString("  ·  "),
                fontSize = 12.sp,
                color = Palette.muted.copy(alpha = 0.85f),
                modifier = Modifier.padding(top = 10.dp),
            )
            val notShown = buildList {
                if (shortCount > 0) add("$shortCount 个短片")
                if (hiddenCount > 0) add("$hiddenCount 个已隐藏")
            }
            if (notShown.isNotEmpty()) {
                Row(Modifier.padding(top = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                    Icon(Icons.Outlined.VisibilityOff, null, tint = Palette.muted.copy(alpha = 0.85f), modifier = Modifier.size(13.dp))
                    Text(
                        " 没显示：" + notShown.joinToString("、"),
                        fontSize = 12.sp,
                        color = Palette.muted.copy(alpha = 0.85f),
                    )
                }
            }
        }
    }
}

@Composable
private fun SortChip(order: LibrarySortOrder, onPick: (LibrarySortOrder) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Box {
        Row(
            Modifier
                .heightIn(min = 32.dp)
                .background(Palette.surface.copy(alpha = 0.85f), CircleShape)
                .border(1.dp, Palette.hairline, CircleShape)
                .clickable { open = true }
                .padding(horizontal = 12.dp, vertical = 6.dp)
                .testTag("home.sortMenu"),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Icon(Icons.Rounded.SwapVert, null, tint = Palette.orange, modifier = Modifier.size(15.dp))
            Text(order.chipTitle, fontSize = 13.5.sp, fontWeight = FontWeight.SemiBold, color = Palette.text)
            Icon(Icons.Rounded.KeyboardArrowDown, null, tint = Palette.muted, modifier = Modifier.size(15.dp))
        }
        DropdownMenu(expanded = open, onDismissRequest = { open = false }, containerColor = Palette.surfaceHigh) {
            LibrarySortOrder.entries.forEach { option ->
                DropdownMenuItem(
                    text = { Text(option.title) },
                    leadingIcon = {
                        if (option == order) Icon(Icons.Rounded.Check, null, tint = Palette.orange) else Spacer(Modifier.size(24.dp))
                    },
                    onClick = { open = false; onPick(option) },
                )
            }
        }
    }
}

@Composable
private fun MoreMenu(
    hiddenCount: Int,
    onStartSelecting: () -> Unit,
    onShortClips: () -> Unit,
    onAddFolder: () -> Unit,
    onShowFolders: () -> Unit,
    onShowHidden: () -> Unit,
) {
    val app = NyxApp.instance
    var open by remember { mutableStateOf(false) }
    Box {
        Box(
            Modifier
                .size(38.dp)
                .background(Palette.surface.copy(alpha = 0.85f), CircleShape)
                .border(1.dp, Palette.hairline, CircleShape)
                .clickable { open = true }
                .testTag("home.moreMenu"),
            contentAlignment = Alignment.Center,
        ) {
            Icon(Icons.Rounded.MoreHoriz, "更多", tint = Palette.text)
        }
        DropdownMenu(expanded = open, onDismissRequest = { open = false }, containerColor = Palette.surfaceHigh) {
            MenuRow("多选", Icons.Outlined.CheckCircle) { open = false; onStartSelecting() }
            MenuRow("实况和短片：${app.settings.shortClips.shortLabel}", Icons.Outlined.Timer) { open = false; onShortClips() }
            HorizontalDivider(color = Palette.hairline)
            MenuRow("添加文件夹", Icons.Rounded.CreateNewFolder) { open = false; onAddFolder() }
            if (app.folders.folders.isNotEmpty()) {
                MenuRow("添加的文件夹（${app.folders.folders.size}）", Icons.Outlined.Folder) { open = false; onShowFolders() }
            }
            MenuRow("已隐藏的视频（$hiddenCount）", Icons.Outlined.VisibilityOff, enabled = hiddenCount > 0) {
                open = false; onShowHidden()
            }
        }
    }
}

@Composable
private fun MenuRow(text: String, icon: ImageVector, enabled: Boolean = true, danger: Boolean = false, onClick: () -> Unit) {
    DropdownMenuItem(
        text = { Text(text, color = if (danger) Palette.danger else Color.Unspecified) },
        leadingIcon = { Icon(icon, null, tint = if (danger) Palette.danger else Palette.text) },
        enabled = enabled,
        onClick = onClick,
    )
}

/** 长按卡片的菜单（和 iOS 版一样：多选 / 不再显示 / 详细信息 / 重选缩略图 / 删除）。 */
@Composable
private fun CardMenu(
    expanded: Boolean,
    onDismiss: () -> Unit,
    onSelect: () -> Unit,
    onHide: () -> Unit,
    onDetails: () -> Unit,
    onThumbnail: () -> Unit,
    onDelete: () -> Unit,
) {
    DropdownMenu(expanded = expanded, onDismissRequest = onDismiss, containerColor = Palette.surfaceHigh) {
        MenuRow("多选", Icons.Outlined.CheckCircle, onClick = onSelect)
        MenuRow("不再显示", Icons.Outlined.VisibilityOff, onClick = onHide)
        MenuRow("详细信息", Icons.Outlined.Info, onClick = onDetails)
        HorizontalDivider(color = Palette.hairline)
        MenuRow("重选缩略图", Icons.Outlined.Image, onClick = onThumbnail)
        MenuRow("删除", Icons.Outlined.Delete, danger = true, onClick = onDelete)
    }
}

@Composable
private fun AccessNotice(access: MediaAccess, actions: HomeActions) {
    val (message, button, action) = when (access) {
        MediaAccess.DENIED -> Triple("还没有读取视频的权限，所以看不到手机里的视频。", "允许读取视频", actions::requestMediaAccess)
        MediaAccess.PARTIAL -> Triple(
            "现在只能看到你挑选过的部分视频。想看全部，请把 Nyx 的「照片和视频」权限改成「始终允许全部」。",
            "去改权限",
            actions::requestMediaAccess,
        )
        MediaAccess.FULL -> return
    }
    Column(
        Modifier
            .padding(top = 14.dp)
            .fillMaxWidth()
            .background(Palette.surface.copy(alpha = 0.8f), RoundedCornerShape(14.dp))
            .border(1.dp, Palette.hairline, RoundedCornerShape(14.dp))
            .padding(14.dp),
    ) {
        Text(message, fontSize = 13.5.sp, color = Palette.text)
        Row(Modifier.padding(top = 8.dp)) {
            Text(
                button,
                fontSize = 14.sp,
                fontWeight = FontWeight.SemiBold,
                color = Palette.orange,
                modifier = Modifier.clickable { action() }.testTag("home.grant"),
            )
            Spacer(Modifier.size(18.dp))
            Text(
                "打开设置",
                fontSize = 14.sp,
                color = Palette.muted,
                modifier = Modifier.clickable { actions.openAppSettings() },
            )
        }
    }
}

@Composable
private fun EmptyState(noVideos: Boolean) {
    Column(
        Modifier
            .fillMaxWidth()
            .padding(top = 56.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        MoonIllustration(Modifier.padding(bottom = 6.dp))
        Text(if (noVideos) "还没有视频" else "视频都被隐藏了", fontSize = 20.sp, fontWeight = FontWeight.Bold, color = Palette.text)
        if (noVideos) {
            Column(
                Modifier
                    .widthIn(max = 380.dp)
                    .background(Palette.surface.copy(alpha = 0.7f), RoundedCornerShape(16.dp))
                    .border(1.dp, Palette.hairline, RoundedCornerShape(16.dp))
                    .padding(16.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                EmptyHint(Icons.Outlined.PhotoLibrary, "手机里的视频（相册、下载、Movies 文件夹）会自动出现在这里。")
                EmptyHint(Icons.Outlined.Folder, "把视频放进「Movies/Nyx」文件夹，再回来往下拉刷新。")
                EmptyHint(Icons.Rounded.CreateNewFolder, "或者点右上角「…」→「添加文件夹」。")
            }
        } else {
            Text(
                "点右上角「…」，可以找回「不再显示」的视频，\n或者改「实况和短片」的设置。",
                fontSize = 13.5.sp,
                color = Palette.muted,
                textAlign = TextAlign.Center,
            )
        }
    }
}

@Composable
private fun EmptyHint(icon: ImageVector, text: String) {
    Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        Icon(icon, null, tint = Palette.orange, modifier = Modifier.size(18.dp))
        Text(text, fontSize = 13.5.sp, color = Palette.text.copy(alpha = 0.9f))
    }
}

@Composable
private fun Footer() {
    Row(
        Modifier
            .fillMaxWidth()
            .padding(top = 36.dp)
            .windowInsetsPadding(WindowInsets.navigationBars),
        horizontalArrangement = Arrangement.Center,
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(Icons.Rounded.NightsStay, null, tint = Palette.muted.copy(alpha = 0.6f), modifier = Modifier.size(11.dp))
        Text(
            " Nyx ${BuildConfig.VERSION_NAME}（编译号 ${BuildConfig.VERSION_CODE}）",
            fontSize = 11.sp,
            color = Palette.muted.copy(alpha = 0.6f),
        )
    }
}

@Composable
private fun SelectionBar(count: Int, modifier: Modifier, onHide: () -> Unit, onDelete: () -> Unit) {
    val enabled = count > 0
    Row(
        modifier
            .fillMaxWidth()
            .background(Palette.surfaceHigh.copy(alpha = 0.96f))
            .windowInsetsPadding(WindowInsets.navigationBars)
            .padding(horizontal = 20.dp, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Row(
            Modifier.clickable(enabled = enabled, onClick = onHide).testTag("home.hideSelected"),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(Icons.Outlined.VisibilityOff, null, tint = if (enabled) Palette.orange else Palette.muted)
            Text(" 不再显示", fontSize = 15.sp, fontWeight = FontWeight.SemiBold, color = if (enabled) Palette.orange else Palette.muted)
        }
        Spacer(Modifier.weight(1f))
        Text("已选 $count 个", fontSize = 13.sp, color = Palette.muted, modifier = Modifier.testTag("home.selectionCount"))
        Spacer(Modifier.weight(1f))
        Row(
            Modifier.clickable(enabled = enabled, onClick = onDelete).testTag("home.deleteSelected"),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(Icons.Outlined.Delete, null, tint = if (enabled) Palette.danger else Palette.muted)
            Text(" 删除", fontSize = 15.sp, fontWeight = FontWeight.SemiBold, color = if (enabled) Palette.danger else Palette.muted)
        }
    }
}

@Composable
private fun DeleteConfirm(targets: List<VideoItem>, onConfirm: () -> Unit, onDismiss: () -> Unit) {
    val media = targets.count { it.isMedia }
    val files = targets.size - media
    val lines = buildList {
        if (files > 0) add(if (media > 0) "$files 个文件会直接删掉，不能恢复。" else "文件会直接删掉，不能恢复。")
        if (media > 0) {
            val where = if (android.os.Build.VERSION.SDK_INT >= 30) "会移到系统回收站（一般 30 天内能找回）" else "会从手机里删掉"
            add(if (files > 0) "媒体库里的 $media 个$where，系统还会再问你一次。" else "$where，系统可能还会再问你一次。")
        }
    }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(if (targets.size == 1) "删除「${targets[0].title}」？" else "删除这 ${targets.size} 个视频？") },
        text = { Text(lines.joinToString("\n")) },
        confirmButton = {
            TextButton(onClick = onConfirm, modifier = Modifier.testTag("home.confirmDelete")) {
                Text("删除", color = Palette.danger)
            }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("取消") } },
        containerColor = Palette.surfaceHigh,
    )
}

@Composable
fun ChoiceDialog(title: String, options: List<String>, selected: Int, onPick: (Int) -> Unit, onDismiss: () -> Unit) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(title) },
        text = {
            Column {
                options.forEachIndexed { index, option ->
                    Row(
                        Modifier
                            .fillMaxWidth()
                            .clickable { onPick(index) }
                            .padding(vertical = 12.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Box(Modifier.size(24.dp)) {
                            if (index == selected) Icon(Icons.Rounded.Check, null, tint = Palette.orange)
                        }
                        Text("  $option", fontSize = 15.sp, color = Palette.text)
                    }
                }
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text("关闭") } },
        containerColor = Palette.surfaceHigh,
    )
}

@Composable
private fun BusyOverlay(text: String) {
    Box(
        Modifier
            .fillMaxSize()
            .background(Color.Black.copy(alpha = 0.55f))
            .clickable(enabled = true, onClick = {}),
        contentAlignment = Alignment.Center,
    ) {
        Column(
            Modifier
                .padding(24.dp)
                .widthIn(max = 340.dp)
                .background(Palette.surfaceHigh, RoundedCornerShape(20.dp))
                .border(1.dp, Palette.hairline, RoundedCornerShape(20.dp))
                .padding(24.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            androidx.compose.material3.CircularProgressIndicator(color = Palette.orange)
            Text(text, fontSize = 15.sp, color = Palette.text, textAlign = TextAlign.Center)
        }
    }
}

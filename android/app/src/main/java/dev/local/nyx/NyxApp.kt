package dev.local.nyx

import android.app.Application
import dev.local.nyx.data.AddedFolders
import dev.local.nyx.data.LibrarySettings
import dev.local.nyx.data.PlaybackStore
import dev.local.nyx.data.ThumbnailStore
import dev.local.nyx.data.VideoLibrary

/** 整个 App 共用的几样东西：视频清单、设置、观看进度、封面。 */
class NyxApp : Application() {
    lateinit var settings: LibrarySettings
        private set
    lateinit var playback: PlaybackStore
        private set
    lateinit var folders: AddedFolders
        private set
    lateinit var library: VideoLibrary
        private set
    lateinit var thumbnails: ThumbnailStore
        private set

    override fun onCreate() {
        super.onCreate()
        instance = this
        settings = LibrarySettings(this)
        playback = PlaybackStore(this)
        folders = AddedFolders(this)
        library = VideoLibrary(this, folders)
        thumbnails = ThumbnailStore(this)
    }

    companion object {
        lateinit var instance: NyxApp
            private set
    }
}

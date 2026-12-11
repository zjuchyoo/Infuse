import AVFoundation
import SwiftUI

@main
struct InfuseApp: App {
    @StateObject private var library = VideoLibrary()
    @StateObject private var playback = PlaybackStore.shared
    @StateObject private var settings = LibrarySettings.shared
    @StateObject private var folders = AddedFolders.shared

    init() {
        // 和系统 TV App 一样：开着静音模式也有声音。
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
    }

    var body: some Scene {
        WindowGroup {
            HomeView()
                .environmentObject(library)
                .environmentObject(playback)
                .environmentObject(settings)
                .environmentObject(folders)
                .preferredColorScheme(.dark)
                .tint(Palette.orange)
        }
    }
}

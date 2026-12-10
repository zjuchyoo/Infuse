import AVFoundation
import SwiftUI

@main
struct InfuseApp: App {
    @StateObject private var library = VideoLibrary()

    init() {
        // 和系统 TV App 一样：开着静音模式也有声音。
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
    }

    var body: some Scene {
        WindowGroup {
            HomeView()
                .environmentObject(library)
                .preferredColorScheme(.dark)
                .tint(Palette.orange)
        }
    }
}

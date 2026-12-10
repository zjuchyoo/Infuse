import AVFoundation
import UIKit

/// 打开 Infuse 自己的播放界面（全屏盖在首页上面）。
enum PlayerLauncher {
    @MainActor
    static func present(video: VideoItem, playerItem: AVPlayerItem) {
        guard let presenter = topViewController() else { return }
        let controller = PlayerViewController(video: video, playerItem: playerItem)
        presenter.present(controller, animated: true)
    }

    @MainActor
    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let windows = scenes.flatMap { $0.windows }
        let window = windows.first(where: { $0.isKeyWindow }) ?? windows.first
        var top = window?.rootViewController
        while let presented = top?.presentedViewController {
            top = presented
        }
        return top
    }
}

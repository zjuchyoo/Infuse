import AVFoundation
import AVKit
import UIKit

/// 0.1 版先用系统自带的播放界面；1.0 版换成 Infuse 自己的播放器（手势、增亮、精调）。
enum SystemPlayer {
    @MainActor
    static func present(_ item: AVPlayerItem) {
        guard let presenter = topViewController() else { return }
        try? AVAudioSession.sharedInstance().setActive(true)
        let player = AVPlayer(playerItem: item)
        let controller = AVPlayerViewController()
        controller.player = player
        controller.allowsPictureInPicturePlayback = false
        controller.modalPresentationStyle = .fullScreen
        presenter.present(controller, animated: true) {
            player.play()
        }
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

import AVFoundation
import UIKit

/// 打开 Infuse 自己的播放界面（全屏盖在首页上面）。
enum PlayerLauncher {
    @MainActor
    static func present(video: VideoItem, playerItem: AVPlayerItem) {
        // 1.3：有个播放界面收起了、只剩小窗在播
        if let hidden = PictureInPictureKeeper.hidden {
            if hidden.videoID == video.id {
                // 点的就是小窗里那个视频：弹回原来的播放界面，进度接着走
                hidden.restoreFromPictureInPicture()
            } else {
                // 换了一个视频：先关掉小窗，再打开新的
                hidden.close {
                    present(video: video, playerItem: playerItem)
                }
            }
            return
        }
        guard let presenter = topViewController() else { return }
        let controller = PlayerViewController(video: video, playerItem: playerItem)
        // 1.2：正在播别的视频时（别的 App 分享进来一个新的），先关掉旧的，再打开新的
        if let current = presenter as? PlayerViewController, let base = current.presentingViewController {
            current.close {
                base.present(controller, animated: true)
            }
            return
        }
        presenter.present(controller, animated: true)
    }

    @MainActor
    static func topViewController() -> UIViewController? {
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

/// 1.3.2：播放界面是不是正盖在首页上（收成小窗时不算）。
@MainActor
enum PlayerScreen {
    static var isShowing = false
    /// 播放界面要消失了（关掉或收成小窗）
    nonisolated static let didHide = Notification.Name("dev.local.infuse.playerDidHide")
}

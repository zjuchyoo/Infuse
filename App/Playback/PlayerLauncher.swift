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

/// 1.4：退出播放界面以后，核对首页是不是按现在的方向排的版。
///
/// 播放界面盖着的时候首页不在屏幕上，系统转屏不通知它，退出时才按新的尺寸放回来。机器正忙时偶尔会漏掉，
/// 首页就一直按转之前的方向排版（竖着的屏幕上摆着横排的首页）。排得对的时候，这里什么也不做。
@MainActor
enum HomeLayout {
    /// 首页最近一次是横着排的还是竖着排的（首页自己报告）
    static var isLandscape: Bool?

    /// 刚开始退出、退出动画放完、再过一会儿，各核对一次。
    static func checkSoon(in window: UIWindow?) {
        guard UIDevice.current.userInterfaceIdiom != .pad else { return }
        for delay in [0, 0.3, 1] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak window] in check(in: window) }
        }
    }

    private static func check(in window: UIWindow?) {
        guard let window, let home = window.rootViewController?.viewIfLoaded, home.window === window,
              let isLandscape, isLandscape != (window.bounds.width > window.bounds.height)
        else { return }
        mark("stale", home, window)
        UIView.performWithoutAnimation {
            // 从外到里，每一层都要铺满窗口
            var layers: [UIView] = []
            var layer: UIView? = home
            while let current = layer, current !== window {
                layers.append(current)
                layer = current.superview
            }
            for view in layers.reversed() where view.bounds.size != window.bounds.size {
                view.frame = CGRect(origin: .zero, size: window.bounds.size)
            }
            home.setNeedsLayout()
            home.layoutIfNeeded()
            // 尺寸对了，SwiftUI 里面可能还记着转之前的：高度少一点点再还原，让它重新量一遍
            let frame = home.frame
            home.frame.size.height -= 1
            home.layoutIfNeeded()
            home.frame = frame
            home.layoutIfNeeded()
        }
        DispatchQueue.main.async { mark("fixed", home, window) }
    }

    /// 界面测试的方向记录里写下每一层的尺寸（从首页到窗口）、首页自己量到的方向。
    private static func mark(_ event: String, _ home: UIView, _ window: UIWindow) {
        #if DEBUG
        var sizes: [String] = []
        var layer: UIView? = home
        while let current = layer {
            sizes.append("\(Int(current.bounds.width))x\(Int(current.bounds.height))")
            layer = current === window ? nil : current.superview
        }
        OrientationLog.shared.mark("\(event)[\(sizes.joined(separator: "<"))|\(isLandscape == true ? "landscape" : "portrait")]")
        #endif
    }
}

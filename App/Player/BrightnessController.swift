import AVFoundation
import UIKit

/// 亮度 0～200%：0～100% 调屏幕亮度；超过 100% 时屏幕保持最亮，多出来的部分给画面增亮。
/// 只在看片时生效：离开播放界面或切到后台时恢复原来的屏幕亮度。
@MainActor
final class BrightnessController {
    /// 视频本身已经带了画面处理（比如「照片」里编辑过的视频）时不能叠加增亮，只能调到 100%。
    var boostAvailable = false
    /// 暂停时画面需要重画（增亮强度变了）
    var onFrameRefreshNeeded: (@MainActor () -> Void)?
    /// 1.4：增亮挂到视频上了、拿掉了、换了强度：拖动时用的小图也要跟着变。没挂着时给 nil。
    var onBoostChanged: (@MainActor (BoostRenderer?) -> Void)?
    private(set) var total = BrightnessLevel.screenMax

    private let playerItem: AVPlayerItem
    private let renderer = BoostRenderer()
    private var composition: AVVideoComposition?
    /// 增亮现在挂在视频上（界面测试的探针里显示）
    private(set) var boostAttached = false
    private var originalScreenBrightness: CGFloat?

    init(playerItem: AVPlayerItem) {
        self.playerItem = playerItem
    }

    var maxTotal: Int {
        boostAvailable ? BrightnessLevel.boostedMax : BrightnessLevel.screenMax
    }

    /// 手势开始时的总亮度（屏幕亮度可能被系统自动调过，所以每次重新读）。
    func startTotal(screen: UIScreen?) -> Int {
        if boostAttached, total > BrightnessLevel.screenMax { return total }
        guard let screen else { return total }
        return BrightnessLevel.total(screenBrightness: Double(screen.brightness), boostStrength: 0)
    }

    func apply(total newTotal: Int, screen: UIScreen?) {
        let clamped = min(max(newTotal, 0), maxTotal)
        if let screen {
            if originalScreenBrightness == nil {
                originalScreenBrightness = screen.brightness
            }
            let level = CGFloat(BrightnessLevel.screenBrightness(total: clamped))
            if abs(screen.brightness - level) > 0.001 {
                screen.brightness = level
            }
        }
        let oldStrength = BrightnessLevel.boostStrength(total: total)
        total = clamped
        let strength = BrightnessLevel.boostStrength(total: clamped)
        guard boostAvailable, strength != oldStrength else { return }
        if strength > 0, !boostAttached {
            if composition == nil {
                composition = renderer.makeComposition(for: playerItem.asset)
            }
            playerItem.videoComposition = composition
            boostAttached = true
            onBoostChanged?(renderer)
        }
        renderer.setStrength(strength) { [weak self] in
            guard let self else { return }
            if self.boostAttached {
                self.onBoostChanged?(self.renderer)
            }
            self.onFrameRefreshNeeded?()
        }
    }

    /// 手势结束：回到 100% 以内就把增亮从视频上拿掉，省电，也保留 HDR 视频原本的效果。
    func gestureEnded() {
        guard boostAttached, BrightnessLevel.boostStrength(total: total) == 0 else { return }
        playerItem.videoComposition = nil
        boostAttached = false
        onBoostChanged?(nil)
        onFrameRefreshNeeded?()
    }

    func restoreScreen(_ screen: UIScreen?) {
        guard let screen, let original = originalScreenBrightness else { return }
        screen.brightness = original
    }

    func reapplyScreen(_ screen: UIScreen?) {
        guard let screen, originalScreenBrightness != nil else { return }
        screen.brightness = CGFloat(BrightnessLevel.screenBrightness(total: total))
    }
}

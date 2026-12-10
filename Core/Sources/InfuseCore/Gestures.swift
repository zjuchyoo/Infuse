import Foundation

/// 一次滑动是左右滑（快进）还是上下滑（亮度）。
/// 在手指移动超过系统判定距离的那一刻决定，之后整次滑动都不再改。
enum PanAxis: Equatable {
    case horizontal
    case vertical

    /// - dx、dy：从手指按下到现在移动了多少点；
    /// - velocityX、velocityY：那一刻的速度。移动量几乎为 0（拿不到按下的位置）时改用速度判断，
    ///   不能一律当成上下滑，否则左右滑会被当成调亮度或者没反应。
    static func decide(dx: Double, dy: Double, velocityX: Double, velocityY: Double) -> PanAxis {
        if abs(dx) < 1, abs(dy) < 1 {
            return abs(velocityX) > abs(velocityY) ? .horizontal : .vertical
        }
        return abs(dx) > abs(dy) ? .horizontal : .vertical
    }
}

/// iPhone 播放界面的横竖屏（iPad 跟着设备方向转，不用这个）。
enum PlayerOrientation: Equatable {
    case portrait
    case landscape

    /// 打开视频时：横的视频横屏；竖的、正方形的、不知道尺寸的竖屏。
    static func initial(for shape: VideoShape) -> PlayerOrientation {
        shape == .landscape ? .landscape : .portrait
    }

    /// 点横竖屏按钮：换成另一种。
    var toggled: PlayerOrientation {
        self == .landscape ? .portrait : .landscape
    }

    /// 按钮上写「点了会变成什么」：现在竖屏就写「横屏」。
    var buttonTitle: String {
        self == .landscape ? "竖屏" : "横屏"
    }
}

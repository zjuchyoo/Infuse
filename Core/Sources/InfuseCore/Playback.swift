import Foundation

/// 播放进度：记住每个视频看到哪里，下次接着播。
enum PlaybackProgress {
    /// 离结尾不到 1 秒就算看完，下次从头播（和安卓版一样）。
    static let endMargin = 1.0

    /// 要保存的位置；nil 表示下次从头开始。
    static func positionToStore(position: Double, duration: Double) -> Double? {
        guard position.isFinite, position > 0 else { return nil }
        if duration > 0, position >= duration - endMargin { return nil }
        return position
    }

    /// 首页缩略图底部进度条：看到 98% 以上就不画了（和安卓版一样）。
    static let hideBarFraction = 0.98

    /// 首页缩略图底部进度条的比例；没看过、刚开头或快看完时为 nil。
    static func fraction(position: Double?, duration: Double) -> Double? {
        guard let position, duration > 0, position > 0 else { return nil }
        let value = position / duration
        return value < hideBarFraction ? value : nil
    }
}

/// 双击快进/快退的累计量：连续双击同一边会累加（+10、+20…），换方向从头算。
struct DoubleTapAccumulator {
    static let step = 10

    private(set) var total = 0

    mutating func register(forward: Bool) -> Int {
        if forward {
            if total < 0 { total = 0 }
            total += Self.step
        } else {
            if total > 0 { total = 0 }
            total -= Self.step
        }
        return total
    }

    mutating func reset() {
        total = 0
    }
}

/// 视频画面的方向，用来决定播放时横屏还是竖屏。
enum VideoShape: Equatable {
    case landscape
    case portrait
    case square

    init(width: Int, height: Int) {
        if width <= 0 || height <= 0 || width == height {
            self = .square
        } else {
            self = width > height ? .landscape : .portrait
        }
    }
}

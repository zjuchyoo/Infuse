import Foundation

/// 一次拖动（手指按下到松手）的成绩单：手指动的时候画面换得勤不勤、最长卡了多久。
/// 首页「…」菜单里打开「显示滑动数据」后，播放界面上显示的就是它（1.4）；界面测试的探针也读它（1.3.4 起）。
struct ScrubStats {
    /// 两次手指移动隔了这么久以上，算停着，不计入「在动」的时间（秒）。
    static let restGap = 0.1

    /// 0 表示还没拖过
    private(set) var began: Double = 0
    /// 开始拖动时备好了几张画面
    private(set) var readyFrames = 0
    private(set) var ended: Double?
    /// 画面换了几次（播放器跳完 + 换备好的画面）、其中备好的画面几次
    private(set) var changes = 0
    private(set) var preparedChanges = 0
    /// 手指真正在动的时间，和这段时间里画面换了几次
    private(set) var movingTime: Double = 0
    private(set) var movingChanges = 0
    /// 手指已经指到别处、画面还停在旧的一张，最长多久（秒）
    private(set) var longestFreeze: Double = 0
    /// 手指在动时，两次换画面之间最长隔了多久（秒）。1.3.4 起的旧算法，留着和以前的数字比
    private(set) var maxGap: Double = 0
    /// 同时在跑的后台解码最多几个
    private(set) var peakJobs = 0

    private var tolerance = 0.05
    private var position: Double = 0
    private var shown: Double = 0
    private var lastMove: Double?
    /// 手指指到了别的画面、还没换过去：从什么时候开始等的
    private var waitingSince: Double?
    private var lastChange: Double = 0
    private var fingerMovedSinceChange = false
    private var forward: [Double] = []
    private var backward: [Double] = []
    private var keyFrame: [Double] = []

    init() {}

    /// `position`：开始拖动时画面停在哪；`frameDuration`：视频一帧多长（差不到一帧半，不算画面没跟上）。
    init(began: Double, position: Double, frameDuration: Double, readyFrames: Int) {
        self.began = began
        self.position = position
        self.readyFrames = readyFrames
        shown = position
        lastChange = began
        tolerance = max(0.05, frameDuration * 1.5)
    }

    mutating func fingerMoved(to newPosition: Double, at now: Double) {
        if let lastMove, now - lastMove <= Self.restGap {
            movingTime += now - lastMove
        }
        lastMove = now
        position = newPosition
        fingerMovedSinceChange = true
        if waitingSince == nil, abs(shown - position) > tolerance {
            waitingSince = now
        }
    }

    /// 屏幕上换成了 `time` 这一刻的画面。
    mutating func changed(to time: Double, at now: Double, prepared: Bool) {
        if fingerMovedSinceChange {
            maxGap = max(maxGap, now - lastChange)
        }
        lastChange = now
        fingerMovedSinceChange = false
        changes += 1
        if prepared { preparedChanges += 1 }
        if let lastMove, now - lastMove <= Self.restGap { movingChanges += 1 }
        shown = time
        if let waitingSince {
            longestFreeze = max(longestFreeze, now - waitingSince)
        }
        waitingSince = abs(shown - position) > tolerance ? now : nil
    }

    mutating func seekDone(seconds: Double, exact: Bool, backward isBackward: Bool) {
        if !exact {
            keyFrame.append(seconds)
        } else if isBackward {
            backward.append(seconds)
        } else {
            forward.append(seconds)
        }
    }

    mutating func observeJobs(_ running: Int) {
        peakJobs = max(peakJobs, running)
    }

    mutating func end(at now: Double) {
        ended = now
        if let waitingSince {
            longestFreeze = max(longestFreeze, now - waitingSince)
            self.waitingSince = nil
        }
    }

    /// 手指在动的时候，平均每秒换几张画面。动得太短（不到 0.1 秒）算不出来。
    var picturesPerSecond: Double? {
        movingTime >= 0.1 ? Double(movingChanges) / movingTime : nil
    }

    /// 给用户看的几行字。`behind`、`ahead`：现在前后各备好了多少秒；`landing`：松手后多少毫秒停好；
    /// `megabytes`：备好的画面占多少内存；`packing`、`opening`：压缩、解开一张各要多少秒（还没量出来是 nil）；
    /// `isPlain`：这台机器压缩太慢，存的是没压缩的小图；`fallsBehind`：播放时备得比播得慢，先停着。
    func report(
        behind: Double, ahead: Double, landing: Double?,
        megabytes: Int, packing: Double?, opening: Double?, isPlain: Bool, fallsBehind: Bool = false
    ) -> [String] {
        var lines: [String] = []
        if began > 0 {
            lines.append(picturesPerSecond.map { "每秒换 \(Int($0.rounded())) 张" } ?? "滑得太短，算不出每秒换几张")
            lines.append("最长卡 \(Int((longestFreeze * 1000).rounded())) 毫秒")
            if let landing {
                lines.append("松手后 \(Int(landing.rounded())) 毫秒停好")
            }
        }
        lines.append("备好前 \(Int(behind.rounded())) 秒、后 \(Int(ahead.rounded())) 秒")
        if fallsBehind { lines.append("播放时备不过来，先停着") }
        lines.append("占 \(megabytes) MB" + (isPlain ? "，没压缩" : ""))
        var costs: [String] = []
        if !isPlain, let packing { costs.append("压一张 \(String(format: "%.1f", packing * 1000)) 毫秒") }
        if let opening { costs.append("解一张 \(String(format: "%.1f", opening * 1000)) 毫秒") }
        if !costs.isEmpty { lines.append(costs.joined(separator: "、")) }
        return lines
    }

    /// 探针里的一行：t 拖了多少毫秒、c 画面换了几次（其中备好的几次）、g 手指在动时最久多少毫秒没换、
    /// f / b / k 往前精确 / 往后精确 / 关键帧跳转「次数:平均毫秒:最长毫秒」、j 同时在跑的后台解码最多几个、m 开始时备好几张、
    /// r 手指在动时每秒换几张、z 画面没跟上手指最长多少毫秒（1.4）。
    func summary(now: Double) -> String {
        guard began > 0 else { return "-" }
        func ms(_ value: Double) -> Int { Int((value * 1000).rounded()) }
        func group(_ values: [Double]) -> String {
            guard !values.isEmpty else { return "0" }
            return "\(values.count):\(ms(values.reduce(0, +) / Double(values.count))):\(ms(values.max() ?? 0))"
        }
        let rate = picturesPerSecond.map { "\(Int($0.rounded()))" } ?? "-"
        return "t\(ms((ended ?? now) - began)) c\(changes)/\(preparedChanges) g\(ms(maxGap)) "
            + "f\(group(forward)) b\(group(backward)) k\(group(keyFrame)) j\(peakJobs) m\(readyFrames) r\(rate) z\(ms(longestFreeze))"
    }
}

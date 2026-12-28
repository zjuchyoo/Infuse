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
    /// 最长的那一次，是因为手指下没有备好的画面、在等播放器（1.5）；否则是备好了、但换得慢
    private(set) var longestFreezeIsUnprepared = false
    /// 手指在动时，两次换画面之间最长隔了多久（秒）。1.3.4 起的旧算法，留着和以前的数字比
    private(set) var maxGap: Double = 0
    /// 同时在跑的后台解码最多几个
    private(set) var peakJobs = 0

    private var tolerance = 0.05
    private var position: Double = 0
    private var shown: Double = 0
    private var lastMove: Double?
    /// 屏幕上是隔一截才有的一张：手指离它不到半截，它就是最近的，不算没跟上
    private var slack = 0.0
    /// 手指挪一个点走多少秒片子：差得比这多，看得出画面没到手指下，再近也算没跟上。
    /// 左右滑一个点 0.14 秒；拖进度条，10 分钟的片子一个点一秒半
    var secondsPerPoint = 0.15
    /// 手指指到了别的画面、还没换过去：从什么时候开始等的
    private var waitingSince: Double?
    /// 这次等的是播放器
    private var waitingForPlayer = false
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
        check(at: now)
    }

    /// 屏幕上已经是备好的里面离手指最近的一张，它两边隔 `gap` 秒：没有更近的可换，不算没跟上。
    mutating func isNearest(gap: Double, at now: Double) {
        slack = allowance(gap)
        check(at: now)
    }

    private func allowance(_ gap: Double) -> Double {
        min(max(gap, 0) / 2, secondsPerPoint)
    }

    private mutating func check(at now: Double) {
        if isBehind {
            if waitingSince == nil { waitingSince = now }
        } else if waitingSince != nil {
            // 屏幕上先换好了前面的一张，手指这才走到：跟上了。1.4 没管这个，手指停在那里、
            // 直到播放器跳完才算数，「最长卡」凭空多出一百多毫秒（用户截图里的 185、179 毫秒多半就是它）
            countFreeze(until: now)
            waitingSince = nil
            waitingForPlayer = false
        }
    }

    private var isBehind: Bool { abs(shown - position) > tolerance + slack }

    /// 手指下没有备好的画面，让播放器去跳了。
    mutating func askedPlayer() {
        waitingForPlayer = true
    }

    private mutating func countFreeze(until now: Double) {
        guard let waitingSince, now - waitingSince > longestFreeze else { return }
        longestFreeze = now - waitingSince
        longestFreezeIsUnprepared = waitingForPlayer
    }

    /// 屏幕上换成了 `time` 这一刻的画面。`gap`：它是整部片子那套里的，两边的画面隔多久（秒）。
    mutating func changed(to time: Double, at now: Double, prepared: Bool, gap: Double = 0) {
        // 播放器连着跳到同一个关键帧：画面没变，不算换了一张，卡着的也还卡着
        guard abs(time - shown) > 0.001 else { return }
        if fingerMovedSinceChange {
            maxGap = max(maxGap, now - lastChange)
        }
        lastChange = now
        fingerMovedSinceChange = false
        changes += 1
        if prepared { preparedChanges += 1 }
        if let lastMove, now - lastMove <= Self.restGap { movingChanges += 1 }
        shown = time
        slack = allowance(gap)
        countFreeze(until: now)
        waitingSince = isBehind ? now : nil
        waitingForPlayer = false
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
        countFreeze(until: now)
        waitingSince = nil
    }

    /// 手指在动的时候，平均每秒换几张画面。动得太短（不到 0.1 秒）算不出来。
    var picturesPerSecond: Double? {
        movingTime >= 0.1 ? Double(movingChanges) / movingTime : nil
    }

    /// 「显示滑动数据」里除了这次滑动，还要看的（都是现在的）。
    struct Surroundings {
        /// 前后各连着备好了多少秒
        var behind = 0.0
        var ahead = 0.0
        /// 整部片子那套备了几张、隔多久一张（秒）；这个片子没有这一套就是 nil
        var overview: (count: Int, spacing: Double)?
        /// 松手后多少毫秒停好
        var landing: Double?
        /// 备好的画面占多少内存
        var megabytes = 0
        /// 备一张（解原片、缩小、压缩）、压缩一张、解开一张各要多少秒；还没量出来是 nil
        var decoding: Double?
        var packing: Double?
        var opening: Double?
        /// 这台机器压缩太慢，存的是没压缩的小图
        var isPlain = false
        /// 播放时备得比播得慢，先停着
        var fallsBehind = false
        /// 正在播放：每秒放出来几张、片子本来每秒几张
        var playing: (rate: Double, nominal: Double)?
    }

    /// 给用户看的几行字。
    func report(_ now: Surroundings) -> [String] {
        var lines: [String] = []
        if began > 0 {
            lines.append(picturesPerSecond.map { "每秒换 \(Int($0.rounded())) 张" } ?? "滑得太短，算不出每秒换几张")
            let freeze = Int((longestFreeze * 1000).rounded())
            // 卡得短的看不出来，不用说为什么
            lines.append("最长卡 \(freeze) 毫秒" + (freeze < 50 ? "" : longestFreezeIsUnprepared ? "（没备好）" : "（换得慢）"))
            if let landing = now.landing {
                lines.append("松手后 \(Int(landing.rounded())) 毫秒停好")
            }
        }
        lines.append("备好前 \(Int(now.behind.rounded())) 秒、后 \(Int(now.ahead.rounded())) 秒")
        if let overview = now.overview {
            lines.append("整部片子 \(overview.count) 张，隔 \(String(format: "%.1f", overview.spacing)) 秒")
        }
        if now.fallsBehind { lines.append("播放时备不过来，先停着") }
        lines.append("占 \(now.megabytes) MB" + (now.isPlain ? "，没压缩" : ""))
        var costs: [String] = []
        func add(_ name: String, _ seconds: Double?) {
            if let seconds { costs.append("\(name) \(String(format: "%.1f", seconds * 1000))") }
        }
        add("备", now.decoding)
        if !now.isPlain { add("压", now.packing) }
        add("解", now.opening)
        if !costs.isEmpty { lines.append("一张要" + costs.joined(separator: "、") + " 毫秒") }
        if let playing = now.playing {
            lines.append("播放每秒 \(Int(playing.rate.rounded())) 张，片子 \(Int(playing.nominal.rounded())) 张")
        }
        return lines
    }

    /// 探针里的一行：t 拖了多少毫秒、c 画面换了几次（其中备好的几次）、g 手指在动时最久多少毫秒没换、
    /// f / b / k 往前精确 / 往后精确 / 关键帧跳转「次数:平均毫秒:最长毫秒」、j 同时在跑的后台解码最多几个、m 开始时备好几张、
    /// r 手指在动时每秒换几张、z 画面没跟上手指最长多少毫秒（1.4；1.5 起后面带 p 的是在等播放器）。
    func summary(now: Double) -> String {
        guard began > 0 else { return "-" }
        func ms(_ value: Double) -> Int { Int((value * 1000).rounded()) }
        func group(_ values: [Double]) -> String {
            guard !values.isEmpty else { return "0" }
            return "\(values.count):\(ms(values.reduce(0, +) / Double(values.count))):\(ms(values.max() ?? 0))"
        }
        let rate = picturesPerSecond.map { "\(Int($0.rounded()))" } ?? "-"
        return "t\(ms((ended ?? now) - began)) c\(changes)/\(preparedChanges) g\(ms(maxGap)) "
            + "f\(group(forward)) b\(group(backward)) k\(group(keyFrame)) j\(peakJobs) m\(readyFrames) r\(rate) z\(ms(longestFreeze))\(longestFreezeIsUnprepared ? "p" : "")"
    }
}

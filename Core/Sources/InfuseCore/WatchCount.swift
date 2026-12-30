import Foundation

/// 「看过几次」怎么算（1.6，用户审过的规则）：
/// - 一次打开，画面在动的时间攒够 1 分钟记 1 次，不到 2 分钟的短片看满一半就算。正常放、手指拖着看都算（拖动按拖了几秒），暂停不算；
/// - 不到 10 秒就关的当误点，什么都不记；
/// - 接着上次往后看不重复记，倒回去重看才再加 1；
/// - 一次打开最多加 1，除非整部放完又从头放。
struct WatchRule: Equatable {
    /// 看满多少秒算看过一次
    var full = 60.0
    /// 不到这么多秒当误点
    var ignored = 10.0

    static let standard = WatchRule()

    /// 这么长的视频要看满几秒。时长读不出来的按长片算。
    func needed(duration: Double) -> Double {
        duration.isFinite && duration > 0 ? min(full, duration / 2) : full
    }

    func ignoredBelow(duration: Double) -> Double {
        min(ignored, needed(duration: duration))
    }
}

/// 一个视频看过几次（watch-counts.json 里的一条）。
struct WatchTally: Codable, Equatable {
    /// 看过几次；0 就是「未看」
    var count = 0
    /// 看到过哪里（秒）。再打开时，在它前面的算重看，在它后面的算接着往后看。
    var mark = 0.0
    /// 一共看了多少秒
    var seconds = 0.0

    static let maxCount = 9_999

    /// 用户在「详细信息」里自己改次数。
    mutating func setCount(_ value: Int, duration: Double) {
        let new = min(max(value, 0), Self.maxCount)
        if new == 0 {
            // 变回「未看」：下次看当第一次看
            mark = 0
        } else if count == 0 {
            // Nyx 没记过、用户说看过：当整部都看过，下次再看就加 1（不然会被当成接着往后看）
            mark = max(duration, 0)
        }
        count = new
    }

    /// 1.5 和更早的记录没有次数：看到过 1 分钟（短片一半）以后的，从 1 次算起；停在更前面的当误点，变回「未看」。
    static func fromOldRecord(position: Double?, duration: Double) -> WatchTally {
        // 没有位置就是看完了
        guard let position else { return WatchTally(count: 1, mark: max(duration, 0)) }
        guard position >= WatchRule.standard.needed(duration: duration) else { return WatchTally() }
        return WatchTally(count: 1, mark: position)
    }
}

/// 打开一个视频以后看了多少。播放界面每次更新时间、手指每拖动一下都告诉它，存进度的时候拿它的结果去改次数。
///
/// 每次存都从头算一遍（不是攒着最后才算），所以 App 半路被系统关掉，存下来的次数也是对的。
struct WatchSession {
    private let rule: WatchRule
    private let duration: Double

    // 这一轮：从打开到关掉；整部放完又从头放，算新的一轮
    private var countBefore: Int
    private var markBefore: Double
    /// 放了几秒：以前看到过的部分 / 没看到过的部分
    private var back = 0.0
    private var fresh = 0.0
    /// 手指拖了几秒
    private var drag = 0.0
    /// 放到过的最远处
    private var top = 0.0
    /// 播放器报告放到片尾了（可能是拖过去的，不一定真放到那儿）
    private var reachedEnd = false

    // 前几轮一共加了几次、看了几秒；其中多少已经写进记录
    private var earlierCount = 0
    private var earlierSeconds = 0.0
    private var savedCount = 0
    private var savedSeconds = 0.0

    private struct Moment {
        var position: Double
        var time: Double
    }

    private var lastTick: Moment?
    private var lastDrag: Moment?

    /// 手指动一下、隔这么久再动，中间最多算这么多秒（按着不动的不算）
    private static let longestDragGap = 0.5

    init(tally: WatchTally, duration: Double, rule: WatchRule = .standard) {
        self.rule = rule
        self.duration = duration.isFinite ? max(duration, 0) : 0
        countBefore = tally.count
        markBefore = tally.mark
    }

    // MARK: - 播放界面告诉它发生了什么

    /// 播放中每次更新时间。`rate` 是播放速度，0 是没在放。
    /// 只认正常往前放的：双击、小窗上的快进跳过去的，倒回去的，都不算看了。
    mutating func tick(position: Double, time: Double, rate: Double) {
        let last = lastTick
        lastTick = rate > 0 ? Moment(position: position, time: time) : nil
        guard rate > 0, let last else { return }
        let moved = position - last.position
        guard moved > 0, moved <= (time - last.time) * rate * 1.5 + 0.1 else { return }
        played(from: last.position, to: position)
    }

    /// 手指开始拖（左右滑或拖进度条）。
    mutating func dragBegan(position: Double, time: Double) {
        lastTick = nil
        lastDrag = Moment(position: position, time: time)
    }

    /// 手指拖到了 `position`。画面跟着动的时间才算：按着不动、拖到头还在拖的都不算。
    mutating func dragged(to position: Double, time: Double) {
        lastTick = nil
        let last = lastDrag
        lastDrag = Moment(position: position, time: time)
        guard let last, position != last.position else { return }
        drag += min(max(time - last.time, 0), Self.longestDragGap)
    }

    /// 播放器报告放到片尾了。
    mutating func playedToEnd() {
        reachedEnd = true
    }

    private mutating func played(from start: Double, to end: Double) {
        if isFinished, start <= min(10, duration / 4) {
            startOver()
        }
        let split = min(max(markBefore, start), end)
        back += split - start
        fresh += end - split
        top = max(top, end)
    }

    /// 整部放完又从头放：上一轮结算，开始新的一轮。
    private mutating func startOver() {
        let mark = markAfter
        if isWorthSaving { earlierSeconds += watched }
        if counts {
            earlierCount += 1
            countBefore += 1
        }
        markBefore = mark
        back = 0
        fresh = 0
        drag = 0
        top = 0
        reachedEnd = false
    }

    // MARK: - 结果

    /// 值不值得存。不到 10 秒就关的当误点，次数、进度、上次播放都不动。
    /// 放到片尾的不算误点：不然停在最后几秒的视频，每次打开都从那儿接着放、几秒就放完，永远回不到开头。
    var isWorthSaving: Bool {
        watched >= rule.ignoredBelow(duration: duration) || isFinished
    }

    /// 写进记录。只补「上次存了以后又多出来的」：小窗播放时，用户可能正在详细信息里自己改次数，不能盖掉。
    mutating func apply(to tally: inout WatchTally) {
        let count = earlierCount + (counts ? 1 : 0)
        let seconds = earlierSeconds + (isWorthSaving ? watched : 0)
        tally.count = min(max(tally.count + count - savedCount, 0), WatchTally.maxCount)
        tally.seconds = max(tally.seconds + seconds - savedSeconds, 0)
        tally.mark = markAfter
        savedCount = count
        savedSeconds = seconds
    }

    /// 这一轮看了几秒
    var watched: Double { back + fresh + drag }

    private var playedToLastSecond: Bool {
        top > 0 && top >= duration - PlaybackProgress.endMargin
    }

    private var isFinished: Bool { reachedEnd || playedToLastSecond }

    /// 这一轮该不该加 1
    private var counts: Bool {
        guard watched >= rule.needed(duration: duration) - 0.000_001 else { return false }
        return countBefore == 0 || isRewatch
    }

    /// 是重看，不是接着往后看：放的大半是以前看到过的；或者从头一路看下来，光重看的部分就有整部的四分之一
    /// （上次看了三分之一没看完，过很久从头看到完，也算又看了一次）。
    private var isRewatch: Bool {
        back >= fresh || (isStraightThrough && duration > 0 && back >= duration / 4)
    }

    /// 是从头一路看下来的，不是挑着看：放过的时间盖得住从开头到最远处的八成，而且主要是在放、不是在拖。
    private var isStraightThrough: Bool {
        let played = back + fresh
        return top > 0 && played >= drag && played >= top * 0.8
    }

    /// 这一轮以后，「看到过哪里」是哪里
    private var markAfter: Double {
        let counts = counts
        // 没看够、以前也没看过：不留痕迹，下次还当第一次
        guard counts || countBefore > 0 else { return markBefore }
        if playedToLastSecond { return duration }
        // 第一次看，或者从头重看了一段：下次从这儿往后算接着看
        if counts, countBefore == 0 || isStraightThrough { return top }
        // 挑着看的不往回退：后面那些以前看过的，下次再挑来看还是重看
        return max(markBefore, top)
    }
}

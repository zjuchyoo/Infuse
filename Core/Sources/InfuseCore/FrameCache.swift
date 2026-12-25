import Foundation

// 左右滑、拖进度条用的「提前备好的画面」。1.2.1 起只备往回的二十多秒；1.4 起当前位置前后各 60 秒都备。
//
// 为什么要它：AVPlayer 每次精确跳转都要从前一个关键帧解起，下载的片子 10 秒才一个关键帧，每秒只能换几张到十几张画面。
// 做法：在后台把当前位置前后各 60 秒解出来，缩小、压缩后存在内存里（播放时画出来的也顺手存）；
// 手指动的时候只负责换图，不让播放器跳；手停下或松手时再让播放器精确跳过去，跳好后换回原画。
//
// 这里只有纯逻辑（哪些时间有画面、下一段先备哪里、歇多久）；整部片子那套疏的在 ScrubOverview，
// 总的安排（先备哪一样、用多大力气、内存满了扔哪些）在 ScrubPlanner。
// 画面本身在 App 的 ScrubFrameCache，解码、压缩在 ScrubFiller / ScrubPicture。

/// 备好的画面的目录：每张画面的时间、编号、占多少内存，按时间排好。
struct ScrubFrameIndex {
    struct Entry: Equatable {
        let time: Double
        let id: Int
        let bytes: Int
    }

    /// 相邻两张画面之间最少隔多久（秒）：每秒最多 30 张。常见的 24、25、30 帧的片子等于每一帧都有，60 帧的隔一帧存一张。
    static let defaultSpacing = 1.0 / 30
    /// 比这短的空档不算没备好（秒）。
    static let minimumGap = 0.05

    private(set) var entries: [Entry] = []
    /// 一共占多少内存（字节）。
    private(set) var byteCount = 0

    var spacing = ScrubFrameIndex.defaultSpacing
    /// 视频一帧的时长（秒）。帧率很低的视频，两张画面本来就隔得远，不能当成没备好。
    var frameDuration = 1.0 / 30

    /// 手指下的位置离最近的一张画面超过这么远（秒），就当作这里没备好。
    var maxGap: Double { max(0.25, frameDuration * 2.5, spacing * 1.5) }

    var count: Int { entries.count }
    var isEmpty: Bool { entries.isEmpty }

    /// 第一个时间 ≥ `time` 的位置。
    private func lowerBound(_ time: Double) -> Int {
        var low = 0
        var high = entries.count
        while low < high {
            let mid = (low + high) / 2
            if entries[mid].time < time {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low
    }

    /// 帧率高的片子（50、60 帧）隔几帧存一张。
    private var stride: Int {
        guard frameDuration > 0 else { return 1 }
        return max(1, Int((spacing / frameDuration).rounded()))
    }

    /// 这个时间的画面值不值得存：离已有的画面太近（不到间隔的 3/4）就不存。
    ///
    /// 50、60 帧的片子按「第几帧」挑（60 帧的只要双数帧）：有 B 帧的片子解码顺序是跳着来的，先到先得会挑得忽密忽疏，
    /// 慢慢滑时一顿一顿的。附近（0.2 秒内）一张都没有时不管单双，免得帧率忽高忽低的片子留下空档。
    func wants(_ time: Double) -> Bool {
        guard time.isFinite, time >= 0 else { return false }
        let index = lowerBound(time)
        var distance = Double.infinity
        if index < entries.count { distance = entries[index].time - time }
        if index > 0 { distance = min(distance, time - entries[index - 1].time) }
        if distance < spacing * 0.75 { return false }
        let stride = self.stride
        if stride > 1, distance < 0.2, Int((time / frameDuration).rounded()) % stride != 0 { return false }
        return true
    }

    /// 存进目录；离已有画面太近时不存，返回 false（App 就把这张画面扔掉）。
    @discardableResult
    mutating func insert(time: Double, id: Int, bytes: Int = 0) -> Bool {
        guard wants(time) else { return false }
        entries.insert(Entry(time: time, id: id, bytes: bytes), at: lowerBound(time))
        byteCount += bytes
        return true
    }

    /// 离 `time` 最近、而且不超过 `maxGap` 的画面。
    func nearest(to time: Double) -> Entry? {
        guard !entries.isEmpty, time.isFinite else { return nil }
        let index = lowerBound(time)
        var best: Entry?
        for candidate in [index - 1, index] where candidate >= 0 && candidate < entries.count {
            let entry = entries[candidate]
            if best == nil || abs(entry.time - time) < abs(best!.time - time) {
                best = entry
            }
        }
        guard let best, abs(best.time - time) <= maxGap else { return nil }
        return best
    }

    /// 离 `time` 最近的一张（不管多远），和它所在的那个空当：前一张到后一张隔多久。
    /// 只有一边有画面时，另一边算到片头、片尾（`duration`）：再往那边就没有备好的了。
    func around(_ time: Double, duration: Double) -> (entry: Entry, gap: ClosedRange<Double>)? {
        guard time.isFinite else { return nil }
        let index = lowerBound(time)
        let after = index < entries.count ? entries[index] : nil
        let before = index > 0 ? entries[index - 1] : nil
        switch (before, after) {
        case let (before?, after?):
            return (time - before.time <= after.time - time ? before : after, before.time...after.time)
        case let (before?, nil):
            return (before, before.time...max(duration, before.time))
        case let (nil, after?):
            return (after, min(0, after.time)...after.time)
        case (nil, nil):
            return nil
        }
    }

    /// 手指停在 `time` 时该显示哪一张：和播放器停下来的是同一帧（开始时间不晚于 `time` 的最后一张），
    /// 这样松手换回原画时不会来回跳一帧。那一帧没备到就用最近的一张。
    func picture(at time: Double) -> Entry? {
        guard time.isFinite else { return nil }
        let index = lowerBound(time + 0.001)
        if index > 0, isFrame(entries[index - 1], at: time) {
            return entries[index - 1]
        }
        return nearest(to: time)
    }

    /// `entry` 就是播放器停在 `time` 时的那一帧（隔几帧存一张的，是紧挨着的那张）。
    func isFrame(_ entry: Entry, at time: Double) -> Bool {
        (-0.0011...max(frameDuration, spacing) * 1.5).contains(time - entry.time)
    }

    /// 播放到 `time` 时屏幕上的那一帧已经存着了：播放时不用再从播放器抄一份。
    func holds(_ time: Double) -> Bool {
        let index = lowerBound(time + 0.001)
        return index > 0 && time - entries[index - 1].time < max(frameDuration, spacing) - 0.002
    }

    /// `range` 里没备好的几段（从早到晚）。每张画面管它前后各 `half` 秒，不说就是半个 `maxGap`。
    func uncovered(in range: ClosedRange<Double>, half: Double? = nil) -> [ClosedRange<Double>] {
        let half = half ?? maxGap / 2
        var gaps: [ClosedRange<Double>] = []
        var cursor = range.lowerBound
        var index = lowerBound(range.lowerBound - half)
        while index < entries.count, entries[index].time - half <= range.upperBound {
            let time = entries[index].time
            if time - half > cursor {
                gaps.append(cursor...(time - half))
            }
            cursor = max(cursor, time + half)
            index += 1
        }
        if cursor < range.upperBound {
            gaps.append(cursor...range.upperBound)
        }
        return gaps.filter { $0.upperBound - $0.lowerBound >= Self.minimumGap }
    }

    /// `range` 里已有画面的时间。
    func times(in range: ClosedRange<Double>) -> [Double] {
        var result: [Double] = []
        var index = lowerBound(range.lowerBound)
        while index < entries.count, entries[index].time <= range.upperBound {
            result.append(entries[index].time)
            index += 1
        }
        return result
    }

    /// 从 `time` 往一个方向，连着备好了多少秒（隔了 `gap` 秒以上算断开，不说就是 `maxGap`）。最多数到 `limit` 秒，够用就不往下数。
    func ready(from time: Double, forward: Bool, limit: Double, gap: Double? = nil) -> Double {
        let gap = gap ?? maxGap
        guard let start = nearest(to: time) else { return 0 }
        var index = lowerBound(start.time)
        var reached = start.time
        while abs(reached - time) < limit {
            let next = forward ? index + 1 : index - 1
            guard next >= 0, next < entries.count, abs(entries[next].time - reached) <= gap else { break }
            index = next
            reached = entries[next].time
        }
        return min(max(forward ? reached - time : time - reached, 0), limit)
    }

    /// 超过 `limit` 字节时，扔掉离 `anchor`（手指 / 播放位置）最远的，返回扔掉的编号。前后一视同仁。
    mutating func evict(toBytes limit: Int, around anchor: Double) -> [Int] {
        // 按时间排好的，最远的一定在两头：每次比一比头和尾，扔远的那个
        var low = 0
        var high = entries.count
        var removed: [Int] = []
        while byteCount > max(limit, 0), low < high {
            let first = entries[low]
            let last = entries[high - 1]
            if abs(first.time - anchor) >= abs(last.time - anchor) {
                removed.append(first.id)
                byteCount -= first.bytes
                low += 1
            } else {
                removed.append(last.id)
                byteCount -= last.bytes
                high -= 1
            }
        }
        if !removed.isEmpty {
            entries = Array(entries[low..<high])
        }
        return removed
    }

    /// 拿掉一张（存着的画面坏了、解不开）。
    mutating func remove(id: Int) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        byteCount -= entries[index].bytes
        entries.remove(at: index)
    }

    /// 全部清空，返回所有编号。
    mutating func removeAll() -> [Int] {
        let ids = entries.map(\.id)
        entries.removeAll()
        byteCount = 0
        return ids
    }
}

/// 手指（或播放）正往哪边走。
enum ScrubHeading: Equatable {
    case none
    case forward
    case backward
}

/// 后台备画面的快慢。
enum ScrubFillPace: Equatable {
    /// 先让开（解码器让给播放器，或者没必要备）
    case paused
    /// 手指在动、省电的时候：歇着来，不和换图抢。`hurry`：手指前面快没有了，赶一赶
    case gentle(hurry: Bool)
    /// 边播边备：先给播放器留足。`hurry`：刚到新地方，前后还没备够，赶一赶（1.5）。
    /// 播放位置一直往前走，备得比播得还慢就是白费（见 ScrubKeepUp）
    case alongside(hurry: Bool)
    /// 暂停、手指停着：全速
    case full

    /// 解一小会儿、歇一小会儿（见 ScrubFillRhythm）。
    var takesRests: Bool {
        switch self {
        case .gentle, .alongside: return true
        case .paused, .full: return false
        }
    }

    var hurries: Bool {
        switch self {
        case let .gentle(hurry), let .alongside(hurry): return hurry
        case .paused, .full: return false
        }
    }

    /// 手上最多同时放几张正在解的原片：别人也要用解码器时，它最多就等这几张。nil：不限（看画面大小定）。
    var atHand: Int? {
        switch self {
        // 手指在动：每次屏幕刷新都要解开一张小图，不能让它排长队
        case .gentle: return 2
        // 播放器自己手上总有好几张解好的，多等几毫秒没关系
        case let .alongside(hurry): return hurry ? 3 : 2
        case .paused, .full: return nil
        }
    }
}

/// 拖动时换图：备好的画面是压缩着的，要先解开才能显示（在后台解，一张几毫秒）。
enum ScrubLookAhead {
    /// 除了手指下这一张，再往前多解几张：手指走到时已经解好，马上能换。
    static let count = 5

    /// 按先后列出要解开哪些时间的画面。
    /// - `velocity`：手指每秒走多少秒视频（往回是负的）；`spacing`：相邻两张备好的画面隔多久；
    /// - `refresh`：屏幕多久刷新一次。手指走得快，一次刷新就跨过好几张，中间的不会显示，不用解。
    static func times(target: Double, velocity: Double, spacing: Double, refresh: Double = 1.0 / 120) -> [Double] {
        guard target.isFinite, spacing > 0 else { return [] }
        var result = [target]
        if velocity == 0 {
            // 刚按下，还不知道往哪边走：两边都解几张
            for n in 1...Self.count {
                result.append(target + Double(n) * spacing)
                result.append(target - Double(n) * spacing)
            }
        } else {
            let step = max(abs(velocity) * refresh, spacing) * (velocity < 0 ? -1 : 1)
            for n in 1...Self.count {
                result.append(target + Double(n) * step)
            }
        }
        return result.filter { $0 >= 0 }
    }

    /// 解开了的几张里换哪一张：要比屏幕上现在的更靠近手指才换，免得画面来回跳。没有更好的返回 nil。
    static func better(among opened: [Double], target: Double, shown: Double?) -> Double? {
        guard let best = opened.min(by: { abs($0 - target) < abs($1 - target) }) else { return nil }
        guard let shown else { return best }
        return abs(best - target) < abs(shown - target) - 0.0005 ? best : nil
    }
}

/// 别人也在用解码器时（播放器在放、手指在换图），后台的节奏：解一小会儿，歇一小会儿（1.5）。
///
/// 1.4 是解 4 张、等手上的全都做完、再歇，最多用一半的时间：手机上到了新地方，前后各备好 30 秒要 15～30 秒。
/// 现在一口气解到 50 毫秒再歇，手上的不用等；赶的时候最多用八成半的时间，两三秒就备好了。
/// 播放器自己要用的先留足，而且留出六成的余地：手机解 1080p 一张两三毫秒，播放器只占一成；
/// 4K 60 帧、慢的机器，播放器占得多，后台自动就慢下来。
struct ScrubFillRhythm {
    /// 一口气解这么久再歇（秒）。
    static let stretch = 0.05
    /// 也别解一两张就歇：量不准。
    static let fewest = 4
    /// 最多歇这么久（秒）：好随时换快慢。
    static let longestRest = 0.5

    let frameDuration: Double
    private var pictures = 0
    private var busy = 0.0
    /// 最近一阵的（老的慢慢淡掉）：编码器攒几张才交一次，只看一小会儿量不准
    private var recentPictures = 0.0
    private var recentBusy = 0.0

    init(frameDuration: Double) {
        self.frameDuration = frameDuration
    }

    /// 最近解一张（连缩小、压缩）平均要多久（秒）；还没量过是 nil。
    var cost: Double? { recentPictures > 0 ? recentBusy / recentPictures : nil }

    /// 又往下走了一张，花了 `seconds`。该歇了就返回：歇多久、这一口气走了几张、花了多久；还不用歇返回 nil。
    mutating func worked(seconds: Double, hurry: Bool) -> (rest: Double, pictures: Int, busy: Double)? {
        pictures += 1
        busy += max(seconds, 0)
        guard pictures >= Self.fewest, busy >= Self.stretch else { return nil }
        recentPictures = recentPictures * 0.7 + Double(pictures)
        recentBusy = recentBusy * 0.7 + busy
        let result = (
            rest: Self.rest(afterBusy: busy, cost: recentBusy / recentPictures, frameDuration: frameDuration, hurry: hurry),
            pictures: pictures,
            busy: busy
        )
        pictures = 0
        busy = 0
        return result
    }

    /// 忙了 `busy` 秒、平均一张要 `cost` 秒：接下来歇多久（秒）。
    static func rest(afterBusy busy: Double, cost: Double, frameDuration: Double, hurry: Bool) -> Double {
        guard busy > 0, cost > 0, frameDuration > 0 else { return 0 }
        // 播放器自己每秒也要解一秒的画面
        let player = cost / frameDuration
        let share = hurry ? min(max(1 - player * 1.6, 0.15), 0.85) : min(max(0.6 - player, 0.15), 0.5)
        return min(busy * (1 / share - 1), longestRest)
    }
}

/// 边播边备，后台跟不跟得上。
///
/// 播放位置一直往前走。备一秒的画面（连歇着的时间）要是比播一秒还久，后台就永远追不上，备出来的都是已经播过去的，
/// 费电，还和播放、抄画面抢处理器：不如先停下，只靠播放时顺手抄（1.3.7 的做法）。
/// 真机一张几毫秒，碰不到；碰到的是特别费力的片子、很慢的机器。
struct ScrubKeepUp {
    /// 攒够这么久才算一次账（秒），免得碰巧那一刻手机忙就下结论。
    static let window = 2.5

    /// 第 `times` 次跟不上以后，隔多久再试（秒）。头一次可能只是碰巧手机忙，很快再试；一直跟不上就越隔越久。
    static func retryAfter(times: Int) -> Double {
        min(10 * pow(2, Double(max(times, 1) - 1)), 60)
    }

    let frameDuration: Double
    private var film = 0.0
    private var spent = 0.0

    init(frameDuration: Double) {
        self.frameDuration = frameDuration
    }

    /// 又往下走了 `pictures` 张，连歇着的一共花了 `seconds` 秒。返回 false：跟不上，播放时先别备了。
    mutating func keepsUp(pictures: Int, seconds: Double) -> Bool {
        guard frameDuration > 0 else { return true }
        film += Double(pictures) * frameDuration
        spent += max(seconds, 0)
        guard spent >= Self.window else { return true }
        let isAhead = film > spent * 1.1
        film = 0
        spent = 0
        return isAhead
    }
}

/// 压缩一张小图实际要等多久，决定还压不压。
///
/// 手机有专门的编码芯片，一张几毫秒。全靠处理器硬算的机器（云端的模拟器）要几十毫秒，播放时更久，
/// 备得越来越慢，还不如像 1.3.7 那样存没压缩的小图。
/// 要一直量着，不能只在开头试几张：开头那一刻可能正好清闲，以为够快，后面就一直拖着（模拟器上量到过）。
struct ScrubPackingSpeed {
    /// 一张超过这么久就不划算（秒）。每收一次另外再给这么久：播放时一张一张地抄，
    /// 每张都要等编码器从头走到尾，手机上也会比成批压的慢一些，不能算它不行。
    static let slowest = 0.02
    /// 连着几次算账都慢才改，免得碰巧那一刻手机忙。
    static let patience = 3

    /// 最近一次算账，一张平均多久（秒）；还没算过是 nil。
    private(set) var average: Double?
    private var pictures = 0
    private var collections = 0
    private var seconds = 0.0
    private var slowTimes = 0

    /// 又收了一次：压好 `count` 张，一共等了 `time` 秒。返回 false：太慢了，改存没压缩的。
    mutating func isWorthwhile(count: Int, time: Double) -> Bool {
        pictures += max(count, 0)
        collections += 1
        seconds += max(time, 0)
        // 攒够 8 张算一次账；特别慢的不用等那么多，半秒就算
        if pictures >= 8 || (pictures > 0 && seconds >= 0.5) {
            average = seconds / Double(pictures)
            slowTimes = seconds > Self.slowest * Double(pictures + collections) ? slowTimes + 1 : 0
            pictures = 0
            collections = 0
            seconds = 0
        }
        return slowTimes < Self.patience
    }
}

/// 「解过了、但没有画面」的地方：互不重叠、从早到晚排好的一段段。不再反复去备。
///
/// 帧间隔忽长忽短的视频（录屏常常停住、不出新帧）放久了会攒下几千段，而手指每动一下都要查一遍：
/// 一段一段地减，放了一刻钟的录屏每动一下主线程要忙 11 毫秒。排好了，查的时候就只看用得着的那一截。
struct ScrubSpans: Equatable, ExpressibleByArrayLiteral {
    private(set) var ranges: [ClosedRange<Double>] = []

    init(_ ranges: [ClosedRange<Double>] = []) {
        add(ranges)
    }

    init(arrayLiteral elements: ClosedRange<Double>...) {
        self.init(elements)
    }

    /// 第一段结尾不早于 `time` 的。
    private func first(endingNotBefore time: Double) -> Int {
        var low = 0
        var high = ranges.count
        while low < high {
            let mid = (low + high) / 2
            if ranges[mid].upperBound < time { low = mid + 1 } else { high = mid }
        }
        return low
    }

    /// 加上几段，挨着的、重叠的并成一段。
    mutating func add(_ more: [ClosedRange<Double>]) {
        guard let low = more.map(\.lowerBound).min(), let high = more.map(\.upperBound).max() else { return }
        let from = first(endingNotBefore: low)
        var to = from
        while to < ranges.count, ranges[to].lowerBound <= high { to += 1 }
        var merged: [ClosedRange<Double>] = []
        for range in (ranges[from..<to] + more).sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = merged.last, range.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound...max(last.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }
        ranges.replaceSubrange(from..<to, with: merged)
    }

    mutating func removeAll() {
        ranges.removeAll()
    }

    /// `gaps`（从早到晚、互不重叠）去掉这些地方以后，还剩哪几段。
    func removed(from gaps: [ClosedRange<Double>]) -> [ClosedRange<Double>] {
        guard let start = gaps.first?.lowerBound, !ranges.isEmpty else { return gaps }
        var rest: [ClosedRange<Double>] = []
        rest.reserveCapacity(gaps.count)
        var here = first(endingNotBefore: start)
        for gap in gaps {
            while here < ranges.count, ranges[here].upperBound < gap.lowerBound { here += 1 }
            var cursor = gap.lowerBound
            // 一段可能盖住好几个空档，所以 here 留在原处
            var n = here
            while n < ranges.count, ranges[n].lowerBound <= gap.upperBound {
                if ranges[n].lowerBound > cursor { rest.append(cursor...ranges[n].lowerBound) }
                cursor = max(cursor, ranges[n].upperBound)
                n += 1
            }
            if cursor < gap.upperBound { rest.append(cursor...gap.upperBound) }
        }
        return rest
    }
}

/// 后台下一段该备哪里、什么时候备。
enum ScrubPrefetch {
    /// 当前位置前后各备多长（秒）：左右滑从屏幕一边划到另一边正好是 60 秒。
    static let fullReach = 60.0

    /// 内存不够备满 60 秒时，前后各能备多长（秒）。留一成余地，免得刚备好就因为超了一点又扔掉。
    static func reach(budget: Int, bytesPerPicture: Int, picturesPerSecond: Double) -> Double {
        guard bytesPerPicture > 0, picturesPerSecond > 0 else { return fullReach }
        let seconds = Double(max(budget, 0)) * 0.9 / Double(bytesPerPicture) / picturesPerSecond
        return min(fullReach, seconds / 2)
    }

    /// 一段最长备多少秒视频：按关键帧间隔，限制在 4～10 秒。
    /// 解码总是从这段开头之前的关键帧解起、解到下一个关键帧之前（见 ScrubFiller），路上解出来的都留下，不白解。
    static func chunkLength(keyFrameInterval: Double) -> Double {
        guard keyFrameInterval.isFinite, keyFrameInterval > 0 else { return 5 }
        return min(max(keyFrameInterval, 4), 10)
    }

    /// 这一次开口要备多少秒。
    ///
    /// 关键帧隔得远的片子，只要一小截，解码也会一直走到下一个关键帧，得到的就是整整一段。要是一开口就要一整段，
    /// 手指又不在关键帧上，就会跨到第二段：停在 33.6 秒、10 秒一个关键帧，要 33.6～43.6，得先解完 30～50 秒才轮到 30 秒以前的，
    /// 头几秒里往回滑没有画面（和 1.3.7 同机对比时量到的：它只备往回的，这时反而比 1.4 顺）。
    /// 所以暂停时一次只要一小截，前后两边轮着来。关键帧密的片子还是一次要 4 秒：段数太多，每段开头的准备就不划算。
    ///
    /// 播放中不这样：位置一直往前走，前面先备够一整段更要紧。
    /// `reachesKeyFrames`：解码会不会自己走到下一个关键帧（退路用的系统解码不会，要多少给多少）。
    static func pieceLength(keyFrameInterval: Double, isPlaying: Bool, reachesKeyFrames: Bool = true) -> Double {
        let chunk = chunkLength(keyFrameInterval: keyFrameInterval)
        return isPlaying || !reachesKeyFrames || chunk <= 4 ? chunk : 1
    }

    /// 要让 `anchor`（手指 / 播放位置）前后各 `reach` 秒都备好，下一段备哪里；都有了返回 nil。
    /// 先备离 `anchor` 近的，一样近时先备后面的；手指正往一个方向走时，另一个方向按 `against` 倍距离算，往后排。
    /// - `patience`：离边上不到这么多秒的空档先不管。播放中位置一直往前走，边上每时每刻都露出一点新的，
    ///   等攒够一段再备；不然每次都要从很远的关键帧解起，只为了备一点点。
    /// - `half`：每张画面管前后各多少秒（见 `uncovered`）；头一遍隔一截备一张时放宽；
    /// - `skipping`：备过但还是没出画面的地方（坏的片段、片头之前），不再反复备。
    static func nextRange(
        index: ScrubFrameIndex,
        anchor: Double,
        reach: Double,
        chunk: Double,
        duration: Double,
        heading: ScrubHeading = .none,
        against: Double = 2,
        patience: Double = 0,
        half: Double? = nil,
        skipping attempted: ScrubSpans = []
    ) -> ClosedRange<Double>? {
        guard anchor.isFinite, reach > 0, chunk > 0 else { return nil }
        let position = duration > 0 ? min(max(anchor, 0), duration) : max(anchor, 0)
        let low = max(0, position - reach)
        let high = duration > 0 ? min(duration, position + reach) : position + reach
        guard high > low else { return nil }
        let gaps = attempted.removed(from: index.uncovered(in: low...high, half: half))
            .filter { $0.upperBound - $0.lowerBound >= ScrubFrameIndex.minimumGap }

        var best: (cost: Double, range: ClosedRange<Double>)?
        func consider(_ range: ClosedRange<Double>, distance: Double, opposite: ScrubHeading) {
            guard distance <= max(reach - patience, 0) else { return }
            let cost = distance * (heading == opposite ? against : 1)
            if best == nil || cost < best!.cost {
                best = (cost, range)
            }
        }
        for gap in gaps {
            // 往后的：从空档开头（或手指下）备起。手指下这一段从前面最近的关键帧解起，前面那一截顺路就有了
            if gap.upperBound - position >= ScrubFrameIndex.minimumGap {
                let start = max(gap.lowerBound, position)
                consider(start...min(start + chunk, gap.upperBound), distance: start - position, opposite: .backward)
            }
            // 往回的：从空档离手指近的那头备起
            if position - gap.lowerBound >= ScrubFrameIndex.minimumGap {
                let end = min(gap.upperBound, position)
                consider(max(end - chunk, gap.lowerBound)...end, distance: position - end, opposite: .forward)
            }
        }
        return best?.range
    }

    /// `position` 离这一段有多远（秒），在里面是 0。
    static func distance(from position: Double, to range: ClosedRange<Double>) -> Double {
        max(0, range.lowerBound - position, position - range.upperBound)
    }

    /// 正在备 `current` 时，要不要放下它、先去备 `nearest`（现在离手指最近的空档）。
    /// `current` 要给实际在解的那一整截（从关键帧到下一个关键帧），不是开口要的那一小截：手指还在里面时，等它解过来最快。
    /// 一下跳到别处以后，手指旁边的更要紧，不能等原来那一段备完。差不到 `slack` 秒就不换：半路停下，从关键帧解过来的那一截就白解了。
    static func shouldSwitch(
        from current: ClosedRange<Double>, to nearest: ClosedRange<Double>, anchor: Double, slack: Double = 3
    ) -> Bool {
        distance(from: anchor, to: nearest) + slack < distance(from: anchor, to: current)
    }

    /// 只是播放着往前走、刚走过正在备的这一段：不到一个关键帧间隔就接着解。
    /// 换一段也要从前一个关键帧重新解起，解的还是同一截，只会更慢。
    static func slackWhilePlaying(keyFrameInterval: Double) -> Double {
        max(keyFrameInterval, 3)
    }
}

/// 每张小图压到多大（1.5）：编码芯片给的常常比要的大，量着实际的大小，回头少要一点。
///
/// 1.4 在 iPhone 上要 48 KB、实际给 80 KB 上下，259 MB 只够前后各 50 秒。每张都是关键帧，
/// 编码器自己那套「平均每秒多少」不准；画面复杂的地方更大，简单的地方更小，所以一直量着调。
struct ScrubPictureDiet {
    /// 量够这么多张调一次。
    static let window = 16
    /// 差不到一成不调，免得一直晃。
    static let tolerance = 0.08
    static let range = 0.2...1.1

    /// 原定一张多大（字节）。
    let wanted: Int
    /// 跟编码器要原定的多少倍。
    private(set) var factor = 1.0
    private var pictures = 0
    private var bytes = 0

    init(wanted: Int) {
        self.wanted = wanted
    }

    /// 又压好一张，实际 `size` 字节。返回 true：`factor` 变了，要告诉编码器。
    mutating func packed(size: Int) -> Bool {
        pictures += 1
        bytes += max(size, 0)
        guard pictures >= Self.window, bytes > 0, wanted > 0 else { return false }
        let ratio = Double(wanted) * Double(pictures) / Double(bytes)
        pictures = 0
        bytes = 0
        guard abs(ratio - 1) > Self.tolerance else { return false }
        // 一次只走七成：要一半不一定就给一半，走过头会来回晃
        let next = min(max(factor * pow(ratio, 0.7), Self.range.lowerBound), Self.range.upperBound)
        guard abs(next - factor) > 0.01 else { return false }
        factor = next
        return true
    }
}

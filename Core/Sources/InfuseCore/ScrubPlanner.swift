import Foundation

// 后台备画面的总安排（1.5 从 App 的 ScrubFrameCache 里搬出来，好在电脑上自动测，左右滑的模拟也直接用它）。
//
// 两套画面：
// - 当前位置前后各 60 秒，每一帧都有（ScrubFrameIndex）：左右滑用；
// - 整部片子疏疏的一套（ScrubOverview）：拖进度条用，左右滑滑出备好的范围时也先拿它顶上。
// 这里决定先备哪一样、用多大力气、手指走了要不要换地方、内存满了扔哪些。不碰画面本身，也不碰解码器。
//
// 到了新地方，先后是：手指旁边几秒的每一帧 → 前后 60 秒的关键帧 → 前后 60 秒隔一小截先备一张（滑得快时看不出
// 和每一帧都有的差别，但备得快得多），和整部片子别的关键帧轮着来 → 前后 60 秒的每一帧 → 整部片子的关键帧之间。
// 手指滑得比后台备得还快时，不跟在它后面追，到它前面赶得上的地方去等它（chase）。

/// 后台一次备什么。
enum ScrubErrand: Equatable {
    /// 当前位置旁边的一段。`coarse`：头一遍，隔一小截备一张（`ScrubPlanner.coarseSpacing`）；否则每一帧都要。
    case nearby(ClosedRange<Double>, coarse: Bool)
    /// 整部片子：这几个关键帧，一张一张单独解。
    case keyFrames([Double])
    /// 整部片子：这一段关键帧之间补密。
    case between(ClosedRange<Double>)
}

/// 播放器正在跳吗。
enum ScrubSeekKind: Equatable {
    case none
    /// 跳到最近的关键帧：很轻，只解一张。
    case keyFrame
    /// 精确跳到那一帧：要从前一个关键帧解过来，用户在等它出画面。
    case exact
}

/// 一趟备完了，结果怎样。
enum ScrubErrandEnding: Equatable {
    /// 解完了。`tried`：实际解过的一整截（从关键帧到下一个关键帧，比要的那一小截长），里面还空着的就是解不出画面。
    case done(tried: ClosedRange<Double>)
    /// 半路被叫停。
    case stopped
    /// 边播边备，备得比播得还慢，自己停下了（ScrubKeepUp）。
    case tooSlow
    /// 解不了（文件读不出来、解码器用不了）。
    case failed
}

struct ScrubPlanner {
    /// 两套画面各能用多少内存、一张原定多大（字节）。
    struct Budget: Equatable {
        var nearby: Int
        var overview: Int
        var bytesPerPicture: Int
    }

    struct Job: Equatable {
        let id: Int
        let errand: ScrubErrand
        /// 正在解的一整截：从关键帧到下一个关键帧。刚开始、还没找到关键帧时，是要的那一小截。
        var span: ClosedRange<Double>
        /// 已经解到哪了（收下的最晚一张）。
        var reached: Double?
        /// 已经收到几张。
        var delivered = 0
        /// 已经叫停，等它退出。
        var stopping = false
        /// 备的时候内存满了、扔过画面：这一段的空档不能当成「备不出来」。
        var evicted = false
    }

    /// 接下来要做的。
    enum Order: Equatable {
        case nothing
        /// 手上这一趟先放下（退出后再问一次）。
        case stop
        case start(Job)
    }

    /// 播放中、手指停着时，先赶到前后各备好这么多秒，再慢慢来。
    static let enough = 45.0
    /// 手指前面备好的不到这么多秒，手指动的时候也赶着备。
    static let comfortable = 30.0
    /// 手指旁边这么多秒以内的最要紧，别的都往后排。
    static let urgent = 5.0
    /// 手指每秒滑过这么多秒片子以上，算滑得快：前面先隔一小截备一张，赶在手指前头。
    static let fast = 8.0
    /// 头一遍隔多久备一张（秒）。相邻两张大约 0.3 秒，碰到已有的画面最多半秒出头，手指走到哪，旁边 0.25 秒以内都有。
    static let coarseSpacing = 0.33
    static let coarseHalf = 0.25
    /// 头一遍要比每一帧都备省下这么多，才值得先来一遍（没有 B 帧的片子每一帧都得解，省不了）。
    static let coarseSaving = 0.7
    /// 一下按到远处时，先隔一截备一张能早这么久换上，才这么做（秒）。
    static let worthSkipping = 0.05
    /// 后台还要这么久以内备到手指下，就等它，不让播放器跳（秒）。
    static let soon = 0.5
    /// 赶着备的时候，干活的时间占多少（其余歇着，见 ScrubFillRhythm）。
    static let duty = 0.85
    /// 离手指这么远以内（占整部片子多少）的画面，还没有更近的时先换上。
    static let vicinity = 0.05
    /// 手上这一小批关键帧，这么久以内能备完才等它（秒）；手机上一批几十毫秒，没有编解码芯片的机器要半秒。
    static let moment = 0.1
    /// 新开一段，到第一张能换上要多久（秒）：找关键帧、读、解、压、再解开。
    static let lead = 0.03
    /// 后台紧跟在手指后面、落下不到这么多秒，就算跟得上：画面一直在换，只是慢半拍，比跳到前面去等更顺。
    static let lag = 2.0
    /// 手指在进度条上每秒划过这么多秒片子以上：旁边每一帧备了也来不及用。
    static let flying = 60.0
    /// 刚跳完、刚开始放：先让播放器缓口气，过这么久再赶（秒）。
    static let breather = 0.3
    /// 播放器实际放出来的不到片子的这么多，就是在掉帧。
    static let steady = 0.85
    /// 掉过帧以后，这么久不赶（秒）。
    static let caution = 20.0
    /// 关键帧连着这么多趟一张都没解出来，剩下的就不备了。
    static let keyFrameTries = 3

    // MARK: 片子

    let duration: Double
    private(set) var budget: Budget
    /// 这个视频的关键帧间隔（秒）。
    var keyFrameInterval = ScrubSeekPolicy.defaultKeyFrameInterval
    /// 片子每走一帧实测要多久（秒，不算歇着的）：每一帧都备时；只备一部分、能跳过的都跳过时（没量过是 nil）。
    private(set) var fineCost = 0.0025
    private(set) var coarseCost: Double?
    /// 单独备一个关键帧实测要多久（秒）。
    private(set) var keyFrameCost = 0.008
    /// 上面两样量过没有。没量过时按手机估，头一次量到的直接算数，以后慢慢调
    private var hasFineCost = false
    private var hasKeyFrameCost = false
    /// 片子里没有别的画面靠它、可以跳过不解的帧占多少（B 帧，不少片子占一半）。
    var skippable = 0.0
    /// 解码会不会自己走到下一个关键帧（退路用的系统解码不会，要多少给多少）。
    var reachesKeyFrames = true
    /// 片子在网络硬盘上：整部片子那套要把文件从头读到尾，和播放抢网速，不备；前后 60 秒的照旧。要在 `setKeyFrames` 之前说。
    var onlyNearby = false

    // MARK: 画面

    private(set) var nearby = ScrubFrameIndex()
    private(set) var overview: ScrubOverview
    private var keyFrames: [Double]?
    /// 关键帧连着几趟一张都没解出来
    private var keyFrameFailures = 0
    private var nextID = 0
    /// 每一张占多少内存；两套里有同一张时只算一次。
    private var sizes: [Int: Int] = [:]
    private(set) var byteCount = 0
    /// 解过但没出画面的地方（片头之前、坏的片段），不再反复备。
    private var attempted: [ClosedRange<Double>] = []
    /// 实际发现内存放不下前后各 60 秒时，缩到这么多秒；离开那个地方就重新来过。
    private var reachCap = ScrubPrefetch.fullReach
    private var cappedAt = 0.0

    // MARK: 现在的情况

    /// 手指 / 播放位置：后台从它往两边备，内存满了先扔离它远的。
    private(set) var anchor = 0.0
    private(set) var heading = ScrubHeading.none
    /// 手指每秒走多少秒片子（往回是负的）。
    private(set) var speed = 0.0
    private(set) var source: ScrubSource?
    /// 从哪开始滑的：左右滑一次最多走 60 秒，再远的用不上。
    private var scrubStart = 0.0
    /// 拖动中手指还在动（停下 0.25 秒才算停）。
    private(set) var fingerMoving = false
    private(set) var isPlaying = false
    private(set) var isBuffering = false
    private(set) var seeking = ScrubSeekKind.none
    /// 开着省电模式，或者手机很烫。
    var savePower = false
    /// 长按 2 倍速放着：播放器自己就要多解一倍的画面，后台不赶。
    private(set) var isSpedUp = false
    private var rushAfter = 0.0
    /// 播放掉帧：连着几次了；到什么时候为止不赶。
    private var stutters = 0
    private var easyUntil = 0.0
    /// 边播边备，备得比播得还慢的次数；下次什么时候再试。
    private var fellBehind = 0
    private var retryAt = 0.0

    private(set) var job: Job?
    private(set) var jobsStarted = 0
    private var lastWasNearby = false
    /// 上次安排时在哪。
    private(set) var lastPlanned = 0.0

    init(duration: Double, budget: Budget) {
        self.duration = duration
        self.budget = budget
        overview = ScrubOverview(
            duration: duration, frameDuration: nearby.frameDuration,
            budget: budget.overview, bytesPerPicture: budget.bytesPerPicture
        )
    }

    /// 视频一帧的时长（秒）。
    var frameDuration: Double {
        get { nearby.frameDuration }
        set {
            nearby.frameDuration = newValue
            overview.frameDuration = newValue
        }
    }

    // MARK: - 存

    /// 收下一张，返回它的编号（两套都不要时是 nil），和因此扔掉的编号。
    /// `forOverview`：给整部片子备的，离当前位置远也收；两套都看看要不要。
    /// `captured`：播放时从播放器抄来的，不是手上这一趟解出来的。
    mutating func store(time: Double, bytes: Int, forOverview: Bool = false, captured: Bool = false) -> (id: Int?, dropped: [Int]) {
        if !captured {
            if let reached = job?.reached { job?.reached = max(reached, time) } else { job?.reached = time }
            job?.delivered += 1
        }
        let id = nextID
        var wanted = false
        // 给整部片子备的，离当前位置远的不往前后 60 秒那套里放：放了也是马上被扔
        if !forOverview || abs(time - anchor) <= reach {
            wanted = nearby.insert(time: time, id: id, bytes: bytes)
        }
        if overview.insert(time: time, id: id, bytes: bytes) { wanted = true }
        guard wanted else { return (nil, []) }
        nextID += 1
        sizes[id] = bytes
        byteCount += bytes
        return (id, makeRoom())
    }

    /// 前后 60 秒那套超了：扔离手指最远的。返回两套都不要了的编号。
    private mutating func makeRoom() -> [Int] {
        guard nearby.byteCount > budget.nearby else { return [] }
        let reach = self.reach
        let evicted = nearby.evict(toBytes: budget.nearby, around: anchor)
        job?.evicted = true
        // 内存放不下前后各 `reach` 秒：以后少备一点，不然备了扔、扔了备，没完没了
        if let first = nearby.entries.first, let last = nearby.entries.last {
            let held = max(abs(first.time - anchor), abs(last.time - anchor))
            if held < reach {
                reachCap = max(held * 0.9, 5)
                cappedAt = anchor
            }
        }
        return forget(evicted.filter { !overview.ids.contains($0) })
    }

    private mutating func forget(_ ids: [Int]) -> [Int] {
        for id in ids { byteCount -= sizes.removeValue(forKey: id) ?? 0 }
        return ids
    }

    /// 这一张解不开，拿掉。
    mutating func remove(id: Int) {
        nearby.remove(id: id)
        overview.remove(id: id)
        _ = forget([id])
    }

    /// 全部扔掉（切到后台、小窗、内存紧张时）。关键帧在哪记着，不用重新看目录。
    mutating func clear() {
        _ = nearby.removeAll()
        sizes.removeAll()
        byteCount = 0
        attempted.removeAll()
        reachCap = ScrubPrefetch.fullReach
        rebuildOverview(bytesPerPicture: budget.bytesPerPicture)
        lastWasNearby = false
    }

    /// 内存紧张：以后只用一半。
    mutating func halveBudget() {
        budget.nearby = max(budget.nearby / 2, 30 << 20)
        budget.overview = max(budget.overview / 2, 10 << 20)
        clear()
    }

    /// 改存没压缩的小图了（一张大十倍）：隔远一点存，和 1.3.7 一样每秒 15 张；整部片子那套也少备一些，重新来。返回要扔掉的编号。
    mutating func usePlainPictures(bytesPerPicture: Int) -> [Int] {
        guard nearby.spacing < 1.0 / 15 else { return [] }
        nearby.spacing = 1.0 / 15
        budget.bytesPerPicture = bytesPerPicture
        // 压缩失败时漏掉的那几段重新备；不用压缩了，播放时可能就跟得上了：马上再试
        attempted.removeAll()
        fellBehind = 0
        retryAt = 0
        let old = overview.ids
        rebuildOverview(bytesPerPicture: bytesPerPicture)
        let kept = Set(nearby.entries.map(\.id))
        return forget(old.filter { !kept.contains($0) })
    }

    private mutating func rebuildOverview(bytesPerPicture: Int) {
        overview = ScrubOverview(
            duration: duration, frameDuration: frameDuration, budget: budget.overview, bytesPerPicture: bytesPerPicture
        )
        if let keyFrames, !onlyNearby { overview.setKeyFrames(keyFrames) }
    }

    /// 看完目录了：整部片子的关键帧都在哪。nil：看不了，这个片子就没有整部片子那套。
    mutating func setKeyFrames(_ times: [Double]?) {
        keyFrames = times
        if let times, !onlyNearby { overview.setKeyFrames(times) }
    }

    // MARK: - 拿

    /// 手指在 `time`，该显示哪一张备好的。
    func prepared(at time: Double) -> ScrubPrepared? {
        if let entry = nearby.picture(at: time), nearby.isFrame(entry, at: time) { return .exact(entry.time) }
        // 旁边隔得不远就有一张（头一遍备的、整部片子补密过的）：用更近的那张
        let far = overview.picture(at: time)
        var dense: (time: Double, gap: Double)?
        if let near = nearby.around(time, duration: duration) { dense = (near.entry.time, near.gap.upperBound - near.gap.lowerBound) }
        if let far, dense.map({ $0.gap > ScrubCore.denseGap || abs(far.entry.time - time) < abs($0.time - time) }) ?? true {
            dense = (far.entry.time, far.gap)
        }
        if let dense, dense.gap <= ScrubCore.denseGap { return .rough(dense.time, gap: dense.gap) }
        if isComing(to: time) {
            let nearest = nearestPicture(to: time)
            return .coming(nearest?.time, gap: min(dense?.gap ?? .greatestFiniteMagnitude, far?.gap ?? .greatestFiniteMagnitude))
        }
        return far.map { .rough($0.entry.time, gap: $0.gap) }
    }

    /// 两套里离 `time` 最近的一张。远得在进度条上都看得出不是一个地方的不算：换上去像闪了一下不相干的画面。
    private func nearestPicture(to time: Double) -> ScrubFrameIndex.Entry? {
        let far = max(duration * Self.vicinity, 10)
        return [nearby.around(time, duration: duration)?.entry, overview.index.around(time, duration: duration)?.entry]
            .compactMap { $0 }.filter { abs($0.time - time) <= far }.min { abs($0.time - time) < abs($1.time - time) }
    }

    /// 后台正往手指这边备，眼看就到？那就等它：播放器解的也是这一截，它一跳后台就得让开，解完还只得到一张。
    private func isComing(to time: Double) -> Bool {
        guard seeking != .exact, !isBuffering, let job else { return false }
        if isFast {
            // 滑得快：后台在手指前面等着它
            if job.stopping { return (chase()?.wait ?? .infinity) <= Self.soon }
            switch job.errand {
            case .nearby: return wait(for: job) <= Self.soon
            case let .keyFrames(times): return Double(times.count - job.delivered) * keyFrameCost / Self.duty <= Self.moment
            case .between: return false
            }
        }
        if job.stopping {
            // 正要换到手指旁边：从前一个关键帧解起
            guard case let .nearby(range, coarse)? = nextUrgent(), ScrubPrefetch.distance(from: time, to: range) < 1 else { return false }
            return Self.lead + (time - keyFrame(before: time)) * workPerSecond(coarse: coarse) <= Self.soon
        }
        guard case let .nearby(_, coarse) = job.errand else { return false }
        let start = job.reached ?? job.span.lowerBound
        // 就在手上这一截里；往前滑的，解完这一截接着就是下一截
        let end = job.span.upperBound + (heading == .backward ? 0 : keyFrameInterval)
        return time >= start - Self.coarseHalf && time <= end && (time - start) * workPerSecond(coarse: coarse) <= Self.soon
    }

    /// 备一秒的片子要多少秒。
    private func workPerSecond(coarse: Bool) -> Double {
        (coarse ? roughCost : fineCost) / max(frameDuration, 0.001)
    }

    private func keyFrame(before time: Double) -> Double {
        guard let keyFrames else { return max(time - keyFrameInterval, 0) }
        return keyIndex(before: time).map { keyFrames[$0] } ?? 0
    }

    /// 目录里，不晚于 `time` 的最后一个关键帧是第几个。
    private func keyIndex(before time: Double) -> Int? {
        guard let keyFrames else { return nil }
        var low = 0
        var high = keyFrames.count
        while low < high {
            let mid = (low + high) / 2
            if keyFrames[mid] <= time { low = mid + 1 } else { high = mid }
        }
        return low > 0 ? low - 1 : nil
    }

    /// 手指在 `time`、每秒走 `velocity` 秒片子：先解开哪几张（手指下的最先，再是手指前面的）。
    func wishes(at time: Double, velocity: Double) -> [(id: Int, time: Double)] {
        var seen = Set<Int>()
        let spacing = max(nearby.spacing, nearby.frameDuration)
        return ScrubLookAhead.times(target: time, velocity: velocity, spacing: spacing).compactMap { time in
            guard let entry = nearby.picture(at: time) ?? nearestPicture(to: time), seen.insert(entry.id).inserted else { return nil }
            return (entry.id, entry.time)
        }
    }

    /// 从 `time` 往前、往后各连着备好了多少秒（隔半秒左右有一张就算：滑过去是顺的）。
    func ready(around time: Double) -> (behind: Double, ahead: Double) {
        let limit = ScrubPrefetch.fullReach
        let gap = max(Self.coarseHalf * 2 + 0.15, nearby.maxGap)
        return (nearby.ready(from: time, forward: false, limit: limit, gap: gap), nearby.ready(from: time, forward: true, limit: limit, gap: gap))
    }

    // MARK: - 外面告诉它的事

    mutating func playerChanged(isPlaying: Bool, isBuffering: Bool, at now: Double) {
        // 放着放着自己停下来等数据（不是刚跳完、刚开始放）：可能是后台读得太猛（网络硬盘、很慢的移动硬盘），放慢一阵
        if self.isPlaying, !isPlaying, isBuffering, seeking == .none, now - rushAfter > 1 { easyUntil = now + Self.caution }
        if isPlaying, !self.isPlaying { rushAfter = now + Self.breather }
        self.isPlaying = isPlaying
        self.isBuffering = isBuffering
    }

    /// 长按 2 倍速 / 松开。换快慢时播放器会顿一下，也先让它缓口气。
    mutating func speedChanged(isSpedUp: Bool, at now: Double) {
        self.isSpedUp = isSpedUp
        rushAfter = now + Self.breather
    }

    /// 跳到别处了、播放着往前走了。
    mutating func moved(to position: Double) {
        guard position.isFinite else { return }
        anchor = position
    }

    /// 手指按下、拖动、在动。`speed`：每秒走多少秒片子。
    mutating func fingerDown() {
        fingerMoving = true
    }

    mutating func scrubbingBegan(at position: Double, source: ScrubSource) {
        self.source = source
        heading = .none
        speed = 0
        fingerMoving = true
        moved(to: position)
        scrubStart = anchor
    }

    /// 这一次手指最远还能走多远（秒）。
    private var room: Double {
        guard source == .swipe else { return .greatestFiniteMagnitude }
        let end = scrubStart + (heading == .backward ? -1 : 1) * SwipeSeek.fullWidthSeconds
        return max(abs(end - anchor), 1)
    }

    mutating func fingerMoved(to position: Double, speed: Double) {
        if position != anchor { heading = position > anchor ? .forward : .backward }
        self.speed = speed
        fingerMoving = true
        moved(to: position)
    }

    /// 手指还按着，但这一小会儿没再动（速度掉下来了）。返回 true：先后要重新安排。
    mutating func fingerSlowed(to speed: Double) -> Bool {
        let wasFast = isFast
        self.speed = speed
        return wasFast && !isFast
    }

    /// 手指停下 0.25 秒了。
    mutating func fingerRested() {
        fingerMoving = false
        speed = 0
    }

    mutating func scrubbingEnded(at position: Double?) {
        source = nil
        heading = .none
        fingerRested()
        if let position { moved(to: position) }
    }

    mutating func seekStarted(exact: Bool) {
        seeking = exact ? .exact : .keyFrame
    }

    mutating func seekEnded(at now: Double) {
        seeking = .none
        rushAfter = now + Self.breather
    }

    /// 播放中每半秒问一次播放器：最近每秒放出来几张（`rate`）、片子本来每秒几张（`nominal`）。
    ///
    /// 最后一道保险：后台再怎么算着来，万一还是把播放拖慢了，接下来一阵就不赶，和 1.4 一样慢慢备。
    /// 刚跳完、刚开始放的头两秒，系统给的数还没准，不看。
    mutating func playbackSeen(rate: Double, nominal: Double, at now: Double) {
        guard isPlaying, !isBuffering, seeking == .none, now - rushAfter > 2 - Self.breather, rate > 0, nominal > 0 else {
            stutters = 0
            return
        }
        stutters = rate < nominal * Self.steady ? stutters + 1 : 0
        if stutters >= 2 {
            stutters = 0
            easyUntil = now + Self.caution
        }
    }

    /// 播放掉过帧、停下来等过数据，这一阵不赶着备。
    func isCautious(at now: Double) -> Bool { now < easyUntil }

    // MARK: - 用多大力气

    /// 播放时先不备，只靠顺手抄。暂停了照样全速备。
    func fallsBehind(at now: Double) -> Bool { now < retryAt }

    /// 手指在进度条上飞快地划。
    private var isFlying: Bool { source == .seekBar && fingerMoving && abs(speed) > Self.flying }

    /// 前后都连着备好 `goal` 秒了（到片头、片尾为止；片头、片尾那一秒里可能本来就没有画面）。
    private func isReady(_ goal: Double) -> Bool {
        let goal = min(goal, reach * 0.75)
        let behind = min(goal, anchor - 1)
        let ahead = duration > 0 ? min(goal, duration - anchor - 1) : goal
        return (ahead <= 0 || nearby.ready(from: anchor, forward: true, limit: ahead) >= ahead - 0.05)
            && (behind <= 0 || nearby.ready(from: anchor, forward: false, limit: behind) >= behind - 0.05)
    }

    /// 现在备 `errand` 该用多大力气。
    func pace(for errand: ScrubErrand, at now: Double) -> ScrubFillPace {
        var isNearby = false, isKeyFrames = false
        switch errand {
        case .nearby: isNearby = true
        case .keyFrames: isKeyFrames = true
        case .between: break
        }
        // 1.3.3 的教训：后台解码和播放器的精确跳转抢解码器，进度条就拖不动。这时一律让开。
        // 跳关键帧只解一张，后台趁拖进度条时赶着备整部片子的关键帧，备好了播放器就不用再跳
        if seeking == .exact || isBuffering { return .paused }
        if seeking == .keyFrame { return isKeyFrames ? .gentle(hurry: true) : .paused }
        if fingerMoving {
            // 手指动的时候播放器是停着的，用解码器的只有换图：接着备，但手上只放两张（1.4 这时基本停工，连着快滑就跑到边上了）
            let short = isNearby && nearby.ready(from: anchor, forward: heading != .backward, limit: Self.comfortable) < Self.comfortable
            return .gentle(hurry: isKeyFrames || short)
        }
        if isPlaying {
            guard !savePower, !fallsBehind(at: now) else { return .paused }
            // 刚到新地方：前后没备够就赶，够了再放慢（1.4 一直慢慢来，到新地方过十秒再滑，七到九成会卡一下）
            let hurry = now >= rushAfter && !isSpedUp && !isCautious(at: now) && (isKeyFrames || (isNearby && !isReady(Self.enough)))
            return .alongside(hurry: hurry)
        }
        return savePower ? .gentle(hurry: false) : .full
    }

    /// 手上这一趟现在该用多大力气；没有就是 nil。
    func currentPace(at now: Double) -> ScrubFillPace? {
        job.map { pace(for: $0.errand, at: now) }
    }

    // MARK: - 备哪里

    /// 前后各备多少秒。
    var reach: Double {
        let bytes = nearby.count >= 50 ? nearby.byteCount / nearby.count : budget.bytesPerPicture
        let perSecond = min(1 / nearby.spacing, 1 / max(nearby.frameDuration, 0.001))
        return min(reachCap, ScrubPrefetch.reach(budget: budget.nearby, bytesPerPicture: bytes, picturesPerSecond: perSecond))
    }

    private var chunk: Double { ScrubPrefetch.chunkLength(keyFrameInterval: keyFrameInterval) }

    /// 从关键帧解起、解到下一个关键帧，路上解出来的都留下：比 `reach` 稍远一点也留，不然过一会儿又要重解。
    var keep: ClosedRange<Double> {
        let spare = reach + keyFrameInterval + chunk
        return max(anchor - spare, 0)...(anchor + spare)
    }

    private var roughCost: Double { coarseCost ?? fineCost * (1 - min(max(skippable, 0), 0.9)) }

    /// 先隔一截备一张来一遍，值不值得。
    private var coarsePays: Bool { roughCost < fineCost * Self.coarseSaving && nearby.spacing < Self.coarseSpacing / 2 }

    /// 离手指最近、还没备好的一段；都备好了返回 nil。`coarse`：隔一小截有一张就算备好。
    private func nextNearby(coarse: Bool) -> ClosedRange<Double>? {
        let reach = self.reach
        return ScrubPrefetch.nextRange(
            index: nearby,
            anchor: anchor,
            reach: reach,
            chunk: ScrubPrefetch.pieceLength(
                keyFrameInterval: keyFrameInterval, isPlaying: isPlaying, reachesKeyFrames: reachesKeyFrames
            ),
            duration: duration,
            heading: heading,
            // 手指正在滑：先顾手指前面
            against: fingerMoving ? 4 : 2,
            // 播放中位置一直往前走：前面空出一整段再备
            patience: isPlaying ? min(chunk, reach / 2) : 0,
            half: coarse ? Self.coarseHalf : nil,
            skipping: attempted
        )
    }

    private var isFast: Bool { fingerMoving && abs(speed) > Self.fast }

    /// 手指停着、慢慢挪：旁边几秒的每一帧。都有了返回 nil。
    /// 一下按到远处、手指下什么都没有时，要是离前面的关键帧还有一大截，先隔一截备一张：几乎早一半换上。
    private func nextUrgent() -> ScrubErrand? {
        guard let range = nextNearby(coarse: false), ScrubPrefetch.distance(from: anchor, to: range) < Self.urgent else { return nil }
        if source != nil, coarsePays, let first = nextNearby(coarse: true), ScrubPrefetch.distance(from: anchor, to: first) <= 0,
           (anchor - keyFrame(before: anchor)) * (workPerSecond(coarse: false) - workPerSecond(coarse: true)) > Self.worthSkipping {
            return .nearby(first, coarse: true)
        }
        return .nearby(range, coarse: false)
    }

    /// 赶着备的时候，后台每秒走多少秒片子（隔一截备一张、歇一成半）。
    private var rush: Double { Self.duty / max(workPerSecond(coarse: coarsePays), 0.0001) }

    /// 手指滑得快：前面哪一截还没备好、现在去解又赶得上，挑手指最早看得到的。`wait`：手指多久以后看得到（秒）。
    ///
    /// 一截的画面是从开头的关键帧往后一张张出来的：
    /// - 往前滑：手指后面那个关键帧起，后台比手指快才追得上；追不上就到手指前面的关键帧去等它；
    /// - 往回滑：手指从这一截的尾巴进来，和后台在中间碰头，碰头得太晚就去备再前面的一截。
    private func chase() -> (range: ClosedRange<Double>, wait: Double)? {
        let coarse = coarsePays
        guard let keyFrames, let here = keyIndex(before: anchor) else { return nextNearby(coarse: coarse).map { ($0, 0) } }
        let film = rush
        let velocity = max(abs(speed), 0.1)
        let horizon = min(velocity * 1.5 + 5, reach, room)
        let piece = ScrubPrefetch.pieceLength(keyFrameInterval: keyFrameInterval, isPlaying: false, reachesKeyFrames: reachesKeyFrames)
        func isMissing(_ range: ClosedRange<Double>) -> Bool {
            guard range.upperBound - range.lowerBound > Self.coarseHalf else { return false }
            var gaps = nearby.uncovered(in: range, half: coarse ? Self.coarseHalf : nil)
            for skip in attempted where !gaps.isEmpty { gaps = gaps.flatMap { ScrubPrefetch.subtract(skip, from: $0) } }
            return gaps.contains { $0.upperBound - $0.lowerBound >= ScrubFrameIndex.minimumGap }
        }
        func end(_ n: Int) -> Double { n + 1 < keyFrames.count ? keyFrames[n + 1] : duration }
        if heading != .backward {
            var best: (range: ClosedRange<Double>, wait: Double)?
            for n in here..<keyFrames.count {
                let start = keyFrames[n]
                guard start - anchor < horizon else { break }
                let from = max(start, anchor)
                guard end(n) > from, isMissing(from...end(n)) else { continue }
                let range = from...max(min(from + piece, duration), from)
                if start - anchor >= velocity * Self.lead {
                    let wait = (start - anchor) / velocity
                    if best == nil || wait < best!.wait { best = (range, wait) }
                    break
                }
                let wait = catchUp(from: start, delay: Self.lead, film: film, velocity: velocity)
                if anchor + velocity * wait < end(n) { best = (range, wait) }
            }
            return best
        }
        var n = here
        while n >= 0 {
            let to = min(end(n), anchor)
            guard anchor - to < horizon else { break }
            let first = keyIndex(before: max(to - piece, 0)) ?? n
            let start = keyFrames[min(first, n)]
            if to > start, isMissing(start...to) {
                let wait = (anchor - start + film * Self.lead) / (film + velocity)
                if anchor - velocity * wait > start + (to - start) * 0.25 { return (max(to - piece, start)...to, wait) }
            }
            n = min(first, n) - 1
        }
        return nil
    }

    /// 往前滑：后台 `delay` 秒后从 `front` 往后备，多久以后紧跟上手指（秒）；跟不上是无穷大。
    private func catchUp(from front: Double, delay: Double, film: Double, velocity: Double) -> Double {
        let behind = anchor + velocity * delay - front - Self.lag
        if behind <= 0 { return delay }
        return film > velocity ? delay + behind / (film - velocity) : .infinity
    }

    /// 手上这一截，手指多久以后看得到（秒）；追不上了、或者手指已经走过去了，是无穷大。
    private func wait(for job: Job) -> Double {
        let velocity = max(abs(speed), 0.1)
        let front = job.reached ?? job.span.lowerBound
        let delay = job.reached == nil ? Self.lead / 2 : 0
        if heading != .backward {
            if job.span.lowerBound >= anchor { return (job.span.lowerBound - anchor) / velocity }
            guard job.span.upperBound > anchor - Self.lag else { return .infinity }
            if front >= anchor { return 0 }
            let wait = catchUp(from: front, delay: delay, film: rush, velocity: velocity)
            return wait <= delay || anchor + velocity * wait < job.span.upperBound ? wait : .infinity
        }
        guard front < anchor else { return .infinity }
        let wait = (anchor - front + rush * delay) / (rush + velocity)
        return anchor - velocity * wait < job.span.upperBound ? wait : (anchor - job.span.upperBound) / velocity
    }

    private func nextBetween() -> ScrubErrand? {
        guard reachesKeyFrames else { return nil }
        let piece = ScrubPrefetch.pieceLength(keyFrameInterval: keyFrameInterval, isPlaying: false)
        return overview.nextBetween(near: anchor, heading: heading, piece: piece, cost: roughCost).map { .between($0) }
    }

    /// 接下来备什么；没有要备的返回 nil。
    private func nextErrand() -> ScrubErrand? {
        let limit = fingerMoving ? ScrubOverview.shortBatch : ScrubOverview.batch
        func keyFrames(within: Double = .greatestFiniteMagnitude) -> ScrubErrand? {
            let times = overview.nextKeyFrames(near: anchor, heading: heading, within: within, limit: limit)
            return times.isEmpty ? nil : .keyFrames(times)
        }
        // 播放器正忙着跳关键帧：把整部片子的关键帧备好，它就不用再跳了
        if seeking == .keyFrame { return keyFrames() }
        if isFast {
            // 手指马上要经过的关键帧：几毫秒一张，别的来不及备时先拿它们顶上
            if let keys = keyFrames(within: min(max(abs(speed) * 2, ScrubPrefetch.fullReach), room)) { return keys }
            if let next = chase() { return .nearby(next.range, coarse: coarsePays) }
            if isFlying { return keyFrames() }
        } else {
            if let urgent = nextUrgent() { return urgent }
            if let keys = keyFrames(within: ScrubPrefetch.fullReach) { return keys }
        }
        // 前后 60 秒的头一遍，和整部片子别的关键帧轮着来；再是每一帧
        let coarse = coarsePays ? nextNearby(coarse: true) : nil
        let next = coarse ?? nextNearby(coarse: false)
        if lastWasNearby || next == nil, let keys = keyFrames() { return keys }
        if let next { return .nearby(next, coarse: coarse != nil) }
        // 都备好了，闲着：把整部片子补密
        return fingerMoving || savePower ? nil : nextBetween()
    }

    /// 看看现在该做什么。`slack`：手指旁边没备好的，要比正在备的近这么多秒，才放下正在备的（见 ScrubPrefetch.shouldSwitch）；
    /// 不说就是 3 秒，关键帧密的片子一截没多少，换起来不心疼，按关键帧间隔算。
    mutating func plan(at now: Double, slack: Double? = nil) -> Order {
        let slack = slack ?? min(3, keyFrameInterval * 0.75)
        lastPlanned = anchor
        // 离开放不下的那个地方了：重新按 60 秒来
        if abs(anchor - cappedAt) > 30 { reachCap = ScrubPrefetch.fullReach }
        if let job {
            guard !job.stopping, isUseless(job, slack: slack) else { return .nothing }
            self.job?.stopping = true
            return .stop
        }
        guard let errand = nextErrand(), pace(for: errand, at: now) != .paused else { return .nothing }
        jobsStarted += 1
        let span: ClosedRange<Double>
        switch errand {
        case let .nearby(range, _), let .between(range): span = range
        case let .keyFrames(times): span = (times.min() ?? 0)...(times.max() ?? 0)
        }
        lastWasNearby = if case .nearby = errand { true } else { false }
        let job = Job(id: jobsStarted, errand: errand, span: span)
        self.job = job
        return .start(job)
    }

    /// 手上这一趟先放下，去备更要紧的？
    private func isUseless(_ job: Job, slack: Double) -> Bool {
        // 关键帧一趟只有零点几秒，备完再说
        if case .keyFrames = job.errand { return false }
        // 离手指太远了
        if case .nearby = job.errand, ScrubPrefetch.distance(from: anchor, to: job.span) > reach + 10 { return true }
        if isFast {
            // 手上这一截追不上手指了、手指已经走过去了：换赶得上的
            guard let next = chase() else { return false }
            return next.wait + 0.02 < wait(for: job)
        }
        // 手指旁边还没备好，而手上的离手指还有一截
        guard case let .nearby(nearest, _)? = nextUrgent() else { return false }
        return ScrubPrefetch.shouldSwitch(from: job.span, to: nearest, anchor: anchor, slack: slack)
    }

    /// 找到关键帧了：实际要从哪解到哪。
    mutating func began(_ id: Int, span: ClosedRange<Double>) {
        guard job?.id == id else { return }
        job?.span = span
    }

    /// 叫停手上这一趟（清空、关掉时）。返回 false：本来就没有。
    mutating func stopJob() -> Bool {
        guard job != nil else { return false }
        job?.stopping = true
        return true
    }

    /// 一趟结束了。`cost`：片子每走一帧平均花了多久（秒，不算歇着的；解得太少、量不准就是 nil）。
    /// 返回这一趟（清空过、不是手上这一趟时返回 nil，结果不作数）。
    @discardableResult
    mutating func finished(_ id: Int, _ ending: ScrubErrandEnding, cost: Double? = nil, counts: Bool = true, at now: Double) -> Job? {
        guard let finished = job, finished.id == id else { return nil }
        job = nil
        if let cost, cost > 0 {
            switch finished.errand {
            case .nearby(_, coarse: false):
                fineCost += (cost - fineCost) * (hasFineCost ? 0.4 : 1)
                hasFineCost = true
            case .nearby, .between: coarseCost = coarseCost.map { $0 + (cost - $0) * 0.4 } ?? cost
            case .keyFrames:
                keyFrameCost += (cost - keyFrameCost) * (hasKeyFrameCost ? 0.4 : 1)
                hasKeyFrameCost = true
            }
        }
        guard counts else { return finished }
        switch ending {
        case let .done(tried):
            switch finished.errand {
            case .nearby:
                if isPlaying { fellBehind = 0 }
                // 解过了还有空档：这里解不出画面，记下来不再备
                if !finished.evicted {
                    var half: Double?
                    if case .nearby(_, coarse: true) = finished.errand { half = Self.coarseHalf }
                    attempted += nearby.uncovered(in: tried, half: half)
                }
            case let .keyFrames(times):
                keyFrameFailures = 0
                overview.finished(keyFrames: times)
            case .between:
                overview.finished(between: tried)
            }
        case .tooSlow:
            fellBehind += 1
            retryAt = now + ScrubKeepUp.retryAfter(times: fellBehind)
        case .failed:
            // 整部片子那套备不了就算了，不影响左右滑（前后 60 秒的备不了，App 隔一会儿再试）
            switch finished.errand {
            case .nearby:
                break
            case .keyFrames:
                // 可能只是解码器一时用不了：再试。连着几次一张都没有（比如没下载完的片子，后面读不出来），剩下的就不备了
                keyFrameFailures += 1
                if keyFrameFailures >= Self.keyFrameTries { overview.skipPending() }
            case let .between(range):
                overview.finished(between: range)
            }
        case .stopped:
            break
        }
        return finished
    }
}

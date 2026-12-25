import Foundation

// 拖动快进的全部规则（照搬安卓版调好的 ScrubEngine / ScrubSeekPolicy / SeekGestureState / PlayerSeekbar）。
// 这里只有纯逻辑，不碰播放器：App 里的 ScrubDriver 每个屏幕刷新帧问一次「现在要不要跳、跳到哪、精不精确」。
// 时间单位一律是秒。

/// 一次跳转请求。
struct SeekCommand: Equatable {
    /// 跳到哪里（秒）
    let time: Double
    /// true：精确到那一帧（慢）；false：跳到最近的关键帧（快，画面跟得上手）
    let exact: Bool
}

/// 拖动时每一帧要做的事（1.2.1）：让播放器跳转，或者直接显示提前备好的一张画面（见 ScrubPlanner.swift）。
enum ScrubAction: Equatable {
    case seek(SeekCommand)
    /// 显示备好的这一张，播放器不动。
    case show(ScrubPrepared)
}

/// 手指下有没有备好的画面。
enum ScrubPrepared: Equatable {
    /// 就是手指下这一帧（前后各 60 秒那套，每一帧都有）；给的是这一帧的时间。
    case exact(Double)
    /// 附近的一张（1.5：整部片子那套，或者头一遍隔一截备的）；`gap`：它两边的画面隔多久（秒）。
    case rough(Double, gap: Double)
    /// 还没有，但后台正往这边解、眼看就到（1.5）：先换上离得最近的一张（给的是它的时间，一张都没有是 nil），
    /// 不让播放器跳。播放器解的也是这一截，它一跳后台就得让开，解完还只得到一张。
    case coming(Double?, gap: Double)

    var time: Double? {
        switch self {
        case let .exact(time), let .rough(time, _): return time
        case let .coming(time, _): return time
        }
    }

    /// 手指两边的画面隔多久（秒）；就是手指下这一帧的是 0。
    var gap: Double {
        switch self {
        case .exact: return 0
        case let .rough(_, gap), let .coming(_, gap): return gap
        }
    }
}

/// 拖动方向（精确跳转的耗时分方向量：往前、往后费力程度差很多）。
enum ScrubDirection: Equatable {
    case forward
    case backward
}

/// 拖动的来源：左右滑（全屏宽 = 60 秒）和拖进度条（整条 = 整部片子）的速度范围差很多。
enum ScrubSource: Equatable {
    case swipe
    case seekBar

    /// 精确帧门槛的上限。拖进度条保留 1.1.1 的每秒 60 秒（用户说拖进度条丝滑，不能变差）；左右滑不封顶，交给公式。
    var exactCeiling: Double? {
        switch self {
        case .swipe: return nil
        case .seekBar: return ScrubSeekPolicy.seekBarCeiling
        }
    }
}

/// 按拖动方向和速度决定这次跳转用精确帧还是关键帧，带滞后，避免速度在门槛附近时来回切换导致抖动。
///
/// 门槛怎么定：
/// - 精确跳转：这个方向上实测一次要 `cost` 秒，所以每秒能换 1 ÷ cost 张画面；
/// - 关键帧跳转：很快，但只有越过新的关键帧，画面才会变，每秒只换「速度 ÷ 关键帧间隔」张；
/// - 两者相等的速度 = 关键帧间隔 ÷ cost。低于它用精确帧（画面换得更勤，而且准），高于它用关键帧。
///
/// 1.1.2 起（拖动实验 run 48764938225 的结论）：
/// - 往前、往后分开量：连续往前的小步精确跳转，播放器接着上次的解码往下走，只要 9～13 毫秒；
///   往后每次都要从关键帧重新解码，要 85～125 毫秒（Intel 虚拟机软件解码，真机更快，规律一样）。
/// - 关键帧间隔按这个视频实测（App 打开视频时在后台读，见 `KeyFrameInterval`），读不了按 5 秒估。
///   1.1.1 按 2 秒估、又用了冷启动那次特别慢的跳转（100～250 毫秒）当耗时，门槛掉到下限每秒 8 秒，
///   左右滑的常见速度（每秒 10～40 秒）全走了关键帧，下载的片子关键帧稀疏，每秒只换 1～4 张画面。
/// - 左右滑不封顶（往前的门槛通常每秒几百秒，等于一直精确）；拖进度条仍封顶每秒 60 秒。
///
/// 安卓版的 8 / 1.2 只作为下限：精确跳转再慢，这个速度以下也一律精确。
struct ScrubSeekPolicy {
    /// 往前拖的门槛下限（安卓版调好的值）。
    static let forwardExactFloor = 8.0
    /// 往后拖的门槛下限（安卓版调好的值）。
    static let backwardExactFloor = 1.2
    /// 拖进度条的门槛上限（1.1.1 的值）：每秒拖过 60 秒以上用关键帧。
    static let seekBarCeiling = 60.0
    /// 还没量出来、或者读不了（比如 iCloud 上还没下载的相册视频）时，假设关键帧间隔 5 秒（下载的片子常见 2～10 秒）。
    static let defaultKeyFrameInterval = 5.0
    /// 还没实测时：往前一小步精确跳转假设 30 毫秒，往后假设 100 毫秒（实验里分别是 9～13、85～125 毫秒）。
    static let defaultForwardCost = 0.03
    static let defaultBackwardCost = 0.1
    /// 跳到最近的关键帧：只解一张，还没实测时假设 30 毫秒。
    static let defaultKeyFrameCost = 0.03
    /// 进入关键帧模式后，速度要降到门槛的 0.6 倍以下才回到精确模式。
    static let hysteresis = 0.6

    private(set) var keyFrameMode = false
    /// 这个视频的关键帧间隔（秒）。
    var keyFrameInterval = ScrubSeekPolicy.defaultKeyFrameInterval
    /// 往前 / 往后精确跳转一次实际要多久（秒），由 `ScrubCore.recordExactSeek` 按实测更新。
    var forwardCost = ScrubSeekPolicy.defaultForwardCost
    var backwardCost = ScrubSeekPolicy.defaultBackwardCost
    /// 跳到最近的关键帧一次实际要多久（秒），由 `ScrubCore.recordKeyFrameSeek` 按实测更新。
    var keyFrameCost = ScrubSeekPolicy.defaultKeyFrameCost
    /// 门槛上限（拖进度条时是每秒 60 秒，左右滑没有）。
    var ceiling: Double?

    /// 这个方向上，每秒拖过多少秒视频以内用精确帧。
    func exactLimit(forward: Bool) -> Double {
        let cost = forward ? forwardCost : backwardCost
        let crossover = keyFrameInterval / max(cost, 0.001)
        let floor = forward ? Self.forwardExactFloor : Self.backwardExactFloor
        let limit = max(crossover, floor)
        if let ceiling { return min(limit, max(ceiling, floor)) }
        return limit
    }

    /// `speed`：每秒拖过多少秒视频。
    mutating func shouldSeekExactly(speed: Double, forward: Bool) -> Bool {
        let limit = exactLimit(forward: forward)
        if keyFrameMode {
            keyFrameMode = speed > limit * Self.hysteresis
        } else {
            keyFrameMode = speed > limit
        }
        return !keyFrameMode
    }

    /// 让播放器跳的话，手指以这个速度走，多久才换一张画面（秒）。
    /// `cold`：播放器还停在老地方，头一跳往前也要从关键帧解起，和往后跳一样慢。
    mutating func secondsPerPicture(speed: Double, forward: Bool, cold: Bool) -> Double {
        if shouldSeekExactly(speed: speed, forward: forward) { return forward && !cold ? forwardCost : backwardCost }
        return max(keyFrameCost, keyFrameInterval / max(speed, 0.001))
    }

    mutating func reset() {
        keyFrameMode = false
    }
}

/// 视频的关键帧间隔：App 打开视频时在后台读前 60 秒的样本（不解码，只看哪些是关键帧），把关键帧的时间交给这里估。
enum KeyFrameInterval {
    /// 最多读多长（秒）。
    static let probeDuration = 60.0
    /// 读到这么多个关键帧就够了，提前停下（关键帧密的视频不用读满 60 秒）。
    static let enoughKeyFrames = 9
    /// 估出来的间隔限制在这个范围内（秒）。
    static let range = 0.01...60.0

    /// `syncTimes`：读到的关键帧时间（秒）；`readEnd`：读到了哪里（秒）。一个关键帧都没读到返回 nil（按默认值估）。
    ///
    /// 取两种算法里大的那个：
    /// - 相邻关键帧的平均间隔：(最后一个 − 第一个) ÷ (个数 − 1)；
    /// - 按密度：(读到的位置 − 第一个) ÷ 个数。前面密、后面很久没有关键帧时（或者只有一个关键帧），这个更准。
    static func estimate(syncTimes: [Double], readEnd: Double) -> Double? {
        let times = syncTimes.filter { $0.isFinite && $0 >= 0 && $0 <= readEnd }.sorted()
        guard let first = times.first, let last = times.last else { return nil }
        var interval = (readEnd - first) / Double(times.count)
        if times.count >= 2 {
            interval = max(interval, (last - first) / Double(times.count - 1))
        }
        guard interval > 0 else { return nil }
        return min(max(interval, range.lowerBound), range.upperBound)
    }
}

/// 用最近 6 次手指位置算拖动速度（每秒拖过多少秒视频）；最新一次超过 120 毫秒就当作手停了。
struct ScrubVelocityTracker {
    static let sampleCount = 6
    static let window = 0.120
    /// 这么久没有新位置，手指就是停下了（秒）：系统每秒送 60～120 次，停着就不送。
    /// 换画面的规则照旧等满 0.12 秒；后台备画面要早点知道，好马上回头备手指停的地方。
    static let still = 0.035

    private var positions = [Double](repeating: 0, count: ScrubVelocityTracker.sampleCount)
    private var times = [Double](repeating: 0, count: ScrubVelocityTracker.sampleCount)
    private var count = 0
    private var next = 0

    mutating func record(position: Double, at time: Double) {
        positions[next] = position
        times[next] = time
        next = (next + 1) % Self.sampleCount
        if count < Self.sampleCount { count += 1 }
    }

    func speed(at now: Double) -> Double {
        abs(velocity(at: now))
    }

    /// 带方向的速度：往后（更晚的画面）拖是正的，往回拖是负的。
    /// `window`：最新一次超过这么久，就当作手停了。
    func velocity(at now: Double, window: Double = ScrubVelocityTracker.window) -> Double {
        guard count >= 2 else { return 0 }
        let newest = (next - 1 + Self.sampleCount) % Self.sampleCount
        let oldest = (next - count + Self.sampleCount) % Self.sampleCount
        if now - times[newest] > window { return 0 }
        let elapsed = max(times[newest] - times[oldest], 0.001)
        return (positions[newest] - positions[oldest]) / elapsed
    }

    mutating func reset() {
        count = 0
        next = 0
    }
}

/// 把一串手指位置变成跳转请求：
/// - 每帧最多发一次跳转，而且只发最新的位置；上一次跳转还没完成时先不发，完成后直接追最新位置（QA1820 的 chase-time）；
/// - 精确帧还是关键帧由 `ScrubSeekPolicy` 决定；
/// - 刚做过精确跳转、手指移动不到一帧的距离：画面不会变，不发；
/// - 手停下 90 毫秒：补一次精确跳转，落到手指下准确的那一帧；
/// - 松手：如有需要再做最后一次精确跳转。
///
/// 1.2.1 起：手指下的位置有提前备好的画面，就直接显示它（`ScrubAction.show`），不让播放器跳。
/// 1.3.7 以前主要是往回拖用；1.4 起前后各备 60 秒，往哪边拖都用；1.5 起整部片子还有疏一点的一套（拖进度条用）。
/// 没备好的地方照旧让播放器跳；手停下、松手时一定让播放器精确跳到手指下，跳好后 App 拿掉备好的画面，换回原画。
struct ScrubCore {
    /// 手停下这么久，补一次精确跳转（秒）。
    static let settleDelay = 0.090
    /// 屏幕上就是手指下那一帧（备好的，只是没原画那么细），或者离得很近、后台马上就备到：不急，真停住了再跳。
    /// 播放器跳一次，后台就要让开、换图也要排队；滑滑停停时每停一下就跳，接着滑会卡一下（1.5 在电脑上模拟出来的）。
    static let preparedSettleDelay = 0.250
    /// 整部片子那套，隔得不超过这么久就一直用它（秒）：播放器不跳，后台马上把手指旁边的每一帧备出来。
    static let denseGap = 1.2
    /// 隔得更远的，换得比播放器勤才用；已经在用的，差到这么多倍才换回去，免得来回换。
    static let roughHysteresis = 1.6
    /// 手指刚动、还不知道快慢时，最多等这么久再决定要不要让播放器跳（秒）。
    static let firstMoveWait = 0.025
    /// 后台说马上就到，可是画面这么久都没换过（秒）：不等了，让播放器跳。
    /// 原来是半秒，而且只要「最近的一张」变了就重新等：后台慢的机器上会干停一秒多，比 1.4 还久（云端对比时发现的）。
    static let comingPatience = 0.25
    static let defaultFrameDuration = 1.0 / 30.0

    /// 一帧的时长（秒），按视频帧率设置。
    var frameDuration = ScrubCore.defaultFrameDuration

    private(set) var isActive = false
    private(set) var moved = false
    /// 手指当前指向的位置
    private(set) var target: Double = 0
    private(set) var lastSent: Double?
    private(set) var lastSentExact = true

    private var pending: Double?
    private var forceExact = false
    private var lastMoveTime: Double?
    private var policy = ScrubSeekPolicy()
    private var velocity = ScrubVelocityTracker()
    /// 刚发出的精确跳转，完成后耗时记到哪个方向；nil：不记。
    private var measuring: ScrubDirection?
    /// 开始拖动时画面停在哪（还没跳过时，用它判断手指是不是在往回拖）。
    private var origin: Double?
    /// 现在盖在画面上的那张备好的画面（播放器没跟着跳）；nil：是播放器自己的画面。
    private(set) var showing: ScrubPrepared?
    var showingCache: Bool { showing != nil }
    /// 上面那张是手指在哪时换上的：手指和画面都没变，就不用再说一遍
    private var shownFor: Double?
    /// 等后台：从什么时候起画面就没换过、停在哪一刻
    private var waitingSince: (at: Double, screen: Double?)?
    /// 这次拖动里白等过一回（后台比它自己说的慢）：手指旁边真有了它备的画面以前，不再等它
    private var waitedInVain = false

    /// 手指现在拖得多快（每秒多少秒视频，往回是负的）。
    func velocity(at now: Double) -> Double {
        velocity.velocity(at: now)
    }

    /// 同上，手指一停马上就是 0：给后台备画面的用。
    func liveVelocity(at now: Double) -> Double {
        velocity.velocity(at: now, window: ScrubVelocityTracker.still)
    }

    /// 精确跳转一次要多久（秒）：往前 / 往后的实测值（还没测过时是默认的 30 / 100 毫秒）。
    var forwardSeekCost: Double { policy.forwardCost }
    var backwardSeekCost: Double { policy.backwardCost }

    /// 这个视频的关键帧间隔（秒），App 在后台量出来后设置；没量出来时按 5 秒估。
    var keyFrameInterval: Double {
        get { policy.keyFrameInterval }
        set {
            guard newValue.isFinite, newValue > 0 else { return }
            policy.keyFrameInterval = min(max(newValue, KeyFrameInterval.range.lowerBound), KeyFrameInterval.range.upperBound)
        }
    }

    /// 现在的门槛：每秒拖过多少秒视频以内用精确帧。
    func exactLimit(forward: Bool) -> Double {
        policy.exactLimit(forward: forward)
    }

    /// 平滑：旧值 7 成 + 新值 3 成。
    static let costSmoothing = 0.3

    /// App 每次精确跳转完成后，告诉这里实际花了多久。只记拖动中途、能代表这个方向的跳转：
    /// - 往后：每次都从关键帧重新解码，都记；
    /// - 往前：只记紧跟在精确跳转后面的（播放器接着上次的解码往下走）；跟在关键帧跳转后面的要从关键帧重解，不记；
    /// - 不记：每次拖动的第一跳、松手的最后一跳、双击 / 续播这些单次跳转（冷启动，比拖动中慢得多，1.1.1 就是被它带偏的）。
    /// 每个视频一个新的 ScrubCore，所以换视频会重新测；一次拖动结束不会清掉实测值。
    mutating func recordExactSeek(duration: Double) {
        guard let direction = measuring else { return }
        measuring = nil
        let value = min(max(duration, 0.001), 2.0)
        let k = Self.costSmoothing
        switch direction {
        case .forward:
            policy.forwardCost = policy.forwardCost * (1 - k) + value * k
        case .backward:
            policy.backwardCost = policy.backwardCost * (1 - k) + value * k
        }
    }

    /// App 每次拖动中途跳完关键帧后，告诉这里实际花了多久。
    mutating func recordKeyFrameSeek(duration: Double) {
        let k = Self.costSmoothing
        policy.keyFrameCost = policy.keyFrameCost * (1 - k) + min(max(duration, 0.001), 1.0) * k
    }

    /// 开始拖动。`source` 决定门槛有没有上限（拖进度条有，左右滑没有）；`position`：现在画面停在哪。
    mutating func start(source: ScrubSource = .swipe, from position: Double? = nil) {
        guard !isActive else { return }
        reset()
        policy.ceiling = source.exactCeiling
        origin = position
        isActive = true
    }

    mutating func scrub(to position: Double, at now: Double) {
        guard isActive else { return }
        moved = true
        target = position
        velocity.record(position: position, at: now)
        pending = position
        lastMoveTime = now
    }

    /// 每个屏幕刷新帧调用一次；`seekInFlight` 表示上一次跳转还没完成。返回这一帧要发的跳转（不用缓存）。
    mutating func frame(at now: Double, seekInFlight: Bool) -> SeekCommand? {
        if case let .seek(command) = action(at: now, seekInFlight: seekInFlight, cache: nil) {
            return command
        }
        return nil
    }

    /// 每个屏幕刷新帧调用一次，返回这一帧要做的事。
    /// `screen`：屏幕上现在是哪一刻的画面；`cache`：问「这个位置有没有备好的画面」（nil：没有可用的）。
    mutating func action(at now: Double, seekInFlight: Bool, screen: Double? = nil, cache: ((Double) -> ScrubPrepared?)?) -> ScrubAction? {
        guard isActive else { return nil }
        if let moveTime = lastMoveTime, now - moveTime >= settleDelayNow {
            // 手停下了：接下来从精确模式重新开始，并补一次精确跳转（正在显示备好的画面时也一定要跳，换回清晰的原画）。
            lastMoveTime = nil
            policy.reset()
            if lastSent != target || !lastSentExact || showingCache {
                pending = target
                forceExact = true
            }
        }
        guard let position = pending else { return nil }
        // 备好的画面不用等播放器：上一次跳转还没完成也能马上显示
        if !forceExact, let cache, usesCache(for: position), let prepared = cache(position) {
            switch choice(prepared, for: position, screen: screen, at: now) {
            case .show:
                // 还不是手指下这一帧的，手指不动也接着看：后台正在备旁边的，备出来就换上
                if case .exact = prepared { pending = nil }
                guard showing != prepared || shownFor != position else { return nil }
                showing = prepared
                shownFor = position
                return .show(prepared)
            case .wait:
                return nil
            case .seek:
                break
            }
        }
        // 1.4：刚按下、手指挪了还不到半帧：画面不会变，不让播放器白跳一次（稀疏关键帧的片子这一跳要几百毫秒）
        if !forceExact, !showingCache, lastSent == nil, let origin, abs(position - origin) <= frameDuration / 2 {
            pending = nil
            return nil
        }
        guard !seekInFlight else { return nil }
        if !forceExact, !showingCache, lastSentExact, let last = lastSent, abs(position - last) < frameDuration {
            pending = nil
            return nil
        }
        let forward = isForward(position)
        let exact = forceExact || policy.shouldSeekExactly(speed: velocity.speed(at: now), forward: forward)
        // 刚显示过备好的画面：播放器还停在老地方，这一跳是冷启动，不记耗时
        measuring = showingCache
            ? nil
            : Self.measuredDirection(exact: exact, position: position, lastSent: lastSent, lastSentExact: lastSentExact)
        showing = nil
        waitingSince = nil
        pending = nil
        forceExact = false
        lastSent = position
        lastSentExact = exact
        return .seek(SeekCommand(time: position, exact: exact))
    }

    /// 这个位置要不要用备好的画面：已经在用了就接着用；手指离开屏幕上这一帧（往哪边都行）就用。
    /// 还在同一帧里就不换，免得手指一碰、画面没动却从原画换成小图。
    ///
    /// 1.3.4～1.3.7 往前拖只在「播放器往前跳一次超过 50 毫秒」时才用；1.4 起往前也备好了 60 秒，而且每一帧都有，
    /// 换图不用等播放器，两个方向一样顺。
    private func usesCache(for position: Double) -> Bool {
        if showingCache { return true }
        guard let reference = lastSent ?? origin else { return false }
        return abs(position - reference) > frameDuration / 2
    }

    /// 手指在往前走吗（和屏幕上现在的画面比）。
    private func isForward(_ position: Double) -> Bool {
        (showing?.time ?? lastSent).map { position >= $0 } ?? true
    }

    /// 手停下多久补一次精确跳转。
    private var settleDelayNow: Double {
        switch showing {
        case .exact?, .coming?: return Self.preparedSettleDelay
        case let .rough(_, gap)?: return gap <= Self.denseGap ? Self.preparedSettleDelay : Self.settleDelay
        case nil: return Self.settleDelay
        }
    }

    private enum Choice {
        case show
        /// 手指刚动，还不知道快慢：等一两次屏幕刷新再说
        case wait
        case seek
    }

    /// 备好的这一张要不要用。就是手指下这一帧：用。整部片子那套（隔一截才有一张）：
    /// - 隔得近：用，播放器不跳，后台好把手指旁边的每一帧备出来；
    /// - 隔得远（只有关键帧的）：手指走得快，它换得比播放器勤，用；走得慢，还是让播放器一帧一帧跳更细。
    private mutating func choice(_ prepared: ScrubPrepared, for position: Double, screen: Double?, at now: Double) -> Choice {
        guard case let .rough(time, gap) = prepared else {
            guard case .coming = prepared else {
                waitingSince = nil
                waitedInVain = false
                return .show
            }
            // 后台眼看就到：等它。可画面不能一直停着
            if waitedInVain { return .seek }
            guard let waitingSince, waitingSince.screen == screen else {
                waitingSince = (now, screen)
                return .show
            }
            guard now - waitingSince.at >= Self.comingPatience else { return .show }
            waitedInVain = true
            return .seek
        }
        waitingSince = nil
        if gap <= Self.denseGap {
            waitedInVain = false
            return .show
        }
        let speed = velocity.speed(at: now)
        guard speed > 0 else {
            // 一下按到进度条别处：先换上附近的一张，不用干等播放器；停住了再精确跳
            let reference = showing?.time ?? lastSent ?? origin
            if reference.map({ abs(time - position) * 2 < abs($0 - position) }) ?? true { return .show }
            return now - (lastMoveTime ?? now) < Self.firstMoveWait ? .wait : .seek
        }
        let player = policy.secondsPerPicture(speed: speed, forward: isForward(position), cold: showingCache || lastSent == nil)
        return gap / speed <= player * (showingCache ? Self.roughHysteresis : 1) ? .show : .seek
    }

    /// 这一跳完成后，耗时记到哪个方向（规则见 `recordExactSeek`）。
    private static func measuredDirection(exact: Bool, position: Double, lastSent: Double?, lastSentExact: Bool) -> ScrubDirection? {
        guard exact, let last = lastSent else { return nil }
        if position < last { return .backward }
        return lastSentExact ? .forward : nil
    }

    /// 结束拖动，返回最后要做的精确跳转（不需要就返回 nil）。`finalPosition` 为 nil 表示放弃、不跳。
    mutating func finish(at finalPosition: Double?) -> SeekCommand? {
        guard isActive else { return nil }
        var command: SeekCommand?
        if let finalPosition, moved, lastSent != finalPosition || !lastSentExact || showingCache {
            command = SeekCommand(time: finalPosition, exact: true)
        }
        reset()
        return command
    }

    private mutating func reset() {
        isActive = false
        moved = false
        target = 0
        pending = nil
        forceExact = false
        lastSent = nil
        lastSentExact = true
        lastMoveTime = nil
        measuring = nil
        origin = nil
        showing = nil
        shownFor = nil
        waitingSince = nil
        waitedInVain = false
        policy.reset()
        velocity.reset()
    }
}

/// 画面上左右滑动：从最左划到最右 = 60 秒。
enum SwipeSeek {
    static let fullWidthSeconds = 60.0

    /// `dx`：手指相对起点横向移动的距离（pt），`width`：画面宽度（pt）。
    static func target(start: Double, dx: Double, width: Double, duration: Double) -> Double {
        guard width > 0, duration > 0 else { return start }
        return clamp(start + dx * fullWidthSeconds / width, duration: duration)
    }

    static func clamp(_ time: Double, duration: Double) -> Double {
        min(max(time, 0), max(duration, 0))
    }
}

/// 进度条精调：拖动时手指往上移，同样的移动距离对应更小的时间变化。
enum FineScrub {
    /// 手指离开起点往上超过这些距离（pt）进入下一档。
    static let steps: [Double] = [48, 112, 176]
    /// 每一档的速度：正常、1/4、1/16、1/64。
    static let scales: [Double] = [1, 1.0 / 4, 1.0 / 16, 1.0 / 64]

    /// `lift`：手指比按下时高了多少 pt。
    static func level(lift: Double) -> Int {
        steps.filter { lift > $0 }.count
    }

    static func scale(level: Int) -> Double {
        scales[min(max(level, 0), scales.count - 1)]
    }

    /// 档位小标签；正常速度时没有标签。
    static func label(level: Int) -> String? {
        if level <= 0 { return nil }
        if level >= scales.count - 1 { return "逐帧精调" }
        return "1/\(Int((1 / scale(level: level)).rounded())) 精调"
    }

    /// 拖动时：按下时跳到手指位置，之后按手指的相对移动 × 当前档位的速度前进。
    static func advance(from position: Double, dx: Double, trackWidth: Double, duration: Double, level: Int) -> Double {
        guard trackWidth > 0, duration > 0 else { return position }
        return SwipeSeek.clamp(position + dx / trackWidth * duration * scale(level: level), duration: duration)
    }
}

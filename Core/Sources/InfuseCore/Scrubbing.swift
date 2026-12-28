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

/// 拖动时每一帧要做的事（1.2.1）：让播放器跳转，或者直接显示提前备好的一张画面（见 FrameCache.swift）。
enum ScrubAction: Equatable {
    case seek(SeekCommand)
    /// 显示备好的这个时间的画面，播放器不动。
    case showCached(Double)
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
    /// 进入关键帧模式后，速度要降到门槛的 0.6 倍以下才回到精确模式。
    static let hysteresis = 0.6

    private(set) var keyFrameMode = false
    /// 这个视频的关键帧间隔（秒）。
    var keyFrameInterval = ScrubSeekPolicy.defaultKeyFrameInterval
    /// 往前 / 往后精确跳转一次实际要多久（秒），由 `ScrubCore.recordExactSeek` 按实测更新。
    var forwardCost = ScrubSeekPolicy.defaultForwardCost
    var backwardCost = ScrubSeekPolicy.defaultBackwardCost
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
    func velocity(at now: Double) -> Double {
        guard count >= 2 else { return 0 }
        let newest = (next - 1 + Self.sampleCount) % Self.sampleCount
        let oldest = (next - count + Self.sampleCount) % Self.sampleCount
        if now - times[newest] > Self.window { return 0 }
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
/// 1.2.1 起：手指下的位置有提前备好的画面，就直接显示它（`ScrubAction.showCached`），不让播放器跳。
/// 1.3.7 以前主要是往回拖用；1.4 起前后各备 60 秒，往哪边拖都用。
/// 没备好的地方照旧让播放器跳；手停下、松手时一定让播放器精确跳到手指下，跳好后 App 拿掉备好的画面，换回原画。
struct ScrubCore {
    static let settleDelay = 0.090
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
    /// 现在盖在画面上的是备好的画面（播放器没跟着跳）。
    private(set) var showingCache = false
    /// 正在显示的那张备好的画面的时间。
    private(set) var lastShown: Double?

    /// 手指现在拖得多快（每秒多少秒视频，往回是负的）。
    func velocity(at now: Double) -> Double {
        velocity.velocity(at: now)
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
    /// `cache`：问「这个位置有没有备好的画面」，有就返回那张画面的时间（nil：没有可用的）。
    mutating func action(at now: Double, seekInFlight: Bool, cache: ((Double) -> Double?)?) -> ScrubAction? {
        guard isActive else { return nil }
        if let moveTime = lastMoveTime, now - moveTime >= Self.settleDelay {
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
        if !forceExact, let cache, usesCache(for: position), let shown = cache(position) {
            pending = nil
            showingCache = true
            lastShown = shown
            return .showCached(shown)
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
        let reference = showingCache ? lastShown : lastSent
        let forward = reference.map { position >= $0 } ?? true
        let exact = forceExact || policy.shouldSeekExactly(speed: velocity.speed(at: now), forward: forward)
        // 刚显示过备好的画面：播放器还停在老地方，这一跳是冷启动，不记耗时
        measuring = showingCache
            ? nil
            : Self.measuredDirection(exact: exact, position: position, lastSent: lastSent, lastSentExact: lastSentExact)
        showingCache = false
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
        showingCache = false
        lastShown = nil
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

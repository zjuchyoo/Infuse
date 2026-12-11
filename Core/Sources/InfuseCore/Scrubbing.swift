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

/// 按拖动方向和速度决定这次跳转用精确帧还是关键帧，带滞后，避免速度在门槛附近时来回切换导致抖动。
///
/// 门槛怎么定（1.1.1 起；1.1 及以前照搬安卓版的固定门槛：往前 8 秒/秒、往后 1.2 秒/秒）：
/// - 精确跳转：每次都要从前一个关键帧解码到目标帧，实测一次要 `exactSeekCost` 秒，所以每秒能换 1 ÷ cost 张画面；
/// - 关键帧跳转：很快，但只有越过新的关键帧，画面才会变，每秒只换「速度 ÷ 关键帧间隔」张；
/// - 两者相等的速度 = 关键帧间隔 ÷ cost。低于它用精确帧（画面换得更勤，而且准），高于它用关键帧。
///
/// 1.1 的反馈：左右滑（全屏宽 = 60 秒）比拖进度条卡很多。左右滑的常见速度是每秒 10～40 秒视频，
/// 刚好高于旧门槛又越不过几个关键帧，每秒只换几张画面；拖进度条（整条 = 整部片子）速度高得多，几乎每次都换关键帧。
///
/// 苹果的播放器往前、往后精确跳转一样费力（安卓的 ExoPlayer 往前跳省力，所以安卓版往后的门槛低很多），
/// 所以两个方向用同一个门槛；安卓版的 8 / 1.2 只作为下限：精确跳转再慢，这个速度以下也一律精确。
struct ScrubSeekPolicy {
    /// 往前拖的门槛下限（安卓版调好的值）。
    static let forwardExactFloor = 8.0
    /// 往后拖的门槛下限（安卓版调好的值）。
    static let backwardExactFloor = 1.2
    /// 门槛上限：每秒拖过 60 秒以上是手指在甩，用关键帧。
    static let exactCeiling = 60.0
    /// 估计的关键帧间隔（秒）。常见的 MP4 是 1～2 秒，下载的片子常更长；更长时精确跳转更划算，按 2 秒估偏保守。
    static let assumedKeyFrameInterval = 2.0
    /// 还没实测时，假设精确跳转一次要 50 毫秒。
    static let defaultExactSeekCost = 0.05
    /// 进入关键帧模式后，速度要降到门槛的 0.6 倍以下才回到精确模式。
    static let hysteresis = 0.6

    private(set) var keyFrameMode = false
    /// 精确跳转一次实际要多久（秒），App 每次精确跳转完成后更新（见 `ScrubCore.recordExactSeek`）。
    var exactSeekCost = ScrubSeekPolicy.defaultExactSeekCost

    /// 这个方向上，每秒拖过多少秒视频以内用精确帧。
    func exactLimit(forward: Bool) -> Double {
        let crossover = Self.assumedKeyFrameInterval / max(exactSeekCost, 0.001)
        let floor = forward ? Self.forwardExactFloor : Self.backwardExactFloor
        return min(max(crossover, floor), Self.exactCeiling)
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
        guard count >= 2 else { return 0 }
        let newest = (next - 1 + Self.sampleCount) % Self.sampleCount
        let oldest = (next - count + Self.sampleCount) % Self.sampleCount
        if now - times[newest] > Self.window { return 0 }
        let elapsed = max(times[newest] - times[oldest], 0.001)
        return abs(positions[newest] - positions[oldest]) / elapsed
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
    private var measuredExactSeeks = 0

    /// 精确跳转一次要多久（秒）：实测值（还没测过时是默认的 50 毫秒）。
    var exactSeekCost: Double { policy.exactSeekCost }

    /// 现在的门槛：每秒拖过多少秒视频以内用精确帧。
    func exactLimit(forward: Bool) -> Double {
        policy.exactLimit(forward: forward)
    }

    /// App 每次精确跳转完成后，告诉这里实际花了多久。第一次直接采用，之后按「旧 7 成 + 新 3 成」平滑。
    /// 每个视频一个新的 ScrubCore，所以换视频会重新测；一次拖动结束（reset）不会清掉。
    mutating func recordExactSeek(duration: Double) {
        let value = min(max(duration, 0.001), 2.0)
        if measuredExactSeeks == 0 {
            policy.exactSeekCost = value
        } else {
            policy.exactSeekCost = policy.exactSeekCost * 0.7 + value * 0.3
        }
        measuredExactSeeks += 1
    }

    mutating func start() {
        guard !isActive else { return }
        reset()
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

    /// 每个屏幕刷新帧调用一次；`seekInFlight` 表示上一次跳转还没完成。返回这一帧要发的跳转。
    mutating func frame(at now: Double, seekInFlight: Bool) -> SeekCommand? {
        guard isActive else { return nil }
        if let moveTime = lastMoveTime, now - moveTime >= Self.settleDelay {
            // 手停下了：接下来从精确模式重新开始，并补一次精确跳转。
            lastMoveTime = nil
            policy.reset()
            if lastSent != target || !lastSentExact {
                pending = target
                forceExact = true
            }
        }
        guard !seekInFlight, let position = pending else { return nil }
        if !forceExact, lastSentExact, let last = lastSent, abs(position - last) < frameDuration {
            pending = nil
            return nil
        }
        let forward = lastSent.map { position >= $0 } ?? true
        let exact = forceExact || policy.shouldSeekExactly(speed: velocity.speed(at: now), forward: forward)
        pending = nil
        forceExact = false
        lastSent = position
        lastSentExact = exact
        return SeekCommand(time: position, exact: exact)
    }

    /// 结束拖动，返回最后要做的精确跳转（不需要就返回 nil）。`finalPosition` 为 nil 表示放弃、不跳。
    mutating func finish(at finalPosition: Double?) -> SeekCommand? {
        guard isActive else { return nil }
        var command: SeekCommand?
        if let finalPosition, moved, lastSent != finalPosition || !lastSentExact {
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

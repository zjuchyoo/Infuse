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
struct ScrubSeekPolicy {
    /// 往前拖：解码器顺着往下解就行，每秒拖过的视频不超过 8 秒时都能精确到帧。
    static let forwardExactMaxSpeed = 8.0
    /// 往后拖：每一步都要从前一个关键帧重新解码，只有接近逐帧的慢速才精确。
    static let backwardExactMaxSpeed = 1.2
    /// 进入关键帧模式后，速度要降到门槛的 0.6 倍以下才回到精确模式。
    static let hysteresis = 0.6

    private(set) var keyFrameMode = false

    /// `speed`：每秒拖过多少秒视频。
    mutating func shouldSeekExactly(speed: Double, forward: Bool) -> Bool {
        let limit = forward ? Self.forwardExactMaxSpeed : Self.backwardExactMaxSpeed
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

import AVFoundation
import QuartzCore

/// 把拖动规则（Core 里的 ScrubCore）接到 AVPlayer 上：
/// - 拖动期间跟着屏幕刷新走（最高 120Hz），每帧最多跳一次；
/// - 上一次跳转没完成就先不发，完成后直接追最新位置（Apple QA1820 的 chase-time 做法），
///   这样每次跳转都能真正把画面画出来，而不是一直被新的跳转打断；
/// - 双击、±10 秒按钮、增亮后刷新画面这些单次跳转也走这里，同样只追最新目标；
/// - 1.2.1：往回拖时手指下有缓存画面（ScrubFrameCache）就直接盖上缓存画面（ScrubOverlayView），播放器不跳；
///   手停下 / 松手时播放器精确跳过去，跳好后拿掉缓存画面。
@MainActor
final class ScrubDriver: NSObject {
    private let player: AVPlayer
    private var core = ScrubCore()
    private var displayLink: CADisplayLink?
    private var seekInFlight = false
    private var generation = 0
    private var queued: SeekCommand?
    private var resumeAfterScrub = false
    /// 正在进行的跳转是什么时候发的、是不是精确跳转：完成时算出精确跳转实际要多久，交给 ScrubCore 调门槛
    /// （ScrubCore 自己知道这一跳该记到往前还是往后、还是不记）。
    private var sentAt: CFTimeInterval = 0
    private var sentExact = false

    /// 发出过多少次精确 / 关键帧跳转（界面测试的探针里显示）。
    private(set) var exactSeekCount = 0
    private(set) var keyFrameSeekCount = 0
    /// 换过多少次缓存画面（界面测试的探针里显示）。
    private(set) var cachedFrameCount = 0
    /// 1.3.3：上一次松手后，画面要多久才真正停到手指下那一帧（毫秒，界面测试的探针里显示）。
    private(set) var lastLandingMs: Double?
    private var landingStart: CFTimeInterval?

    /// 1.3.4 实测：一次拖动里画面换得勤不勤、每次跳转要多久、往回有没有用上缓存（界面测试的探针里显示）。
    private(set) var stats = ScrubStats()
    private var lastTarget: Double = 0
    private var sentBackward = false
    private var sentWhileScrubbing = false

    /// 往回拖用的画面缓存和显示它的那一层（没有就和 1.1.2 一样全靠播放器跳）。
    weak var frameCache: ScrubFrameCache?
    weak var overlay: ScrubOverlayView?
    /// 现在盖在画面上的缓存画面的时间（nil：没盖）。
    private(set) var overlayTime: Double?
    /// 最后一次盖上的缓存画面的时间（界面测试用，拿掉后也不清）。
    private(set) var lastOverlayTime: Double?
    /// 界面测试让缓存画面留在屏幕上时调用（把下面的播放器画面藏起来，截图里只有缓存画面）。
    var onOverlayKeptForTesting: (() -> Void)?

    /// 往前 / 往后精确跳转一次实测要多久（秒）。
    var forwardSeekCost: Double { core.forwardSeekCost }
    var backwardSeekCost: Double { core.backwardSeekCost }

    /// 这个视频的关键帧间隔（秒）：打开视频后在后台量出来再设置（`KeyFrameProbe`），量不出来时按 5 秒估。
    var keyFrameInterval: Double {
        get { core.keyFrameInterval }
        set { core.keyFrameInterval = newValue }
    }

    /// 还没完成的跳转目标。完成前界面用它代替播放器的当前时间，不会跳回旧位置。
    private(set) var pendingTime: Double?
    private(set) var isScrubbing = false

    /// 一帧的时长（秒），按视频帧率设置；移动不到一帧的距离不发跳转。
    var frameDuration: Double {
        get { core.frameDuration }
        set { core.frameDuration = newValue }
    }

    init(player: AVPlayer) {
        self.player = player
        super.init()
    }

    var currentTime: Double {
        if let pendingTime { return pendingTime }
        let seconds = player.currentTime().seconds
        return seconds.isFinite ? max(seconds, 0) : 0
    }

    // MARK: - 拖动（左右滑动、拖进度条）

    /// 开始拖动。`source`：左右滑还是拖进度条（拖进度条保留 1.1.1 的门槛上限）。
    func beginScrubbing(source: ScrubSource) {
        guard !isScrubbing else { return }
        isScrubbing = true
        landingStart = nil
        lastLandingMs = nil
        resumeAfterScrub = player.rate != 0
        if resumeAfterScrub { player.pause() }
        queued = nil
        let position = currentTime
        stats = ScrubStats(began: CACurrentMediaTime(), cacheFrames: frameCache?.frameCount ?? 0)
        lastTarget = position
        core.start(source: source, from: position)
        frameCache?.scrubbingBegan(at: position)
        let link = CADisplayLink(target: self, selector: #selector(step))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    func scrub(to time: Double) {
        guard isScrubbing else { return }
        pendingTime = time
        stats.fingerMoved()
        core.scrub(to: time, at: CACurrentMediaTime())
        frameCache?.anchorMoved(to: time)
    }

    /// 结束拖动并精确落到 `time`；`time` 为 nil 表示放弃，不再跳。
    func endScrubbing(at time: Double?) {
        guard isScrubbing else { return }
        isScrubbing = false
        displayLink?.invalidate()
        displayLink = nil
        landingStart = CACurrentMediaTime()
        stats.end(at: landingStart ?? 0)
        if let command = core.finish(at: time) {
            pendingTime = command.time
            send(command)
        } else if !seekInFlight {
            pendingTime = nil
            landingStart = nil
            lastLandingMs = 0
            hideOverlay()
        }
        frameCache?.scrubbingEnded(at: time)
        if resumeAfterScrub { player.play() }
        resumeAfterScrub = false
    }

    // MARK: - 单次跳转

    func seek(to time: Double, exact: Bool = true) {
        guard !isScrubbing else { return }
        let command = SeekCommand(time: time, exact: exact)
        pendingTime = time
        if seekInFlight {
            queued = command
        } else {
            send(command)
        }
    }

    // MARK: - 内部

    @objc private func step() {
        stats.observeJobs(ScrubFrameCache.runningJobs)
        let cache = frameCache
        let lookup: ((Double) -> Double?)? = cache.map { cache in { cache.nearestTime(to: $0) } }
        switch core.action(at: CACurrentMediaTime(), seekInFlight: seekInFlight, cache: lookup) {
        case let .seek(command):
            send(command)
        case let .showCached(time):
            showCached(time)
        case nil:
            break
        }
    }

    private func showCached(_ time: Double) {
        guard time != overlayTime, let overlay, let frame = frameCache?.frame(near: time) else { return }
        overlay.show(frame.buffer)
        overlayTime = frame.time
        lastOverlayTime = frame.time
        cachedFrameCount += 1
        if isScrubbing {
            stats.changed(at: CACurrentMediaTime(), cached: true)
        }
    }

    private func hideOverlay() {
        guard overlayTime != nil else { return }
        overlayTime = nil
        #if DEBUG
        // 界面测试：松手后让缓存画面留在屏幕上，盖住播放器画面，好截图看缓存画面对不对（正式安装包里没有）
        if ProcessInfo.processInfo.arguments.contains("-uiTestingKeepScrubOverlay") {
            onOverlayKeptForTesting?()
            return
        }
        #endif
        overlay?.hide()
    }

    private func send(_ command: SeekCommand) {
        generation += 1
        let id = generation
        seekInFlight = true
        sentAt = CACurrentMediaTime()
        sentExact = command.exact
        sentBackward = command.time < lastTarget
        sentWhileScrubbing = isScrubbing
        lastTarget = command.time
        if command.exact {
            exactSeekCount += 1
        } else {
            keyFrameSeekCount += 1
        }
        frameCache?.playerSeekStarted(exact: command.exact)
        let time = CMTime(seconds: command.time, preferredTimescale: 90_000)
        let tolerance = command.exact ? CMTime.zero : CMTime.positiveInfinity
        player.seek(to: time, toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak self] finished in
            guard let self else { return }
            Task { @MainActor in
                self.seekFinished(id, finished: finished)
            }
        }
    }

    private func seekFinished(_ id: Int, finished: Bool) {
        // 被更新的跳转取代的旧跳转：不管它。
        guard id == generation else { return }
        seekInFlight = false
        // 精确跳转真正完成了：记下花了多久（含回到主线程），门槛按这台手机、这个视频、这个方向的实际速度调
        if sentExact, finished {
            core.recordExactSeek(duration: CACurrentMediaTime() - sentAt)
        }
        if sentWhileScrubbing, finished {
            let now = CACurrentMediaTime()
            stats.seekDone(seconds: now - sentAt, exact: sentExact, backward: sentBackward)
            if isScrubbing {
                stats.changed(at: now, cached: false)
            }
        }
        // 播放器已经画出跳到的那一帧：缓存画面（如果盖着、而且没在接着用缓存）可以拿掉了
        if queued == nil, !core.showingCache {
            hideOverlay()
        }
        if let next = queued {
            queued = nil
            send(next)
        } else if isScrubbing {
            // 不等下一次屏幕刷新：上一跳一完成就马上追手指最新的位置
            step()
        } else {
            pendingTime = nil
            if let start = landingStart {
                lastLandingMs = (CACurrentMediaTime() - start) * 1000
                landingStart = nil
            }
            frameCache?.anchorMoved(to: currentTime)
        }
        // 1.3.3：播放器不再跳了，后台可以接着补往回滑用的画面
        if !seekInFlight {
            frameCache?.playerSeekEnded()
        }
    }
}

/// 1.3.4 实测：一次拖动（手指按下到松手）里的数字。
struct ScrubStats {
    var began: CFTimeInterval = 0
    /// 开始拖动时缓存里有几张画面
    var cacheFrames = 0
    private var lastChange: CFTimeInterval = 0
    private var fingerMovedSinceChange = false
    private var ended: CFTimeInterval?
    /// 画面换了几次（播放器跳完 + 换缓存画面）、其中缓存画面几次
    private(set) var changes = 0
    private(set) var cachedChanges = 0
    /// 手指在动、画面却最久多少秒没换
    private(set) var maxGap: Double = 0
    private var forward: [Double] = []
    private var backward: [Double] = []
    private var keyFrame: [Double] = []
    /// 拖动中同时在跑的后台解码最多几个
    private(set) var peakJobs = 0

    init() {}

    init(began: CFTimeInterval, cacheFrames: Int) {
        self.began = began
        self.cacheFrames = cacheFrames
        lastChange = began
    }

    mutating func fingerMoved() {
        fingerMovedSinceChange = true
    }

    mutating func changed(at time: CFTimeInterval, cached: Bool) {
        if fingerMovedSinceChange {
            maxGap = max(maxGap, time - lastChange)
        }
        lastChange = time
        fingerMovedSinceChange = false
        changes += 1
        if cached { cachedChanges += 1 }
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

    mutating func end(at time: CFTimeInterval) {
        ended = time
    }

    /// 探针里的一行：t 拖了多少毫秒、c 画面换了几次（其中缓存几次）、g 手指在动时最久多少毫秒没换、
    /// f / b / k 往前精确 / 往后精确 / 关键帧跳转「次数:平均毫秒:最长毫秒」、j 同时在跑的后台解码最多几个、m 开始时缓存几张。
    var summary: String {
        guard began > 0 else { return "-" }
        func ms(_ value: Double) -> Int { Int((value * 1000).rounded()) }
        func group(_ values: [Double]) -> String {
            guard !values.isEmpty else { return "0" }
            return "\(values.count):\(ms(values.reduce(0, +) / Double(values.count))):\(ms(values.max() ?? 0))"
        }
        let duration = (ended ?? CACurrentMediaTime()) - began
        return "t\(ms(duration)) c\(changes)/\(cachedChanges) g\(ms(maxGap)) f\(group(forward)) b\(group(backward)) k\(group(keyFrame)) j\(peakJobs) m\(cacheFrames)"
    }
}

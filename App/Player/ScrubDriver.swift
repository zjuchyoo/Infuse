import AVFoundation
import QuartzCore

/// 把拖动规则（Core 里的 ScrubCore）接到 AVPlayer 上：
/// - 拖动期间跟着屏幕刷新走（最高 120Hz），每帧最多跳一次；
/// - 上一次跳转没完成就先不发，完成后直接追最新位置（Apple QA1820 的 chase-time 做法），
///   这样每次跳转都能真正把画面画出来，而不是一直被新的跳转打断；
/// - 双击、±10 秒按钮、增亮后刷新画面这些单次跳转也走这里，同样只追最新目标；
/// - 1.2.1 起：手指下有提前备好的画面（ScrubFrameCache）就直接盖上（ScrubOverlayView），播放器不跳，手指动只换图；
///   1.4 起往前往后都用。手停下 / 松手时播放器精确跳过去，跳好后拿掉盖着的画面，换回原画。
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
    /// 换过多少次备好的画面（界面测试的探针里显示）。
    private(set) var cachedFrameCount = 0
    /// 1.3.3：上一次松手后，画面要多久才真正停到手指下那一帧（毫秒，界面测试的探针里显示）。
    private(set) var lastLandingMs: Double?
    private var landingStart: CFTimeInterval?

    /// 1.3.4：一次拖动里画面换得勤不勤、每次跳转要多久（「显示滑动数据」和界面测试的探针用）。
    private(set) var stats = ScrubStats()
    private var lastTarget: Double = 0
    private var sentBackward = false
    private var sentWhileScrubbing = false

    /// 提前备好的画面，和显示它们的那一层（没有就和 1.1.2 一样全靠播放器跳）。
    weak var frameCache: ScrubFrameCache? {
        didSet {
            frameCache?.onPictureOpened = { [weak self] in self?.showNearest() }
        }
    }
    weak var overlay: ScrubOverlayView?
    /// 1.4：手指下该显示哪一张备好的画面（它的时间）。画面是压缩着的，解开要几毫秒，解好了马上换上。
    private var wantedTime: Double?
    /// 播放器自己的画面停在哪（没盖东西时，屏幕上就是它）。
    private var playerTime: Double = 0
    /// 现在盖在画面上的那张的时间（nil：没盖）。
    private(set) var overlayTime: Double?
    /// 最后一次盖上的那张的时间（界面测试用，拿掉后也不清）。
    private(set) var lastOverlayTime: Double?
    /// 正等着拿掉盖着的画面；又盖上新的就不拿了。
    private var hideToken = 0
    /// 界面测试让盖着的画面留在屏幕上时调用（把下面的播放器画面藏起来，截图里只有盖着的画面）。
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

    /// 1.4：手指刚按下、还没开始拖：先把当前位置前后几张解开，一拖就能换。
    func fingerDown() {
        guard !isScrubbing else { return }
        frameCache?.fingerDown()
        frameCache?.open(at: currentTime, velocity: 0)
    }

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
        stats = ScrubStats(
            began: CACurrentMediaTime(),
            position: position,
            frameDuration: core.frameDuration,
            readyFrames: frameCache?.frameCount ?? 0
        )
        lastTarget = position
        playerTime = position
        wantedTime = nil
        core.start(source: source, from: position)
        frameCache?.scrubbingBegan(at: position)
        frameCache?.open(at: position, velocity: 0)
        let link = CADisplayLink(target: self, selector: #selector(step))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    func scrub(to time: Double) {
        guard isScrubbing else { return }
        pendingTime = time
        let now = CACurrentMediaTime()
        stats.fingerMoved(to: time, at: now)
        core.scrub(to: time, at: now)
        frameCache?.anchorMoved(to: time)
    }

    /// 结束拖动并精确落到 `time`；`time` 为 nil 表示放弃，不再跳。
    func endScrubbing(at time: Double?) {
        guard isScrubbing else { return }
        isScrubbing = false
        displayLink?.invalidate()
        displayLink = nil
        landingStart = CACurrentMediaTime()
        let wasShowingPictures = core.showingCache
        stats.end(at: landingStart ?? 0)
        if let command = core.finish(at: time) {
            pendingTime = command.time
            // 松手的那一刻手指下的画面可能还没解好：播放器跳过来之前先换上它，不停在旧的一张
            wantedTime = wasShowingPictures ? frameCache?.nearestTime(to: command.time) : nil
            if wantedTime != nil {
                frameCache?.open(at: command.time, velocity: 0)
                showNearest()
            }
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
        let now = CACurrentMediaTime()
        let cache = frameCache
        let lookup: ((Double) -> Double?)? = cache.map { cache in { cache.nearestTime(to: $0) } }
        switch core.action(at: now, seekInFlight: seekInFlight, cache: lookup) {
        case let .seek(command):
            wantedTime = nil
            send(command)
        case let .showCached(time):
            wantedTime = time
            cache?.open(at: core.target, velocity: core.velocity(at: now))
            showNearest()
        case nil:
            break
        }
    }

    /// 解开了的画面里，有比屏幕上更靠近手指的，就换上。手指动一下、又解好一张时都会来看一眼。
    private func showNearest() {
        guard let wantedTime, let overlay,
              let picture = frameCache?.openedPicture(near: wantedTime, shown: overlayTime ?? playerTime)
        else { return }
        hideToken += 1
        overlay.show(picture.buffer)
        overlayTime = picture.time
        lastOverlayTime = picture.time
        cachedFrameCount += 1
        if isScrubbing {
            stats.changed(to: picture.time, at: CACurrentMediaTime(), prepared: true)
        }
    }

    /// 播放器跳好了，拿掉盖着的画面。晚两次屏幕刷新再拿：万一播放器的新画面还差一点才上屏，不会闪一下旧画面。
    private func hideOverlaySoon() {
        wantedTime = nil
        guard overlayTime != nil else { return }
        hideToken += 1
        let token = hideToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.034) { [weak self] in
            guard let self, self.hideToken == token else { return }
            self.hideOverlay()
        }
    }

    private func hideOverlay() {
        wantedTime = nil
        guard overlayTime != nil else { return }
        hideToken += 1
        overlayTime = nil
        #if DEBUG
        // 界面测试：松手后让盖着的画面留在屏幕上，盖住播放器画面，好截图看它对不对（正式安装包里没有）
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
        frameCache?.playerSeekStarted()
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
        if finished {
            // 关键帧跳转停在附近的关键帧上，不是手指指的地方
            let landed = player.currentTime().seconds
            playerTime = sentExact || !landed.isFinite ? lastTarget : landed
        }
        if sentWhileScrubbing, finished {
            let now = CACurrentMediaTime()
            stats.seekDone(seconds: now - sentAt, exact: sentExact, backward: sentBackward)
            if isScrubbing, !core.showingCache {
                stats.changed(to: playerTime, at: now, prepared: false)
            }
        }
        // 播放器已经画出跳到的那一帧：盖着的画面可以拿掉了（手指又动起来、接着用备好的画面时不拿）
        if queued == nil, !core.showingCache {
            hideOverlaySoon()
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
        // 1.3.3：播放器不再跳了，后台可以接着备画面
        if !seekInFlight {
            frameCache?.playerSeekEnded()
        }
    }
}

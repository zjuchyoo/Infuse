import AVFoundation
import QuartzCore

/// 把拖动规则（Core 里的 ScrubCore）接到 AVPlayer 上：
/// - 拖动期间跟着屏幕刷新走（最高 120Hz），每帧最多跳一次；
/// - 上一次跳转没完成就先不发，完成后直接追最新位置（Apple QA1820 的 chase-time 做法），
///   这样每次跳转都能真正把画面画出来，而不是一直被新的跳转打断；
/// - 双击、±10 秒按钮、增亮后刷新画面这些单次跳转也走这里，同样只追最新目标。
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
        resumeAfterScrub = player.rate != 0
        if resumeAfterScrub { player.pause() }
        queued = nil
        core.start(source: source)
        let link = CADisplayLink(target: self, selector: #selector(step))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    func scrub(to time: Double) {
        guard isScrubbing else { return }
        pendingTime = time
        core.scrub(to: time, at: CACurrentMediaTime())
    }

    /// 结束拖动并精确落到 `time`；`time` 为 nil 表示放弃，不再跳。
    func endScrubbing(at time: Double?) {
        guard isScrubbing else { return }
        isScrubbing = false
        displayLink?.invalidate()
        displayLink = nil
        if let command = core.finish(at: time) {
            pendingTime = command.time
            send(command)
        } else if !seekInFlight {
            pendingTime = nil
        }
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
        if let command = core.frame(at: CACurrentMediaTime(), seekInFlight: seekInFlight) {
            send(command)
        }
    }

    private func send(_ command: SeekCommand) {
        generation += 1
        let id = generation
        seekInFlight = true
        sentAt = CACurrentMediaTime()
        sentExact = command.exact
        if command.exact {
            exactSeekCount += 1
        } else {
            keyFrameSeekCount += 1
        }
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
        if let next = queued {
            queued = nil
            send(next)
        } else if isScrubbing {
            // 不等下一次屏幕刷新：上一跳一完成就马上追手指最新的位置
            step()
        } else {
            pendingTime = nil
        }
    }
}

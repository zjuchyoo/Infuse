import AVFoundation
import QuartzCore

/// 备好的画面放在这里（1.5 从 ScrubFrameCache 里分出来）。
///
/// 先备哪里、用多大力气、内存满了扔哪些，都由 Core 的 ScrubPlanner 定（有自动测试）；解码交给 ScrubFiller；画面自己存着。
/// 不碰界面：什么时候能备、内存紧张、调亮这些由 ScrubFrameCache 管。云端 Mac 上的底层试验（tools/scrub-lab）直接用它来测，
/// 测到的就是 App 里跑的这一份。
///
/// 只在主线程用。
final class ScrubShelf {
    private(set) var planner: ScrubPlanner
    let packer: PicturePacker
    private(set) var filler: ScrubFiller?
    private var pictures: [Int: ScrubPicture] = [:]
    /// 每次清空加一：清空之前发出的任务送回来的画面不要
    private(set) var generation = 0

    /// 现在能不能备（刚打开、切到后台、小窗时先不备）。改了以后要调一次 `plan()`。
    var isOpen = false
    /// 开始了一趟（结果是 nil）、做完了一趟：底层试验里看经过用
    var onJob: ((ScrubPlanner.Job, ScrubErrandEnding?) -> Void)?

    /// 前后 60 秒的连着几趟都解不了：这个视频就不备了
    private var failures = 0
    private static let tries = 4
    /// 刚解不了：可能只是解码器一时用不了，过了这时候再试
    private var holdUntil = 0.0
    private var hasMeasured = false

    private var fingerMovedAt = 0.0
    private var watchesForRest = false
    /// 手指这么久没有新动静，就算停下了（秒）
    private static let restDelay = 0.25

    init(packer: PicturePacker) {
        self.packer = packer
        planner = ScrubPlanner(duration: 0, budget: .init(
            nearby: packer.recipe.nearby, overview: packer.recipe.overview, bytesPerPicture: packer.recipe.bytesPerPicture
        ))
    }

    deinit {
        filler?.stop()
    }

    private var now: Double { CACurrentMediaTime() }

    /// 片子多长知道了。之前告诉过的（在不在播、放到哪、关键帧间隔）都带过来。
    func setDuration(_ duration: Double) {
        var fresh = ScrubPlanner(duration: duration, budget: planner.budget)
        fresh.frameDuration = planner.frameDuration
        fresh.keyFrameInterval = planner.keyFrameInterval
        fresh.savePower = planner.savePower
        fresh.onlyNearby = planner.onlyNearby
        fresh.playerChanged(isPlaying: planner.isPlaying, isBuffering: planner.isBuffering, at: now)
        fresh.moved(to: planner.anchor)
        planner = fresh
    }

    /// 知道怎么解这个片子了：顺便看目录，把整部片子的关键帧都找出来。
    func attach(_ filler: ScrubFiller) {
        self.filler = filler
        planner.reachesKeyFrames = filler.reachesKeyFrames
        filler.listKeyFrames { [weak self] times in
            guard let self else { return }
            planner.setKeyFrames(times)
            plan()
        }
    }

    /// 片子在网络硬盘上：不备整部片子那套。要在 `attach` 之前说。
    func setOnlyNearby(_ on: Bool) { planner.onlyNearby = on }

    /// 视频一帧的时长、关键帧间隔（秒）。
    func setFrameDuration(_ seconds: Double) { planner.frameDuration = seconds }
    func setKeyFrameInterval(_ seconds: Double) { planner.keyFrameInterval = seconds }

    // MARK: - 外面告诉它的事

    func playerChanged(isPlaying: Bool, isBuffering: Bool) {
        guard isPlaying != planner.isPlaying || isBuffering != planner.isBuffering else { return }
        planner.playerChanged(isPlaying: isPlaying, isBuffering: isBuffering, at: now)
        plan()
        paceAfterBreather()
    }

    /// 播放着往前走了（每秒 30 次）。
    func played(to position: Double) {
        guard planner.isPlaying, planner.source == nil, planner.seeking == .none, position.isFinite else { return }
        planner.moved(to: position)
        // 离上次安排走了半秒才重新看一眼，平时不费力气。正在备的时候也要看：那一段可能已经播过去了；
        // 也可能因为跟不上正停着，到时间该再试了
        if abs(position - planner.lastPlanned) >= 0.5 {
            plan(slack: ScrubPrefetch.slackWhilePlaying(keyFrameInterval: planner.keyFrameInterval))
        } else {
            refreshPace()
        }
    }

    /// 播放中每半秒说一次：最近每秒放出来几张、片子本来每秒几张（见 ScrubPlanner.playbackSeen）。
    func playbackSeen(rate: Double, nominal: Double) {
        planner.playbackSeen(rate: rate, nominal: nominal, at: now)
    }

    /// 跳到别处了。
    func moved(to position: Double) {
        planner.moved(to: position)
        plan()
    }

    /// 手指刚按下，还没开始拖。
    func fingerDown() {
        planner.fingerDown()
        watchForRest()
        plan()
    }

    func scrubbingBegan(at position: Double, source: ScrubSource) {
        planner.scrubbingBegan(at: position, source: source)
        watchForRest()
        plan()
    }

    /// `speed`：手指每秒走多少秒片子，往回是负的。
    func fingerMoved(to position: Double, speed: Double) {
        guard position.isFinite else { return }
        planner.fingerMoved(to: position, speed: speed)
        watchForRest()
        plan()
    }

    /// 每次屏幕刷新都说一下手指现在多快：手指一停，马上回头备它停的地方，不等下一次移动。
    func fingerSpeed(_ speed: Double) {
        if speed != planner.speed, planner.fingerSlowed(to: speed) { plan() }
    }

    func scrubbingEnded(at position: Double?) {
        planner.scrubbingEnded(at: position)
        plan()
    }

    func seekStarted(exact: Bool) {
        planner.seekStarted(exact: exact)
        // 跳关键帧时，后台趁机备整部片子的关键帧；精确跳转就让开
        if exact { refreshPace() } else { plan() }
    }

    func seekEnded() {
        guard planner.seeking != .none else { return }
        planner.seekEnded(at: now)
        plan()
        paceAfterBreather()
    }

    func setSavePower(_ on: Bool) {
        planner.savePower = on
        plan()
    }

    /// 长按 2 倍速 / 松开。
    func setSpedUp(_ on: Bool) {
        planner.speedChanged(isSpedUp: on, at: now)
        plan()
        paceAfterBreather()
    }

    /// 刚跳完、刚开始放，先让播放器缓口气；过了那一会儿，该赶的赶起来。
    private func paceAfterBreather() {
        DispatchQueue.main.asyncAfter(deadline: .now() + ScrubPlanner.breather + 0.01) { [weak self] in
            self?.refreshPace()
        }
    }

    private func watchForRest() {
        fingerMovedAt = now
        guard !watchesForRest else { return }
        watchesForRest = true
        checkRest(after: Self.restDelay)
    }

    private func checkRest(after delay: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            guard planner.fingerMoving else {
                watchesForRest = false
                return
            }
            let left = fingerMovedAt + Self.restDelay - now
            if left > 0.002 {
                checkRest(after: left)
            } else {
                watchesForRest = false
                planner.fingerRested()
                plan()
            }
        }
    }

    // MARK: - 拿

    /// 手指在 `time`，该显示哪一张。
    func prepared(at time: Double) -> ScrubPrepared? {
        planner.prepared(at: time)
    }

    /// 手指在 `time`、每秒走 `velocity` 秒片子：先解开哪几张。
    func wishes(at time: Double, velocity: Double) -> [ScrubViewer.Wish] {
        planner.wishes(at: time, velocity: velocity).compactMap { wish in
            pictures[wish.id].map { ScrubViewer.Wish(id: wish.id, time: wish.time, picture: $0) }
        }
    }

    func picture(id: Int) -> ScrubPicture? { pictures[id] }

    /// 片子每走一帧要多久（秒，解、缩小、压缩都算上）；还没量过是 nil。
    var decodingCost: Double? { hasMeasured ? planner.fineCost : nil }

    // MARK: - 存、扔

    /// 播放、拖动时从播放器抄来的一张。
    func capture(_ picture: TimedPicture) {
        store([picture], forOverview: false, captured: true)
    }

    private func store(_ batch: [TimedPicture], forOverview: Bool, captured: Bool = false) {
        for item in batch {
            let (id, dropped) = planner.store(
                time: item.time, bytes: item.picture.byteCount, forOverview: forOverview, captured: captured
            )
            if let id { pictures[id] = item.picture }
            for old in dropped { pictures[old] = nil }
        }
        if packer.usesPlainPictures {
            for old in planner.usePlainPictures(bytesPerPicture: PicturePacker.plainBytes) { pictures[old] = nil }
        }
    }

    /// 这一张解不开：扔掉，以后这里当作没备好（让播放器跳）。
    func remove(id: Int) {
        planner.remove(id: id)
        pictures[id] = nil
    }

    /// 全部扔掉（切到后台、小窗时）。
    func clear() {
        generation += 1
        stopJob()
        failures = 0
        holdUntil = 0
        planner.clear()
        pictures.removeAll()
    }

    /// 内存紧张：全部扔掉，以后只用一半。
    func halveBudget() {
        clear()
        planner.halveBudget()
    }

    /// 解码器、编码器也放掉，下次用时重新建。
    func release() {
        filler?.release()
    }

    // MARK: - 安排

    /// `slack`：见 ScrubPlanner.plan。
    func plan(slack: Double? = nil) {
        guard let filler, isOpen, failures < Self.tries else {
            stopJob()
            return
        }
        guard now >= holdUntil else { return }
        switch planner.plan(at: now, slack: slack) {
        case .nothing:
            break
        case .stop:
            filler.stop()
        case let .start(job):
            start(job, with: filler)
        }
        refreshPace()
    }

    private func refreshPace() {
        if let pace = planner.currentPace(at: now) { filler?.setPace(pace) }
    }

    /// 叫停手上这一趟。它真正退出后（`finished`）再开下一趟，同一时间最多一趟在解。
    private func stopJob() {
        if planner.stopJob() { filler?.stop() }
    }

    private func start(_ job: ScrubPlanner.Job, with filler: ScrubFiller) {
        let work: ScrubFiller.Work
        var forOverview = true
        switch job.errand {
        case let .nearby(range, coarse):
            var existing = planner.nearby
            if coarse { existing.spacing = max(existing.spacing, ScrubPlanner.coarseSpacing) }
            // 头一遍隔十来帧才要一张，手指等着用：两张就交
            work = .stretch(ScrubFiller.Stretch(
                range: range, keep: planner.keep, existing: existing,
                half: coarse ? ScrubPlanner.coarseHalf : nil, batch: coarse ? 2 : PicturePacker.batch
            ))
            forOverview = false
        case let .between(range):
            work = .stretch(ScrubFiller.Stretch(
                range: range, keep: 0...max(planner.duration, range.upperBound), existing: planner.overview.index
            ))
        case let .keyFrames(times):
            work = .keyFrames(times)
        }
        let id = job.id
        let token = generation
        onJob?(job, nil)
        filler.setPace(planner.pace(for: job.errand, at: now))
        filler.start(
            work,
            urgent: !planner.isPlaying,
            began: { [weak self] span in
                self?.planner.began(id, span: span)
            },
            deliver: { [weak self] batch in
                guard let self, token == generation else { return }
                store(batch, forOverview: forOverview)
            },
            finish: { [weak self] ending, report in
                self?.finished(id, ending, report, token: token)
            }
        )
    }

    private func finished(_ id: Int, _ ending: ScrubErrandEnding, _ report: ScrubFiller.Report, token: Int) {
        if let skippable = report.skippable { planner.skippable = skippable }
        if let filler { planner.reachesKeyFrames = filler.reachesKeyFrames }
        // 清空过（切到后台、内存紧张）：这一趟的结果不作数
        let counts = token == generation
        guard let job = planner.finished(id, ending, cost: report.cost, counts: counts, at: now) else { return }
        onJob?(job, ending)
        if case .nearby(_, coarse: false) = job.errand, report.cost != nil { hasMeasured = true }
        if counts {
            if ending == .failed {
                if case .nearby = job.errand {
                    failures += 1
                    if failures == Self.tries { NSLog("Nyx：这个视频备不了画面，拖动时全靠播放器跳") }
                }
                // 可能只是解码器一时用不了：隔半秒再试
                holdUntil = now + 0.5
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.51) { [weak self] in self?.plan() }
                return
            }
            if case .done = ending, case .nearby = job.errand { failures = 0 }
        }
        plan()
    }

    // MARK: - 给界面、测试看的数字

    /// 前后 60 秒那套备好了几张、一共占多少内存（字节）。
    var frameCount: Int { planner.nearby.count }
    var byteCount: Int { planner.byteCount }
    /// 手上没有活，也没有要接着做的。
    var isIdle: Bool { planner.job == nil }
}

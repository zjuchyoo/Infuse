import Foundation

// 左右滑、拖进度条的模拟（开发用，不会打进安装包）。跑法：tools/scrub-sim/run.sh
//
// 真机上每改一次都要用户重新签名安装，云端的模拟器又没有视频芯片，看不出真机的快慢。这里把手指、屏幕刷新、播放器、
// 后台备画面、解开画面都按虚拟时间走一遍，快慢用用户手机上量到的数字（2026-12-25：压一张 1.0～1.5 毫秒、解开一张 3.2 毫秒、
// 松手后 68～100 毫秒停好）。播放器、后台、解开小图三家抢同一块解码芯片，先来先用。
//
// 新规则直接用 Core 里的 ScrubPlanner / ScrubFillRhythm / ScrubCore / ScrubStats，App 里用的就是它们；
// 1.4 的规则抄了一份在 Shelf14 里，好在同样的条件下比。App 里真正干活的几层（ScrubFiller、ScrubViewer、ScrubDriver）
// 是照着搬过来的，改了它们这里也要跟着改。
//
// 解一张原片要多久是估的（用户手机上没有量），所以快、慢两种都算。结果只用来比较几种改法哪种好，不等于真机的数字。

// MARK: 虚拟时间
final class World {
    var now = 0.0
    private var heap: [(t: Double, n: Int, f: () -> Void)] = []
    private var n = 0
    func after(_ d: Double, _ f: @escaping () -> Void) {
        n += 1
        heap.append((now + max(d, 0), n, f))
        var i = heap.count - 1
        while i > 0 {
            let p = (i - 1) / 2
            if (heap[i].t, heap[i].n) < (heap[p].t, heap[p].n) { heap.swapAt(i, p); i = p } else { break }
        }
    }
    func run(until end: Double) {
        while let top = heap.first, top.t <= end {
            let last = heap.removeLast()
            if !heap.isEmpty {
                heap[0] = last
                var i = 0
                while true {
                    var m = i
                    for c in [2 * i + 1, 2 * i + 2] where c < heap.count && (heap[c].t, heap[c].n) < (heap[m].t, heap[m].n) { m = c }
                    if m == i { break }
                    heap.swapAt(i, m); i = m
                }
            }
            now = max(now, top.t)
            top.f()
        }
        now = max(now, end)
    }
}
/// 解码芯片：一次解一张，先来先解。
final class Chip {
    let w: World
    private var free = 0.0
    init(_ w: World) { self.w = w }
    func decode(_ cost: Double, _ done: @escaping () -> Void) {
        free = max(free, w.now) + cost
        w.after(free - w.now, done)
    }
}

struct Film { var duration = 1200.0, fps = 30.0, gop = 5.0, skippable = 0.5 // 没有别的画面靠它的帧占多少（B 帧）
    var keyFrames: [Double] { stride(from: 0, to: duration, by: gop).map { $0 } }
}
struct Device {
    var decode = 0.001        // 芯片解一张原片
    var pack = 0.0012         // 缩小、压一张（和解码同时进行）
    var open = 0.0032         // 解开一张小图，其中芯片占 `openChip`
    var openChip = 0.0015
    var seekBase = 0.025      // 播放器跳一次的起步
    var flush = 0.010         // 1.4：每次「都交出来」多等的
    var setup = 0.012         // 开一段的准备
    var single = 0.002        // 单独读一个关键帧
    var keyDecode = 2.0       // 关键帧比平均一帧难解多少倍
    var bytes = 48_000
    /// 没有编解码芯片的机器：压一张要几十毫秒（2026-12-25 云端模拟器上量的：走一帧 5～35 毫秒，跳一次关键帧 35 毫秒）
    static let slow = Device(decode: 0.006, pack: 0.03, open: 0.009, openChip: 0.005, flush: 0.02, setup: 0.03, single: 0.004)
}
struct Budget { static let all = 260 << 20, overview = 60 << 20 }

// MARK: 照搬 ScrubFiller
enum End { case done(ClosedRange<Double>), stopped, tooSlow }
final class Filler {
    let w: World, film: Film, dev: Device, chip: Chip, old: Bool
    var pace = ScrubFillPace.full
    private var token = 0
    private var active = false
    private var wake: (() -> Void)?      // 停着、歇着、等芯片时：情况变了就接着走
    private var finishStopped: (() -> Void)?
    var rhythm: ScrubFillRhythm
    init(_ w: World, _ f: Film, _ d: Device, _ c: Chip, old: Bool) {
        self.w = w; film = f; dev = d; chip = c; self.old = old
        rhythm = ScrubFillRhythm(frameDuration: 1 / f.fps)
    }
    func setPace(_ p: ScrubFillPace) {
        guard p != pace else { return }
        pace = p
        poke()
    }
    private func poke() { if let f = wake { wake = nil; w.after(0, f) } }
    func stop() {
        guard active else { return }
        token += 1; active = false; wake = nil
        let f = finishStopped; finishStopped = nil
        w.after(0.004) { f?() }
    }
    /// 一张一张往下解：`next` 给出下一张（时间、要不要、读它要多久），没有了返回 nil
    private func pump(_ me: Int, read: Double, decode: Double, group: Int = 8, next: @escaping () -> (Double, Bool, Bool)?, deliver: @escaping ([Double]) -> Void, done: @escaping (End, Double?) -> Void, enough: Int = 30) {
        var walked = 0, spent = 0.0
        let done: (End) -> Void = { done($0, walked >= enough ? spent / Double(walked) : nil) }
        var inFlight = 0, finished: [(Double, Bool)] = [], packed: [Double] = [], over = false
        var last = w.now, batch = 0, batchBusy = 0.0
        var keepUp = ScrubKeepUp(frameDuration: 1 / film.fps)
        func flush() { if !packed.isEmpty { deliver(packed); packed = [] } }
        func loop() {
            guard me == token else { return }
            if let f = finished.first {
                finished.removeFirst()
                w.after(f.1 ? dev.pack : 0) { guard me == self.token else { return }; if f.1 { packed.append(f.0); if packed.count >= group { flush() } }; loop() }
                return
            }
            if over {
                if inFlight == 0 { flush(); done(.done(0...0)) } else { wake = loop }
                return
            }
            if pace == .paused { flush(); wake = { self.w.after(0) { last = self.w.now; loop() } }; return }
            // 1.4：解 4 张、都交出来、再歇
            if old, pace.takesRests, batch >= 4 {
                if inFlight > 0 { wake = loop; return }
                let busy = w.now - batchBusy + dev.flush
                let rest = Old.rest(afterBusy: busy, pictures: batch, frameDuration: 1 / film.fps)
                let along = pace == .alongside(hurry: false), count = batch
                batch = 0
                w.after(dev.flush) { guard me == self.token else { return }; flush(); self.nap(me, rest) { batchBusy = self.w.now
                    if along, !keepUp.keepsUp(pictures: count, seconds: busy + rest) { self.active = false; done(.tooSlow); return }
                    loop() } }
                return
            }
            if inFlight >= (pace.atHand ?? 5) { wake = loop; return }
            guard let (t, wanted, skip) = next() else { over = true; loop(); return }
            if batch == 0 { batchBusy = w.now }
            batch += 1
            if !skip {
                inFlight += 1
                w.after(read) { self.chip.decode(decode) { guard me == self.token else { return }; inFlight -= 1; finished.append((t, wanted)); self.poke() } }
            }
            walked += 1; spent += w.now - last
            if !old {
                let rested = rhythm.worked(seconds: w.now - last, hurry: pace.hurries)
                last = w.now
                if let r = rested, pace.takesRests {
                    let along: Bool = if case .alongside = pace { true } else { false }
                    nap(me, r.rest) { last = self.w.now
                        if along, !keepUp.keepsUp(pictures: r.pictures, seconds: r.busy + r.rest) { self.active = false; flush(); done(.tooSlow); return }
                        loop() }
                    return
                }
            }
            w.after(read) { loop() }
        }
        loop()
    }
    private func nap(_ me: Int, _ rest: Double, _ then: @escaping () -> Void) {
        var fired = false
        let go = { [self] in guard !fired, me == token else { return }; fired = true; wake = nil; then() }
        wake = { [self] in if pace.takesRests { wake = nil; nap(me, rest, then); fired = true } else { go() } }
        w.after(rest, go)
    }
    /// 一段：从关键帧解到下一个关键帧
    func start(range: ClosedRange<Double>, keep: ClosedRange<Double>, wants existing: ScrubFrameIndex, half: Double? = nil,
               began: @escaping (ClosedRange<Double>) -> Void, deliver: @escaping ([Double]) -> Void, finish: @escaping (End, Double?) -> Void) {
        token += 1; active = true
        let me = token
        finishStopped = { finish(.stopped, nil) }
        let key = ((range.lowerBound + 0.001) / film.gop).rounded(.down) * film.gop
        let close = min((range.upperBound / film.gop).rounded(.up) * film.gop, film.duration)
        let hardEnd = range.lowerBound + 22
        let spanStart = min(max(key, keep.lowerBound), range.lowerBound)
        let spanEnd = max(min(close, min(hardEnd, keep.upperBound)), range.upperBound)
        var planned = existing
        let lastMissing = max(existing.uncovered(in: range.lowerBound...max(spanEnd, range.upperBound), half: half).last?.upperBound ?? 0, range.upperBound)
        var frame = Int((key * film.fps).rounded()), already = 0
        w.after(dev.setup) { [self] in
            guard me == token else { return }
            began(spanStart...spanEnd)
            pump(me, read: 0.00005, decode: dev.decode, group: half == nil ? 8 : 2, next: { [self] in
                let t = Double(frame) / film.fps
                if t >= close - 1e-6 || t > hardEnd || t >= film.duration { return nil }
                let wanted = keep.contains(t) && planned.insert(time: t, id: 0)
                if t > lastMissing + 0.5 { already = wanted ? 0 : already + 1; if already >= 24 { return nil } }
                frame += 1
                return (t, wanted, !wanted && Double(frame % 10) < film.skippable * 10)
            }, deliver: deliver, done: { [self] end, cost in
                active = false; finishStopped = nil
                if case .done = end { finish(.done(spanStart...max(min(spanEnd, close), spanStart)), cost) } else { finish(end, cost) }
            })
        }
    }
    /// 几个关键帧，一张一张单独读
    func start(keyFrames: [Double], deliver: @escaping ([Double]) -> Void, finish: @escaping (End, Double?) -> Void) {
        token += 1; active = true
        let me = token
        finishStopped = { finish(.stopped, nil) }
        var n = 0
        pump(me, read: dev.single, decode: dev.decode * dev.keyDecode, group: 4, next: { guard n < keyFrames.count else { return nil }; n += 1; return (keyFrames[n - 1], true, false) },
             deliver: deliver, done: { [self] end, cost in active = false; finishStopped = nil; finish(end, cost) }, enough: 4)
    }
}

// MARK: 备好的画面
protocol Shelf: AnyObject {
    func prepared(_ t: Double) -> ScrubPrepared?
    func wishes(_ t: Double, _ v: Double) -> [(id: Int, time: Double)]
    func ready(_ t: Double) -> (behind: Double, ahead: Double)
    var bytes: Int { get }
    func played(to p: Double)
    func playing(_ on: Bool)
    func fingerDown()
    func began(_ p: Double, _ source: ScrubSource)
    func moved(_ p: Double, _ v: Double)
    func speed(_ v: Double)
    func ended(_ p: Double)
    func landed(_ p: Double)
    func seekStarted(exact: Bool)
    func seekEnded()
}

/// 1.5：安排全在 ScrubPlanner（照搬 App 的 ScrubFrameCache）
final class Shelf15: Shelf {
    let w: World, film: Film, dev: Device, filler: Filler
    var plan: ScrubPlanner
    private var restToken = 0, seeking = false, scrubbing = false
    init(_ w: World, _ f: Film, _ d: Device, _ c: Chip, at p: Double, overview: Bool) {
        self.w = w; film = f; dev = d; filler = Filler(w, f, d, c, old: false)
        plan = ScrubPlanner(duration: f.duration, budget: .init(nearby: Budget.all - Budget.overview, overview: Budget.overview, bytesPerPicture: 48_000))
        plan.frameDuration = 1 / f.fps
        plan.keyFrameInterval = f.gop
        plan.moved(to: p)
        if overview { w.after(0.3) { [self] in plan.setKeyFrames(f.keyFrames); go() } }
    }
    func go(slack: Double = 3) {
        switch plan.plan(at: w.now, slack: slack) {
        case .nothing: break
        case .stop: filler.stop()
        case let .start(job): start(job)
        }
        if let pace = plan.currentPace(at: w.now) { filler.setPace(pace) }
    }
    func start(_ job: ScrubPlanner.Job) {
        filler.setPace(plan.pace(for: job.errand, at: w.now))
        let finish: (End, Double?) -> Void = { [self] end, cost in
            plan.skippable = film.skippable
            switch end {
            case let .done(tried): plan.finished(job.id, .done(tried: tried), cost: cost, at: w.now)
            case .stopped: plan.finished(job.id, .stopped, cost: cost, at: w.now)
            case .tooSlow: plan.finished(job.id, .tooSlow, cost: cost, at: w.now)
            }
            go()
        }
        switch job.errand {
        case let .nearby(range, coarse):
            var wants = plan.nearby
            if coarse { wants.spacing = ScrubPlanner.coarseSpacing }
            filler.start(range: range, keep: plan.keep, wants: wants, half: coarse ? ScrubPlanner.coarseHalf : nil, began: { [self] in plan.began(job.id, span: $0) },
                         deliver: { [self] in for t in $0 { _ = plan.store(time: t, bytes: dev.bytes) } }, finish: finish)
        case let .between(range):
            filler.start(range: range, keep: 0...film.duration, wants: plan.overview.index, began: { [self] in plan.began(job.id, span: $0) },
                         deliver: { [self] in for t in $0 { _ = plan.store(time: t, bytes: dev.bytes, forOverview: true) } }, finish: finish)
        case let .keyFrames(times):
            filler.start(keyFrames: times, deliver: { [self] in for t in $0 { _ = plan.store(time: t, bytes: dev.bytes, forOverview: true) } }, finish: finish)
        }
    }
    func prepared(_ t: Double) -> ScrubPrepared? { plan.prepared(at: t) }
    func wishes(_ t: Double, _ v: Double) -> [(id: Int, time: Double)] { plan.wishes(at: t, velocity: v) }
    func ready(_ t: Double) -> (behind: Double, ahead: Double) { plan.ready(around: t) }
    var bytes: Int { plan.byteCount }
    func played(to p: Double) {
        guard !scrubbing, !seeking else { return }
        plan.moved(to: p)
        if abs(p - plan.lastPlanned) >= 0.5 { go(slack: ScrubPrefetch.slackWhilePlaying(keyFrameInterval: film.gop)) }
        else if let pace = plan.currentPace(at: w.now) { filler.setPace(pace) }
    }
    func playing(_ on: Bool) { plan.playerChanged(isPlaying: on, isBuffering: false, at: w.now); go() }
    private func rest() { restToken += 1; let t = restToken; w.after(0.25) { [self] in if t == restToken { plan.fingerRested(); go() } } }
    func fingerDown() { plan.fingerDown(); rest(); go() }
    func began(_ p: Double, _ s: ScrubSource) { scrubbing = true; plan.scrubbingBegan(at: p, source: s); rest(); go() }
    func moved(_ p: Double, _ v: Double) { plan.fingerMoved(to: p, speed: v); rest(); go() }
    func speed(_ v: Double) { if v != plan.speed, plan.fingerSlowed(to: v) { go() } }
    func ended(_ p: Double) { scrubbing = false; restToken += 1; plan.scrubbingEnded(at: p); go() }
    func landed(_ p: Double) { plan.moved(to: p); go() }
    func seekStarted(exact: Bool) { seeking = true; plan.seekStarted(exact: exact); if let pace = plan.currentPace(at: w.now) { filler.setPace(pace) }; if !exact { go() } }
    func seekEnded() { guard seeking else { return }; seeking = false; plan.seekEnded(at: w.now); go()
        w.after(ScrubPlanner.breather + 0.001) { [self] in if let pace = plan.currentPace(at: w.now) { filler.setPace(pace) } } }
}

/// 1.4 的规则
enum Old {
    static let comfortable = 15.0
    static func pace(isPlaying: Bool, seeking: Bool, moving: Bool, ready: Double, slow: Bool) -> ScrubFillPace {
        if seeking { return .paused }
        if moving { return ready > 0 && ready < comfortable ? .gentle(hurry: false) : .paused }
        if isPlaying { return slow ? .paused : .alongside(hurry: false) }
        return .full
    }
    static func rest(afterBusy busy: Double, pictures: Int, frameDuration: Double) -> Double {
        let share = min(max(0.6 - busy / Double(pictures) / frameDuration, 0.15), 0.5)
        return min(busy * (1 / share - 1), 0.5)
    }
}
final class Shelf14: Shelf {
    let w: World, film: Film, dev: Device, filler: Filler
    var index = ScrubFrameIndex(), nextID = 0
    var anchor = 0.0, heading = ScrubHeading.none
    var isPlaying = false, scrubbing = false, moving = false, seeking = false
    var restToken = 0, reachCap = ScrubPrefetch.fullReach, lastPlanned = 0.0
    var attempted: [ClosedRange<Double>] = [], retryAt = 0.0, fellBehind = 0
    struct Job { let id: Int; var span: ClosedRange<Double>; var stopping = false; var evicted = false }
    var job: Job?, jobs = 0
    init(_ w: World, _ f: Film, _ d: Device, _ c: Chip, at p: Double) {
        self.w = w; film = f; dev = d; filler = Filler(w, f, d, c, old: true)
        index.frameDuration = 1 / f.fps
        anchor = p
    }
    var bytes: Int { index.byteCount }
    var reach: Double {
        let bytes = index.count >= 50 ? index.byteCount / index.count : 48_000
        return min(reachCap, ScrubPrefetch.reach(budget: Budget.all, bytesPerPicture: bytes, picturesPerSecond: min(1 / index.spacing, film.fps)))
    }
    var chunk: Double { ScrubPrefetch.chunkLength(keyFrameInterval: film.gop) }
    @discardableResult func updatePace() -> ScrubFillPace {
        let ready = moving ? index.ready(from: anchor, forward: heading != .backward, limit: Old.comfortable) : 0
        let pace = Old.pace(isPlaying: isPlaying, seeking: seeking, moving: moving, ready: ready, slow: w.now < retryAt)
        filler.setPace(pace)
        return pace
    }
    func nextRange() -> ClosedRange<Double>? {
        ScrubPrefetch.nextRange(index: index, anchor: anchor, reach: reach, chunk: ScrubPrefetch.pieceLength(keyFrameInterval: film.gop, isPlaying: isPlaying),
            duration: film.duration, heading: heading, patience: isPlaying ? min(chunk, reach / 2) : 0, skipping: attempted)
    }
    func go(slack: Double = 3) {
        lastPlanned = anchor
        let pace = updatePace()
        if let job {
            if !job.stopping {
                var useless = ScrubPrefetch.distance(from: anchor, to: job.span) > reach + 10
                if !useless, !moving, let nearest = nextRange() { useless = ScrubPrefetch.shouldSwitch(from: job.span, to: nearest, anchor: anchor, slack: slack) }
                if useless { self.job?.stopping = true; filler.stop() }
            }
            return
        }
        guard pace != .paused, let range = nextRange() else { return }
        jobs += 1
        let id = jobs, spare = reach + film.gop + chunk
        job = Job(id: id, span: range)
        filler.start(range: range, keep: max(anchor - spare, 0)...(anchor + spare), wants: index,
            began: { [self] in if job?.id == id { job?.span = $0 } }, deliver: { [self] in store($0) },
            finish: { [self] end, _ in
                guard let finished = job, finished.id == id else { return }
                job = nil
                switch end {
                case .done(let tried): if isPlaying { fellBehind = 0 }; if !finished.evicted { attempted += index.uncovered(in: tried) }
                case .tooSlow: fellBehind += 1; retryAt = w.now + ScrubKeepUp.retryAfter(times: fellBehind)
                case .stopped: break
                }
                go()
            })
    }
    func store(_ times: [Double]) {
        for t in times where index.insert(time: t, id: nextID, bytes: dev.bytes) { nextID += 1 }
        guard index.byteCount > Budget.all else { return }
        _ = index.evict(toBytes: Budget.all, around: anchor)
        job?.evicted = true
        if let a = index.entries.first, let b = index.entries.last {
            let held = max(abs(a.time - anchor), abs(b.time - anchor))
            if held < reach { reachCap = max(held * 0.9, 5) }
        }
    }
    func prepared(_ t: Double) -> ScrubPrepared? { index.picture(at: t).map { .exact($0.time) } }
    func wishes(_ t: Double, _ v: Double) -> [(id: Int, time: Double)] {
        var seen = Set<Int>()
        return ScrubLookAhead.times(target: t, velocity: v, spacing: max(index.spacing, index.frameDuration)).compactMap {
            guard let e = index.picture(at: $0), seen.insert(e.id).inserted else { return nil }
            return (e.id, e.time)
        }
    }
    func ready(_ t: Double) -> (behind: Double, ahead: Double) { (index.ready(from: t, forward: false, limit: 60), index.ready(from: t, forward: true, limit: 60)) }
    func played(to p: Double) {
        guard !scrubbing, !seeking else { return }
        anchor = p
        if abs(p - lastPlanned) >= 0.5 { go(slack: ScrubPrefetch.slackWhilePlaying(keyFrameInterval: film.gop)) }
    }
    func playing(_ on: Bool) { isPlaying = on; go() }
    private func rest() { moving = true; restToken += 1; let t = restToken; w.after(0.25) { [self] in if t == restToken { moving = false; go() } } }
    func fingerDown() { rest(); updatePace() }
    func began(_ p: Double, _ s: ScrubSource) { scrubbing = true; heading = .none; anchor = p; rest(); go() }
    func speed(_ v: Double) {}
    func moved(_ p: Double, _ v: Double) { if p != anchor { heading = p > anchor ? .forward : .backward }; anchor = p; rest(); go() }
    func ended(_ p: Double) { scrubbing = false; moving = false; heading = .none; restToken += 1; anchor = p; go() }
    func landed(_ p: Double) { anchor = p; go() }
    func seekStarted(exact: Bool) { seeking = true; updatePace() }
    func seekEnded() { guard seeking else { return }; seeking = false; go() }
}

// MARK: 照搬 ScrubViewer
final class Viewer {
    let w: World, dev: Device, chip: Chip
    private var wishes: [(id: Int, time: Double)] = [], opening: Int?, opened: [(id: Int, time: Double)] = [], working = false
    var onOpened: () -> Void = {}
    init(_ w: World, _ d: Device, _ c: Chip) { self.w = w; dev = d; chip = c }
    func want(_ list: [(id: Int, time: Double)]) {
        var missing: [(id: Int, time: Double)] = []
        for x in list where x.id != opening {
            if let i = opened.firstIndex(where: { $0.id == x.id }) { opened.append(opened.remove(at: i)) } else { missing.append(x) }
        }
        wishes = missing
        if !working, !missing.isEmpty { working = true; work() }
    }
    private func work() {
        guard !wishes.isEmpty else { working = false; opening = nil; return }
        let x = wishes.removeFirst()
        opening = x.id
        w.after(dev.open - dev.openChip) { [self] in chip.decode(dev.openChip) { [self] in
            opening = nil
            opened.append(x)
            if opened.count > 24 { opened.removeFirst() }
            onOpened()
            work()
        } }
    }
    func best(near t: Double, shown: Double) -> Double? { ScrubLookAhead.better(among: opened.map(\.time), target: t, shown: shown) }
}

// MARK: 播放器 + 照搬 ScrubDriver
final class Driver {
    let w: World, film: Film, dev: Device, chip: Chip, shelf: Shelf, viewer: Viewer
    var core = ScrubCore()
    var position = 0.0, playing = false, playingSince = 0.0, playFrom = 0.0
    var seekInFlight = false, generation = 0, sentAt = 0.0, sentExact = true, lastTarget = 0.0, seeks = 0, keySeeks = 0
    var isScrubbing = false, resume = false
    var wanted: Double?, wantedGap = 0.0, playerTime = 0.0, overlay: Double?
    var stats = ScrubStats()
    var landingStart: Double?, landing: Double?
    var linkToken = 0, playToken = 0
    /// 播放时，每一张从该解到解好最久等了多少毫秒
    var latest = 0.0
    init(_ w: World, _ f: Film, _ d: Device, _ c: Chip, _ s: Shelf, at p: Double) {
        self.w = w; film = f; dev = d; chip = c; shelf = s; viewer = Viewer(w, d, c); position = p
        core.frameDuration = 1 / f.fps
        core.keyFrameInterval = f.gop
        viewer.onOpened = { [self] in showNearest() }
        tick()
    }
    func tick() { w.after(1.0 / 30) { [self] in if playing, !isScrubbing, !seekInFlight { shelf.played(to: time) }; tick() } }
    var time: Double { playing && !seekInFlight ? min(playFrom + w.now - playingSince, film.duration) : position }
    func play() { playing = true; playFrom = position; playingSince = w.now; shelf.playing(true); playToken += 1; frames(playToken) }
    func pause() { position = time; playing = false; playToken += 1; shelf.playing(false) }
    private func frames(_ t: Int) {
        guard t == playToken, playing else { return }
        if !seekInFlight { let asked = w.now; chip.decode(dev.decode) { [self] in latest = max(latest, (w.now - asked) * 1000) } }
        w.after(1 / film.fps) { [self] in frames(t) }
    }
    func fingerDown() { shelf.fingerDown(); viewer.want(shelf.wishes(time, 0)) }
    func begin(_ source: ScrubSource) {
        isScrubbing = true; landing = nil; landingStart = nil
        resume = playing
        if playing { pause() }
        stats = ScrubStats(began: w.now, position: position, frameDuration: 1 / film.fps, readyFrames: 0)
        stats.secondsPerPoint = source == .swipe ? 60.0 / 440 : film.duration / 380
        lastTarget = position; playerTime = position; wanted = nil
        core.start(source: source, from: position)
        shelf.began(position, source)
        viewer.want(shelf.wishes(position, 0))
        linkToken += 1
        link(linkToken)
    }
    private func link(_ t: Int) { w.after(1.0 / 120) { [self] in if t == linkToken, isScrubbing { step(); link(t) } } }
    var shown: Double { overlay ?? playerTime }
    func scrub(_ t: Double) { stats.fingerMoved(to: t, at: w.now); core.scrub(to: t, at: w.now); shelf.moved(t, core.velocity(at: w.now)) }
    func end(_ t: Double) {
        isScrubbing = false
        landingStart = w.now
        let was = core.showingCache
        stats.end(at: w.now)
        if let c = core.finish(at: t) {
            wanted = was && shelf.prepared(c.time) != nil ? c.time : nil
            if wanted != nil { viewer.want(shelf.wishes(c.time, 0)); showNearest() }
            send(c)
        } else if !seekInFlight { landing = 0; landingStart = nil; overlay = nil; wanted = nil }
        shelf.ended(t)
        if resume { play() }
        resume = false
    }
    func step() {
        shelf.speed(core.liveVelocity(at: w.now))
        switch core.action(at: w.now, seekInFlight: seekInFlight, screen: shown, cache: { [self] in shelf.prepared($0) }) {
        case .seek(let c)?: wanted = nil; stats.askedPlayer(); send(c)
        case .show(let p)?:
            wanted = core.target
            wantedGap = p.gap
            switch p {
            case let .exact(t): wanted = t
            case .rough: break
            case .coming: stats.askedPlayer()
            }
            viewer.want(shelf.wishes(core.target, core.velocity(at: w.now)))
            showNearest()
            if let t = p.time, let overlay, abs(overlay - t) < 0.001 { stats.isNearest(gap: wantedGap, at: w.now) }
        case nil: break
        }
    }
    func showNearest() {
        guard let wanted, let t = viewer.best(near: wanted, shown: shown) else { return }
        overlay = t
        if isScrubbing { stats.changed(to: t, at: w.now, prepared: true, gap: wantedGap) }
    }
    /// 播放器跳一次：起步，然后从关键帧一张张解过来（芯片上最多排着 6 张）
    func seek(_ c: SeekCommand, _ done: @escaping () -> Void) {
        let key = (c.time / film.gop).rounded(.down) * film.gop
        var left = c.exact ? max(Int(((c.time - key) * film.fps).rounded()), 0) + 1 : 1
        var base = dev.seekBase
        // 往前一小步：接着上次的解码往下走
        if c.exact, c.time > lastTarget, lastTarget >= key, sentExact, seeks > 0, c.time - lastTarget < 1 { left = Int(((c.time - lastTarget) * film.fps).rounded()) + 1; base = 0.010 }
        var waiting = left
        func next() { guard left > 0 else { return }; left -= 1; chip.decode(dev.decode) { waiting -= 1; if waiting == 0 { done() } else { next() } } }
        w.after(base) { for _ in 0..<6 { next() } }
    }
    func send(_ c: SeekCommand) {
        generation += 1
        let id = generation
        if playing { position = time }
        let done: () -> Void = { [self] in
            guard id == generation else { return }
            seekInFlight = false
            if c.exact { core.recordExactSeek(duration: w.now - sentAt) } else { core.recordKeyFrameSeek(duration: w.now - sentAt) }
            playerTime = c.exact ? c.time : (c.time / film.gop).rounded(.down) * film.gop
            position = playerTime
            if playing { playFrom = position; playingSince = w.now }
            if isScrubbing, !core.showingCache { overlay = nil; stats.changed(to: playerTime, at: w.now, prepared: false, gap: c.exact ? 0 : film.gop) }
            if !core.showingCache { wanted = nil; w.after(0.034) { [self] in if wanted == nil, !core.showingCache { overlay = nil } } }
            if isScrubbing { step() } else {
                if let s = landingStart { landing = (w.now - s) * 1000; landingStart = nil }
                shelf.landed(time)
            }
            if !seekInFlight { shelf.seekEnded() }
        }
        seek(c, done)
        seekInFlight = true; sentAt = w.now; sentExact = c.exact; lastTarget = c.time; seeks += 1
        if !c.exact { keySeeks += 1 }
        shelf.seekStarted(exact: c.exact)
    }
}

// MARK: 手指
/// 一段一段的动作：（走多少秒的片子，用多久）；0 表示停着
struct Stroke { let name: String; let moves: [(Double, Double)]; var repeats = 1; var gap = 0.3; var source = ScrubSource.swipe }
let third = Stroke(name: "滑三分之一屏", moves: [(20, 0.45), (0, 0.15)])
let wide = Stroke(name: "滑大半屏", moves: [(42, 0.7), (0, 0.15)])
let quick = Stroke(name: "连着往前快滑 4 次", moves: [(22, 0.35)], repeats: 4, gap: 0.35)
let slowly = Stroke(name: "慢慢滑", moves: [(15, 1.8), (0, 0.15)])
let stopGo = Stroke(name: "滑滑停停", moves: [(9, 0.3), (0, 0.18), (9, 0.3), (0, 0.22), (-7, 0.3), (0, 0.4), (10, 0.3), (0, 0.12)])
struct Result { var r = 0.0, z = 0.0, unprepared = false, land = 0.0, late = 0.0, mb = 0, coarse = 0.0 }
struct Version { let name: String; var old = false; var overview = true; var settle = 0.25; var tune: () -> Void = {} }

func reset(_ v: Version) {
    ScrubPlanner.enough = 45; ScrubPlanner.comfortable = 30; ScrubPlanner.urgent = 10; ScrubCore.denseGap = 1.2
    ScrubCore.preparedSettleDelay = v.old ? ScrubCore.settleDelay : v.settle
    v.tune()
}
/// 查某一次滑动卡在哪：每次刷新印一行
var tracing = false
func trace(_ d: Driver, _ target: Double) {
    guard tracing else { return }
    let s = d.shelf as? Shelf15
    let job = s?.plan.job.map { j -> String in
        let kind: String = switch j.errand { case .nearby(_, let c): c ? "粗" : "细"; case .keyFrames: "关键帧"; case .between: "补密" }
        return kind + String(format: " %.1f~%.1f 到 %.1f%@", j.span.lowerBound, j.span.upperBound, j.reached ?? -1, j.stopping ? " 停" : "")
    } ?? "无"
    let pace = s.map { "\($0.filler.pace)" } ?? ""
    print(String(format: "%.3f 卡 %3.0f 手指 %.2f 屏幕 %.2f 差 %6.2f %@ 有 %@ | %@ | %@", d.w.now, d.stats.longestFreeze * 1000, target, d.shown, d.shown - target,
                 d.seekInFlight ? (d.sentExact ? "跳精确" : "跳关键") : "　　　", "\(d.shelf.prepared(target).map { "\($0)" } ?? "没有")", job, pace))
}
func trial(_ film: Film, _ dev: Device, _ v: Version, playing: Bool, wait: Double, stroke: Stroke, start: Double, sign: Double) -> [Result] {
    reset(v)
    let w = World(), chip = Chip(w)
    var dev = dev
    if v.old { dev.bytes = 83_000 }
    let shelf: Shelf = v.old ? Shelf14(w, film, dev, chip, at: start) : Shelf15(w, film, dev, chip, at: start, overview: v.overview)
    let d = Driver(w, film, dev, chip, shelf, at: start)
    if playing { d.play() } else { shelf.landed(start) }
    w.run(until: wait)
    var out: [Result] = []
    for _ in 0..<stroke.repeats {
        d.fingerDown()
        w.run(until: w.now + 0.06)
        var res = Result()
        res.late = d.latest
        d.begin(stroke.source)
        let origin = d.position
        var base = 0.0
        for (far, long) in stroke.moves {
            let began = w.now
            while w.now - began < long - 1e-9 {
                w.run(until: w.now + 1.0 / 120)
                let x = min((w.now - began) / max(long, 0.001), 1)
                if far != 0 { d.scrub(min(max(origin + sign * (base + far * x * x * (3 - 2 * x)), 0), film.duration)) }
                trace(d, d.core.target)
            }
            if long == 0 { d.scrub(min(max(origin + sign * (base + far), 0), film.duration)) }
            base += far
        }
        d.end(min(max(origin + sign * base, 0), film.duration))
        w.run(until: w.now + stroke.gap)
        res.r = d.stats.picturesPerSecond ?? 0
        res.z = d.stats.longestFreeze * 1000
        res.unprepared = d.stats.longestFreezeIsUnprepared
        res.land = d.landing ?? -1
        res.mb = shelf.bytes >> 20
        out.append(res)
    }
    return out
}

// MARK: 比较
func pad(_ s: String, _ n: Int) -> String { s.padding(toLength: n, withPad: "　", startingAt: 0) }
func all(_ film: Film, _ dev: Device, _ v: Version, playing: Bool, wait: Double, _ list: [Stroke], starts: [Double]) -> [Result] {
    starts.flatMap { s in [1.0, -1.0].flatMap { sign in list.flatMap { trial(film, dev, v, playing: playing, wait: wait, stroke: $0, start: s, sign: sign) } } }
}
func stuck(_ r: [Result]) -> String {
    String(format: "%3.0f%%（%4.0f）%3.0f 张", 100 * Double(r.filter { $0.z > 100 }.count) / Double(r.count), r.map(\.z).max()!, r.map(\.r).reduce(0, +) / Double(r.count))
}
/// 播放中一下跳到远处，前后各备好 30 秒、55 秒要多久；`late`：这段时间播放器一张最久等了多少毫秒
func readyAfter(_ film: Film, _ dev: Device, _ v: Version, playing: Bool) -> (String, Double) {
    reset(v)
    let w = World(), chip = Chip(w)
    var dev = dev
    if v.old { dev.bytes = 83_000 }
    let shelf: Shelf = v.old ? Shelf14(w, film, dev, chip, at: 400) : Shelf15(w, film, dev, chip, at: 400, overview: v.overview)
    let d = Driver(w, film, dev, chip, shelf, at: 400)
    if playing { d.play() } else { shelf.landed(400) }
    var at: [Double: String] = [:]
    while w.now < 120, at.count < 2 {
        w.run(until: w.now + 0.1)
        let r = shelf.ready(d.time)
        for goal in [30.0, 50] where at[goal] == nil && min(r.behind, r.ahead) >= goal { at[goal] = String(format: "%4.1f", w.now) }
    }
    return ("\(at[30] ?? "备不到") / \(at[50] ?? "备不到") 秒", d.latest)
}

/// 停在三成的地方（或者从那里放），整部片子的关键帧多久备齐、全部补完要多久，一共几张、占多少内存。
func wholeFilm(_ film: Film, _ dev: Device, playing: Bool) -> String {
    reset(Version(name: "1.5"))
    let w = World(), chip = Chip(w), at = film.duration * 0.3
    let shelf = Shelf15(w, film, dev, chip, at: at, overview: true)
    let d = Driver(w, film, dev, chip, shelf, at: at)
    if playing { d.play() } else { shelf.landed(at) }
    var keys: Double?, all: Double?
    while w.now < 600, all == nil {
        w.run(until: w.now + 0.1)
        if keys == nil, shelf.plan.overview.hasEveryKeyFrame { keys = w.now }
        if w.now > 1, shelf.plan.job == nil { all = w.now }
    }
    let entries = shelf.plan.overview.index.entries
    let here = entries.filter { abs($0.time - at) < 300 }.count
    func text(_ t: Double?) -> String { t.map { String(format: "%5.1f 秒", $0) } ?? "十分钟还没完" }
    return "\(playing ? "播放" : "暂停")：关键帧 \(text(keys))，全部 \(text(all))，\(entries.count) 张（前后五分钟平均隔 \(String(format: "%.1f", 600 / Double(max(here, 1)))) 秒），两套一共 \(shelf.bytes >> 20) MB"
}

let kinds: [(String, Film, Device)] = [
    ("1080p 30 帧、5 秒一个关键帧，解一张原片 1 毫秒", Film(), Device()),
    ("同上，解一张原片 2.5 毫秒（往慢里估）", Film(), Device(decode: 0.0025)),
    ("1080p 30 帧、10 秒一个关键帧、没有能跳过的帧", Film(gop: 10, skippable: 0), Device()),
    ("1080p 24 帧、10 秒一个关键帧", Film(fps: 24, gop: 10), Device()),
    ("1080p 60 帧、4 秒一个关键帧", Film(fps: 60, gop: 4), Device(decode: 0.0012)),
    ("4K 60 帧、2 秒一个关键帧", Film(fps: 60, gop: 2), Device(decode: 0.0035)),
    ("后台很慢（和云端模拟器差不多）、2 秒一个关键帧", Film(gop: 2), Device.slow),
    ("后台很慢（和云端模拟器差不多）、10 秒一个关键帧", Film(gop: 10), Device.slow),
]
let which = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "0"
let versions = [Version(name: "1.4", old: true), Version(name: "1.5")]

/// 进度条：整条 = 整部片子
func bars(_ film: Film) -> [Stroke] {
    let all = film.duration
    return [
        Stroke(name: "8 秒拖完大半条", moves: [(all * 0.8, 8)], source: .seekBar),
        Stroke(name: "2 秒拖过三成", moves: [(all * 0.3, 2), (0, 0.2)], source: .seekBar),
        Stroke(name: "按到远处再慢慢挪", moves: [(all * 0.4, 0), (0, 0.15), (all * 0.02, 1.5), (0, 0.2)], source: .seekBar),
        Stroke(name: "来回找", moves: [(all * 0.35, 1.2), (0, 0.15), (-all * 0.15, 1), (0, 0.2), (all * 0.05, 1.5), (0, 0.15)], source: .seekBar),
    ]
}
let films: [(String, Film, Device)] = [
    ("10 分钟、30 帧、10 秒一个关键帧", Film(duration: 600, gop: 10), Device()),
    ("10 分钟，解一张 2.5 毫秒", Film(duration: 600, gop: 10), Device(decode: 0.0025)),
    ("2 小时、24 帧、10 秒一个关键帧", Film(duration: 7200, fps: 24, gop: 10), Device()),
    ("2 小时、24 帧、2 秒一个关键帧", Film(duration: 7200, fps: 24, gop: 2), Device()),
    ("10 分钟、4K 60 帧、2 秒一个关键帧", Film(duration: 600, fps: 60, gop: 2), Device(decode: 0.0035, pack: 0.0025)),
    ("2 小时、4K 24 帧、10 秒一个关键帧", Film(duration: 7200, fps: 24, gop: 10), Device(decode: 0.005, pack: 0.0025)),
    ("后台很慢（和云端模拟器差不多）、3 分钟、2 秒一个关键帧", Film(duration: 175, gop: 2), Device.slow),
    ("后台很慢（和云端模拟器差不多）、3 分钟、10 秒一个关键帧", Film(duration: 175, gop: 10), Device.slow),
]
if which.hasPrefix("f") {
    // f<片子>：整部片子那套多久备完
    let (label, film, dev) = films[Int(which.dropFirst()) ?? 0]
    print("\n【整部片子多久备完】\(label)")
    for playing in [false, true] { print(wholeFilm(film, dev, playing: playing)) }
} else if which.hasPrefix("t") {
    // t<片子>,<放了几秒>,<动作 0 滑三分之一 1 滑大半屏 2 连滑 3 滑滑停停>,<第几个起点>,<方向>,<播放 1 暂停 0>
    let a = which.dropFirst().split(separator: ",").map { Double($0)! }
    let (_, film, dev) = kinds[Int(a[0])]
    tracing = true
    _ = trial(film, dev, versions[1], playing: a[5] == 1, wait: a[1], stroke: [third, wide, quick, stopGo][Int(a[2])], start: 400 + a[3] * 2.74, sign: a[4])
} else if which.hasPrefix("q") {
    // q<片子>,<放了几秒>,<哪种拖法>,<起点 0~2>
    let a = which.dropFirst().split(separator: ",").map { Double($0)! }
    let (_, film, dev) = films[Int(a[0])]
    tracing = true
    _ = trial(film, dev, versions[1], playing: true, wait: a[1], stroke: bars(film)[Int(a[2])], start: film.duration * [0.02, 0.05, 0.09][Int(a[3])], sign: 1)
} else if which.hasPrefix("w") {
    // w<片子>,<放了几秒>,<播放 1 暂停 0>：最卡的几次是哪几次（动作、起点、方向）
    let a = which.dropFirst().split(separator: ",").map { Double($0)! }
    let (_, film, dev) = kinds[Int(a[0])]
    var list: [(Double, String)] = []
    for (i, stroke) in [third, wide, quick, stopGo].enumerated() { for k in 0..<12 { for sign in [1.0, -1.0] {
        let z = trial(film, dev, versions[1], playing: a[2] == 1, wait: a[1], stroke: stroke, start: 400 + Double(k) * 2.74, sign: sign).map(\.z).max()!
        list.append((z, "t\(Int(a[0])),\(a[1]),\(i),\(k),\(Int(sign)),\(Int(a[2]))"))
    } } }
    for x in list.sorted(by: { $0.0 > $1.0 }).prefix(12) { print(Int(x.0), x.1) }
} else if let n = Int(which), n < kinds.count {
    let (label, film, dev) = kinds[n]
    print("\n【左右滑】\(label)\n（到新地方看几秒再滑：中途卡过 0.1 秒的占多少，括号里是最长一次的毫秒，每秒换几张）")
    let starts = (0..<12).map { 400 + Double($0) * 2.74 }
    for v in versions {
        for playing in [true, false] {
            let (at, late) = readyAfter(film, dev, v, playing: playing)
            print(pad(v.name, 4), playing ? "播放" : "暂停",
                  "1 秒慢慢滑", stuck(all(film, dev, v, playing: playing, wait: 1, [slowly], starts: starts)),
                  "2 秒", stuck(all(film, dev, v, playing: playing, wait: 2, [third, wide], starts: starts)),
                  "5 秒", stuck(all(film, dev, v, playing: playing, wait: 5, [third, wide], starts: starts)),
                  "10 秒", stuck(all(film, dev, v, playing: playing, wait: 10, [third, wide], starts: starts)),
                  "连滑", stuck(all(film, dev, v, playing: playing, wait: 20, [quick], starts: starts)),
                  "滑滑停停", stuck(all(film, dev, v, playing: playing, wait: 10, [stopGo], starts: starts)),
                  "| 备好前后 30 / 50 秒", at, playing ? String(format: "播放器最久等 %.1f 毫秒", late) : "")
        }
    }
} else {
    let index = Int(which.dropFirst()) ?? 0
    let (label, film, dev) = films[index]
    print("\n【进度条】\(label)（每秒换几张 / 最长卡多少毫秒 / 卡过 0.1 秒的占多少）")
    for stroke in bars(film) {
        for wait in [0.8, 2, 10, 40] {
            var line = pad(stroke.name, 9) + " 放了 \(wait < 1 ? "不到 1" : String(Int(wait))) 秒后："
            for v in versions {
                let r = [0.02, 0.05, 0.09].flatMap { trial(film, dev, v, playing: true, wait: wait, stroke: stroke, start: film.duration * $0, sign: 1) }
                line += String(format: " %@ %3.0f 张 %4.0f 毫秒 %3.0f%% 停好 %3.0f |", v.name, r.map(\.r).reduce(0, +) / Double(r.count), r.map(\.z).max()!, 100 * Double(r.filter { $0.z > 100 }.count) / Double(r.count), r.map(\.land).max()!)
            }
            print(line)
        }
    }
}

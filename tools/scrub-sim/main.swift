import Foundation

// 左右滑的模拟（开发用，不会打进安装包）。跑法：tools/scrub-sim/run.sh
//
// 真机上每改一次都要用户重新签名安装，云端的模拟器又没有视频芯片，看不出真机的快慢。这里把手指、屏幕刷新、播放器跳转、
// 后台备画面、解开画面都按虚拟时间走一遍，快慢用用户手机上量到的数字（2026-12-25：压一张 1.0～1.5 毫秒、解开一张 3.2 毫秒、
// 松手后 68～100 毫秒停好）。规则直接用 Core 里的代码（ScrubFrameIndex、ScrubPrefetch、ScrubCore、ScrubStats），
// App 里那几层（ScrubFiller、ScrubFrameCache、ScrubViewer、ScrubDriver）照着搬过来，改了它们这里也要跟着改。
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

struct Film { var duration = 1200.0, fps = 30.0, gop = 5.0 }
struct Device {
    var decode = 0.001        // 解一张原片
    var pack = 0.0012         // 压一张
    var open = 0.0032         // 解开一张小图
    var seekBase = 0.025      // 跳一次的起步
    var flush = 0.010         // 每次「都交出来」多等的
    var setup = 0.015         // 开一段的准备
    var openWhileSeeking = 0.0 // 播放器在跳时，解开一张要多等多久（抢解码器）
    var bytes = 83_000
    var budget = 260 << 20
    var plannedBytes = 48_000
}
/// 可以调的规则（默认就是 1.4）
struct Rules {
    var name = "1.4"
    var batch = 4                 // 慢慢备时一批几张
    var rest: (Double, Int, Double) -> Double = { ScrubPrefetch.rest(afterBusy: $0, pictures: $1, frameDuration: $2) }
    var settle = 0.090
    var fillWhileMoving = false   // 手指在动、前面不到 comfortable 秒时：全速备
    var rush = 0.0                // 播放时，前后没各备够这么多秒就全速
    var coarse = false            // 整部片子的粗画面（每个关键帧一张）：没备好的地方先顶上
}

final class Filler {
    let w: World, film: Film, dev: Device, rules: Rules
    var pace = ScrubFillPace.full
    var token = 0
    var active = false
    var resume: (() -> Void)?
    var restDone: (() -> Void)?
    var isSeeking: () -> Bool = { false }
    init(_ w: World, _ f: Film, _ d: Device, _ r: Rules) { self.w = w; film = f; dev = d; rules = r }
    func setPace(_ p: ScrubFillPace) {
        pace = p
        if p != .paused, let r = resume { resume = nil; w.after(0, r) }
        if !p.takesRests, let r = restDone { restDone = nil; w.after(0, r) }
    }
    func stop() {
        guard active else { return }
        token += 1
        active = false
        resume = nil; restDone = nil
        let f = finishStopped; finishStopped = nil
        w.after(0.004) { f?() }
    }
    private var finishStopped: (() -> Void)?
    func start(range: ClosedRange<Double>, keep: ClosedRange<Double>, existing: ScrubFrameIndex,
               began: @escaping (ClosedRange<Double>) -> Void, deliver: @escaping ([Double]) -> Void, finish: @escaping (ScrubEnd) -> Void) {
        token += 1
        let me = token
        active = true
        finishStopped = { finish(.stopped) }
        let start = (range.lowerBound + 0.001) / film.gop
        let key = start.rounded(.down) * film.gop
        let close = min((range.upperBound / film.gop).rounded(.up) * film.gop, film.duration)
        let hardEnd = range.lowerBound + 22
        let spanStart = min(max(key, keep.lowerBound), range.lowerBound)
        let spanEnd = max(min(close, min(hardEnd, keep.upperBound)), range.upperBound)
        var planned = existing
        let missing = existing.uncovered(in: range.lowerBound...max(spanEnd, range.upperBound))
        let lastMissing = max(missing.last?.upperBound ?? 0, range.upperBound)
        var frame = Int((key * film.fps).rounded())
        var already = 0
        var keepUp = ScrubKeepUp(frameDuration: 1 / film.fps)
        func ended() { active = false; finishStopped = nil; finish(.done(spanStart...max(min(spanEnd, close), spanStart))) }
        func step() {
            guard me == token else { return }
            if pace == .paused { resume = step; return }
            let gentle = pace.takesRests
            let size = gentle ? rules.batch : 8
            var got: [Double] = [], n = 0, cost = 0.0, over = false
            while n < size {
                let t = Double(frame) / film.fps
                if t >= close - 1e-6 || t > hardEnd || t >= film.duration { over = true; break }
                let wanted = keep.contains(t) && planned.insert(time: t, id: 0)
                if t > lastMissing + 0.5 { already = wanted ? 0 : already + 1; if already >= 24 { over = true; break } }
                if wanted { got.append(t) }
                cost += gentle ? dev.decode + (wanted ? dev.pack : 0) : max(dev.decode, wanted ? dev.pack : 0)
                frame += 1; n += 1
            }
            if gentle { cost += dev.flush }
            w.after(cost) { [self] in
                guard me == token else { return }
                if !got.isEmpty { deliver(got) }
                if over { ended(); return }
                guard gentle, pace.takesRests, n == size else { step(); return }
                let nap = rules.rest(cost, size, 1 / film.fps)
                let alongside = pace == .alongside
                var fired = false
                let go = { [self] in
                    guard !fired, me == token else { return }
                    fired = true; restDone = nil
                    if alongside, !keepUp.keepsUp(pictures: size, seconds: cost + nap) { active = false; finishStopped = nil; finish(.tooSlow); return }
                    step()
                }
                restDone = go
                w.after(nap, go)
            }
        }
        w.after(dev.setup) { [self] in guard me == token else { return }; began(spanStart...spanEnd); step() }
    }
}
enum ScrubEnd { case done(ClosedRange<Double>), stopped, tooSlow }

// MARK: 照搬 ScrubFrameCache
final class Cache {
    let w: World, film: Film, dev: Device, filler: Filler
    var index = ScrubFrameIndex()
    var nextID = 0
    var anchor = 0.0, heading = ScrubHeading.none
    var isPlaying = false, isScrubbing = false, fingerMoving = false, playerSeeking = false
    var restToken = 0
    var reachCap = ScrubPrefetch.fullReach
    var lastPlanned = 0.0
    var attempted: [ClosedRange<Double>] = []
    var retryAt = 0.0, fellBehind = 0
    struct Job { let id: Int; var span: ClosedRange<Double>; var stopping = false; var evicted = false }
    var job: Job?
    var jobs = 0
    var thrown = 0
    init(_ w: World, _ f: Film, _ d: Device, _ r: Rules) {
        self.w = w; film = f; dev = d; filler = Filler(w, f, d, r)
        index.frameDuration = 1 / f.fps
        rules = r
    }
    let rules: Rules
    var reach: Double {
        let bytes = index.count >= 50 ? index.byteCount / index.count : dev.plannedBytes
        let per = min(1 / index.spacing, 1 / max(index.frameDuration, 0.001))
        return min(reachCap, ScrubPrefetch.reach(budget: dev.budget, bytesPerPicture: bytes, picturesPerSecond: per))
    }
    var chunk: Double { ScrubPrefetch.chunkLength(keyFrameInterval: film.gop) }
    @discardableResult func updatePace() -> ScrubFillPace {
        let ready = fingerMoving ? index.ready(from: anchor, forward: heading != .backward, limit: ScrubPrefetch.comfortable) : 0
        var pace = ScrubPrefetch.pace(isPlaying: isPlaying, playerSeeking: playerSeeking, fingerMoving: fingerMoving, ready: ready, savePower: false, cannotKeepUp: w.now < retryAt)
        if rules.fillWhileMoving, fingerMoving, !playerSeeking, ready < ScrubPrefetch.comfortable { pace = .full }
        if rules.rush > 0, isPlaying, !playerSeeking, !fingerMoving,
           min(index.ready(from: anchor, forward: true, limit: rules.rush), index.ready(from: anchor, forward: false, limit: rules.rush)) < rules.rush - 0.5 { pace = .full }
        filler.setPace(pace)
        return pace
    }
    func nextRange() -> ClosedRange<Double>? {
        ScrubPrefetch.nextRange(index: index, anchor: anchor, reach: reach,
            chunk: ScrubPrefetch.pieceLength(keyFrameInterval: film.gop, isPlaying: isPlaying),
            duration: film.duration, heading: heading, patience: isPlaying ? min(chunk, reach / 2) : 0, skipping: attempted)
    }
    func plan(slack: Double = 3) {
        lastPlanned = anchor
        let pace = updatePace()
        if let job {
            if !job.stopping {
                var useless = ScrubPrefetch.distance(from: anchor, to: job.span) > reach + 10
                if !useless, !fingerMoving, let nearest = nextRange() { useless = ScrubPrefetch.shouldSwitch(from: job.span, to: nearest, anchor: anchor, slack: slack) }
                if useless { self.job?.stopping = true; filler.stop() }
            }
            return
        }
        guard pace != .paused, let range = nextRange() else { return }
        jobs += 1
        let id = jobs
        job = Job(id: id, span: range)
        let r = reach, spare = film.gop + chunk
        filler.start(range: range, keep: max(anchor - r - spare, 0)...(anchor + r + spare), existing: index,
            began: { [self] in if job?.id == id { job?.span = $0 } },
            deliver: { [self] in store($0) },
            finish: { [self] end in
                guard let finished = job, finished.id == id else { return }
                job = nil
                switch end {
                case .done(let tried): if isPlaying { fellBehind = 0 }; if !finished.evicted { attempted += index.uncovered(in: tried) }
                case .tooSlow: fellBehind += 1; retryAt = w.now + ScrubKeepUp.retryAfter(times: fellBehind)
                case .stopped: break
                }
                plan()
            })
    }
    func store(_ times: [Double]) {
        for t in times where index.insert(time: t, id: nextID, bytes: dev.bytes) { nextID += 1 }
        guard index.byteCount > dev.budget else { return }
        thrown += index.evict(toBytes: dev.budget, around: anchor).count
        job?.evicted = true
        if let a = index.entries.first, let b = index.entries.last {
            let held = max(abs(a.time - anchor), abs(b.time - anchor))
            if held < reach { reachCap = max(held * 0.9, 5) }
        }
    }
    func playbackMoved(_ p: Double) {
        guard isPlaying, !isScrubbing, !playerSeeking else { return }
        anchor = p
        if abs(p - lastPlanned) >= 0.5 { plan(slack: ScrubPrefetch.slackWhilePlaying(keyFrameInterval: film.gop)) }
    }
    func fingerMoved() {
        fingerMoving = true
        restToken += 1
        let t = restToken
        w.after(0.25) { [self] in if t == restToken { fingerMoving = false; plan() } }
    }
    func fingerDown() { fingerMoved(); updatePace() }
    func scrubbingBegan(_ p: Double) { isScrubbing = true; heading = .none; anchor = p; fingerMoved(); plan() }
    func anchorMoved(_ p: Double) {
        if isScrubbing { if p != anchor { heading = p > anchor ? .forward : .backward }; fingerMoved() }
        anchor = p
        plan()
    }
    func scrubbingEnded(_ p: Double) { isScrubbing = false; fingerMoving = false; heading = .none; restToken += 1; anchor = p; plan() }
    func seekStarted() { playerSeeking = true; updatePace() }
    func seekEnded() { guard playerSeeking else { return }; playerSeeking = false; plan() }
}

// MARK: 照搬 ScrubViewer
final class Viewer {
    let w: World, dev: Device
    var wishes: [(id: Int, time: Double)] = [], opening: Int?, opened: [(id: Int, time: Double)] = [], working = false
    var onOpened: () -> Void = {}
    var seeking: () -> Bool = { false }
    init(_ w: World, _ d: Device) { self.w = w; dev = d }
    func want(_ list: [(id: Int, time: Double)]) {
        var missing: [(id: Int, time: Double)] = []
        for x in list where x.id != opening {
            if let i = opened.firstIndex(where: { $0.id == x.id }) { opened.append(opened.remove(at: i)) } else { missing.append(x) }
        }
        wishes = missing
        if !working, !missing.isEmpty { working = true; work() }
    }
    func work() {
        guard !wishes.isEmpty else { working = false; opening = nil; return }
        let x = wishes.removeFirst()
        opening = x.id
        w.after(dev.open + (seeking() ? dev.openWhileSeeking : 0)) { [self] in
            opening = nil
            opened.append(x)
            if opened.count > 24 { opened.removeFirst() }
            onOpened()
            work()
        }
    }
    func best(near t: Double, shown: Double) -> Double? { ScrubLookAhead.better(among: opened.map(\.time), target: t, shown: shown) }
}

// MARK: 播放器 + 照搬 ScrubDriver
final class Driver {
    let w: World, film: Film, dev: Device, cache: Cache, viewer: Viewer
    var core = ScrubCore()
    var position = 0.0, playing = false, playingSince = 0.0, playFrom = 0.0
    var seekInFlight = false, generation = 0, sentAt = 0.0, sentExact = true, lastTarget = 0.0
    var isScrubbing = false, resume = false
    var wanted: Double?, playerTime = 0.0, overlay: Double?
    var stats = ScrubStats()
    var landingStart: Double?, landing: Double?
    var linkToken = 0
    var seeks = 0
    var coarseWanted = -1.0
    var pausedPlayer: Bool { !playing }
    // 找出最长那次卡在哪
    var waiting: (since: Double, covered: Bool)?, worst = (0.0, "")
    init(_ w: World, _ f: Film, _ d: Device, _ r: Rules) {
        self.w = w; film = f; dev = d; cache = Cache(w, f, d, r); viewer = Viewer(w, d)
        core.frameDuration = 1 / f.fps
        core.keyFrameInterval = f.gop
        viewer.onOpened = { [self] in showNearest() }
        viewer.seeking = { [self] in seekInFlight }
        tick()
    }
    func tick() { w.after(1.0 / 30) { [self] in if playing, !isScrubbing, !seekInFlight { cache.playbackMoved(time) }; tick() } }
    var time: Double { playing && !seekInFlight ? min(playFrom + w.now - playingSince, film.duration) : position }
    func play() { playing = true; playFrom = position; playingSince = w.now; cache.isPlaying = true; cache.plan() }
    func pause() { position = time; playing = false; cache.isPlaying = false; cache.plan() }
    func open(_ t: Double, _ v: Double) {
        var seen = Set<Int>(), list: [(id: Int, time: Double)] = []
        for t in ScrubLookAhead.times(target: t, velocity: v, spacing: max(cache.index.spacing, cache.index.frameDuration)) {
            guard let e = cache.index.picture(at: t), seen.insert(e.id).inserted else { continue }
            list.append((e.id, e.time))
        }
        viewer.want(list)
    }
    func fingerDown() { cache.fingerDown(); open(time, 0) }
    func begin() {
        isScrubbing = true; landing = nil; landingStart = nil
        resume = playing
        if playing { pause() }
        stats = ScrubStats(began: w.now, position: position, frameDuration: 1 / film.fps, readyFrames: cache.index.count)
        lastTarget = position; playerTime = position; wanted = nil; worst = (0, ""); waiting = nil
        core.start(source: .swipe, from: position)
        cache.scrubbingBegan(position)
        open(position, 0)
        linkToken += 1
        link(linkToken)
    }
    func link(_ t: Int) { w.after(1.0 / 120) { [self] in if t == linkToken, isScrubbing { step(); link(t) } } }
    var shown: Double { overlay ?? playerTime }
    func note(_ target: Double) {
        let off = abs(shown - target) > max(0.05, 1.5 / film.fps)
        let covered = cache.index.picture(at: target) != nil
        if off, waiting == nil { waiting = (w.now, covered) } else if off, !covered { waiting?.covered = false }
    }
    func changed() {
        if let x = waiting, w.now - x.since > worst.0 { worst = (w.now - x.since, x.covered ? "备好的地方" : "没备好的地方") }
        waiting = nil
        if isScrubbing { note(core.target) }
    }
    func scrub(_ t: Double) { stats.fingerMoved(to: t, at: w.now); core.scrub(to: t, at: w.now); cache.anchorMoved(t); note(t) }
    func end(_ t: Double) {
        isScrubbing = false
        landingStart = w.now
        let was = core.showingCache
        if let x = waiting, w.now - x.since > worst.0 { worst = (w.now - x.since, (x.covered ? "备好的地方" : "没备好的地方") + "、松手时") }
        waiting = nil
        stats.end(at: w.now)
        if let c = core.finish(at: t) {
            wanted = was ? cache.index.picture(at: c.time)?.time : nil
            if wanted != nil { open(c.time, 0); showNearest() }
            send(c)
        } else if !seekInFlight { landing = 0; landingStart = nil; overlay = nil; wanted = nil }
        cache.scrubbingEnded(t)
        if resume { play() }
        resume = false
    }
    func step() {
        if cache.rules.coarse, cache.index.picture(at: core.target) == nil {
            let key = (core.target / film.gop).rounded() * film.gop
            if abs(key - core.target) < abs(shown - core.target), coarseWanted != key {
                coarseWanted = key
                w.after(dev.open) { [self] in
                    guard isScrubbing, coarseWanted == key else { return }
                    overlay = key
                    stats.changed(to: key, at: w.now, prepared: true); changed()
                }
            }
        }
        switch core.action(at: w.now, seekInFlight: seekInFlight, cache: { [self] in cache.index.picture(at: $0)?.time }) {
        case .seek(let c)?: wanted = nil; send(c)
        case .showCached(let t)?: wanted = t; open(core.target, core.velocity(at: w.now)); showNearest()
        case nil: break
        }
    }
    func showNearest() {
        guard let wanted, let t = viewer.best(near: wanted, shown: shown) else { return }
        overlay = t
        if isScrubbing { stats.changed(to: t, at: w.now, prepared: true); changed() }
    }
    func cost(_ c: SeekCommand) -> Double {
        let key = (c.time / film.gop).rounded(.down) * film.gop
        if !c.exact { return dev.seekBase + dev.decode }
        // 往前一小步：接着上次的解码往下走
        if c.time > lastTarget, lastTarget >= key, sentExact, seeks > 0, c.time - lastTarget < 1 { return 0.010 + (c.time - lastTarget) * film.fps * dev.decode }
        return dev.seekBase + (c.time - key) * film.fps * dev.decode
    }
    func send(_ c: SeekCommand) {
        generation += 1
        let id = generation, price = cost(c)
        if playing { position = time }
        seekInFlight = true; sentAt = w.now; sentExact = c.exact; lastTarget = c.time; seeks += 1
        cache.seekStarted()
        w.after(price) { [self] in
            guard id == generation else { return }
            seekInFlight = false
            if c.exact { core.recordExactSeek(duration: w.now - sentAt) }
            playerTime = c.exact ? c.time : (c.time / film.gop).rounded(.down) * film.gop
            position = playerTime
            if playing { playFrom = position; playingSince = w.now }
            if isScrubbing, !core.showingCache { overlay = nil; stats.changed(to: playerTime, at: w.now, prepared: false); changed() }
            if !core.showingCache { wanted = nil; w.after(0.034) { [self] in if wanted == nil, !core.showingCache { overlay = nil } } }
            if isScrubbing { step() } else {
                if let s = landingStart { landing = (w.now - s) * 1000; landingStart = nil }
                cache.anchorMoved(time)
            }
            if !seekInFlight { cache.seekEnded() }
        }
    }
}

// MARK: 手指
/// 一段一段的动作：（走多少秒的片子，用多久）；0 表示停着
struct Stroke { let name: String; let moves: [(Double, Double)]; var repeats = 1; var gap = 0.3 }
let third = Stroke(name: "滑三分之一屏", moves: [(20, 0.45), (0, 0.15)])
let wide = Stroke(name: "滑大半屏", moves: [(42, 0.7), (0, 0.15)])
let quick = Stroke(name: "连着往前快滑 4 次", moves: [(22, 0.35)], repeats: 4, gap: 0.35)
struct Result { var r = 0.0, z = 0.0, why = "", land = 0.0, before = (0.0, 0.0), after = (0.0, 0.0), mb = 0 }

func trial(_ film: Film, _ dev: Device, _ rules: Rules, playing: Bool, wait: Double, stroke: Stroke, start: Double, sign: Double) -> [Result] {
    ScrubCore.settleDelay = rules.settle
    let w = World()
    let d = Driver(w, film, dev, rules)
    d.position = start; d.cache.anchor = start
    if playing { d.play() } else { d.cache.plan() }
    w.run(until: wait)
    var out: [Result] = []
    for _ in 0..<stroke.repeats {
        d.fingerDown()
        w.run(until: w.now + 0.06)
        var res = Result()
        d.begin()
        res.before = (d.cache.index.ready(from: d.position, forward: false, limit: 60), d.cache.index.ready(from: d.position, forward: true, limit: 60))
        let origin = d.position
        var base = 0.0
        for (far, long) in stroke.moves {
            let began = w.now
            while w.now - began < long - 1e-9 {
                w.run(until: w.now + 1.0 / 120)
                let x = min((w.now - began) / long, 1)
                if far != 0 {
                    let eased = x * x * (3 - 2 * x)
                    d.scrub(min(max(origin + sign * (base + far * eased), 0), film.duration))
                }
            }
            base += far
        }
        d.end(min(max(origin + sign * base, 0), film.duration))
        w.run(until: w.now + stroke.gap)
        res.r = d.stats.picturesPerSecond ?? 0
        res.z = d.stats.longestFreeze * 1000
        res.why = d.worst.1
        res.land = d.landing ?? -1
        let t = d.time
        res.after = (d.cache.index.ready(from: t, forward: false, limit: 60), d.cache.index.ready(from: t, forward: true, limit: 60))
        res.mb = d.cache.index.byteCount >> 20
        out.append(res)
    }
    return out
}

// MARK: 比较
func stuck(_ film: Film, _ dev: Device, _ rules: Rules, playing: Bool, wait: Double, _ list: [Stroke]) -> String {
    var all: [Result] = []
    for k in 0..<24 { for sign in [1.0, -1.0] { for stroke in list {
        all += trial(film, dev, rules, playing: playing, wait: wait, stroke: stroke, start: 400 + Double(k) * 1.37, sign: sign)
    } } }
    return String(format: "%3.0f%%（最长 %3.0f）", 100 * Double(all.filter { $0.z > 100 }.count) / Double(all.count), all.map(\.z).max()!)
}
/// 播放中一下跳到远处，前后各备好 30 秒要多久
func readyAfter(_ film: Film, _ dev: Device, _ rules: Rules, playing: Bool) -> (String, Int) {
    let w = World(), d = Driver(w, film, dev, rules)
    d.position = 400; d.cache.anchor = 400
    if playing { d.play() } else { d.cache.plan() }
    var at = "备不到"
    while w.now < 120 {
        w.run(until: w.now + 0.1)
        if at == "备不到", min(d.cache.index.ready(from: d.time, forward: false, limit: 60), d.cache.index.ready(from: d.time, forward: true, limit: 60)) >= 30 {
            at = String(format: "%4.1f 秒", w.now)
        }
    }
    return (at, d.cache.index.byteCount >> 20)
}
/// 慢慢备时的新节奏：一批多备几张（少等几次「都交出来」），播放器要用的留足，剩下的最多用八成
func brisk(_ busy: Double, _ pictures: Int, _ frame: Double) -> Double {
    guard busy > 0, pictures > 0 else { return 0 }
    let share = min(max(1 - busy / Double(pictures) / frame * 1.6, 0.15), 0.8)
    return min(busy * (1 / share - 1), 0.5)
}
let kinds: [(String, Film, Device)] = [
    ("1080p 30 帧、5 秒一个关键帧，解一张原片 1 毫秒", Film(), Device()),
    ("同上，解一张原片 2.5 毫秒（往慢里估）", Film(), Device(decode: 0.0025)),
    ("1080p 24 帧、10 秒一个关键帧", Film(fps: 24, gop: 10), Device()),
    ("1080p 60 帧、4 秒一个关键帧", Film(fps: 60, gop: 4), Device(decode: 0.0012)),
    ("4K 60 帧、2 秒一个关键帧", Film(fps: 60, gop: 2), Device(decode: 0.0035)),
]
let (label, film, phone) = kinds[CommandLine.arguments.count > 1 ? Int(CommandLine.arguments[1])! : 0]
var small = phone; small.bytes = 48_000
var moving = Rules(name: "＋手指动时也接着备"); moving.fillWhileMoving = true
var rush = moving; rush.name = "＋播放时到新地方先全力备"; rush.batch = 16; rush.rest = brisk; rush.rush = 45
var coarse = rush; coarse.name = "＋整部片子的粗画面"; coarse.coarse = true
print("\n\(label)：1.4 到新地方后前后各备好 30 秒，播放时要 \(readyAfter(film, phone, Rules(), playing: true).0)，暂停时要 \(readyAfter(film, phone, Rules(), playing: false).0)\n（到新地方看几秒再滑一下，中途卡过 0.1 秒的占多少，括号里是最长一次的毫秒）")
for (dev, rules) in [(phone, Rules()), (small, Rules(name: "＋每张压到原定的 48 KB")), (small, moving), (small, rush), (small, coarse)] {
    let (at, mb) = readyAfter(film, dev, rules, playing: true)
    print(rules.name.padding(toLength: 14, withPad: "　", startingAt: 0),
        "播放 5 秒", stuck(film, dev, rules, playing: true, wait: 5, [third, wide]), "10 秒", stuck(film, dev, rules, playing: true, wait: 10, [third, wide]),
        "连滑", stuck(film, dev, rules, playing: true, wait: 30, [quick]),
        "| 暂停 5 秒", stuck(film, dev, rules, playing: false, wait: 5, [third, wide]), "10 秒", stuck(film, dev, rules, playing: false, wait: 10, [third, wide]),
        "连滑", stuck(film, dev, rules, playing: false, wait: 10, [quick]), "| 播放中备好前后 30 秒", at, "\(mb) MB")
}

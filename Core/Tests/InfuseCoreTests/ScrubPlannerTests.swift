import XCTest
@testable import InfuseCore

/// 后台备画面的总安排（1.5）：先备哪里、用多大力气、整部片子那套、每张压多大。
final class ScrubPlannerTests: XCTestCase {
    private let megabyte = 1 << 20

    /// 一部片子：`gop` 秒一个关键帧，每秒 `fps` 帧。
    private struct Film {
        var duration = 600.0
        var gop = 10.0
        var fps = 30.0
        var keyFrames: [Double] { stride(from: 0, to: duration, by: gop).map { $0 } }

        /// 解 `range` 时实际解到的一整截，和里面每一帧的时间。
        func decode(_ range: ClosedRange<Double>) -> (span: ClosedRange<Double>, times: [Double]) {
            let start = (range.lowerBound / gop).rounded(.down) * gop
            let end = min(max((range.upperBound / gop).rounded(.up) * gop, start + gop), duration)
            let times = stride(from: (start * fps).rounded(.up), to: end * fps, by: 1).map { $0 / fps }
            return (start...end, times)
        }
    }

    private func planner(_ film: Film, nearby: Int = 200, overview: Int = 60, bytes: Int = 48_000) -> ScrubPlanner {
        var planner = ScrubPlanner(
            duration: film.duration,
            budget: .init(nearby: nearby * megabyte, overview: overview * megabyte, bytesPerPicture: bytes)
        )
        planner.frameDuration = 1 / film.fps
        planner.keyFrameInterval = film.gop
        return planner
    }

    /// 把一趟做完：和 App 里一样，从关键帧解到下一个关键帧，要的留下。`cost`：片子每走一帧多久。
    private func work(_ planner: inout ScrubPlanner, _ film: Film, _ job: ScrubPlanner.Job, bytes: Int = 48_000, cost: Double? = nil, now: Double = 10) {
        switch job.errand {
        case let .nearby(range, coarse):
            let (span, times) = film.decode(range)
            planner.began(job.id, span: span)
            var planned = planner.nearby
            if coarse { planned.spacing = ScrubPlanner.coarseSpacing }
            for time in times where planner.keep.contains(time) && planned.insert(time: time, id: 0) {
                _ = planner.store(time: time, bytes: bytes)
            }
            planner.finished(job.id, .done(tried: span), cost: cost, at: now)
        case let .between(range):
            let (span, times) = film.decode(range)
            planner.began(job.id, span: span)
            for time in times { _ = planner.store(time: time, bytes: bytes, forOverview: true) }
            planner.finished(job.id, .done(tried: span), cost: cost, at: now)
        case let .keyFrames(times):
            for time in times { _ = planner.store(time: time, bytes: bytes, forOverview: true) }
            planner.finished(job.id, .done(tried: job.span), at: now)
        }
    }

    /// 按安排一趟一趟备，直到没有要备的（或者到 `limit` 趟）。返回做了哪些。
    @discardableResult
    private func run(_ planner: inout ScrubPlanner, _ film: Film, bytes: Int = 48_000, cost: Double? = nil, limit: Int = 400, now: Double = 10) -> [ScrubErrand] {
        var errands: [ScrubErrand] = []
        while errands.count < limit {
            guard case let .start(job) = planner.plan(at: now) else { break }
            errands.append(job.errand)
            work(&planner, film, job, bytes: bytes, cost: cost, now: now)
        }
        return errands
    }

    private func isNearby(_ errand: ScrubErrand) -> Bool { if case .nearby = errand { return true } else { return false } }
    private func isCoarse(_ errand: ScrubErrand) -> Bool { if case .nearby(_, coarse: true) = errand { return true } else { return false } }
    private func isKeyFrames(_ errand: ScrubErrand) -> Bool { if case .keyFrames = errand { return true } else { return false } }
    private func isBetween(_ errand: ScrubErrand) -> Bool { if case .between = errand { return true } else { return false } }

    // MARK: - 不拖累手指

    /// 录屏这样的视频常常停住、不出新帧，到处是「没画面」的空档。放久了也不能越来越慢：
    /// 手指每动一下都要在主线程上安排一次（1.5 出包前量到：放了一刻钟的录屏，每动一下要 11 毫秒）。
    func testIrregularFramesDoNotSlowDownTheFinger() {
        let duration = 1_200.0
        var frames: [Double] = []
        var time = 0.0
        while time < duration {
            frames.append(time)
            // 每四帧就停一次，停 0.1～0.8 秒
            let n = frames.count
            time += n % 4 == 0 ? Double(3 + (n * 7) % 22) / 30 : 1.0 / 30
        }
        var planner = planner(Film(duration: duration, gop: 2))
        planner.setKeyFrames(stride(from: 0, to: duration, by: 2).map { $0 })
        // 从头看到第 15 分钟，一路备过来
        for position in stride(from: 0.0, through: 900, by: 30) {
            planner.moved(to: position)
            for _ in 0..<200 {
                guard case let .start(job) = planner.plan(at: 10) else { break }
                switch job.errand {
                case let .nearby(range, _), let .between(range):
                    let span = (range.lowerBound / 2).rounded(.down) * 2...min((range.upperBound / 2).rounded(.up) * 2, duration)
                    var isOverview = false
                    if case .between = job.errand { isOverview = true }
                    for frame in frames where span.contains(frame) {
                        _ = planner.store(time: frame, bytes: 48_000, forOverview: isOverview)
                    }
                    planner.finished(job.id, .done(tried: span), at: 10)
                case let .keyFrames(times):
                    for time in times { _ = planner.store(time: time, bytes: 48_000, forOverview: true) }
                    planner.finished(job.id, .done(tried: job.span), at: 10)
                }
            }
        }
        planner.scrubbingBegan(at: 900, source: .swipe)
        let began = Date()
        for step in 0..<600 {
            planner.fingerMoved(to: 900 + Double(step % 240) / 6, speed: 20)
            _ = planner.plan(at: 11 + Double(step) / 120)
            _ = planner.prepared(at: planner.anchor)
        }
        // 600 下是 5 秒的滑动，没优化的编译、慢的云端机器也要远远跟得上。修之前这里要 11 秒，修之后不到半秒
        XCTAssertLessThan(Date().timeIntervalSince(began), 4)
    }

    // MARK: - 备好以后是什么样

    /// 10 分钟的片子，暂停着：前后 60 秒每一帧都有，整部片子隔不到一秒就有一张，内存不超。
    func testFillsBothSetsWithinMemory() {
        let film = Film()
        var planner = planner(film)
        planner.setKeyFrames(film.keyFrames)
        planner.moved(to: 300)
        let errands = run(&planner, film)
        XCTAssertLessThan(errands.count, 200, "会停下来")
        XCTAssertEqual(planner.ready(around: 300).behind, 60, accuracy: 0.5)
        XCTAssertEqual(planner.ready(around: 300).ahead, 60, accuracy: 0.5)
        for time in stride(from: 1.0, to: 599, by: 0.37) {
            guard let prepared = planner.prepared(at: time) else { return XCTFail("\(time) 秒没有画面") }
            if abs(time - 300) < 59 {
                guard case .exact = prepared else { return XCTFail("\(time) 秒") }
            } else if case let .rough(shown, gap) = prepared {
                XCTAssertLessThan(gap, 1.2, "\(time) 秒")
                XCTAssertLessThan(abs(shown - time), 0.7)
            }
        }
        XCTAssertLessThanOrEqual(planner.byteCount, 260 * megabyte)
        XCTAssertGreaterThan(planner.overview.index.count, 600)
    }

    /// 两小时的片子：不补密，只有关键帧，几十秒内备完；进度条上差不多一个点一张。
    func testLongFilmOnlyGetsKeyFrames() {
        let film = Film(duration: 7200, gop: 4, fps: 24)
        var planner = planner(film)
        planner.setKeyFrames(film.keyFrames)
        planner.moved(to: 3000)
        let errands = run(&planner, film)
        XCTAssertGreaterThan(planner.overview.index.count, 500)
        XCTAssertLessThan(planner.overview.index.count, 1000)
        for time in stride(from: 1.0, to: 7190, by: 7.3) {
            guard let prepared = planner.prepared(at: time) else { return XCTFail("\(time) 秒没有画面") }
            if case let .rough(_, gap) = prepared { XCTAssertLessThan(gap, 14, "\(time) 秒") }
        }
        XCTAssertFalse(errands.contains(where: isBetween), "关键帧已经够密了")
        XCTAssertLessThanOrEqual(planner.byteCount, 260 * megabyte)
    }

    /// 关键帧隔得远的长片（10 秒一个，两小时）：也只备关键帧就够密了（720 张）。
    func testLongFilmWithSparseKeyFrames() {
        let film = Film(duration: 7200, gop: 10, fps: 24)
        var planner = planner(film)
        planner.setKeyFrames(film.keyFrames)
        planner.moved(to: 100)
        XCTAssertFalse(run(&planner, film).contains(where: isBetween))
        XCTAssertGreaterThan(planner.overview.index.count, 680)
    }

    /// 半小时以上、关键帧隔得远：补密当前位置前后的一截。
    func testFillsBetweenKeyFramesOnlyAroundTheFinger() {
        let film = Film(duration: 3600, gop: 20, fps: 30)
        var planner = planner(film)
        planner.setKeyFrames(film.keyFrames)
        planner.moved(to: 1800)
        run(&planner, film, cost: 0.002)
        func gap(_ time: Double) -> Double {
            if case let .rough(_, gap)? = planner.prepared(at: time) { return gap }
            return 0
        }
        XCTAssertLessThan(gap(1200), 7)
        XCTAssertEqual(gap(300), 20, accuracy: 0.1)
        // 慢的机器：不补
        var slow = self.planner(film)
        slow.setKeyFrames(film.keyFrames)
        slow.moved(to: 1800)
        XCTAssertFalse(run(&slow, film, cost: 0.03).contains(where: isBetween))
    }

    /// 内存小的机器：两套都少备一点，照样不超、会停下来。
    func testSmallMemory() {
        let film = Film()
        var planner = planner(film, nearby: 44, overview: 16, bytes: 20_000)
        planner.setKeyFrames(film.keyFrames)
        planner.moved(to: 300)
        XCTAssertLessThan(run(&planner, film, bytes: 26_000).count, 300)
        XCTAssertLessThanOrEqual(planner.byteCount, 60 * megabyte)
        XCTAssertGreaterThan(planner.ready(around: 300).ahead, 20)
        XCTAssertGreaterThan(planner.overview.index.count, 300)
    }

    /// 放不下的地方缩小范围；走远了重新按 60 秒来（1.4 缩了就再也不放大）。
    func testReachRecoversAfterMovingAway() {
        let film = Film()
        var planner = planner(film, nearby: 60, overview: 20, bytes: 16_000)
        planner.moved(to: 300)
        run(&planner, film, bytes: 60_000)
        let tight = planner.reach
        XCTAssertLessThan(tight, 25)
        // 换到画面简单的地方：一张小得多
        planner.moved(to: 100)
        run(&planner, film, bytes: 12_000)
        XCTAssertGreaterThan(planner.ready(around: 100).ahead, 50)
    }

    // MARK: - 先后

    /// 一开始：手指旁边几秒的每一帧 → 前后 60 秒的关键帧 → 前后 60 秒隔一截备一张，和整部片子的关键帧轮着来
    /// → 前后 60 秒的每一帧 → 整部片子的关键帧之间。
    func testOrderOfErrands() {
        let film = Film()
        var planner = planner(film)
        planner.setKeyFrames(film.keyFrames)
        planner.skippable = 0.6
        planner.moved(to: 304)
        let errands = run(&planner, film)
        // 300～310 这一截解一次，往回 5 秒内还差 299～300，再一次；这时手指旁边几秒里就都有了
        XCTAssertTrue(errands[0...1].allSatisfy { isNearby($0) && !isCoarse($0) }, "\(errands.prefix(6))")
        guard case let .keyFrames(near) = errands[2] else { return XCTFail("\(errands.prefix(6))") }
        XCTAssertTrue(near.allSatisfy { abs($0 - 304) <= 60 })
        XCTAssertLessThan(abs(near[0] - 304), 20, "从手指往外备")
        let firstCoarse = errands.firstIndex(where: isCoarse) ?? 0
        let lastCoarse = errands.lastIndex(where: isCoarse) ?? 0
        XCTAssertGreaterThan(firstCoarse, 2)
        XCTAssertTrue(errands[firstCoarse...lastCoarse].contains(where: isKeyFrames), "头一遍和整部片子的关键帧轮着来")
        XCTAssertTrue(errands[firstCoarse...lastCoarse].allSatisfy { isCoarse($0) || isKeyFrames($0) })
        XCTAssertTrue(errands[lastCoarse...].contains { isNearby($0) && !isCoarse($0) }, "头一遍完了还要备每一帧")
        let firstBetween = errands.firstIndex(where: isBetween) ?? 0
        XCTAssertGreaterThan(firstBetween, errands.lastIndex(where: isNearby) ?? 0)
        XCTAssertGreaterThan(firstBetween, errands.lastIndex(where: isKeyFrames) ?? 0)
    }

    /// 头一遍：隔不到半秒就有一张，手指走到哪旁边都有，滑过去是顺的。没有能跳过的帧时省不了，不来这一遍。
    func testCoarsePassComesFirstWhenItSavesDecoding() {
        let film = Film(gop: 5)
        var planner = planner(film)
        planner.setKeyFrames(film.keyFrames)
        planner.skippable = 0.6
        planner.moved(to: 300)
        var rounds = 0
        while rounds < 100, planner.ready(around: 300).ahead < 59.5 || planner.ready(around: 300).behind < 59.5,
              case let .start(job) = planner.plan(at: 1) {
            work(&planner, film, job)
            rounds += 1
        }
        XCTAssertLessThan(planner.nearby.count, 1000, "每一帧都备是 3600 张")
        for time in stride(from: 241.0, to: 359, by: 0.13) {
            switch planner.prepared(at: time) {
            case let .exact(shown): XCTAssertEqual(shown, time, accuracy: 0.051)
            case let .rough(shown, gap):
                XCTAssertLessThan(gap, 0.55)
                XCTAssertLessThan(abs(shown - time), 0.28)
            default: XCTFail("\(time) 秒没有画面")
            }
        }
        run(&planner, film)
        guard case .exact = planner.prepared(at: 250.1) else { return XCTFail("后面每一帧都要有") }

        var plain = self.planner(film)
        plain.setKeyFrames(film.keyFrames)
        plain.moved(to: 300)
        XCTAssertFalse(run(&plain, film).contains(where: isCoarse))
    }

    /// 手指在进度条上飞快地划：先备它马上要经过的关键帧，从手指往前进的方向，一小批一小批来。
    func testFlyingFingerWantsKeyFramesFirst() {
        let film = Film(duration: 1200)
        var planner = planner(film)
        planner.setKeyFrames(film.keyFrames)
        planner.moved(to: 100)
        planner.scrubbingBegan(at: 100, source: .seekBar)
        planner.fingerMoved(to: 400, speed: 150)
        guard case let .start(job) = planner.plan(at: 1), case let .keyFrames(times) = job.errand else { return XCTFail() }
        XCTAssertEqual(times.first, 400)
        XCTAssertGreaterThan(times.last ?? 0, 440)
        XCTAssertEqual(times.count, ScrubOverview.shortBatch, "手指在动：一次少备几张，好随时换")
        XCTAssertEqual(planner.pace(for: job.errand, at: 1), .gentle(hurry: true))
    }

    /// 左右滑最多走 60 秒：再远的关键帧用不上，手指动的时候不去备。
    func testSwipeOnlyWantsKeyFramesItCanReach() {
        let film = Film(duration: 1200, gop: 5)
        var planner = planner(film)
        planner.setKeyFrames(film.keyFrames)
        planner.scrubbingBegan(at: 300, source: .swipe)
        planner.fingerMoved(to: 320, speed: 100)
        var wanted: [Double] = []
        while case let .start(job) = planner.plan(at: 1), case let .keyFrames(times) = job.errand {
            wanted += times
            work(&planner, film, job)
        }
        XCTAssertEqual(wanted.max() ?? 0, 360, accuracy: 0.1)
        XCTAssertGreaterThanOrEqual(wanted.min() ?? 0, 305)
    }

    /// 手指往前滑得比后台备得快：不跟在后面追，到手指前面的关键帧去等它；慢一点的就紧跟着。
    func testGetsAheadOfAFastFinger() {
        let film = Film(gop: 5)
        func next(_ speed: Double, from position: Double) -> ClosedRange<Double>? {
            var planner = planner(film)
            planner.setKeyFrames(film.keyFrames)
            for time in film.keyFrames { _ = planner.store(time: time, bytes: 40_000, forOverview: true) }
            planner.scrubbingBegan(at: position - (speed < 0 ? -1 : 1), source: .seekBar)
            planner.fingerMoved(to: position, speed: speed)
            guard case let .start(job) = planner.plan(at: 1), case let .nearby(range, _) = job.errand else { return nil }
            return range
        }
        // 每帧 2.5 毫秒、30 帧、歇一成半：后台每秒走 11 秒多片子
        XCTAssertEqual(next(9, from: 301)?.lowerBound ?? 0, 301, accuracy: 0.01, "追得上：就从手指这里备")
        XCTAssertEqual(next(40, from: 303.5)?.lowerBound ?? 0, 305, accuracy: 0.01, "追不上：到下一个关键帧等它")
        XCTAssertEqual(next(100, from: 304.5)?.lowerBound ?? 0, 310, accuracy: 0.01, "下一个也来不及了：再下一个")
        // 往回滑：从手指这一截的尾巴进来，后台从关键帧往后走，在中间碰头
        XCTAssertEqual(next(-20, from: 304.5)?.upperBound ?? 0, 304.5, accuracy: 0.01)
        XCTAssertLessThanOrEqual(next(-60, from: 301)?.upperBound ?? 999, 300.01, "剩得太少：直接备前面那一截")
    }

    /// 手上这一截追不上手指了：放下，换赶得上的；还赶得上就接着备。
    func testSwitchesToAStretchItCanReachInTime() {
        let film = Film(gop: 5)
        var planner = planner(film)
        planner.setKeyFrames(film.keyFrames)
        for time in film.keyFrames { _ = planner.store(time: time, bytes: 40_000, forOverview: true) }
        planner.scrubbingBegan(at: 299, source: .swipe)
        planner.fingerMoved(to: 301, speed: 9)
        guard case let .start(job) = planner.plan(at: 1) else { return XCTFail() }
        planner.began(job.id, span: 300...305)
        _ = planner.store(time: 301, bytes: 40_000)
        planner.fingerMoved(to: 301.5, speed: 9)
        XCTAssertEqual(planner.plan(at: 1.05), .nothing, "紧跟着手指：接着备")
        planner.fingerMoved(to: 304, speed: 40)
        XCTAssertEqual(planner.plan(at: 1.1), .stop)
        planner.finished(job.id, .stopped, at: 1.11)
        guard case let .start(next) = planner.plan(at: 1.11), case let .nearby(range, _) = next.errand else { return XCTFail() }
        XCTAssertGreaterThanOrEqual(range.lowerBound, 305)
        // 手指停下了：马上回头备它停的地方
        XCTAssertFalse(planner.fingerSlowed(to: 30))
        XCTAssertTrue(planner.fingerSlowed(to: 0))
        planner.began(next.id, span: 310...315)
        XCTAssertEqual(planner.plan(at: 1.2), .stop)
        planner.finished(next.id, .stopped, at: 1.21)
        guard case let .start(here) = planner.plan(at: 1.21), case let .nearby(near, _) = here.errand else { return XCTFail() }
        XCTAssertEqual(ScrubPrefetch.distance(from: 304, to: near), 0, accuracy: 0.01)
    }

    /// 手指飞快地划、后台正在备一小批关键帧：这一批马上就好（手机上几十毫秒）才等它；要半秒的机器，播放器自己跳更快。
    func testWaitsForKeyFramesOnlyWhenTheyAreQuick() {
        let film = Film(duration: 1200, gop: 2)
        /// `cost`：单独备一个关键帧要多久（秒），nil：还没量过
        func isWaiting(cost: Double?, delivered: Int = 0) -> Bool {
            var planner = planner(film)
            planner.setKeyFrames(film.keyFrames)
            planner.scrubbingBegan(at: 100, source: .seekBar)
            planner.fingerMoved(to: 200, speed: 100)
            if let cost {
                guard case let .start(first) = planner.plan(at: 1), case let .keyFrames(times) = first.errand else { XCTFail("先备关键帧"); return false }
                for time in times { _ = planner.store(time: time, bytes: 40_000, forOverview: true) }
                planner.finished(first.id, .done(tried: first.span), cost: cost, at: 1.1)
                XCTAssertEqual(planner.keyFrameCost, cost, accuracy: 0.0001, "头一次量到的直接算数")
            }
            planner.fingerMoved(to: 400, speed: 100)
            guard case let .start(job) = planner.plan(at: 1.2), case let .keyFrames(times) = job.errand else { XCTFail("接着备关键帧"); return false }
            XCTAssertEqual(times.count, ScrubOverview.shortBatch)
            for time in times.prefix(delivered) { _ = planner.store(time: time, bytes: 40_000, forOverview: true) }
            planner.fingerMoved(to: 430, speed: 100)
            if case .coming = planner.prepared(at: 430) { return true }
            return false
        }
        XCTAssertTrue(isWaiting(cost: nil), "没量过先按手机估")
        XCTAssertTrue(isWaiting(cost: 0.005))
        XCTAssertFalse(isWaiting(cost: 0.045), "云端的模拟器：一个要 45 毫秒，一批三分之一秒多")
        XCTAssertTrue(isWaiting(cost: 0.045, delivered: 7), "就差最后一张了")
    }

    /// 还没备到手指这边时，先换上离得最近的；远得在进度条上都看得出不是一个地方的不换，免得闪一下不相干的画面。
    func testDoesNotShowAPictureFromSomewhereElse() {
        let film = Film(duration: 1200, gop: 10)
        var planner = planner(film)
        planner.setKeyFrames(film.keyFrames)
        for time in film.keyFrames where time < 300 { _ = planner.store(time: time, bytes: 40_000, forOverview: true) }
        planner.scrubbingBegan(at: 100, source: .seekBar)
        planner.fingerMoved(to: 340, speed: 100)
        guard case .start = planner.plan(at: 1) else { return XCTFail() }
        guard case let .coming(near, _) = planner.prepared(at: 340) else { return XCTFail() }
        XCTAssertEqual(near, 290, "差 50 秒，在进度条上就在手指旁边")
        XCTAssertEqual(planner.wishes(at: 340, velocity: 0).first?.time, 290)
        planner.fingerMoved(to: 900, speed: 100)
        guard case let .coming(far, _) = planner.prepared(at: 900) else { return XCTFail() }
        XCTAssertNil(far)
        XCTAssertTrue(planner.wishes(at: 900, velocity: 0).isEmpty)
    }

    /// 后台眼看就到手指下：先等它，不让播放器跳（跳了后台就得让开）；还远、或者播放器已经在跳，就不等。
    func testSaysWhenThePictureIsAboutToArrive() {
        let film = Film(gop: 5)
        var planner = planner(film)
        planner.setKeyFrames(film.keyFrames)
        for time in film.keyFrames { _ = planner.store(time: time, bytes: 40_000, forOverview: true) }
        planner.scrubbingBegan(at: 100, source: .seekBar)
        planner.fingerMoved(to: 302, speed: 0)
        XCTAssertEqual(planner.prepared(at: 302), .rough(300, gap: 5), "后台还没往这边来")
        guard case let .start(job) = planner.plan(at: 1) else { return XCTFail() }
        planner.began(job.id, span: 300...305)
        XCTAssertEqual(planner.prepared(at: 302), .coming(300, gap: 5))
        // 解到 301.5 了：离得最近的换成它
        for n in 1...45 { _ = planner.store(time: 300 + Double(n) / 30, bytes: 40_000) }
        guard case let .coming(nearest?, _) = planner.prepared(at: 302) else { return XCTFail() }
        XCTAssertEqual(nearest, 301.5, accuracy: 0.001)
        planner.seekStarted(exact: true)
        if case .coming = planner.prepared(at: 302) { XCTFail("播放器在跳：后台让开了，不会到") }
        planner.seekEnded(at: 1.1)
        for n in 46...75 { _ = planner.store(time: 300 + Double(n) / 30, bytes: 40_000) }
        guard case .exact = planner.prepared(at: 302) else { return XCTFail() }

        // 解得慢的片子（一帧 30 毫秒，离关键帧 4 秒要解 3 秒多）：不等，让播放器跳
        var slow = self.planner(film)
        slow.setKeyFrames(film.keyFrames)
        slow.moved(to: 100)
        guard case let .start(first) = slow.plan(at: 1) else { return XCTFail() }
        work(&slow, film, first, cost: 0.06)
        for time in film.keyFrames { _ = slow.store(time: time, bytes: 40_000, forOverview: true) }
        slow.scrubbingBegan(at: 100, source: .seekBar)
        slow.fingerMoved(to: 304, speed: 0)
        guard case let .start(second) = slow.plan(at: 1) else { return XCTFail() }
        slow.began(second.id, span: 300...305)
        XCTAssertEqual(slow.prepared(at: 304), .rough(305, gap: 5))
    }

    /// 一下按到远处、离前面的关键帧还有一大截：先隔一截备一张，早一点换上；离得近就直接备每一帧。
    func testPressingFarAwayStartsWithACoarsePass() {
        let film = Film()
        func first(_ position: Double, finger: Bool = true) -> Bool? {
            var planner = planner(film)
            planner.setKeyFrames(film.keyFrames)
            planner.skippable = 0.6
            if finger {
                planner.scrubbingBegan(at: 100, source: .seekBar)
                planner.fingerMoved(to: position, speed: 0)
            } else {
                planner.moved(to: position)
            }
            guard case let .start(job) = planner.plan(at: 1), case let .nearby(_, coarse) = job.errand else { return nil }
            return coarse
        }
        XCTAssertEqual(first(308), true)
        XCTAssertEqual(first(300.5), false)
        XCTAssertEqual(first(308, finger: false), false, "没有手指在等：直接备每一帧，不多解一遍")
    }

    /// 都备好的地方滑动、播放：不重复备；一张都不会存两遍。
    func testNothingToDoWhenEverythingIsReady() {
        let film = Film(duration: 90, gop: 2)
        var planner = planner(film)
        planner.setKeyFrames(film.keyFrames)
        planner.moved(to: 40)
        run(&planner, film)
        XCTAssertEqual(planner.plan(at: 20), .nothing)
        XCTAssertEqual(planner.nearby.byteCount, planner.byteCount, "整部片子那套就是前后 60 秒里的几张，不多占内存")
    }

    /// 一下跳到别处：放下手上的，先备手指旁边的；补密、关键帧也一样让开。
    func testDropsFarWorkAfterAJump() {
        let film = Film()
        var planner = planner(film)
        planner.setKeyFrames(film.keyFrames)
        planner.moved(to: 300)
        guard case let .start(job) = planner.plan(at: 1) else { return XCTFail() }
        planner.began(job.id, span: 300...310)
        planner.moved(to: 500)
        XCTAssertEqual(planner.plan(at: 1.1), .stop)
        XCTAssertEqual(planner.plan(at: 1.1), .nothing, "只叫停一次")
        planner.finished(job.id, .stopped, at: 1.2)
        guard case let .start(next) = planner.plan(at: 1.2), case let .nearby(range, _) = next.errand else { return XCTFail() }
        XCTAssertEqual(ScrubPrefetch.distance(from: 500, to: range), 0, accuracy: 0.01)

        // 正在补密：手指到了没备好的地方，马上让开
        var idle = self.planner(film)
        idle.setKeyFrames(film.keyFrames)
        idle.moved(to: 300)
        var between: ScrubPlanner.Job?
        while between == nil, case let .start(job) = idle.plan(at: 1) {
            if case .between = job.errand { between = job } else { work(&idle, film, job, now: 1) }
        }
        XCTAssertNotNil(between)
        idle.moved(to: 303)
        XCTAssertEqual(idle.plan(at: 2), .nothing, "旁边都有：接着补")
        idle.moved(to: 450)
        XCTAssertEqual(idle.plan(at: 2), .stop)
    }

    /// 上一趟的结果晚到了（清空过、换了一趟）：不作数。
    func testLateResultsAreIgnored() {
        let film = Film()
        var planner = planner(film)
        planner.moved(to: 300)
        guard case let .start(job) = planner.plan(at: 1) else { return XCTFail() }
        XCTAssertNil(planner.finished(job.id + 5, .done(tried: 0...600), at: 1))
        XCTAssertNotNil(planner.job)
        XCTAssertTrue(planner.stopJob())
        planner.clear()
        planner.finished(job.id, .done(tried: 0...600), counts: false, at: 1)
        guard case .start = planner.plan(at: 1) else { return XCTFail("清空后要重新备") }
    }

    /// 解不出画面的地方（坏的片段）不反复备。
    func testDoesNotRetryBrokenParts() {
        let film = Film(duration: 60)
        var planner = planner(film)
        planner.setKeyFrames(film.keyFrames)
        planner.moved(to: 30)
        var errands = 0
        while errands < 100, case let .start(job) = planner.plan(at: 1) {
            errands += 1
            switch job.errand {
            case let .nearby(range, _), let .between(range):
                let (span, times) = film.decode(range)
                for time in times where !(20..<30).contains(time) { _ = planner.store(time: time, bytes: 40_000) }
                planner.finished(job.id, .done(tried: span), at: 1)
            case let .keyFrames(times):
                planner.finished(job.id, .done(tried: times.min()!...times.max()!), at: 1)
            }
        }
        XCTAssertLessThan(errands, 20)
        XCTAssertNil(planner.job)
    }

    // MARK: - 用多大力气

    private let near = ScrubErrand.nearby(290...300, coarse: false)
    private let keys = ScrubErrand.keyFrames([10, 20])
    private let between = ScrubErrand.between(100...110)

    func testFillGivesWayToThePlayer() {
        let film = Film()
        var planner = planner(film)
        planner.moved(to: 300)
        XCTAssertEqual(planner.pace(for: near, at: 5), .full, "暂停着、没人动：全速")

        // 播放器在精确跳转、在等数据：不管什么时候、备什么都让开（1.3.3 的教训）
        for playing in [false, true] {
            for moving in [false, true] {
                for errand in [near, keys, between] {
                    var busy = planner
                    busy.playerChanged(isPlaying: playing, isBuffering: false, at: 0)
                    if moving { busy.fingerDown() }
                    busy.seekStarted(exact: true)
                    XCTAssertEqual(busy.pace(for: errand, at: 5), .paused)
                    busy.seekEnded(at: 5)
                    XCTAssertNotEqual(busy.pace(for: errand, at: 5), .paused)
                    busy.playerChanged(isPlaying: playing, isBuffering: true, at: 0)
                    XCTAssertEqual(busy.pace(for: errand, at: 5), .paused)
                }
            }
        }
        // 跳关键帧：只解一张。整部片子的关键帧接着备，备好了播放器就不用再跳
        planner.seekStarted(exact: false)
        XCTAssertEqual(planner.pace(for: near, at: 5), .paused)
        XCTAssertEqual(planner.pace(for: keys, at: 5), .gentle(hurry: true))
    }

    /// 1.5：手指动的时候也接着备，手上只放两张；手指前面不到 30 秒就赶一赶。1.4 这时基本停工。
    func testKeepsPreparingWhileTheFingerMoves() {
        let film = Film()
        var planner = planner(film)
        planner.moved(to: 300)
        planner.scrubbingBegan(at: 300, source: .swipe)
        XCTAssertEqual(planner.pace(for: near, at: 5), .gentle(hurry: true))
        XCTAssertEqual(ScrubFillPace.gentle(hurry: true).atHand, 2)
        // 前面 40 秒都备好了：不赶
        for n in 0...(40 * 30) { _ = planner.store(time: 300 + Double(n) / 30, bytes: 40_000) }
        planner.fingerMoved(to: 301, speed: 20)
        XCTAssertEqual(planner.pace(for: near, at: 5), .gentle(hurry: false))
        // 往回滑：回头那边一点都没有
        planner.fingerMoved(to: 300.5, speed: -20)
        XCTAssertEqual(planner.pace(for: near, at: 5), .gentle(hurry: true))
        planner.fingerRested()
        XCTAssertEqual(planner.pace(for: near, at: 5), .full)
    }

    /// 1.5：播放时先赶到前后各 45 秒，够了再放慢；补密一直慢慢来。
    func testHurriesWhilePlayingUntilEnoughIsReady() {
        let film = Film()
        var planner = planner(film)
        planner.moved(to: 300)
        planner.playerChanged(isPlaying: true, isBuffering: false, at: 5)
        XCTAssertEqual(planner.pace(for: near, at: 5.1), .alongside(hurry: false), "刚开始放：先让播放器缓口气")
        XCTAssertEqual(planner.pace(for: near, at: 5.4), .alongside(hurry: true))
        XCTAssertEqual(planner.pace(for: between, at: 5.4), .alongside(hurry: false))
        for n in 0...(46 * 30) { _ = planner.store(time: 300 + Double(n) / 30, bytes: 40_000) }
        XCTAssertEqual(planner.pace(for: near, at: 6), .alongside(hurry: true), "往回的还没有")
        for n in 1...(46 * 30) { _ = planner.store(time: 300 - Double(n) / 30, bytes: 40_000) }
        XCTAssertEqual(planner.pace(for: near, at: 6), .alongside(hurry: false))
        // 刚跳到别处：又赶
        planner.seekStarted(exact: true)
        planner.moved(to: 500)
        planner.seekEnded(at: 7)
        XCTAssertEqual(planner.pace(for: near, at: 7.1), .alongside(hurry: false))
        XCTAssertEqual(planner.pace(for: near, at: 7.4), .alongside(hurry: true))
        // 省电模式、手机很烫：播放时不备，暂停着慢慢备
        planner.savePower = true
        XCTAssertEqual(planner.pace(for: near, at: 8), .paused)
        planner.playerChanged(isPlaying: false, isBuffering: false, at: 8)
        XCTAssertEqual(planner.pace(for: near, at: 8), .gentle(hurry: false))
    }

    /// 片头、片尾：那一边本来就没有 45 秒，备到头就算够。
    func testEnoughAtTheEdgesOfTheFilm() {
        let film = Film()
        for position in [3.0, 0, 597, 600] {
            var planner = planner(film)
            planner.moved(to: position)
            planner.playerChanged(isPlaying: true, isBuffering: false, at: 0)
            XCTAssertEqual(planner.pace(for: near, at: 5), .alongside(hurry: true))
            for n in 0...(50 * 30) {
                for time in [position + Double(n) / 30, position - Double(n) / 30] where (0.1...599.85).contains(time) {
                    _ = planner.store(time: time, bytes: 40_000)
                }
            }
            XCTAssertEqual(planner.pace(for: near, at: 5), .alongside(hurry: false), "\(position) 秒")
        }
    }

    /// 播放时备得比播得慢：先停着，过一阵再试；暂停了照样全速备。
    func testStopsWhilePlayingWhenItCannotKeepUp() {
        let film = Film()
        var planner = planner(film)
        planner.moved(to: 300)
        planner.playerChanged(isPlaying: true, isBuffering: false, at: 0)
        guard case let .start(job) = planner.plan(at: 5) else { return XCTFail() }
        planner.finished(job.id, .tooSlow, at: 6)
        XCTAssertTrue(planner.fallsBehind(at: 7))
        XCTAssertEqual(planner.pace(for: near, at: 7), .paused)
        XCTAssertEqual(planner.plan(at: 7), .nothing)
        guard case .start = planner.plan(at: 17) else { return XCTFail("10 秒后再试") }
        planner.playerChanged(isPlaying: false, isBuffering: false, at: 7)
        XCTAssertEqual(planner.pace(for: near, at: 7), .full)
    }

    /// 最后一道保险：播放器真的掉帧了，接下来一阵不赶着备；过后再赶。
    func testStopsRushingWhenPlaybackStutters() {
        let film = Film()
        var planner = planner(film)
        planner.moved(to: 200)
        planner.playerChanged(isPlaying: true, isBuffering: false, at: 0)
        let errand = ScrubErrand.nearby(200...201, coarse: false)
        XCTAssertEqual(planner.pace(for: errand, at: 5), .alongside(hurry: true))

        // 刚开始放的头两秒，数还没准，不算
        planner.playbackSeen(rate: 5, nominal: 30, at: 0.5)
        planner.playbackSeen(rate: 9, nominal: 30, at: 1.0)
        planner.playbackSeen(rate: 12, nominal: 30, at: 1.5)
        XCTAssertFalse(planner.isCautious(at: 1.6))

        // 偶尔低一次不算；系统还没给出数（0）也不算
        planner.playbackSeen(rate: 24, nominal: 30, at: 5)
        planner.playbackSeen(rate: 29.6, nominal: 30, at: 5.5)
        planner.playbackSeen(rate: 24, nominal: 30, at: 6)
        planner.playbackSeen(rate: 0, nominal: 30, at: 6.5)
        planner.playbackSeen(rate: 24, nominal: 30, at: 7)
        XCTAssertFalse(planner.isCautious(at: 7))
        XCTAssertEqual(planner.pace(for: errand, at: 7), .alongside(hurry: true))

        // 连着两次都低：放慢
        planner.playbackSeen(rate: 24, nominal: 30, at: 7.5)
        XCTAssertTrue(planner.isCautious(at: 7.5))
        XCTAssertEqual(planner.pace(for: errand, at: 7.5), .alongside(hurry: false))
        XCTAssertEqual(planner.pace(for: .keyFrames([10]), at: 7.5), .alongside(hurry: false))
        // 过一阵再赶
        XCTAssertEqual(planner.pace(for: errand, at: 7.5 + ScrubPlanner.caution), .alongside(hurry: true))

        // 暂停着没有播放可耽误，照样全速
        planner.playerChanged(isPlaying: false, isBuffering: false, at: 8)
        XCTAssertEqual(planner.pace(for: errand, at: 8), .full)
        // 跳转时也不看
        planner.playerChanged(isPlaying: true, isBuffering: false, at: 40)
        planner.seekStarted(exact: true)
        planner.playbackSeen(rate: 3, nominal: 30, at: 50)
        planner.playbackSeen(rate: 3, nominal: 30, at: 50.5)
        XCTAssertFalse(planner.isCautious(at: 51))
    }

    /// 长按 2 倍速：播放器自己就要多解一倍的画面，后台不赶；松开再赶。
    func testDoesNotRushAtDoubleSpeed() {
        let film = Film()
        var planner = planner(film)
        planner.moved(to: 200)
        planner.playerChanged(isPlaying: true, isBuffering: false, at: 0)
        let errand = ScrubErrand.nearby(200...201, coarse: false)
        planner.speedChanged(isSpedUp: true, at: 4)
        XCTAssertEqual(planner.pace(for: errand, at: 5), .alongside(hurry: false))
        XCTAssertEqual(planner.pace(for: .keyFrames([10]), at: 5), .alongside(hurry: false))
        planner.speedChanged(isSpedUp: false, at: 6)
        XCTAssertEqual(planner.pace(for: errand, at: 6.1), .alongside(hurry: false), "刚换快慢，让播放器缓口气")
        XCTAssertEqual(planner.pace(for: errand, at: 6.4), .alongside(hurry: true))
        // 换快慢时播放器会报一下「在等」，不是真的读不过来
        planner.speedChanged(isSpedUp: true, at: 10)
        planner.playerChanged(isPlaying: false, isBuffering: true, at: 10.05)
        planner.playerChanged(isPlaying: true, isBuffering: false, at: 10.1)
        XCTAssertFalse(planner.isCautious(at: 11))
    }

    /// 放着放着停下来等数据（网络硬盘、很慢的移动硬盘）：接下来一阵后台不赶。刚开始放、刚跳完、自己按的暂停都不算。
    func testEasesOffAfterPlaybackStalls() {
        let film = Film()
        var planner = planner(film)
        planner.moved(to: 200)
        let errand = ScrubErrand.nearby(200...201, coarse: false)
        planner.playerChanged(isPlaying: true, isBuffering: false, at: 0)
        planner.playerChanged(isPlaying: false, isBuffering: true, at: 0.8)
        XCTAssertFalse(planner.isCautious(at: 0.9), "刚开始放")
        planner.playerChanged(isPlaying: true, isBuffering: false, at: 1)
        planner.playerChanged(isPlaying: false, isBuffering: false, at: 10)
        XCTAssertFalse(planner.isCautious(at: 10.1), "按了暂停")
        planner.playerChanged(isPlaying: true, isBuffering: false, at: 11)
        planner.seekStarted(exact: true)
        planner.playerChanged(isPlaying: false, isBuffering: true, at: 20)
        XCTAssertFalse(planner.isCautious(at: 20.1), "正在跳")
        planner.seekEnded(at: 20.2)
        planner.playerChanged(isPlaying: true, isBuffering: false, at: 20.3)
        XCTAssertEqual(planner.pace(for: errand, at: 29), .alongside(hurry: true))

        planner.playerChanged(isPlaying: false, isBuffering: true, at: 30)
        XCTAssertEqual(planner.pace(for: errand, at: 30.5), .paused, "等数据时一律让开")
        planner.playerChanged(isPlaying: true, isBuffering: false, at: 31)
        XCTAssertEqual(planner.pace(for: errand, at: 32), .alongside(hurry: false))
        XCTAssertEqual(planner.pace(for: errand, at: 30.1 + ScrubPlanner.caution), .alongside(hurry: true))
    }

    /// 片子在网络硬盘上：只备前后 60 秒，不把整个文件读一遍；清空重来以后也一样。
    func testOnlyNearbyOnANetworkDrive() {
        let film = Film()
        var planner = planner(film)
        planner.onlyNearby = true
        planner.setKeyFrames(film.keyFrames)
        planner.moved(to: 300)
        for _ in 0..<2 {
            let errands = run(&planner, film)
            XCTAssertFalse(errands.isEmpty)
            XCTAssertFalse(errands.contains { if case .nearby = $0 { return false } else { return true } }, "只该有前后 60 秒的")
            XCTAssertGreaterThan(planner.ready(around: 300).ahead, 55)
            XCTAssertEqual(planner.overview.pending.count, 0)
            XCTAssertNil(planner.prepared(at: 30), "远处让播放器跳")
            planner.clear()
        }
    }

    /// 播放时从播放器抄来的画面，不是手上这一趟解出来的：不能当成「已经解到那里了」。
    func testCapturedPicturesDoNotCountAsProgress() {
        let film = Film()
        var planner = planner(film)
        planner.moved(to: 205)
        guard case let .start(job) = planner.plan(at: 1) else { return XCTFail("该开始备") }
        planner.began(job.id, span: 200...210)
        XCTAssertNotNil(planner.store(time: 205, bytes: 48_000, captured: true).id)
        XCTAssertNil(planner.job?.reached)
        XCTAssertNotNil(planner.store(time: 201, bytes: 48_000).id)
        XCTAssertEqual(planner.job?.reached, 201)
        _ = planner.store(time: 205.1, bytes: 48_000, captured: true)
        XCTAssertEqual(planner.job?.reached, 201)
    }

    /// 没下载完的片子，后面的关键帧读不出来：试几次就不备了，已经有的接着用，前后 60 秒照样备。
    func testSkipsKeyFramesThatCannotBeRead() {
        let film = Film()
        var planner = planner(film)
        planner.moved(to: 200)
        planner.setKeyFrames(film.keyFrames)
        // 400 秒以前的读得出来
        var failures = 0, errands = 0
        while errands < 400, case let .start(job) = planner.plan(at: 1) {
            errands += 1
            if case let .keyFrames(times) = job.errand, times.allSatisfy({ $0 >= 400 }) {
                failures += 1
                planner.finished(job.id, .failed, at: 1)
            } else if job.span.lowerBound >= 400 {
                planner.finished(job.id, .failed, at: 1)
            } else {
                work(&planner, film, job)
                for entry in planner.overview.index.entries where entry.time >= 400 { planner.remove(id: entry.id) }
            }
        }
        XCTAssertLessThan(errands, 400, "一直在试")
        XCTAssertLessThanOrEqual(failures, ScrubPlanner.keyFrameTries)
        XCTAssertTrue(planner.overview.hasEveryKeyFrame)
        XCTAssertGreaterThanOrEqual(planner.ready(around: 200).ahead, 59)
        XCTAssertGreaterThanOrEqual(planner.ready(around: 200).behind, 59)
        // 前半截的整部片子那套照用
        guard case let .rough(time, gap)? = planner.prepared(at: 73.2) else { return XCTFail("该有") }
        XCTAssertEqual(time, 73.2, accuracy: gap)
        XCTAssertLessThan(gap, 1.5)
    }

    /// 解码器偶尔用不了一下：关键帧隔一会儿再试，不会因此缺一块。
    func testRetriesKeyFramesAfterAHiccup() {
        let film = Film()
        var planner = planner(film)
        planner.moved(to: 200)
        planner.setKeyFrames(film.keyFrames)
        var stumbles = 0, errands = 0
        while errands < 400, case let .start(job) = planner.plan(at: 1) {
            errands += 1
            if case .keyFrames = job.errand, stumbles < 2 {
                stumbles += 1
                planner.finished(job.id, .failed, at: 1)
            } else {
                work(&planner, film, job)
            }
        }
        XCTAssertEqual(stumbles, 2)
        XCTAssertTrue(planner.overview.index.uncovered(in: 0...film.duration - 1).isEmpty)
    }

    /// 看不了目录的片子：没有整部片子那套，前后 60 秒照样备。
    func testNoOverviewWithoutADirectory() {
        let film = Film()
        var planner = planner(film)
        planner.moved(to: 200)
        planner.setKeyFrames(nil)
        let errands = run(&planner, film)
        XCTAssertFalse(errands.contains(where: isKeyFrames))
        XCTAssertFalse(errands.contains(where: isBetween))
        XCTAssertGreaterThanOrEqual(planner.ready(around: 200).ahead, 59)
        XCTAssertGreaterThanOrEqual(planner.ready(around: 200).behind, 59)
        XCTAssertNil(planner.prepared(at: 500))
        // 清空以后也不会冒出来
        planner.clear()
        XCTAssertFalse(run(&planner, film).contains(where: isKeyFrames))
    }

    /// 改存没压缩的小图：整部片子那套少备一些重新来，不占着老的不放。
    func testPlainPicturesStartOver() {
        let film = Film()
        var planner = planner(film)
        planner.setKeyFrames(film.keyFrames)
        planner.moved(to: 300)
        run(&planner, film)
        let before = planner.byteCount
        let dropped = planner.usePlainPictures(bytesPerPicture: 450_000)
        XCTAssertFalse(dropped.isEmpty)
        XCTAssertLessThan(planner.byteCount, before)
        XCTAssertTrue(planner.usePlainPictures(bytesPerPicture: 450_000).isEmpty, "只改一次")
        run(&planner, film, bytes: 450_000)
        XCTAssertLessThanOrEqual(planner.byteCount, 262 * megabyte)
        XCTAssertGreaterThan(planner.overview.index.count, 50)
        XCTAssertGreaterThan(planner.ready(around: 300).ahead, 8)
    }

    // MARK: - 整部片子那套

    /// 那里的关键帧还没备到：不拿远处的一张冒充，让播放器自己跳。
    func testDoesNotShowFarPicturesWhileKeyFramesAreMissing() {
        let film = Film(duration: 1200)
        var planner = planner(film)
        planner.setKeyFrames(film.keyFrames)
        for time in stride(from: 0.0, through: 200, by: 10) { _ = planner.store(time: time, bytes: 40_000, forOverview: true) }
        XCTAssertEqual(planner.prepared(at: 104), .rough(100, gap: 10))
        XCTAssertEqual(planner.prepared(at: 106), .rough(110, gap: 10))
        XCTAssertNil(planner.prepared(at: 700), "离得最近的是 200 秒那张，差太远")
        // 这一截本来就没有别的关键帧：最近的一张就是最好的
        planner.scrubbingBegan(at: 100, source: .seekBar)
        planner.fingerMoved(to: 101, speed: 2000)
        while case let .start(job) = planner.plan(at: 1) {
            guard case let .keyFrames(times) = job.errand else {
                planner.finished(job.id, .stopped, at: 1)
                break
            }
            for time in times where time < 500 || time > 600 { _ = planner.store(time: time, bytes: 40_000, forOverview: true) }
            planner.finished(job.id, .done(tried: job.span), at: 1)
        }
        XCTAssertEqual(planner.prepared(at: 520), .rough(490, gap: 120))
    }

    /// 手指走得快：先解开前面要用的几张，不重样。
    func testWishesLookAheadInTheOverview() {
        let film = Film(duration: 1200)
        var planner = planner(film)
        planner.setKeyFrames(film.keyFrames)
        for time in film.keyFrames { _ = planner.store(time: time, bytes: 40_000, forOverview: true) }
        planner.scrubbingBegan(at: 0, source: .seekBar)
        planner.fingerMoved(to: 500, speed: 1200)
        while case let .start(job) = planner.plan(at: 1), case .keyFrames = job.errand { planner.finished(job.id, .done(tried: job.span), at: 1) }
        let wishes = planner.wishes(at: 500, velocity: 1200)
        XCTAssertEqual(wishes.map(\.time), [500, 510, 520, 530, 540, 550])
        XCTAssertEqual(Set(wishes.map(\.id)).count, wishes.count)
    }

    // MARK: - 节奏

    private func share(_ cost: Double, fps: Double, hurry: Bool) -> Double {
        let rest = ScrubFillRhythm.rest(afterBusy: 0.05, cost: cost, frameDuration: 1 / fps, hurry: hurry)
        return 0.05 / (0.05 + rest)
    }

    /// 播放中备画面：快的机器赶的时候用八成多的时间，平时一半；慢的机器、费力的片子少用。
    func testRestWhilePlaying() {
        XCTAssertEqual(share(0.002, fps: 24, hurry: true), 0.85, accuracy: 0.01, "手机解 1080p 一张两三毫秒")
        XCTAssertEqual(share(0.0025, fps: 30, hurry: true), 0.85, accuracy: 0.05)
        XCTAssertEqual(share(0.003, fps: 24, hurry: false), 0.5, accuracy: 0.01)
        XCTAssertEqual(share(0.006, fps: 60, hurry: true), 0.42, accuracy: 0.02, "4K 60 帧：播放器自己就要用掉三成多")
        XCTAssertEqual(share(0.006, fps: 60, hurry: false), 0.24, accuracy: 0.01)
        XCTAssertLessThan(share(0.040, fps: 24, hurry: true), 0.17, "解不动的机器")
        // 播放器要用的、后台要用的加起来，始终留有余地
        for cost in stride(from: 0.0005, to: 0.012, by: 0.0005) {
            for fps in [24.0, 30, 60] where cost * fps < 0.5 {
                XCTAssertLessThan(share(cost, fps: fps, hurry: true) + cost * fps, 0.95, "\(cost) 秒一张、每秒 \(fps) 张")
            }
        }
        XCTAssertEqual(ScrubFillRhythm.rest(afterBusy: 0, cost: 0.002, frameDuration: 1.0 / 24, hurry: true), 0)
        XCTAssertLessThanOrEqual(ScrubFillRhythm.rest(afterBusy: 3, cost: 0.5, frameDuration: 1.0 / 24, hurry: false), 0.5, "最多歇半秒，好随时换快慢")
    }

    func testRhythmWorksInShortStretches() {
        var rhythm = ScrubFillRhythm(frameDuration: 1.0 / 30)
        XCTAssertNil(rhythm.cost)
        var rests = 0
        var pictures = 0
        for _ in 0..<100 {
            if let stop = rhythm.worked(seconds: 0.0025, hurry: true) {
                rests += 1
                pictures += stop.pictures
                XCTAssertEqual(stop.busy, 0.05, accuracy: 0.003)
                XCTAssertLessThan(stop.rest, 0.012, "赶的时候一次只歇十毫秒左右")
            }
        }
        XCTAssertEqual(rests, 5)
        XCTAssertEqual(pictures, 100)
        XCTAssertEqual(rhythm.cost ?? 0, 0.0025, accuracy: 0.0002)
        // 慢的机器：一张就超过 50 毫秒，也至少凑够 4 张再算
        var slow = ScrubFillRhythm(frameDuration: 1.0 / 30)
        XCTAssertNil(slow.worked(seconds: 0.08, hurry: true))
        XCTAssertNil(slow.worked(seconds: 0.08, hurry: true))
        XCTAssertNil(slow.worked(seconds: 0.08, hurry: true))
        XCTAssertNotNil(slow.worked(seconds: 0.08, hurry: true))
    }

    // MARK: - 每张压多大

    /// 编码器总是多给六成多（手机上看到的）：量着往回调，几次以后就差不多了。
    func testPictureSizeSettles() {
        for overshoot in [1.67, 1.0, 0.7, 3.0] {
            var diet = ScrubPictureDiet(wanted: 48_000)
            var recent: [Int] = []
            for n in 0..<600 {
                // 要得少，给得也少，但不是一比一
                let size = Int(48_000 * overshoot * pow(diet.factor, 0.8) * (n % 2 == 0 ? 1.1 : 0.9))
                _ = diet.packed(size: size)
                if n >= 400 { recent.append(size) }
            }
            let average = Double(recent.reduce(0, +)) / Double(recent.count)
            // 0.7 倍的：最多只多要一成，画面简单的地方本来就不用那么大
            XCTAssertLessThan(average, 48_000 * 1.1, "多给 \(overshoot) 倍")
            if overshoot >= 1 { XCTAssertGreaterThan(average, 48_000 * 0.85) }
        }
    }

    func testPictureSizeIgnoresSmallDifferences() {
        var diet = ScrubPictureDiet(wanted: 48_000)
        for n in 0..<200 { XCTAssertFalse(diet.packed(size: n % 2 == 0 ? 46_000 : 52_000)) }
        XCTAssertEqual(diet.factor, 1)
        // 特别难压的画面：最少也要原定的两成，不会糊成一团
        for _ in 0..<2000 { _ = diet.packed(size: 400_000) }
        XCTAssertEqual(diet.factor, ScrubPictureDiet.range.lowerBound, accuracy: 0.001)
    }
}

import XCTest
@testable import InfuseCore

/// 1.2.1：往回拖用的画面缓存（目录、该解哪一段、内存满了扔哪些），以及 ScrubCore 什么时候用缓存。
final class FrameCacheTests: XCTestCase {
    private let frame = 1.0 / 120 // 120Hz 屏幕

    /// 放进 `range` 里每秒 30 帧的画面（像播放 / 解码时那样一帧帧送进来），返回存下的张数。
    @discardableResult
    private func fill(_ index: inout ScrubFrameIndex, _ range: ClosedRange<Double>, nextID: inout Int) -> Int {
        var stored = 0
        var time = range.lowerBound
        while time <= range.upperBound + 1e-9 {
            if index.insert(time: time, id: nextID) {
                stored += 1
                nextID += 1
            }
            time += 1.0 / 30
        }
        return stored
    }

    // MARK: - 目录

    func testKeepsAboutFifteenFramesPerSecond() {
        var index = ScrubFrameIndex()
        var id = 0
        let stored = fill(&index, 10...20, nextID: &id)
        XCTAssertEqual(Double(stored), 150, accuracy: 2, "每秒 30 帧的视频应该每秒存约 15 张")
        // 再送一遍同样的画面：一张也不重复存
        XCTAssertEqual(fill(&index, 10...20, nextID: &id), 0)
        XCTAssertEqual(index.entries.map(\.time), index.entries.map(\.time).sorted())
    }

    func testRejectsBadTimes() {
        var index = ScrubFrameIndex()
        XCTAssertFalse(index.insert(time: .nan, id: 1))
        XCTAssertFalse(index.insert(time: -1, id: 2))
        XCTAssertTrue(index.isEmpty)
    }

    func testNearestFrameWithinGap() {
        var index = ScrubFrameIndex()
        var id = 0
        fill(&index, 10...20, nextID: &id)
        let hit = index.nearest(to: 15.01)
        XCTAssertNotNil(hit)
        XCTAssertEqual(hit?.time ?? 0, 15.01, accuracy: ScrubFrameIndex.spacing)
        // 缓存范围外
        XCTAssertNil(index.nearest(to: 9))
        XCTAssertNil(index.nearest(to: 21))
        // 边上一点点：还算有
        XCTAssertNotNil(index.nearest(to: 9.9))
    }

    func testLowFrameRateVideoIsNotFullOfHoles() {
        var index = ScrubFrameIndex()
        index.frameDuration = 0.5 // 每秒 2 帧
        for (n, time) in stride(from: 0.0, through: 10, by: 0.5).enumerated() {
            index.insert(time: time, id: n)
        }
        XCTAssertNotNil(index.nearest(to: 5.25))
        XCTAssertTrue(index.uncovered(in: 0...10).isEmpty)
    }

    func testUncoveredParts() {
        var index = ScrubFrameIndex()
        var id = 0
        fill(&index, 10...20, nextID: &id)
        fill(&index, 25...30, nextID: &id)
        let gaps = index.uncovered(in: 0...30)
        XCTAssertEqual(gaps.count, 2)
        XCTAssertEqual(gaps[0].lowerBound, 0, accuracy: 1e-9)
        XCTAssertEqual(gaps[0].upperBound, 10, accuracy: 0.2)
        XCTAssertEqual(gaps[1].lowerBound, 20, accuracy: 0.2)
        XCTAssertEqual(gaps[1].upperBound, 25, accuracy: 0.2)
        XCTAssertTrue(index.uncovered(in: 12...18).isEmpty)
    }

    func testEvictsFarthestAndPrefersDroppingFramesAhead() {
        var index = ScrubFrameIndex()
        var id = 0
        fill(&index, 0...40, nextID: &id)
        let before = index.count
        let removed = index.evict(toCount: 150, around: 20)
        XCTAssertEqual(removed.count, before - 150)
        XCTAssertEqual(index.count, 150)
        let times = index.entries.map(\.time)
        // 留下的是 20 秒附近的，而且 20 秒之前留得多（往回拖要的是前面的画面）
        let behind = times.filter { $0 <= 20 }.count
        let ahead = times.filter { $0 > 20 }.count
        XCTAssertGreaterThan(behind, ahead)
        XCTAssertGreaterThan(times.min() ?? 0, 5)
        XCTAssertLessThan(times.max() ?? 99, 30)
        // 没超过就不扔
        XCTAssertTrue(index.evict(toCount: 500, around: 20).isEmpty)
    }

    func testRemoveAllReturnsEveryID() {
        var index = ScrubFrameIndex()
        var id = 0
        let stored = fill(&index, 0...2, nextID: &id)
        XCTAssertEqual(index.removeAll().count, stored)
        XCTAssertTrue(index.isEmpty)
    }

    // MARK: - 下一段解哪里

    func testPrefetchStartsRightBehindTheAnchor() {
        let index = ScrubFrameIndex()
        let range = ScrubPrefetch.nextRange(index: index, anchor: 60, window: 20, chunk: 4, duration: 100)
        XCTAssertEqual(range, 56...60)
    }

    func testPrefetchWalksBackwardChunkByChunk() {
        var index = ScrubFrameIndex()
        var id = 0
        var anchors: [ClosedRange<Double>] = []
        while let range = ScrubPrefetch.nextRange(index: index, anchor: 60, window: 20, chunk: 4, duration: 100) {
            anchors.append(range)
            fill(&index, range, nextID: &id)
            XCTAssertLessThan(anchors.count, 20, "停不下来")
            if anchors.count >= 20 { break }
        }
        XCTAssertEqual(anchors.first?.upperBound ?? 0, 60, accuracy: 1e-9)
        // 一段比一段早，最后盖满 40～60 秒
        let uppers = anchors.map(\.upperBound)
        XCTAssertEqual(uppers, uppers.sorted(by: >))
        XCTAssertTrue(index.uncovered(in: 40...60).isEmpty)
        XCTAssertLessThanOrEqual(anchors.count, 7)
    }

    func testPrefetchFillsHolesNearestFirst() {
        var index = ScrubFrameIndex()
        var id = 0
        fill(&index, 45...60, nextID: &id)
        fill(&index, 30...38, nextID: &id)
        let range = ScrubPrefetch.nextRange(index: index, anchor: 60, window: 30, chunk: 4, duration: 100)
        XCTAssertNotNil(range)
        XCTAssertEqual(range?.upperBound ?? 0, 45, accuracy: 0.2)
        XCTAssertEqual(range?.lowerBound ?? 0, 41, accuracy: 0.2)
    }

    func testPrefetchClampsToVideoAndSkipsTriedParts() {
        let index = ScrubFrameIndex()
        // 片头：不会解到 0 之前
        XCTAssertEqual(ScrubPrefetch.nextRange(index: index, anchor: 1.5, window: 20, chunk: 4, duration: 100), 0...1.5)
        XCTAssertNil(ScrubPrefetch.nextRange(index: index, anchor: 0, window: 20, chunk: 4, duration: 100))
        // 解过但没出画面的地方跳过
        let range = ScrubPrefetch.nextRange(
            index: index, anchor: 60, window: 20, chunk: 4, duration: 100, skipping: [55...60]
        )
        XCTAssertEqual(range, 51...55)
    }

    func testChunkLengthFollowsKeyFrames() {
        XCTAssertEqual(ScrubPrefetch.chunkLength(keyFrameInterval: 0.5), 2)
        XCTAssertEqual(ScrubPrefetch.chunkLength(keyFrameInterval: 5), 5)
        XCTAssertEqual(ScrubPrefetch.chunkLength(keyFrameInterval: 30), 8)
        XCTAssertEqual(ScrubPrefetch.chunkLength(keyFrameInterval: .nan), 4)
    }

    // MARK: - ScrubCore 什么时候用缓存

    /// 缓存里有 [lower, upper] 的画面（每秒 15 张）。
    private func cache(_ lower: Double, _ upper: Double) -> (Double) -> Double? {
        var index = ScrubFrameIndex()
        var id = 0
        fill(&index, lower...upper, nextID: &id)
        return { index.nearest(to: $0)?.time }
    }

    /// 以固定速度拖，收集每帧要做的事。
    private func drag(
        _ core: inout ScrubCore,
        from start: Double,
        speed: Double,
        frames: Int,
        startTime: Double = 0,
        cache: ((Double) -> Double?)?,
        seekInFlight: Bool = false
    ) -> (actions: [ScrubAction], time: Double, position: Double) {
        var actions: [ScrubAction] = []
        var time = startTime
        var position = start
        for _ in 0..<frames {
            time += frame
            position += speed * frame
            core.scrub(to: position, at: time)
            if let action = core.action(at: time, seekInFlight: seekInFlight, cache: cache) {
                actions.append(action)
            }
        }
        return (actions, time, position)
    }

    private func seeks(_ actions: [ScrubAction]) -> [SeekCommand] {
        actions.compactMap { if case let .seek(command) = $0 { return command } else { return nil } }
    }

    private func shown(_ actions: [ScrubAction]) -> [Double] {
        actions.compactMap { if case let .showCached(time) = $0 { return time } else { return nil } }
    }

    func testBackwardDragOverCacheShowsCachedFramesWithoutSeeking() {
        var core = ScrubCore()
        core.keyFrameInterval = 10
        core.start(source: .swipe, from: 60)
        let run = drag(&core, from: 60, speed: -24, frames: 60, cache: cache(40, 60))
        XCTAssertTrue(seeks(run.actions).isEmpty, "缓存盖得到的地方不该让播放器跳")
        let pictures = Set(shown(run.actions)).count
        // 每秒 24 秒视频、120Hz：每次刷新走 0.2 秒，缓存每秒 15 张 → 每次刷新都是新画面
        XCTAssertGreaterThanOrEqual(pictures, 55, "半秒应该换五十多张画面（1.1.2 约 5 张）")
        XCTAssertTrue(core.showingCache)
    }

    func testBackwardDragShowsCacheEvenWhileSeekInFlight() {
        var core = ScrubCore()
        core.start(source: .swipe, from: 60)
        let run = drag(&core, from: 60, speed: -10, frames: 30, cache: cache(40, 60), seekInFlight: true)
        XCTAssertFalse(shown(run.actions).isEmpty)
    }

    func testForwardDragDoesNotUseCache() {
        var core = ScrubCore()
        core.start(source: .swipe, from: 30)
        let run = drag(&core, from: 30, speed: 10, frames: 30, cache: cache(20, 60))
        XCTAssertTrue(shown(run.actions).isEmpty, "往前拖播放器自己就快，还是原画，不用缓存")
        XCTAssertFalse(seeks(run.actions).isEmpty)
    }

    /// 1.3.4：关键帧稀疏的片子往前精确跳一次要几百毫秒（实测 160～380），缓存里有画面时往前拖也用缓存。
    func testForwardDragUsesCacheWhenForwardSeeksAreSlow() {
        var core = ScrubCore()
        core.keyFrameInterval = 10
        core.start(source: .swipe, from: 20)
        // 先在缓存外面往前拖：每一跳都记成 0.3 秒
        var time = 0.0
        var position = 20.0
        for _ in 0..<40 {
            time += frame
            position += 10 * frame
            core.scrub(to: position, at: time)
            if case .seek = core.action(at: time, seekInFlight: false, cache: nil) {
                core.recordExactSeek(duration: 0.3)
            }
        }
        XCTAssertGreaterThan(core.forwardSeekCost, ScrubCore.slowForwardCost)
        _ = core.finish(at: position)
        core.start(source: .swipe, from: 30)
        let run = drag(&core, from: 30, speed: 10, frames: 30, cache: cache(20, 60))
        XCTAssertTrue(seeks(run.actions).isEmpty, "往前跳得慢、缓存里又有：不该让播放器跳")
        XCTAssertGreaterThanOrEqual(Set(shown(run.actions)).count, 10)
    }

    func testWithoutStartPositionFirstMoveSeeks() {
        var core = ScrubCore()
        core.start(source: .swipe)
        let run = drag(&core, from: 50, speed: -10, frames: 1, cache: cache(40, 60))
        XCTAssertEqual(seeks(run.actions).count, 1)
    }

    func testReversingAfterCacheKeepsUsingCache() {
        var core = ScrubCore()
        core.start(source: .swipe, from: 60)
        let back = drag(&core, from: 60, speed: -20, frames: 60, cache: cache(40, 60))
        XCTAssertTrue(seeks(back.actions).isEmpty)
        // 回头往前拖（还在缓存范围里）：接着用缓存，不让播放器从老地方冷启动
        let forth = drag(&core, from: back.position, speed: 20, frames: 30, startTime: back.time, cache: cache(40, 60))
        XCTAssertTrue(seeks(forth.actions).isEmpty)
        XCTAssertFalse(shown(forth.actions).isEmpty)
    }

    func testLeavingCacheSeeksAndThatSeekIsNotMeasured() {
        var core = ScrubCore()
        core.keyFrameInterval = 10
        core.start(source: .swipe, from: 60)
        // 缓存只有 55～60 秒：拖出去以后要让播放器跳
        let run = drag(&core, from: 60, speed: -20, frames: 60, cache: cache(55, 60))
        let sent = seeks(run.actions)
        XCTAssertFalse(shown(run.actions).isEmpty)
        XCTAssertFalse(sent.isEmpty, "缓存外面要让播放器跳")
        XCTAssertFalse(core.showingCache)
        // 走出缓存后的第一跳是冷启动（播放器还停在 60 秒），不记耗时
        var probe = ScrubCore()
        let before = probe.backwardSeekCost
        probe.start(source: .swipe, from: 60)
        let lookup = cache(55, 60)
        var time = 0.0
        var position = 60.0
        var firstSeek: SeekCommand?
        while firstSeek == nil, position > 40 {
            time += frame
            position -= 20 * frame
            probe.scrub(to: position, at: time)
            if case let .seek(command) = probe.action(at: time, seekInFlight: false, cache: lookup) {
                firstSeek = command
            }
        }
        XCTAssertNotNil(firstSeek)
        XCTAssertLessThan(firstSeek?.time ?? 99, 55)
        probe.recordExactSeek(duration: 1.5)
        XCTAssertEqual(probe.backwardSeekCost, before, accuracy: 1e-9)
    }

    func testRestingFingerOnCacheSettlesWithExactSeek() {
        var core = ScrubCore()
        core.start(source: .swipe, from: 60)
        let run = drag(&core, from: 60, speed: -20, frames: 30, cache: cache(40, 60))
        XCTAssertTrue(core.showingCache)
        // 手停下 90 毫秒：一定要让播放器精确跳到手指下，换回原画
        let late = run.time + ScrubCore.settleDelay + frame
        let action = core.action(at: late, seekInFlight: false, cache: cache(40, 60))
        XCTAssertEqual(action, .seek(SeekCommand(time: run.position, exact: true)))
        XCTAssertFalse(core.showingCache)
    }

    func testSettleWaitsForSeekInFlightButCacheDoesNot() {
        var core = ScrubCore()
        core.start(source: .swipe, from: 60)
        let run = drag(&core, from: 60, speed: -20, frames: 30, cache: cache(40, 60))
        let late = run.time + ScrubCore.settleDelay + frame
        XCTAssertNil(core.action(at: late, seekInFlight: true, cache: cache(40, 60)))
        XCTAssertEqual(core.action(at: late + frame, seekInFlight: false, cache: cache(40, 60)),
                       .seek(SeekCommand(time: run.position, exact: true)))
    }

    func testFinishWhileShowingCacheLandsExactly() {
        var core = ScrubCore()
        core.start(source: .swipe, from: 60)
        let run = drag(&core, from: 60, speed: -20, frames: 30, cache: cache(40, 60))
        XCTAssertEqual(core.finish(at: run.position), SeekCommand(time: run.position, exact: true))
        XCTAssertFalse(core.showingCache)
    }

    func testCancelWhileShowingCacheDoesNotSeek() {
        var core = ScrubCore()
        core.start(source: .swipe, from: 60)
        _ = drag(&core, from: 60, speed: -20, frames: 30, cache: cache(40, 60))
        XCTAssertNil(core.finish(at: nil))
        XCTAssertFalse(core.showingCache)
    }

    func testOldFrameEntryPointStillIgnoresCache() {
        var core = ScrubCore()
        core.start(source: .swipe, from: 60)
        core.scrub(to: 59, at: 0.01)
        XCTAssertEqual(core.frame(at: 0.01, seekInFlight: false), SeekCommand(time: 59, exact: true))
    }
}

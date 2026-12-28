import XCTest
@testable import InfuseCore

/// 提前备好的画面（1.2.1；1.4 改成前后各 60 秒）：目录、下一段先备哪里、内存满了扔哪些、什么时候让一让，
/// 以及 ScrubCore 什么时候用备好的画面。
final class FrameCacheTests: XCTestCase {
    private let frame = 1.0 / 120 // 120Hz 屏幕

    /// 放进 `range` 里每秒 `fps` 帧的画面，返回存下的张数。
    @discardableResult
    private func fill(
        _ index: inout ScrubFrameIndex,
        _ range: ClosedRange<Double>,
        nextID: inout Int,
        fps: Double = 30,
        bytes: Int = 50_000
    ) -> Int {
        var stored = 0
        for n in 0...Int((range.upperBound - range.lowerBound) * fps + 1e-6) {
            if index.insert(time: range.lowerBound + Double(n) / fps, id: nextID, bytes: bytes) {
                stored += 1
                nextID += 1
            }
        }
        return stored
    }

    // MARK: - 目录

    /// 常见的 24、25、30 帧的片子每一帧都存；60 帧的隔一帧存一张。
    func testKeepsEveryFrameUpToThirtyPerSecond() {
        for (fps, expected) in [(24.0, 240), (25, 250), (30, 300), (60, 300), (50, 250)] {
            var index = ScrubFrameIndex()
            var id = 0
            let stored = fill(&index, 10...20, nextID: &id, fps: fps)
            XCTAssertEqual(Double(stored), Double(expected), accuracy: 2, "每秒 \(fps) 帧")
            // 再送一遍同样的画面：一张也不重复存
            XCTAssertEqual(fill(&index, 10...20, nextID: &id, fps: fps), 0)
            XCTAssertEqual(index.entries.map(\.time), index.entries.map(\.time).sorted())
            XCTAssertEqual(index.byteCount, stored * 50_000)
        }
    }

    /// 有 B 帧的片子解出来的顺序和播放顺序不一样：存的结果一样是每帧一张、按时间排好。
    func testDecodeOrderDoesNotMatter() {
        var index = ScrubFrameIndex()
        var id = 0
        for group in 0..<60 {
            for offset in [4, 2, 1, 3] { // 每 4 帧：先后面的，再中间的
                index.insert(time: Double(group * 4 + offset) / 24, id: id, bytes: 1)
                id += 1
            }
        }
        XCTAssertEqual(index.count, 240)
        XCTAssertEqual(index.entries.map(\.time), index.entries.map(\.time).sorted())
        XCTAssertTrue(index.uncovered(in: 0...10).isEmpty)
    }

    /// 60 帧、有 B 帧的片子：不管解码顺序怎么跳，都是整整齐齐隔一帧一张，慢慢滑才匀。
    func testHighFrameRatePicksEverySecondFrameWhateverTheDecodeOrder() {
        for order in [[4, 2, 1, 3], [1, 2, 3, 4], [3, 1, 2, 4], [4, 1, 2, 3]] {
            var index = ScrubFrameIndex()
            index.frameDuration = 1.0 / 60
            var id = 0
            index.insert(time: 0, id: id, bytes: 1)
            for group in 0..<150 {
                for offset in order {
                    id += 1
                    index.insert(time: Double(group * 4 + offset) / 60, id: id, bytes: 1)
                }
            }
            XCTAssertEqual(index.count, 301, "解码顺序 \(order)")
            for (a, b) in zip(index.entries, index.entries.dropFirst()) {
                XCTAssertEqual(b.time - a.time, 1.0 / 30, accuracy: 1e-6, "解码顺序 \(order)")
            }
        }
    }

    /// 写着 60 帧、其实有一段每秒只有 15 帧，而且都落在单数帧上：也要存，不能留下空档。
    func testUnevenFrameRateLeavesNoHoles() {
        var index = ScrubFrameIndex()
        index.frameDuration = 1.0 / 60
        for n in 0..<150 {
            index.insert(time: Double(n * 4 + 1) / 60, id: n, bytes: 1)
        }
        XCTAssertTrue(index.uncovered(in: 0...9.8).isEmpty)
    }

    func testRejectsBadTimes() {
        var index = ScrubFrameIndex()
        XCTAssertFalse(index.insert(time: .nan, id: 1))
        XCTAssertFalse(index.insert(time: -1, id: 2))
        XCTAssertTrue(index.isEmpty)
        XCTAssertNil(index.picture(at: .nan))
    }

    func testNearestFrameWithinGap() {
        var index = ScrubFrameIndex()
        var id = 0
        fill(&index, 10...20, nextID: &id)
        XCTAssertEqual(index.nearest(to: 15.01)?.time ?? 0, 15.0, accuracy: 0.001)
        // 备好的范围外
        XCTAssertNil(index.nearest(to: 9))
        XCTAssertNil(index.nearest(to: 21))
        // 边上一点点：还算有
        XCTAssertNotNil(index.nearest(to: 9.9))
    }

    /// 手指停在两帧之间时，显示的要和播放器停下来的是同一帧（正在放的那一帧），不能是更近的下一帧，
    /// 不然松手换回原画时画面会往回跳一帧。
    func testPictureAtTimeIsTheFrameThePlayerWouldShow() {
        var index = ScrubFrameIndex()
        index.frameDuration = 1.0 / 24
        var id = 0
        fill(&index, 0...20, nextID: &id, fps: 24)
        let start = 100.0 / 24
        XCTAssertEqual(index.picture(at: start)?.time ?? 0, start, accuracy: 1e-9)
        XCTAssertEqual(index.picture(at: start + 0.040)?.time ?? 0, start, accuracy: 1e-9, "快到下一帧了，也还是这一帧")
        XCTAssertEqual(index.picture(at: start - 0.0005)?.time ?? 0, start, accuracy: 1e-9, "差半毫秒是时间换算的误差")
        // 那一帧没备到：用最近的
        XCTAssertEqual(index.picture(at: 20.2)?.time ?? 0, 20, accuracy: 1e-9)
        XCTAssertNil(index.picture(at: 21))
    }

    /// 播放时顺手存：屏幕上这一帧存过了就不再抄；旁边一帧存过、这一帧没存，要抄。
    func testHoldsTheFrameBeingPlayed() {
        var index = ScrubFrameIndex()
        index.frameDuration = 1.0 / 24
        XCTAssertFalse(index.holds(5))
        index.insert(time: 5, id: 1)
        XCTAssertTrue(index.holds(5))
        XCTAssertTrue(index.holds(5.03))
        XCTAssertFalse(index.holds(5 + 1.0 / 24 + 0.001), "已经是下一帧了")
        XCTAssertFalse(index.holds(4.99))
        // 60 帧的片子隔一帧存一张：中间那帧不用存
        index.frameDuration = 1.0 / 60
        XCTAssertTrue(index.holds(5 + 1.0 / 60 + 0.002))
        XCTAssertFalse(index.holds(5 + 2.0 / 60 + 0.002))
    }

    func testLowFrameRateVideoIsNotFullOfHoles() {
        var index = ScrubFrameIndex()
        index.frameDuration = 0.5 // 每秒 2 帧
        for (n, time) in stride(from: 0.0, through: 10, by: 0.5).enumerated() {
            index.insert(time: time, id: n)
        }
        XCTAssertNotNil(index.nearest(to: 5.25))
        XCTAssertTrue(index.uncovered(in: 0...10).isEmpty)
        XCTAssertEqual(index.ready(from: 2, forward: true, limit: 60), 8, accuracy: 1e-9)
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

    func testReadyCountsOnlyTheConnectedPart() {
        var index = ScrubFrameIndex()
        var id = 0
        fill(&index, 10...20, nextID: &id)
        fill(&index, 25...30, nextID: &id)
        XCTAssertEqual(index.ready(from: 15, forward: true, limit: 60), 5, accuracy: 0.05, "20 秒处断开了，后面的不算")
        XCTAssertEqual(index.ready(from: 15, forward: false, limit: 60), 5, accuracy: 0.05)
        XCTAssertEqual(index.ready(from: 15, forward: true, limit: 2), 2, accuracy: 0.05, "够用就不往下数")
        XCTAssertEqual(index.ready(from: 22.5, forward: true, limit: 60), 0, "手指下没有画面")
        XCTAssertEqual(ScrubFrameIndex().ready(from: 5, forward: true, limit: 60), 0)
    }

    /// 内存满了：扔离手指最远的，前后一视同仁（1.3.7 以前先扔后面的，因为那时只备往回的）。
    func testEvictsFarthestOnBothSides() {
        var index = ScrubFrameIndex()
        var id = 0
        fill(&index, 0...40, nextID: &id)
        let before = index.count
        let removed = index.evict(toBytes: 600 * 50_000, around: 20)
        XCTAssertEqual(removed.count, before - 600)
        XCTAssertEqual(Set(removed).count, removed.count)
        XCTAssertEqual(index.count, 600)
        XCTAssertEqual(index.byteCount, 600 * 50_000)
        XCTAssertEqual(index.entries.first?.time ?? 0, 10, accuracy: 0.1)
        XCTAssertEqual(index.entries.last?.time ?? 0, 30, accuracy: 0.1)
        // 没超过就不扔
        XCTAssertTrue(index.evict(toBytes: 600 * 50_000, around: 20).isEmpty)
        // 手指拖到了一头：只扔另一头的
        _ = index.evict(toBytes: 300 * 50_000, around: 30)
        XCTAssertEqual(index.entries.first?.time ?? 0, 20, accuracy: 0.1)
        XCTAssertEqual(index.entries.last?.time ?? 0, 30, accuracy: 0.1)
        XCTAssertEqual(index.evict(toBytes: 0, around: 25).count, 300)
        XCTAssertTrue(index.isEmpty)
        XCTAssertEqual(index.byteCount, 0)
    }

    func testRemoveOnePicture() {
        var index = ScrubFrameIndex()
        index.frameDuration = 1.0 / 24
        var id = 0
        let stored = fill(&index, 0...2, nextID: &id, fps: 24)
        let victim = index.picture(at: 1)!
        index.remove(id: victim.id)
        index.remove(id: 99_999)
        XCTAssertEqual(index.count, stored - 1)
        XCTAssertEqual(index.byteCount, (stored - 1) * 50_000)
        XCTAssertNotEqual(index.picture(at: 1)?.id, victim.id)
    }

    func testRemoveAllReturnsEveryID() {
        var index = ScrubFrameIndex()
        var id = 0
        let stored = fill(&index, 0...2, nextID: &id)
        XCTAssertEqual(index.removeAll().count, stored)
        XCTAssertTrue(index.isEmpty)
        XCTAssertEqual(index.byteCount, 0)
    }

    // MARK: - 下一段备哪里

    func testPrefetchStartsUnderTheFinger() {
        let index = ScrubFrameIndex()
        let range = ScrubPrefetch.nextRange(index: index, anchor: 60, reach: 60, chunk: 5, duration: 200)
        XCTAssertEqual(range, 60...65, "先备手指下这一段（从前面最近的关键帧解起，前面那一截顺路就有）")
    }

    /// 模仿 ScrubFiller：从这段之前最近的关键帧解起，解到下一个关键帧之前，全都留下。
    private func decode(_ range: ClosedRange<Double>, keyFrames gop: Double, duration: Double) -> ClosedRange<Double> {
        let lower = (range.lowerBound / gop + 1e-9).rounded(.down) * gop
        let upper = min((range.upperBound / gop - 1e-9).rounded(.up) * gop, duration)
        return lower...max(upper, lower)
    }

    func testPrefetchFillsBothSidesNearestFirstWithoutDecodingTwice() {
        for (gop, chunk) in [(10.0, 10.0), (10, 1), (2, 4), (4, 4), (5, 5), (5, 1), (3, 4)] {
            var index = ScrubFrameIndex()
            index.frameDuration = 1.0 / 24
            var id = 0
            var decoded = 0.0
            var jobs = 0
            var farthestFirst: [Double] = []
            while let range = ScrubPrefetch.nextRange(index: index, anchor: 103, reach: 60, chunk: chunk, duration: 600) {
                jobs += 1
                XCTAssertLessThan(jobs, 60, "停不下来（关键帧 \(gop) 秒）")
                if jobs >= 60 { break }
                farthestFirst.append(max(0, range.lowerBound - 103, 103 - range.upperBound))
                let part = decode(range, keyFrames: gop, duration: 600)
                decoded += part.upperBound - part.lowerBound
                fill(&index, part.lowerBound...(part.upperBound - 1.0 / 24), nextID: &id, fps: 24)
            }
            XCTAssertTrue(index.uncovered(in: 43...163).isEmpty, "前后各 60 秒都要有（关键帧 \(gop) 秒）")
            XCTAssertLessThan(decoded, 120 + 4 * gop + 4, "一段只解一遍，不白解（关键帧 \(gop) 秒，解了 \(decoded) 秒）")
            // 由近到远，两边轮着来
            for (near, far) in zip(farthestFirst, farthestFirst.dropFirst()) {
                XCTAssertLessThan(near, far + chunk + gop, "离手指近的先备（关键帧 \(gop) 秒）")
            }
        }
    }

    /// 停在两个关键帧中间：手指下这一段备好以后，先补近的那一边，前后轮着来。
    /// 以前一开口就要 10 秒，会先把 30～50 秒解完才轮到 30 秒以前的，头几秒里往回滑没有画面。
    func testPausedFillsBothSidesInTurn() {
        let piece = ScrubPrefetch.pieceLength(keyFrameInterval: 10, isPlaying: false)
        var index = ScrubFrameIndex()
        index.frameDuration = 1.0 / 24
        var id = 0
        var order: [ClosedRange<Double>] = []
        while order.count < 6, let range = ScrubPrefetch.nextRange(index: index, anchor: 33.6, reach: 60, chunk: piece, duration: 600) {
            let part = decode(range, keyFrames: 10, duration: 600)
            order.append(part)
            fill(&index, part.lowerBound...(part.upperBound - 1.0 / 24), nextID: &id, fps: 24)
        }
        XCTAssertEqual(order, [30...40, 20...30, 40...50, 10...20, 50...60, 0...10])
    }

    func testPieceLength() {
        // 暂停时：关键帧隔得远的只要一小截（解码自己会走到下一个关键帧），密的还是一次 4 秒
        XCTAssertEqual(ScrubPrefetch.pieceLength(keyFrameInterval: 10, isPlaying: false), 1)
        XCTAssertEqual(ScrubPrefetch.pieceLength(keyFrameInterval: 5, isPlaying: false), 1)
        XCTAssertEqual(ScrubPrefetch.pieceLength(keyFrameInterval: 2, isPlaying: false), 4)
        XCTAssertEqual(ScrubPrefetch.pieceLength(keyFrameInterval: .nan, isPlaying: false), 1)
        // 播放中、解码不会自己走到关键帧时：一次要一整段
        XCTAssertEqual(ScrubPrefetch.pieceLength(keyFrameInterval: 10, isPlaying: true), 10)
        XCTAssertEqual(ScrubPrefetch.pieceLength(keyFrameInterval: 10, isPlaying: false, reachesKeyFrames: false), 10)
    }

    /// 要的只是 33.6～34.6，实际在解 30～40：手指还在这一截里就等它解过来，出了这一截才换地方。
    func testKeepsDecodingTheStretchTheFingerIsIn() {
        let index = ScrubFrameIndex()
        func next(_ anchor: Double) -> ClosedRange<Double> {
            ScrubPrefetch.nextRange(index: index, anchor: anchor, reach: 60, chunk: 1, duration: 600)!
        }
        XCTAssertTrue(ScrubPrefetch.shouldSwitch(from: 33.6...34.6, to: next(39), anchor: 39), "只看要的那一小截就会白白重来")
        XCTAssertFalse(ScrubPrefetch.shouldSwitch(from: 30...40, to: next(39), anchor: 39))
        XCTAssertFalse(ScrubPrefetch.shouldSwitch(from: 30...40, to: next(41), anchor: 41), "刚出去一点，这一截马上解完了")
        XCTAssertTrue(ScrubPrefetch.shouldSwitch(from: 30...40, to: next(44), anchor: 44))
    }

    func testPrefetchFollowsTheFinger() {
        var index = ScrubFrameIndex()
        var id = 0
        fill(&index, 50...72, nextID: &id) // 手指在 60：前面备好 10 秒、后面备好 12 秒
        func next(_ heading: ScrubHeading) -> ClosedRange<Double>? {
            ScrubPrefetch.nextRange(index: index, anchor: 60, reach: 60, chunk: 5, duration: 200, heading: heading)
        }
        XCTAssertEqual(next(.none)?.upperBound ?? 0, 50, accuracy: 0.2, "没有方向：近的先备")
        XCTAssertEqual(next(.forward)?.lowerBound ?? 0, 72, accuracy: 0.2, "正在往后拖：先备后面")
        XCTAssertEqual(next(.backward)?.upperBound ?? 0, 50, accuracy: 0.2, "正在往回拖：先备前面")
    }

    /// 从 45 秒跳回 34 秒：不接着备 45 秒那边，马上换到 34 秒旁边；换过去以后不会又换回来。
    func testPrefetchSwitchesToTheNewPlaceAfterAJump() {
        let old = 40.0...50.0
        var index = ScrubFrameIndex()
        index.frameDuration = 1.0 / 24
        for n in 0..<48 { index.insert(time: 40 + Double(n) / 24, id: n) }
        let next = ScrubPrefetch.nextRange(index: index, anchor: 34, reach: 60, chunk: 10, duration: 75)!
        XCTAssertEqual(ScrubPrefetch.distance(from: 34, to: next), 0, accuracy: 0.001)
        XCTAssertTrue(ScrubPrefetch.shouldSwitch(from: old, to: next, anchor: 34))
        XCTAssertFalse(ScrubPrefetch.shouldSwitch(from: next, to: old, anchor: 34))
        // 只挪了一点点：手上这段照样有用，备完再说
        XCTAssertFalse(ScrubPrefetch.shouldSwitch(from: old, to: 35...45, anchor: 38))
        XCTAssertFalse(ScrubPrefetch.shouldSwitch(from: old, to: 42...50, anchor: 42), "正在备的就是手指下的")
    }

    /// 播放着往前走，刚走过正在备的这一段：10 秒一个关键帧的片子，走过 10 秒以上才换到前面去备。
    func testKeepsGoingWhenPlaybackJustPassedTheSegment() {
        let current = 20.0...30.0
        let slack = ScrubPrefetch.slackWhilePlaying(keyFrameInterval: 10)
        XCTAssertFalse(ScrubPrefetch.shouldSwitch(from: current, to: 36...46, anchor: 36, slack: slack))
        XCTAssertTrue(ScrubPrefetch.shouldSwitch(from: current, to: 41...51, anchor: 41, slack: slack))
        // 关键帧很密的片子：换一段几乎不用重解，走过 3 秒就换
        XCTAssertEqual(ScrubPrefetch.slackWhilePlaying(keyFrameInterval: 0.5), 3)
    }

    func testPrefetchClampsToVideoAndSkipsTriedParts() {
        let index = ScrubFrameIndex()
        // 片头、片尾：不会备到视频外面去
        XCTAssertEqual(ScrubPrefetch.nextRange(index: index, anchor: 0, reach: 60, chunk: 5, duration: 3), 0...3)
        XCTAssertEqual(ScrubPrefetch.nextRange(index: index, anchor: 100, reach: 60, chunk: 5, duration: 100), 95...100)
        XCTAssertNil(ScrubPrefetch.nextRange(index: index, anchor: 0, reach: 60, chunk: 5, duration: 0.01))
        XCTAssertNil(ScrubPrefetch.nextRange(index: index, anchor: .nan, reach: 60, chunk: 5, duration: 100))
        XCTAssertNil(ScrubPrefetch.nextRange(index: index, anchor: 50, reach: 0, chunk: 5, duration: 100))
        // 备过但没出画面的地方跳过
        let range = ScrubPrefetch.nextRange(
            index: index, anchor: 60, reach: 20, chunk: 5, duration: 100, skipping: [55...70]
        )
        XCTAssertEqual(range, 50...55)
        XCTAssertNil(ScrubPrefetch.nextRange(
            index: index, anchor: 60, reach: 20, chunk: 5, duration: 100, skipping: [0...100]
        ))
    }

    /// 「解过了没画面」的地方：不管按什么顺序记、有没有重叠，减出来的都和一段一段地减一样。
    func testSpansSubtractLikeOneByOne() {
        var random = SystemRandomNumberGenerator()
        for _ in 0..<300 {
            // 互不重叠、从早到晚的空档
            var gaps: [ClosedRange<Double>] = []
            var time = 0.0
            for _ in 0..<Int.random(in: 0...12, using: &random) {
                time += Double(Int.random(in: 1...8, using: &random)) / 4
                let end = time + Double(Int.random(in: 1...12, using: &random)) / 4
                gaps.append(time...end)
                time = end
            }
            // 随便一堆记录，分几次加进去
            var spans = ScrubSpans()
            var all: [ClosedRange<Double>] = []
            for _ in 0..<Int.random(in: 0...5, using: &random) {
                let batch = (0..<Int.random(in: 0...4, using: &random)).map { _ -> ClosedRange<Double> in
                    let start = Double(Int.random(in: 0...140, using: &random)) / 4
                    return start...(start + Double(Int.random(in: 1...16, using: &random)) / 4)
                }
                spans.add(batch)
                all += batch
            }
            var expected = gaps
            for cut in all {
                expected = expected.flatMap { gap -> [ClosedRange<Double>] in
                    guard cut.overlaps(gap) else { return [gap] }
                    var pieces: [ClosedRange<Double>] = []
                    if cut.lowerBound > gap.lowerBound { pieces.append(gap.lowerBound...cut.lowerBound) }
                    if cut.upperBound < gap.upperBound { pieces.append(cut.upperBound...gap.upperBound) }
                    return pieces
                }
            }
            XCTAssertEqual(spans.removed(from: gaps), expected, "空档 \(gaps)，记录 \(all)")
            // 记录自己排好了、互不挨着
            for (one, next) in zip(spans.ranges, spans.ranges.dropFirst()) {
                XCTAssertLessThan(one.upperBound, next.lowerBound)
            }
        }
        XCTAssertEqual(ScrubSpans([3...4, 1...2, 2...3]).ranges, [1...4], "挨着的并成一段")
    }

    /// 播放中：位置一直往前走。备满以后要等前面空出一整段才再备，每个关键帧之间的画面只解一遍。
    func testPlaybackFillsOneWholeSegmentAtATime() {
        for (gop, chunk) in [(10.0, 10.0), (2, 4), (5, 5)] {
            var index = ScrubFrameIndex()
            index.frameDuration = 1.0 / 24
            var id = 0
            var decoded = 0.0
            var jobs = 0
            var position = 100.0
            var shortest = Double.infinity
            while position < 220 { // 播 2 分钟
                while let range = ScrubPrefetch.nextRange(
                    index: index, anchor: position, reach: 60, chunk: chunk, duration: 600, patience: chunk
                ) {
                    jobs += 1
                    XCTAssertLessThan(jobs, 120)
                    if jobs >= 120 { return }
                    let part = decode(range, keyFrames: gop, duration: 600)
                    decoded += part.upperBound - part.lowerBound
                    fill(&index, part.lowerBound...(part.upperBound - 1.0 / 24), nextID: &id, fps: 24)
                }
                if position > 100 {
                    shortest = min(shortest, index.ready(from: position, forward: true, limit: 60))
                }
                position += 0.5
            }
            XCTAssertGreaterThan(shortest, 60 - chunk - 0.6, "前面一直有这么多秒（关键帧 \(gop) 秒）")
            // 位置从 100 走到 220，前后 60 秒：40～280 一共 240 秒
            XCTAssertLessThan(decoded, 240 + 4 * gop + 2 * chunk, "每一段只解一遍（关键帧 \(gop) 秒，解了 \(decoded) 秒）")
        }
    }

    func testReachShrinksWhenMemoryIsShort() {
        // 220MB、一张 48KB、每秒 24 张：60 秒绰绰有余
        XCTAssertEqual(ScrubPrefetch.reach(budget: 220 << 20, bytesPerPicture: 48_000, picturesPerSecond: 24), 60)
        XCTAssertEqual(ScrubPrefetch.reach(budget: 220 << 20, bytesPerPicture: 48_000, picturesPerSecond: 30), 60)
        // 没压缩的小图（0.45MB 一张，压缩用不了时的退路）：只够前后各十几秒
        let plain = ScrubPrefetch.reach(budget: 220 << 20, bytesPerPicture: 450_000, picturesPerSecond: 15)
        XCTAssertEqual(plain, 15, accuracy: 2)
        // 备满以后内存不会超：前后各 reach 秒的画面放得下
        XCTAssertLessThan(plain * 2 * 15 * 450_000, Double(220 << 20))
        XCTAssertEqual(ScrubPrefetch.reach(budget: 1, bytesPerPicture: 0, picturesPerSecond: 0), 60)
    }

    func testChunkLengthFollowsKeyFrames() {
        XCTAssertEqual(ScrubPrefetch.chunkLength(keyFrameInterval: 0.5), 4)
        XCTAssertEqual(ScrubPrefetch.chunkLength(keyFrameInterval: 5), 5)
        XCTAssertEqual(ScrubPrefetch.chunkLength(keyFrameInterval: 30), 10)
        XCTAssertEqual(ScrubPrefetch.chunkLength(keyFrameInterval: .nan), 5)
    }

    // MARK: - 什么时候让一让

    /// 边播边备：备得比播得快就接着备；慢的机器追不上，攒够 2.5 秒的账以后停下。
    func testGivesUpWhilePlayingOnlyWhenItCannotKeepUp() {
        let frame = 1.0 / 24
        // 真机：4 张花 18 毫秒、再歇 18 毫秒
        var fast = ScrubKeepUp(frameDuration: frame)
        for _ in 0..<1000 { XCTAssertTrue(fast.keepsUp(pictures: 4, seconds: 0.036)) }

        // 慢的机器：4 张连歇要 0.6 秒，片子才走 0.17 秒
        var slow = ScrubKeepUp(frameDuration: frame)
        var batches = 0
        while slow.keepsUp(pictures: 4, seconds: 0.6) { batches += 1 }
        XCTAssertEqual(batches, 4, "攒够 2.5 秒才下结论")

        // 只是忙了一下（1 秒），后面又快了：不算
        var hiccup = ScrubKeepUp(frameDuration: frame)
        XCTAssertTrue(hiccup.keepsUp(pictures: 4, seconds: 1))
        for _ in 0..<100 { XCTAssertTrue(hiccup.keepsUp(pictures: 4, seconds: 0.036)) }

        // 隔一阵再试：越试越不行，隔得越久，最多一分钟
        XCTAssertEqual((1...5).map(ScrubKeepUp.retryAfter), [10, 20, 40, 60, 60])
    }

    /// 压缩太慢就改存没压缩的：一直量着，不只看开头。
    func testStopsPackingOnlyWhenItStaysSlow() {
        // 手机：一批 8 张、抄画面一张一张地压，都只要几毫秒
        var phone = ScrubPackingSpeed()
        for _ in 0..<500 {
            XCTAssertTrue(phone.isWorthwhile(count: 8, time: 0.03))
            XCTAssertTrue(phone.isWorthwhile(count: 1, time: 0.008))
        }
        XCTAssertEqual(phone.average ?? 0, 0.004, accuracy: 0.002)

        // 一张一张地抄，编码器每次都要从头走到尾：30 毫秒也还跟得上（一秒抄 15～30 张），不改
        var sleepy = ScrubPackingSpeed()
        for _ in 0..<500 { XCTAssertTrue(sleepy.isWorthwhile(count: 1, time: 0.03)) }

        // 没有编码芯片的机器：一张 40 毫秒，三批就改
        var slow = ScrubPackingSpeed()
        XCTAssertNil(slow.average)
        XCTAssertEqual((1...3).map { _ in slow.isWorthwhile(count: 8, time: 0.32) }, [true, true, false])
        XCTAssertEqual(slow.average ?? 0, 0.04, accuracy: 1e-9)

        // 播放时一张要一秒：三张就改，不用等 24 秒
        var crawling = ScrubPackingSpeed()
        XCTAssertEqual((1...3).map { _ in crawling.isWorthwhile(count: 1, time: 1) }, [true, true, false])

        // 碰巧卡了一下（切后台、手机正忙），后面又快了：不改
        var hiccup = ScrubPackingSpeed()
        for _ in 0..<20 {
            XCTAssertTrue(hiccup.isWorthwhile(count: 1, time: 10))
            XCTAssertTrue(hiccup.isWorthwhile(count: 8, time: 0.3))
            XCTAssertTrue(hiccup.isWorthwhile(count: 8, time: 0.03))
        }

        // 开头快、后来慢（模拟器上量到的）：照样发现得了
        var later = ScrubPackingSpeed()
        for _ in 0..<50 { XCTAssertTrue(later.isWorthwhile(count: 8, time: 0.08)) }
        XCTAssertEqual((1...3).map { _ in later.isWorthwhile(count: 8, time: 0.6) }, [true, true, false])
    }

    // MARK: - 换图：先解开哪几张、换哪一张

    func testLookAheadOpensThePictureUnderTheFingerFirst() {
        // 每秒 24 秒视频、120Hz：一次刷新走 0.2 秒，跨过四五张，中间的不解
        XCTAssertEqual(ScrubLookAhead.times(target: 10, velocity: 24, spacing: 1.0 / 24).map { ($0 * 10).rounded() / 10 },
                       [10, 10.2, 10.4, 10.6, 10.8, 11])
        XCTAssertEqual(ScrubLookAhead.times(target: 10, velocity: -24, spacing: 1.0 / 24).map { ($0 * 10).rounded() / 10 },
                       [10, 9.8, 9.6, 9.4, 9.2, 9])
        // 走得慢：一张一张来
        XCTAssertEqual(ScrubLookAhead.times(target: 10, velocity: 1, spacing: 0.04)[1], 10.04, accuracy: 1e-9)
        // 刚按下：两边都解，手指下的最先
        let start = ScrubLookAhead.times(target: 10, velocity: 0, spacing: 0.04)
        XCTAssertEqual(start.count, 1 + 2 * ScrubLookAhead.count)
        XCTAssertEqual(start[0], 10)
        XCTAssertEqual(start[1], 10.04, accuracy: 1e-9)
        XCTAssertEqual(start[2], 9.96, accuracy: 1e-9)
        // 片头前面没有画面
        XCTAssertTrue(ScrubLookAhead.times(target: 0.05, velocity: -24, spacing: 0.04).allSatisfy { $0 >= 0 })
        XCTAssertTrue(ScrubLookAhead.times(target: .nan, velocity: 0, spacing: 0.04).isEmpty)
    }

    func testOnlyChangesToAPictureCloserToTheFinger() {
        // 手指在 10 秒，屏幕上是 9.5 秒的画面
        XCTAssertEqual(ScrubLookAhead.better(among: [9.0, 9.8, 10.4], target: 10, shown: 9.5), 9.8)
        XCTAssertNil(ScrubLookAhead.better(among: [9.0, 10.6], target: 10, shown: 9.5), "没有更近的就不换，不来回跳")
        XCTAssertNil(ScrubLookAhead.better(among: [10], target: 10, shown: 10), "已经是这一张")
        XCTAssertEqual(ScrubLookAhead.better(among: [12], target: 10, shown: nil), 12)
        XCTAssertNil(ScrubLookAhead.better(among: [], target: 10, shown: nil))
    }

    // MARK: - ScrubCore 什么时候用备好的画面

    /// 备好了 [lower, upper] 的画面（每秒 24 帧，每帧都有）。
    private func cache(_ lower: Double, _ upper: Double) -> (Double) -> ScrubPrepared? {
        var index = ScrubFrameIndex()
        index.frameDuration = 1.0 / 24
        var id = 0
        fill(&index, lower...upper, nextID: &id, fps: 24)
        return { index.picture(at: $0).map { .exact($0.time) } }
    }

    /// 整部片子那套：隔 `gap` 秒一张，手指旁边每一帧都没有。
    private func sparse(every gap: Double) -> (Double) -> ScrubPrepared? {
        { .rough(($0 / gap).rounded() * gap, gap: gap) }
    }

    /// 以固定速度拖，收集每帧要做的事。
    private func drag(
        _ core: inout ScrubCore,
        from start: Double,
        speed: Double,
        frames: Int,
        startTime: Double = 0,
        cache: ((Double) -> ScrubPrepared?)?,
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
        actions.compactMap { if case let .show(prepared) = $0 { return prepared.time } else { return nil } }
    }

    /// 1.4 的目标：备好的范围里，往哪边滑都是每次屏幕刷新换一张新画面，播放器一次都不用跳。
    func testDragOverPreparedPicturesChangesEveryRefreshInBothDirections() {
        for speed in [-24.0, 24.0, -60, 60] {
            var core = ScrubCore()
            core.keyFrameInterval = 10
            core.start(source: .swipe, from: 100)
            let run = drag(&core, from: 100, speed: speed, frames: 60, cache: cache(40, 160))
            XCTAssertTrue(seeks(run.actions).isEmpty, "备好的地方不该让播放器跳（每秒 \(speed) 秒）")
            // 每秒 24 秒视频、120Hz：每次刷新走 0.2 秒，每帧都备了 → 每次刷新都是新画面
            XCTAssertGreaterThanOrEqual(Set(shown(run.actions)).count, 58, "半秒应该换六十张左右（每秒 \(speed) 秒）")
            XCTAssertTrue(core.showingCache)
        }
    }

    /// 慢慢拖（每秒 2 秒视频）：视频的每一帧都走到，一帧不漏。
    func testSlowDragShowsEveryFrame() {
        for speed in [-2.0, 2.0] {
            var core = ScrubCore()
            core.frameDuration = 1.0 / 24
            core.start(source: .swipe, from: 100)
            let run = drag(&core, from: 100, speed: speed, frames: 120, cache: cache(40, 160))
            XCTAssertTrue(seeks(run.actions).isEmpty)
            XCTAssertGreaterThanOrEqual(Set(shown(run.actions)).count, 46, "1 秒走过 48 帧")
        }
    }

    func testDragShowsPreparedPicturesEvenWhileSeekInFlight() {
        for speed in [-10.0, 10.0] {
            var core = ScrubCore()
            core.start(source: .swipe, from: 60)
            let run = drag(&core, from: 60, speed: speed, frames: 30, cache: cache(40, 80), seekInFlight: true)
            XCTAssertFalse(shown(run.actions).isEmpty)
        }
    }

    /// 手指刚按下、还没离开屏幕上这一帧：不换成小图。
    func testTinyMoveKeepsTheOriginalPicture() {
        var core = ScrubCore()
        core.frameDuration = 1.0 / 24
        core.start(source: .swipe, from: 60)
        core.scrub(to: 60.01, at: 0.01)
        if case .show = core.action(at: 0.01, seekInFlight: true, cache: cache(40, 80)) {
            XCTFail("还在同一帧里，不用换图")
        }
        XCTAssertFalse(core.showingCache)
    }

    func testWithoutStartPositionFirstMoveSeeks() {
        var core = ScrubCore()
        core.start(source: .swipe)
        let run = drag(&core, from: 50, speed: -10, frames: 1, cache: cache(40, 60))
        XCTAssertEqual(seeks(run.actions).count, 1)
    }

    func testReversingKeepsUsingPreparedPictures() {
        var core = ScrubCore()
        core.start(source: .swipe, from: 60)
        let back = drag(&core, from: 60, speed: -20, frames: 60, cache: cache(40, 60))
        XCTAssertTrue(seeks(back.actions).isEmpty)
        let forth = drag(&core, from: back.position, speed: 20, frames: 30, startTime: back.time, cache: cache(40, 60))
        XCTAssertTrue(seeks(forth.actions).isEmpty)
        XCTAssertFalse(shown(forth.actions).isEmpty)
    }

    /// 拖进度条也用备好的画面；拖出备好的范围，照旧让播放器跳。
    func testSeekBarUsesPreparedPicturesThenSeeks() {
        var core = ScrubCore()
        core.keyFrameInterval = 10
        core.start(source: .seekBar, from: 100)
        let run = drag(&core, from: 100, speed: 120, frames: 120, cache: cache(40, 160))
        XCTAssertGreaterThan(shown(run.actions).count, 50)
        XCTAssertFalse(seeks(run.actions).isEmpty)
        XCTAssertTrue(seeks(run.actions).allSatisfy { $0.time > 160 })
    }

    func testLeavingPreparedPartSeeksAndThatSeekIsNotMeasured() {
        var core = ScrubCore()
        core.keyFrameInterval = 10
        core.start(source: .swipe, from: 60)
        // 只备好 55～60 秒：拖出去以后要让播放器跳
        let run = drag(&core, from: 60, speed: -20, frames: 60, cache: cache(55, 60))
        XCTAssertFalse(shown(run.actions).isEmpty)
        XCTAssertFalse(seeks(run.actions).isEmpty, "没备好的地方要让播放器跳")
        XCTAssertFalse(core.showingCache)
        // 走出去后的第一跳是冷启动（播放器还停在 60 秒），不记耗时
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

    func testRestingFingerSettlesWithExactSeek() {
        for speed in [-20.0, 20.0] {
            var core = ScrubCore()
            core.start(source: .swipe, from: 60)
            let run = drag(&core, from: 60, speed: speed, frames: 30, cache: cache(40, 80))
            XCTAssertTrue(core.showingCache)
            // 屏幕上就是手指下那一帧：滑滑停停时只停一小下，不急着让播放器跳（跳一次后台要让开，接着滑会卡）
            XCTAssertNil(core.action(at: run.time + ScrubCore.settleDelay + frame, seekInFlight: false, cache: cache(40, 80)))
            XCTAssertTrue(core.showingCache)
            // 真停住了：一定要让播放器精确跳到手指下，换回原画
            let late = run.time + ScrubCore.preparedSettleDelay + frame
            let action = core.action(at: late, seekInFlight: false, cache: cache(40, 80))
            XCTAssertEqual(action, .seek(SeekCommand(time: run.position, exact: true)))
            XCTAssertFalse(core.showingCache)
        }
    }

    func testSettleWaitsForSeekInFlight() {
        var core = ScrubCore()
        core.start(source: .swipe, from: 60)
        let run = drag(&core, from: 60, speed: -20, frames: 30, cache: cache(40, 60))
        let late = run.time + ScrubCore.preparedSettleDelay + frame
        XCTAssertNil(core.action(at: late, seekInFlight: true, cache: cache(40, 60)))
        XCTAssertEqual(core.action(at: late + frame, seekInFlight: false, cache: cache(40, 60)),
                       .seek(SeekCommand(time: run.position, exact: true)))
    }

    // MARK: - ScrubCore 什么时候用整部片子那套（1.5）

    /// 隔得近（10 分钟的片子补密以后，每 0.75 秒一张）：滑得再慢也用，播放器不跳，后台好把手指旁边的每一帧备出来。
    func testDenseOverviewNeverSeeksWhileTheFingerMoves() {
        for speed in [-3.0, 3, -40, 40, 600] {
            var core = ScrubCore()
            core.keyFrameInterval = 10
            core.start(source: .seekBar, from: 100)
            let run = drag(&core, from: 100, speed: speed, frames: 60, cache: sparse(every: 0.75))
            XCTAssertTrue(seeks(run.actions).isEmpty, "每秒 \(speed) 秒")
            XCTAssertFalse(shown(run.actions).isEmpty)
        }
    }

    /// 只有关键帧（10 秒一张）：飞快地划用它；慢慢挪还是让播放器一帧一帧跳，更细。
    func testSparseOverviewOnlyWhenItChangesMoreOftenThanThePlayer() {
        func seekCount(_ speed: Double) -> Int {
            var core = ScrubCore()
            core.keyFrameInterval = 10
            core.start(source: .seekBar, from: 300)
            return seeks(drag(&core, from: 300, speed: speed, frames: 60, cache: sparse(every: 10)).actions).count
        }
        XCTAssertEqual(seekCount(600), 0, "8 秒拖完 80 分钟：全用备好的")
        XCTAssertEqual(seekCount(-600), 0)
        XCTAssertEqual(seekCount(100), 0, "播放器跳关键帧也是 10 秒才变一次，不如直接换")
        XCTAssertGreaterThan(seekCount(20), 30, "慢慢挪：播放器一次精确跳转几十毫秒，比 0.5 秒换一张好")
        XCTAssertGreaterThan(seekCount(-20), 30)
    }

    /// 速度在门槛附近晃：不会一会儿用备好的、一会儿让播放器跳。
    func testOverviewDoesNotFlickerAroundTheThreshold() {
        var core = ScrubCore()
        core.keyFrameInterval = 10
        core.start(source: .seekBar, from: 300)
        let fast = drag(&core, from: 300, speed: 70, frames: 30, cache: sparse(every: 10))
        XCTAssertTrue(core.showingCache)
        let slower = drag(&core, from: fast.position, speed: 50, frames: 60, startTime: fast.time, cache: sparse(every: 10))
        XCTAssertTrue(seeks(slower.actions).isEmpty)
    }

    /// 一下按到进度条别处：马上换上附近的一张；手指不接着动，就让播放器精确跳。
    func testPressingFarAwayShowsTheNearestPictureThenSettles() {
        for position in [404.0, 104] {
            var core = ScrubCore()
            core.keyFrameInterval = 10
            core.start(source: .seekBar, from: 100)
            core.scrub(to: position, at: 1)
            let first = core.action(at: 1, seekInFlight: false, cache: sparse(every: 10))
            // 就按在旁边：换不出更近的，不换
            XCTAssertEqual(first, position == 404 ? .show(.rough(400, gap: 10)) : nil)
            XCTAssertNil(core.action(at: 1.02, seekInFlight: false, cache: sparse(every: 10)), "手指可能马上接着动：先不白跳一次")
            XCTAssertEqual(core.action(at: 1 + ScrubCore.firstMoveWait + 0.001, seekInFlight: false, cache: sparse(every: 10)),
                           .seek(SeekCommand(time: position, exact: true)))
        }
    }

    /// 1.5：屏幕上是附近的一张，手指停着：后台把手指下这一帧备出来，马上换上，不用等播放器。
    func testKeepsLookingForACloserPictureWhileTheFingerRests() {
        var core = ScrubCore()
        core.keyFrameInterval = 10
        core.start(source: .seekBar, from: 100)
        core.scrub(to: 404, at: 1)
        let near: (Double) -> ScrubPrepared? = { _ in .rough(403.8, gap: 0.5) }
        XCTAssertEqual(core.action(at: 1, seekInFlight: false, cache: near), .show(.rough(403.8, gap: 0.5)))
        XCTAssertNil(core.action(at: 1.1, seekInFlight: false, cache: near), "没有变化就不再说一遍；离得这么近，也不急着让播放器跳")
        XCTAssertEqual(core.action(at: 1.15, seekInFlight: false, cache: { .exact($0) }), .show(.exact(404)))
        XCTAssertNil(core.action(at: 1.2, seekInFlight: false, cache: { .exact($0) }))
        XCTAssertEqual(core.action(at: 1 + ScrubCore.preparedSettleDelay, seekInFlight: false, cache: { .exact($0) }),
                       .seek(SeekCommand(time: 404, exact: true)), "真停住了：换回原画")
    }

    /// 后台说马上就到：先换上离得最近的、不让播放器跳。屏幕上一直在换就一直等；停着不动了，等一小会儿就让播放器跳。
    func testWaitsForPicturesThatAreAboutToArrive() {
        func waited(screen: (Double) -> Double, _ nearest: @escaping (Double) -> Double?) -> Double? {
            var core = ScrubCore()
            core.keyFrameInterval = 10
            core.start(source: .swipe, from: 100)
            var now = 1.0
            for n in 1...120 {
                now = 1 + Double(n) * frame
                let position = 100 + Double(n) * 0.2
                core.scrub(to: position, at: now)
                if case .seek? = core.action(at: now, seekInFlight: false, screen: screen(position), cache: { .coming(nearest($0), gap: 10) }) {
                    return now - 1
                }
            }
            return nil
        }
        XCTAssertNil(waited(screen: { $0 - 0.5 }) { $0 - 0.5 }, "紧跟在手指后面：一直等")
        XCTAssertEqual(waited(screen: { _ in 100 }) { _ in 90 } ?? 0, ScrubCore.comingPatience, accuracy: 0.03)
        XCTAssertEqual(waited(screen: { _ in 100 }) { _ in nil } ?? 0, ScrubCore.comingPatience, accuracy: 0.03, "一张都没有也一样")
        // 后台慢：备好的一张张多起来，可是都没赶到手指这边，屏幕上还是老样子（1.5 发布前改掉的：这时会一直等，停住一秒多）
        XCTAssertEqual(waited(screen: { _ in 100 }) { $0 - 30 } ?? 0, ScrubCore.comingPatience, accuracy: 0.03)
    }

    /// 白等过一回，就不再信后台说的「马上就到」，一直让播放器跳；手指旁边真有了备好的画面，再重新信它。
    func testStopsWaitingOnceItWaitedInVain() {
        var core = ScrubCore()
        core.keyFrameInterval = 10
        core.start(source: .seekBar, from: 100)
        var now = 1.0
        var position = 100.0
        func step(screen: Double, _ prepared: ScrubPrepared) -> ScrubAction? {
            now += frame
            position += 0.5
            core.scrub(to: position, at: now)
            return core.action(at: now, seekInFlight: false, screen: screen, cache: { _ in prepared })
        }
        func waited(screen: Double) -> Double {
            let start = now
            while now < start + 2 {
                if case .seek? = step(screen: screen, .coming(90, gap: 600)) { break }
            }
            return now - start
        }
        XCTAssertEqual(waited(screen: 100), ScrubCore.comingPatience, accuracy: 0.03)
        XCTAssertEqual(waited(screen: 110), frame, accuracy: 0.001, "播放器跳到了、画面换了：不再等，马上接着跳")
        XCTAssertEqual(waited(screen: 120), frame, accuracy: 0.001)
        // 只有老远的关键帧：不算等到了
        _ = step(screen: 130, .rough(130, gap: 10))
        XCTAssertEqual(waited(screen: 130), frame, accuracy: 0.001)
        // 手指旁边有了：又信它
        guard case .show? = step(screen: 140, .rough(position, gap: 0.5)) else { return XCTFail() }
        XCTAssertEqual(waited(screen: 150), ScrubCore.comingPatience, accuracy: 0.03)
    }

    /// 手指停下了：换画面的规则照旧等满 0.12 秒，后台备画面 35 毫秒就知道。
    func testLiveVelocityDropsAsSoonAsTheFingerStops() {
        var core = ScrubCore()
        core.start(source: .swipe, from: 100)
        for n in 0..<10 { core.scrub(to: 100 + Double(n), at: Double(n) * frame) }
        let last = 9 * frame
        XCTAssertGreaterThan(core.liveVelocity(at: last + 0.02), 50)
        XCTAssertEqual(core.liveVelocity(at: last + 0.04), 0)
        XCTAssertGreaterThan(core.velocity(at: last + 0.04), 50)
        XCTAssertEqual(core.velocity(at: last + 0.13), 0)
    }

    func testKeyFrameSeekCostIsMeasured() {
        var policy = ScrubSeekPolicy()
        policy.keyFrameInterval = 2
        policy.ceiling = 60
        XCTAssertEqual(policy.secondsPerPicture(speed: 500, forward: true, cold: false), 0.03, accuracy: 1e-9, "快：跳一次要多久就是多久")
        XCTAssertEqual(policy.secondsPerPicture(speed: 61, forward: true, cold: false), 2 / 61.0, accuracy: 1e-9, "慢：要等走到下一个关键帧")
        policy.reset()
        XCTAssertEqual(policy.secondsPerPicture(speed: 5, forward: false, cold: false), 0.1, accuracy: 1e-9)
        XCTAssertEqual(policy.secondsPerPicture(speed: 5, forward: true, cold: false), 0.03, accuracy: 1e-9)
        XCTAssertEqual(policy.secondsPerPicture(speed: 5, forward: true, cold: true), 0.1, accuracy: 1e-9, "头一跳往前也要从关键帧解起")
    }

    func testFinishWhileShowingPreparedPictureLandsExactly() {
        var core = ScrubCore()
        core.start(source: .swipe, from: 60)
        let run = drag(&core, from: 60, speed: 20, frames: 30, cache: cache(40, 80))
        XCTAssertEqual(core.finish(at: run.position), SeekCommand(time: run.position, exact: true))
        XCTAssertFalse(core.showingCache)
    }

    func testCancelWhileShowingPreparedPictureDoesNotSeek() {
        var core = ScrubCore()
        core.start(source: .swipe, from: 60)
        _ = drag(&core, from: 60, speed: -20, frames: 30, cache: cache(40, 60))
        XCTAssertNil(core.finish(at: nil))
        XCTAssertFalse(core.showingCache)
    }

    func testOldFrameEntryPointStillIgnoresPreparedPictures() {
        var core = ScrubCore()
        core.start(source: .swipe, from: 60)
        core.scrub(to: 59, at: 0.01)
        XCTAssertEqual(core.frame(at: 0.01, seekInFlight: false), SeekCommand(time: 59, exact: true))
    }

    func testVelocityHasDirection() {
        var core = ScrubCore()
        core.start(source: .swipe, from: 60)
        let back = drag(&core, from: 60, speed: -20, frames: 10, cache: nil)
        XCTAssertEqual(core.velocity(at: back.time), -20, accuracy: 0.01)
        XCTAssertEqual(core.velocity(at: back.time + 1), 0, "手停了")
    }
}

import XCTest
@testable import InfuseCore

/// 快进策略：精确帧 / 关键帧的选择、每帧最多一次、追最新目标、停手补精确帧、松手精确落点。
final class ScrubbingTests: XCTestCase {
    private let frame = 1.0 / 120 // 120Hz 屏幕

    /// 以固定速度（每秒拖过 `speed` 秒视频）拖 `frames` 帧，收集每帧发出的跳转。
    private func drag(
        _ core: inout ScrubCore,
        from start: Double,
        speed: Double,
        frames: Int,
        startTime: Double = 0
    ) -> (commands: [SeekCommand], time: Double, position: Double) {
        var commands: [SeekCommand] = []
        var time = startTime
        var position = start
        for _ in 0..<frames {
            time += frame
            position += speed * frame
            core.scrub(to: position, at: time)
            if let command = core.frame(at: time, seekInFlight: false) {
                commands.append(command)
            }
        }
        return (commands, time, position)
    }

    /// 门槛退回安卓版下限（往前 8、往后 1.2 秒/秒）的情况：关键帧很密（0.1 秒一个）时，关键帧跳转画面也换得很勤。
    /// 下面关于关键帧模式、滞后、停手补帧、松手落点的测试都用它，和 1.1 及以前的行为一样。
    private func floorLimitCore() -> ScrubCore {
        var core = ScrubCore()
        core.keyFrameInterval = 0.1
        return core
    }

    /// 让 core 发一次「往前紧跟精确跳转」的精确跳转，并告诉它这次花了 `cost` 秒。
    private func measureForward(_ core: inout ScrubCore, cost: Double, at time: Double) {
        core.start()
        core.scrub(to: 100, at: time)
        _ = core.frame(at: time, seekInFlight: false) // 第一跳：不记
        core.recordExactSeek(duration: 9)
        core.scrub(to: 100.05, at: time + 0.01) // 每秒 5 秒：低于下限，一定是精确跳转
        _ = core.frame(at: time + 0.01, seekInFlight: false)
        core.recordExactSeek(duration: cost)
        _ = core.finish(at: nil)
    }

    // MARK: - 门槛：关键帧间隔 ÷ 这个方向的实测耗时（1.1.2）

    func testLimitIsKeyFrameIntervalOverDirectionalCost() {
        var policy = ScrubSeekPolicy()
        // 默认：关键帧间隔 5 秒；往前 30 毫秒、往后 100 毫秒
        XCTAssertEqual(policy.exactLimit(forward: true), 5 / 0.03, accuracy: 1e-9)
        XCTAssertEqual(policy.exactLimit(forward: false), 50, accuracy: 1e-9)
        // 实验里的数：关键帧间隔 10 秒，往前 12 毫秒、往后 100 毫秒
        policy.keyFrameInterval = 10
        policy.forwardCost = 0.012
        policy.backwardCost = 0.1
        XCTAssertEqual(policy.exactLimit(forward: true), 10 / 0.012, accuracy: 1e-9, "左右滑不封顶（1.1.1 封顶 60）")
        XCTAssertEqual(policy.exactLimit(forward: false), 100, accuracy: 1e-9)
        // 关键帧很密、精确跳转很慢：不低于安卓版的下限
        policy.keyFrameInterval = 0.5
        policy.backwardCost = 2
        policy.forwardCost = 2
        XCTAssertEqual(policy.exactLimit(forward: true), 8, accuracy: 1e-9)
        XCTAssertEqual(policy.exactLimit(forward: false), 1.2, accuracy: 1e-9)
    }

    func testSeekBarKeepsTheOldCeiling() {
        var policy = ScrubSeekPolicy()
        policy.forwardCost = 0.01
        policy.ceiling = ScrubSource.seekBar.exactCeiling
        XCTAssertEqual(policy.exactLimit(forward: true), 60, accuracy: 1e-9, "拖进度条和 1.1.1 一样封顶每秒 60 秒")
        XCTAssertEqual(policy.exactLimit(forward: false), 50, accuracy: 1e-9, "没到上限时照公式")
        XCTAssertNil(ScrubSource.swipe.exactCeiling)

        var core = ScrubCore()
        core.start(source: .seekBar)
        let bar = drag(&core, from: 100, speed: 90, frames: 30)
        XCTAssertTrue(bar.commands.dropFirst().allSatisfy { !$0.exact }, "进度条上每秒 90 秒：关键帧，和 1.1.1 一样")
        _ = core.finish(at: nil)
        core.start(source: .swipe)
        let swipe = drag(&core, from: 100, speed: 90, frames: 30)
        XCTAssertTrue(swipe.commands.allSatisfy(\.exact), "左右滑每秒 90 秒：往前精确跳转够快，照样精确")
    }

    /// 1.1.1 的反馈：「左右滑画面一帧一帧生硬变化」。用实验量到的数（关键帧 10 秒、往前 12 毫秒、往后 100 毫秒），
    /// 左右滑的常见速度（每秒 10～40 秒）往前往后都要精确到帧。
    func testTypicalSwipeSpeedsAreFrameExactOnSparseKeyFrames() {
        var core = ScrubCore()
        core.keyFrameInterval = 10
        for speed in [10.0, 24, 40] {
            core.start()
            let forward = drag(&core, from: 100, speed: speed, frames: 60)
            XCTAssertTrue(forward.commands.allSatisfy(\.exact), "往前每秒 \(speed) 秒")
            let backward = drag(&core, from: forward.position, speed: -speed, frames: 60, startTime: forward.time)
            XCTAssertFalse(backward.commands.isEmpty)
            XCTAssertTrue(backward.commands.allSatisfy(\.exact), "往后每秒 \(speed) 秒")
            _ = core.finish(at: nil)
        }
    }

    /// 1.1.1 的毛病：冷启动那次跳转（100～250 毫秒）被当成了精确跳转的耗时，门槛掉到下限。
    func testColdSeeksAreNotMeasured() {
        var core = ScrubCore()
        core.recordExactSeek(duration: 0.25) // 续播、双击这些单次跳转：没在拖，不记
        XCTAssertEqual(core.forwardSeekCost, ScrubSeekPolicy.defaultForwardCost, accuracy: 1e-9)
        XCTAssertEqual(core.backwardSeekCost, ScrubSeekPolicy.defaultBackwardCost, accuracy: 1e-9)

        core.start()
        core.scrub(to: 100, at: 0.01)
        XCTAssertEqual(core.frame(at: 0.01, seekInFlight: false)?.exact, true)
        core.recordExactSeek(duration: 0.25) // 每次拖动的第一跳：不记
        XCTAssertEqual(core.forwardSeekCost, ScrubSeekPolicy.defaultForwardCost, accuracy: 1e-9)
        XCTAssertEqual(core.backwardSeekCost, ScrubSeekPolicy.defaultBackwardCost, accuracy: 1e-9)

        core.scrub(to: 102, at: 0.02)
        XCTAssertNotNil(core.finish(at: 102))
        core.recordExactSeek(duration: 0.25) // 松手的最后一跳：不记
        XCTAssertEqual(core.forwardSeekCost, ScrubSeekPolicy.defaultForwardCost, accuracy: 1e-9)
    }

    func testCostsAreMeasuredPerDirection() {
        var core = ScrubCore()
        core.start()
        core.scrub(to: 100, at: 0.01)
        _ = core.frame(at: 0.01, seekInFlight: false)
        core.recordExactSeek(duration: 0.2) // 第一跳不记

        core.scrub(to: 100.5, at: 0.02)
        XCTAssertEqual(core.frame(at: 0.02, seekInFlight: false), SeekCommand(time: 100.5, exact: true))
        core.recordExactSeek(duration: 0.01)
        XCTAssertEqual(core.forwardSeekCost, 0.03 * 0.7 + 0.01 * 0.3, accuracy: 1e-9, "往前：旧 7 成 + 新 3 成")
        XCTAssertEqual(core.backwardSeekCost, 0.1, accuracy: 1e-9, "往后的不受影响")

        core.scrub(to: 100.4, at: 0.03)
        XCTAssertEqual(core.frame(at: 0.03, seekInFlight: false), SeekCommand(time: 100.4, exact: true))
        core.recordExactSeek(duration: 0.2)
        XCTAssertEqual(core.backwardSeekCost, 0.1 * 0.7 + 0.2 * 0.3, accuracy: 1e-9)
        XCTAssertEqual(core.forwardSeekCost, 0.024, accuracy: 1e-9)

        core.recordExactSeek(duration: 0.5)
        XCTAssertEqual(core.backwardSeekCost, 0.13, accuracy: 1e-9, "同一跳只记一次")

        core.scrub(to: 100.6, at: 0.04)
        _ = core.frame(at: 0.04, seekInFlight: false)
        core.recordExactSeek(duration: 50)
        XCTAssertEqual(core.forwardSeekCost, 0.024 * 0.7 + 2.0 * 0.3, accuracy: 1e-9, "单次异常值最多按 2 秒算")
    }

    func testForwardSeekRightAfterKeyFrameSeekIsNotMeasured() {
        var core = floorLimitCore()
        core.start()
        let fast = drag(&core, from: 100, speed: 24, frames: 10)
        XCTAssertEqual(fast.commands.last?.exact, false)
        // 停手：补一次精确跳转，紧跟在关键帧跳转后面（要从关键帧重解），不记
        core.scrub(to: fast.position + 0.5, at: fast.time + 0.01)
        let settle = core.frame(at: fast.time + 0.2, seekInFlight: false)
        XCTAssertEqual(settle?.exact, true)
        core.recordExactSeek(duration: 0.3)
        XCTAssertEqual(core.forwardSeekCost, ScrubSeekPolicy.defaultForwardCost, accuracy: 1e-9)
    }

    func testMeasuredCostsSurviveRestartAndMoveTheLimit() {
        var core = ScrubCore()
        for i in 0..<30 {
            measureForward(&core, cost: 0.2, at: Double(i))
        }
        XCTAssertEqual(core.forwardSeekCost, 0.2, accuracy: 0.001, "一次拖动结束不清掉实测值")
        XCTAssertEqual(core.exactLimit(forward: true), 5 / core.forwardSeekCost, accuracy: 1e-9)
        core.start()
        let result = drag(&core, from: 100, speed: 40, frames: 30)
        XCTAssertEqual(result.commands.last?.exact, false, "往前精确跳转一次要 200 毫秒时（门槛 25），每秒 40 秒改用关键帧")
        let slow = drag(&core, from: result.position, speed: 10, frames: 30, startTime: result.time)
        XCTAssertEqual(slow.commands.last?.exact, true, "降到 25 × 0.6 = 15 以下回到精确帧")
    }

    func testKeyFrameIntervalIsValidated() {
        var core = ScrubCore()
        XCTAssertEqual(core.keyFrameInterval, 5, "没量出来时按 5 秒估")
        core.keyFrameInterval = 2
        XCTAssertEqual(core.keyFrameInterval, 2)
        core.keyFrameInterval = .nan
        XCTAssertEqual(core.keyFrameInterval, 2, "无效值不理")
        core.keyFrameInterval = 0
        XCTAssertEqual(core.keyFrameInterval, 2)
        core.keyFrameInterval = 500
        XCTAssertEqual(core.keyFrameInterval, 60)
        XCTAssertEqual(core.exactLimit(forward: false), 60 / 0.1, accuracy: 1e-9)
    }

    func testFlingOnSparseKeyFramesBackwardUsesKeyFrames() {
        var core = ScrubCore() // 默认：关键帧 5 秒、往后 100 毫秒 → 往后门槛 50
        core.start()
        let result = drag(&core, from: 500, speed: -90, frames: 30)
        XCTAssertTrue(result.commands[0].exact, "第一下还算不出速度，按精确处理")
        XCTAssertTrue(result.commands.dropFirst().allSatisfy { !$0.exact }, "往后每秒 90 秒是在甩，用关键帧")
    }

    // MARK: - 模拟：照拖动实验量到的耗时，左右滑每秒能换几张画面

    /// 一台假的播放器，耗时照实验（run 48764938225）：
    /// - 精确跳转：接着上次解码往前走（同一段关键帧间隔内）12 毫秒；其他（往后、跨太远）要从关键帧重解 100 毫秒；
    ///   打开视频后的第一次 200 毫秒（冷启动）；
    /// - 关键帧跳转 5 毫秒，画面落在前一个关键帧上。
    /// 驱动方式和 App 的 ScrubDriver 一样：120Hz 每帧问一次，跳转完成后马上追最新位置。返回每秒换了几张画面、精确跳转占几成。
    private func simulateSwipe(
        _ core: inout ScrubCore,
        from start: Double,
        speed: Double,
        seconds: Double,
        keyFrameInterval: Double,
        decoder: inout Double?
    ) -> (framesPerSecond: Double, exactShare: Double) {
        var shown: Double?
        var changes = 0
        var exactCount = 0
        var total = 0
        var inFlight: (done: Double, command: SeekCommand, cost: Double)?
        let tick = 1.0 / 120

        func send(_ command: SeekCommand, at now: Double) {
            let cost: Double
            if !command.exact {
                cost = 0.005
            } else if let at = decoder {
                cost = command.time >= at && command.time - at < keyFrameInterval ? 0.012 : 0.1
            } else {
                cost = 0.2
            }
            inFlight = (now + cost, command, cost)
            total += 1
            if command.exact { exactCount += 1 }
        }

        core.start()
        var now = 0.0
        while now < seconds {
            now += tick
            core.scrub(to: start + speed * now, at: now)
            if let seek = inFlight, now >= seek.done {
                inFlight = nil
                let picture = seek.command.exact
                    ? seek.command.time
                    : (seek.command.time / keyFrameInterval).rounded(.down) * keyFrameInterval
                decoder = picture
                if seek.command.exact { core.recordExactSeek(duration: seek.cost) }
                if picture != shown {
                    shown = picture
                    changes += 1
                }
            }
            if let command = core.frame(at: now, seekInFlight: inFlight != nil) {
                send(command, at: now)
            }
        }
        _ = core.finish(at: nil)
        return (Double(changes) / seconds, total > 0 ? Double(exactCount) / Double(total) : 0)
    }

    /// 1.1.1 的反馈：「左右滑画面一帧一帧生硬变化」。关键帧 10 秒一个（像下载的片子）、每秒拖过 24 秒视频：
    /// 1.1.1 在这里全走关键帧，每秒只换 2～3 张画面（24 ÷ 10）；现在往前、往后都应该远多于它。
    func testSimulatedSwipeOnSparseKeyFramesChangesPicturesOften() {
        var core = ScrubCore()
        core.keyFrameInterval = 10
        var decoder: Double?
        let forward = simulateSwipe(&core, from: 100, speed: 24, seconds: 3, keyFrameInterval: 10, decoder: &decoder)
        print("模拟左右滑：往前每秒 \(forward.framesPerSecond) 张，精确 \(forward.exactShare)")
        XCTAssertEqual(forward.exactShare, 1, accuracy: 1e-9, "往前全部精确到帧")
        XCTAssertGreaterThan(forward.framesPerSecond, 40, "往前每秒换的画面（1.1.1 约 2～3 张）")
        XCTAssertLessThan(core.forwardSeekCost, 0.02, "冷启动那次 200 毫秒没带偏往前的耗时")

        let backward = simulateSwipe(&core, from: 172, speed: -24, seconds: 3, keyFrameInterval: 10, decoder: &decoder)
        print("模拟左右滑：往后每秒 \(backward.framesPerSecond) 张，精确 \(backward.exactShare)")
        XCTAssertEqual(backward.exactShare, 1, accuracy: 1e-9, "往后也精确到帧（门槛 10 ÷ 0.1 = 100）")
        XCTAssertGreaterThan(backward.framesPerSecond, 7, "往后每秒换的画面（1.1.1 约 2～3 张）")
        XCTAssertEqual(core.backwardSeekCost, 0.1, accuracy: 0.001)
    }

    /// 往后甩得很快（每秒 150 秒）：精确跳转每秒只能换 10 张，关键帧每秒能换 15 张，这时用关键帧。
    func testSimulatedBackwardFlingSwitchesToKeyFrames() {
        var core = ScrubCore()
        core.keyFrameInterval = 10
        var decoder: Double?
        let fling = simulateSwipe(&core, from: 1000, speed: -150, seconds: 1, keyFrameInterval: 10, decoder: &decoder)
        print("模拟往后甩：每秒 \(fling.framesPerSecond) 张，精确 \(fling.exactShare)")
        XCTAssertLessThan(fling.exactShare, 0.2)
        XCTAssertGreaterThan(fling.framesPerSecond, 10)
    }

    // MARK: - 关键帧间隔怎么估

    func testKeyFrameIntervalEstimate() {
        // 规整的：每 2 秒一个，读了 60 秒
        let regular = stride(from: 0.0, to: 60, by: 2).map { $0 }
        XCTAssertEqual(KeyFrameInterval.estimate(syncTimes: regular, readEnd: 60)!, 2, accuracy: 1e-9)
        // 每 10 秒一个，读到 59.9 秒
        XCTAssertEqual(KeyFrameInterval.estimate(syncTimes: [0, 10, 20, 30, 40, 50], readEnd: 59.9)!, 10, accuracy: 1e-9)
        // 顺序乱的也行
        XCTAssertEqual(KeyFrameInterval.estimate(syncTimes: [20, 0, 10], readEnd: 25)!, 10, accuracy: 1e-9)
        // 前面密、后面很久没有：按密度（3 个关键帧 60 秒）
        XCTAssertEqual(KeyFrameInterval.estimate(syncTimes: [0, 2, 4], readEnd: 60)!, 20, accuracy: 1e-9)
        // 只有开头一个关键帧：至少是读过的长度
        XCTAssertEqual(KeyFrameInterval.estimate(syncTimes: [0], readEnd: 60)!, 60, accuracy: 1e-9)
        XCTAssertEqual(KeyFrameInterval.estimate(syncTimes: [0], readEnd: 12)!, 12, accuracy: 1e-9, "短视频")
        // 读到足够多的关键帧就提前停下：读到的位置刚过最后一个关键帧
        let early = stride(from: 0.0, through: 16, by: 2).map { $0 }
        XCTAssertEqual(early.count, KeyFrameInterval.enoughKeyFrames)
        XCTAssertEqual(KeyFrameInterval.estimate(syncTimes: early, readEnd: 16.5)!, 2, accuracy: 1e-9)
        // 每一帧都是关键帧
        let intra = (0..<300).map { Double($0) / 30 }
        XCTAssertEqual(KeyFrameInterval.estimate(syncTimes: intra, readEnd: 10)!, 1.0 / 30, accuracy: 1e-3)
    }

    func testKeyFrameIntervalEstimateWithoutData() {
        XCTAssertNil(KeyFrameInterval.estimate(syncTimes: [], readEnd: 60), "一个关键帧都没读到：按默认值估")
        XCTAssertNil(KeyFrameInterval.estimate(syncTimes: [.nan, -1], readEnd: 60))
        XCTAssertNil(KeyFrameInterval.estimate(syncTimes: [5], readEnd: 5), "读到的长度为 0")
        XCTAssertNil(KeyFrameInterval.estimate(syncTimes: [70], readEnd: 60), "读的范围以外的不算")
    }

    // MARK: - 策略（带滞后；精确跳转很慢时的安卓版门槛）

    func testForwardPolicyWithHysteresis() {
        var policy = ScrubSeekPolicy()
        policy.keyFrameInterval = 0.1
        XCTAssertTrue(policy.shouldSeekExactly(speed: 6, forward: true))
        XCTAssertFalse(policy.shouldSeekExactly(speed: 9, forward: true))
        // 已经在关键帧模式：要降到 8 × 0.6 = 4.8 以下才回到精确模式。
        XCTAssertFalse(policy.shouldSeekExactly(speed: 6, forward: true))
        XCTAssertFalse(policy.shouldSeekExactly(speed: 4.9, forward: true))
        XCTAssertTrue(policy.shouldSeekExactly(speed: 4.7, forward: true))
    }

    func testBackwardPolicyWithHysteresis() {
        var policy = ScrubSeekPolicy()
        policy.keyFrameInterval = 0.1
        XCTAssertTrue(policy.shouldSeekExactly(speed: 1.0, forward: false))
        XCTAssertFalse(policy.shouldSeekExactly(speed: 1.3, forward: false))
        XCTAssertFalse(policy.shouldSeekExactly(speed: 0.8, forward: false)) // 0.8 > 1.2 × 0.6
        XCTAssertTrue(policy.shouldSeekExactly(speed: 0.7, forward: false))
    }

    func testPolicyResetLeavesKeyFrameMode() {
        var policy = ScrubSeekPolicy()
        policy.keyFrameInterval = 0.1
        XCTAssertFalse(policy.shouldSeekExactly(speed: 20, forward: true))
        policy.reset()
        XCTAssertTrue(policy.shouldSeekExactly(speed: 6, forward: true))
    }

    // MARK: - 速度

    func testVelocity() {
        var tracker = ScrubVelocityTracker()
        XCTAssertEqual(tracker.speed(at: 0), 0)
        tracker.record(position: 10, at: 1.00)
        XCTAssertEqual(tracker.speed(at: 1.00), 0, "只有一个点时算不出速度")
        tracker.record(position: 11, at: 1.10)
        XCTAssertEqual(tracker.speed(at: 1.10), 10, accuracy: 1e-9)
        XCTAssertEqual(tracker.speed(at: 1.25), 0, "最后一次移动超过 120 毫秒就当作手停了")
    }

    func testVelocityUsesOnlyLastSixSamples() {
        var tracker = ScrubVelocityTracker()
        // 先很快，后面 6 个点很慢：只按最近 6 个点算。
        tracker.record(position: 0, at: 0.00)
        tracker.record(position: 50, at: 0.01)
        for i in 1...6 {
            tracker.record(position: 50 + Double(i) * 0.01, at: 0.01 + Double(i) * 0.01)
        }
        XCTAssertEqual(tracker.speed(at: 0.07), 1, accuracy: 1e-9)
    }

    // MARK: - 拖动

    func testSlowForwardDragIsFrameExact() {
        var core = ScrubCore()
        core.start()
        let result = drag(&core, from: 100, speed: 2.4, frames: 60)
        XCTAssertFalse(result.commands.isEmpty)
        XCTAssertTrue(result.commands.allSatisfy(\.exact), "往前慢拖每一步都精确到帧")
        // 每次移动不到一帧（1/30 秒）就跳过，所以发出的跳转比帧数少。
        XCTAssertLessThan(result.commands.count, 60)
        XCTAssertGreaterThan(result.commands.count, 20)
    }

    func testFastForwardDragUsesKeyFrames() {
        var core = floorLimitCore()
        core.start()
        let result = drag(&core, from: 100, speed: 24, frames: 30)
        XCTAssertEqual(result.commands.count, 30, "关键帧模式每帧都发")
        XCTAssertTrue(result.commands[0].exact, "第一下还算不出速度，按精确处理")
        XCTAssertTrue(result.commands.dropFirst().allSatisfy { !$0.exact })
    }

    func testSlowingDownReturnsToExactOnlyBelowHysteresis() {
        var core = floorLimitCore()
        core.start()
        let fast = drag(&core, from: 100, speed: 24, frames: 20)
        let medium = drag(&core, from: fast.position, speed: 6, frames: 30, startTime: fast.time)
        XCTAssertTrue(medium.commands.allSatisfy { !$0.exact }, "6 秒/秒仍高于 4.8，保持关键帧，不来回切换")
        let slow = drag(&core, from: medium.position, speed: 3, frames: 30, startTime: medium.time)
        XCTAssertEqual(slow.commands.last?.exact, true, "降到 4.8 以下回到精确帧")
    }

    func testSlowBackwardDragIsFrameExact() {
        var core = ScrubCore()
        core.start()
        let result = drag(&core, from: 100, speed: -1.0, frames: 60)
        XCTAssertFalse(result.commands.isEmpty)
        XCTAssertTrue(result.commands.allSatisfy(\.exact))
    }

    func testFasterBackwardDragUsesKeyFrames() {
        var core = floorLimitCore()
        core.start()
        let result = drag(&core, from: 100, speed: -3, frames: 30)
        XCTAssertEqual(result.commands.last?.exact, false, "往后超过 1.2 秒/秒就用关键帧")
        XCTAssertTrue(result.commands.contains { !$0.exact })
    }

    func testSubFrameMoveAfterExactSeekIsSkipped() {
        var core = ScrubCore()
        core.frameDuration = 1.0 / 24
        core.start()
        core.scrub(to: 50, at: 0.01)
        XCTAssertEqual(core.frame(at: 0.01, seekInFlight: false), SeekCommand(time: 50, exact: true))
        core.scrub(to: 50.03, at: 0.02) // 不到一帧（1/24 ≈ 0.042 秒）
        XCTAssertNil(core.frame(at: 0.02, seekInFlight: false))
        core.scrub(to: 50.05, at: 0.03) // 超过一帧
        XCTAssertEqual(core.frame(at: 0.03, seekInFlight: false)?.time, 50.05)
    }

    func testOnlyNewestPositionIsSentEachFrame() {
        var core = ScrubCore()
        core.start()
        core.scrub(to: 10, at: 0.001)
        core.scrub(to: 12, at: 0.002)
        core.scrub(to: 14, at: 0.003)
        XCTAssertEqual(core.frame(at: 0.004, seekInFlight: false)?.time, 14)
        XCTAssertNil(core.frame(at: 0.012, seekInFlight: false), "没有新位置就不再发")
    }

    func testWaitsForSeekInFlightThenChasesNewestTarget() {
        var core = ScrubCore()
        core.start()
        core.scrub(to: 10, at: 0.01)
        XCTAssertNotNil(core.frame(at: 0.01, seekInFlight: false))
        core.scrub(to: 20, at: 0.02)
        XCTAssertNil(core.frame(at: 0.02, seekInFlight: true), "上一次跳转没完成时先不发")
        core.scrub(to: 30, at: 0.03)
        XCTAssertNil(core.frame(at: 0.03, seekInFlight: true))
        XCTAssertEqual(core.frame(at: 0.04, seekInFlight: false)?.time, 30, "完成后直接追最新位置")
    }

    func testRestingFingerSettlesOnExactFrame() {
        var core = floorLimitCore()
        core.start()
        let result = drag(&core, from: 100, speed: 24, frames: 10)
        XCTAssertEqual(result.commands.last?.exact, false)
        XCTAssertNil(core.frame(at: result.time + 0.05, seekInFlight: false), "停手不到 90 毫秒")
        XCTAssertEqual(
            core.frame(at: result.time + 0.091, seekInFlight: false),
            SeekCommand(time: result.position, exact: true),
            "停手 90 毫秒后补一次精确跳转"
        )
        XCTAssertNil(core.frame(at: result.time + 0.2, seekInFlight: false), "只补一次")
    }

    func testSettleAlsoLandsOnSkippedSubFrameMove() {
        var core = ScrubCore()
        core.start()
        core.scrub(to: 100, at: 0.01)
        XCTAssertEqual(core.frame(at: 0.01, seekInFlight: false), SeekCommand(time: 100, exact: true))
        core.scrub(to: 100.01, at: 0.02)
        XCTAssertNil(core.frame(at: 0.02, seekInFlight: false))
        XCTAssertEqual(core.frame(at: 0.12, seekInFlight: false), SeekCommand(time: 100.01, exact: true))
    }

    func testSettleWaitsForSeekInFlight() {
        var core = floorLimitCore()
        core.start()
        let result = drag(&core, from: 100, speed: 24, frames: 10)
        XCTAssertNil(core.frame(at: result.time + 0.1, seekInFlight: true))
        XCTAssertEqual(core.frame(at: result.time + 0.11, seekInFlight: false)?.exact, true)
    }

    func testAfterSettleNextMoveStartsInExactMode() {
        var core = floorLimitCore()
        core.start()
        let fast = drag(&core, from: 100, speed: 24, frames: 10)
        _ = core.frame(at: fast.time + 0.1, seekInFlight: false)
        // 停顿后重新慢慢拖：速度窗口已过期，从精确模式开始。
        let slow = drag(&core, from: fast.position, speed: 2, frames: 20, startTime: fast.time + 0.2)
        XCTAssertTrue(slow.commands.allSatisfy(\.exact))
    }

    // MARK: - 松手

    func testFinishAfterKeyFrameSeekLandsExactly() {
        var core = floorLimitCore()
        core.start()
        let result = drag(&core, from: 100, speed: 24, frames: 10)
        XCTAssertEqual(core.finish(at: result.position), SeekCommand(time: result.position, exact: true))
        XCTAssertFalse(core.isActive)
    }

    func testFinishSkipsSeekWhenAlreadyExactAtFinalPosition() {
        var core = ScrubCore()
        core.start()
        core.scrub(to: 42, at: 0.01)
        XCTAssertEqual(core.frame(at: 0.01, seekInFlight: false), SeekCommand(time: 42, exact: true))
        XCTAssertNil(core.finish(at: 42))
    }

    func testFinishWithoutMovingOrCancelledDoesNotSeek() {
        var core = ScrubCore()
        core.start()
        XCTAssertNil(core.finish(at: 10), "没拖动过")

        core.start()
        core.scrub(to: 20, at: 0.01)
        XCTAssertNil(core.finish(at: nil), "取消")
        XCTAssertFalse(core.isActive)
    }

    func testIgnoresInputWhenNotActive() {
        var core = ScrubCore()
        core.scrub(to: 10, at: 0.01)
        XCTAssertNil(core.frame(at: 0.02, seekInFlight: false))
        XCTAssertNil(core.finish(at: 10))
    }

    func testRestartClearsPreviousState() {
        var core = ScrubCore()
        core.start()
        _ = drag(&core, from: 100, speed: 24, frames: 10)
        _ = core.finish(at: 104)
        core.start()
        XCTAssertNil(core.lastSent)
        core.scrub(to: 5, at: 1)
        XCTAssertEqual(core.frame(at: 1, seekInFlight: false), SeekCommand(time: 5, exact: true))
    }

    // MARK: - 左右滑动距离

    func testSwipeFullWidthIsSixtySeconds() {
        XCTAssertEqual(SwipeSeek.target(start: 100, dx: 600, width: 600, duration: 1000), 160, accuracy: 1e-9)
        XCTAssertEqual(SwipeSeek.target(start: 100, dx: 100, width: 600, duration: 1000), 110, accuracy: 1e-9, "划 1/6 屏 = 10 秒")
        XCTAssertEqual(SwipeSeek.target(start: 100, dx: -300, width: 600, duration: 1000), 70, accuracy: 1e-9)
    }

    func testSwipeClampsToVideo() {
        XCTAssertEqual(SwipeSeek.target(start: 5, dx: -300, width: 600, duration: 1000), 0)
        XCTAssertEqual(SwipeSeek.target(start: 990, dx: 300, width: 600, duration: 1000), 1000)
        XCTAssertEqual(SwipeSeek.target(start: 50, dx: 300, width: 0, duration: 1000), 50)
    }

    // MARK: - 进度条精调

    func testFineScrubLevels() {
        XCTAssertEqual(FineScrub.level(lift: -20), 0)
        XCTAssertEqual(FineScrub.level(lift: 0), 0)
        XCTAssertEqual(FineScrub.level(lift: 48), 0)
        XCTAssertEqual(FineScrub.level(lift: 48.5), 1)
        XCTAssertEqual(FineScrub.level(lift: 112.5), 2)
        XCTAssertEqual(FineScrub.level(lift: 176.5), 3)
        XCTAssertEqual(FineScrub.level(lift: 400), 3)
    }

    func testFineScrubScalesAndLabels() {
        XCTAssertEqual(FineScrub.scale(level: 0), 1)
        XCTAssertEqual(FineScrub.scale(level: 1), 0.25)
        XCTAssertEqual(FineScrub.scale(level: 2), 1.0 / 16)
        XCTAssertEqual(FineScrub.scale(level: 3), 1.0 / 64)
        XCTAssertNil(FineScrub.label(level: 0))
        XCTAssertEqual(FineScrub.label(level: 1), "1/4 精调")
        XCTAssertEqual(FineScrub.label(level: 2), "1/16 精调")
        XCTAssertEqual(FineScrub.label(level: 3), "逐帧精调")
    }

    func testFineScrubAdvance() {
        // 400pt 长的进度条、4000 秒的视频：正常速度 10pt = 100 秒。
        XCTAssertEqual(FineScrub.advance(from: 100, dx: 10, trackWidth: 400, duration: 4000, level: 0), 200, accuracy: 1e-9)
        XCTAssertEqual(FineScrub.advance(from: 100, dx: 10, trackWidth: 400, duration: 4000, level: 1), 125, accuracy: 1e-9)
        XCTAssertEqual(FineScrub.advance(from: 100, dx: 10, trackWidth: 400, duration: 4000, level: 3), 101.5625, accuracy: 1e-9)
        XCTAssertEqual(FineScrub.advance(from: 3990, dx: 100, trackWidth: 400, duration: 4000, level: 0), 4000)
    }
}

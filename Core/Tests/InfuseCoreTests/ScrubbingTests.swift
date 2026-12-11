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

    /// 精确跳转很慢（一次 2 秒）的情况：门槛退回安卓版的下限（往前 8、往后 1.2 秒/秒）。
    /// 下面关于关键帧模式、滞后、停手补帧、松手落点的测试都用它，和 1.1 及以前的行为一样。
    private func slowSeekCore() -> ScrubCore {
        var core = ScrubCore()
        core.recordExactSeek(duration: 2.0)
        return core
    }

    // MARK: - 门槛跟着实测的精确跳转速度走（1.1.1）

    func testLimitFollowsMeasuredExactSeekCost() {
        var policy = ScrubSeekPolicy()
        // 默认 50 毫秒：关键帧间隔 2 秒 ÷ 0.05 = 每秒 40 秒视频，两个方向一样
        XCTAssertEqual(policy.exactLimit(forward: true), 40, accuracy: 1e-9)
        XCTAssertEqual(policy.exactLimit(forward: false), 40, accuracy: 1e-9)
        policy.exactSeekCost = 0.02 // 100，封顶 60
        XCTAssertEqual(policy.exactLimit(forward: true), 60, accuracy: 1e-9)
        policy.exactSeekCost = 0.1 // 20
        XCTAssertEqual(policy.exactLimit(forward: true), 20, accuracy: 1e-9)
        XCTAssertEqual(policy.exactLimit(forward: false), 20, accuracy: 1e-9)
        policy.exactSeekCost = 0.5 // 4：往前不低于安卓版的 8，往后就是 4
        XCTAssertEqual(policy.exactLimit(forward: true), 8, accuracy: 1e-9)
        XCTAssertEqual(policy.exactLimit(forward: false), 4, accuracy: 1e-9)
        policy.exactSeekCost = 2.0 // 1：退回安卓版的 8 / 1.2
        XCTAssertEqual(policy.exactLimit(forward: true), 8, accuracy: 1e-9)
        XCTAssertEqual(policy.exactLimit(forward: false), 1.2, accuracy: 1e-9)
    }

    /// 1.1 的反馈：左右滑比拖进度条卡很多。左右滑常见的速度是每秒 10～40 秒视频，
    /// 精确跳转够快的手机上，这个速度要每一步都精确到帧（往前往后都是）。
    func testTypicalSwipeSpeedIsFrameExactWhenSeeksAreFast() {
        var core = ScrubCore()
        core.recordExactSeek(duration: 0.03)
        core.start()
        let forward = drag(&core, from: 100, speed: 24, frames: 60)
        XCTAssertEqual(forward.commands.count, 60, "120Hz 下每帧走 0.2 秒，超过一帧，每帧都发")
        XCTAssertTrue(forward.commands.allSatisfy(\.exact), "往前每秒 24 秒视频也精确到帧")
        let backward = drag(&core, from: forward.position, speed: -24, frames: 60, startTime: forward.time)
        XCTAssertFalse(backward.commands.isEmpty)
        XCTAssertTrue(backward.commands.allSatisfy(\.exact), "往后同样精确：苹果的播放器往前往后一样费力")
    }

    func testFlingStillUsesKeyFrames() {
        var core = ScrubCore()
        core.recordExactSeek(duration: 0.01) // 再快的手机，门槛也封顶 60
        core.start()
        let result = drag(&core, from: 100, speed: 90, frames: 30)
        XCTAssertTrue(result.commands[0].exact, "第一下还算不出速度，按精确处理")
        XCTAssertTrue(result.commands.dropFirst().allSatisfy { !$0.exact }, "每秒 90 秒视频是在甩，用关键帧")
    }

    func testSlowExactSeeksLowerTheLimit() {
        var core = ScrubCore()
        core.recordExactSeek(duration: 0.2) // 门槛 = 2 ÷ 0.2 = 10
        core.start()
        let result = drag(&core, from: 100, speed: 24, frames: 30)
        XCTAssertEqual(result.commands.last?.exact, false, "精确跳转一次要 200 毫秒时，每秒 24 秒视频改用关键帧")
        let slow = drag(&core, from: result.position, speed: 5, frames: 30, startTime: result.time)
        XCTAssertEqual(slow.commands.last?.exact, true, "降到 10 × 0.6 = 6 以下回到精确帧")
    }

    func testMeasuredCostIsSmoothedAndSurvivesRestart() {
        var core = ScrubCore()
        XCTAssertEqual(core.exactSeekCost, 0.05, accuracy: 1e-9, "还没测过：默认 50 毫秒")
        core.recordExactSeek(duration: 0.1)
        XCTAssertEqual(core.exactSeekCost, 0.1, accuracy: 1e-9, "第一次直接采用")
        core.recordExactSeek(duration: 0.2)
        XCTAssertEqual(core.exactSeekCost, 0.13, accuracy: 1e-9, "之后按旧 7 成 + 新 3 成平滑")
        core.start()
        _ = core.finish(at: nil)
        core.start()
        XCTAssertEqual(core.exactSeekCost, 0.13, accuracy: 1e-9, "一次拖动结束不清掉实测值")
        core.recordExactSeek(duration: 50)
        XCTAssertEqual(core.exactSeekCost, 0.13 * 0.7 + 2.0 * 0.3, accuracy: 1e-9, "单次异常值最多按 2 秒算")
    }

    // MARK: - 策略（带滞后；精确跳转很慢时的安卓版门槛）

    func testForwardPolicyWithHysteresis() {
        var policy = ScrubSeekPolicy()
        policy.exactSeekCost = 2.0
        XCTAssertTrue(policy.shouldSeekExactly(speed: 6, forward: true))
        XCTAssertFalse(policy.shouldSeekExactly(speed: 9, forward: true))
        // 已经在关键帧模式：要降到 8 × 0.6 = 4.8 以下才回到精确模式。
        XCTAssertFalse(policy.shouldSeekExactly(speed: 6, forward: true))
        XCTAssertFalse(policy.shouldSeekExactly(speed: 4.9, forward: true))
        XCTAssertTrue(policy.shouldSeekExactly(speed: 4.7, forward: true))
    }

    func testBackwardPolicyWithHysteresis() {
        var policy = ScrubSeekPolicy()
        policy.exactSeekCost = 2.0
        XCTAssertTrue(policy.shouldSeekExactly(speed: 1.0, forward: false))
        XCTAssertFalse(policy.shouldSeekExactly(speed: 1.3, forward: false))
        XCTAssertFalse(policy.shouldSeekExactly(speed: 0.8, forward: false)) // 0.8 > 1.2 × 0.6
        XCTAssertTrue(policy.shouldSeekExactly(speed: 0.7, forward: false))
    }

    func testPolicyResetLeavesKeyFrameMode() {
        var policy = ScrubSeekPolicy()
        policy.exactSeekCost = 2.0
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
        var core = slowSeekCore()
        core.start()
        let result = drag(&core, from: 100, speed: 24, frames: 30)
        XCTAssertEqual(result.commands.count, 30, "关键帧模式每帧都发")
        XCTAssertTrue(result.commands[0].exact, "第一下还算不出速度，按精确处理")
        XCTAssertTrue(result.commands.dropFirst().allSatisfy { !$0.exact })
    }

    func testSlowingDownReturnsToExactOnlyBelowHysteresis() {
        var core = slowSeekCore()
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
        var core = slowSeekCore()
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
        var core = slowSeekCore()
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
        var core = slowSeekCore()
        core.start()
        let result = drag(&core, from: 100, speed: 24, frames: 10)
        XCTAssertNil(core.frame(at: result.time + 0.1, seekInFlight: true))
        XCTAssertEqual(core.frame(at: result.time + 0.11, seekInFlight: false)?.exact, true)
    }

    func testAfterSettleNextMoveStartsInExactMode() {
        var core = slowSeekCore()
        core.start()
        let fast = drag(&core, from: 100, speed: 24, frames: 10)
        _ = core.frame(at: fast.time + 0.1, seekInFlight: false)
        // 停顿后重新慢慢拖：速度窗口已过期，从精确模式开始。
        let slow = drag(&core, from: fast.position, speed: 2, frames: 20, startTime: fast.time + 0.2)
        XCTAssertTrue(slow.commands.allSatisfy(\.exact))
    }

    // MARK: - 松手

    func testFinishAfterKeyFrameSeekLandsExactly() {
        var core = slowSeekCore()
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

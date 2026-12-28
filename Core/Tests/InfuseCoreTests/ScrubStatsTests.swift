import XCTest
@testable import InfuseCore

/// 滑动成绩单（1.4：打开「显示滑动数据」后给用户看的数字）。
final class ScrubStatsTests: XCTestCase {
    private let frame = 1.0 / 120

    /// 手指以每秒 `speed` 秒视频的速度匀速拖 `seconds` 秒，画面每隔 `lag` 次刷新换一张。
    private func drag(speed: Double, seconds: Double, every lag: Int) -> ScrubStats {
        var stats = ScrubStats(began: 100, position: 50, frameDuration: 1.0 / 24, readyFrames: 10)
        for n in 0...Int(seconds / frame) {
            let now = 100 + Double(n) * frame
            let position = 50 + speed * Double(n) * frame
            stats.fingerMoved(to: position, at: now)
            if n % lag == 0 {
                stats.changed(to: position, at: now, prepared: true)
            }
        }
        stats.end(at: 100 + seconds)
        return stats
    }

    func testSmoothDrag() {
        let stats = drag(speed: 24, seconds: 1, every: 1)
        XCTAssertEqual(stats.picturesPerSecond ?? 0, 120, accuracy: 2)
        XCTAssertEqual(stats.longestFreeze, 0, accuracy: 0.001)
        XCTAssertEqual(stats.changes, stats.preparedChanges)
    }

    func testChoppyDrag() {
        // 每 12 次刷新（0.1 秒）才换一张
        let stats = drag(speed: 24, seconds: 1, every: 12)
        XCTAssertEqual(stats.picturesPerSecond ?? 0, 10, accuracy: 1.1)
        XCTAssertEqual(stats.longestFreeze, 0.1, accuracy: 0.012)
    }

    /// 画面一直没换、直到松手：这也是卡，要算进去（1.3.7 以前只在换画面时才算）。
    func testFreezeUntilTheFingerLiftsCounts() {
        var stats = ScrubStats(began: 100, position: 50, frameDuration: 1.0 / 24, readyFrames: 0)
        for n in 0...60 {
            stats.fingerMoved(to: 50 + Double(n) * 0.2, at: 100 + Double(n) * frame)
        }
        stats.end(at: 100.5)
        XCTAssertEqual(stats.longestFreeze, 0.5, accuracy: 0.02)
        XCTAssertEqual(stats.changes, 0)
        XCTAssertEqual(stats.picturesPerSecond, 0)
    }

    /// 手指停着不动、或者只挪了不到一帧：画面本来就不用换，不算卡。
    func testRestingFingerIsNotAFreeze() {
        var stats = ScrubStats(began: 100, position: 50, frameDuration: 1.0 / 24, readyFrames: 0)
        stats.fingerMoved(to: 51, at: 100)
        stats.changed(to: 51, at: 100.008, prepared: true)
        stats.fingerMoved(to: 51.02, at: 100.05)
        // 按着不动 3 秒
        stats.end(at: 103)
        XCTAssertEqual(stats.longestFreeze, 0.008, accuracy: 0.001)
        XCTAssertLessThan(stats.movingTime, 0.1)
        XCTAssertNil(stats.picturesPerSecond, "动得太短，算不出来")
        XCTAssertEqual(
            stats.report(behind: 0, ahead: 0, landing: nil, megabytes: 0, packing: nil, opening: nil, isPlain: false).first,
            "滑得太短，算不出每秒换几张"
        )
    }

    /// 播放器跳完时手指已经走远了：画面换了，但还是旧的，从这时起接着算卡。
    func testChangeThatIsAlreadyLateKeepsTheClockRunning() {
        var stats = ScrubStats(began: 100, position: 50, frameDuration: 1.0 / 24, readyFrames: 0)
        stats.fingerMoved(to: 52, at: 100)
        stats.fingerMoved(to: 56, at: 100.1)
        stats.changed(to: 52, at: 100.2, prepared: false)
        stats.changed(to: 56, at: 100.5, prepared: false)
        stats.end(at: 100.6)
        XCTAssertEqual(stats.longestFreeze, 0.3, accuracy: 0.001)
    }

    func testReportLines() {
        let stats = drag(speed: 24, seconds: 1, every: 1)
        XCTAssertEqual(
            stats.report(behind: 60, ahead: 42.4, landing: 35.2, megabytes: 152, packing: 0.0031, opening: 0.0042, isPlain: false),
            ["每秒换 \(Int(stats.picturesPerSecond!.rounded())) 张", "最长卡 0 毫秒", "松手后 35 毫秒停好", "备好前 60 秒、后 42 秒", "占 152 MB", "压一张 3.1 毫秒、解一张 4.2 毫秒"]
        )
        XCTAssertEqual(
            ScrubStats().report(behind: 3, ahead: 0, landing: nil, megabytes: 0, packing: nil, opening: nil, isPlain: false),
            ["备好前 3 秒、后 0 秒", "占 0 MB"], "还没滑过、还没试压"
        )
        XCTAssertEqual(
            ScrubStats().report(behind: 3, ahead: 0, landing: nil, megabytes: 40, packing: 0.06, opening: 0.0001, isPlain: true, fallsBehind: true).suffix(3),
            ["播放时备不过来，先停着", "占 40 MB，没压缩", "解一张 0.1 毫秒"], "压缩太慢、边播边备跟不上的机器"
        )
    }

    func testSummaryForTests() {
        XCTAssertEqual(ScrubStats().summary(now: 5), "-")
        var stats = drag(speed: 24, seconds: 0.5, every: 6)
        stats.seekDone(seconds: 0.1, exact: true, backward: true)
        stats.seekDone(seconds: 0.3, exact: true, backward: true)
        stats.seekDone(seconds: 0.005, exact: false, backward: false)
        stats.observeJobs(1)
        let text = stats.summary(now: 0)
        XCTAssertTrue(text.hasPrefix("t500 c"), text)
        XCTAssertTrue(text.contains(" f0 b2:200:300 k1:5:5 j1 m10 r"), text)
    }
}

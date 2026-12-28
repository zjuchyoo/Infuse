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
            stats.report(ScrubStats.Surroundings()).first,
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

    /// 1.5：整部片子那套隔一截才有一张。屏幕上是离手指最近的一张时，不算没跟上；该换下一张了还没换，才算。
    func testCoarsePictureIsNotAFreezeUntilTheNextOneIsDue() {
        var stats = ScrubStats(began: 100, position: 50, frameDuration: 1.0 / 24, readyFrames: 0)
        stats.secondsPerPoint = 1.5
        stats.fingerMoved(to: 200, at: 100)
        stats.changed(to: 199.8, at: 100.01, prepared: true, gap: 2)
        stats.fingerMoved(to: 200.7, at: 100.05)
        stats.fingerMoved(to: 200.8, at: 100.5)
        XCTAssertEqual(stats.longestFreeze, 0.01, accuracy: 0.001)
        stats.fingerMoved(to: 202, at: 100.6)
        stats.changed(to: 201.8, at: 100.64, prepared: true, gap: 2)
        stats.end(at: 101)
        XCTAssertEqual(stats.longestFreeze, 0.04, accuracy: 0.001)
    }

    /// 隔得远的画面顶替一下，不能算跟上：左右滑时差一点点都看得出来，拖进度条时差不到一个点才算跟上。
    func testFarPictureIsAFreezeEvenWhenItIsTheNearestOne() {
        func freeze(secondsPerPoint: Double) -> Double {
            var stats = ScrubStats(began: 100, position: 50, frameDuration: 1.0 / 24, readyFrames: 0)
            stats.secondsPerPoint = secondsPerPoint
            stats.fingerMoved(to: 104, at: 100)
            stats.changed(to: 100, at: 100.01, prepared: true, gap: 10)
            stats.changed(to: 104, at: 100.31, prepared: false)
            stats.end(at: 101)
            return stats.longestFreeze
        }
        XCTAssertEqual(freeze(secondsPerPoint: 0.14), 0.3, accuracy: 0.001, "左右滑")
        XCTAssertEqual(freeze(secondsPerPoint: 1.5), 0.3, accuracy: 0.001, "10 分钟的片子，差了两个多点")
        XCTAssertEqual(freeze(secondsPerPoint: 18), 0.01, accuracy: 0.001, "两小时的片子，4 秒还不到一个点")
    }

    /// 屏幕上先换好了前面的一张，手指这才走到，然后停在那里等播放器换原画：不是卡（1.4 把等的时间也算进去了）。
    func testFingerArrivingAtTheShownPictureEndsTheWait() {
        var stats = ScrubStats(began: 100, position: 50, frameDuration: 1.0 / 24, readyFrames: 0)
        stats.fingerMoved(to: 51, at: 100)
        stats.changed(to: 51.2, at: 100.02, prepared: true)
        stats.fingerMoved(to: 51.2, at: 100.03)
        stats.changed(to: 51.2, at: 100.3, prepared: false)
        stats.end(at: 101)
        XCTAssertEqual(stats.longestFreeze, 0.02, accuracy: 0.001)

        // 手指往前挪了一点，最近的还是屏幕上这一张：也不算
        var nearest = ScrubStats(began: 100, position: 50, frameDuration: 1.0 / 24, readyFrames: 0)
        nearest.fingerMoved(to: 51, at: 100)
        nearest.changed(to: 51, at: 100.01, prepared: true)
        nearest.fingerMoved(to: 51.15, at: 100.02)
        nearest.isNearest(gap: 0.33, at: 100.03)
        nearest.end(at: 100.5)
        XCTAssertEqual(nearest.longestFreeze, 0.01, accuracy: 0.001)
    }

    /// 最长的那一次为什么卡：没备好（等播放器），还是备好了换得慢。
    func testSaysWhyItFroze() {
        var stats = ScrubStats(began: 100, position: 50, frameDuration: 1.0 / 24, readyFrames: 0)
        stats.fingerMoved(to: 52, at: 100)
        stats.changed(to: 52, at: 100.06, prepared: true)
        XCTAssertEqual(stats.report(ScrubStats.Surroundings())[1], "最长卡 60 毫秒（换得慢）")
        stats.fingerMoved(to: 54, at: 100.1)
        stats.askedPlayer()
        stats.changed(to: 54, at: 100.3, prepared: false)
        XCTAssertEqual(stats.report(ScrubStats.Surroundings())[1], "最长卡 200 毫秒（没备好）")
        stats.fingerMoved(to: 56, at: 100.4)
        stats.changed(to: 56, at: 100.5, prepared: true)
        stats.end(at: 100.6)
        XCTAssertTrue(stats.longestFreezeIsUnprepared, "后面又短短地卡了一次，最长的还是那一次")
        XCTAssertTrue(stats.summary(now: 0).hasSuffix("z200p"), stats.summary(now: 0))
    }

    func testReportLines() {
        let stats = drag(speed: 24, seconds: 1, every: 1)
        var now = ScrubStats.Surroundings()
        now.behind = 60
        now.ahead = 42.4
        now.overview = (count: 640, spacing: 0.94)
        now.landing = 35.2
        now.megabytes = 152
        now.decoding = 0.0024
        now.packing = 0.0031
        now.opening = 0.0042
        now.playing = (rate: 23.98, nominal: 23.976)
        XCTAssertEqual(stats.report(now), [
            "每秒换 \(Int(stats.picturesPerSecond!.rounded())) 张", "最长卡 0 毫秒", "松手后 35 毫秒停好", "备好前 60 秒、后 42 秒",
            "整部片子 640 张，隔 0.9 秒", "占 152 MB", "一张要备 2.4、压 3.1、解 4.2 毫秒", "播放每秒 24 张，片子 24 张",
        ])

        var early = ScrubStats.Surroundings()
        early.behind = 3
        XCTAssertEqual(ScrubStats().report(early), ["备好前 3 秒、后 0 秒", "占 0 MB"], "还没滑过、还没试压")

        early.megabytes = 40
        early.packing = 0.06
        early.opening = 0.0001
        early.isPlain = true
        early.fallsBehind = true
        XCTAssertEqual(ScrubStats().report(early).suffix(3), ["播放时备不过来，先停着", "占 40 MB，没压缩", "一张要解 0.1 毫秒"],
                       "压缩太慢、边播边备跟不上的机器")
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

    /// 播放器连着几次都跳到同一个关键帧：画面没变，不算换了几张，卡着的也还卡着（1.4 都算上了，关键帧稀的片子数字偏好看）。
    func testLandingOnTheSamePictureIsNotAChange() {
        var stats = ScrubStats(began: 100, position: 50, frameDuration: 1.0 / 30, readyFrames: 0)
        for n in 1...30 {
            let now = 100 + Double(n) / 60
            stats.fingerMoved(to: 50 + Double(n) * 0.2, at: now)
            if n % 3 == 0 { stats.changed(to: 50, at: now, prepared: false, gap: 10) }
        }
        XCTAssertEqual(stats.changes, 0)
        stats.changed(to: 60, at: 100.6, prepared: false, gap: 10)
        stats.changed(to: 60, at: 100.62, prepared: false, gap: 10)
        XCTAssertEqual(stats.changes, 1)
        XCTAssertGreaterThan(stats.longestFreeze, 0.5)
    }
}

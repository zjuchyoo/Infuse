import XCTest
@testable import InfuseCore

/// 照着播放界面的样子「看」一个视频，存进真的观看记录。
private struct Viewer {
    enum Act {
        /// 从第几秒放到第几秒
        case play(Double, Double)
        /// 手指来回拖了几秒
        case drag(Double)
        /// 停着不动几秒
        case wait(Double)
        /// 放到了片尾（播放器报告的）
        case end
    }

    let duration: Double
    var history: WatchHistory
    private var clock = 1_000.0

    init(duration: Double, history: WatchHistory = WatchHistory()) {
        self.duration = duration
        self.history = history
    }

    var record: PlaybackRecord? { history.records["v"] }
    var tally: WatchTally { history.tally(for: "v") }

    /// 打开一次。`saveEvery`：每放几秒存一次（nil 是只在关掉时存）；`killed`：没等关掉就被系统杀了，不再存最后一次。
    mutating func open(_ acts: [Act], saveEvery: Double? = 5, killed: Bool = false) {
        var session = WatchSession(tally: tally, duration: duration)
        var position = record?.position ?? 0
        var lastSave = clock
        let step = 0.5
        for act in acts {
            switch act {
            case let .play(start, end):
                position = start
                session.tick(position: position, time: clock, rate: 1)
                while position < end - 1e-9 {
                    let part = min(step, end - position)
                    position += part
                    clock += part
                    session.tick(position: position, time: clock, rate: 1)
                    if let saveEvery, clock - lastSave >= saveEvery {
                        save(&session, position)
                        lastSave = clock
                    }
                }
                session.tick(position: position, time: clock, rate: 0)
            case let .drag(seconds):
                session.dragBegan(position: position, time: clock)
                for n in 1...max(Int(seconds * 10), 1) {
                    clock += 0.1
                    session.dragged(to: Double(n % 2) + 1, time: clock)
                }
            case let .wait(seconds):
                clock += seconds
                session.tick(position: position, time: clock, rate: 0)
            case .end:
                position = duration
                session.playedToEnd()
                save(&session, position)
            }
        }
        if !killed { save(&session, position) }
        clock += 86_400
    }

    private mutating func save(_ session: inout WatchSession, _ position: Double) {
        _ = history.save(id: "v", position: position, duration: duration, watch: &session, now: Date(timeIntervalSince1970: clock))
    }
}

final class WatchCountTests: XCTestCase {
    private typealias Act = Viewer.Act
    private let minute = 60.0
    private let hour = 3_600.0

    private func count(_ duration: Double, _ opens: [[Act]], saveEvery: Double? = 5) -> Int {
        var viewer = Viewer(duration: duration)
        for acts in opens { viewer.open(acts, saveEvery: saveEvery) }
        return viewer.tally.count
    }

    private func check(_ cases: [(String, Double, [[Act]], Int)], file: StaticString = #filePath, line: UInt = #line) {
        for (title, duration, opens, expected) in cases {
            XCTAssertEqual(count(duration, opens), expected, title, file: file, line: line)
            XCTAssertEqual(count(duration, opens, saveEvery: nil), expected, title + "（只在关掉时存）", file: file, line: line)
        }
    }

    // MARK: - 用户审过的表，和更多看法

    /// 方案里给用户看过的那张表。
    func testTheTableTheUserApproved() {
        let film = 2 * hour, half = 30 * minute
        check([
            ("误点：两小时的片子，3 秒就关", film, [[.play(0, 3)]], 0),
            ("半小时的片子挑了三段，共 3 分钟", half, [[.play(0, 20), .drag(3), .play(600, 690), .drag(2), .play(1_200, 1_270)]], 1),
            ("过几天打开，专挑那几段重看", half, [
                [.play(0, 20), .play(600, 690), .play(1_200, 1_270)],
                [.drag(3), .play(600, 690), .play(1_200, 1_270)],
            ], 2),
            ("没怎么放，手指来回滑着翻了 70 秒", half, [[.play(0, 5), .drag(70), .play(900, 905)]], 1),
            ("一部电影分三晚看完", film, [[.play(0, 2_400)], [.play(2_400, 4_800)], [.play(4_800, film)]], 1),
            ("看完了，下个月又重看（分两晚）", film, [[.play(0, film)], [.play(0, hour)], [.play(hour, film)]], 2),
            ("15 秒的短片连放 3 遍", 15, [[.play(0, 15), .end, .play(0, 15), .end, .play(0, 15), .end]], 3),
        ])
    }

    func testOtherWaysOfWatching() {
        let film = 2 * hour, half = 30 * minute
        let sixDays: [[Act]] = (0..<6).map { [.play(Double($0) * 600, Double($0 + 1) * 600)] }
        check([
            ("点开看看不是这个：放 8 秒、拖 6 秒、放 10 秒", 1_200, [[.play(0, 8), .drag(6), .play(300, 310)]], 0),
            ("只倒回去重看最后停的那一小段", half, [[.play(0, 20), .play(1_140, 1_260)], [.drag(2), .play(1_200, 1_290)]], 2),
            ("一部电影一口气看完", film, [[.play(0, film)]], 1),
            ("分三晚看完，第二晚先倒回 2 分钟接剧情", film, [[.play(0, 2_400)], [.play(2_280, 4_800)], [.play(4_800, film)]], 1),
            ("先试看 70 秒，第二天从头正经看完", film, [[.play(0, 70)], [.play(0, film)]], 1),
            ("15 秒的短片点开 2 秒就关", 15, [[.play(0, 2)]], 0),
            ("第二次打开，只看上次没看到的后半段", half, [[.play(0, 600)], [.play(600, 1_500)]], 1),
            ("每天听一遍 4 分钟的歌，连着 7 天", 240, Array(repeating: [.play(0, 240), .end], count: 7), 7),
            ("每天只重看结尾前那 1 分钟，连着 7 天", half,
             [[.play(0, 60), .play(1_500, 1_560)]] + Array(repeating: [.play(1_500, 1_560)], count: 6), 7),
            ("每次从头看到 1:30 附近", 600, Array(repeating: [.play(0, 90)], count: 4), 4),
            ("打开放着没管，暂停了 10 分钟", half, [[.wait(600)]], 0),
            ("一小时的片子，每天往后看 10 分钟，6 天看完", hour, sixDays, 1),
            ("看完后又每天 10 分钟重看一遍", hour, sixDays + sixDays, 2),
            ("同一次打开里，把 1 分钟的高潮循环看 5 遍", half, [[.play(0, 20)] + Array(repeating: .play(600, 660), count: 5)], 1),
            ("两段轮着看，一次只看一段，共 6 次", half,
             [[.play(0, 20), .play(600, 690), .play(1_200, 1_270)]]
                 + Array(repeating: [[.play(600, 690)], [.play(1_200, 1_270)]], count: 3).flatMap { $0 }, 7),
            ("看完过的，每次随便挑一段看，共 5 次", half,
             [[.play(0, half), .end]] + [300.0, 900, 120, 1_500, 700].map { [.play($0, $0 + 80)] }, 6),
            ("看了三分之一没看完，隔很久从头看到完", film, [[.play(0, 2_400)], [.play(0, film)]], 2),
            ("睡着了多放 30 分钟，第二晚倒回去接着看", film, [[.play(0, 4_200)], [.play(2_400, film)]], 1),
            ("看完后光用手指翻了 70 秒，下次再挑一段看", half, [[.play(0, half)], [.play(0, 3), .drag(70)], [.play(900, 990)]], 3),
            ("重看分两晚，头一晚跳过片头 3 分钟", film, [[.play(0, film)], [.play(180, hour)], [.play(hour, film)]], 2),
            ("24 分钟的番，跳过片头分两次重看", 1_440, [[.play(0, 1_440)], [.play(90, 720)], [.play(720, 1_440)]], 2),
            ("看完后每次从头看到一半就停，共 3 次", 1_200, [[.play(0, 1_200)]] + Array(repeating: [.play(0, 600)], count: 3), 4),
            ("先瞄了结尾几秒没算上，再分三晚看完", film,
             [[.drag(4), .play(film - 6, film), .end], [.play(0, 2_400)], [.play(2_400, 4_800)], [.play(4_800, film)]], 1),
            ("看到一半停了，第二次先重看前面再看完", hour, [[.play(0, 1_800)], [.play(0, hour)]], 2),
            ("每晚都倒回 1 分钟接着看，4 晚看完", hour,
             [[.play(0, 900)], [.play(840, 1_800)], [.play(1_740, 2_700)], [.play(2_640, hour)]], 1),
        ])
    }

    /// 已知会多记 1 次的三种，方案里跟用户说过（所以详细信息里有加减号）。
    /// 哪天规则改聪明了，这里会失败：那时把数字改成 1 就好。
    func testKnownOvercounts() {
        let film = 2 * hour
        check([
            ("第二晚倒回 5 分钟，只看了 8 分钟就睡了", film, [[.play(0, 2_400)], [.play(2_100, 2_580)]], 2),
            ("看着睡着自己放完；第二晚从记得的地方接着看", film, [[.play(0, film)], [.drag(5), .play(hour, film)]], 2),
            ("先翻到快结尾看了 70 秒，第二天从头看完", film, [[.drag(10), .play(6_600, 6_670)], [.play(0, film)]], 2),
        ])
    }

    // MARK: - 误点

    func testAccidentalOpenChangesNothing() {
        var viewer = Viewer(duration: 2 * hour)
        viewer.open([.play(0, 9)])
        XCTAssertEqual(viewer.history, WatchHistory(), "不到 10 秒：什么都不记")

        viewer.open([.play(0, 40 * minute)])
        let before = viewer.history
        viewer.open([.play(40 * minute, 40 * minute + 8)])
        XCTAssertEqual(viewer.history, before, "看过的片子误点一下：次数、进度、上次播放都不动")

        // 十秒到一分钟之间：记住看到哪、什么时候放的，但不算看过
        var other = Viewer(duration: 2 * hour)
        other.open([.play(0, 30)])
        XCTAssertEqual(other.tally.count, 0)
        XCTAssertEqual(other.record?.position ?? 0, 30, accuracy: 0.01)
        XCTAssertNotNil(other.record?.lastPlayed)
    }

    /// 停着没动又存了一遍（切到后台、关掉）：不能把「上次播放」改成现在。
    func testSavingAgainWithoutWatchingChangesNothing() {
        var history = WatchHistory()
        var session = WatchSession(tally: WatchTally(), duration: 600)
        for n in 0...20 { session.tick(position: Double(n), time: Double(n), rate: 1) }
        let first = Date(timeIntervalSince1970: 100), later = Date(timeIntervalSince1970: 9_999)
        XCTAssertTrue(history.save(id: "v", position: 20, duration: 600, watch: &session, now: first))
        XCTAssertFalse(history.save(id: "v", position: 20, duration: 600, watch: &session, now: later))
        XCTAssertEqual(history.records["v"]?.lastPlayed, first)
    }

    /// 停在最后几秒的视频：再打开几秒就放完，也要回到「从头播」，不能每次都从那儿接着放。
    func testFinishingFromTheLastSecondsStillResets() {
        var viewer = Viewer(duration: 30)
        viewer.open([.play(0, 25)])
        XCTAssertEqual(viewer.record?.position ?? 0, 25, accuracy: 0.01)
        XCTAssertEqual(viewer.tally.count, 1)
        viewer.open([.play(25, 30), .end])
        XCTAssertNotNil(viewer.record)
        XCTAssertNil(viewer.record?.position, "放完了：下次从头播")
        XCTAssertEqual(viewer.tally.count, 1, "只是把最后 5 秒看完，不多记")
    }

    func testNeededSeconds() {
        let rule = WatchRule.standard
        XCTAssertEqual(rule.needed(duration: 7_200), 60)
        XCTAssertEqual(rule.needed(duration: 120), 60)
        XCTAssertEqual(rule.needed(duration: 15), 7.5)
        XCTAssertEqual(rule.needed(duration: 0), 60)
        XCTAssertEqual(rule.needed(duration: .nan), 60)
        XCTAssertEqual(rule.ignoredBelow(duration: 7_200), 10)
        // 很短的视频，看满一半就不能当误点
        XCTAssertEqual(rule.ignoredBelow(duration: 6), 3)
        XCTAssertEqual(count(3, [[.play(0, 3), .end]]), 1)
    }

    // MARK: - 什么算「画面在动」

    private func watched(_ body: (inout WatchSession) -> Void) -> Double {
        var session = WatchSession(tally: WatchTally(), duration: 7_200, rule: WatchRule(full: 60, ignored: 0))
        body(&session)
        var tally = WatchTally()
        session.apply(to: &tally)
        return tally.seconds
    }

    func testJumpsAreNotWatching() {
        let seconds = watched { session in
            var time = 0.0
            // 放 3 秒、双击快进 10 秒、放 3 秒、倒回 20 秒、放 3 秒
            for start in [100.0, 113, 96] {
                for n in 0...90 {
                    session.tick(position: start + Double(n) / 30, time: time, rate: 1)
                    time += 1.0 / 30
                }
            }
        }
        XCTAssertEqual(seconds, 9, accuracy: 0.2)
    }

    func testPausedJumpIsNotWatching() {
        // 小窗上先暂停、再快进 15 秒、隔很久再播：中间那段不算
        let seconds = watched { session in
            session.tick(position: 10, time: 0, rate: 1)
            session.tick(position: 11, time: 1, rate: 1)
            session.tick(position: 11, time: 1.1, rate: 0)
            session.tick(position: 26, time: 30, rate: 0)
            session.tick(position: 26, time: 60, rate: 1)
            session.tick(position: 27, time: 61, rate: 1)
        }
        XCTAssertEqual(seconds, 2, accuracy: 0.001)
    }

    func testDoubleSpeedCountsWhatWasSeen() {
        let seconds = watched { session in
            for n in 0...60 {
                session.tick(position: Double(n) / 15, time: Double(n) / 30, rate: 2)
            }
        }
        XCTAssertEqual(seconds, 4, accuracy: 0.001)
    }

    /// 手机忙的时候，时间更新会隔得久一点：照样算
    func testSparseUpdatesStillCount() {
        let seconds = watched { session in
            for n in 0...10 { session.tick(position: Double(n) * 3, time: Double(n) * 3, rate: 1) }
        }
        XCTAssertEqual(seconds, 30, accuracy: 0.001)
    }

    func testFingerHeldStillIsNotWatching() {
        let moving = watched { session in
            session.dragBegan(position: 100, time: 0)
            for n in 1...120 { session.dragged(to: 100 + Double(n), time: Double(n) / 60) }
        }
        XCTAssertEqual(moving, 2, accuracy: 0.001)

        let held = watched { session in
            session.dragBegan(position: 100, time: 0)
            session.dragged(to: 101, time: 0.1)
            session.dragged(to: 102, time: 40) // 按着不动 40 秒，再动一下
        }
        XCTAssertEqual(held, 0.6, accuracy: 0.001)

        let atTheEnd = watched { session in
            session.dragBegan(position: 7_190, time: 0)
            for n in 1...600 { session.dragged(to: min(7_190 + Double(n), 7_200), time: Double(n) / 10) }
        }
        XCTAssertEqual(atTheEnd, 1, accuracy: 0.001, "拖到头了还在拖：画面没动，不算")
    }

    func testDraggingDoesNotMixWithPlaying() {
        // 拖完松手，从新位置接着放：跳过去的那段不算
        let seconds = watched { session in
            session.tick(position: 10, time: 0, rate: 1)
            session.tick(position: 11, time: 1, rate: 1)
            session.dragBegan(position: 11, time: 1)
            session.dragged(to: 12, time: 1.2)
            session.tick(position: 12.1, time: 1.3, rate: 1)
            session.tick(position: 13.1, time: 2.3, rate: 1)
        }
        XCTAssertEqual(seconds, 2.2, accuracy: 0.001)
    }

    // MARK: - 存

    /// 半路被系统关掉：存下来的次数和正常关掉一样。
    func testKilledHalfwayKeepsTheCount() {
        var viewer = Viewer(duration: 2 * hour)
        viewer.open([.play(0, 70)], killed: true)
        XCTAssertEqual(viewer.tally.count, 1)
        viewer.open([.play(70, 30 * minute)], killed: true)
        XCTAssertEqual(viewer.tally.count, 1)
        XCTAssertEqual(viewer.tally.mark, 30 * minute, accuracy: 6)
        XCTAssertEqual(viewer.tally.seconds, 30 * minute, accuracy: 12)
    }

    func testTotalSecondsAddUpOnce() {
        var viewer = Viewer(duration: hour)
        viewer.open([.play(0, 600)])
        viewer.open([.play(600, 605)]) // 误点，不算
        viewer.open([.play(600, 900), .drag(20), .play(300, 400)])
        XCTAssertEqual(viewer.tally.seconds, 1_020, accuracy: 0.5)

        var clip = Viewer(duration: 15)
        clip.open([.play(0, 15), .end, .play(0, 15), .end, .play(0, 15), .end])
        XCTAssertEqual(clip.tally.seconds, 45, accuracy: 0.5)
    }

    /// 连放时第三遍只看了 2 秒：前两遍的次数和秒数一个不少，第三遍当没看。
    func testLastRoundCutShort() {
        var clip = Viewer(duration: 15)
        clip.open([.play(0, 15), .end, .play(0, 15), .end, .play(0, 2)])
        XCTAssertEqual(clip.tally.count, 2)
        XCTAssertEqual(clip.tally.seconds, 30, accuracy: 0.5)
        XCTAssertNil(clip.record?.position)
    }

    /// 拖到片尾（不是真放到那儿）再从头放，也是新的一轮；放完再拖回开头也一样。
    func testStartingOverByHand() {
        XCTAssertEqual(count(600, [[.play(0, 600), .end, .drag(1), .play(4, 200)]]), 2)
        XCTAssertEqual(count(600, [[.play(0, 600), .end, .drag(1), .play(400, 500)]]), 1, "只倒回去看一段，不算又看一遍")
    }

    /// 小窗播放时在详细信息里改了次数：接着存的时候不能盖掉。
    func testManualChangeWhilePlayingIsKept() {
        var session = WatchSession(tally: WatchTally(), duration: 600)
        var tally = WatchTally()
        func play(_ range: ClosedRange<Int>) {
            for n in range { session.tick(position: Double(n), time: Double(n), rate: 1) }
        }
        play(0...70)
        session.apply(to: &tally)
        XCTAssertEqual(tally.count, 1)
        tally.setCount(8, duration: 600)
        play(71...120)
        session.apply(to: &tally)
        session.apply(to: &tally)
        XCTAssertEqual(tally.count, 8)
        XCTAssertEqual(tally.seconds, 120, accuracy: 0.001)
        tally.setCount(0, duration: 600)
        play(121...130)
        session.apply(to: &tally)
        XCTAssertEqual(tally.count, 0)
    }

    // MARK: - 自己加减

    func testSettingTheCountByHand() {
        // 早就看熟了、Nyx 没记过的：自己改成 5 次，下次再看要变 6 次
        var viewer = Viewer(duration: 600)
        XCTAssertTrue(viewer.history.setCount(5, id: "v", duration: 600))
        XCTAssertFalse(viewer.history.setCount(5, id: "v", duration: 600))
        XCTAssertNil(viewer.record, "只是改了次数，不算放过")
        viewer.open([.play(0, 100)])
        XCTAssertEqual(viewer.tally.count, 6)

        // 减到 0 变回「未看」：重新看的时候，分两晚也只算一次；进度不受影响
        XCTAssertTrue(viewer.history.setCount(0, id: "v", duration: 600))
        XCTAssertEqual(viewer.record?.position ?? 0, 100, accuracy: 0.01)
        viewer.open([.play(0, 300)])
        viewer.open([.play(300, 600)])
        XCTAssertEqual(viewer.tally.count, 1)

        var tally = WatchTally(count: 3, mark: 100, seconds: 50)
        tally.setCount(-4, duration: 600)
        XCTAssertEqual(tally.count, 0)
        tally.setCount(1_000_000, duration: 600)
        XCTAssertEqual(tally.count, WatchTally.maxCount)
        // 正看到一半（第一次看），手动加 1：剩下的接着看，不能再多记
        var halfway = WatchTally(count: 1, mark: 300, seconds: 300)
        halfway.setCount(2, duration: 600)
        XCTAssertEqual(halfway.mark, 300)
    }

    // MARK: - 存档：1.5 的接得上，退回 1.5 再升回来次数也还在

    private let when = Date(timeIntervalSinceReferenceDate: 800_000_000.25)

    func testCountsStartFromRecordsMadeBefore16() {
        let history = WatchHistory(records: [
            "看完的": PlaybackRecord(position: nil, duration: 600, lastPlayed: when),
            "看到一半的": PlaybackRecord(position: 300, duration: 600, lastPlayed: when),
            "停在 40 秒的": PlaybackRecord(position: 40, duration: 600, lastPlayed: when),
            "20 秒的短片看到 12 秒": PlaybackRecord(position: 12, duration: 20, lastPlayed: when),
        ])
        XCTAssertEqual(history.tally(for: "看完的"), WatchTally(count: 1, mark: 600))
        XCTAssertEqual(history.tally(for: "看到一半的"), WatchTally(count: 1, mark: 300))
        XCTAssertEqual(history.tally(for: "停在 40 秒的"), WatchTally(), "停在开头不到 1 分钟的当误点")
        XCTAssertEqual(history.records["停在 40 秒的"]?.position, 40, "进度还留着")
        XCTAssertEqual(history.tally(for: "20 秒的短片看到 12 秒").count, 1)
        XCTAssertEqual(history.tally(for: "没看过的").count, 0)
    }

    /// 1.5 里看到一半的，升到 1.6 接着看完不重复记；看完的再看一遍变 2 次。
    func testWatchingOnAfterUpgrading() {
        var halfway = Viewer(duration: 600, history: WatchHistory(records: ["v": PlaybackRecord(position: 300, duration: 600, lastPlayed: when)]))
        halfway.open([.play(300, 600), .end])
        XCTAssertEqual(halfway.tally.count, 1)
        var finished = Viewer(duration: 600, history: WatchHistory(records: ["v": PlaybackRecord(position: nil, duration: 600, lastPlayed: when)]))
        finished.open([.play(0, 600), .end])
        XCTAssertEqual(finished.tally.count, 2)
    }

    /// 1.5 写的文件一个字没变也要读得进来；1.6 写的，1.5 也要读得进去（格式一模一样）。
    func testPlaybackFileFormatNeverChanges() throws {
        let from15 = #"{"file:a.mp4":{"position":300.5,"duration":600,"lastPlayed":800000000.25},"photo:b":{"duration":90,"lastPlayed":700000000}}"#
        let records = try JSONDecoder().decode([String: PlaybackRecord].self, from: Data(from15.utf8))
        XCTAssertEqual(records, [
            "file:a.mp4": PlaybackRecord(position: 300.5, duration: 600, lastPlayed: when),
            "photo:b": PlaybackRecord(position: nil, duration: 90, lastPlayed: Date(timeIntervalSinceReferenceDate: 700_000_000)),
        ])
        let written = try JSONSerialization.jsonObject(with: JSONEncoder().encode(records)) as? NSDictionary
        XCTAssertEqual(written, try JSONSerialization.jsonObject(with: Data(from15.utf8)) as? NSDictionary)
    }

    /// 退回 1.5 用了几天再升回 1.6：1.5 只改进度文件，次数原样还在；这几天新看的从 1 次算起。
    func testGoingBackTo15AndUpAgainKeepsCounts() throws {
        var history = WatchHistory(records: ["a": PlaybackRecord(position: 300, duration: 600, lastPlayed: when)])
        XCTAssertTrue(history.setCount(12, id: "a", duration: 600))
        XCTAssertTrue(history.setCount(3, id: "只加过次数的", duration: 600))
        let counts = try JSONEncoder().encode(history.tallies)

        let writtenBy15 = [
            "a": PlaybackRecord(position: 500, duration: 600, lastPlayed: when.addingTimeInterval(86_400)),
            "在 1.5 里新看的": PlaybackRecord(position: nil, duration: 60, lastPlayed: when),
        ]
        let back = WatchHistory(records: writtenBy15, tallies: try JSONDecoder().decode([String: WatchTally].self, from: counts))
        XCTAssertEqual(back.tally(for: "a").count, 12)
        XCTAssertEqual(back.records["a"]?.position, 500)
        XCTAssertEqual(back.tally(for: "只加过次数的").count, 3)
        XCTAssertEqual(back.tally(for: "在 1.5 里新看的").count, 1)
    }

    func testForgetAndCopy() {
        var history = WatchHistory(records: ["旧": PlaybackRecord(position: 300, duration: 600, lastPlayed: when)])
        _ = history.setCount(7, id: "旧", duration: 600)
        XCTAssertTrue(history.copy(from: "旧", to: "新"))
        XCTAssertEqual(history.tally(for: "新").count, 7)
        XCTAssertEqual(history.records["新"]?.position, 300)
        XCTAssertTrue(history.contains("旧"), "旧的留着")
        // 已经有自己记录的，不能被盖掉
        _ = history.setCount(1, id: "别的", duration: 600)
        XCTAssertFalse(history.copy(from: "旧", to: "别的"))
        XCTAssertEqual(history.tally(for: "别的").count, 1)
        XCTAssertFalse(history.copy(from: "没有的", to: "再别的"))

        XCTAssertTrue(history.forget(["旧", "没有的"]))
        XCTAssertFalse(history.contains("旧"))
        XCTAssertFalse(history.forget(["旧"]))
    }

    func testSpokenDuration() {
        XCTAssertEqual(TimeFormat.spoken(0), "0 秒")
        XCTAssertEqual(TimeFormat.spoken(.nan), "0 秒")
        XCTAssertEqual(TimeFormat.spoken(35.9), "35 秒")
        XCTAssertEqual(TimeFormat.spoken(41 * 60 + 20), "41 分钟")
        XCTAssertEqual(TimeFormat.spoken(3_600), "1 小时")
        XCTAssertEqual(TimeFormat.spoken(4_321), "1 小时 12 分钟")
    }
}

final class MovedVideosTests: XCTestCase {
    private func entry(_ id: String, _ size: Int64, _ duration: Double) -> MovedVideos.Entry {
        MovedVideos.Entry(id: id, identity: VideoIdentity(size: size, duration: duration))
    }

    func testRenamedAndMovedFiles() {
        let lost = [entry("file:旧名.mp4", 1_000, 60), entry("file:电影/甲.mp4", 2_000, 120)]
        let fresh = [entry("file:新名.mp4", 1_000, 60.04), entry("file:看过的/甲.mp4", 2_000, 120), entry("file:新来的.mp4", 3_000, 90)]
        XCTAssertEqual(MovedVideos.pair(lost: lost, fresh: fresh), [
            "file:新名.mp4": "file:旧名.mp4",
            "file:看过的/甲.mp4": "file:电影/甲.mp4",
        ])
    }

    func testSameSizeButDifferentLengthIsAnotherVideo() {
        XCTAssertEqual(MovedVideos.pair(lost: [entry("file:a.mp4", 1_000, 60)], fresh: [entry("file:b.mp4", 1_000, 75)]), [:])
        // 大小读不出来的不认
        XCTAssertEqual(MovedVideos.pair(lost: [entry("photo:a", 0, 60)], fresh: [entry("photo:b", 0, 60)]), [:])
        XCTAssertEqual(MovedVideos.pair(lost: [entry("file:a.mp4", 9, 0)], fresh: [entry("file:b.mp4", 9, 0)]), [:])
    }

    /// 同一个视频存了两份，整个文件夹改了名：各认各的，不串。
    func testCopiesAreTellApartByFileName() {
        let lost = [entry("folder:X/一份.mp4", 500, 30), entry("folder:X/两份.mp4", 500, 30)]
        let fresh = [entry("folder:Y/两份.mp4", 500, 30), entry("folder:Y/一份.mp4", 500, 30)]
        XCTAssertEqual(MovedVideos.pair(lost: lost, fresh: fresh), [
            "folder:Y/一份.mp4": "folder:X/一份.mp4",
            "folder:Y/两份.mp4": "folder:X/两份.mp4",
        ])
    }

    func testOneRecordGoesToOnlyOneVideo() {
        let result = MovedVideos.pair(
            lost: [entry("file:a.mp4", 500, 30)],
            fresh: [entry("file:b.mp4", 500, 30), entry("file:c.mp4", 500, 30)]
        )
        XCTAssertEqual(result, ["file:b.mp4": "file:a.mp4"])
    }

    func testThousandsOfFilesAreFast() {
        let lost = (0..<5_000).map { entry("folder:X/\($0).mp4", Int64(1_000 + $0), Double($0 + 1)) }
        let fresh = (0..<5_000).reversed().map { entry("folder:Y/\($0).mp4", Int64(1_000 + $0), Double($0 + 1)) }
        let began = Date()
        let result = MovedVideos.pair(lost: lost, fresh: fresh)
        XCTAssertEqual(result.count, 5_000)
        XCTAssertEqual(result["folder:Y/77.mp4"], "folder:X/77.mp4")
        XCTAssertLessThan(Date().timeIntervalSince(began), 2)
    }
}

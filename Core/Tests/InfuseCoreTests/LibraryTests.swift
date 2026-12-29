import XCTest
@testable import InfuseCore

final class LibraryTests: XCTestCase {
    private func day(_ n: Double) -> Date { Date(timeIntervalSince1970: n * 86_400) }

    private lazy var sample: [LibraryEntry] = [
        LibraryEntry(id: "a", title: "第2集", duration: 1_500, size: 800, added: day(3), lastPlayed: day(10)),
        LibraryEntry(id: "b", title: "第10集", duration: 2_400, size: 300, added: day(5), lastPlayed: nil),
        LibraryEntry(id: "c", title: "Apple", duration: 3, size: 5, added: day(9), lastPlayed: day(12)),
        LibraryEntry(id: "d", title: "banana", duration: 0, size: 1_000, added: day(1), lastPlayed: nil),
    ]

    private func ids(_ entries: [LibraryEntry]) -> [String] { entries.map(\.id) }

    func testNewestAndOldest() {
        XCTAssertEqual(ids(LibraryArrange.sort(sample, by: .newest)), ["c", "b", "a", "d"])
        XCTAssertEqual(ids(LibraryArrange.sort(sample, by: .oldest)), ["d", "a", "b", "c"])
    }

    func testNameSortsNumbersLikeFinder() {
        let names = LibraryArrange.sort(sample, by: .name).map(\.title)
        // 「第2集」排在「第10集」前面（按数字大小，不按字符）；英文不分大小写
        XCTAssertLessThan(names.firstIndex(of: "第2集")!, names.firstIndex(of: "第10集")!)
        XCTAssertLessThan(names.firstIndex(of: "Apple")!, names.firstIndex(of: "banana")!)
    }

    func testLongestAndLargest() {
        XCTAssertEqual(ids(LibraryArrange.sort(sample, by: .longest)), ["b", "a", "c", "d"])
        XCTAssertEqual(ids(LibraryArrange.sort(sample, by: .largest)), ["d", "a", "b", "c"])
    }

    func testRecentlyPlayedPutsUnplayedLastByNewest() {
        XCTAssertEqual(ids(LibraryArrange.sort(sample, by: .recentlyPlayed)), ["c", "a", "b", "d"])
    }

    func testTiesAreStable() {
        let same = [
            LibraryEntry(id: "y", title: "x", duration: 10, size: 1, added: day(1), lastPlayed: nil),
            LibraryEntry(id: "x", title: "x", duration: 10, size: 1, added: day(1), lastPlayed: nil),
        ]
        for order in LibrarySortOrder.allCases where order != .random {
            XCTAssertEqual(ids(LibraryArrange.sort(same, by: order)), ["x", "y"], "\(order)")
        }
    }

    // MARK: - 1.6：每种都能反过来，加了看过次数和随机

    func testReversedOrders() {
        XCTAssertEqual(ids(LibraryArrange.sort(sample, by: .name)), ids(LibraryArrange.sort(sample, by: .nameReversed)).reversed())
        // 时长读不出来的（d），正着反着都在最后
        XCTAssertEqual(ids(LibraryArrange.sort(sample, by: .shortest)), ["c", "a", "b", "d"])
        XCTAssertEqual(ids(LibraryArrange.sort(sample, by: .smallest)), ["c", "b", "a", "d"])
        var unknownSize = sample
        unknownSize[2].size = 0
        XCTAssertEqual(ids(LibraryArrange.sort(unknownSize, by: .smallest)), ["b", "a", "d", "c"])
        XCTAssertEqual(ids(LibraryArrange.sort(unknownSize, by: .largest)), ["d", "a", "b", "c"])
        // 「最久没看」：没播过的不算最久，还是排最后
        XCTAssertEqual(ids(LibraryArrange.sort(sample, by: .leastRecentlyPlayed)), ["a", "c", "b", "d"])
    }

    func testWatchCountOrder() {
        func entry(_ id: String, _ count: Int, added: Double, played: Double?) -> LibraryEntry {
            LibraryEntry(id: id, title: id, duration: 60, size: 1, added: day(added), lastPlayed: played.map(day), watchCount: count)
        }
        let videos = [
            entry("两次·很久前", 2, added: 1, played: 10),
            entry("没看·旧", 0, added: 2, played: nil),
            entry("五次", 5, added: 3, played: 11),
            entry("两次·刚看", 2, added: 4, played: 20),
            entry("没看·新", 0, added: 9, played: nil),
            // 放了十几秒没算上的：也是「未看」，按添加时间，不按播放时间
            entry("没看·放过一下", 0, added: 5, played: 30),
            // 自己加的次数、没在 Nyx 里放过
            entry("两次·自己加的", 2, added: 8, played: nil),
        ]
        XCTAssertEqual(ids(LibraryArrange.sort(videos, by: .mostWatched)), [
            "五次", "两次·刚看", "两次·很久前", "两次·自己加的", "没看·新", "没看·放过一下", "没看·旧",
        ])
        XCTAssertEqual(ids(LibraryArrange.sort(videos, by: .leastWatched)), [
            "没看·新", "没看·放过一下", "没看·旧", "两次·很久前", "两次·刚看", "两次·自己加的", "五次",
        ])
    }

    func testShuffleIsStableUntilReshuffled() {
        let videos = (1...60).map {
            LibraryEntry(id: "file:第\($0)集.mp4", title: "第\($0)集", duration: 60, size: 1, added: day(Double($0)), lastPlayed: nil)
        }
        let first = ids(LibraryArrange.sort(videos, by: .random, shuffleSeed: 7))
        XCTAssertEqual(Set(first).count, 60)
        XCTAssertEqual(ids(LibraryArrange.sort(videos.reversed(), by: .random, shuffleSeed: 7)), first, "刷新以后顺序不变")
        XCTAssertNotEqual(ids(LibraryArrange.sort(videos, by: .random, shuffleSeed: 8)), first, "再洗一次就变了")
        // 删掉一个，别的顺序不动
        let fewer = videos.filter { $0.id != first[10] }
        XCTAssertEqual(ids(LibraryArrange.sort(fewer, by: .random, shuffleSeed: 7)), first.filter { $0 != first[10] })
        // 真的打散了：本来挨着的两集，洗完平均隔得很远（完全随机是 20 左右）
        for seed in 1...20 {
            let order = ids(LibraryArrange.sort(videos, by: .random, shuffleSeed: seed))
            let place = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
            let gaps = (1..<60).map { abs(place["file:第\($0)集.mp4"]! - place["file:第\($0 + 1)集.mp4"]!) }
            let average = Double(gaps.reduce(0, +)) / Double(gaps.count)
            XCTAssertTrue((13...27).contains(average), "第 \(seed) 种洗法没打散：平均隔 \(average)")
        }
    }

    func testTappingTheMenu() {
        XCTAssertEqual(LibrarySortKey.allCases.count, 7)
        // 每种排法都在菜单里，而且只在一行里
        XCTAssertEqual(LibrarySortKey.allCases.flatMap(\.orders).map(\.rawValue).sorted(), LibrarySortOrder.allCases.map(\.rawValue).sorted())
        for key in LibrarySortKey.allCases {
            for order in key.orders { XCTAssertEqual(order.key, key) }
        }
        // 点别的换过去，点已经选中的反过来，再点回来
        XCTAssertEqual(LibrarySortOrder.newest.choosing(.watchCount), .mostWatched)
        XCTAssertEqual(LibrarySortOrder.mostWatched.choosing(.watchCount), .leastWatched)
        XCTAssertEqual(LibrarySortOrder.leastWatched.choosing(.watchCount), .mostWatched)
        XCTAssertEqual(LibrarySortOrder.oldest.choosing(.duration), .longest)
        XCTAssertEqual(LibrarySortOrder.random.choosing(.random), .random)
        XCTAssertEqual(Set(LibrarySortOrder.allCases.map(\.title)).count, LibrarySortOrder.allCases.count)
    }

    func testShortVideoRule() {
        // 默认就开着，不到 10 分钟的不显示
        let rule = ShortVideoRule()
        XCTAssertTrue(rule.isOn)
        XCTAssertEqual(rule.minutes, 10)
        XCTAssertTrue(rule.hides(duration: 2.9))
        XCTAssertTrue(rule.hides(duration: 599.9))
        XCTAssertFalse(rule.hides(duration: 600))
        XCTAssertFalse(rule.hides(duration: 7200))
        // 卡片上写着 10:00 的一定显示，9:59 的一定不显示
        XCTAssertEqual(TimeFormat.clock(600), "10:00")
        XCTAssertEqual(TimeFormat.clock(599.9), "9:59")
        // 时长读不出来的不藏
        XCTAssertFalse(rule.hides(duration: 0))
        XCTAssertFalse(rule.hides(duration: .nan))
        XCTAssertFalse(rule.hides(duration: .infinity))

        // 自己改分钟数
        var mine = ShortVideoRule(minutes: 3)
        XCTAssertTrue(mine.hides(duration: 179))
        XCTAssertFalse(mine.hides(duration: 180))
        mine.setMinutes(0)
        XCTAssertEqual(mine.minutes, 1)
        mine.setMinutes(100_000)
        XCTAssertEqual(mine.minutes, 999)

        // 关掉：都显示，分钟数留着
        mine.setMinutes(15)
        mine.isOn = false
        XCTAssertFalse(mine.hides(duration: 1))
        XCTAssertEqual(mine.minutes, 15)
    }

    func testTypingMinutes() {
        XCTAssertEqual(ShortVideoRule.minutes(typed: "15"), 15)
        XCTAssertEqual(ShortVideoRule.minutes(typed: "05"), 5)
        XCTAssertEqual(ShortVideoRule.minutes(typed: "１２"), 12)
        // 还没打完：先不改
        XCTAssertNil(ShortVideoRule.minutes(typed: ""))
        XCTAssertNil(ShortVideoRule.minutes(typed: "0"))
        // 输入框里只留数字，最多三位
        XCTAssertEqual(ShortVideoRule.digits(typed: "20 分钟"), "20")
        XCTAssertEqual(ShortVideoRule.digits(typed: "-3.5"), "35")
        XCTAssertEqual(ShortVideoRule.digits(typed: "12345"), "123")
        XCTAssertEqual(ShortVideoRule.digits(typed: "十"), "")
        XCTAssertEqual(ShortVideoRule.digits(typed: ""), "")
    }

    func testArrangeDropsHiddenAndShort() {
        let clips = [("短", 599.0), ("正好", 600), ("长", 5400), ("不知道", 0), ("不再显示", 5400)].map { name, duration in
            LibraryEntry(id: name, title: name, duration: duration, size: 1, added: Date(timeIntervalSince1970: 1))
        }
        func shown(_ rule: ShortVideoRule) -> Set<String> {
            Set(ids(LibraryArrange.arrange(clips, order: .newest, shortVideos: rule, hidden: ["不再显示"])))
        }
        XCTAssertEqual(shown(ShortVideoRule()), ["正好", "长", "不知道"])
        XCTAssertEqual(shown(ShortVideoRule(minutes: 11)), ["长", "不知道"])
        XCTAssertEqual(shown(ShortVideoRule(isOn: false)), ["短", "正好", "长", "不知道"])
    }

    func testToggleAll() {
        XCTAssertEqual(LibraryArrange.toggleAll(selected: ["a"], visible: ["a", "b"]), ["a", "b"])
        XCTAssertEqual(LibraryArrange.toggleAll(selected: ["a", "b"], visible: ["a", "b"]), [])
        XCTAssertEqual(LibraryArrange.toggleAll(selected: [], visible: []), [])
    }

    func testSettingsValuesStayStable() {
        // 存在设置里的值，改了会让用户的选择丢掉
        // 1.2 起就有的六种一个字都不能变；后面是 1.6 加的
        let saved = ["newest", "oldest", "name", "longest", "largest", "recentlyPlayed",
                     "nameReversed", "shortest", "smallest", "leastRecentlyPlayed", "mostWatched", "leastWatched", "random"]
        XCTAssertEqual(Set(LibrarySortOrder.allCases.map(\.rawValue)), Set(saved))
    }

    func testImportNaming() {
        XCTAssertEqual(ImportNaming.uniqueName(for: "a.mp4", existing: []), "a.mp4")
        XCTAssertEqual(ImportNaming.uniqueName(for: "a.mp4", existing: ["a.mp4"]), "a 2.mp4")
        XCTAssertEqual(ImportNaming.uniqueName(for: "a.mp4", existing: ["a.mp4", "a 2.mp4"]), "a 3.mp4")
        XCTAssertEqual(ImportNaming.uniqueName(for: "clip", existing: ["clip"]), "clip 2")
    }

    func testThumbnailKey() {
        let a = ThumbnailKey.fileName(id: "file:a.mp4", size: 100, duration: 60)
        XCTAssertEqual(a, ThumbnailKey.fileName(id: "file:a.mp4", size: 100, duration: 60))
        XCTAssertNotEqual(a, ThumbnailKey.fileName(id: "file:a.mp4", size: 101, duration: 60))
        XCTAssertNotEqual(a, ThumbnailKey.fileName(id: "file:b.mp4", size: 100, duration: 60))
        XCTAssertTrue(a.hasSuffix(".jpg"))
    }

    /// 自己选的封面：和自动挑的文件名不一样，不跟着算法版本变
    func testChoiceKey() {
        let pick = ThumbnailKey.choiceFileName(id: "file:a.mp4", size: 100, duration: 60)
        XCTAssertEqual(pick, ThumbnailKey.choiceFileName(id: "file:a.mp4", size: 100, duration: 60))
        XCTAssertNotEqual(pick, ThumbnailKey.fileName(id: "file:a.mp4", size: 100, duration: 60))
        XCTAssertNotEqual(pick, ThumbnailKey.choiceFileName(id: "file:b.mp4", size: 100, duration: 60))
        XCTAssertTrue(pick.hasPrefix("pick-"))
        XCTAssertTrue(pick.hasSuffix(".jpg"))
        XCTAssertFalse(pick.contains(ThumbnailKey.version))
    }
}

final class ThumbnailPickerTests: XCTestCase {
    private let w = 64, h = 36

    /// 用一个函数画一张 RGBA 小图
    private func image(_ pixel: (Int, Int) -> (UInt8, UInt8, UInt8)) -> [UInt8] {
        var bytes = [UInt8]()
        bytes.reserveCapacity(w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let (r, g, b) = pixel(x, y)
                bytes += [r, g, b, 255]
            }
        }
        return bytes
    }

    private func score(_ bytes: [UInt8]) -> Double {
        ThumbnailPicker.score(ThumbnailPicker.metrics(rgba: bytes, width: w, height: h))
    }

    /// 「有内容」的画面：彩色色块 + 细节
    private var scene: [UInt8] {
        image { x, y in
            let block = ((x / 8) + (y / 6)) % 3
            let detail = UInt8((x * 7 + y * 13) % 40)
            switch block {
            case 0: return (180 + detail / 2, 60 + detail, 40)
            case 1: return (40, 140 + detail, 90 + detail)
            default: return (90 + detail, 90, 200)
            }
        }
    }

    func testCandidateTimesAvoidIntroAndCredits() {
        let times = ThumbnailPicker.candidateTimes(duration: 6_000)
        XCTAssertEqual(times.count, 8)
        XCTAssertEqual(times.first!, 480, accuracy: 0.001) // 8%
        XCTAssertEqual(times.last!, 4_320, accuracy: 0.001) // 72%
        XCTAssertEqual(times, times.sorted())
        let short = ThumbnailPicker.candidateTimes(duration: 4)
        XCTAssertEqual(short.first!, 0.6, accuracy: 0.001)
        XCTAssertEqual(short.last!, 3.4, accuracy: 0.001)
        XCTAssertEqual(ThumbnailPicker.candidateTimes(duration: 0), [1])
        XCTAssertEqual(ThumbnailPicker.candidateTimes(duration: 100, count: 1), [40])
    }

    func testChoiceTimesSpreadWideAndStayInside() {
        let times = ThumbnailPicker.choiceTimes(duration: 1_200)
        XCTAssertEqual(times.count, 12)
        XCTAssertEqual(times, times.sorted())
        XCTAssertGreaterThan(times.first!, 1_200 * 0.03)
        XCTAssertLessThan(times.last!, 1_200 * 0.95)
        // 每格正中间：第一张在 3% + 半格
        XCTAssertEqual(times.first!, 1_200 * (0.03 + 0.92 / 24), accuracy: 0.001)
        XCTAssertEqual(ThumbnailPicker.choiceTimes(duration: 0), [0])
        // 很短的视频也不超出结尾
        for seconds in ThumbnailPicker.choiceTimes(duration: 0.5, batch: 3) {
            XCTAssertLessThanOrEqual(seconds, 0.5)
            XCTAssertGreaterThanOrEqual(seconds, 0)
        }
    }

    func testAnotherBatchGivesNewTimesAndCyclesBack() {
        let batches = (0..<4).map { ThumbnailPicker.choiceTimes(duration: 600, batch: $0) }
        let all = batches.flatMap { $0 }
        // 4 批 48 个时间点各不相同
        XCTAssertEqual(Set(all.map { Int(($0 * 100).rounded()) }).count, 48)
        XCTAssertEqual(ThumbnailPicker.choiceTimes(duration: 600, batch: 4), batches[0])
        XCTAssertEqual(ThumbnailPicker.choiceTimes(duration: 600, batch: -1), batches[3])
    }

    func testSameFrame() {
        XCTAssertTrue(ThumbnailPicker.isSameFrame(10, 10.02))
        XCTAssertFalse(ThumbnailPicker.isSameFrame(10, 10.1))
    }

    func testBlackAndWhiteFramesLose() {
        let black = image { _, _ in (3, 3, 3) }
        let white = image { _, _ in (252, 252, 252) }
        let flatGrey = image { _, _ in (120, 120, 120) }
        XCTAssertLessThan(score(black), 0)
        XCTAssertLessThan(score(white), 0)
        XCTAssertLessThan(score(flatGrey), 0)
        XCTAssertGreaterThan(score(scene), 50)
    }

    func testFadeFrameLosesToNormalFrame() {
        // 淡入淡出：同样的画面整体压暗到 1/8
        let fade = scene.enumerated().map { $0.offset % 4 == 3 ? $0.element : $0.element / 8 }
        XCTAssertLessThan(score(fade), score(scene))
    }

    func testBlurryFrameLosesToSharpFrame() {
        // 平滑渐变（糊）vs 同样亮度范围的棋盘格（清楚）
        let blurry = image { x, _ in let v = UInt8(60 + x * 2); return (v, v / 2 + 40, 160 - v / 2) }
        let sharp = image { x, y in
            let on = (x / 2 + y / 2) % 2 == 0
            return on ? (186, 133, 67) : (60, 70, 130)
        }
        XCTAssertLessThan(score(blurry), score(sharp))
    }

    func testLetterboxIsToleratedButMostlyBlackIsNot() {
        // 上下 12% 黑边：正常电影画面，基本不扣分
        let letterbox = image { x, y in
            if y < 4 || y >= self.h - 4 { return (0, 0, 0) }
            let s = self.scene
            let i = (y * self.w + x) * 4
            return (s[i], s[i + 1], s[i + 2])
        }
        XCTAssertGreaterThan(score(letterbox), score(scene) - 8)
        // 只有中间一小块有东西（片头黑场里的小字）
        let mostlyBlack = image { x, y in
            (x > 28 && x < 36 && y > 15 && y < 21) ? (240, 240, 240) : (2, 2, 2)
        }
        XCTAssertLessThan(score(mostlyBlack), 0)
    }

    func testMetricsOnUniformImage() {
        let m = ThumbnailPicker.metrics(rgba: image { _, _ in (100, 100, 100) }, width: w, height: h)
        XCTAssertEqual(m.brightness, 100, accuracy: 0.01)
        XCTAssertEqual(m.contrast, 0, accuracy: 0.01)
        XCTAssertEqual(m.sharpness, 0, accuracy: 0.01)
        XCTAssertEqual(m.colorfulness, 0, accuracy: 0.01)
        XCTAssertEqual(m.darkFraction, 0)
    }

    func testBadInputDoesNotCrash() {
        let m = ThumbnailPicker.metrics(rgba: [1, 2, 3], width: 10, height: 10)
        XCTAssertLessThan(ThumbnailPicker.score(m), 0)
        XCTAssertNil(ThumbnailPicker.bestIndex([]))
    }

    func testBestIndexPrefersEarlierOnTie() {
        XCTAssertEqual(ThumbnailPicker.bestIndex([-100, 5, 7, 7, 2]), 2)
    }
}

/// 1.3.5：附近挑最清楚的一帧（推荐候选、拖动选帧松手后都用）。
final class SharpestNearbyTests: XCTestCase {
    /// 灰度小图：竖条纹，`blur` 越大边缘越糊（相邻几列取平均）
    private func stripes(width: Int = 96, height: Int = 54, blur: Int) -> [UInt8] {
        let raw: [Double] = (0..<width).map { ($0 / 6) % 2 == 0 ? 40 : 210 }
        var row = [Double](repeating: 0, count: width)
        for x in 0..<width {
            var sum = 0.0, n = 0.0
            for dx in -blur...blur where x + dx >= 0 && x + dx < width {
                sum += raw[x + dx]; n += 1
            }
            row[x] = sum / n
        }
        var gray = [UInt8]()
        for _ in 0..<height { gray += row.map { UInt8($0) } }
        return gray
    }

    func testNearbyTimesCoverWindowAndStayInside() {
        let times = ThumbnailPicker.nearbyTimes(center: 30, radius: 0.5, count: 5, duration: 100)
        XCTAssertEqual(times.count, 5)
        XCTAssertEqual(times.first!, 29.5, accuracy: 0.0001)
        XCTAssertEqual(times[2], 30, accuracy: 0.0001)
        XCTAssertEqual(times.last!, 30.5, accuracy: 0.0001)
        // 开头：不会小于 0，重复的点去掉
        let start = ThumbnailPicker.nearbyTimes(center: 0.1, radius: 0.5, count: 5, duration: 100)
        XCTAssertEqual(start.first!, 0)
        XCTAssertEqual(start, start.sorted())
        XCTAssertEqual(Set(start).count, start.count)
        // 结尾：不超过片尾前 0.05 秒
        let end = ThumbnailPicker.nearbyTimes(center: 99.9, radius: 0.5, count: 9, duration: 100)
        XCTAssertLessThanOrEqual(end.last!, 99.95 + 0.0001)
        XCTAssertEqual(ThumbnailPicker.nearbyTimes(center: 5, radius: 0, count: 5, duration: 10), [5])
        XCTAssertEqual(ThumbnailPicker.nearbyTimes(center: 5, radius: 0.5, count: 5, duration: 0), [0])
    }

    func testChoiceRadiusIsHalfSecondAtMostAndShrinksForShortVideos() {
        XCTAssertEqual(ThumbnailPicker.choiceRadius(duration: 3_600), 0.5)
        // 12 秒的视频：候选间隔 0.92 秒，往前后最多找 0.23 秒
        XCTAssertEqual(ThumbnailPicker.choiceRadius(duration: 12), 0.23, accuracy: 0.0001)
        XCTAssertEqual(ThumbnailPicker.choiceRadius(duration: 0), 0)
    }

    func testSharpnessDropsWithBlur() {
        let sharp = ThumbnailPicker.sharpness(gray: stripes(blur: 0), width: 96, height: 54)
        let soft = ThumbnailPicker.sharpness(gray: stripes(blur: 1), width: 96, height: 54)
        let blurry = ThumbnailPicker.sharpness(gray: stripes(blur: 3), width: 96, height: 54)
        XCTAssertGreaterThan(sharp, soft)
        XCTAssertGreaterThan(soft, blurry)
        XCTAssertGreaterThan(sharp, blurry * 4)
        let flat = [UInt8](repeating: 128, count: 96 * 54)
        XCTAssertEqual(ThumbnailPicker.sharpness(gray: flat, width: 96, height: 54), 0)
        XCTAssertEqual(ThumbnailPicker.sharpness(gray: [], width: 0, height: 0), 0)
    }

    func testSharpestIndexPrefersUsableSharpFrames() {
        // 最清楚的那帧是黑屏（不能用）→ 挑能用里最清楚的
        XCTAssertEqual(ThumbnailPicker.sharpestIndex(sharpness: [10, 50, 30, 90, 20], usable: [true, true, true, false, true]), 1)
        // 都不能用：也挑最清楚的
        XCTAssertEqual(ThumbnailPicker.sharpestIndex(sharpness: [10, 50, 30], usable: [false, false, false]), 1)
        // 差不多清楚：取离中间近的
        XCTAssertEqual(ThumbnailPicker.sharpestIndex(sharpness: [100, 10, 99, 10, 10], usable: [true, true, true, true, true]), 2)
        // 明显更清楚：哪怕离中间远也要
        XCTAssertEqual(ThumbnailPicker.sharpestIndex(sharpness: [100, 10, 60, 10, 10], usable: [true, true, true, true, true]), 0)
        XCTAssertNil(ThumbnailPicker.sharpestIndex(sharpness: [], usable: []))
    }

    func testUsableMatchesScoreVeto() {
        let black = ThumbnailPicker.Metrics(brightness: 5, contrast: 2, sharpness: 1, colorfulness: 0, darkFraction: 1, brightFraction: 0)
        let normal = ThumbnailPicker.Metrics(brightness: 110, contrast: 50, sharpness: 12, colorfulness: 40, darkFraction: 0.1, brightFraction: 0)
        XCTAssertFalse(ThumbnailPicker.isUsable(black))
        XCTAssertTrue(ThumbnailPicker.isUsable(normal))
    }
}

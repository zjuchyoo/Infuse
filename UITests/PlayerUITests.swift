import XCTest
import UIKit

/// 界面自动测试：在云端 Mac 的 iPhone 模拟器上真的去点、去滑，检查播放界面的手势和横竖屏。
///
/// 运行前，云端流程（.github/workflows/ui-tests.yml）会往模拟器相册里放两段测试视频
/// （tools/make-test-videos.swift 生成）：横屏 640×360（2 分 55 秒）、竖屏 360×640（2 分 50 秒）。
///
/// Debug 编译的播放界面里有一个看不见的「探针」（player.probe），写着播放位置、横竖屏、控制栏状态，
/// 测试读它来判断结果。正式安装包（Release 编译）里没有这个探针。
///
/// 除了专门测「边播边滑」的那个，测试打开视频后都先不播（启动参数 -uiTestingStartPaused）：
/// 模拟器很慢，读一次界面要好几秒，播放中控制栏 4 秒就自动隐藏，测试来不及点按钮。暂停时控制栏一直显示。
final class PlayerUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    // MARK: - 左右滑快进

    /// 1.0 的反馈：控制栏隐藏时，左右滑没有反应。
    @MainActor
    func testSwipeSeeksWhileControlsHidden() throws {
        let ui = AppDriver(test: self)
        ui.openVideo(AppDriver.portraitVideo)
        ui.setControls(visible: false)
        let start = ui.position()
        ui.swipe(fromX: 0.2, toX: 0.8)
        print("快滑之后的探针：\(ui.probe())")
        let end = ui.waitForPosition("控制栏隐藏时往右滑，应该快进约 35 秒（起点 \(start) 秒）") { $0 >= start + 25 }
        XCTAssertLessThan(end, start + 45, "快进得太多了")
        ui.swipe(fromX: 0.8, toX: 0.3)
        ui.waitForPosition("往左滑应该快退") { $0 <= end - 20 }
        XCTAssertEqual(ui.probe()["controls"], "hidden", "左右滑不应该把控制栏叫出来")
    }

    /// 真手指在手机上滑得比自动测试慢、每次移动的距离很小。慢慢滑也必须被认成左右滑。
    @MainActor
    func testSlowSwipeStillSeeks() throws {
        let ui = AppDriver(test: self)
        ui.openVideo(AppDriver.portraitVideo)
        // 1.1.2：打开视频后在后台量关键帧间隔（探针 gop=秒数；读不了是 none）。
        // 测试视频最多每 2 秒一个关键帧（编码器在换颜色时可能多插几个）。
        let measured = ui.waitForProbe("应该量出测试视频的关键帧间隔", timeout: 20) { Double($0["gop"] ?? "") != nil }
        let gop = Double(measured["gop"] ?? "") ?? -1
        XCTAssertTrue((0.05...2.6).contains(gop), "关键帧间隔量得不对：\(gop) 秒")
        ui.setControls(visible: false)
        let start = ui.position()
        ui.swipe(fromX: 0.25, toX: 0.6, velocity: 60)
        print("慢滑之后的探针：\(ui.probe())")
        ui.waitForPosition("慢慢往右滑，应该快进约 20 秒（起点 \(start) 秒）") { $0 >= start + 14 }
    }

    @MainActor
    func testSwipeSeeksWhileControlsVisible() throws {
        let ui = AppDriver(test: self)
        ui.openVideo(AppDriver.portraitVideo)
        ui.setControls(visible: true)
        let start = ui.position()
        ui.swipe(fromX: 0.2, toX: 0.8)
        ui.waitForPosition("控制栏显示时往右滑，应该快进约 35 秒（起点 \(start) 秒）") { $0 >= start + 25 }
    }

    /// 最常见的用法：边播边滑，控制栏已经自动隐藏。
    @MainActor
    func testSwipeWhilePlayingAfterControlsAutoHide() throws {
        let ui = AppDriver(test: self, startPaused: false)
        ui.openVideo(AppDriver.portraitVideo)
        ui.waitForProbe("播放 4 秒后控制栏应该自动隐藏", timeout: 12) { $0["controls"] == "hidden" }
        let start = ui.position()
        ui.swipe(fromX: 0.2, toX: 0.8)
        ui.waitForPosition("边播边往右滑，应该快进约 35 秒（起点 \(start) 秒）") { $0 >= start + 25 }
        ui.waitForProbe("松手后应该接着播放") { $0["playing"] == "1" }
    }

    // MARK: - 提前备好的画面（1.4：前后各 60 秒）

    /// 暂停时在后台把当前位置前后都备好；往回滑、往前滑都直接换备好的画面（播放器不跳），松手后精确落到手指下。
    /// 启动参数（只在 Debug 编译生效）：
    /// - -uiTestingKeepScrubOverlay：松手后备好的画面留在屏幕上、藏起播放器画面，截图看它的颜色对不对（测试视频每秒换一种底色）；
    /// - -uiTestingSmallPictures：模拟器没有编码芯片，压缩太慢会自动改存没压缩的。要测压缩的画面，就用很小的图；
    /// - -uiTestingPlainPictures：直接存没压缩的。
    @MainActor
    func testSwipesBothWaysShowPreparedPictures() throws {
        try checkSwipesBothWays(arguments: ["-uiTestingSmallPictures"], reach: 20, isPlain: false)
    }

    /// 压缩太慢的机器会改存没压缩的小图：备得短一点，但照样前后都能用。
    @MainActor
    func testSwipesBothWaysShowPlainPictures() throws {
        try checkSwipesBothWays(arguments: ["-uiTestingPlainPictures"], reach: 12, isPlain: true)
    }

    @MainActor
    private func checkSwipesBothWays(arguments: [String], reach: Double, isPlain: Bool) throws {
        let ui = AppDriver(test: self, extraArguments: ["-uiTestingKeepScrubOverlay"] + arguments)
        ui.openVideo(AppDriver.portraitVideo)
        ui.setControls(visible: false)
        let start = ui.position()
        ui.swipe(fromX: 0.2, toX: 0.8)
        ui.waitForPosition("先往右滑快进约 35 秒（起点 \(start) 秒）") { $0 >= start + 25 }
        let ready = ui.waitForPrepared(behind: reach, ahead: reach)
        print("备好以后的探针：\(ready)")
        XCTAssertEqual((ready["mem"] ?? "").hasSuffix("plain"), isPlain, "存的画面\(isPlain ? "应该没压缩" : "应该是压缩的")（探针：\(ready)）")
        for (name, from, to) in [("往回", 0.7, 0.5), ("往前", 0.4, 0.6)] as [(String, CGFloat, CGFloat)] {
            let before = ui.probe()
            let origin = Double(before["pos"] ?? "") ?? -1
            let hitsBefore = Int(before["hits"] ?? "") ?? 0
            ui.swipe(fromX: from, toX: to)
            // 正好滑屏幕的五分之一；认出是左右滑之前的那一小段不算，机器慢的时候能有 30 点（量到过 7.96 秒），所以下限放宽一点
            let moved = ui.waitForPosition("\(name)滑应该走约 12 秒（起点 \(origin) 秒）") { abs($0 - origin) >= 6 && abs($0 - origin) <= 16 }
            XCTAssertEqual(moved > origin, to > from, "\(name)滑的方向不对：\(origin) → \(moved)")
            Thread.sleep(forTimeInterval: 0.8) // 等时间提示淡出
            let after = ui.probe()
            print("\(name)滑之后的探针：\(after)")
            // 换几次画面取决于模拟器这次报了几个手指移动：2026-12-12 云端同一份代码先是 5、后来一直是 3，所以门槛是 3
            let hits = (Int(after["hits"] ?? "") ?? 0) - hitsBefore
            XCTAssertGreaterThanOrEqual(hits, 3, "\(name)滑应该换备好的画面（探针：\(after)）")
            guard let shown = Double(after["overlay"] ?? "") else {
                XCTFail("\(name)滑没有显示过备好的画面（探针：\(after)）")
                return
            }
            // 松手时换上的就是手指下那一张，和播放器停下来的同一帧
            XCTAssertEqual(shown, moved, accuracy: 0.2, "\(name)滑最后盖上的画面应该就在手指下")
            ui.checkScreenColor("\(name)滑后的备好的画面", at: shown, brightness: 100)
        }
    }

    /// 边播边备：播放不受影响，前后慢慢备起来；滑动时照样能用。
    /// 云端模拟器没有解码、编码芯片，太慢的机器播放中备不过来：那时 App 应该自己停下、不跟播放抢（探针 gaveUp）。
    ///
    /// 走平常的路（自动决定压不压）：播放时压一张要大半秒到一秒多，
    /// App 应该自己发现、改存没压缩的（2026-12-22 强制压缩时，75 秒只备出 97 张）。
    @MainActor
    func testPreparesWhilePlaying() throws {
        let ui = AppDriver(test: self, startPaused: false)
        ui.openVideo(AppDriver.portraitVideo)
        ui.waitForProbe("播放 4 秒后控制栏应该自动隐藏", timeout: 12) { $0["controls"] == "hidden" }
        let first = ui.probe()
        let begin = Date()
        func best(_ probe: [String: String]) -> Double { Double(probe["best"] ?? "") ?? 0 }
        func gaveUp(_ probe: [String: String]) -> Int { Int(probe["gaveUp"] ?? "") ?? 0 }
        // 改存没压缩的以后会马上再试：第一次停下可能是压缩太慢，所以停过两次才算这台机器备不过来
        let last = ui.waitForProbe("播放中应该往前备好 10 秒，或者发现备不过来、自己停下", timeout: 75) {
            best($0) >= 10 || gaveUp($0) >= 2
        }
        let played = (Double(last["pos"] ?? "") ?? 0) - (Double(first["pos"] ?? "") ?? 0)
        print("边播边备的探针：过了 \(String(format: "%.1f", Date().timeIntervalSince(begin))) 秒、播了 \(String(format: "%.1f", played)) 秒，\(last)")
        XCTAssertEqual(last["playing"], "1", "备画面时应该一直在播")
        guard best(last) >= 10 else {
            print("边播边备：这台机器太慢、备不过来，App 自己停下了 \(gaveUp(last)) 次")
            let before = ui.position()
            ui.waitForPosition("停下不备以后应该照常往前播", timeout: 20) { $0 >= before + 3 }
            return
        }
        let hitsBefore = Int(last["hits"] ?? "") ?? 0
        ui.swipe(fromX: 0.4, toX: 0.5, velocity: 150)
        ui.waitForProbe("松手后应该接着播放") { $0["playing"] == "1" }
        let after = ui.probe()
        print("边播边滑之后的探针：\(after)")
        XCTAssertGreaterThan(Int(after["hits"] ?? "") ?? 0, hitsBefore, "播放中往前滑也应该换备好的画面（探针：\(after)）")
    }

    /// 亮度超过 100% 时：播放器的画面调亮了，拖动时换上的小图也要一样亮（1.3.7 以前这时候提前备好的画面会整个关掉）。
    @MainActor
    func testPreparedPicturesFollowBoostedBrightness() throws {
        let ui = AppDriver(test: self, extraArguments: ["-uiTestingKeepScrubOverlay", "-uiTestingSmallPictures"])
        ui.openVideo(AppDriver.portraitVideo)
        ui.setControls(visible: false)
        let start = ui.position()
        ui.swipe(fromX: 0.2, toX: 0.7)
        ui.waitForPosition("先往右滑快进约 30 秒（起点 \(start) 秒）") { $0 >= start + 20 }
        // 左半屏往上滑，直到 130% 以上
        for _ in 0..<6 where (Int(ui.probe()["bright"] ?? "") ?? 0) < 130 {
            ui.verticalSwipe(x: 0.25, fromY: 0.8, toY: 0.25)
            Thread.sleep(forTimeInterval: 0.5)
        }
        let lit = ui.waitForProbe("亮度应该能调到 130% 以上") { (Int($0["bright"] ?? "") ?? 0) >= 130 && $0["boost"] == "1" }
        let brightness = Int(lit["bright"] ?? "") ?? 0
        let ready = ui.waitForPrepared(behind: 10, ahead: 20)
        print("调亮并备好以后的探针：\(ready)")
        let hitsBefore = Int(ready["hits"] ?? "") ?? 0
        // 慢慢滑一秒多：这里看的是调亮的画面用没用上、颜色对不对。模拟器没有显卡，调亮一张偶尔要两三百毫秒，
        // 一划而过（手指只动 0.13 秒）换不了几张；快不快在底层试验里量
        ui.swipe(fromX: 0.4, toX: 0.6, velocity: 70)
        let moved = ui.waitForPosition("往前滑应该走约 12 秒", timeout: 10) { $0 >= (Double(ready["pos"] ?? "") ?? 0) + 6 }
        Thread.sleep(forTimeInterval: 0.8)
        let after = ui.probe()
        print("亮度 \(brightness)% 往前滑之后的探针：\(after)")
        XCTAssertGreaterThanOrEqual((Int(after["hits"] ?? "") ?? 0) - hitsBefore, 3, "亮度超过 100% 时也应该换备好的画面（探针：\(after)）")
        guard let shown = Double(after["overlay"] ?? "") else {
            XCTFail("没有显示过备好的画面（探针：\(after)）")
            return
        }
        // 松手后播放器也在往手指下跳，谁先好用谁的。解开、调亮一张比播放器跳一次还慢的机器（云端模拟器没有显卡，
        // 最慢量到过 558 毫秒），最后那张会来不及盖上，只要求没走过头；快的机器上必须就在手指下
        let opening = Double((after["open"] ?? "").split(separator: "/").last ?? "") ?? 0
        let landing = Double(after["land"] ?? "") ?? 0
        if opening < landing {
            XCTAssertEqual(shown, moved, accuracy: 0.2, "最后盖上的画面应该就在手指下")
        } else {
            print("这台机器解开、调亮一张最慢 \(opening) 毫秒，播放器 \(landing) 毫秒就跳好了")
            XCTAssertTrue(shown > (Double(ready["pos"] ?? "") ?? 0) && shown <= moved + 0.2, "最后盖上的画面（\(shown) 秒）应该在手指走过的路上（探针：\(after)）")
        }
        ui.checkScreenColor("亮度 \(brightness)% 时备好的画面", at: shown, brightness: brightness)
    }

    /// 首页「…」菜单里打开「显示滑动数据」，播放时左上角有几行数字；平时没有。
    @MainActor
    func testScrubStatsSwitch() throws {
        let ui = AppDriver(test: self)
        ui.openVideo(AppDriver.portraitVideo)
        let numbers = ui.app.staticTexts["player.scrubStats"]
        XCTAssertFalse(numbers.exists, "平时不应该显示滑动数据")
        ui.app.buttons["player.close"].tap()
        ui.waitForCard(AppDriver.portraitVideo)
        ui.app.buttons["home.moreMenu"].tap()
        let toggle = ui.app.descendants(matching: .any).matching(NSPredicate(format: "label == '显示滑动数据'")).firstMatch
        if !toggle.waitForExistence(timeout: 10) {
            ui.screenshot("点了「…」之后", intoLog: true, longSide: 900)
            print("首页界面结构（菜单里没有「显示滑动数据」）：\n\(ui.app.debugDescription)")
            XCTFail("「…」菜单里应该有「显示滑动数据」")
        }
        ui.screenshot("菜单里的显示滑动数据", intoLog: true)
        toggle.tap()
        ui.openVideo(AppDriver.portraitVideo)
        XCTAssertTrue(numbers.waitForExistence(timeout: 10), "打开开关后，播放界面应该有滑动数据")
        ui.screenshot("滑动数据和控制栏", intoLog: true)
        ui.setControls(visible: false)
        ui.waitForPrepared(behind: 0, ahead: 10)
        ui.swipe(fromX: 0.3, toX: 0.45, velocity: 150)
        ui.waitForProbe("松手后画面应该停好", timeout: 8) { $0["land"] != nil && $0["land"] != "-" }
        Thread.sleep(forTimeInterval: 0.6)
        let text = numbers.label
        print("滑动数据的探针：\(text.replacingOccurrences(of: "\n", with: " / "))，\(ui.probe()["sw"] ?? "-")")
        for part in ["每秒换", "最长卡", "松手后", "备好前", "整部片子", "MB"] {
            XCTAssertTrue(text.contains(part), "滑动数据里应该有「\(part)」：\(text)")
        }
        ui.screenshot("滑动数据", intoLog: true)
    }

    /// iPad 的播放界面不强制横竖屏、没有横竖屏按钮，一直跟着设备转：这几项只在 iPhone 上测。
    @MainActor
    private func skipOnPad() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "iPad 不强制横竖屏")
    }

    // MARK: - 双击

    @MainActor
    func testDoubleTapRightJumpsForwardTenSeconds() throws {
        let ui = AppDriver(test: self)
        ui.openVideo(AppDriver.portraitVideo)
        ui.setControls(visible: false)
        let start = ui.position()
        ui.app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.62)).doubleTap()
        ui.waitForPosition("双击右边应该前进 10 秒（起点 \(start) 秒）") { abs($0 - (start + 10)) < 1.5 }
    }

    // MARK: - 上下滑（亮度）不能被当成左右滑

    @MainActor
    func testLeftHalfVerticalSwipeChangesBrightnessOnly() throws {
        let ui = AppDriver(test: self)
        ui.openVideo(AppDriver.portraitVideo)
        ui.setControls(visible: false)
        let position = ui.position()
        ui.verticalSwipe(x: 0.25, fromY: 0.45, toY: 0.75) // 往下：调暗
        Thread.sleep(forTimeInterval: 0.4)
        let darker = ui.probe()
        ui.verticalSwipe(x: 0.25, fromY: 0.75, toY: 0.45) // 往上：调亮
        Thread.sleep(forTimeInterval: 0.4)
        let brighter = ui.probe()
        let before = Double(darker["bright"] ?? "") ?? -1
        let after = Double(brighter["bright"] ?? "") ?? -1
        XCTAssertGreaterThanOrEqual(after - before, 20, "左半屏往上滑，亮度应该变高（\(before) → \(after)）")
        XCTAssertEqual(ui.position(), position, accuracy: 0.5, "上下滑不应该快进")
    }

    @MainActor
    func testRightHalfVerticalSwipeDoesNothing() throws {
        let ui = AppDriver(test: self)
        ui.openVideo(AppDriver.portraitVideo)
        ui.setControls(visible: false)
        let before = ui.probe()
        ui.verticalSwipe(x: 0.75, fromY: 0.75, toY: 0.45)
        Thread.sleep(forTimeInterval: 1)
        let after = ui.probe()
        XCTAssertEqual(after["bright"], before["bright"], "右半屏上下滑不应该改亮度")
        XCTAssertEqual(ui.position(), Double(before["pos"] ?? "") ?? -1, accuracy: 0.5, "右半屏上下滑不应该快进")
    }

    // MARK: - 进度条

    /// 手势挂在根视图上以后，拖进度条不能同时触发左右滑快进。
    @MainActor
    func testSeekBarDragDoesNotAlsoSwipe() throws {
        let ui = AppDriver(test: self)
        ui.openVideo(AppDriver.portraitVideo)
        ui.setControls(visible: true)
        let bar = ui.app.descendants(matching: .any)["player.seekBar"]
        XCTAssertTrue(bar.waitForExistence(timeout: 3), "找不到进度条")
        // 按在 10% 处，往右拖半条，应该停在 60% 左右；要是同时触发了左右滑，会差得很远
        let expected = AppDriver.portraitSeconds * 0.6
        let near = (expected - 10)...(expected + 10)
        let start = bar.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5))
        let end = bar.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.5))
        start.press(forDuration: 0.1, thenDragTo: end, withVelocity: XCUIGestureVelocity(500), thenHoldForDuration: 0.3)
        ui.waitForPosition("拖进度条到一半多，应该停在 \(Int(expected)) 秒左右") { near.contains($0) }
        Thread.sleep(forTimeInterval: 0.5)
        let settled = ui.position()
        XCTAssertTrue(near.contains(settled), "松手后位置不对（\(settled) 秒，应该在 \(near) 里）")
    }

    /// 1.3.3：用户反馈拖进度条「基本拖不动，停下后画面要过一会才跳到正确位置」。
    /// 来回拖几次进度条：后台给往回滑准备画面的解码不能跟着手指一直重开（会和播放器抢解码），
    /// 每次松手后画面要很快停到手指下。
    @MainActor
    func testSeekBarDragsDoNotPileUpBackgroundDecoding() throws {
        let ui = AppDriver(test: self)
        ui.openVideo(AppDriver.portraitVideo)
        ui.setControls(visible: true)
        let bar = ui.app.descendants(matching: .any)["player.seekBar"]
        XCTAssertTrue(bar.waitForExistence(timeout: 3), "找不到进度条")
        Thread.sleep(forTimeInterval: 1.5)
        // 快拖、往回拖、慢拖、小步来回：每次松手后等画面停好
        let drags: [(CGFloat, CGFloat, CGFloat)] = [(0.1, 0.9, 1500), (0.9, 0.2, 1500), (0.2, 0.7, 300), (0.7, 0.55, 200)]
        var landings: [Double] = []
        for (index, (from, to, speed)) in drags.enumerated() {
            ui.setControls(visible: true)
            let start = bar.coordinate(withNormalizedOffset: CGVector(dx: from, dy: 0.5))
            let end = bar.coordinate(withNormalizedOffset: CGVector(dx: to, dy: 0.5))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: XCUIGestureVelocity(speed), thenHoldForDuration: 0.05)
            let expected = AppDriver.portraitSeconds * Double(to)
            ui.waitForPosition("第 \(index + 1) 次拖进度条后应该停在 \(Int(expected)) 秒附近", timeout: 8) { abs($0 - expected) < 10 }
            ui.waitForProbe("第 \(index + 1) 次松手后画面应该停好", timeout: 8) { $0["land"] != nil && $0["land"] != "-" }
            let probe = ui.probe()
            landings.append(Double(probe["land"] ?? "") ?? -1)
            print("第 \(index + 1) 次拖进度条后的探针：\(probe)")
            Thread.sleep(forTimeInterval: 0.6)
        }
        let after = ui.probe()
        print("拖完的探针：\(after)，每次松手后停好用的毫秒：\(landings)")
        let parts = (after["jobs"] ?? "0/0").split(separator: "/").map { Int($0) ?? 0 }
        let peak = parts.count > 1 ? parts[1] : 0
        // 1.3.2 原版这里是 7 个同时在跑（run 49094375448），精确跳转一次从 30 毫秒拖到 222 毫秒
        XCTAssertLessThanOrEqual(peak, 1, "后台解码同时最多只能有 1 个在跑，实际 \(peak) 个（探针：\(after)）")
        for (index, landing) in landings.enumerated() {
            XCTAssertLessThan(landing, 1500, "第 \(index + 1) 次松手后画面过了 \(Int(landing)) 毫秒才停好")
        }
    }

    /// 1.5：整部片子都备了疏疏的一套画面，拖进度条时直接换图，不用等播放器一跳一跳。
    /// 从头拖到八成多：走 120 多秒，前后 60 秒那套盖不到，路上换的只能是整部片子那套。
    @MainActor
    func testSeekBarDragShowsWholeFilmPictures() throws {
        let ui = AppDriver(test: self, extraArguments: ["-uiTestingKeepScrubOverlay", "-uiTestingSmallPictures"])
        ui.openVideo(AppDriver.portraitVideo)
        // 探针 ov=备了几张/平均隔多少秒/还有几个关键帧没备。测试视频 170 秒、最多 2 秒一个关键帧
        func overview(_ probe: [String: String]) -> (count: Int, spacing: Double, pending: Int)? {
            let parts = (probe["ov"] ?? "").split(separator: "/")
            guard parts.count == 3, let count = Int(parts[0]), let spacing = Double(parts[1]), let pending = Int(parts[2]) else { return nil }
            return (count, spacing, pending)
        }
        let ready = ui.waitForProbe("应该在后台备好整部片子的关键帧", timeout: 60) {
            overview($0).map { $0.pending == 0 && $0.count >= 60 } ?? false
        }
        print("整部片子的关键帧备好以后的探针：\(ready)")
        let spacing = overview(ready)?.spacing ?? 0
        XCTAssertLessThan(spacing, 2.7, "整部片子的画面应该两秒左右就有一张（探针：\(ready)）")
        ui.setControls(visible: true)
        let bar = ui.app.descendants(matching: .any)["player.seekBar"]
        XCTAssertTrue(bar.waitForExistence(timeout: 3), "找不到进度条")
        let hitsBefore = Int(ui.probe()["hits"] ?? "") ?? 0
        let start = bar.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5))
        let end = bar.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: XCUIGestureVelocity(300), thenHoldForDuration: 0.05)
        let expected = AppDriver.portraitSeconds * 0.85
        let moved = ui.waitForPosition("拖进度条到八成多，应该停在 \(Int(expected)) 秒左右") { abs($0 - expected) < 10 }
        ui.waitForProbe("松手后画面应该停好", timeout: 8) { $0["land"] != nil && $0["land"] != "-" }
        Thread.sleep(forTimeInterval: 0.6)
        let after = ui.probe()
        print("拖进度条看整部片子之后的探针：\(after)")
        XCTAssertGreaterThanOrEqual((Int(after["hits"] ?? "") ?? 0) - hitsBefore, 5, "拖进度条应该换整部片子那套画面（探针：\(after)）")
        guard let shown = Double(after["overlay"] ?? "") else {
            XCTFail("拖进度条没有显示过备好的画面（探针：\(after)）")
            return
        }
        // 松手时盖着的是离手指最近的一张：最多差一个间隔
        XCTAssertEqual(shown, moved, accuracy: 2.7, "最后盖上的画面应该离手指不远")
        ui.checkScreenColor("拖进度条后的备好的画面", at: shown, brightness: 100, controlsVisible: true)
    }

    // MARK: - 控制栏

    /// 1.4 的反馈：点一下屏幕出现控制栏时画面会变暗，要改成亮度不变。
    @MainActor
    func testControlsDoNotDimPortraitPicture() throws {
        try checkControlsKeepBrightness(AppDriver.portraitVideo, "竖屏")
    }

    @MainActor
    func testControlsDoNotDimLandscapePicture() throws {
        try checkControlsKeepBrightness(AppDriver.landscapeVideo, "横屏")
    }

    /// 停在同一帧，控制栏藏着、显示着各截一张图，避开按钮和字，比画面的颜色。
    @MainActor
    private func checkControlsKeepBrightness(_ video: String, _ name: String) throws {
        let ui = AppDriver(test: self)
        ui.openVideo(video)
        if video == AppDriver.landscapeVideo, UIDevice.current.userInterfaceIdiom != .pad {
            ui.waitForProbe("横屏视频打开后应该自动转成横屏", timeout: 8) { $0["orient"] == "landscape" }
            Thread.sleep(forTimeInterval: 1) // 等转屏动画走完
        }
        let points = [0.34, 0.66].flatMap { y in [0.25, 0.5, 0.75].map { x in CGPoint(x: x, y: y) } }
        ui.setControls(visible: false)
        let before = ui.colors(at: points)
        ui.setControls(visible: true)
        let after = ui.colors(at: points)
        ui.screenshot("控制栏（\(name)）", intoLog: true, longSide: 1200)
        XCTAssertEqual(before.count, points.count)
        XCTAssertEqual(after.count, points.count)
        for (point, (old, new)) in zip(points, zip(before, after)) {
            let text = String(format: "(%.2f, %.2f) 控制栏出现前 %.2f %.2f %.2f，出现后 %.2f %.2f %.2f", point.x, point.y, old.0, old.1, old.2, new.0, new.1, new.2)
            print("控制栏颜色：\(text)")
            XCTAssertGreaterThan(max(old.0, old.1, old.2), 0.2, "这一点应该是视频画面，不是黑的：\(text)")
            XCTAssertLessThan(max(abs(old.0 - new.0), abs(old.1 - new.1), abs(old.2 - new.2)), 0.03, "控制栏出现时画面不能变暗：\(text)")
        }
    }

    // MARK: - 横竖屏

    /// 1.0 的反馈：横屏视频打开后没有自动横过来。
    @MainActor
    func testLandscapeVideoOpensInLandscape() throws {
        try skipOnPad()
        let ui = AppDriver(test: self)
        ui.openVideo(AppDriver.landscapeVideo)
        ui.waitForProbe("横屏视频打开后应该自动转成横屏", timeout: 8) { $0["orient"] == "landscape" }
        ui.screenshot("横屏视频打开后")
    }

    @MainActor
    func testPortraitVideoStaysPortrait() throws {
        let ui = AppDriver(test: self)
        ui.openVideo(AppDriver.portraitVideo)
        Thread.sleep(forTimeInterval: 2)
        XCTAssertEqual(ui.probe()["orient"], "portrait", "竖屏视频应该竖着播")
    }

    /// 1.0 的反馈：缺一个切到横屏的按钮。
    @MainActor
    func testRotateButtonSwitchesOrientation() throws {
        try skipOnPad()
        let ui = AppDriver(test: self)
        ui.openVideo(AppDriver.portraitVideo)
        ui.setControls(visible: true)
        ui.tapRotateButton()
        ui.waitForProbe("点「横屏」按钮应该转成横屏", timeout: 8) { $0["orient"] == "landscape" }
        ui.screenshot("点横屏按钮之后")
        ui.tapRotateButton()
        ui.waitForProbe("再点一次应该转回竖屏", timeout: 8) { $0["orient"] == "portrait" }
    }

    @MainActor
    func testClosingLandscapePlayerReturnsHomeToPortrait() throws {
        try skipOnPad()
        let ui = AppDriver(test: self)
        ui.openVideo(AppDriver.landscapeVideo)
        ui.waitForProbe("横屏视频打开后应该自动转成横屏", timeout: 8) { $0["orient"] == "landscape" }
        ui.setControls(visible: true)
        // 1.3.7：关掉时首页跟着手机的方向。模拟器在 App 强制转屏后可能把模拟的手机方向也改掉，点之前摆回竖着拿
        XCUIDevice.shared.orientation = .portrait
        Thread.sleep(forTimeInterval: 1)
        ui.app.buttons["player.close"].tap()
        ui.waitForHome("关掉横屏播放后，首页应该回到竖屏") { $0 == "orient=portrait" }
    }
}

/// 操作 App 的小工具：打开视频、暂停、显示/隐藏控制栏、滑动、读探针。
@MainActor
final class AppDriver {
    static let landscapeVideo = "video:640x360"
    static let portraitVideo = "video:360x640"
    /// 竖屏测试视频多长（秒，见 tools/make-test-videos.swift）。
    static let portraitSeconds = 170.0

    /// 平时由 Xcode 打开测试程序，会告诉它测哪个 App、替它收截图。旧系统的模拟器上是直接打开的
    /// （tools/ui-tests-directly.sh），没有测试配置：测谁要写明，截图自己存到 NYX_SHOTS 指的文件夹里。
    private static let startedByXcode = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    private static let shotsFolder = ProcessInfo.processInfo.environment["NYX_SHOTS"]
    private static var shotsTaken = 0

    let app = AppDriver.startedByXcode ? XCUIApplication() : XCUIApplication(bundleIdentifier: "dev.local.infuse")
    private let test: XCTestCase
    private let startPaused: Bool

    /// - Parameter startPaused: 打开视频后先不播（默认）。只有测「边播边滑」时传 false。
    /// - Parameter extraArguments: 额外的启动参数（只在 Debug 编译生效的测试开关）。
    init(test: XCTestCase, startPaused: Bool = true, extraArguments: [String] = []) {
        self.test = test
        self.startPaused = startPaused
        // 上一个测试可能停在横屏：先把模拟器摆回竖着
        XCUIDevice.shared.orientation = .portrait
        // 每个测试都从「没看过」开始，不受上一个测试记住的播放位置影响（只在 Debug 编译里生效）
        app.launchArguments += ["-uiTestingResetPlayback"]
        if startPaused {
            app.launchArguments += ["-uiTestingStartPaused"]
        }
        app.launchArguments += extraArguments
        if Self.shotsFolder != nil {
            test.addTeardownBlock { MainActor.assumeIsolated { self.keepEvidenceIfFailed() } }
        }
        // 机器慢的时候，相册权限的弹窗会来得很晚，下面那几秒里等不到。它挡住操作时，测试工具自己会点「不允许」，
        // 后面的测试就都看不到相册里的视频了（2026-12-28 碰到过），所以告诉它要点允许
        test.addUIInterruptionMonitor(withDescription: "相册权限") { alert in
            MainActor.assumeIsolated {
                for title in Self.allowPhotoTitles where alert.buttons[title].exists {
                    alert.buttons[title].tap()
                    return true
                }
                return false
            }
        }
        app.launch()
        allowPhotoAccessIfAsked()
    }

    /// 直接打开测试程序时没有结果包：没过的话，自己留一张截图、一份当时的界面结构。
    private func keepEvidenceIfFailed() {
        guard let folder = Self.shotsFolder, (test.testRun?.totalFailureCount ?? 0) > 0 else { return }
        screenshot("没过的时候")
        let file = URL(fileURLWithPath: folder).appendingPathComponent("没过的时候的界面.txt")
        try? app.debugDescription.write(to: file, atomically: true, encoding: .utf8)
    }

    // MARK: 打开视频

    /// 测试视频同时放在相册和 Infuse 文件夹里，首页可能有两张一样的卡片：不说就点第一张。
    func openVideo(_ identifier: String, index: Int = 0) {
        let cards = app.buttons.matching(identifier: identifier)
        let card = index == 0 ? cards.firstMatch : cards.element(boundBy: index)
        if !card.waitForExistence(timeout: 15) {
            app.swipeDown() // 下拉刷新
            if !card.waitForExistence(timeout: 15) {
                screenshot("首页")
                XCTFail("首页没有出现测试视频 \(identifier)")
            }
        }
        card.tap()
        if !app.staticTexts["player.probe"].waitForExistence(timeout: 40) {
            screenshot("点了视频之后")
            XCTFail("点了视频，播放界面没有打开")
        }
        waitForProbe("视频一直没准备好", timeout: 60) { $0["ready"] == "1" }
        if startPaused {
            waitForProbe("测试时打开视频应该先不播") { $0["playing"] == "0" && $0["controls"] == "visible" }
        }
    }

    private static let allowPhotoTitles = ["Allow Full Access", "允许完全访问", "Allow Access to All Photos", "允许访问所有照片"]

    /// 相册权限：云端流程已经预先授权；万一还是弹窗了，就点「允许完全访问」。
    private func allowPhotoAccessIfAsked() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let anyCard = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'video:'")).firstMatch
        // 答完相册权限首页才有视频，所以看到卡片就不用等了。刚装好第一次打开时，云端模拟器可能十几秒后才弹出来：
        // 没等到就往下走的话，测试框架会替我们点「不允许」，后面整轮都看不到相册（2026-12-29，以前只等 8 秒）
        let deadline = Date().addingTimeInterval(60)
        while Date() < deadline {
            for title in Self.allowPhotoTitles where springboard.buttons[title].exists {
                springboard.buttons[title].tap()
                return
            }
            if anyCard.exists { return }
            Thread.sleep(forTimeInterval: 0.3)
        }
    }

    // MARK: 播放控制

    /// 单击画面上方的空白处来显示/隐藏控制栏。
    func setControls(visible: Bool) {
        let wanted = visible ? "visible" : "hidden"
        guard probe()["controls"] != wanted else { return }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
        waitForProbe("单击应该\(visible ? "显示" : "隐藏")控制栏") { $0["controls"] == wanted }
        Thread.sleep(forTimeInterval: 0.4) // 等淡入淡出动画
    }

    /// 在画面中下部（避开中间的按钮和底部进度条）水平滑动。
    func swipe(fromX: CGFloat, toX: CGFloat, y: CGFloat = 0.62, velocity: CGFloat = 600) {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: fromX, dy: y))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: toX, dy: y))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: XCUIGestureVelocity(velocity), thenHoldForDuration: 0.2)
    }

    func verticalSwipe(x: CGFloat, fromY: CGFloat, toY: CGFloat) {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: fromY))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: toY))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: XCUIGestureVelocity(600), thenHoldForDuration: 0.2)
    }

    func tapRotateButton() {
        let button = app.buttons["player.rotate"]
        if !button.waitForExistence(timeout: 3) {
            screenshot("找横竖屏按钮")
            XCTFail("找不到横竖屏按钮")
        }
        button.tap()
    }

    // MARK: 读探针

    func probe() -> [String: String] {
        let element = app.staticTexts["player.probe"]
        guard element.exists else { return [:] }
        var values: [String: String] = [:]
        for part in element.label.split(separator: ";") {
            let pair = part.split(separator: "=", maxSplits: 1)
            if pair.count == 2 {
                values[String(pair[0])] = String(pair[1])
            }
        }
        return values
    }

    func position() -> Double {
        Double(probe()["pos"] ?? "") ?? -1
    }

    @discardableResult
    func waitForProbe(
        _ message: String,
        timeout: TimeInterval = 6,
        _ condition: ([String: String]) -> Bool
    ) -> [String: String] {
        let deadline = Date().addingTimeInterval(timeout)
        var last = probe()
        while !condition(last) {
            if Date() > deadline {
                screenshot("失败：\(message)", intoLog: true)
                XCTFail("\(message)（探针：\(last)）")
                return last
            }
            Thread.sleep(forTimeInterval: 0.15)
            last = probe()
        }
        return last
    }

    /// 等后台把当前位置前后至少这么多秒的画面备好（1.4）。
    @discardableResult
    func waitForPrepared(behind: Double, ahead: Double, timeout: TimeInterval = 60) -> [String: String] {
        waitForProbe("应该在后台备好当前位置前 \(Int(behind)) 秒、后 \(Int(ahead)) 秒的画面", timeout: timeout) {
            let parts = ($0["around"] ?? "").split(separator: "/").compactMap { Double($0) }
            return parts.count == 2 && parts[0] >= behind && parts[1] >= ahead
        }
    }

    /// 截图里画面的颜色，要和测试视频 `seconds` 那一秒的底色（按 `brightness`% 调亮以后）一样。
    /// `controlsVisible`：控制栏显示着（拖进度条时），取点要避开屏幕中间那一排按钮和它们底下的半透明黑底。
    func checkScreenColor(_ name: String, at seconds: Double, brightness: Int, controlsVisible: Bool = false) {
        let image = XCUIScreen.main.screenshot().image
        screenshot("\(name)（\(seconds) 秒，亮度 \(brightness)%）")
        // 正好在换颜色的地方，前后两种都算对
        let candidates = Set([seconds - 0.1, seconds, seconds + 0.1].map { TestVideoPalette.colorIndex(at: max($0, 0)) })
        let expected = candidates.map { TestVideoPalette.color($0, brightness: brightness) }
        // 有一条白色竖条在动，可能正好挡住一个点：三个点里有两个对就行
        let points = controlsVisible
            ? [CGPoint(x: 0.25, y: 0.66), CGPoint(x: 0.75, y: 0.66), CGPoint(x: 0.5, y: 0.34)]
            : [CGPoint(x: 0.25, y: 0.5), CGPoint(x: 0.75, y: 0.5), CGPoint(x: 0.5, y: 0.35)]
        let seen = points.compactMap { TestVideoPalette.color(in: image, at: $0) }
        func off(_ color: TestVideoPalette.RGB) -> CGFloat {
            expected.map { max(abs($0.0 - color.0), abs($0.1 - color.1), abs($0.2 - color.2)) }.min() ?? 1
        }
        let text = seen.map { String(format: "%.2f %.2f %.2f（差 %.2f）", $0.0, $0.1, $0.2, off($0)) }.joined(separator: "；")
        let wanted = expected.map { String(format: "%.2f %.2f %.2f", $0.0, $0.1, $0.2) }.joined(separator: " 或 ")
        print("颜色探针：\(name)，\(seconds) 秒，应该是 \(wanted)，看到 \(text)")
        XCTAssertGreaterThanOrEqual(seen.filter { off($0) < 0.12 }.count, 2, "\(name)颜色不对：应该是 \(wanted)，看到 \(text)")
    }

    /// 截图里几个点（0～1 的相对位置，按眼睛看到的方向）的颜色。
    func colors(at points: [CGPoint]) -> [TestVideoPalette.RGB] {
        let shot = XCUIScreen.main.screenshot().image
        // 横屏时截图是竖着存的，先摆正再取点
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let upright = UIGraphicsImageRenderer(size: shot.size, format: format).image { _ in shot.draw(at: .zero) }
        return points.compactMap { TestVideoPalette.color(in: upright, at: $0) }
    }

    @discardableResult
    func waitForPosition(_ message: String, timeout: TimeInterval = 6, _ condition: (Double) -> Bool) -> Double {
        let values = waitForProbe(message, timeout: timeout) { condition(Double($0["pos"] ?? "") ?? -1) }
        return Double(values["pos"] ?? "") ?? -1
    }

    /// 首页的探针：「orient=portrait」或「orient=landscape」。
    func waitForHome(_ message: String, timeout: TimeInterval = 8, _ condition: (String) -> Bool) {
        let element = app.descendants(matching: .any).matching(identifier: "home.probe").firstMatch
        let deadline = Date().addingTimeInterval(timeout)
        while !(element.exists && condition(element.label)) {
            if Date() > deadline {
                screenshot("失败：\(message)", intoLog: true)
                // 顺便带上方向记录：分得清是系统没转过来，还是首页没跟着重新排版
                let log = app.descendants(matching: .any).matching(identifier: "home.orientLog").firstMatch
                XCTFail("\(message)（首页探针：\(element.exists ? element.label : "没找到")；方向记录：\(log.exists ? log.label : "没找到")）")
                return
            }
            Thread.sleep(forTimeInterval: 0.2)
        }
    }

    /// `intoLog`：再缩小一份打进日志（云端助手下载不了产物，只能看日志），用 tools/screens-from-log.py 还原成图片。
    func screenshot(_ name: String, intoLog: Bool = false, longSide: CGFloat = 480) {
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        test.add(attachment)
        if let folder = Self.shotsFolder {
            Self.shotsTaken += 1
            let file = String(format: "%02ld %@.png", Self.shotsTaken, name.replacingOccurrences(of: "/", with: "-"))
            try? shot.pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent(file))
        }
        guard intoLog else { return }
        let size = shot.image.size
        let scale = longSide / max(size.width, size.height)
        let small = CGSize(width: size.width * scale, height: size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let data = UIGraphicsImageRenderer(size: small, format: format).jpegData(withCompressionQuality: 0.6) { _ in
            shot.image.draw(in: CGRect(origin: .zero, size: small))
        }
        let text = Array(data.base64EncodedString())
        for (n, start) in stride(from: 0, to: text.count, by: 3000).enumerated() {
            print("截图数据 \(name) \(n) \(String(text[start..<min(start + 3000, text.count)]))")
        }
    }
}

/// 测试视频的底色（和 tools/make-test-videos.swift 一样）：第 n 秒用第 n % 6 种。
enum TestVideoPalette {
    static let colors: [(CGFloat, CGFloat, CGFloat)] = [
        (0.85, 0.30, 0.10), (0.10, 0.45, 0.85), (0.20, 0.65, 0.30),
        (0.65, 0.20, 0.65), (0.85, 0.75, 0.10), (0.30, 0.30, 0.35),
    ]

    static func colorIndex(at seconds: Double) -> Int {
        Int((seconds + 0.001).rounded(.down)) % colors.count
    }

    typealias RGB = (CGFloat, CGFloat, CGFloat)

    /// 第 `index` 种底色，按 `brightness`% 调亮以后的样子（和 App 用同一份公式）。
    static func color(_ index: Int, brightness: Int) -> RGB {
        let base = colors[index % colors.count]
        let strength = BrightnessLevel.boostStrength(total: brightness)
        guard strength > 0 else { return base }
        let out = BrightnessBoost.apply(red: Double(base.0), green: Double(base.1), blue: Double(base.2), strength: strength)
        return (CGFloat(out.red), CGFloat(out.green), CGFloat(out.blue))
    }

    /// 截图里 `point`（0～1 的相对位置）那一点最像哪种底色；太暗（黑屏）或太白（扫过的白条）返回 nil。
    static func nearestColorIndex(in image: UIImage, at point: CGPoint) -> Int? {
        guard let (r, g, b) = color(in: image, at: point) else { return nil }
        print("截图取色 (\(point.x), \(point.y))：\(String(format: "%.2f %.2f %.2f", r, g, b))")
        if max(r, g, b) < 0.08 || min(r, g, b) > 0.9 { return nil }
        func distance(_ color: RGB) -> CGFloat {
            pow(color.0 - r, 2) + pow(color.1 - g, 2) + pow(color.2 - b, 2)
        }
        guard let best = colors.indices.min(by: { distance(colors[$0]) < distance(colors[$1]) }) else { return nil }
        return distance(colors[best]) < 0.12 ? best : nil
    }

    /// 截图里 `point`（0～1 的相对位置）那一点的颜色。
    static func color(in image: UIImage, at point: CGPoint) -> RGB? {
        guard let cgImage = image.cgImage else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let context = CGContext(
            data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        let x = CGFloat(cgImage.width) * point.x
        let y = CGFloat(cgImage.height) * point.y
        // 把整张图挪动，让要看的那一点正好落在 1×1 的画布上（画布原点在左下角）
        context.draw(cgImage, in: CGRect(
            x: -x, y: -(CGFloat(cgImage.height) - y),
            width: CGFloat(cgImage.width), height: CGFloat(cgImage.height)
        ))
        return (CGFloat(pixel[0]) / 255, CGFloat(pixel[1]) / 255, CGFloat(pixel[2]) / 255)
    }
}

import XCTest
import UIKit

/// 界面自动测试：在云端 Mac 的 iPhone 模拟器上真的去点、去滑，检查播放界面的手势和横竖屏。
///
/// 运行前，云端流程（.github/workflows/ui-tests.yml）会往模拟器相册里放两段测试视频
/// （tools/make-test-videos.swift 生成）：横屏 640×360（1 分 30 秒）、竖屏 360×640（1 分 20 秒）。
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

    /// 1.2.1：暂停后在后台解好当前位置之前的画面，往回拖时直接显示缓存画面（播放器不跳），松手后精确落到手指下。
    /// 启动参数 -uiTestingKeepScrubOverlay（只在 Debug 编译生效）：松手后缓存画面留在屏幕上、藏起播放器画面，
    /// 截图看缓存画面的颜色对不对（测试视频每秒换一种底色）。
    @MainActor
    func testBackwardSwipeShowsDecodedFrameCache() throws {
        let ui = AppDriver(test: self, extraArguments: ["-uiTestingKeepScrubOverlay"])
        ui.openVideo(AppDriver.portraitVideo)
        ui.setControls(visible: false)
        let start = ui.position()
        ui.swipe(fromX: 0.2, toX: 0.8)
        let forward = ui.waitForPosition("先往右滑快进约 35 秒（起点 \(start) 秒）") { $0 >= start + 25 }
        // 暂停时后台解码：至少要有当前位置之前 10 秒（每秒 15 张）
        let filled = ui.waitForProbe("暂停后应该在后台解好当前位置之前的画面", timeout: 40) {
            (Int($0["cache"] ?? "") ?? 0) >= 150
        }
        print("缓存好以后的探针：\(filled)")
        let hitsBefore = Int(filled["hits"] ?? "") ?? 0
        ui.swipe(fromX: 0.7, toX: 0.5)
        let back = ui.waitForPosition("往左滑应该快退约 12 秒（起点 \(forward) 秒）") { $0 <= forward - 8 && $0 >= forward - 16 }
        Thread.sleep(forTimeInterval: 0.8) // 等时间提示淡出
        let after = ui.probe()
        print("往回滑之后的探针：\(after)")
        let hits = Int(after["hits"] ?? "") ?? 0
        // 换几次画面取决于模拟器这次报了几个手指移动：2026-12-12 云端同一份 1.2.1 代码先是 5、后来一直是 3，所以门槛是 3
        XCTAssertGreaterThanOrEqual(hits - hitsBefore, 3, "往回滑应该显示缓存里的画面（探针：\(after)）")
        guard let shown = Double(after["overlay"] ?? "") else {
            XCTFail("没有显示过缓存画面（探针：\(after)）")
            return
        }
        XCTAssertEqual(shown, back, accuracy: 1, "最后盖上的缓存画面应该在手指下附近")
        // 截图：屏幕上现在只有最后那张缓存画面，颜色要和测试视频那一秒的底色一样
        let screenshot = XCUIScreen.main.screenshot()
        ui.screenshot("往回滑后的缓存画面（\(shown) 秒）")
        let expected = TestVideoPalette.colorIndex(at: shown)
        let samples = [CGPoint(x: 0.25, y: 0.5), CGPoint(x: 0.75, y: 0.5), CGPoint(x: 0.5, y: 0.35)]
        let seen = samples.compactMap { TestVideoPalette.nearestColorIndex(in: screenshot.image, at: $0) }
        let fraction = shown - shown.rounded(.down)
        var accepted: Set<Int> = [expected]
        if fraction < 0.1 { accepted.insert((expected + TestVideoPalette.colors.count - 1) % TestVideoPalette.colors.count) }
        if fraction > 0.9 { accepted.insert((expected + 1) % TestVideoPalette.colors.count) }
        XCTAssertTrue(
            seen.contains { accepted.contains($0) },
            "缓存画面的颜色不对：\(shown) 秒应该是第 \(expected) 种底色，截图里看到的是 \(seen)（黑屏或画面错位）"
        )
    }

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
        // 按在 10% 处（约 6 秒），往右拖半条（约 +42 秒）：应该停在 48 秒左右
        let start = bar.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5))
        let end = bar.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.5))
        start.press(forDuration: 0.1, thenDragTo: end, withVelocity: XCUIGestureVelocity(500), thenHoldForDuration: 0.3)
        ui.waitForPosition("拖进度条到一半多，应该停在 48 秒左右") { $0 > 42 && $0 < 55 }
        Thread.sleep(forTimeInterval: 0.5)
        let settled = ui.position()
        XCTAssertGreaterThan(settled, 42, "松手后位置不对（\(settled) 秒）")
        XCTAssertLessThan(settled, 55, "松手后位置不对（\(settled) 秒）")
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
            let expected = 80 * Double(to)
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

    // MARK: - 横竖屏

    /// 1.0 的反馈：横屏视频打开后没有自动横过来。
    @MainActor
    func testLandscapeVideoOpensInLandscape() throws {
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

    let app = XCUIApplication()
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
        app.launch()
        allowPhotoAccessIfAsked()
    }

    // MARK: 打开视频

    func openVideo(_ identifier: String) {
        // 测试视频同时放在相册和 Infuse 文件夹里，首页可能有两张一样的卡片：点第一张
        let card = app.buttons.matching(identifier: identifier).firstMatch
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

    /// 相册权限：云端流程已经预先授权；万一还是弹窗了，就点「允许完全访问」。
    private func allowPhotoAccessIfAsked() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let titles = ["Allow Full Access", "允许完全访问", "Allow Access to All Photos", "允许访问所有照片"]
        let anyCard = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'video:'")).firstMatch
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline {
            for title in titles where springboard.buttons[title].exists {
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
                screenshot("失败：\(message)")
                XCTFail("\(message)（探针：\(last)）")
                return last
            }
            Thread.sleep(forTimeInterval: 0.15)
            last = probe()
        }
        return last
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
                screenshot("失败：\(message)")
                XCTFail("\(message)（首页探针：\(element.exists ? element.label : "没找到")）")
                return
            }
            Thread.sleep(forTimeInterval: 0.2)
        }
    }

    func screenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        test.add(attachment)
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

    /// 截图里 `point`（0～1 的相对位置）那一点最像哪种底色；太暗（黑屏）或太白（扫过的白条）返回 nil。
    static func nearestColorIndex(in image: UIImage, at point: CGPoint) -> Int? {
        guard let cgImage = image.cgImage else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let context = CGContext(
            data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        let x = CGFloat(cgImage.width) * point.x
        let y = CGFloat(cgImage.height) * point.y
        // 把整张图挪动，让要看的那一点正好落在 1×1 的画布上（画布原点在左下角）
        context.draw(cgImage, in: CGRect(
            x: -x, y: -(CGFloat(cgImage.height) - y),
            width: CGFloat(cgImage.width), height: CGFloat(cgImage.height)
        ))
        let r = CGFloat(pixel[0]) / 255
        let g = CGFloat(pixel[1]) / 255
        let b = CGFloat(pixel[2]) / 255
        print("截图取色 (\(point.x), \(point.y))：\(String(format: "%.2f %.2f %.2f", r, g, b))")
        if max(r, g, b) < 0.08 || min(r, g, b) > 0.9 { return nil }
        var best = 0
        var bestDistance = CGFloat.greatestFiniteMagnitude
        for (index, color) in colors.enumerated() {
            let distance = pow(color.0 - r, 2) + pow(color.1 - g, 2) + pow(color.2 - b, 2)
            if distance < bestDistance {
                best = index
                bestDistance = distance
            }
        }
        return bestDistance < 0.12 ? best : nil
    }
}

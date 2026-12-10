import XCTest

/// 界面自动测试：在云端 Mac 的 iPhone 模拟器上真的去点、去滑，检查播放界面的手势和横竖屏。
///
/// 运行前，云端流程（.github/workflows/ui-tests.yml）会往模拟器相册里放两段测试视频
/// （tools/make-test-videos.swift 生成）：横屏 640×360（1 分 30 秒）、竖屏 360×640（1 分 20 秒）。
///
/// Debug 编译的播放界面里有一个看不见的「探针」（player.probe），写着播放位置、横竖屏、控制栏状态，
/// 测试读它来判断结果。正式安装包（Release 编译）里没有这个探针。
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
        ui.pause()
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
        ui.pause()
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
        ui.pause()
        ui.setControls(visible: true)
        let start = ui.position()
        ui.swipe(fromX: 0.2, toX: 0.8)
        ui.waitForPosition("控制栏显示时往右滑，应该快进约 35 秒（起点 \(start) 秒）") { $0 >= start + 25 }
    }

    /// 最常见的用法：边播边滑，控制栏已经自动隐藏。
    @MainActor
    func testSwipeWhilePlayingAfterControlsAutoHide() throws {
        let ui = AppDriver(test: self)
        ui.openVideo(AppDriver.portraitVideo)
        ui.waitForProbe("播放 4 秒后控制栏应该自动隐藏", timeout: 12) { $0["controls"] == "hidden" }
        let start = ui.position()
        ui.swipe(fromX: 0.2, toX: 0.8)
        ui.waitForPosition("边播边往右滑，应该快进约 35 秒（起点 \(start) 秒）") { $0 >= start + 25 }
        ui.waitForProbe("松手后应该接着播放") { $0["playing"] == "1" }
    }

    @MainActor
    func testDoubleTapRightJumpsForwardTenSeconds() throws {
        let ui = AppDriver(test: self)
        ui.openVideo(AppDriver.portraitVideo)
        ui.pause()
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
        ui.pause()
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
        ui.pause()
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
        ui.pause()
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
        ui.pause()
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
        ui.pause()
        ui.setControls(visible: true)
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

    init(test: XCTestCase) {
        self.test = test
        // 每个测试都从「没看过」开始，不受上一个测试记住的播放位置影响（只在 Debug 编译里生效）
        app.launchArguments += ["-uiTestingResetPlayback"]
        app.launch()
        allowPhotoAccessIfAsked()
    }

    // MARK: 打开视频

    func openVideo(_ identifier: String) {
        let card = app.buttons[identifier]
        if !card.waitForExistence(timeout: 15) {
            app.swipeDown() // 下拉刷新
            if !card.waitForExistence(timeout: 15) {
                screenshot("首页")
                XCTFail("首页没有出现测试视频 \(identifier)")
            }
        }
        card.tap()
        if !app.staticTexts["player.probe"].waitForExistence(timeout: 20) {
            screenshot("点了视频之后")
            XCTFail("点了视频，播放界面没有打开")
        }
        waitForProbe("视频一直没开始播放", timeout: 20) { $0["ready"] == "1" }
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

    /// 点控制栏中间的暂停键。控制栏播放 4 秒后会自动隐藏，模拟器又慢，所以找不到按钮时重新叫出控制栏再试。
    func pause() {
        waitForProbe("视频一直没开始播放", timeout: 15) { $0["playing"] == "1" }
        for _ in 0..<4 {
            setControls(visible: true)
            let button = app.buttons["player.playPause"]
            if button.waitForExistence(timeout: 2), button.isHittable {
                button.tap()
                let deadline = Date().addingTimeInterval(3)
                while Date() < deadline {
                    if probe()["playing"] == "0" { return }
                    Thread.sleep(forTimeInterval: 0.15)
                }
            }
        }
        screenshot("暂停失败")
        XCTFail("点不到暂停键（探针：\(probe())）")
    }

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

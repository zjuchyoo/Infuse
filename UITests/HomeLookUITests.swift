import XCTest

/// 1.3.1 首页美化：拍几张首页的截图给用户看样式（有视频、看过一部分、长按菜单、多选、视频都被隐藏、横屏）。
/// 不检查对错，只要能拍完就算过；截图在本次运行的产物「ui-test-results」里。
/// 想要截图好看，云端流程选上「演示视频」（demo），会多放几段不同时长、不同分辨率的风景视频。
final class HomeLookUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = true
    }

    @MainActor
    func testHomeScreenshots() throws {
        // 1.6：拖几秒就算看过一次，截图里才有「看过 1 次」和进度条（正式版要看满 1 分钟）
        let ui = AppDriver(test: self, extraArguments: ["-uiTestingQuickCount"])
        // 演示视频多的时候，测试视频排在很下面，点它会卡住：一律用最上面几张卡片
        // 云端模拟器第一次读一堆视频可能很慢：等久一点，中间下拉刷新一次
        if !ui.allCards().firstMatch.waitForExistence(timeout: 45) {
            ui.screenshot("0 等视频出现")
            ui.app.swipeDown()
            XCTAssertTrue(ui.allCards().firstMatch.waitForExistence(timeout: 60), "首页没有视频")
        }
        Thread.sleep(forTimeInterval: 1)
        let cards = ui.allCards()
        // 平时的测试只有两段测试视频，拍出来没意义；只在放了演示视频时拍
        if cards.count < 6 {
            throw XCTSkip("没有演示视频，不拍首页截图")
        }
        let second = cards.count > 1 ? cards.element(boundBy: 1).identifier : AppDriver.landscapeVideo
        let first = cards.element(boundBy: 0).identifier

        // 先看一段，首页卡片上就有进度条
        ui.openVideo(second)
        ui.swipe(fromX: 0.2, toX: 0.8, velocity: 80)
        Thread.sleep(forTimeInterval: 1)
        ui.swipe(fromX: 0.2, toX: 0.8, velocity: 80)
        Thread.sleep(forTimeInterval: 1)
        ui.setControls(visible: true)
        ui.app.buttons["player.close"].tap()
        ui.waitForHome("关掉播放后应该回到首页", timeout: 15) { $0 == "orient=portrait" }
        Thread.sleep(forTimeInterval: 3) // 等封面挑好、换上
        ui.screenshot("1 首页")

        ui.app.swipeUp()
        Thread.sleep(forTimeInterval: 1.5)
        ui.screenshot("2 首页往下滑")
        ui.app.swipeDown()
        Thread.sleep(forTimeInterval: 1)

        ui.app.buttons["home.sortMenu"].tap()
        Thread.sleep(forTimeInterval: 1)
        ui.screenshot("3 排序菜单")
        ui.app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)).tap()
        Thread.sleep(forTimeInterval: 1)

        ui.openLongPressMenu(on: second, expecting: "详细信息")
        Thread.sleep(forTimeInterval: 0.8)
        ui.screenshot("4 长按菜单")
        ui.app.buttons["多选"].tap()
        ui.waitForSelectionCount(1)
        if first != second {
            ui.app.buttons.matching(identifier: first).firstMatch.tap()
            ui.waitForSelectionCount(2)
        }
        Thread.sleep(forTimeInterval: 0.6)
        ui.screenshot("5 多选")

        // 全选 → 不再显示：拍「视频都被隐藏了」的空白页
        ui.app.buttons["home.selectAll"].tap()
        Thread.sleep(forTimeInterval: 0.5)
        ui.app.buttons["home.hideSelected"].tap()
        _ = ui.app.staticTexts["视频都被隐藏了"].waitForExistence(timeout: 10)
        Thread.sleep(forTimeInterval: 1)
        ui.screenshot("6 视频都被隐藏了")

        // 找回来，再拍一张横屏
        ui.app.buttons["home.moreMenu"].tap()
        let hiddenEntry = ui.app.buttons.matching(NSPredicate(format: "label BEGINSWITH '已隐藏的视频'")).firstMatch
        if hiddenEntry.waitForExistence(timeout: 10) {
            hiddenEntry.tap()
            let restoreAll = ui.app.buttons["hidden.restoreAll"]
            if restoreAll.waitForExistence(timeout: 10) {
                restoreAll.tap()
            }
        }
        _ = ui.allCards().firstMatch.waitForExistence(timeout: 15)
        XCUIDevice.shared.orientation = .landscapeLeft
        Thread.sleep(forTimeInterval: 2.5)
        ui.screenshot("7 横屏")
        XCUIDevice.shared.orientation = .portrait
    }
}

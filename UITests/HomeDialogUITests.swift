import XCTest

/// 首页弹出来的系统页面：删除前的确认、选文件夹。
///
/// 最低系统降到 iOS 16 时加的（2026-12-28）：代码是同一份，可这两样是系统画的，旧系统上的样子和脾气跟新系统不一样。
final class HomeDialogUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// 删除要先问一句，确认了卡片才消失。
    @MainActor
    func testDeleteAsksFirst() throws {
        let ui = AppDriver(test: self)
        ui.waitForCard(AppDriver.landscapeVideo)
        // 相册和 Nyx 文件夹里各有一个，相册里的会晚一点出来
        let deadline = Date().addingTimeInterval(30)
        while ui.cardCount(AppDriver.landscapeVideo) < 2 && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.5)
        }
        let before = ui.cardCount(AppDriver.landscapeVideo)
        // 还是只有一个（相册权限没给上）就不删：别的测试还要用它
        try XCTSkipIf(before < 2, "首页只有一个横屏测试视频，不删")

        ui.longPressMenu(on: AppDriver.landscapeVideo, choose: "删除")
        XCTAssertTrue(ui.app.buttons["重选缩略图"].waitForNonExistence(timeout: 10), "长按菜单应该收起来")
        let confirm = ui.waitForDeleteQuestion()
        XCTAssertEqual(ui.cardCount(AppDriver.landscapeVideo), before, "还没确认，不应该删")
        confirm.tap()

        // 删的是相册里的那个时，系统还会再问一次
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let asked = Date().addingTimeInterval(8)
        while ui.cardCount(AppDriver.landscapeVideo) == before && Date() < asked {
            for place in [ui.app, springboard] {
                for title in ["Delete", "删除"] where place.alerts.buttons[title].exists {
                    ui.screenshot("系统再问一次")
                    place.alerts.buttons[title].tap()
                }
            }
            Thread.sleep(forTimeInterval: 0.3)
        }
        ui.waitForCount(AppDriver.landscapeVideo, before - 1, "确认删除之后应该少一张卡片")
    }

    /// 多选以后点底下的「删除」，也要先问一句；不确认就什么都不删，还在多选。
    @MainActor
    func testDeleteSelectedAsksFirst() throws {
        let ui = AppDriver(test: self)
        ui.waitForCard(AppDriver.landscapeVideo)
        ui.longPressMenu(on: AppDriver.landscapeVideo, choose: "多选")
        ui.waitForSelectionCount(1)
        ui.app.buttons["home.deleteSelected"].tap()
        let confirm = ui.waitForDeleteQuestion()
        // 新系统的 iPhone 上没有「取消」，点旁边就是取消
        let cancel = ui.app.buttons["取消"]
        if cancel.exists {
            cancel.tap()
        } else {
            ui.app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.04)).tap()
        }
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 10), "取消以后，问的那句应该收起来")
        ui.waitForSelectionCount(1)
        XCTAssertTrue(ui.app.buttons.matching(identifier: AppDriver.landscapeVideo).firstMatch.exists, "没确认，不应该删")
    }

    /// 选文件夹的页面往下一划关掉以后，再点「添加文件夹」还能打开。
    @MainActor
    func testFolderPickerOpensAgainAfterSwipingItAway() throws {
        let ui = AppDriver(test: self)
        ui.waitForCard(AppDriver.landscapeVideo)
        ui.chooseAddFolder()
        let picker = ui.waitForFolderPicker("点「添加文件夹」应该弹出选文件夹的页面")
        Thread.sleep(forTimeInterval: 1)
        ui.screenshot("选文件夹")

        picker.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(
            forDuration: 0.1,
            thenDragTo: ui.app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)),
            withVelocity: .fast,
            thenHoldForDuration: 0
        )
        if !picker.waitForNonExistence(timeout: 10) {
            ui.screenshot("往下划之后")
            XCTFail("往下一划应该关掉选文件夹的页面")
        }
        Thread.sleep(forTimeInterval: 1)

        ui.chooseAddFolder()
        ui.waitForFolderPicker("往下划关掉以后，再点「添加文件夹」应该还能打开")
        ui.screenshot("再次打开选文件夹")
    }
}

private extension AppDriver {
    /// 删除前问的那句话里的「删除」。没问就算没过。
    func waitForDeleteQuestion() -> XCUIElement {
        let confirm = app.buttons.matching(NSPredicate(
            format: "identifier == 'home.confirmDelete' OR (label == '删除' AND identifier != 'home.deleteSelected')"
        )).firstMatch
        if !confirm.waitForExistence(timeout: 10) {
            screenshot("点了删除之后")
            XCTFail("点「删除」应该先问一句")
        }
        Thread.sleep(forTimeInterval: 0.6)
        screenshot("删除前的确认")
        return confirm
    }

    func chooseAddFolder() {
        app.buttons["home.moreMenu"].tap()
        let entry = app.buttons["添加文件夹"]
        if !entry.waitForExistence(timeout: 10) {
            screenshot("点了「…」之后")
            XCTFail("「…」菜单里应该有「添加文件夹」")
        }
        entry.tap()
    }

    /// 选文件夹的页面是系统的另一个程序画的，认它顶上那一条。
    @discardableResult
    func waitForFolderPicker(_ message: String) -> XCUIElement {
        let bar = app.navigationBars["FullDocumentManagerViewControllerNavigationBar"]
        if !bar.waitForExistence(timeout: 20) {
            screenshot("失败：\(message)")
            print("首页界面结构（没看到选文件夹的页面）：\n\(app.debugDescription)")
            XCTFail(message)
        }
        return bar
    }
}

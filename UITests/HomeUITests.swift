import XCTest

/// 1.2 首页的界面测试：长按菜单、详细信息、不再显示 / 恢复、排序、多选、隐藏短片。
///
/// 测试视频（横屏 640×360 2 分 55 秒、竖屏 360×640 2 分 50 秒）同时放在相册和 Nyx 文件夹里，所以首页每种各有两张卡片。
/// 每个测试启动时都带 -uiTestingResetPlayback：观看记录和首页设置（排序、隐藏）都回到默认（只在 Debug 编译里生效）。
final class HomeUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testLongPressMenuAndDetails() throws {
        let ui = AppDriver(test: self)
        ui.openLongPressMenu(on: AppDriver.landscapeVideo, expecting: "详细信息")
        for title in ["多选", "不再显示", "详细信息", "重选缩略图", "删除"] {
            if !ui.app.buttons[title].waitForExistence(timeout: 10) {
                ui.screenshot("长按之后")
                XCTFail("长按菜单里应该有「\(title)」")
            }
        }
        ui.app.buttons["详细信息"].tap()
        let resolution = ui.app.descendants(matching: .any)["detail.resolution"]
        if !resolution.waitForExistence(timeout: 15) {
            ui.screenshot("点了详细信息之后")
            XCTFail("详细信息没有打开")
        }
        XCTAssertTrue(resolution.label.contains("640 × 360"), "画面尺寸不对：\(resolution.label)")
        ui.screenshot("详细信息")
        ui.app.buttons["detail.done"].tap()
        XCTAssertTrue(resolution.waitForNonExistence(timeout: 10), "点「完成」应该关掉详细信息")
    }

    /// 1.6：相册里的视频按存进相册的时间排，详细信息里两个时间都写着（iOS 26 起才问得到存进相册的时间）。
    @MainActor
    func testPhotoDetailsShowWhenItWasAdded() throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("iOS 26 以前问不到存进相册的时间") }
        let ui = AppDriver(test: self)
        ui.waitForCard(AppDriver.landscapeVideo)
        let copies = ui.cardCount(AppDriver.landscapeVideo)
        try XCTSkipIf(copies < 2, "首页只有一个横屏测试视频，没有相册里的那个")
        for index in 0..<copies {
            ui.openLongPressMenu(on: AppDriver.landscapeVideo, expecting: "详细信息", index: index)
            ui.app.buttons["详细信息"].tap()
            let source = ui.app.descendants(matching: .any)["detail.来源"]
            XCTAssertTrue(source.waitForExistence(timeout: 15), "详细信息没有打开")
            if source.label.contains("相册") {
                let added = ui.app.descendants(matching: .any)["detail.存进相册的时间"]
                let taken = ui.app.descendants(matching: .any)["detail.拍摄时间"]
                for _ in 1...4 where !(added.exists && taken.exists) { ui.app.swipeUp() }
                ui.screenshot("相册视频的详细信息", intoLog: true)
                XCTAssertTrue(added.exists, "应该写着存进相册的时间")
                XCTAssertTrue(taken.exists, "应该写着拍摄时间")
                print("相册视频的探针：\(added.label)；\(taken.label)")
                return
            }
            ui.app.buttons["detail.done"].tap()
            XCTAssertTrue(source.waitForNonExistence(timeout: 10), "点「完成」应该关掉详细信息")
        }
        XCTFail("没有一张卡片是相册里的")
    }

    @MainActor
    func testHideAndRestore() throws {
        let ui = AppDriver(test: self)
        ui.waitForCard(AppDriver.landscapeVideo)
        let before = ui.cardCount(AppDriver.landscapeVideo)
        ui.longPressMenu(on: AppDriver.landscapeVideo, choose: "不再显示")
        ui.waitForCount(AppDriver.landscapeVideo, before - 1, "「不再显示」之后应该少一张卡片")

        ui.app.buttons["home.moreMenu"].tap()
        let hiddenEntry = ui.app.buttons.matching(NSPredicate(format: "label BEGINSWITH '已隐藏的视频'")).firstMatch
        XCTAssertTrue(hiddenEntry.waitForExistence(timeout: 10), "「…」菜单里应该有「已隐藏的视频」")
        hiddenEntry.tap()
        let restoreAll = ui.app.buttons["hidden.restoreAll"]
        XCTAssertTrue(restoreAll.waitForExistence(timeout: 10), "已隐藏的视频页面没有打开")
        ui.screenshot("已隐藏的视频")
        restoreAll.tap()
        ui.waitForCount(AppDriver.landscapeVideo, before, "「全部恢复」之后卡片应该回来")
    }

    /// 按时长排，长的在前；1.6 起在菜单里再点一次「时长」就反过来。
    @MainActor
    func testSortByDurationAndReverse() throws {
        let ui = AppDriver(test: self)
        ui.waitForCard(AppDriver.portraitVideo)
        ui.chooseSort("时长")
        waitForFirstCard(AppDriver.landscapeVideo, ui, "按时长排，长一点的横屏视频应该在最前面")
        XCTAssertEqual(ui.app.buttons["home.sortMenu"].value as? String, "时长最长")
        ui.chooseSort("时长", screenshot: "排序菜单（时长选中）")
        waitForFirstCard(AppDriver.portraitVideo, ui, "再点一次「时长」应该反过来，短一点的竖屏视频在最前面")
        XCTAssertEqual(ui.app.buttons["home.sortMenu"].value as? String, "时长最短")
    }

    @MainActor
    private func waitForFirstCard(_ identifier: String, _ ui: AppDriver, _ message: String) {
        let first = ui.allCards().element(boundBy: 0)
        let deadline = Date().addingTimeInterval(8)
        while first.identifier != identifier && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.2)
        }
        XCTAssertEqual(first.identifier, identifier, message)
    }

    @MainActor
    func testMultiSelect() throws {
        let ui = AppDriver(test: self)
        ui.waitForCard(AppDriver.portraitVideo)
        let total = ui.allCards().count
        ui.longPressMenu(on: AppDriver.landscapeVideo, choose: "多选")
        ui.waitForSelectionCount(1)
        ui.app.buttons.matching(identifier: AppDriver.portraitVideo).firstMatch.tap()
        ui.waitForSelectionCount(2)
        // 多选时点卡片只是选中，不打开播放
        XCTAssertFalse(ui.app.staticTexts["player.probe"].exists, "多选时点卡片不应该打开视频")
        // 再点一次取消选中。这样「全选」之前一定没选满：只有两个视频时（相册权限没给上），选满了再点就成了「全不选」
        ui.app.buttons.matching(identifier: AppDriver.portraitVideo).firstMatch.tap()
        ui.waitForSelectionCount(1)
        ui.app.buttons["home.selectAll"].tap()
        ui.waitForSelectionCount(total)
        ui.screenshot("全选")
        ui.app.buttons["home.selectDone"].tap()
        XCTAssertTrue(ui.app.staticTexts["home.selectionCount"].waitForNonExistence(timeout: 10), "点「完成」应该退出多选")
    }

    @MainActor
    func testShortClipFilterCanHideEverything() throws {
        let ui = AppDriver(test: self)
        ui.waitForCard(AppDriver.portraitVideo)
        ui.app.buttons["home.moreMenu"].tap()
        let submenu = ui.app.buttons.matching(NSPredicate(format: "label BEGINSWITH '实况和短片'")).firstMatch
        XCTAssertTrue(submenu.waitForExistence(timeout: 10), "「…」菜单里应该有「实况和短片」")
        submenu.tap()
        let threeMinutes = ui.app.buttons["隐藏 3 分钟以内的"]
        XCTAssertTrue(threeMinutes.waitForExistence(timeout: 10), "应该能选「隐藏 3 分钟以内的」")
        threeMinutes.tap()
        // 测试视频都不到 3 分钟：全部藏起来
        XCTAssertTrue(ui.allCards().firstMatch.waitForNonExistence(timeout: 10), "不到 3 分钟的视频应该都不显示")
        XCTAssertTrue(ui.app.staticTexts["视频都被隐藏了"].waitForExistence(timeout: 3), "应该提示视频都被隐藏了")
    }
}

extension AppDriver {
    func allCards() -> XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'video:'"))
    }

    func cardCount(_ identifier: String) -> Int {
        app.buttons.matching(identifier: identifier).count
    }

    @discardableResult
    func waitForCard(_ identifier: String) -> XCUIElement {
        let card = app.buttons.matching(identifier: identifier).firstMatch
        // 刚装好后第一次打开，云端模拟器要先处理刚放进相册的视频，首页可能要等半分钟以上
        if !card.waitForExistence(timeout: 45) {
            app.swipeDown() // 下拉刷新
            if !card.waitForExistence(timeout: 30) {
                screenshot("首页")
                // 云端会话拿不到截图，把界面结构打进日志
                print("首页界面结构（找不到 \(identifier)）：\n\(app.debugDescription)")
                let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
                print("首页界面结构（系统弹窗）：\n\(springboard.alerts.debugDescription)")
                XCTFail("首页没有出现测试视频 \(identifier)")
            }
        }
        return card
    }

    /// 在排序菜单里点一行。已经选中的那行还带着「长的在前，再点一次反过来」的小字。
    func chooseSort(_ title: String, screenshot name: String? = nil) {
        app.buttons["home.sortMenu"].tap()
        // 菜单里的开关，在界面结构里不一定算按钮
        let option = app.descendants(matching: .any).matching(NSPredicate(
            format: "label == %@ OR (label BEGINSWITH %@ AND label CONTAINS '再点一次')", title, title
        )).firstMatch
        if !option.waitForExistence(timeout: 10) {
            screenshot("排序菜单", intoLog: true)
            print("首页界面结构（排序菜单里找不到 \(title)）：\n\(app.debugDescription)")
            XCTFail("排序菜单里应该有「\(title)」")
        }
        if let name {
            Thread.sleep(forTimeInterval: 0.6)
            screenshot(name, intoLog: true)
        }
        option.tap()
        _ = option.waitForNonExistence(timeout: 5)
    }

    func longPressMenu(on identifier: String, choose title: String) {
        openLongPressMenu(on: identifier, expecting: title)
        app.buttons[title].tap()
    }

    /// 长按卡片直到菜单出来。云端模拟器有时很慢，一次长按没出菜单就再按一次。
    /// `index`：一样的卡片有好几张时按第几张（从 0 数）。
    func openLongPressMenu(on identifier: String, expecting title: String, index: Int = 0) {
        let item = app.buttons[title]
        for attempt in 1...2 {
            let first = waitForCard(identifier)
            (index == 0 ? first : app.buttons.matching(identifier: identifier).element(boundBy: index)).press(forDuration: 1.5)
            if item.waitForExistence(timeout: 12) { return }
            screenshot("长按之后（第 \(attempt) 次）")
            // 刚装好第一次打开时模拟器会卡一下，长按被当成点了一下、把视频点开了（2026-12-22）：关掉再按一次
            let close = app.buttons["player.close"]
            if close.exists {
                print("长按被当成了点击，把视频点开了（第 \(attempt) 次）")
                close.tap()
                _ = close.waitForNonExistence(timeout: 15)
            }
        }
        XCTFail("长按菜单里没有「\(title)」")
    }

    func waitForCount(_ identifier: String, _ expected: Int, _ message: String) {
        let deadline = Date().addingTimeInterval(12)
        while cardCount(identifier) != expected {
            if Date() > deadline {
                screenshot("失败：\(message)")
                XCTFail("\(message)（现在 \(cardCount(identifier)) 张，应该 \(expected) 张）")
                return
            }
            Thread.sleep(forTimeInterval: 0.2)
        }
    }

    func waitForSelectionCount(_ expected: Int) {
        let label = app.staticTexts["home.selectionCount"]
        let deadline = Date().addingTimeInterval(10)
        while !(label.exists && label.label == "已选 \(expected) 个") {
            if Date() > deadline {
                screenshot("失败：已选 \(expected) 个")
                let cards = allCards().allElementsBoundByIndex
                    .map { "\($0.identifier)\($0.isSelected ? "✓" : "")" }
                    .joined(separator: " ")
                XCTFail("应该显示「已选 \(expected) 个」（现在：\(label.exists ? label.label : "没有")；卡片：\(cards)；经过：\(label.exists ? (label.value as? String ?? "") : "")）")
                return
            }
            Thread.sleep(forTimeInterval: 0.2)
        }
    }
}

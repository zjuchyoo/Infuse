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
        XCTAssertTrue(ui.app.buttons["detail.done"].waitForExistence(timeout: 15), "详细信息没有打开")
        let resolution = ui.app.descendants(matching: .any)["detail.resolution"]
        // iPad 上这一页矮，「画面」那行在下面，不滚过去就不算在屏幕上
        if !resolution.waitForExistence(timeout: 5) { ui.app.swipeUp() }
        if !resolution.waitForExistence(timeout: 15) {
            ui.screenshot("点了详细信息之后")
            XCTFail("详细信息里应该有「画面」")
        }
        XCTAssertTrue(resolution.label.contains("640 × 360"), "画面尺寸不对：\(resolution.label)")
        ui.screenshot("详细信息")
        ui.app.buttons["detail.done"].tap()
        XCTAssertTrue(resolution.waitForNonExistence(timeout: 10), "点「完成」应该关掉详细信息")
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

    /// 竖拍视频的封面铺满 16:9 的格子，上下各超出一大截（裁掉了，看不见）。看不见的部分不能挡点击。
    ///
    /// iPadOS 16.1 上挡过（2026-12-28，新系统没事）：封面一出来，上面的「最新添加」和「…」就点不开。
    /// 1.3.6 修过「重选缩略图」里同一类的毛病，那次是点哪张都会错，所以这里连卡片一起测。
    @MainActor
    func testTallCoversDoNotBlockTaps() throws {
        let ui = AppDriver(test: self)
        ui.waitForCard(AppDriver.landscapeVideo)
        ui.waitForCard(AppDriver.portraitVideo)
        ui.waitForCovers()
        ui.screenshot("封面都出来了")

        // 封面出来以后，排序菜单应该还能点开
        ui.chooseSort("时长")
        XCTAssertEqual(ui.app.buttons["home.sortMenu"].value as? String, "时长最长")

        // 按时长排：横拍的在前，竖拍的在它们右边或者正下方。长按横拍那张的最下面，出来的应该是它自己的菜单
        ui.openLongPressMenu(on: AppDriver.landscapeVideo, at: CGVector(dx: 0.5, dy: 0.9), expecting: "详细信息")
        ui.app.buttons["详细信息"].tap()
        let resolution = ui.app.descendants(matching: .any)["detail.resolution"]
        XCTAssertTrue(resolution.waitForExistence(timeout: 15), "详细信息没有打开")
        XCTAssertTrue(resolution.label.contains("640 × 360"), "长按的是横拍的那张，出来的是别的：\(resolution.label)")
        ui.app.buttons["detail.done"].tap()
        XCTAssertTrue(resolution.waitForNonExistence(timeout: 10), "点「完成」应该关掉详细信息")

        ui.app.buttons["home.moreMenu"].tap()
        let select = ui.app.buttons["多选"]
        XCTAssertTrue(select.waitForExistence(timeout: 10), "封面出来以后，「…」应该还能点开")
        select.tap()
        ui.waitForSelectionCount(0)
        ui.waitForCovers()

        // 多选时每张横拍的卡片，点最上面、最下面都应该是它自己
        let cards = ui.app.buttons.matching(identifier: AppDriver.landscapeVideo)
        for n in 0..<cards.count {
            for y in [0.08, 0.92] {
                let card = cards.element(boundBy: n)
                card.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: y)).tap()
                ui.waitForSelectionCount(1)
                XCTAssertTrue(card.isSelected, "点第 \(n + 1) 张横拍的（从上往下 \(y) 处），选中的是别的")
                card.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: y)).tap()
                ui.waitForSelectionCount(0)
            }
        }
        ui.app.buttons["home.selectAll"].tap()
        ui.waitForSelectionCount(ui.allCards().count)
        ui.app.buttons["home.selectDone"].tap()
        XCTAssertTrue(ui.app.staticTexts["home.selectionCount"].waitForNonExistence(timeout: 10), "点「完成」应该退出多选")
    }

    @MainActor
    func testShortClipFilterCanHideEverything() throws {
        let ui = AppDriver(test: self)
        ui.waitForCard(AppDriver.portraitVideo)
        // 1.6：换成了「隐藏短视频」，几分钟自己定。测试里平时关着
        ui.openShortVideoSettings(expecting: "隐藏短视频：关")
        ui.switchShortVideos(on: true)
        ui.app.buttons["short.done"].tap()
        // 测试视频都不到 10 分钟：全部藏起来
        XCTAssertTrue(ui.allCards().firstMatch.waitForNonExistence(timeout: 10), "不到 10 分钟的视频应该都不显示")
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

    /// 等屏幕上每张卡片的封面都出来。测试视频的底色很鲜艳，还没有封面时卡片是深灰的，看卡片中间的颜色就知道。
    func waitForCovers(timeout: TimeInterval = 60) {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            let screen = app.frame
            let frames = allCards().allElementsBoundByIndex.map(\.frame)
                .filter { screen.contains(CGPoint(x: $0.midX, y: $0.midY)) }
            let shown = colors(at: frames.map {
                CGPoint(x: ($0.midX - screen.minX) / screen.width, y: ($0.midY - screen.minY) / screen.height)
            }).filter { max($0.0, $0.1, $0.2) - min($0.0, $0.1, $0.2) > 0.3 }.count
            if !frames.isEmpty && shown == frames.count { return }
            if Date() > deadline {
                screenshot("失败：等封面")
                XCTFail("封面一直没出齐：屏幕上 \(frames.count) 张卡片，\(shown) 张有封面")
                return
            }
            Thread.sleep(forTimeInterval: 0.5)
        }
    }

    func longPressMenu(on identifier: String, choose title: String) {
        openLongPressMenu(on: identifier, expecting: title)
        app.buttons[title].tap()
    }

    /// 长按卡片直到菜单出来。云端模拟器有时很慢，一次长按没出菜单就再按一次。
    /// `point`：按卡片的哪里（0～1 的相对位置），不写就是正中间。
    func openLongPressMenu(on identifier: String, at point: CGVector? = nil, expecting title: String) {
        let item = app.buttons[title]
        for attempt in 1...2 {
            let card = waitForCard(identifier)
            if let point {
                card.coordinate(withNormalizedOffset: point).press(forDuration: 1.5)
            } else {
                card.press(forDuration: 1.5)
            }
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

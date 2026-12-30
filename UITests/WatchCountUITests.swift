import XCTest

/// 1.6：看过几次。放着看、手指拖着看都算，误点不算，自己能加减，按次数排，文件改了名次数还在。
///
/// 「看满 1 分钟才算一次」等不起：启动参数 -uiTestingQuickCount 缩短成看满 4 秒、不到 1 秒当误点（只在 Debug 编译里生效）。
/// 到底怎么算（几十种看法各该记几次）在 Core 的 WatchCountTests 里测，这里只测播放界面、首页有没有接对。
final class WatchCountUITests: XCTestCase {
    private let video = AppDriver.portraitVideo

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// 放着看：放够了就算一次。放到一半 App 被系统关掉，次数也已经存下来了。
    @MainActor
    func testPlayingCountsEvenIfTheAppIsKilled() throws {
        let ui = AppDriver(test: self, startPaused: false, extraArguments: ["-uiTestingQuickCount"])
        ui.openVideo(video)
        // 播放中每 5 秒存一次：放过 11 秒，一定存过「看满 4 秒」以后的
        ui.waitForProbe("应该在放，看了的秒数跟着涨", timeout: 60) { (Double($0["watched"] ?? "") ?? 0) >= 11 }
        Thread.sleep(forTimeInterval: 0.5)
        relaunch(ui)
        waitForCards("被关掉再打开，正好一张卡片写着看过 1 次", ui) { labels in
            labels.filter { $0.contains("看过 1 次") }.count == 1
        }
        ui.screenshot("看过 1 次", intoLog: true)
    }

    /// 手指拖着看也算；回到首页马上看到次数；打开什么都没做就关掉的不算；再看一次变 2 次；按次数排在最前，反过来在最后。
    @MainActor
    func testDraggingCountsAndSortsByCount() throws {
        let ui = AppDriver(test: self, extraArguments: ["-uiTestingQuickCount"])
        ui.waitForCard(video)
        XCTAssertEqual(countedCards(ui), 0, "一开始都是没看过：\(ui.cardLabels(video))")

        ui.openVideo(video)
        ui.close()
        XCTAssertEqual(countedCards(ui), 0, "打开就关掉，不算看过：\(ui.cardLabels(video))")

        for times in 1...2 {
            ui.openVideo(video)
            ui.dragUntilWatched(5)
            ui.close()
            waitForCards("第 \(times) 次拖着看完，应该写着看过 \(times) 次", ui) { labels in
                labels.contains { $0.contains("看过 \(times) 次") }
            }
        }

        ui.chooseSort("看过次数")
        XCTAssertEqual(ui.app.buttons["home.sortMenu"].value as? String, "看得最多")
        waitForAll("看得最多的应该在最前面", ui) { $0.first?.contains("看过 2 次") == true }
        ui.chooseSort("看过次数", screenshot: "排序菜单（看过次数选中）")
        XCTAssertEqual(ui.app.buttons["home.sortMenu"].value as? String, "看得最少")
        waitForAll("反过来以后，看得最多的应该在最后面", ui) { $0.last?.contains("看过 2 次") == true }
        ui.screenshot("看得最少的在前")
    }

    /// 详细信息里自己加减，首页跟着变；减到 0 变回「未看」。
    @MainActor
    func testAdjustingTheCountByHand() throws {
        let ui = AppDriver(test: self)
        ui.longPressMenu(on: video, choose: "详细信息")
        let count = ui.app.staticTexts["detail.watchCount"]
        XCTAssertTrue(count.waitForExistence(timeout: 15), "详细信息里应该写着看过几次")
        XCTAssertEqual(count.label, "0 次")
        // 加减号的无障碍名字跟着系统语言变，按位置点：左边是减，右边是加
        let stepper = ui.app.steppers["detail.watchStepper"].buttons
        if !stepper.element(boundBy: 1).waitForExistence(timeout: 5) {
            ui.screenshot("找加减号", intoLog: true)
            print("首页界面结构（详细信息里找不到加减号）：\n\(ui.app.debugDescription)")
            XCTFail("详细信息里应该有加减号")
        }
        for expected in 1...3 {
            stepper.element(boundBy: 1).tap()
            waitUntil("点一下加号应该是 \(expected) 次", ui) { count.label == "\(expected) 次" }
        }
        ui.screenshot("详细信息里加减次数", intoLog: true)
        ui.app.buttons["detail.done"].tap()
        XCTAssertTrue(count.waitForNonExistence(timeout: 10), "点「完成」应该关掉详细信息")
        waitForCards("首页应该写着看过 3 次", ui) { $0.first?.contains("看过 3 次") == true }

        ui.longPressMenu(on: video, choose: "详细信息")
        XCTAssertTrue(count.waitForExistence(timeout: 15))
        for expected in [2, 1, 0] {
            stepper.element(boundBy: 0).tap()
            waitUntil("点一下减号应该是 \(expected) 次", ui) { count.label == "\(expected) 次" }
        }
        ui.app.buttons["detail.done"].tap()
        XCTAssertTrue(count.waitForNonExistence(timeout: 10))
        waitForCards("减到 0 应该变回「未看」", ui) { $0.first?.contains("没看过") == true }
        XCTAssertEqual(countedCards(ui), 0, "减到 0 就不写次数了：\(ui.cardLabels(video))")
    }

    /// 在「文件」App 里给视频改了名（测试开关照着做）：次数跟着走。
    @MainActor
    func testRenamedFileKeepsItsCount() throws {
        let ui = AppDriver(test: self, extraArguments: ["-uiTestingQuickCount"])
        ui.waitForCard(video)
        // 相册、文件夹里各有一份，看不出哪张是文件夹里的：都看一次
        let copies = ui.cardCount(video)
        for index in 0..<copies {
            ui.openVideo(video, index: index)
            ui.dragUntilWatched(5)
            ui.close()
        }
        waitForCards("每一份都应该看过 1 次", ui) { $0.count == copies && $0.allSatisfy { $0.contains("看过 1 次") } }

        ui.app.launchArguments.append("-uiTestingRenameVideos")
        relaunch(ui)
        waitForCards("改名以后，次数应该都还在", ui) { labels in
            labels.count == copies && labels.allSatisfy { $0.contains("看过 1 次") } && labels.contains { $0.contains("改过名") }
        }
        ui.screenshot("改名以后", intoLog: true)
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
            ui.openDetails(of: AppDriver.landscapeVideo, index: index)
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

    // MARK: - 小工具

    /// 有几张卡片写着「看过 N 次」
    @MainActor
    private func countedCards(_ ui: AppDriver) -> Int {
        ui.cardLabels(video).filter { $0.range(of: "看过 [0-9]+ 次", options: .regularExpression) != nil }.count
    }

    /// 关掉再打开，这次不清观看记录。
    @MainActor
    private func relaunch(_ ui: AppDriver) {
        ui.app.terminate()
        ui.app.launchArguments.removeAll { $0 == "-uiTestingResetPlayback" }
        ui.app.launch()
        ui.waitForCard(video)
    }

    @MainActor
    private func waitForCards(_ message: String, _ ui: AppDriver, _ condition: ([String]) -> Bool) {
        waitUntil(message, ui, details: { ui.cardLabels(self.video) }) { condition(ui.cardLabels(video)) }
    }

    @MainActor
    private func waitForAll(_ message: String, _ ui: AppDriver, _ condition: ([String]) -> Bool) {
        let labels = { ui.allCards().allElementsBoundByIndex.map { $0.label } }
        waitUntil(message, ui, details: labels) { condition(labels()) }
    }

    @MainActor
    private func waitUntil(_ message: String, _ ui: AppDriver, details: () -> [String] = { [] }, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(15)
        while !condition() {
            if Date() > deadline {
                ui.screenshot("失败：\(message)", intoLog: true)
                XCTFail("\(message)（现在：\(details())）")
                return
            }
            Thread.sleep(forTimeInterval: 0.3)
        }
    }
}

extension AppDriver {
    /// 在排序菜单里点一行。已经选中的那行还带着「长的在前，再点一次反过来」的小字（iOS 16 上写在菜单最上面）。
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
            let hint = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS '再点一次'")).firstMatch
            XCTAssertTrue(hint.exists, "菜单里应该写着再点一次会怎样")
        }
        option.tap()
        _ = option.waitForNonExistence(timeout: 5)
    }

    /// 打开第几张一样的卡片的详细信息（从 0 数）。一次长按没出菜单就再按一次。
    func openDetails(of identifier: String, index: Int) {
        waitForCard(identifier)
        let entry = app.buttons["详细信息"]
        for _ in 1...2 where !entry.exists {
            app.buttons.matching(identifier: identifier).element(boundBy: index).press(forDuration: 1.5)
            _ = entry.waitForExistence(timeout: 12)
        }
        entry.tap()
    }

    func cardLabels(_ identifier: String) -> [String] {
        app.buttons.matching(identifier: identifier).allElementsBoundByIndex.map { $0.label }
    }

    /// 慢慢左右滑，直到播放界面觉得「看了」这么多秒。
    func dragUntilWatched(_ seconds: Double) {
        for _ in 1...8 {
            if (Double(probe()["watched"] ?? "") ?? 0) >= seconds { return }
            swipe(fromX: 0.25, toX: 0.75, velocity: 70)
            if (Double(probe()["watched"] ?? "") ?? 0) >= seconds { return }
            swipe(fromX: 0.75, toX: 0.25, velocity: 70)
        }
        waitForProbe("手指拖着看，看了的秒数应该跟着涨", timeout: 1) { (Double($0["watched"] ?? "") ?? 0) >= seconds }
    }

    /// 关掉播放界面，等回到首页（暂停着的时候用：控制栏一直显示）。
    func close() {
        setControls(visible: true)
        app.buttons["player.close"].tap()
        waitForHome("关掉播放应该回到首页", timeout: 20) { $0 == "orient=portrait" }
        XCTAssertTrue(app.staticTexts["player.probe"].waitForNonExistence(timeout: 10), "播放界面应该关掉了")
    }
}

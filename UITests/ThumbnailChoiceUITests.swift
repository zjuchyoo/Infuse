import XCTest

/// 1.3.2「重选缩略图」的界面测试：长按 →「重选缩略图」→ 点一张候选画面 → 首页卡片换成这张，
/// 关掉 App 再打开还是这张；再进去点「恢复自动挑选」回到自动挑的。
///
/// 测试视频每秒换一种底色（见 tools/make-test-videos.swift），所以能从卡片截图的颜色看出换上的是第几秒的画面。
/// 启动参数 -uiTestingResetThumbnails（只在 Debug 编译生效）：先清掉以前选过的封面。
final class ThumbnailChoiceUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testChosenThumbnailIsRememberedAndCanBeReset() throws {
        let ui = AppDriver(test: self, extraArguments: ["-uiTestingResetThumbnails"])
        let landscape = AppDriver.landscapeVideo

        // 1. 打开「重选缩略图」，等候选画面截出来
        ui.longPressMenu(on: landscape, choose: "重选缩略图")
        let candidates = ui.app.buttons.matching(identifier: "thumbPick.candidate")
        waitUntil("候选画面应该截出 6 张以上", timeout: 60, ui: ui) { candidates.count >= 6 }
        let caption = ui.app.staticTexts["thumbPick.currentCaption"]
        XCTAssertTrue(caption.waitForExistence(timeout: 5), "应该显示现在的封面")
        XCTAssertTrue(caption.label.contains("自动挑的"), "没选过时应该是「自动挑的」：\(caption.label)")
        ui.screenshot("重选缩略图")

        // 候选画面按时间从前往后，各不相同
        let times = candidates.allElementsBoundByIndex.compactMap { Double($0.value as? String ?? "") }
        XCTAssertEqual(times.count, candidates.count, "每张候选都应该带着第几秒")
        XCTAssertEqual(times, times.sorted(), "候选画面应该按时间排")
        XCTAssertEqual(Set(times.map { Int(($0 * 100).rounded()) }).count, times.count, "候选画面不应该重复")

        // 2. 点第 3 张
        let pick = candidates.element(boundBy: 2)
        let seconds = try XCTUnwrap(Double(pick.value as? String ?? ""), "读不到候选画面的时间")
        pick.tap()
        XCTAssertTrue(candidates.firstMatch.waitForNonExistence(timeout: 10), "选好之后页面应该关掉")

        let chosenCards = ui.app.buttons.matching(
            NSPredicate(format: "identifier == %@ AND value BEGINSWITH %@", landscape, "自选封面")
        )
        waitUntil("选了以后应该正好有一张卡片是自选封面", timeout: 10, ui: ui) { chosenCards.count == 1 }
        XCTAssertEqual(chosenSeconds(chosenCards.firstMatch), seconds, accuracy: 0.01, "记住的时间不对")
        checkCardColor(chosenCards.firstMatch, seconds: seconds, ui: ui, "选了以后")

        // 3. 关掉 App 再打开（这次不清选过的封面）：还是这张
        ui.app.terminate()
        ui.app.launchArguments.removeAll { $0 == "-uiTestingResetThumbnails" }
        ui.app.launch()
        ui.waitForCard(landscape)
        waitUntil("重新打开 App 以后应该还是自选封面", timeout: 20, ui: ui) { chosenCards.count == 1 }
        XCTAssertEqual(chosenSeconds(chosenCards.firstMatch), seconds, accuracy: 0.01, "重新打开后记住的时间变了")
        checkCardColor(chosenCards.firstMatch, seconds: seconds, ui: ui, "重新打开以后")

        // 4. 再进去：显示「你选的」，选中的那张标着「现在用的」；点「恢复自动挑选」
        let menuItem = ui.app.buttons["重选缩略图"]
        for _ in 1...2 where !menuItem.exists {
            chosenCards.firstMatch.press(forDuration: 1.5)
            _ = menuItem.waitForExistence(timeout: 12)
        }
        XCTAssertTrue(menuItem.exists, "长按自选封面的卡片应该有「重选缩略图」")
        menuItem.tap()
        XCTAssertTrue(caption.waitForExistence(timeout: 15), "重选缩略图页面没有打开")
        XCTAssertTrue(caption.label.contains("你选的"), "选过以后应该是「你选的」：\(caption.label)")
        waitUntil("候选画面没截出来", timeout: 60, ui: ui) { candidates.count >= 6 }
        ui.screenshot("选过以后再进来")
        let reset = ui.app.buttons["thumbPick.reset"]
        if !reset.isHittable { ui.app.swipeUp() }
        XCTAssertTrue(reset.waitForExistence(timeout: 5), "选过以后应该有「恢复自动挑选」")
        reset.tap()
        XCTAssertTrue(caption.waitForNonExistence(timeout: 10), "点「恢复自动挑选」后页面应该关掉")
        waitUntil("恢复以后不应该再有自选封面", timeout: 10, ui: ui) { chosenCards.count == 0 }
    }

    // MARK: - 小工具

    @MainActor
    private func chosenSeconds(_ card: XCUIElement) -> Double {
        let value = card.value as? String ?? ""
        return Double(value.replacingOccurrences(of: "自选封面 ", with: "")) ?? -1
    }

    /// 卡片缩略图上半部分的颜色应该是第 `seconds` 秒的底色（看两处，躲开扫过的白条）。
    @MainActor
    private func checkCardColor(_ card: XCUIElement, seconds: Double, ui: AppDriver, _ step: String, file: StaticString = #filePath, line: UInt = #line) {
        let expected = TestVideoPalette.colorIndex(at: seconds)
        let deadline = Date().addingTimeInterval(8)
        var seen: [Int?] = []
        repeat {
            let image = card.screenshot().image
            let frame = card.frame
            // 缩略图是卡片上面 16:9 的那块；取它 35% 高度的地方（避开底部压暗和左上角「未看」）
            let thumbHeight = frame.width * 9 / 16
            let y = min(thumbHeight * 0.35 / max(frame.height, 1), 0.9)
            seen = [0.6, 0.85].map { TestVideoPalette.nearestColorIndex(in: image, at: CGPoint(x: $0, y: y)) }
            if seen.contains(expected) { return }
            Thread.sleep(forTimeInterval: 0.5)
        } while Date() < deadline
        ui.screenshot("颜色不对：\(step)")
        XCTFail("\(step)：卡片缩略图应该是第 \(seconds) 秒的颜色 \(expected)，看到的是 \(seen)", file: file, line: line)
    }

    @MainActor
    private func waitUntil(_ message: String, timeout: TimeInterval, ui: AppDriver, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline {
                ui.screenshot("失败：\(message)")
                print("界面结构（\(message)）：\n\(ui.app.debugDescription)")
                XCTFail(message, file: file, line: line)
                return
            }
            Thread.sleep(forTimeInterval: 0.3)
        }
    }
}

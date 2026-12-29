import XCTest

/// 临时：iPad 模拟器上「隐藏短视频」的开关，点一下多半没反应，查是谁的毛病。看完就删。
final class TmpToggleUITests: XCTestCase {
    @MainActor
    func testHowTheSwitchLikesToBeTapped() throws {
        continueAfterFailure = true
        let ui = AppDriver(test: self)
        ui.waitForCard(AppDriver.landscapeVideo)

        // 甲：刚打开就点第一下，用的是现在测试里的点法。每次都关掉重开
        for round in 1...4 {
            open(ui)
            attempt(ui, "刚打开的第一下，按 0.1 秒，第 \(round) 次") { point(ui).press(forDuration: 0.1) }
            ui.app.buttons["short.done"].tap()
            _ = ui.app.buttons["short.done"].waitForNonExistence(timeout: 10)
        }

        // 乙：开着不关，几种点法轮着来
        open(ui)
        let toggle = ui.app.switches["short.toggle"]
        print("探针 整行 \(toggle.frame)，点在 \(point(ui).screenPoint)，窗口 \(ui.app.windows.firstMatch.frame)")
        let inner = toggle.switches.firstMatch
        print("探针 里面的开关 \(inner.exists ? "\(inner.frame)" : "没有")")
        for round in 1...4 {
            attempt(ui, "tap()，第 \(round) 次") { point(ui).tap() }
            attempt(ui, "按 0.05 秒，第 \(round) 次") { point(ui).press(forDuration: 0.05) }
            attempt(ui, "按 0.1 秒，第 \(round) 次") { point(ui).press(forDuration: 0.1) }
            attempt(ui, "按 0.2 秒，第 \(round) 次") { point(ui).press(forDuration: 0.2) }
            attempt(ui, "按 0.4 秒，第 \(round) 次") { point(ui).press(forDuration: 0.4) }
            attempt(ui, "按 0.8 秒，第 \(round) 次") { point(ui).press(forDuration: 0.8) }
        }
        ui.screenshot("最后的样子")
    }

    @MainActor
    private func point(_ ui: AppDriver) -> XCUICoordinate {
        ui.app.switches["short.toggle"].coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5))
    }

    @MainActor
    private func open(_ ui: AppDriver) {
        ui.app.buttons["home.moreMenu"].tap()
        let entry = ui.app.buttons.matching(NSPredicate(format: "label BEGINSWITH '隐藏短视频：'")).firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 10))
        entry.tap()
        XCTAssertTrue(ui.app.switches["short.toggle"].waitForExistence(timeout: 10))
    }

    @MainActor
    private func attempt(_ ui: AppDriver, _ name: String, _ action: () -> Void) {
        let toggle = ui.app.switches["short.toggle"]
        let before = toggle.value as? String ?? "?"
        let start = Date()
        action()
        let acted = Date().timeIntervalSince(start)
        let deadline = Date().addingTimeInterval(4)
        var after = toggle.value as? String ?? "?"
        while after == before && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.2)
            after = toggle.value as? String ?? "?"
        }
        print("探针 \(before == after ? "没反应" : "有反应") \(name)：\(before) → \(after)，点这一下花了 \(String(format: "%.1f", acted)) 秒")
    }
}

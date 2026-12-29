import XCTest

/// 临时：iPad 模拟器上「隐藏短视频」的开关，从关拨到开多半没反应，查是谁的毛病。看完就删。
/// App 那边由 .github/workflows/tmp-touch.yml 装上记录：手指什么时候按下、抬起，落在谁身上，哪个手势认了。
final class TmpToggleUITests: XCTestCase {
    @MainActor
    func testWhereAndWhichWay() throws {
        continueAfterFailure = true
        let ui = AppDriver(test: self)
        ui.waitForCard(AppDriver.landscapeVideo)
        ui.app.buttons["home.moreMenu"].tap()
        let entry = ui.app.buttons.matching(NSPredicate(format: "label BEGINSWITH '隐藏短视频：'")).firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 10))
        entry.tap()
        let toggle = ui.app.switches["short.toggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        let inner = toggle.switches.firstMatch.frame
        print("探针 整行 \(toggle.frame)，里面的开关 \(inner)")

        for round in 1...4 {
            for (place, x) in [("左边", inner.minX + 14), ("中间", inner.midX), ("右边", inner.maxX - 14)] {
                for on in [true, false] {
                    make(ui, on: !on)
                    attempt(ui, "\(on ? "关→开" : "开→关") 点\(place)，第 \(round) 次", x: x, y: inner.midY, seconds: 0.1)
                }
            }
        }
        ui.screenshot("最后的样子")
    }

    /// 先弄成要的样子：按久一点，多试几次
    @MainActor
    private func make(_ ui: AppDriver, on: Bool) {
        let toggle = ui.app.switches["short.toggle"]
        for _ in 0..<6 where (toggle.value as? String == "1") != on {
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).press(forDuration: 0.8)
            Thread.sleep(forTimeInterval: 1)
        }
        XCTAssertEqual(toggle.value as? String == "1", on, "准备的时候就没弄成")
    }

    @MainActor
    private func attempt(_ ui: AppDriver, _ name: String, x: CGFloat, y: CGFloat, seconds: Double) {
        let toggle = ui.app.switches["short.toggle"]
        let before = toggle.value as? String ?? "?"
        let point = ui.app.windows.firstMatch.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y))
        let start = ProcessInfo.processInfo.systemUptime
        point.press(forDuration: seconds)
        let end = ProcessInfo.processInfo.systemUptime
        let deadline = Date().addingTimeInterval(4)
        var after = toggle.value as? String ?? "?"
        while after == before && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.2)
            after = toggle.value as? String ?? "?"
        }
        print("探针 \(before == after ? "没反应" : "有反应") \(name)，动手 \(String(format: "%.3f", start)) 收手 \(String(format: "%.3f", end))")
    }
}

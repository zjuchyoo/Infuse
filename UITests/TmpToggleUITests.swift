import XCTest

/// 临时：iPad 模拟器上「隐藏短视频」的开关，从关拨到开多半没反应，查是谁的毛病。看完就删。
/// App 那边由 .github/workflows/tmp-touch.yml 装上记录：手指什么时候按下、抬起，主线程卡住时在忙什么。
final class TmpToggleUITests: XCTestCase {
    /// 首页上摆着卡片（平时的样子）
    @MainActor
    func testWithCards() throws { try run("有卡片", arguments: []) }

    /// 首页上一张卡片都没有（开关不管开着关着都一样空）
    @MainActor
    func testWithoutCards() throws { try run("没卡片", arguments: ["-tmpNoCards"]) }

    @MainActor
    private func run(_ title: String, arguments: [String]) throws {
        continueAfterFailure = true
        let ui = AppDriver(test: self, extraArguments: arguments)
        let menu = ui.app.buttons["home.moreMenu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 30))
        menu.tap()
        let entry = ui.app.buttons.matching(NSPredicate(format: "label BEGINSWITH '隐藏短视频：'")).firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 10))
        entry.tap()
        let toggle = ui.app.switches["short.toggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        let inner = toggle.switches.firstMatch.frame
        make(ui, on: false)
        idle("\(title)，开关关着", seconds: 6)
        for round in 1...6 {
            for on in [true, false] {
                make(ui, on: !on)
                attempt(ui, "\(title) \(on ? "关→开" : "开→关") 第 \(round) 次", x: inner.maxX - 14, y: inner.midY)
            }
        }
        make(ui, on: true)
        idle("\(title)，开关开着", seconds: 6)
        ui.screenshot(title)
    }

    @MainActor
    private func idle(_ name: String, seconds: Double) {
        Thread.sleep(forTimeInterval: 2)
        let start = ProcessInfo.processInfo.systemUptime
        Thread.sleep(forTimeInterval: seconds)
        print("探针 闲着 \(name)，从 \(String(format: "%.3f", start)) 到 \(String(format: "%.3f", ProcessInfo.processInfo.systemUptime))")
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
    private func attempt(_ ui: AppDriver, _ name: String, x: CGFloat, y: CGFloat) {
        let toggle = ui.app.switches["short.toggle"]
        let before = toggle.value as? String ?? "?"
        let point = ui.app.windows.firstMatch.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y))
        let start = ProcessInfo.processInfo.systemUptime
        point.press(forDuration: 0.1)
        let end = ProcessInfo.processInfo.systemUptime
        Thread.sleep(forTimeInterval: 1.5)
        let after = toggle.value as? String ?? "?"
        print("探针 \(before == after ? "没反应" : "有反应") \(name)，动手 \(String(format: "%.3f", start)) 收手 \(String(format: "%.3f", end))")
    }
}

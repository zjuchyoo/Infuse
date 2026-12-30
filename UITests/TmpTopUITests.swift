import XCTest

/// 临时试验（查清就删）：iPadOS 16.1 上停在最上面，看完视频回来列表挪了 24。三种走法各录一遍。
/// off：不扶列表，和 1.5 一样；old：1.6 发布时的写法；new：现在的写法。
final class TmpTopUITests: XCTestCase {
    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
        super.tearDown()
    }

    @MainActor func testOff() throws { try all("off") }
    @MainActor func testOld() throws { try all("old") }
    @MainActor func testNew() throws { try all("new") }
    /// 只扶 3 帧：照着「状态栏回来得比扶着的时间晚」（iPad Pro 一秒 120 帧，60 帧只有半秒）
    @MainActor func testShort() throws { try all("short") }

    @MainActor private func all(_ mode: String) throws {
        try go(mode, "最上面")
        try go(mode, "滚了一点点") { ui in
            let from = ui.app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
            from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: -20)), withVelocity: .slow, thenHoldForDuration: 0.4)
        }
        try go(mode, "横着，最上面") { _ in XCUIDevice.shared.orientation = .landscapeLeft }
    }

    @MainActor private func go(_ mode: String, _ step: String, _ prepare: (AppDriver) -> Void = { _ in }) throws {
        let log = try SimulatorFiles.nyxDocuments().appendingPathComponent("scroll-log.txt")
        try? FileManager.default.removeItem(at: log)
        XCUIDevice.shared.orientation = .portrait
        let ui = AppDriver(test: self, extraArguments: ["-uiTestingManyVideos", "-uiTestingQuickCount", "-labKeeper", mode])
        XCTAssertTrue(ui.allCards().firstMatch.waitForExistence(timeout: 60), "首页没有视频")
        Thread.sleep(forTimeInterval: 2)
        prepare(ui)
        Thread.sleep(forTimeInterval: 2.5)
        let before = ui.homeTop()
        ui.openAndWatch(ui.allCards().element(boundBy: 1))
        ui.close()
        Thread.sleep(forTimeInterval: 3)
        let after = ui.homeTop()
        print("探针 【\(mode)】\(step)：离开时 \(before)，回来 \(after)，挪了 \(after - before)")
        for line in ((try? String(contentsOf: log, encoding: .utf8)) ?? "没有记录").split(separator: "\n") {
            print("记录 【\(mode)】\(step) \(line)")
        }
    }
}

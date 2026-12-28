import XCTest

final class MiniUITests: XCTestCase {
    /// 直接打开测试程序（不经过 Xcode）时没有测试配置，得说清楚要测哪个 App。
    private var direct: Bool { ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil }

    @MainActor
    func testTap() throws {
        let app = direct ? XCUIApplication(bundleIdentifier: "dev.local.lab.mini") : XCUIApplication()
        app.launch()
        let button = app.buttons["mini.button"]
        XCTAssertTrue(button.waitForExistence(timeout: 60))
        button.tap()
        XCTAssertEqual(button.label, "点了 1 次")
        // 模拟器里的程序能直接写 Mac 上的文件：没有 Xcode 收截图时就这样存
        if let folder = ProcessInfo.processInfo.environment["SHOTS"] {
            try XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: folder + "/点过之后.png"))
        }
    }

    /// 只为了看「只跑其中一个」管不管用。
    func testOther() {
        XCTAssertTrue(true)
    }
}

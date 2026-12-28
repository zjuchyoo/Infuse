import XCTest

final class MiniUITests: XCTestCase {
    @MainActor
    func testTap() {
        let app = XCUIApplication()
        app.launch()
        let button = app.buttons["mini.button"]
        XCTAssertTrue(button.waitForExistence(timeout: 30))
        button.tap()
        XCTAssertEqual(button.label, "点了 1 次")
    }
}

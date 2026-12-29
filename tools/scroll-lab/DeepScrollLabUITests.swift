import XCTest

/// 临时试验（查清就删）：滚得很深、点的是横屏视频、手机横过来拿……看完回首页，列表跑到哪去。只打印，不判对错。
final class DeepScrollLabUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = true }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
        super.tearDown()
    }

    // 「名称」这种排法看完不换位置，只看转屏本身
    @MainActor func test1NameDeepPortrait() { run("名称", depth: 7000, landscape: false) }
    @MainActor func test2NameDeepLandscape() { run("名称", depth: 7000, landscape: true) }
    @MainActor func test3NameDeepLandscapeSideways() { run("名称", depth: 7000, landscape: true, sideways: true) }
    @MainActor func test4MostWatchedDeepLandscape() { run("看过次数", depth: 7000, landscape: true) }
    @MainActor func test5LeastWatchedDeepLandscape() { run("看过次数", reversed: true, depth: 7000, landscape: true) }
    @MainActor func test6LeastWatchedTopLandscape() { run("看过次数", reversed: true, depth: 0, landscape: true) }
    @MainActor func test7LeastWatchedTopLandscapeSideways() { run("看过次数", reversed: true, depth: 0, landscape: true, sideways: true) }
    @MainActor func test8LeastWatchedScrolledLandscapeSideways() { run("看过次数", reversed: true, depth: 1200, landscape: true, sideways: true) }

    /// 不开视频，只把手机横过来再竖回去
    @MainActor
    func test9JustTurning() {
        let ui = open("名称", reversed: false, label: "只转手机")
        scroll(ui, to: 7000)
        let before = ui.homeTop(), shown = ui.cardsOnScreen().map(\.title)
        XCUIDevice.shared.orientation = .landscapeLeft
        ui.waitForHome("手机横过来") { $0 == "orient=landscape" }
        Thread.sleep(forTimeInterval: 2)
        let sideways = ui.homeTop(), sidewaysShown = ui.cardsOnScreen().map(\.title)
        XCUIDevice.shared.orientation = .portrait
        ui.waitForHome("手机竖回来") { $0 == "orient=portrait" }
        Thread.sleep(forTimeInterval: 2)
        print("探针 只转手机：之前 \(Int(before)) \(shown)；横着 \(Int(sideways)) \(sidewaysShown)；"
            + "竖回来动了 \(Int(ui.homeTop() - before)) \(ui.cardsOnScreen().map(\.title))")
    }

    @MainActor
    private func open(_ sort: String, reversed: Bool, label: String) -> AppDriver {
        let ui = AppDriver(test: self, extraArguments: ["-uiTestingManyVideos", "-uiTestingQuickCount", "-uiTestingLabel", label])
        XCTAssertTrue(ui.allCards().firstMatch.waitForExistence(timeout: 60), "首页没有视频")
        ui.chooseSort(sort)
        if reversed { ui.chooseSort(sort) }
        Thread.sleep(forTimeInterval: 1)
        return ui
    }

    @MainActor
    private func scroll(_ ui: AppDriver, to depth: CGFloat) {
        for _ in 0..<14 where ui.homeTop() > -depth {
            ui.app.swipeUp(velocity: XCUIGestureVelocity(depth > 2000 ? 4000 : 700))
            Thread.sleep(forTimeInterval: 2)
        }
    }

    @MainActor
    private func run(_ sort: String, reversed: Bool = false, depth: CGFloat, landscape: Bool, sideways: Bool = false) {
        let label = sort + (reversed ? "（反）" : "") + (depth == 0 ? "，最上面" : "，滚到 \(Int(depth))")
            + (landscape ? "，横屏视频" : "，竖屏视频") + (sideways ? "，手机横过来拿" : "")
        let ui = open(sort, reversed: reversed, label: label)
        scroll(ui, to: depth)
        let before = ui.homeTop()
        let shown = ui.cardsOnScreen()
        let wanted = landscape ? AppDriver.landscapeVideo : AppDriver.portraitVideo
        guard let card = shown.first(where: { $0.element.identifier == wanted }) else {
            XCTFail("\(label)：屏幕上没有要点的那种视频 \(shown.map(\.title))"); return
        }
        card.element.tap()
        guard ui.app.staticTexts["player.probe"].waitForExistence(timeout: 40) else { XCTFail("\(label)：没打开"); return }
        ui.waitForProbe("视频一直没准备好", timeout: 60) { $0["ready"] == "1" }
        Thread.sleep(forTimeInterval: 1)
        ui.dragUntilWatched(5)
        var whileSideways = ""
        if sideways {
            ui.setControls(visible: true)
            XCUIDevice.shared.orientation = .landscapeLeft
            Thread.sleep(forTimeInterval: 1)
            ui.app.buttons["player.close"].tap()
            ui.waitForHome("首页应该横着出来", timeout: 20) { $0 == "orient=landscape" }
            Thread.sleep(forTimeInterval: 2)
            whileSideways = "；横着的首页 \(Int(ui.homeTop())) \(ui.cardsOnScreen().map(\.title))"
            XCUIDevice.shared.orientation = .portrait
            ui.waitForHome("首页应该竖回来", timeout: 20) { $0 == "orient=portrait" }
        } else {
            ui.close()
        }
        Thread.sleep(forTimeInterval: 2)
        print("探针 \(label)，点「\(card.title)」：之前 \(Int(before)) \(shown.map(\.title))\(whileSideways)；"
            + "回来动了 \(Int(ui.homeTop() - before)) \(ui.cardsOnScreen().map(\.title))")
        ui.screenshot(label)
    }
}

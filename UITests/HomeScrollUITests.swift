import XCTest

/// 1.6：看完一个视频回到首页，列表停在原来的地方。
///
/// 用户 2026-12-29 报的：按看过次数排，从一个没看过的视频里退出来，首页自己拉到了最下面。
/// 看一个视频就会变顺序的排法有四种（看过次数、上次播放，正着反着），都测：点最上面一张，再往下滑一屏点中间一张。
/// -uiTestingManyVideos 让首页多出 40 个视频，一半看过、一半没看过（只在 Debug 编译里生效）。
final class HomeScrollUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor func testStaysPutWhenSortedByMostWatched() throws { check("看过次数", reversed: false) }
    @MainActor func testStaysPutWhenSortedByLeastWatched() throws { check("看过次数", reversed: true) }
    @MainActor func testStaysPutWhenSortedByRecentlyPlayed() throws { check("上次播放", reversed: false) }
    @MainActor func testStaysPutWhenSortedByLeastRecentlyPlayed() throws { check("上次播放", reversed: true) }

    @MainActor
    private func check(_ sort: String, reversed: Bool) {
        let ui = AppDriver(test: self, extraArguments: ["-uiTestingManyVideos", "-uiTestingQuickCount"])
        XCTAssertTrue(ui.allCards().firstMatch.waitForExistence(timeout: 60), "首页没有视频")
        ui.chooseSort(sort)
        if reversed { ui.chooseSort(sort) }
        Thread.sleep(forTimeInterval: 1)

        for (step, index) in [("最上面一张", 0), ("往下滑一屏，中间一张", 2)] {
            if index > 0 {
                ui.app.swipeUp(velocity: .slow)
                Thread.sleep(forTimeInterval: 1.5)
            }
            let before = ui.homeTop()
            let shown = ui.cardsOnScreen()
            guard shown.count > index else { XCTFail("\(step)：屏幕上只有 \(shown.count) 张卡片"); return }
            ui.watch(shown[index].element)
            Thread.sleep(forTimeInterval: 2)
            let moved = ui.homeTop() - before
            print("探针 \(sort)\(reversed ? "（反）" : "") \(step)「\(shown[index].title)」：离开时 \(Int(before))，回来动了 \(Int(moved))；"
                + "之前看到 \(shown.map(\.title))，之后看到 \(ui.cardsOnScreen().map(\.title))")
            if abs(moved) >= 4 {
                ui.screenshot("失败：\(step)，列表自己动了", intoLog: true)
                XCTFail("\(step)：看完回到首页，列表自己动了 \(Int(moved))")
            }
        }
    }
}

extension AppDriver {
    struct CardOnScreen {
        let element: XCUIElement
        let title: String
    }

    /// 首页顶上的「Nyx」离屏幕顶多远：列表往下滚多少，它就往上走多少。
    func homeTop() -> CGFloat {
        app.staticTexts["home.title"].frame.minY
    }

    /// 整张都在屏幕上的卡片，从上往下、从左往右。
    func cardsOnScreen() -> [CardOnScreen] {
        let screen = app.frame.insetBy(dx: 0, dy: 40)
        return allCards().allElementsBoundByIndex
            .map { ($0, $0.frame, $0.label) }
            .filter { screen.contains($0.1) }
            .sorted { ($0.1.minY.rounded(), $0.1.minX) < ($1.1.minY.rounded(), $1.1.minX) }
            .map { element, _, label in
                let title = label.range(of: "第 [0-9]+ 个|landscape|portrait", options: .regularExpression).map { String(label[$0]) }
                return CardOnScreen(element: element, title: title ?? label)
            }
    }

    /// 打开这张卡片，拖着看够一次，关掉回首页。
    func watch(_ card: XCUIElement) {
        card.tap()
        if !app.staticTexts["player.probe"].waitForExistence(timeout: 40) {
            screenshot("点了视频之后")
            XCTFail("点了视频，播放界面没有打开")
        }
        waitForProbe("视频一直没准备好", timeout: 60) { $0["ready"] == "1" }
        waitForProbe("测试时打开视频应该先不播") { $0["playing"] == "0" && $0["controls"] == "visible" }
        dragUntilWatched(5)
        close()
    }
}

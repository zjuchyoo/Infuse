import XCTest

/// 试验：看完一个视频回到首页，列表会不会自己跳走。老写法、新写法各跑一遍。
final class HomeScrollUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = true
    }

    @MainActor func testOldLeastWatched() throws { check("看过次数", again: true, old: true) }
    @MainActor func testOldMostWatched() throws { check("看过次数", again: false, old: true) }
    @MainActor func testOldRecentlyPlayed() throws { check("上次播放", again: false, old: true) }
    @MainActor func testOldLeastRecentlyPlayed() throws { check("上次播放", again: true, old: true) }

    @MainActor func testNewLeastWatched() throws { check("看过次数", again: true, old: false) }
    @MainActor func testNewMostWatched() throws { check("看过次数", again: false, old: false) }
    @MainActor func testNewRecentlyPlayed() throws { check("上次播放", again: false, old: false) }
    @MainActor func testNewLeastRecentlyPlayed() throws { check("上次播放", again: true, old: false) }

    @MainActor
    private func check(_ sort: String, again: Bool, old: Bool) {
        let ui = AppDriver(
            test: self,
            extraArguments: ["-uiTestingManyVideos", "-uiTestingQuickCount"] + (old ? ["-uiTestingGridByItem"] : [])
        )
        let name = "\(old ? "老" : "新")写法 \(sort)\(again ? "（反）" : "")"
        XCTAssertTrue(ui.allCards().firstMatch.waitForExistence(timeout: 60), "首页没有视频")
        ui.chooseSort(sort)
        if again { ui.chooseSort(sort) }
        Thread.sleep(forTimeInterval: 1)
        for (step, pick) in [("点第一张", 0), ("点第四张", 3), ("往下滑一屏再点", 2)].enumerated() {
            if step == 2 {
                ui.app.swipeUp(velocity: .slow)
                Thread.sleep(forTimeInterval: 1.5)
            }
            let before = ui.homeTop()
            let shown = ui.cardsOnScreen()
            guard shown.count > pick.1 else { XCTFail("\(name) \(pick.0)：屏幕上只有 \(shown.count) 张卡片"); return }
            let card = shown[pick.1]
            ui.watch(card.element)
            Thread.sleep(forTimeInterval: 2)
            let after = ui.homeTop()
            let moved = after - before
            print("探针 \(name) \(pick.0)「\(card.title)」：之前 \(Int(before))，之后 \(Int(after))，动了 \(Int(moved))；"
                + "之前看到 \(shown.map(\.title))，之后看到 \(ui.cardsOnScreen().map(\.title))；滚动记录 \(ui.scrollLog())")
            ui.screenshot("\(name) \(pick.0)")
            XCTAssertLessThan(abs(moved), 4, "\(name) \(pick.0)：回到首页，列表不该动")
        }
    }
}

extension AppDriver {
    struct CardOnScreen {
        let element: XCUIElement
        let title: String
    }

    /// 首页顶上的「Nyx」离屏幕顶多远：列表往下滚了多少，它就是负多少。
    func homeTop() -> CGFloat {
        app.staticTexts["home.title"].frame.minY
    }

    func scrollLog() -> String {
        let probe = app.descendants(matching: .any).matching(identifier: "home.scrollLog").firstMatch
        return probe.exists ? probe.label : "没有"
    }

    /// 整张都在屏幕上的卡片，从上往下、从左往右。
    func cardsOnScreen() -> [CardOnScreen] {
        let screen = app.frame.insetBy(dx: 0, dy: 40)
        return allCards().allElementsBoundByIndex
            .map { ($0, $0.frame, $0.label) }
            .filter { screen.contains($0.1) }
            .sorted { ($0.1.minY.rounded(), $0.1.minX) < ($1.1.minY.rounded(), $1.1.minX) }
            .map { card in
                let title = card.2.range(of: "第 [0-9]+ 个|landscape|portrait", options: .regularExpression).map { String(card.2[$0]) }
                return CardOnScreen(element: card.0, title: title ?? card.2)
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

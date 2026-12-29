import XCTest

/// 1.6：看完一个视频回到首页，列表停在原来的地方。
///
/// 用户 2026-12-29 报的：按看过次数排，从一个没看过的视频里退出来，首页自己拉到了最下面。
/// 查下来和怎么排没关系：大屏 iPhone 上，往下滚得靠下，再点一个横屏视频就会这样（见 HomeCardSize.fitting）。
/// 所以这里两种都测：滚得靠下、横屏视频、手机横着拿；看完会变顺序的四种排法（看过次数、上次播放，正着反着）。
///
/// 首页多出来的视频（见 TestingLibrary）：最后 20 个看过 1 次，别的没看过；单数是竖屏视频，双数是横屏。
/// 滚得靠下的几项要 120 个、滚过七千：只有 40 个、滚两千时，把毛病放回去，iOS 27 上也一动不动，测了等于没测。
final class HomeScrollUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
        super.tearDown()
    }

    // MARK: - 滚得靠下，横屏视频

    /// 用户碰到的那次：按看过次数排，没看过的在下面，滑到那一段，点一个横屏视频，手机一直竖着拿。
    @MainActor
    func testStaysPutAmongUnwatchedVideosFurtherDown() throws {
        let ui = openHome(sortedBy: "看过次数", reversed: false, huge: true)
        scrollFar(ui)
        XCTAssertFalse(ui.cardsOnScreen().contains(where: \.isWatched), "没滑到没看过的那一段")
        guard let card = landscapeVideo(ui) else { return }
        watch(card, "滑到没看过的那段，点横屏视频", sort: "看过次数", ui)
    }

    /// 换成看完不会变顺序的排法也一样：画面转成横的，首页在底下不该跟着变。
    @MainActor
    func testStaysPutFurtherDownAfterALandscapeVideo() throws {
        let ui = openHome(sortedBy: "名称", reversed: false, huge: true)
        scrollFar(ui)
        guard let card = landscapeVideo(ui) else { return }
        watch(card, "滚下去几屏，点横屏视频", sort: "名称", ui)
    }

    /// 看横屏视频多半会把手机横过来：横着退出来，首页也是横着的，再竖回去。
    @MainActor
    func testKeepsThePlaceWhenThePhoneIsHeldSideways() throws {
        let ui = openHome(sortedBy: "名称", reversed: false, huge: true)
        scrollFar(ui)
        let before = ui.homeTop(), shown = ui.cardsOnScreen()
        guard let card = landscapeVideo(ui) else { return }
        ui.openAndWatch(card.element)
        XCUIDevice.shared.orientation = .landscapeLeft
        ui.setControls(visible: true)
        Thread.sleep(forTimeInterval: 1)
        ui.app.buttons["player.close"].tap()
        ui.waitForHome("手机横着拿，首页应该横着出来", timeout: 20) { $0 == "orient=landscape" }
        checkSamePlace(ui, shown, "横着退出来")
        turnUpright(ui, before, shown, "横着退出来，再竖回去")
    }

    /// 不看视频，只把手机横过来再竖回去。
    @MainActor
    func testKeepsThePlaceWhenThePhoneIsTurned() throws {
        let ui = openHome(sortedBy: "名称", reversed: false, huge: true)
        scrollFar(ui)
        let before = ui.homeTop(), shown = ui.cardsOnScreen()
        XCUIDevice.shared.orientation = .landscapeLeft
        ui.waitForHome("手机横过来，首页应该跟着横过来", timeout: 20) { $0 == "orient=landscape" }
        checkSamePlace(ui, shown, "横过来")
        turnUpright(ui, before, shown, "横过来，再竖回去")
    }

    // MARK: - 看完会变顺序的排法：最上面一张，再往下滑一屏点中间一张

    @MainActor func testStaysPutWhenSortedByMostWatched() throws { check("看过次数", reversed: false) }
    @MainActor func testStaysPutWhenSortedByLeastWatched() throws { check("看过次数", reversed: true) }
    @MainActor func testStaysPutWhenSortedByRecentlyPlayed() throws { check("上次播放", reversed: false) }
    @MainActor func testStaysPutWhenSortedByLeastRecentlyPlayed() throws { check("上次播放", reversed: true) }

    // MARK: - 小工具

    @MainActor
    private func check(_ sort: String, reversed: Bool) {
        let ui = openHome(sortedBy: sort, reversed: reversed)
        let name = sort + (reversed ? "（反）" : "")
        watch(cardAt: 0, "最上面一张", sort: name, ui)
        ui.app.swipeUp(velocity: .slow)
        Thread.sleep(forTimeInterval: 1.5)
        watch(cardAt: 2, "往下滑一屏，中间一张", sort: name, ui)
    }

    @MainActor
    private func openHome(sortedBy sort: String, reversed: Bool, huge: Bool = false) -> AppDriver {
        let ui = AppDriver(test: self, extraArguments: [huge ? "-uiTestingHugeLibrary" : "-uiTestingManyVideos", "-uiTestingQuickCount"])
        XCTAssertTrue(ui.allCards().firstMatch.waitForExistence(timeout: 60), "首页没有视频")
        ui.chooseSort(sort)
        if reversed { ui.chooseSort(sort) }
        Thread.sleep(forTimeInterval: 1)
        return ui
    }

    /// 往下滚过七千（一共一万一），等它停稳。
    @MainActor
    private func scrollFar(_ ui: AppDriver) {
        for _ in 0..<14 where ui.homeTop() > -7000 {
            ui.app.swipeUp(velocity: 4000)
            var last = ui.homeTop()
            for _ in 0..<20 {
                Thread.sleep(forTimeInterval: 0.7)
                let now = ui.homeTop()
                if now == last { break }
                last = now
            }
        }
        XCTAssertLessThan(ui.homeTop(), -7000, "没滚下去")
    }

    @MainActor
    private func landscapeVideo(_ ui: AppDriver) -> AppDriver.CardOnScreen? {
        let found = ui.cardsOnScreen().first { $0.id == AppDriver.landscapeVideo }
        if found == nil { XCTFail("屏幕上没有横屏视频") }
        return found
    }

    @MainActor
    private func watch(cardAt index: Int, _ step: String, sort: String, _ ui: AppDriver) {
        let shown = ui.cardsOnScreen()
        guard shown.count > index else { XCTFail("\(step)：屏幕上只有 \(shown.count) 张卡片"); return }
        watch(shown[index], step, sort: sort, ui)
    }

    /// 点开这张卡片，看够一次再关掉，列表应该一点没动。
    @MainActor
    private func watch(_ card: AppDriver.CardOnScreen, _ step: String, sort: String, _ ui: AppDriver) {
        let before = ui.homeTop(), shown = ui.cardsOnScreen()
        ui.openAndWatch(card.element)
        ui.close()
        Thread.sleep(forTimeInterval: 2)
        checkNotMoved(ui, before, shown, "\(sort) \(step)「\(card.title)」")
    }

    @MainActor
    private func turnUpright(_ ui: AppDriver, _ before: CGFloat, _ shown: [AppDriver.CardOnScreen], _ step: String) {
        XCUIDevice.shared.orientation = .portrait
        ui.waitForHome("手机竖回来，首页应该竖回来", timeout: 20) { $0 == "orient=portrait" }
        Thread.sleep(forTimeInterval: 2)
        checkNotMoved(ui, before, shown, step)
    }

    @MainActor
    private func checkNotMoved(_ ui: AppDriver, _ before: CGFloat, _ shown: [AppDriver.CardOnScreen], _ step: String) {
        let moved = ui.homeTop() - before
        print("探针 \(step)：离开时 \(Int(before))，回来动了 \(Int(moved))；"
            + "之前看到 \(shown.map(\.title))，之后看到 \(ui.cardsOnScreen().map(\.title))")
        if abs(moved) >= 4 {
            ui.screenshot("失败：\(step)，列表自己动了", intoLog: true)
            XCTFail("\(step)：回到首页，列表自己动了 \(Int(moved))")
        }
    }

    /// 手机横着：一行张数、大小都变了，屏幕中间那一排里要有竖着时看得见的视频。
    @MainActor
    private func checkSamePlace(_ ui: AppDriver, _ upright: [AppDriver.CardOnScreen], _ step: String) {
        Thread.sleep(forTimeInterval: 2)
        let now = ui.cardsOnScreen().map(\.title)
        print("探针 \(step)：竖着时看到 \(upright.map(\.title))，现在看到 \(now)")
        if Set(now).isDisjoint(with: upright.map(\.title)) {
            ui.screenshot("失败：\(step)，看到的是别处", intoLog: true)
            XCTFail("\(step)：看到的是别的地方的视频 \(now)")
        }
    }
}

extension XCUIElementSnapshot {
    /// 自己和里面的每一层，顺序和 XCUIElementQuery 数的一样
    @MainActor var everything: [XCUIElementSnapshot] { [self] + children.flatMap { $0.everything } }
}

extension AppDriver {
    struct CardOnScreen {
        let element: XCUIElement
        /// 「video:宽x高」
        let id: String
        let title: String
        let isWatched: Bool
    }

    /// 首页顶上的「Nyx」离屏幕顶多远：列表往下滚多少，它就往上走多少。
    func homeTop() -> CGFloat {
        app.staticTexts["home.title"].frame.minY
    }

    /// 整张都在屏幕上的卡片，从上往下、从左往右。
    ///
    /// 一次把整个界面问回来，自己挑。一张一张去问，英特尔的云端 Mac 忙的时候问一遍要半分钟，测试会超时。
    func cardsOnScreen() -> [CardOnScreen] {
        guard let whole = try? app.snapshot() else { XCTFail("读不出界面上有什么"); return [] }
        let screen = whole.frame.insetBy(dx: 0, dy: 40)
        let all = allCards()
        return whole.everything.filter { $0.elementType == .button && $0.identifier.hasPrefix("video:") }.enumerated()
            .filter { screen.contains($0.element.frame) }
            .sorted { ($0.element.frame.minY.rounded(), $0.element.frame.minX) < ($1.element.frame.minY.rounded(), $1.element.frame.minX) }
            .map { index, card in
                let label = card.label
                let title = label.range(of: "第 [0-9]+ 个|landscape|portrait", options: .regularExpression).map { String(label[$0]) }
                return CardOnScreen(element: all.element(boundBy: index), id: card.identifier, title: title ?? label, isWatched: label.contains("看过 "))
            }
    }

    /// 打开这张卡片，拖着看够一次。
    func openAndWatch(_ card: XCUIElement) {
        card.tap()
        if !app.staticTexts["player.probe"].waitForExistence(timeout: 40) {
            screenshot("点了视频之后")
            XCTFail("点了视频，播放界面没有打开")
        }
        waitForProbe("视频一直没准备好", timeout: 60) { $0["ready"] == "1" }
        waitForProbe("测试时打开视频应该先不播") { $0["playing"] == "0" && $0["controls"] == "visible" }
        dragUntilWatched(5)
    }
}

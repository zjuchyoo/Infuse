import XCTest

/// 临时试验（查清就删）：滚得很深、点的是横屏视频、手机横过来拿……看完回首页，列表跑到哪去。只打印，不判对错。
class DeepScrollLab: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = true }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
        super.tearDown()
    }

    @MainActor
    func open(_ sort: String, reversed: Bool, label: String) -> AppDriver {
        let ui = AppDriver(test: self, extraArguments: ["-uiTestingManyVideos", "-uiTestingQuickCount", "-uiTestingLabel", label])
        XCTAssertTrue(ui.allCards().firstMatch.waitForExistence(timeout: 60), "首页没有视频")
        ui.chooseSort(sort)
        if reversed { ui.chooseSort(sort) }
        Thread.sleep(forTimeInterval: 1)
        return ui
    }

    @MainActor
    func scroll(_ ui: AppDriver, to depth: CGFloat) {
        for _ in 0..<14 where ui.homeTop() > -depth {
            ui.app.swipeUp(velocity: XCUIGestureVelocity(depth > 2000 ? 4000 : 700))
            Thread.sleep(forTimeInterval: 2)
        }
    }

    @MainActor
    func titles(_ ui: AppDriver) -> String {
        ui.cardsOnScreen().map { $0.title.replacingOccurrences(of: "第 ", with: "").replacingOccurrences(of: " 个", with: "") }.joined(separator: " ")
    }

    @MainActor
    func turn(_ ui: AppDriver, sideways: Bool) {
        XCUIDevice.shared.orientation = sideways ? .landscapeLeft : .portrait
        ui.waitForHome("首页应该跟着手机转", timeout: 20) { $0 == (sideways ? "orient=landscape" : "orient=portrait") }
        Thread.sleep(forTimeInterval: 2)
    }

    /// 打开屏幕上第一个这种视频，看够一次
    @MainActor
    func openVideo(_ ui: AppDriver, _ id: String, _ label: String) -> String? {
        guard let card = ui.cardsOnScreen().first(where: { $0.element.identifier == id }) else {
            XCTFail("\(label)：屏幕上没有要点的那种视频"); return nil
        }
        card.element.tap()
        guard ui.app.staticTexts["player.probe"].waitForExistence(timeout: 40) else { XCTFail("\(label)：没打开"); return nil }
        ui.waitForProbe("视频一直没准备好", timeout: 60) { $0["ready"] == "1" }
        Thread.sleep(forTimeInterval: 1)
        ui.dragUntilWatched(5)
        return card.title
    }

    @MainActor
    func closeSideways(_ ui: AppDriver) {
        ui.setControls(visible: true)
        XCUIDevice.shared.orientation = .landscapeLeft
        Thread.sleep(forTimeInterval: 1)
        ui.app.buttons["player.close"].tap()
        ui.waitForHome("首页应该横着出来", timeout: 20) { $0 == "orient=landscape" }
        Thread.sleep(forTimeInterval: 2)
    }

    @MainActor
    func run(_ sort: String, reversed: Bool = false, depth: CGFloat, landscape: Bool, sideways: Bool = false) {
        let label = sort + (reversed ? "（反）" : "") + (depth == 0 ? "，最上面" : "，滚到 \(Int(depth))")
            + (landscape ? "，横屏视频" : "，竖屏视频") + (sideways ? "，手机横过来拿" : "")
        let ui = open(sort, reversed: reversed, label: label)
        scroll(ui, to: depth)
        let before = ui.homeTop(), shown = titles(ui)
        guard let title = openVideo(ui, landscape ? AppDriver.landscapeVideo : AppDriver.portraitVideo, label) else { return }
        var middle = ""
        if sideways {
            closeSideways(ui)
            middle = "；横着看到 \(titles(ui))"
            turn(ui, sideways: false)
        } else {
            ui.close()
            Thread.sleep(forTimeInterval: 2)
        }
        print("探针 \(label)，点「\(title)」：动了 \(Int(ui.homeTop() - before))。之前 \(Int(before)) 看到 \(shown)\(middle)；回来看到 \(titles(ui))")
        ui.screenshot(label)
    }
}

final class DeepScrollLabUITests: DeepScrollLab {
    // 「名称」这种排法看完不换位置，只看转屏本身
    @MainActor func test01() { run("名称", depth: 7000, landscape: false) }
    @MainActor func test02() { run("名称", depth: 7000, landscape: true) }
    @MainActor func test03() { run("名称", depth: 7000, landscape: true, sideways: true) }
    @MainActor func test04() { run("看过次数", depth: 7000, landscape: true) }
    @MainActor func test05() { run("看过次数", reversed: true, depth: 7000, landscape: true) }
    @MainActor func test06() { run("看过次数", reversed: true, depth: 0, landscape: true) }
    @MainActor func test07() { run("看过次数", reversed: true, depth: 0, landscape: true, sideways: true) }
    @MainActor func test08() { run("看过次数", reversed: true, depth: 1200, landscape: true, sideways: true) }
    // 看完换到很远的地方去，屏幕一直没转：列表会不会跟着那个视频跑
    @MainActor func test09() { run("看过次数", reversed: true, depth: 7000, landscape: false) }

    /// 横着退出来，在横着的首页上滚一下，再竖回去：该停在新滚到的那一带
    @MainActor
    func test10() {
        let label = "横着退出来又滚了一下"
        let ui = open("名称", reversed: false, label: label)
        scroll(ui, to: 5000)
        let shown = titles(ui)
        guard openVideo(ui, AppDriver.landscapeVideo, label) != nil else { return }
        closeSideways(ui)
        let middle = titles(ui)
        ui.app.swipeUp(velocity: 700)
        Thread.sleep(forTimeInterval: 2)
        let scrolled = titles(ui)
        turn(ui, sideways: false)
        print("探针 \(label)：竖着 \(shown)；横着 \(middle)；滚了一下 \(scrolled)；竖回来 \(titles(ui))")
    }

    /// 首页横着，点一个竖屏视频（播放界面会转成竖的），横着退出来，再竖回去
    @MainActor
    func test11() {
        let label = "横着的首页点竖屏视频"
        let ui = open("名称", reversed: false, label: label)
        scroll(ui, to: 5000)
        let before = ui.homeTop(), shown = titles(ui)
        turn(ui, sideways: true)
        let sideways = ui.homeTop(), middle = titles(ui)
        guard openVideo(ui, AppDriver.portraitVideo, label) != nil else { return }
        closeSideways(ui)
        let back = "横着动了 \(Int(ui.homeTop() - sideways))，看到 \(titles(ui))"
        turn(ui, sideways: false)
        print("探针 \(label)：动了 \(Int(ui.homeTop() - before))。竖着 \(shown)；横着 \(middle)；看完\(back)；竖回来 \(titles(ui))")
    }
}

/// 只转手机、横着退出来：另外录屏，看转的时候画面闪不闪
final class TurningLabUITests: DeepScrollLab {
    @MainActor
    func test1() {
        let label = "只转手机"
        let ui = open("名称", reversed: false, label: label)
        scroll(ui, to: 5000)
        let before = ui.homeTop(), shown = titles(ui)
        turn(ui, sideways: true)
        let middle = titles(ui)
        turn(ui, sideways: false)
        print("探针 \(label)：动了 \(Int(ui.homeTop() - before))。竖着 \(shown)；横着 \(middle)；竖回来 \(titles(ui))")
        // 再转一个来回，走一样的路
        turn(ui, sideways: true)
        turn(ui, sideways: false)
        print("探针 \(label)，再来一回：动了 \(Int(ui.homeTop() - before))，看到 \(titles(ui))")
    }

    @MainActor func test2() { run("名称", depth: 5000, landscape: true, sideways: true) }
    @MainActor func test3() { run("名称", depth: 5000, landscape: true) }
}

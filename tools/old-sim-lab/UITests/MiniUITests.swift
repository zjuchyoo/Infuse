import XCTest

/// 每一项只报告「弹没弹出来」，不判失败：目的是比较几种写法。
final class MiniUITests: XCTestCase {
    private let folder = ProcessInfo.processInfo.environment["SHOTS"] ?? "/tmp"
    private var app: XCUIApplication!

    @MainActor
    private func open(_ flags: String...) {
        app = XCUIApplication(bundleIdentifier: "dev.local.lab.mini")
        app.launchArguments = flags
        app.launchEnvironment["NYX_LOG"] = "\(folder)/\(short).log"
        app.launch()
        XCTAssertTrue(app.buttons["card0"].waitForExistence(timeout: 60))
        Thread.sleep(forTimeInterval: flags.contains("-busy") ? 0.5 : 3)
    }

    private var short: String { name.split(separator: " ").last.map { String($0.dropLast()) } ?? name }

    @MainActor
    @discardableResult
    private func report(_ what: String, _ element: XCUIElement, seconds: TimeInterval = 4) -> Bool {
        let shown = element.waitForExistence(timeout: seconds)
        print("◆ \(short)：\(what) \(shown ? "弹出来了" : "没弹出来")")
        shot(what)
        return shown
    }

    @MainActor
    private func shot(_ what: String) {
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(folder)/\(short)-\(what).png"))
    }

    @MainActor
    private func tapSort(_ times: Int) {
        for n in 1...times {
            let button = app.buttons["home.sortMenu"]
            print("排序按钮在 \(button.frame)")
            button.tap()
            let option = app.buttons[n % 2 == 1 ? "时长（长的在前）" : "按名称"]
            if report("排序菜单第\(n)次", option) { option.tap() } else { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)).tap() }
            Thread.sleep(forTimeInterval: 1.5)
            print("现在的排序：\(button.value ?? "-")")
        }
    }

    @MainActor
    private func tapMore(_ times: Int) {
        for n in 1...times {
            let button = app.buttons["home.moreMenu"]
            print("更多按钮在 \(button.frame)")
            button.tap()
            let toggle = app.descendants(matching: .any).matching(NSPredicate(format: "label == '显示滑动数据'")).firstMatch
            if report("更多菜单第\(n)次", toggle) { toggle.tap() } else { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)).tap() }
            Thread.sleep(forTimeInterval: 1.5)
            print("现在的开关：\(button.value ?? "-")")
        }
    }

    @MainActor func test01SortMenu() { open(); tapSort(4) }
    @MainActor func test02MoreMenu() { open(); tapMore(4) }
    @MainActor func test03SortMenuBusy() { open("-busy"); tapSort(3) }
    @MainActor func test04MoreMenuBusy() { open("-busy"); tapMore(3) }

    @MainActor func test05MenusAfterFullScreen() {
        open()
        app.buttons["play"].tap()
        let close = app.buttons["player.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 1)
        close.tap()
        Thread.sleep(forTimeInterval: 1.5)
        tapMore(2)
        tapSort(2)
    }

    /// 往下拉一下（刷新），马上点排序
    @MainActor func test06SortMenuAfterPull() {
        open()
        app.swipeDown()
        tapSort(2)
    }

    @MainActor
    private func askDelete(byLongPress: Bool) {
        if byLongPress {
            app.buttons["card4"].press(forDuration: 1.5)
            let entry = app.buttons["删除"]
            guard report("长按菜单", entry, seconds: 8) else { return }
            entry.tap()
        } else {
            app.buttons["select"].tap()
            let entry = app.buttons["bar.delete"]
            guard report("底栏", entry) else { return }
            entry.tap()
        }
        let confirm = app.buttons.matching(NSPredicate(format: "identifier == 'home.confirmDelete' OR label == '取消'")).firstMatch
        let title = app.staticTexts["删除「视频」？"]
        let shown = report("删除前的确认", title, seconds: 6)
        print("◆ \(short)：确认按钮 \(confirm.exists ? "在 \(confirm.frame)" : "没有")")
        if !shown { print(app.debugDescription.prefix(6000)) }
    }

    @MainActor func test11DeleteByLongPress() { open(); askDelete(byLongPress: true) }
    @MainActor func test12DeleteByLongPressLater() { open("-later"); askDelete(byLongPress: true) }
    @MainActor func test13DeleteByLongPressAlert() { open("-alert"); askDelete(byLongPress: true) }
    @MainActor func test14DeleteByLongPressAlertLater() { open("-alert", "-later"); askDelete(byLongPress: true) }
    @MainActor func test15DeleteByBar() { open(); askDelete(byLongPress: false) }
    @MainActor func test16DeleteByBarAlert() { open("-alert"); askDelete(byLongPress: false) }

    @MainActor
    private func folders() {
        for n in 1...2 {
            app.buttons["home.moreMenu"].tap()
            let entry = app.buttons["添加文件夹"]
            guard report("第\(n)次更多菜单", entry) else { return }
            entry.tap()
            let recents = app.descendants(matching: .any).matching(NSPredicate(format: "label IN {'Recents', 'On My iPad', 'Browse', 'Cancel'}")).firstMatch
            guard report("第\(n)次选文件夹", recents, seconds: 10) else { return }
            Thread.sleep(forTimeInterval: 1)
            guard n == 1 else { return }
            for y in [0.045, 0.1, 0.5] {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: y)).press(
                    forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.97)),
                    withVelocity: .fast, thenHoldForDuration: 0)
                Thread.sleep(forTimeInterval: 2)
                print("◆ \(short)：从 \(y) 往下划以后，页面\(recents.exists ? "还在" : "关掉了")")
                if !recents.exists { break }
            }
        }
    }

    @MainActor func test21FolderPickerTwice() { open(); folders() }
    @MainActor func test22FolderPickerTwiceReopen() { open("-reopen"); folders() }
}

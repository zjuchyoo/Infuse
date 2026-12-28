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


    // 竖拍封面超出卡片的部分，在 16.1 上挡不挡点击

    /// 点每张卡片的上中下，看点中的是不是它；再长按下半截，看出来的是谁的菜单
    @MainActor
    private func tapCards() {
        let picked = app.staticTexts["picked"]
        for n in 0..<4 {
            for y in [0.12, 0.4, 0.7] {
                let card = app.buttons["card\(n)"]
                card.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: y)).tap()
                Thread.sleep(forTimeInterval: 0.7)
                print("◆ \(short)：点卡片 \(n) 的 \(y) 处，\(picked.label)")
            }
        }
        for n in 0..<2 {
            app.buttons["card\(n)"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7)).press(forDuration: 1.3)
            let entry = app.buttons["详细信息"]
            if entry.waitForExistence(timeout: 5) {
                shot("长按卡片\(n)的下半截")
                entry.tap()
                Thread.sleep(forTimeInterval: 1.2)
            }
            print("◆ \(short)：长按卡片 \(n) 的下半截，\(picked.label)")
        }
    }

    @MainActor func test51SortMenuTall() { open("-tall"); tapSort(2) }
    @MainActor func test52MoreMenuTall() { open("-tall"); tapMore(2) }
    @MainActor func test53CardsTall() { open("-tall"); tapCards() }
    @MainActor func test61SortMenuTallFixed() { open("-tall", "-nohit"); tapSort(2) }
    @MainActor func test62MoreMenuTallFixed() { open("-tall", "-nohit"); tapMore(2) }
    @MainActor func test63CardsTallFixed() { open("-tall", "-nohit"); tapCards() }
}

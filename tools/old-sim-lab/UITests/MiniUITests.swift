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


    /// 选文件夹的页面用某种办法关掉，再点「添加文件夹」，看还能不能打开。
    @MainActor
    private func folders(_ how: String) {
        for n in 1...3 {
            app.buttons["home.moreMenu"].tap()
            let entry = app.buttons["添加文件夹"]
            guard report("第\(n)次更多菜单", entry) else { return }
            entry.tap()
            let cancel = app.buttons.matching(NSPredicate(format: "label IN {'Cancel', '取消'}")).firstMatch
            guard report("第\(n)次选文件夹", cancel, seconds: 10) else { return }
            Thread.sleep(forTimeInterval: 1.5)
            switch how {
            case "取消":
                cancel.tap()
            case "点旁边":
                // 页面上面、左边露出来的那一条
                for (x, y) in [(0.5, 0.012), (0.5, 0.025), (0.02, 0.5), (0.985, 0.5)] where cancel.exists {
                    app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)).tap()
                    Thread.sleep(forTimeInterval: 2)
                    print("◆ \(short)：点 (\(x), \(y)) 以后，页面\(cancel.exists ? "还在" : "关掉了")")
                }
                if cancel.exists { cancel.tap() }
            default:
                for (x, y) in [(0.6, 0.04), (0.45, 0.06), (0.36, 0.06), (0.1, 0.045), (0.6, 0.3)] where cancel.exists {
                    app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)).press(
                        forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.95)),
                        withVelocity: XCUIGestureVelocity(1500), thenHoldForDuration: 0)
                    Thread.sleep(forTimeInterval: 2)
                    print("◆ \(short)：从 (\(x), \(y)) 往下划以后，页面\(cancel.exists ? "还在" : "关掉了")")
                }
                if cancel.exists { cancel.tap() }
            }
            print("◆ \(short)：第\(n)次，页面\(cancel.waitForNonExistence(timeout: 8) ? "关掉了" : "还在")")
            Thread.sleep(forTimeInterval: 1)
        }
    }

    @MainActor func test31PickerCancel() { open(); folders("取消") }
    @MainActor func test32PickerTapBeside() { open(); folders("点旁边") }
    @MainActor func test33PickerSwipe() { open(); folders("往下划") }

    @MainActor func test34PickerTapBesideLandscape() {
        XCUIDevice.shared.orientation = .landscapeLeft
        open()
        folders("点旁边")
        XCUIDevice.shared.orientation = .portrait
    }

    /// 在「我的 iPad」里放一个文件夹（模拟器里的程序能直接读写别的 App 的文件夹，真机不行），再在选文件夹的页面里选它。
    @MainActor func test35PickFolder() throws {
        var data = URL(fileURLWithPath: NSHomeDirectory())
        while data.lastPathComponent != "data" && data.pathComponents.count > 3 { data.deleteLastPathComponent() }
        print("模拟器的文件都在 \(data.path)")
        let groups = data.appendingPathComponent("Containers/Shared/AppGroup")
        var storage: URL?
        for group in (try? FileManager.default.contentsOfDirectory(at: groups, includingPropertiesForKeys: nil)) ?? [] {
            let info = NSDictionary(contentsOf: group.appendingPathComponent(".com.apple.mobile_container_manager.metadata.plist"))
            if info?["MCMMetadataIdentifier"] as? String == "group.com.apple.FileProvider.LocalStorage" {
                storage = group.appendingPathComponent("File Provider Storage")
            }
        }
        print("◆ \(short)：我的 iPad 在 \(storage?.path ?? "没找到")")
        guard let storage else { return }
        let folder = storage.appendingPathComponent("测试影片")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "x".write(to: folder.appendingPathComponent("片子.mp4"), atomically: true, encoding: .utf8)

        open()
        app.buttons["home.moreMenu"].tap()
        let entry = app.buttons["添加文件夹"]
        guard report("更多菜单", entry) else { return }
        entry.tap()
        let cancel = app.buttons.matching(NSPredicate(format: "label IN {'Cancel', '取消'}")).firstMatch
        guard report("选文件夹", cancel, seconds: 10) else { return }
        for (step, names) in [("我的iPad", ["On My iPad", "我的 iPad"]), ("那个文件夹", ["测试影片", "测试影片, folder", "测试影片, Folder"]), ("打开", ["Open", "打开"])] {
            let item = app.descendants(matching: .any).matching(NSPredicate(format: "label IN %@", names)).firstMatch
            guard report(step, item, seconds: 10) else {
                print(app.debugDescription)
                return
            }
            print("\(step) 是 \(item.elementType.rawValue) \(item.label) \(item.frame)")
            item.tap()
            Thread.sleep(forTimeInterval: 2)
            shot("点了\(step)之后")
        }
        print("◆ \(short)：结果 \(app.staticTexts["picked"].label)")
    }

    /// 按多久菜单才会开：短到一碰就走，长到按住一会儿
    @MainActor func test41PressLengths() {
        open()
        for seconds in [0.02, 0.05, 0.08, 0.12, 0.2, 0.35] {
            for (id, label) in [("home.sortMenu", "按名称"), ("home.moreMenu", "添加文件夹")] {
                var opened = 0
                for _ in 1...4 {
                    app.buttons[id].press(forDuration: seconds)
                    if app.buttons[label].waitForExistence(timeout: 2) {
                        opened += 1
                        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)).tap()
                    }
                    Thread.sleep(forTimeInterval: 1)
                }
                print("◆ \(short)：\(id) 按 \(seconds) 秒，4 次开了 \(opened) 次")
            }
        }
    }
}

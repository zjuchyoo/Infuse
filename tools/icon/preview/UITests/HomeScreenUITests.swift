import XCTest

/// 在主屏上翻到放图标的那一页，把系统的几种图标样式都截下来。哪一步不成就跳过，截到哪算哪。
@MainActor final class HomeScreen {
    let test: XCTestCase
    init(_ test: XCTestCase) { self.test = test }
    let home = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    let folder = URL(fileURLWithPath: "/tmp/icon-shots", isDirectory: true)

    func snap(_ name: String) {
        Thread.sleep(forTimeInterval: 1.5)
        let shot = XCUIScreen.main.screenshot()
        try? shot.pngRepresentation.write(to: folder.appendingPathComponent(name + ".png"))
        let keep = XCTAttachment(screenshot: shot); keep.name = name; keep.lifetime = .keepAlways; test.add(keep)
        print("截图：\(name)")
    }

    func findPage() -> Bool {
        XCUIDevice.shared.press(.home); Thread.sleep(forTimeInterval: 1)
        XCUIDevice.shared.press(.home); Thread.sleep(forTimeInterval: 1)
        for _ in 0..<5 {
            // 试验用的空壳叫「分层版」，真的 App 叫「Nyx」
            for name in ["Nyx", "分层版"] where home.icons[name].exists && home.icons[name].isHittable { return true }
            home.swipeLeft(); Thread.sleep(forTimeInterval: 1)
        }
        return false
    }

    /// 按钮的名字随系统版本会变，挑第一个找得到的
    @discardableResult func tap(_ names: [String]) -> Bool {
        for name in names {
            for query in [home.buttons, home.otherElements, home.staticTexts, home.cells] {
                let item = query[name].firstMatch
                if item.exists && item.isHittable { item.tap(); Thread.sleep(forTimeInterval: 1.5); return true }
            }
        }
        print("找不到：\(names)"); return false
    }

    func run() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard findPage() else { snap("0-找不到图标"); print(home.debugDescription); return XCTFail("主屏上没找到图标") }
        XCUIDevice.shared.appearance = .light; snap("1-浅色")
        XCUIDevice.shared.appearance = .dark; snap("2-深色")
        // 长按空白处 → 编辑 → 自定义，换透明和色调两种样式
        home.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.72)).press(forDuration: 2.5)
        guard tap(["Edit", "编辑"]) else { snap("3-没进编辑"); print(home.debugDescription); return }
        guard tap(["Customize", "Customise", "自定义"]) else { snap("3-没有自定义"); print(home.debugDescription); return }
        snap("3-自定义"); print(home.debugDescription)
        for (n, names) in [("4-深色样式", ["Dark"]), ("5-透明样式", ["Clear"]), ("6-色调样式", ["Tinted"]), ("7-默认样式", ["Default", "Automatic"])] where tap(names) { snap(n) }
    }
}

final class HomeScreenUITests: XCTestCase {
    @MainActor func testHomeScreen() {
        continueAfterFailure = true
        HomeScreen(self).run()
    }
}

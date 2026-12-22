import XCTest
import UIKit

/// 1.3.7 的反馈：从播放页回到首页时，屏幕在横屏和竖屏之间快速变化好几次。
///
/// 界面测试读一次界面要好几秒，看不到一闪而过的转动，所以 App（Debug 编译）自己逐帧记下界面方向，
/// 首页探针 `home.orientLog` 给出整串记录（P 竖屏、L / R 横屏、close 是点了关闭）。
/// 这里数「点了关闭之后」界面方向变了几次：回首页最多只能转一次。
final class ReturnHomeOrientationUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        // iPad 上播放界面不强制横竖屏、一直跟着设备转，这几项是按 iPhone 写的
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "iPad 不强制横竖屏")
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
        super.tearDown()
    }

    /// 最常见的用法：竖着拿手机点开横屏视频，画面转横后把手机横过来看，看完点关闭。
    /// 首页跟着手机方向，手机是横着的，首页就应该直接横着出现，不该先转竖再转回横。
    @MainActor
    func testClosingAfterTurningPhoneSidewaysDoesNotFlip() throws {
        let ui = AppDriver(test: self)
        ui.openVideo(AppDriver.landscapeVideo)
        ui.waitForProbe("横屏视频打开后应该自动转成横屏", timeout: 8) { $0["orient"] == "landscape" }
        XCUIDevice.shared.orientation = .landscapeLeft
        Thread.sleep(forTimeInterval: 2)
        let changes = closeAndCountTurns(ui, holding: .landscapeLeft)
        XCTAssertLessThanOrEqual(changes, 1, "回首页时界面方向变了 \(changes) 次")
        ui.waitForHome("手机横着拿，回到首页应该是横屏") { $0 == "orient=landscape" }
    }

    /// 手机一直竖着拿（比如开着竖排方向锁定）：关掉横屏视频，转回竖屏，只转一次。
    @MainActor
    func testClosingWithPhoneUprightTurnsOnce() throws {
        let ui = AppDriver(test: self)
        ui.openVideo(AppDriver.landscapeVideo)
        ui.waitForProbe("横屏视频打开后应该自动转成横屏", timeout: 8) { $0["orient"] == "landscape" }
        Thread.sleep(forTimeInterval: 1)
        let changes = closeAndCountTurns(ui, holding: .portrait)
        XCTAssertLessThanOrEqual(changes, 1, "回首页时界面方向变了 \(changes) 次")
        ui.waitForHome("手机竖着拿，回到首页应该是竖屏") { $0 == "orient=portrait" }
    }

    /// 手机横着拿时打开竖屏视频（播放页会转成竖的），关掉后回到横着的首页，只转一次。
    @MainActor
    func testClosingPortraitVideoWithPhoneSidewaysTurnsOnce() throws {
        let ui = AppDriver(test: self)
        XCUIDevice.shared.orientation = .landscapeLeft
        ui.waitForHome("手机横过来后首页应该是横屏") { $0 == "orient=landscape" }
        ui.openVideo(AppDriver.portraitVideo)
        ui.waitForProbe("竖屏视频应该竖着播", timeout: 8) { $0["orient"] == "portrait" }
        Thread.sleep(forTimeInterval: 1)
        let changes = closeAndCountTurns(ui, holding: .landscapeLeft)
        XCTAssertLessThanOrEqual(changes, 1, "回首页时界面方向变了 \(changes) 次")
        ui.waitForHome("手机横着拿，回到首页应该是横屏") { $0 == "orient=landscape" }
    }

    /// 1.4：手机正忙、转到一半卡住好几秒，也要等转完再退出。转到一半就退，首页会横躺在屏幕上
    /// （云端一台特别慢的机器上碰到过，run 51149742828）。这里用启动参数让它每次转的时候都卡 5 秒。
    @MainActor
    func testClosingWaitsForASlowTurn() throws {
        let ui = AppDriver(test: self, extraArguments: ["-uiTestingSlowTurn"])
        // 手机竖着拿，关掉横屏视频：横 → 竖
        ui.openVideo(AppDriver.landscapeVideo)
        ui.waitForProbe("横屏视频打开后应该自动转成横屏", timeout: 8) { $0["orient"] == "landscape" }
        Thread.sleep(forTimeInterval: 1)
        _ = closeAndCountTurns(ui, holding: .portrait)
        ui.waitForHome("手机竖着拿，转得慢的时候回到首页也应该是竖屏") { $0 == "orient=portrait" }
        // 手机横着拿，关掉竖屏视频：竖 → 横
        XCUIDevice.shared.orientation = .landscapeLeft
        ui.waitForHome("手机横过来后首页应该是横屏") { $0 == "orient=landscape" }
        ui.openVideo(AppDriver.portraitVideo)
        ui.waitForProbe("竖屏视频应该竖着播", timeout: 8) { $0["orient"] == "portrait" }
        Thread.sleep(forTimeInterval: 1)
        _ = closeAndCountTurns(ui, holding: .landscapeLeft)
        ui.waitForHome("手机横着拿，转得慢的时候回到首页也应该是横屏") { $0 == "orient=landscape" }
        let log = ui.app.descendants(matching: .any).matching(identifier: "home.orientLog").firstMatch
        XCTAssertFalse(log.label.contains("gaveUp"), "应该等转完，不该等不及先退出：\(log.label)")
    }

    // MARK: - 小工具

    /// 点关闭，等转动和退出动画都结束，返回点关闭之后界面方向变了几次。
    ///
    /// `holding`：点关闭时手机怎么拿。模拟器在 App 强制转屏后，可能把模拟的「手机方向」也跟着改掉
    /// （真手机不会），所以点之前再摆一次。
    @MainActor
    private func closeAndCountTurns(_ ui: AppDriver, holding: UIDeviceOrientation) -> Int {
        ui.setControls(visible: true)
        XCUIDevice.shared.orientation = holding
        Thread.sleep(forTimeInterval: 1)
        ui.app.buttons["player.close"].tap()
        ui.waitForHome("点关闭后应该回到首页", timeout: 15) { _ in true }
        Thread.sleep(forTimeInterval: 4)
        let log = ui.app.descendants(matching: .any).matching(identifier: "home.orientLog").firstMatch
        let text = log.exists ? log.label : ""
        print("探针 方向记录：\(text)")
        let entries = text.split(separator: " ").map { String($0.split(separator: "@").first ?? "") }
        guard let closeIndex = entries.lastIndex(of: "close") else {
            XCTFail("方向记录里没有「点了关闭」：\(text)")
            return -1
        }
        let turns = entries[(closeIndex + 1)...].filter { ["P", "L", "R", "U"].contains($0) }
        print("探针 点关闭之后的方向变化：\(turns.joined(separator: " → "))（\(turns.count) 次）")
        return turns.count
    }
}

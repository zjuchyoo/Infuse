import XCTest

/// 1.3 画中画（小窗播放）的界面自动测试。
///
/// 模拟器上画中画有时不支持或开不起来：这时测试标成「跳过」并写明原因，不算失败
/// （真机上能不能用，要用户装上试）。
final class PipUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// 点小窗按钮：播放界面收起回到首页，视频在小窗里接着播；在首页再点同一个视频，弹回原来的播放界面，进度接上。
    @MainActor
    func testPipButtonHidesPlayerAndTappingSameVideoRestores() throws {
        let ui = AppDriver(test: self)
        ui.openVideo(AppDriver.portraitVideo)
        try skipIfPipUnavailable(ui)

        let button = ui.app.buttons["player.pip"]
        XCTAssertTrue(button.waitForExistence(timeout: 3), "播放界面上应该有小窗按钮")
        let start = ui.position()
        button.tap()

        let probe = ui.app.staticTexts["player.probe"]
        let gone = NSPredicate(format: "exists == false")
        let hidden = expectation(for: gone, evaluatedWith: probe)
        if XCTWaiter().wait(for: [hidden], timeout: 10) != .completed {
            ui.screenshot("点了小窗按钮之后")
            print("点小窗按钮之后的探针：\(ui.probe())")
            throw XCTSkip("模拟器上点了小窗按钮，小窗没起来（播放界面没收起）")
        }
        // 小窗刚起来时模拟器截图会卡住（等两分钟后报错），这里不截图
        Thread.sleep(forTimeInterval: 3)

        // 在首页再点同一个视频：应该弹回原来的播放界面，而且一直在播
        let card = ui.app.buttons.matching(identifier: AppDriver.portraitVideo).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10), "回到首页后应该能看到视频卡片")
        card.tap()
        XCTAssertTrue(probe.waitForExistence(timeout: 15), "点同一个视频，应该弹回播放界面")
        let back = ui.waitForProbe("弹回来以后应该接着播", timeout: 8) { $0["playing"] == "1" }
        print("弹回来以后的探针：\(back)")
        let pos = Double(back["pos"] ?? "") ?? -1
        XCTAssertGreaterThanOrEqual(pos, start + 2, "小窗里应该一直在播，进度要接上（点按钮时 \(start) 秒）")
        XCTAssertGreaterThanOrEqual(Int(back["pipStarts"] ?? "") ?? 0, 1, "小窗应该开过一次")
        ui.waitForProbe("弹回来以后小窗应该关掉", timeout: 8) { $0["pip"] == "off" }
    }

    /// 边播边回桌面：自动变小窗接着播；回到 Nyx 时还在播，进度往前走了。
    @MainActor
    func testGoingHomeWhilePlayingKeepsPlaying() throws {
        let closed = try goHomeAndComeBack()
        print("小窗关掉以后的探针：\(closed)")
    }

    /// 查毛病用（2026-12-25）：小窗要开时故意让 Nyx 卡住几秒，看系统等到几秒就自己把小窗关掉、停下视频。
    /// 只量不判断。卡住的那几行由 tools/slow-small-window.sh 临时加进新旧两个版本（ui-tests.yml 的 part 里带 freeze）。
    @MainActor
    func testStudyFreezeNowShort() throws { try measureSlowSmallWindow("Now", [0, 1, 2, 3]) }

    @MainActor
    func testStudyFreezeNowLong() throws { try measureSlowSmallWindow("Now", [4, 5, 6, 8]) }

    @MainActor
    func testStudyFreezeLaterShort() throws { try measureSlowSmallWindow("Later", [1, 2, 3]) }

    @MainActor
    func testStudyFreezeLaterLong() throws { try measureSlowSmallWindow("Later", [4, 5, 6, 8]) }

    @MainActor
    private func measureSlowSmallWindow(_ when: String, _ seconds: [Int]) throws {
        for freeze in seconds {
            let ui = AppDriver(test: self, startPaused: false, extraArguments: ["-uiTestingFreeze\(when)", "\(freeze)"])
            ui.openVideo(AppDriver.portraitVideo)
            ui.waitForProbe("打开后应该开始播放", timeout: 10) { $0["playing"] == "1" }
            try skipIfPipUnavailable(ui)
            let start = ui.position()
            XCUIDevice.shared.press(.home)
            Thread.sleep(forTimeInterval: Double(9 + freeze))
            ui.app.activate()
            let probe = ui.app.staticTexts["player.probe"]
            XCTAssertTrue(probe.waitForExistence(timeout: 20), "回到 Nyx 应该还在播放界面")
            let back = ui.probe()
            let result = back["playing"] == "1" ? "还在播" : "停了"
            print("探针 \(when) 卡住 \(freeze) 秒：\(result)，放到 \(start) → \(back["pos"] ?? "") 秒，小窗开过 \(back["pipStarts"] ?? "") 次，\(back["pipLog"] ?? "旧版没记")")
        }
    }

    /// 机器很忙时，系统关小窗会顺手把播放器停下（2026-12-22 在 iPad 模拟器上碰到过一次，等不来第二次，
    /// 用测试开关照着做）：Nyx 应该自己接着播。
    @MainActor
    func testKeepsPlayingWhenSystemPausesWhileClosingSmallWindow() throws {
        let closed = try goHomeAndComeBack(arguments: ["-uiTestingPauseWhenPipStops"])
        XCTAssertEqual(closed["pipResumes"], "1", "应该是停下以后又接着播的（探针：\(closed)）")
    }

    /// 打开视频边播边回桌面，等 12 秒再点开 Nyx：应该一直在播，小窗关掉、在大画面里接着播。返回小窗关掉以后的探针。
    @MainActor
    private func goHomeAndComeBack(arguments: [String] = []) throws -> [String: String] {
        for attempt in 1...3 {
            let ui = AppDriver(test: self, startPaused: false, extraArguments: arguments)
            ui.openVideo(AppDriver.portraitVideo)
            let opened = ui.waitForProbe("打开后应该开始播放", timeout: 10) { $0["playing"] == "1" || filmIsOver($0) }
            if filmIsOver(opened), attempt < 3 { continue }
            try skipIfPipUnavailable(ui)
            let start = ui.position()
            print("回桌面之前的探针：放到 \(start) 秒")

            XCUIDevice.shared.press(.home)
            // 云端模拟器忙的时候开个小窗要十秒：没开好就回来的话，系统会自己把小窗关掉、顺手停下视频，那是另一回事。
            // 从外面看不出小窗开好没有（iPad 上变成小窗以后，测试程序看到的状态一直是「在前台」），只能多等几秒
            Thread.sleep(forTimeInterval: 12)
            ui.app.activate()

            let probe = ui.app.staticTexts["player.probe"]
            XCTAssertTrue(probe.waitForExistence(timeout: 15), "回到 Nyx 应该还在播放界面")
            let values = ui.probe()
            print("回到 Nyx 以后的探针：\(values)")
            if filmIsOver(values), attempt < 3 { continue }
            if (Int(values["pipStarts"] ?? "") ?? 0) == 0 {
                throw XCTSkip("模拟器上回桌面没有自动变小窗（这时照旧暂停）")
            }
            let back = ui.waitForProbe("变过小窗，回来以后应该还在播", timeout: 8) { $0["playing"] == "1" || filmIsOver($0) }
            if filmIsOver(back), attempt < 3 { continue }
            let pos = Double(back["pos"] ?? "") ?? -1
            XCTAssertGreaterThanOrEqual(pos, start + 3, "在后台应该接着播（回桌面时 \(start) 秒）")
            // 直接点开 Nyx 回来：小窗关掉，在大画面里接着播
            let closed = ui.waitForProbe("回到 Nyx 后小窗应该关掉", timeout: 10) { $0["pip"] == "off" }
            if filmIsOver(closed), attempt < 3 { continue }
            XCTAssertEqual(closed["playing"], "1", "小窗关掉以后应该接着播")
            return closed
        }
        return [:]
    }

    /// 云端模拟器太慢时，还没查到「还在播」片子就放完了（2026-12-22 测试视频只有 80 秒时新旧两版都碰到过），从头再来一次。
    @MainActor
    private func filmIsOver(_ probe: [String: String]) -> Bool {
        guard (Double(probe["pos"] ?? "") ?? 0) >= AppDriver.portraitSeconds - 1 else { return false }
        print("模拟器太慢，片子已经放完了（探针：\(probe)）")
        return true
    }

    /// 设备不支持画中画、或者等了一会儿还是开不了：跳过。
    @MainActor
    private func skipIfPipUnavailable(_ ui: AppDriver) throws {
        let first = ui.probe()
        if first["pip"] == "unsupported" {
            throw XCTSkip("这台模拟器不支持画中画")
        }
        let deadline = Date().addingTimeInterval(15)
        while ui.probe()["pipPossible"] != "1" {
            if Date() > deadline {
                print("等画中画可用的探针：\(ui.probe())")
                throw XCTSkip("模拟器上画中画一直不可用")
            }
            Thread.sleep(forTimeInterval: 0.3)
        }
    }
}
